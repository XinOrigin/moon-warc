import { open } from "node:fs/promises";
import { gunzipSync, inflateRawSync, inflateSync } from "node:zlib";
import type { ArchiveFormat } from "./archive.js";
import { computeSurt } from "./archive.js";
import { AppError, sanitizeMessage } from "./errors.js";
import type { SnapshotRow } from "./store/sqlite.js";

export interface ExtractedSnapshot {
  url: string;
  surt: string;
  timestamp: string;
  record_type: string;
  http_status: number | null;
  mime: string | null;
  record_id: string | null;
  offset: number;
  length: number;
  digest: string | null;
  headers: Record<string, string>;
  body_bytes: Buffer;
  decoded: boolean;
  content_encoding: string | null;
}

const RECORD_OVERHEAD_BYTES = 1_048_576;
const MAX_BUFFER_BYTES = 2_147_483_647;

function limitExceeded(limitName: string, max: number, actual: number): AppError {
  return new AppError("E_LIMIT_EXCEEDED", `Snapshot body exceeds ${limitName} (${max} bytes).`, {
    details: { limit: limitName, max, actual },
  });
}

function isMaxOutputError(err: unknown): boolean {
  const code = (err as NodeJS.ErrnoException | undefined)?.code;
  return (
    code === "ERR_BUFFER_TOO_LARGE" ||
    /maxOutputLength|Cannot create a Buffer larger/i.test(err instanceof Error ? err.message : String(err))
  );
}

async function readRange(
  filePath: string,
  offset: number,
  length: number,
  options: { maxBytes: number; limitName: string; maxBodyBytes: number },
): Promise<Buffer> {
  if (!Number.isSafeInteger(offset) || offset < 0 || !Number.isSafeInteger(length) || length < 0) {
    throw new AppError("E_ARCHIVE_CORRUPT", "Archive record range is invalid.", {
      details: { stage: "snapshot", offset, length },
    });
  }
  if (length > options.maxBytes) {
    throw limitExceeded(options.limitName, options.maxBodyBytes, length);
  }
  const handle = await open(filePath, "r");
  try {
    const info = await handle.stat();
    if (offset + length > info.size) {
      throw new AppError("E_ARCHIVE_CORRUPT", "Archive record range is truncated.", {
        details: { stage: "snapshot", offset, expected: length, actual: Math.max(0, info.size - offset) },
      });
    }
    const buffer = Buffer.alloc(length);
    let total = 0;
    while (total < length) {
      const { bytesRead } = await handle.read(buffer, total, length - total, offset + total);
      if (bytesRead === 0) {
        break;
      }
      total += bytesRead;
    }
    if (total < length) {
      throw new AppError("E_ARCHIVE_CORRUPT", "Archive record range is truncated.", {
        details: { stage: "snapshot", offset, expected: length, actual: total },
      });
    }
    return buffer;
  } finally {
    await handle.close().catch(() => undefined);
  }
}

interface ZipEntry {
  name: string;
  method: number;
  compressedSize: number;
  uncompressedSize: number;
  localHeaderOffset: number;
}

