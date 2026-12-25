import type { ExecutionAdapter, SnapshotOutput } from "../adapter/types.js";
import { computeSurt } from "../archive.js";
import type { ServerConfig } from "../config.js";
import { AppError, isAppError, sanitizeMessage } from "../errors.js";
import { sha256Prefixed } from "../ids.js";
import type { Logger } from "../log.js";
import { extractSnapshotFromArchive } from "../snapshot.js";
import type { ArchiveRow, SnapshotRow, SqliteMetadataStore } from "../store/sqlite.js";
import { authorizeArchive, ensureBlob, requireScope } from "./helpers.js";
import type { SearchServiceImpl } from "./search.js";
import type {
  CompareSnapshotsInput,
  ComparisonReport,
  GetSnapshotInput,
  ReplayService,
  ServiceContext,
  SnapshotBody,
  SnapshotDetail,
  SnapshotDetailSummary,
  SnapshotSelector,
} from "./types.js";

interface SnapshotContent {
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
  body: {
    bytes: Buffer;
    total_bytes: number;
    sha256: string;
    decoded: boolean;
    content_encoding: string | null;
    truncated: boolean;
  } | null;
}

const TEXTUAL_MIME_EXACT = new Set([
  "application/json",
  "application/xml",
  "application/javascript",
  "application/xhtml+xml",
  "application/x-javascript",
  "application/rss+xml",
  "application/atom+xml",
]);

function isTextualMime(mime: string | null): boolean {
  if (!mime) {
    return false;
  }
  const base = mime.split(";")[0]?.trim().toLowerCase() ?? "";
  return base.startsWith("text/") || TEXTUAL_MIME_EXACT.has(base);
}

function decodeUtf8Strict(bytes: Buffer): string | null {
  try {
    return new TextDecoder("utf-8", { fatal: true }).decode(bytes);
  } catch {
    return null;
  }
}

function trimUtf8Boundary(bytes: Buffer): Buffer {
  let end = bytes.length;
  let attempts = 0;
  while (end > 0 && attempts < 4) {
    try {
      new TextDecoder("utf-8", { fatal: true }).decode(bytes.subarray(0, end));
      return bytes.subarray(0, end);
    } catch {
      end -= 1;
      attempts += 1;
    }
  }
  return bytes.subarray(0, Math.max(0, end));
}

function truncateUtf8Bytes(text: string, maxBytes: number): { text: string; truncated: boolean } {
  const buffer = Buffer.from(text, "utf8");
  if (buffer.length <= maxBytes) {
    return { text, truncated: false };
  }
  if (maxBytes <= 0) {
    return { text: "", truncated: true };
  }
  const sliced = trimUtf8Boundary(buffer.subarray(0, maxBytes));
  return { text: sliced.toString("utf8"), truncated: true };
}

function mapCliSnapshot(output: SnapshotOutput, row: SnapshotRow): SnapshotContent {
  let body: SnapshotContent["body"] = null;
  if (output.body) {
    const encoding = output.body.encoding === "base64" ? "base64" : "utf8";
    const bytes = Buffer.from(output.body.data, encoding);
    body = {
      bytes,
      total_bytes: output.body.total_bytes,
      sha256: output.body.sha256,
      decoded: output.body.decoded,
      content_encoding: output.body.content_encoding,
      truncated: output.body.truncated,
    };
  }
  return {
    url: output.url ?? row.url,
    surt: output.surt ?? row.surt,
    timestamp: (output.timestamp ?? row.timestamp).padEnd(17, "0"),
    record_type: output.record_type ?? row.record_type,
    http_status: output.http_status ?? row.http_status,
    mime: output.mime ?? row.mime,
    record_id: output.record_id ?? row.record_id,
    offset: output.offset ?? row.offset,
    length: output.length ?? row.length,
    digest: output.digest ?? row.digest,
    headers: output.headers ?? {},
    body,
  };
}

