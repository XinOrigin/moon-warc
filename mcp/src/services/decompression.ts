import { createReadStream } from "node:fs";
import { open, stat, type FileHandle } from "node:fs/promises";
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

interface Zip64Eocd {
  totalEntries: number;
  centralSize: number;
  centralOffset: number;
  recordOffset: number;
}

const MAX_TRACKED_SCOPES = 4096;
const MAX_CENTRAL_DIRECTORY_BYTES = 16 * 1024 * 1024;
const U16_MAX = 0xffff;
const U32_MAX = 0xffffffff;
const MAX_SAFE_BIGINT = BigInt(Number.MAX_SAFE_INTEGER);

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

function cancellationError(): AppError {
  return new AppError("E_BUDGET_EXCEEDED", "Operation cancelled.", {
    details: { budget: "cancellation" },
  });
}

function isSafeOffset(value: bigint): boolean {
  return value >= 0n && value <= MAX_SAFE_BIGINT;
}

async function readExact(handle: FileHandle, buffer: Buffer, position: number): Promise<boolean> {
  let offset = 0;
  while (offset < buffer.length) {
    const { bytesRead } = await handle.read(buffer, offset, buffer.length - offset, position + offset);
    if (bytesRead <= 0) {
      return false;
    }
    offset += bytesRead;
  }
  return true;
}