async function readZipEntry(
  filePath: string,
  predicate: (name: string) => boolean,
  options: { maxOutputBytes: number; limitName: string; maxBodyBytes: number },
): Promise<{ name: string; data: Buffer }> {
  const handle = await open(filePath, "r");
  try {
    const info = await handle.stat();
    const tailLength = Math.min(info.size, 65_557);
    const tail = Buffer.alloc(tailLength);
    await handle.read(tail, 0, tailLength, info.size - tailLength);
    let eocd = -1;
    for (let i = tail.length - 22; i >= 0; i -= 1) {
      if (tail.readUInt32LE(i) === 0x06054b50) {
        eocd = i;
        break;
      }
    }
    if (eocd < 0) {
      throw new AppError("E_ARCHIVE_CORRUPT", "WACZ ZIP end-of-central-directory record not found.", {
        details: { stage: "wacz" },
      });
    }
    const totalEntries = tail.readUInt16LE(eocd + 10);
    const cdSize = tail.readUInt32LE(eocd + 12);
    const cdOffset = tail.readUInt32LE(eocd + 16);
    if (totalEntries === 0xffff || cdSize === 0xffffffff || cdOffset === 0xffffffff) {
      throw new AppError("E_NOT_IMPLEMENTED", "ZIP64 WACZ containers are not supported by the fallback snapshot extractor.", {
        details: { capability: "zip64", adapter: "cli" },
      });
    }
    if (cdSize > options.maxOutputBytes) {
      throw limitExceeded(options.limitName, options.maxBodyBytes, cdSize);
    }
    if (cdOffset + cdSize > info.size) {
      throw new AppError("E_ARCHIVE_CORRUPT", "WACZ ZIP central directory is truncated.", {
        details: { stage: "wacz" },
      });
    }
    const cd = Buffer.alloc(cdSize);
    await handle.read(cd, 0, cdSize, cdOffset);
    const entries: ZipEntry[] = [];
    let pos = 0;
    while (pos + 46 <= cd.length && cd.readUInt32LE(pos) === 0x02014b50) {
      const method = cd.readUInt16LE(pos + 10);
      const compressedSize = cd.readUInt32LE(pos + 20);
      const uncompressedSize = cd.readUInt32LE(pos + 24);
      const nameLength = cd.readUInt16LE(pos + 28);
      const extraLength = cd.readUInt16LE(pos + 30);
      const commentLength = cd.readUInt16LE(pos + 32);
      const localHeaderOffset = cd.readUInt32LE(pos + 42);
      const name = cd.toString("utf8", pos + 46, pos + 46 + nameLength);
      entries.push({ name, method, compressedSize, uncompressedSize, localHeaderOffset });
      pos += 46 + nameLength + extraLength + commentLength;
    }
    const entry = entries.find((candidate) => predicate(candidate.name));
    if (!entry) {
      throw new AppError("E_ARCHIVE_CORRUPT", "WACZ container has no WARC archive entry.", {
        details: { stage: "wacz" },
      });
    }
    const localHeader = Buffer.alloc(30);
    await handle.read(localHeader, 0, 30, entry.localHeaderOffset);
    if (localHeader.readUInt32LE(0) !== 0x04034b50) {
      throw new AppError("E_ARCHIVE_CORRUPT", "WACZ ZIP local file header is invalid.", {
        details: { stage: "wacz" },
      });
    }
    const localNameLength = localHeader.readUInt16LE(26);
    const localExtraLength = localHeader.readUInt16LE(28);
    const dataOffset = entry.localHeaderOffset + 30 + localNameLength + localExtraLength;
    if (entry.uncompressedSize > options.maxOutputBytes || entry.compressedSize > options.maxOutputBytes) {
      throw limitExceeded(options.limitName, options.maxBodyBytes, Math.max(entry.uncompressedSize, entry.compressedSize));
    }
    if (dataOffset + entry.compressedSize > info.size) {
      throw new AppError("E_ARCHIVE_CORRUPT", "WACZ ZIP entry data is truncated.", {
        details: { stage: "wacz" },
      });
    }
    const compressed = Buffer.alloc(entry.compressedSize);
    await handle.read(compressed, 0, entry.compressedSize, dataOffset);
    let data: Buffer;
    if (entry.method === 0) {
      data = compressed;
    } else if (entry.method === 8) {
      try {
        data = inflateRawSync(compressed, { maxOutputLength: options.maxOutputBytes });
      } catch (err) {
        if (isMaxOutputError(err)) {
          throw limitExceeded(options.limitName, options.maxBodyBytes, options.maxOutputBytes);
        }
        throw new AppError("E_ARCHIVE_CORRUPT", `WACZ ZIP entry could not be inflated: ${sanitizeMessage(String(err), 128)}`, {
          details: { stage: "wacz" },
        });
      }
    } else {
      throw new AppError("E_NOT_IMPLEMENTED", `Unsupported ZIP compression method ${entry.method}.`, {
        details: { capability: "zip_method", adapter: "cli" },
      });
    }
    if (entry.uncompressedSize > 0 && data.length !== entry.uncompressedSize) {
      throw new AppError("E_ARCHIVE_CORRUPT", "WACZ ZIP entry size mismatch.", {
        details: { stage: "wacz" },
      });
    }
    return { name: entry.name, data };
  } finally {
    await handle.close().catch(() => undefined);
  }
}