function buildPreviewBody(
  content: SnapshotContent,
  maxBodyBytes: number,
  requestedEncoding: "auto" | "utf8" | "base64",
): SnapshotBody | null {
  if (!content.body) {
    return null;
  }
  const full = content.body;
  const slice = full.bytes.length > maxBodyBytes ? full.bytes.subarray(0, maxBodyBytes) : full.bytes;
  let encoding: "utf8" | "base64";
  if (requestedEncoding === "base64") {
    encoding = "base64";
  } else if (requestedEncoding === "utf8") {
    encoding = "utf8";
  } else {
    encoding = isTextualMime(content.mime) && decodeUtf8Strict(slice) !== null ? "utf8" : "base64";
  }
  let data: string;
  let bytesReturned: number;
  if (encoding === "utf8") {
    const trimmed = trimUtf8Boundary(slice);
    data = trimmed.toString("utf8");
    bytesReturned = trimmed.length;
  } else {
    data = slice.toString("base64");
    bytesReturned = slice.length;
  }
  const totalBytes = full.total_bytes;
  return {
    encoding,
    data,
    bytes: bytesReturned,
    total_bytes: totalBytes,
    sha256: full.sha256,
    truncated: full.truncated || bytesReturned < totalBytes,
    decoded: full.decoded,
    content_encoding: full.content_encoding,
  };
}

type DiffOp = { type: "equal" | "insert" | "delete"; line: string };

const MAX_MYERS_EDIT_DISTANCE = 1000;

function myersDiff(a: string[], b: string[]): DiffOp[] | null {
  const n = a.length;
  const m = b.length;
  if (n === 0 && m === 0) {
    return [];
  }
  const max = Math.min(n + m, MAX_MYERS_EDIT_DISTANCE);
  const v = new Map<number, number>();
  const trace: Array<Map<number, number>> = [];
  v.set(1, 0);
  for (let d = 0; d <= max; d += 1) {
    trace.push(new Map(v));
    for (let k = -d; k <= d; k += 2) {
      let x: number;
      if (k === -d || (k !== d && (v.get(k - 1) ?? 0) < (v.get(k + 1) ?? 0))) {
        x = v.get(k + 1) ?? 0;
      } else {
        x = (v.get(k - 1) ?? 0) + 1;
      }
      let y = x - k;
      while (x < n && y < m && a[x] === b[y]) {
        x += 1;
        y += 1;
      }
      v.set(k, x);
      if (x >= n && y >= m) {
        return backtrackDiff(trace, a, b, d);
      }
    }
  }
  return null;
}

function linearDiff(a: string[], b: string[]): DiffOp[] {
  let prefix = 0;
  while (prefix < a.length && prefix < b.length && a[prefix] === b[prefix]) {
    prefix += 1;
  }
  let suffix = 0;
  while (
    suffix < a.length - prefix &&
    suffix < b.length - prefix &&
    a[a.length - 1 - suffix] === b[b.length - 1 - suffix]
  ) {
    suffix += 1;
  }
  const ops: DiffOp[] = [];
  for (let i = 0; i < prefix; i += 1) {
    ops.push({ type: "equal", line: a[i] as string });
  }
  for (let i = prefix; i < a.length - suffix; i += 1) {
    ops.push({ type: "delete", line: a[i] as string });
  }
  for (let i = prefix; i < b.length - suffix; i += 1) {
    ops.push({ type: "insert", line: b[i] as string });
  }
  for (let i = a.length - suffix; i < a.length; i += 1) {
    ops.push({ type: "equal", line: a[i] as string });
  }
  return ops;
}

function backtrackDiff(trace: Array<Map<number, number>>, a: string[], b: string[], d: number): DiffOp[] {
  let x = a.length;
  let y = b.length;
  const ops: DiffOp[] = [];
  for (let depth = d; depth > 0; depth -= 1) {
    const v = trace[depth] as Map<number, number>;
    const k = x - y;
    let prevK: number;
    if (k === -depth || (k !== depth && (v.get(k - 1) ?? 0) < (v.get(k + 1) ?? 0))) {
      prevK = k + 1;
    } else {
      prevK = k - 1;
    }
    const prevX = v.get(prevK) ?? 0;
    const prevY = prevX - prevK;
    while (x > prevX && y > prevY) {
      ops.push({ type: "equal", line: a[x - 1] as string });
      x -= 1;
      y -= 1;
    }
    if (x === prevX) {
      ops.push({ type: "insert", line: b[y - 1] as string });
      y -= 1;
    } else {
      ops.push({ type: "delete", line: a[x - 1] as string });
      x -= 1;
    }
  }
  while (x > 0 && y > 0) {
    ops.push({ type: "equal", line: a[x - 1] as string });
    x -= 1;
    y -= 1;
  }
  return ops.reverse();
}