async function countPipeline(
  stages: ReadonlyArray<NodeJS.ReadableStream | NodeJS.WritableStream | NodeJS.ReadWriteStream>,
  remaining: number,
  signal?: AbortSignal,
): Promise<MeasureResult> {
  if (signal?.aborted) {
    throw cancellationError();
  }
  let total = 0;
  let exceeded = false;
  const counter = new Writable({
    write(chunk: Buffer, _encoding, callback) {
      if (signal?.aborted) {
        callback(cancellationError());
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
    if (signal) {
      await pipeline([...stages, counter], { signal });
    } else {
      await pipeline([...stages, counter]);
    }
    return { bytes: total, exceeded: false, complete: true };
  } catch (err) {
    if (signal?.aborted) {
      throw cancellationError();
    }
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

function eocdCandidatePlausible(tail: Buffer, index: number, tailStart: number, fileSize: number): boolean {
  const eocdAbs = tailStart + index;
  const diskNumber = tail.readUInt16LE(index + 4);
  const centralDisk = tail.readUInt16LE(index + 6);
  const entriesOnDisk = tail.readUInt16LE(index + 8);
  const totalEntries = tail.readUInt16LE(index + 10);
  const centralSize = tail.readUInt32LE(index + 12);
  const centralOffset = tail.readUInt32LE(index + 16);
  const zip64 =
    diskNumber === U16_MAX ||
    centralDisk === U16_MAX ||
    entriesOnDisk === U16_MAX ||
    totalEntries === U16_MAX ||
    centralSize === U32_MAX ||
    centralOffset === U32_MAX;
  if (zip64) {
    if (index < 20) {
      return false;
    }
    if (tail.readUInt32LE(index - 20) !== 0x07064b50) {
      return false;
    }
    return true;
  }
  if (diskNumber !== 0 || centralDisk !== 0 || entriesOnDisk !== totalEntries) {
    return false;
  }
  if (centralOffset + centralSize > eocdAbs) {
    return false;
  }
  if (totalEntries === 0) {
    return centralSize === 0 && centralOffset === eocdAbs;
  }
  if (centralSize < 46) {
    return false;
  }
  if (centralOffset >= tailStart && centralOffset + 4 <= fileSize) {
    if (tail.readUInt32LE(centralOffset - tailStart) !== 0x02014b50) {
      return false;
    }
  }
  return true;
}

async function readZip64Eocd(handle: FileHandle, eocdAbs: number): Promise<Zip64Eocd | null> {
  if (eocdAbs < 20) {
    return null;
  }
  const locator = Buffer.alloc(20);
  if (!(await readExact(handle, locator, eocdAbs - 20))) {
    return null;
  }
  if (locator.readUInt32LE(0) !== 0x07064b50 || locator.readUInt32LE(4) !== 0 || locator.readUInt32LE(16) !== 1) {
    return null;
  }
  const recordOffsetBig = locator.readBigUInt64LE(8);
  if (!isSafeOffset(recordOffsetBig)) {
    return null;
  }
  const recordOffset = Number(recordOffsetBig);
  if (recordOffset + 56 > eocdAbs - 20) {
    return null;
  }
  const record = Buffer.alloc(56);
  if (!(await readExact(handle, record, recordOffset))) {
    return null;
  }
  if (record.readUInt32LE(0) !== 0x06064b50) {
    return null;
  }
  const recordSizeBig = record.readBigUInt64LE(4);
  if (!isSafeOffset(recordSizeBig) || recordSizeBig < 44n) {
    return null;
  }
  if (recordOffset + 12 + Number(recordSizeBig) > eocdAbs - 20) {
    return null;
  }
  if (record.readUInt32LE(16) !== 0 || record.readUInt32LE(20) !== 0) {
    return null;
  }
  const entriesOnDiskBig = record.readBigUInt64LE(24);
  const totalEntriesBig = record.readBigUInt64LE(32);
  const centralSizeBig = record.readBigUInt64LE(40);
  const centralOffsetBig = record.readBigUInt64LE(48);
  if (
    !isSafeOffset(entriesOnDiskBig) ||
    !isSafeOffset(totalEntriesBig) ||
    !isSafeOffset(centralSizeBig) ||
    !isSafeOffset(centralOffsetBig)
  ) {
    return null;
  }
  if (entriesOnDiskBig !== totalEntriesBig) {
    return null;
  }
  return {
    totalEntries: Number(totalEntriesBig),
    centralSize: Number(centralSizeBig),
    centralOffset: Number(centralOffsetBig),
    recordOffset,
  };
}

function readZip64Extra(
  buffer: Buffer,
  start: number,
  end: number,
  need: { uncompressed: boolean; compressed: boolean; offset: boolean },
): { compressed?: number; offset?: number } | null {
  let pos = start;
  while (pos + 4 <= end) {
    const headerId = buffer.readUInt16LE(pos);
    const size = buffer.readUInt16LE(pos + 2);
    pos += 4;
    if (pos + size > end) {
      return null;
    }
    if (headerId === 0x0001) {
      let field = pos;
      const fieldEnd = pos + size;
      if (need.uncompressed) {
        if (field + 8 > fieldEnd) {
          return null;
        }
        field += 8;
      }
      let compressed: number | undefined;
      if (need.compressed) {
        if (field + 8 > fieldEnd) {
          return null;
        }
        const value = buffer.readBigUInt64LE(field);
        if (!isSafeOffset(value)) {
          return null;
        }
        compressed = Number(value);
        field += 8;
      }
      let offset: number | undefined;
      if (need.offset) {
        if (field + 8 > fieldEnd) {
          return null;
        }
        const value = buffer.readBigUInt64LE(field);
        if (!isSafeOffset(value)) {
          return null;
        }
        offset = Number(value);
        field += 8;
      }
      return { compressed, offset };
    }
    pos += size;
  }
  return null;
}

async function readZipEntries(filePath: string, fileSize: number): Promise<ZipEntry[] | null> {
  if (fileSize < 22) {
    return null;
  }
  const handle = await open(filePath, "r");
  try {
    const tailSize = Math.min(fileSize, 65_557);
    const tailStart = fileSize - tailSize;
    const tail = Buffer.alloc(tailSize);
    if (!(await readExact(handle, tail, tailStart))) {
      return null;
    }
    let eocd = -1;
    for (let i = tail.length - 22; i >= 0; i -= 1) {
      if (tail.readUInt32LE(i) !== 0x06054b50) {
        continue;
      }
      const commentLen = tail.readUInt16LE(i + 20);
      if (i + 22 + commentLen !== tail.length) {
        continue;
      }
      if (!eocdCandidatePlausible(tail, i, tailStart, fileSize)) {
        continue;
      }
      eocd = i;
      break;
    }
    if (eocd < 0) {
      return null;
    }
    const eocdAbs = tailStart + eocd;
    let totalEntries = tail.readUInt16LE(eocd + 10);
    let centralSize = tail.readUInt32LE(eocd + 12);
    let centralOffset = tail.readUInt32LE(eocd + 16);
    let centralLimit = eocdAbs;
    const needsZip64 =
      tail.readUInt16LE(eocd + 4) === U16_MAX ||
      tail.readUInt16LE(eocd + 6) === U16_MAX ||
      tail.readUInt16LE(eocd + 8) === U16_MAX ||
      totalEntries === U16_MAX ||
      centralSize === U32_MAX ||
      centralOffset === U32_MAX;
    if (needsZip64) {
      const zip64 = await readZip64Eocd(handle, eocdAbs);
      if (!zip64) {
        return null;
      }
      if (totalEntries !== U16_MAX && totalEntries !== zip64.totalEntries) {
        return null;
      }
      if (centralSize !== U32_MAX && centralSize !== zip64.centralSize) {
        return null;
      }
      if (centralOffset !== U32_MAX && centralOffset !== zip64.centralOffset) {
        return null;
      }
      totalEntries = zip64.totalEntries;
      centralSize = zip64.centralSize;
      centralOffset = zip64.centralOffset;
      centralLimit = zip64.recordOffset;
    }
    if (centralSize === 0 || centralSize > MAX_CENTRAL_DIRECTORY_BYTES) {
      return null;
    }
    if (centralOffset < 0 || centralOffset + centralSize > centralLimit) {
      return null;
    }
    if (totalEntries > Math.floor(centralSize / 46)) {
      return null;
    }
    const central = Buffer.alloc(centralSize);
    if (!(await readExact(handle, central, centralOffset))) {
      return null;
    }
    const entries: ZipEntry[] = [];
    let pos = 0;
    for (let i = 0; i < totalEntries; i += 1) {
      if (pos + 46 > central.length) {
        return null;
      }
      if (central.readUInt32LE(pos) !== 0x02014b50) {
        return null;
      }
      const method = central.readUInt16LE(pos + 10);
      let compressedSize = central.readUInt32LE(pos + 20);
      const uncompressedSize = central.readUInt32LE(pos + 24);
      const nameLen = central.readUInt16LE(pos + 28);
      const extraLen = central.readUInt16LE(pos + 30);
      const commentLen = central.readUInt16LE(pos + 32);
      let localHeaderOffset = central.readUInt32LE(pos + 42);
      const entryEnd = pos + 46 + nameLen + extraLen + commentLen;
      if (entryEnd > central.length) {
        return null;
      }
      const name = central.subarray(pos + 46, pos + 46 + nameLen).toString("utf8");
      if (compressedSize === U32_MAX || uncompressedSize === U32_MAX || localHeaderOffset === U32_MAX) {
        const extraStart = pos + 46 + nameLen;
        const zip64 = readZip64Extra(central, extraStart, extraStart + extraLen, {
          uncompressed: uncompressedSize === U32_MAX,
          compressed: compressedSize === U32_MAX,
          offset: localHeaderOffset === U32_MAX,
        });
        if (!zip64) {
          return null;
        }
        if (zip64.compressed !== undefined) {
          compressedSize = zip64.compressed;
        }
        if (zip64.offset !== undefined) {
          localHeaderOffset = zip64.offset;
        }
      }
      entries.push({ name, method, compressedSize, localHeaderOffset });
      pos = entryEnd;
    }
    if (pos !== central.length) {
      return null;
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
  if (!Number.isSafeInteger(offset) || offset < 0) {
    return null;
  }
  const handle = await open(filePath, "r");
  try {
    const header = Buffer.alloc(30);
    if (!(await readExact(handle, header, offset))) {
      return null;
    }
    if (header.readUInt32LE(0) !== 0x04034b50) {
      return null;
    }
    return { nameLen: header.readUInt16LE(26), extraLen: header.readUInt16LE(28) };
  } finally {
    await handle.close().catch(() => undefined);
  }
}

function incompleteWacz(fileSize: number, measured: number, remaining: number): MeasureResult {
  const bytes = Math.max(fileSize, measured);
  return { bytes, exceeded: bytes > remaining, complete: false };
}

async function measureWacz(filePath: string, remaining: number, signal?: AbortSignal): Promise<MeasureResult> {
  const info = await stat(filePath);
  const entries = await readZipEntries(filePath, info.size);
  if (!entries) {
    return { bytes: info.size, exceeded: info.size > remaining, complete: false };
  }
  let total = 0;
  for (const entry of entries) {
    if (entry.method !== 0 && entry.method !== 8) {
      return incompleteWacz(info.size, total, remaining);
    }
    if (entry.compressedSize === 0) {
      continue;
    }
    const local = await readLocalHeader(filePath, entry.localHeaderOffset);
    if (!local) {
      return incompleteWacz(info.size, total, remaining);
    }
    const start = entry.localHeaderOffset + 30 + local.nameLen + local.extraLen;
    const end = start + entry.compressedSize - 1;
    if (!Number.isSafeInteger(start) || !Number.isSafeInteger(end) || start < 0 || end >= info.size) {
      return incompleteWacz(info.size, total, remaining);
    }
    const stages: Array<NodeJS.ReadableStream | NodeJS.WritableStream | NodeJS.ReadWriteStream> = [
      createReadStream(filePath, { start, end }),
    ];
    if (entry.method === 8) {
      stages.push(createInflateRaw());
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
      return incompleteWacz(info.size, total, remaining);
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
    const signal = options.signal;
    if (signal?.aborted) {
      throw cancellationError();
    }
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
    const measured = await measureDecompressedBytes(filePath, format, remaining, signal);
    if (signal?.aborted) {
      throw cancellationError();
    }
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
