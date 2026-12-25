import { createReadStream } from "node:fs";
import { open, stat } from "node:fs/promises";
import { Writable } from "node:stream";
import { pipeline } from "node:stream/promises";
import { createGunzip, createInflateRaw } from "node:zlib";
import type { ArchiveFormat } from "../archive.js";
import { AppError } from "../errors.js";

export type DecompressionFormat = ArchiveFormat | "gzip";

interface MeasureResult {
  bytes: number;
  exceeded: boolean;
  complete: boolean;
}

interface ZipEntry {
  name: string;
  method: number;
  compressedSize: number;
  localHeaderOffset: number;
}

const MAX_TRACKED_SCOPES = 4096;

class LimitReachedError extends Error {
  constructor() {
    super("decompressed byte limit reached");
    this.name = "LimitReachedError";
  }
}

function limitError(max: number, actual: number): AppError {
  return new AppError("E_LIMIT_EXCEEDED", `Archive exceeds MAX_DECOMPRESSED_BYTES (${max}).`, {
    details: { limit: "MAX_DECOMPRESSED_BYTES", max, actual },
  });
}

async function countPipeline(
  stages: ReadonlyArray<NodeJS.ReadableStream | NodeJS.WritableStream | NodeJS.ReadWriteStream>,
  remaining: number,
  signal?: AbortSignal,
): Promise<MeasureResult> {
  if (signal?.aborted) {
    throw new AppError("E_BUDGET_EXCEEDED", "Operation cancelled.", {
      details: { budget: "cancellation" },
    });
  }
  let total = 0;
  let exceeded = false;
  const counter = new Writable({
    write(chunk: Buffer, _encoding, callback) {
      if (signal?.aborted) {
        callback(
          new AppError("E_BUDGET_EXCEEDED", "Operation cancelled.", {
            details: { budget: "cancellation" },
          }),
        );
        return;
      }
      total += chunk.length;
      if (total > remaining) {
        exceeded = true;
        callback(new LimitReachedError());
        return;
      }
      callback();
    },
  });
  try {
    await pipeline([...stages, counter]);
    return { bytes: total, exceeded: false, complete: true };
  } catch (err) {
    if (err instanceof AppError) {
      throw err;
    }
    if (exceeded || err instanceof LimitReachedError) {
      return { bytes: total, exceeded: true, complete: false };
    }
    return { bytes: total, exceeded: false, complete: false };
  }
}

async function measureGzip(filePath: string, remaining: number, signal?: AbortSignal): Promise<MeasureResult> {
  return countPipeline([createReadStream(filePath), createGunzip()], remaining, signal);
}

async function readZipEntries(filePath: string): Promise<ZipEntry[] | null> {
  const handle = await open(filePath, "r");
  try {
    const info = await handle.stat();
    const tailSize = Math.min(info.size, 65_557);
    const tail = Buffer.alloc(tailSize);
    await handle.read(tail, 0, tailSize, info.size - tailSize);
    let eocd = -1;
    for (let i = tail.length - 22; i >= 0; i -= 1) {
      if (tail.readUInt32LE(i) === 0x06054b50) {
        eocd = i;
        break;
      }
    }
    if (eocd < 0) {
      return null;
    }
    const totalEntries = tail.readUInt16LE(eocd + 10);
    const centralSize = tail.readUInt32LE(eocd + 12);
    const centralOffset = tail.readUInt32LE(eocd + 16);
    if (centralOffset === 0xffffffff || centralSize === 0xffffffff) {
      return null;
    }
    if (centralSize === 0 || centralOffset + centralSize > info.size) {
      return null;
    }
    const central = Buffer.alloc(centralSize);
    await handle.read(central, 0, centralSize, centralOffset);
    const entries: ZipEntry[] = [];
    let pos = 0;
    for (let i = 0; i < totalEntries && pos + 46 <= central.length; i += 1) {
      if (central.readUInt32LE(pos) !== 0x02014b50) {
        return null;
      }
      const method = central.readUInt16LE(pos + 10);
      const compressedSize = central.readUInt32LE(pos + 20);
      const nameLen = central.readUInt16LE(pos + 28);
      const extraLen = central.readUInt16LE(pos + 30);
      const commentLen = central.readUInt16LE(pos + 32);
      const localHeaderOffset = central.readUInt32LE(pos + 42);
      if (pos + 46 + nameLen > central.length) {
        return null;
      }
      const name = central.subarray(pos + 46, pos + 46 + nameLen).toString("utf8");
      entries.push({ name, method, compressedSize, localHeaderOffset });
      pos += 46 + nameLen + extraLen + commentLen;
    }
    return entries;
  } finally {
    await handle.close().catch(() => undefined);
  }
}