function buildUnifiedDiff(ops: DiffOp[], contextLines: number): string | null {
  const changeIndices: number[] = [];
  for (let i = 0; i < ops.length; i += 1) {
    if (ops[i]?.type !== "equal") {
      changeIndices.push(i);
    }
  }
  if (changeIndices.length === 0) {
    return null;
  }
  const ranges: Array<[number, number]> = [];
  for (const changeIndex of changeIndices) {
    const start = Math.max(0, changeIndex - contextLines);
    const end = Math.min(ops.length, changeIndex + contextLines + 1);
    const last = ranges[ranges.length - 1];
    if (last && start <= last[1]) {
      last[1] = Math.max(last[1], end);
    } else {
      ranges.push([start, end]);
    }
  }
  const oldBefore: number[] = new Array(ops.length + 1).fill(0);
  const newBefore: number[] = new Array(ops.length + 1).fill(0);
  for (let i = 0; i < ops.length; i += 1) {
    const op = ops[i] as DiffOp;
    oldBefore[i + 1] = (oldBefore[i] ?? 0) + (op.type === "insert" ? 0 : 1);
    newBefore[i + 1] = (newBefore[i] ?? 0) + (op.type === "delete" ? 0 : 1);
  }
  const lines: string[] = ["--- left", "+++ right"];
  for (const [start, end] of ranges) {
    const oldCount = (oldBefore[end] ?? 0) - (oldBefore[start] ?? 0);
    const newCount = (newBefore[end] ?? 0) - (newBefore[start] ?? 0);
    const oldStart = (oldBefore[start] ?? 0) + (oldCount === 0 ? 0 : 1);
    const newStart = (newBefore[start] ?? 0) + (newCount === 0 ? 0 : 1);
    lines.push(`@@ -${oldStart},${oldCount} +${newStart},${newCount} @@`);
    for (let i = start; i < end; i += 1) {
      const op = ops[i] as DiffOp;
      const prefix = op.type === "equal" ? " " : op.type === "insert" ? "+" : "-";
      lines.push(`${prefix}${op.line}`);
    }
  }
  return `${lines.join("\n")}\n`;
}

function tokenJaccard(left: string, right: string, ignoreWhitespace: boolean): number {
  const normalize = (text: string): string[] => {
    const source = ignoreWhitespace ? text.replace(/\s+/g, " ").trim() : text;
    return source.split(/\s+/).filter((token) => token.length > 0);
  };
  const leftTokens = new Set(normalize(left));
  const rightTokens = new Set(normalize(right));
  if (leftTokens.size === 0 && rightTokens.size === 0) {
    return 1;
  }
  let intersection = 0;
  for (const token of leftTokens) {
    if (rightTokens.has(token)) {
      intersection += 1;
    }
  }
  const union = leftTokens.size + rightTokens.size - intersection;
  if (union === 0) {
    return 1;
  }
  return Math.round((intersection / union) * 10_000) / 10_000;
}

function normalizeTextLines(text: string, ignoreWhitespace: boolean): string[] {
  const normalized = text.replace(/\r\n?/g, "\n");
  const lines = normalized.split("\n");
  if (!ignoreWhitespace) {
    return lines;
  }
  return lines.map((line) => line.replace(/\s+/g, " ").trim());
}

function formatSummaryValue(value: unknown): string {
  if (value === null || value === undefined) {
    return "null";
  }
  if (typeof value === "string") {
    return sanitizeMessage(value, 40);
  }
  if (typeof value === "number" || typeof value === "boolean") {
    return String(value);
  }
  return sanitizeMessage(JSON.stringify(value), 40);
}

export class ReplayServiceImpl implements ReplayService {
  constructor(
    private readonly store: SqliteMetadataStore,
    private readonly config: ServerConfig,
    private readonly adapter: ExecutionAdapter,
    private readonly search: SearchServiceImpl,
    private readonly clock: () => Date,
    private readonly logger: Logger,
  ) {}