interface ParsedWarcRecord {
  headers: Record<string, string>;
  payload: Buffer;
}

function findHeaderEnd(buffer: Buffer): { index: number; separatorLength: number } | null {
  const crlf = buffer.indexOf("\r\n\r\n");
  if (crlf >= 0) {
    return { index: crlf, separatorLength: 4 };
  }
  const lf = buffer.indexOf("\n\n");
  if (lf >= 0) {
    return { index: lf, separatorLength: 2 };
  }
  return null;
}

function parseWarcRecord(record: Buffer): ParsedWarcRecord {
  const end = findHeaderEnd(record);
  if (!end) {
    throw new AppError("E_ARCHIVE_CORRUPT", "WARC record header terminator not found.", {
      details: { stage: "snapshot" },
    });
  }
  const headerText = record.subarray(0, end.index).toString("utf8");
  const lines = headerText.split(/\r?\n/);
  if (!lines[0]?.startsWith("WARC/")) {
    throw new AppError("E_ARCHIVE_CORRUPT", "WARC record does not start with a WARC version line.", {
      details: { stage: "snapshot" },
    });
  }
  const headers: Record<string, string> = {};
  let lastKey: string | null = null;
  for (const line of lines.slice(1)) {
    if (/^[ \t]/.test(line) && lastKey) {
      headers[lastKey] = `${headers[lastKey] ?? ""} ${line.trim()}`;
      continue;
    }
    const colon = line.indexOf(":");
    if (colon <= 0) {
      continue;
    }
    const key = line.slice(0, colon).trim().toLowerCase();
    headers[key] = line.slice(colon + 1).trim();
    lastKey = key;
  }
  const contentLength = Number(headers["content-length"] ?? "0");
  if (!Number.isInteger(contentLength) || contentLength < 0) {
    throw new AppError("E_ARCHIVE_CORRUPT", "WARC record has an invalid Content-Length.", {
      details: { stage: "snapshot" },
    });
  }
  const payloadStart = end.index + end.separatorLength;
  if (payloadStart + contentLength > record.length) {
    throw new AppError("E_ARCHIVE_CORRUPT", "WARC record payload is truncated.", {
      details: { stage: "snapshot" },
    });
  }
  return { headers, payload: record.subarray(payloadStart, payloadStart + contentLength) };
}

function decodeChunked(body: Buffer): Buffer {
  const chunks: Buffer[] = [];
  let pos = 0;
  while (pos < body.length) {
    const lineEnd = body.indexOf("\r\n", pos);
    if (lineEnd < 0) {
      throw new AppError("E_ARCHIVE_CORRUPT", "Chunked HTTP body is malformed.", {
        details: { stage: "snapshot" },
      });
    }
    const line = body.subarray(pos, lineEnd).toString("latin1").split(";")[0]?.trim() ?? "";
    const size = Number.parseInt(line, 16);
    if (!Number.isFinite(size) || size < 0) {
      throw new AppError("E_ARCHIVE_CORRUPT", "Chunked HTTP body has an invalid chunk size.", {
        details: { stage: "snapshot" },
      });
    }
    pos = lineEnd + 2;
    if (size === 0) {
      break;
    }
    if (pos + size > body.length) {
      throw new AppError("E_ARCHIVE_CORRUPT", "Chunked HTTP body is truncated.", {
        details: { stage: "snapshot" },
      });
    }
    chunks.push(body.subarray(pos, pos + size));
    pos += size;
    if (body.subarray(pos, pos + 2).toString("latin1") === "\r\n") {
      pos += 2;
    }
  }
  return Buffer.concat(chunks);
}

function parseHttpHeaders(headerText: string): Record<string, string> {
  const headers: Record<string, string> = {};
  let lastKey: string | null = null;
  for (const line of headerText.split(/\r?\n/).slice(1)) {
    if (/^[ \t]/.test(line) && lastKey) {
      headers[lastKey] = `${headers[lastKey] ?? ""} ${line.trim()}`;
      continue;
    }
    const colon = line.indexOf(":");
    if (colon <= 0) {
      continue;
    }
    const key = line.slice(0, colon).trim().toLowerCase();
    const value = line.slice(colon + 1).trim();
    headers[key] = headers[key] !== undefined ? `${headers[key]}, ${value}` : value;
    lastKey = key;
  }
  return headers;
}