async function readLocalHeader(
  filePath: string,
  offset: number,
): Promise<{ nameLen: number; extraLen: number } | null> {
  const handle = await open(filePath, "r");
  try {
    const header = Buffer.alloc(30);
    const { bytesRead } = await handle.read(header, 0, 30, offset);
    if (bytesRead < 30 || header.readUInt32LE(0) !== 0x04034b50) {
      return null;
    }
    return { nameLen: header.readUInt16LE(26), extraLen: header.readUInt16LE(28) };
  } finally {
    await handle.close().catch(() => undefined);
  }
}

async function measureWacz(filePath: string, remaining: number, signal?: AbortSignal): Promise<MeasureResult> {
  const entries = await readZipEntries(filePath);
  if (!entries) {
    const info = await stat(filePath);
    return { bytes: info.size, exceeded: info.size > remaining, complete: false };
  }
  let total = 0;
  for (const entry of entries) {
    if (entry.compressedSize === 0) {
      continue;
    }
    const local = await readLocalHeader(filePath, entry.localHeaderOffset);
    if (!local) {
      return { bytes: total, exceeded: false, complete: false };
    }
    const start = entry.localHeaderOffset + 30 + local.nameLen + local.extraLen;
    const end = start + entry.compressedSize - 1;
    const stages: Array<NodeJS.ReadableStream | NodeJS.WritableStream | NodeJS.ReadWriteStream> = [
      createReadStream(filePath, { start, end }),
    ];
    if (entry.method === 8) {
      stages.push(createInflateRaw());
    } else if (entry.method !== 0) {
      continue;
    }
    if (entry.name.toLowerCase().endsWith(".warc.gz")) {
      stages.push(createGunzip());
    }
    const result = await countPipeline(stages, remaining - total, signal);
    total += result.bytes;
    if (result.exceeded) {
      return { bytes: total, exceeded: true, complete: false };
    }
    if (!result.complete) {
      return { bytes: total, exceeded: false, complete: false };
    }
  }
  return { bytes: total, exceeded: false, complete: true };
}

async function measureDecompressedBytes(
  filePath: string,
  format: DecompressionFormat,
  remaining: number,
  signal?: AbortSignal,
): Promise<MeasureResult> {
  if (format === "warc") {
    const info = await stat(filePath);
    return { bytes: info.size, exceeded: info.size > remaining, complete: true };
  }
  if (format === "wacz") {
    return measureWacz(filePath, remaining, signal);
  }
  return measureGzip(filePath, remaining, signal);
}

export class DecompressionBudget {
  private readonly used = new Map<string, number>();
  private readonly sizes = new Map<string, number>();

  constructor(private readonly maxBytes: number) {}

  async consume(
    scopeKey: string,
    resourceId: string,
    filePath: string,
    format: DecompressionFormat,
    options: { signal?: AbortSignal } = {},
  ): Promise<number> {
    const key = `${scopeKey}\u0000${resourceId}`;
    const already = this.used.get(key) ?? 0;
    const cached = this.sizes.get(filePath);
    if (cached !== undefined) {
      const total = already + cached;
      if (total > this.maxBytes) {
        throw limitError(this.maxBytes, total);
      }
      this.record(key, total);
      return cached;
    }
    const remaining = this.maxBytes - already;
    if (remaining < 0) {
      throw limitError(this.maxBytes, already);
    }
    const measured = await measureDecompressedBytes(filePath, format, remaining, options.signal);
    if (measured.exceeded) {
      throw limitError(this.maxBytes, already + measured.bytes);
    }
    if (measured.complete) {
      this.sizes.set(filePath, measured.bytes);
    }
    const total = already + measured.bytes;
    if (total > this.maxBytes) {
      throw limitError(this.maxBytes, total);
    }
    this.record(key, total);
    return measured.bytes;
  }

  private record(key: string, total: number): void {
    this.used.delete(key);
    this.used.set(key, total);
    while (this.used.size > MAX_TRACKED_SCOPES) {
      const oldest = this.used.keys().next().value;
      if (oldest === undefined) {
        break;
      }
      this.used.delete(oldest);
    }
  }
}