  private async resolveSnapshot(
    selector: SnapshotSelector,
    ctx: ServiceContext,
  ): Promise<{ archive: ArchiveRow; snapshot: SnapshotRow }> {
    const hasSnapshot = selector.snapshot_id !== undefined;
    const hasUrl = selector.url !== undefined;
    if (hasSnapshot === hasUrl) {
      throw new AppError("E_INVALID_ARGUMENT", "Provide exactly one of snapshot_id or url.", {
        details: { field: "snapshot_id", reason: "exactly_one_selector" },
      });
    }
    if (selector.timestamp !== undefined && !hasUrl) {
      throw new AppError("E_INVALID_ARGUMENT", "timestamp requires url.", {
        details: { field: "timestamp", reason: "requires_url" },
      });
    }
    const archive = authorizeArchive(this.store.getArchive(selector.archive_id), selector.archive_id, ctx);
    await this.search.ensureIndex({ archive_id: archive.archive_id }, ctx);
    if (selector.snapshot_id !== undefined) {
      const snapshot = this.store.getSnapshot(archive.archive_id, selector.snapshot_id);
      if (!snapshot) {
        throw new AppError("E_NOT_FOUND", "Snapshot not found.", {
          details: { resource: "snapshot", id: selector.snapshot_id },
        });
      }
      return { archive, snapshot };
    }
    const url = selector.url as string;
    const surt = computeSurt(url);
    let range: { from: string; to: string } | null = null;
    if (selector.timestamp !== undefined) {
      if (selector.timestamp.length === 17) {
        range = { from: selector.timestamp, to: selector.timestamp };
      } else {
        range = {
          from: selector.timestamp.padEnd(17, "0"),
          to: selector.timestamp.padEnd(17, "9"),
        };
      }
    }
    const snapshot = this.store.findSnapshotByUrl(archive.archive_id, url, surt, range);
    if (!snapshot) {
      throw new AppError("E_NOT_FOUND", "Snapshot not found.", {
        details: { resource: "snapshot", id: url },
      });
    }
    return { archive, snapshot };
  }

  private async extractContent(
    archive: ArchiveRow,
    snapshot: SnapshotRow,
    options: {
      cliMaxBodyBytes: number;
      fallbackMaxBodyBytes: number;
      limitName: string;
      includeBody: boolean;
      bodyEncoding: "auto" | "utf8" | "base64";
      signal?: AbortSignal;
    },
  ): Promise<SnapshotContent> {
    const blobPath = await ensureBlob(this.config.homeDir, archive.tenant_id, archive.sha256);
    try {
      const output = await this.adapter.snapshot(
        {
          path: blobPath,
          snapshotId: snapshot.snapshot_id,
          archiveId: archive.archive_id,
          url: snapshot.url,
          timestamp: snapshot.timestamp,
          maxBodyBytes: options.includeBody ? options.cliMaxBodyBytes : 1,
          includeBody: options.includeBody,
          bodyEncoding: options.bodyEncoding,
        },
        { signal: options.signal },
      );
      return mapCliSnapshot(output, snapshot);
    } catch (err) {
      if (!(err instanceof AppError) || err.code !== "E_NOT_IMPLEMENTED") {
        throw err;
      }
      this.logger.debug("CLI snapshot unavailable; using engine fallback extractor", {
        archive_id: archive.archive_id,
        snapshot_id: snapshot.snapshot_id,
      });
    }
    const extracted = await extractSnapshotFromArchive(blobPath, archive.format, snapshot, {
      maxBodyBytes: options.fallbackMaxBodyBytes,
      limitName: options.limitName,
    });
    return {
      url: extracted.url,
      surt: extracted.surt,
      timestamp: extracted.timestamp,
      record_type: extracted.record_type,
      http_status: extracted.http_status,
      mime: extracted.mime,
      record_id: extracted.record_id,
      offset: extracted.offset,
      length: extracted.length,
      digest: extracted.digest,
      headers: extracted.headers,
      body: options.includeBody
        ? {
            bytes: extracted.body_bytes,
            total_bytes: extracted.body_bytes.length,
            sha256: sha256Prefixed(extracted.body_bytes),
            decoded: extracted.decoded,
            content_encoding: extracted.content_encoding,
            truncated: false,
          }
        : null,
    };
  }

  async getSnapshot(input: GetSnapshotInput, ctx: ServiceContext): Promise<SnapshotDetail> {
    requireScope(ctx, "read");
    const { archive, snapshot } = await this.resolveSnapshot(
      {
        archive_id: input.archive_id,
        snapshot_id: input.snapshot_id,
        url: input.url,
        timestamp: input.timestamp,
      },
      ctx,
    );
    const includeBody = input.include_body !== false;
    const maxBodyBytes = Math.min(
      Math.max(input.max_body_bytes ?? 131_072, 1),
      this.config.maxBodyPreviewBytes,
    );
    const bodyEncoding = input.body_encoding ?? "auto";
    const content = await this.extractContent(archive, snapshot, {
      cliMaxBodyBytes: includeBody ? maxBodyBytes : 1,
      fallbackMaxBodyBytes: this.config.maxSnapshotBodyBytes,
      limitName: "MAX_SNAPSHOT_BODY_BYTES",
      includeBody,
      bodyEncoding,
      signal: ctx.signal,
    });
    let body: SnapshotBody | null = null;
    if (includeBody && content.body) {
      if (content.body.truncated && content.body.total_bytes > this.config.maxSnapshotBodyBytes) {
        throw new AppError("E_LIMIT_EXCEEDED", "Snapshot body exceeds MAX_SNAPSHOT_BODY_BYTES.", {
          details: {
            limit: "MAX_SNAPSHOT_BODY_BYTES",
            max: this.config.maxSnapshotBodyBytes,
            actual: content.body.total_bytes,
          },
        });
      }
      body = buildPreviewBody(content, maxBodyBytes, bodyEncoding);
    }
    return {
      archive_id: archive.archive_id,
      snapshot_id: snapshot.snapshot_id,
      url: content.url,
      surt: content.surt,
      timestamp: content.timestamp,
      record_type: content.record_type,
      http_status: content.http_status,
      mime: content.mime,
      record_id: content.record_id,
      offset: content.offset,
      length: content.length,
      digest: content.digest,
      headers: content.headers,
      body,
    };
  }