function mediaType(contentType: string | undefined): string | null {
  if (!contentType) {
    return null;
  }
  const value = contentType.split(";")[0]?.trim().toLowerCase() ?? "";
  return value.length > 0 ? value : null;
}

function sanitizeHeaders(headers: Record<string, string>): Record<string, string> {
  const out: Record<string, string> = {};
  let count = 0;
  for (const [key, value] of Object.entries(headers)) {
    if (count >= 64) {
      break;
    }
    const cleanKey = key.toLowerCase().replace(/[\u0000-\u001f\u007f]/g, "");
    const cleanValue = value.replace(/[\u0000-\u001f\u007f]/g, " ").trim().slice(0, 1024);
    if (cleanKey.length === 0) {
      continue;
    }
    out[cleanKey] = cleanValue;
    count += 1;
  }
  return out;
}

export async function extractSnapshotFromArchive(
  archivePath: string,
  format: ArchiveFormat,
  row: SnapshotRow,
  options: { maxBodyBytes: number; limitName: string },
): Promise<ExtractedSnapshot> {
  const recordBudget = options.maxBodyBytes + RECORD_OVERHEAD_BYTES;
  const rangeOptions = {
    maxBytes: recordBudget,
    limitName: options.limitName,
    maxBodyBytes: options.maxBodyBytes,
  };
  let recordBytes: Buffer;
  if (format === "warc") {
    recordBytes = await readRange(archivePath, row.offset, row.length, rangeOptions);
  } else if (format === "warc.gz") {
    const compressed = await readRange(archivePath, row.offset, row.length, rangeOptions);
    try {
      recordBytes = gunzipSync(compressed, { maxOutputLength: recordBudget });
    } catch (err) {
      if (isMaxOutputError(err)) {
        throw limitExceeded(options.limitName, options.maxBodyBytes, recordBudget);
      }
      throw new AppError("E_ARCHIVE_CORRUPT", `Gzip member at offset ${row.offset} could not be decoded: ${sanitizeMessage(String(err), 128)}`, {
        details: { stage: "snapshot", offset: row.offset },
      });
    }
  } else {
    if (!Number.isSafeInteger(row.offset) || row.offset < 0 || !Number.isSafeInteger(row.length) || row.length < 0) {
      throw new AppError("E_ARCHIVE_CORRUPT", "WACZ record range is invalid.", {
        details: { stage: "snapshot", offset: row.offset, length: row.length },
      });
    }
    if (row.offset + row.length > recordBudget) {
      throw limitExceeded(options.limitName, options.maxBodyBytes, row.offset + row.length);
    }
    const entry = await readZipEntry(
      archivePath,
      (name) => /^archive\/.*\.warc(\.gz)?$/i.test(name),
      { maxOutputBytes: recordBudget, limitName: options.limitName, maxBodyBytes: options.maxBodyBytes },
    );
    const inner = entry.data;
    const isGzip = /\.gz$/i.test(entry.name) || (inner.length >= 2 && inner[0] === 0x1f && inner[1] === 0x8b);
    if (row.offset + row.length > inner.length) {
      throw new AppError("E_ARCHIVE_CORRUPT", "WACZ record range exceeds the inner WARC file.", {
        details: { stage: "snapshot", offset: row.offset },
      });
    }
    const slice = inner.subarray(row.offset, row.offset + row.length);
    if (isGzip) {
      try {
        recordBytes = gunzipSync(slice, { maxOutputLength: recordBudget });
      } catch (err) {
        if (isMaxOutputError(err)) {
          throw limitExceeded(options.limitName, options.maxBodyBytes, recordBudget);
        }
        throw new AppError("E_ARCHIVE_CORRUPT", `WACZ gzip member at offset ${row.offset} could not be decoded: ${sanitizeMessage(String(err), 128)}`, {
          details: { stage: "snapshot", offset: row.offset },
        });
      }
    } else {
      recordBytes = Buffer.from(slice);
    }
  }

  const record = parseWarcRecord(recordBytes);
  const recordType = (record.headers["warc-type"] ?? row.record_type).toLowerCase();
  const url = record.headers["warc-target-uri"] ?? row.url;
  const recordId = record.headers["warc-record-id"] ?? row.record_id ?? null;
  const digest = record.headers["warc-payload-digest"] ?? row.digest ?? null;
  const surt = row.surt || computeSurt(url) || "";

  let httpStatus: number | null = null;
  let headers: Record<string, string> = {};
  let mime: string | null = row.mime;
  let bodyBytes: Buffer = record.payload;
  let decoded = true;
  let contentEncoding: string | null = null;

  if (recordType === "response") {
    const payload = record.payload;
    if (payload.subarray(0, 5).toString("latin1") === "HTTP/") {
      const end = findHeaderEnd(payload);
      if (!end) {
        throw new AppError("E_ARCHIVE_CORRUPT", "HTTP response headers are truncated.", {
          details: { stage: "snapshot" },
        });
      }
      const headerText = payload.subarray(0, end.index).toString("latin1");
      const statusLine = headerText.split(/\r?\n/)[0] ?? "";
      const statusMatch = /^HTTP\/\S+\s+(\d{3})/.exec(statusLine);
      httpStatus = statusMatch ? Number(statusMatch[1]) : null;
      headers = parseHttpHeaders(headerText);
      let body = payload.subarray(end.index + end.separatorLength);
      const transferEncoding = headers["transfer-encoding"]?.toLowerCase() ?? "";
      if (transferEncoding.includes("chunked")) {
        body = decodeChunked(body);
      }
      const encoding = headers["content-encoding"]?.trim().toLowerCase() ?? "";
      if (encoding === "" || encoding === "identity") {
        bodyBytes = body;
      } else if (encoding === "gzip" || encoding === "x-gzip") {
        try {
          bodyBytes = gunzipSync(body, { maxOutputLength: options.maxBodyBytes + 1 });
        } catch (err) {
          if (isMaxOutputError(err)) {
            throw limitExceeded(options.limitName, options.maxBodyBytes, options.maxBodyBytes + 1);
          }
          throw new AppError("E_ARCHIVE_CORRUPT", `HTTP gzip body could not be decoded: ${sanitizeMessage(String(err), 128)}`, {
            details: { stage: "snapshot" },
          });
        }
        contentEncoding = "gzip";
      } else if (encoding === "deflate") {
        try {
          bodyBytes = inflateSync(body, { maxOutputLength: options.maxBodyBytes + 1 });
        } catch (err) {
          if (isMaxOutputError(err)) {
            throw limitExceeded(options.limitName, options.maxBodyBytes, options.maxBodyBytes + 1);
          }
          try {
            bodyBytes = inflateRawSync(body, { maxOutputLength: options.maxBodyBytes + 1 });
          } catch (rawErr) {
            if (isMaxOutputError(rawErr)) {
              throw limitExceeded(options.limitName, options.maxBodyBytes, options.maxBodyBytes + 1);
            }
            throw new AppError("E_ARCHIVE_CORRUPT", `HTTP deflate body could not be decoded: ${sanitizeMessage(String(rawErr), 128)}`, {
              details: { stage: "snapshot" },
            });
          }
        }
        contentEncoding = "deflate";
      } else {
        bodyBytes = body;
        decoded = false;
        contentEncoding = encoding;
      }
      mime = row.mime ?? mediaType(headers["content-type"]);
    } else {
      bodyBytes = payload;
    }
  } else if (recordType === "resource") {
    const contentType = record.headers["content-type"];
    if (contentType) {
      headers = { "content-type": contentType };
    }
    mime = row.mime ?? mediaType(contentType);
    bodyBytes = record.payload;
  } else {
    bodyBytes = record.payload;
  }

  if (bodyBytes.length > options.maxBodyBytes) {
    throw limitExceeded(options.limitName, options.maxBodyBytes, bodyBytes.length);
  }

  return {
    url,
    surt,
    timestamp: row.timestamp,
    record_type: recordType,
    http_status: httpStatus,
    mime,
    record_id: recordId,
    offset: row.offset,
    length: row.length,
    digest,
    headers: sanitizeHeaders(headers),
    body_bytes: bodyBytes,
    decoded,
    content_encoding: contentEncoding,
  };
}