  async compareSnapshots(input: CompareSnapshotsInput, ctx: ServiceContext): Promise<ComparisonReport> {
    requireScope(ctx, "read");
    const leftResolved = await this.resolveSnapshot(input.left, ctx);
    const rightResolved = await this.resolveSnapshot(input.right, ctx);
    const maxCompare = this.config.maxCompareBodyBytes;
    const leftContent = await this.extractContent(leftResolved.archive, leftResolved.snapshot, {
      cliMaxBodyBytes: maxCompare,
      fallbackMaxBodyBytes: maxCompare,
      limitName: "MAX_COMPARE_BODY_BYTES",
      includeBody: true,
      bodyEncoding: "base64",
      signal: ctx.signal,
    });
    const rightContent = await this.extractContent(rightResolved.archive, rightResolved.snapshot, {
      cliMaxBodyBytes: maxCompare,
      fallbackMaxBodyBytes: maxCompare,
      limitName: "MAX_COMPARE_BODY_BYTES",
      includeBody: true,
      bodyEncoding: "base64",
      signal: ctx.signal,
    });
    if (leftContent.body?.truncated || (leftContent.body?.total_bytes ?? 0) > maxCompare) {
      throw new AppError("E_LIMIT_EXCEEDED", "Left snapshot body exceeds MAX_COMPARE_BODY_BYTES.", {
        details: {
          limit: "MAX_COMPARE_BODY_BYTES",
          max: maxCompare,
          actual: leftContent.body?.total_bytes ?? 0,
        },
      });
    }
    if (rightContent.body?.truncated || (rightContent.body?.total_bytes ?? 0) > maxCompare) {
      throw new AppError("E_LIMIT_EXCEEDED", "Right snapshot body exceeds MAX_COMPARE_BODY_BYTES.", {
        details: {
          limit: "MAX_COMPARE_BODY_BYTES",
          max: maxCompare,
          actual: rightContent.body?.total_bytes ?? 0,
        },
      });
    }
    const leftBytes = leftContent.body?.bytes ?? Buffer.alloc(0);
    const rightBytes = rightContent.body?.bytes ?? Buffer.alloc(0);
    const leftSha = leftContent.body?.sha256 ?? sha256Prefixed(leftBytes);
    const rightSha = rightContent.body?.sha256 ?? sha256Prefixed(rightBytes);
    const leftSummary: SnapshotDetailSummary = {
      archive_id: leftResolved.archive.archive_id,
      snapshot_id: leftResolved.snapshot.snapshot_id,
      url: leftContent.url,
      timestamp: leftContent.timestamp,
      http_status: leftContent.http_status,
      mime: leftContent.mime,
      body_bytes: leftContent.body?.total_bytes ?? leftBytes.length,
      body_sha256: leftSha,
    };
    const rightSummary: SnapshotDetailSummary = {
      archive_id: rightResolved.archive.archive_id,
      snapshot_id: rightResolved.snapshot.snapshot_id,
      url: rightContent.url,
      timestamp: rightContent.timestamp,
      http_status: rightContent.http_status,
      mime: rightContent.mime,
      body_bytes: rightContent.body?.total_bytes ?? rightBytes.length,
      body_sha256: rightSha,
    };
    const headerFields = ["content-type", "content-language", "etag", "last-modified", "location"];
    const metadataFields: Array<{ field: string; left: unknown; right: unknown }> = [
      { field: "url", left: leftContent.url, right: rightContent.url },
      { field: "timestamp", left: leftContent.timestamp, right: rightContent.timestamp },
      { field: "http_status", left: leftContent.http_status, right: rightContent.http_status },
      { field: "mime", left: leftContent.mime, right: rightContent.mime },
      {
        field: "content_encoding",
        left: leftContent.body?.content_encoding ?? null,
        right: rightContent.body?.content_encoding ?? null,
      },
      ...headerFields.map((field) => ({
        field,
        left: leftContent.headers[field] ?? null,
        right: rightContent.headers[field] ?? null,
      })),
      { field: "body_bytes", left: leftSummary.body_bytes, right: rightSummary.body_bytes },
      { field: "body_sha256", left: leftSha, right: rightSha },
    ];
    const changed: Array<{ field: string; left: unknown; right: unknown }> = [];
    const unchanged: string[] = [];
    for (const entry of metadataFields) {
      if (JSON.stringify(entry.left) === JSON.stringify(entry.right)) {
        unchanged.push(entry.field);
      } else {
        changed.push(entry);
      }
    }
    const requestedMode = input.mode ?? "auto";
    const leftText = decodeUtf8Strict(leftBytes);
    const rightText = decodeUtf8Strict(rightBytes);
    const bothTextual = isTextualMime(leftContent.mime) && isTextualMime(rightContent.mime);
    let mode: "text" | "metadata";
    if (requestedMode === "metadata") {
      mode = "metadata";
    } else if (requestedMode === "text") {
      if (!bothTextual || leftText === null || rightText === null) {
        throw new AppError("E_INVALID_ARGUMENT", "mode=text requires textual MIME types and valid UTF-8 bodies.", {
          details: { field: "mode", reason: "non_text_body" },
        });
      }
      mode = "text";
    } else {
      mode = bothTextual && leftText !== null && rightText !== null ? "text" : "metadata";
    }
    const equal = leftSha === rightSha;
    let similarity: number | null = null;
    let linesAdded = 0;
    let linesRemoved = 0;
    let diff: string | null = null;
    let diffTruncated = false;
    if (mode === "text" && leftText !== null && rightText !== null) {
      const ignoreWhitespace = input.ignore_whitespace === true;
      const leftLines = normalizeTextLines(leftText, ignoreWhitespace);
      const rightLines = normalizeTextLines(rightText, ignoreWhitespace);
      const ops = myersDiff(leftLines, rightLines) ?? linearDiff(leftLines, rightLines);
      for (const op of ops) {
        if (op.type === "insert") linesAdded += 1;
        if (op.type === "delete") linesRemoved += 1;
      }
      const unified = buildUnifiedDiff(ops, Math.min(Math.max(input.context_lines ?? 3, 0), 10));
      if (unified !== null) {
        const maxDiffBytes = Math.min(
          Math.max(input.max_diff_bytes ?? 65_536, 0),
          this.config.maxDiffBytes,
        );
        const truncated = truncateUtf8Bytes(unified, maxDiffBytes);
        diff = truncated.text;
        diffTruncated = truncated.truncated;
      }
      similarity = tokenJaccard(leftText, rightText, ignoreWhitespace);
    }
    const summaryParts: string[] = [];
    for (const entry of changed.slice(0, 3)) {
      summaryParts.push(
        `${entry.field} changed ${formatSummaryValue(entry.left)} → ${formatSummaryValue(entry.right)}`,
      );
    }
    if (changed.length > 3) {
      summaryParts.push(`${changed.length - 3} more metadata field(s) changed`);
    }
    if (mode === "text") {
      summaryParts.push(`${linesAdded} lines added, ${linesRemoved} removed`);
      if (similarity !== null) {
        summaryParts.push(`similarity ${similarity}`);
      }
    } else {
      summaryParts.push(equal ? "bodies identical" : "bodies differ");
    }
    const summary = sanitizeMessage(summaryParts.join("; "), 512);
    return {
      left: leftSummary,
      right: rightSummary,
      metadata_diff: { changed, unchanged },
      body: {
        equal,
        mode,
        similarity,
        lines_added: linesAdded,
        lines_removed: linesRemoved,
        diff,
        diff_truncated: diffTruncated,
        left_sha256: leftSha,
        right_sha256: rightSha,
      },
      summary,
    };
  }

  async replayRemote(_input: unknown, _ctx: ServiceContext): Promise<never> {
    throw new AppError("E_NOT_IMPLEMENTED", "replayRemote is not exposed in v0.9 Week 2.", {
      details: { capability: "replay_remote", adapter: "cli" },
    });
  }
}

export { isAppError };
