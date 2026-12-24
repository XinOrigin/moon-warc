import { mkdir, rm, stat } from "node:fs/promises";
import path from "node:path";
import type { ExecutionAdapter } from "../adapter/types.js";
import { computeSurt } from "../archive.js";
import { requestHash } from "../canonical.js";
import type { ServerConfig } from "../config.js";
import { AppError, isAppError } from "../errors.js";
import { snapshotIdFor } from "../ids.js";
import type { Logger } from "../log.js";
import type { SnapshotRow, SqliteMetadataStore, SnapshotFilter, SnapshotSort } from "../store/sqlite.js";
import {
  authorizeArchive,
  blobPathFor,
  nowIso,
  requireScope,
  tmpDirFor,
} from "./helpers.js";
import type {
  IndexStatus,
  SearchService,
  SearchSnapshotsInput,
  ServiceContext,
  SnapshotPage,
  SnapshotSummary,
} from "./types.js";

interface CursorPayload {
  v: 1;
  a: string;
  f: string;
  s: SnapshotSort;
  i: string;
}

function encodeCursor(payload: CursorPayload): string {
  return Buffer.from(JSON.stringify(payload), "utf8").toString("base64url");
}

function decodeCursor(raw: string): CursorPayload {
  let parsed: unknown;
  try {
    parsed = JSON.parse(Buffer.from(raw, "base64url").toString("utf8"));
  } catch {
    throw new AppError("E_INVALID_ARGUMENT", "Cursor is malformed.", {
      details: { field: "cursor", reason: "malformed" },
    });
  }
  if (parsed === null || typeof parsed !== "object" || Array.isArray(parsed)) {
    throw new AppError("E_INVALID_ARGUMENT", "Cursor is malformed.", {
      details: { field: "cursor", reason: "malformed" },
    });
  }
  const payload = parsed as Partial<CursorPayload>;
  if (
    payload.v !== 1 ||
    typeof payload.a !== "string" ||
    typeof payload.f !== "string" ||
    (payload.s !== "surt_time" && payload.s !== "time_asc" && payload.s !== "time_desc") ||
    typeof payload.i !== "string"
  ) {
    throw new AppError("E_INVALID_ARGUMENT", "Cursor is invalid or has an unsupported version.", {
      details: { field: "cursor", reason: "invalid" },
    });
  }
  return payload as CursorPayload;
}

function normalizeFrom(value: string | undefined): string | undefined {
  return value === undefined ? undefined : value.padEnd(17, "0");
}

function normalizeTo(value: string | undefined): string | undefined {
  return value === undefined ? undefined : value.padEnd(17, "9");
}

function parseCdxjLine(line: string, archiveId: string): SnapshotRow {
  const match = /^(\S+)\s+(\d{4,17})\s+(\{.*\})$/.exec(line);
  if (!match) {
    throw new AppError("E_ARCHIVE_CORRUPT", "CDXJ index line is malformed.", {
      details: { stage: "index" },
    });
  }
  const surt = match[1] as string;
  const timestamp = (match[2] as string).padEnd(17, "0");
  let json: Record<string, unknown>;
  try {
    const parsed: unknown = JSON.parse(match[3] as string);
    if (parsed === null || typeof parsed !== "object" || Array.isArray(parsed)) {
      throw new Error("not an object");
    }
    json = parsed as Record<string, unknown>;
  } catch {
    throw new AppError("E_ARCHIVE_CORRUPT", "CDXJ index line contains invalid JSON.", {
      details: { stage: "index" },
    });
  }
  const offset = Number(json.offset);
  const length = Number(json.length);
  if (!Number.isInteger(offset) || offset < 0 || !Number.isInteger(length) || length < 0) {
    throw new AppError("E_ARCHIVE_CORRUPT", "CDXJ index line has invalid offset or length.", {
      details: { stage: "index" },
    });
  }
  const rawStatus = json.status;
  let httpStatus: number | null = null;
  if (rawStatus !== undefined && rawStatus !== null && rawStatus !== "") {
    const parsedStatus = Number(rawStatus);
    httpStatus = Number.isInteger(parsedStatus) ? parsedStatus : null;
  }
  const url = typeof json.url === "string" ? json.url : "";
  const recordType = typeof json["warc-type"] === "string" ? json["warc-type"].toLowerCase() : "response";
  return {
    archive_id: archiveId,
    snapshot_id: snapshotIdFor(archiveId, offset, length),
    surt,
    url,
    timestamp,
    record_type: recordType,
    http_status: httpStatus,
    mime: typeof json.mime === "string" ? json.mime : null,
    digest: typeof json.digest === "string" ? json.digest : null,
    offset,
    length,
    record_id: typeof json.record_id === "string" ? json.record_id : null,
  };
}

function toSummary(row: SnapshotRow): SnapshotSummary {
  return {
    snapshot_id: row.snapshot_id,
    url: row.url,
    surt: row.surt,
    timestamp: row.timestamp,
    record_type: row.record_type,
    http_status: row.http_status,
    mime: row.mime,
    digest: row.digest,
    offset: row.offset,
    length: row.length,
    record_id: row.record_id,
  };
}

export class SearchServiceImpl implements SearchService {
  constructor(
    private readonly store: SqliteMetadataStore,
    private readonly config: ServerConfig,
    private readonly adapter: ExecutionAdapter,
    private readonly clock: () => Date,
    private readonly logger: Logger,
  ) {}

  async ensureIndex(input: { archive_id: string }, ctx: ServiceContext): Promise<IndexStatus> {
    requireScope(ctx, "read");
    const row = authorizeArchive(this.store.getArchive(input.archive_id), input.archive_id, ctx);
    if (
      row.indexed_at !== null &&
      row.indexed_sha256 === row.sha256 &&
      row.indexed_records !== null
    ) {
      return {
        archive_id: row.archive_id,
        indexed: true,
        indexed_at: row.indexed_at,
        records: row.indexed_records,
        source_sha256: row.sha256,
      };
    }
    const blobPath = blobPathFor(this.config.homeDir, row.tenant_id, row.sha256);
    try {
      const info = await stat(blobPath);
      if (!info.isFile()) {
        throw new AppError("E_INTERNAL", "Archive blob is not a regular file.");
      }
    } catch (err) {
      if (err instanceof AppError) {
        throw err;
      }
      throw new AppError("E_INTERNAL", "Archive blob is missing from the managed store.");
    }
    const tmpDir = tmpDirFor(this.config.homeDir, ctx.tenant_id, ctx.request_id);
    await mkdir(tmpDir, { recursive: true, mode: 0o700 });
    const outPath = path.join(tmpDir, "index.cdxj");
    try {
      const output = await this.adapter.index(blobPath, outPath, { signal: ctx.signal });
      if (output.lines.length > this.config.maxRecords) {
        throw new AppError("E_LIMIT_EXCEEDED", `Snapshot index exceeds MAX_RECORDS (${this.config.maxRecords}).`, {
          details: { limit: "MAX_RECORDS", max: this.config.maxRecords, actual: output.lines.length },
        });
      }
      const byId = new Map<string, SnapshotRow>();
      for (const line of output.lines) {
        const parsed = parseCdxjLine(line, row.archive_id);
        byId.set(parsed.snapshot_id, parsed);
      }
      const rows = [...byId.values()];
      const indexedAt = nowIso(this.clock);
      this.store.replaceSnapshots(row.archive_id, rows, indexedAt, row.sha256);
      this.logger.info("snapshot index built", { archive_id: row.archive_id, records: rows.length });
      return {
        archive_id: row.archive_id,
        indexed: true,
        indexed_at: indexedAt,
        records: rows.length,
        source_sha256: row.sha256,
      };
    } catch (err) {
      if (isAppError(err)) {
        throw err;
      }
      throw new AppError("E_INTERNAL", err instanceof Error ? err.message : String(err));
    } finally {
      await rm(tmpDir, { recursive: true, force: true }).catch(() => undefined);
    }
  }

  async searchSnapshots(input: SearchSnapshotsInput, ctx: ServiceContext): Promise<SnapshotPage> {
    requireScope(ctx, "read");
    const row = authorizeArchive(this.store.getArchive(input.archive_id), input.archive_id, ctx);
    const indexStatus = await this.ensureIndex({ archive_id: row.archive_id }, ctx);
    const from = normalizeFrom(input.from);
    const to = normalizeTo(input.to);
    if (from !== undefined && to !== undefined && from > to) {
      throw new AppError("E_INVALID_ARGUMENT", "from must not be after to.", {
        details: { field: "from", reason: "from_after_to" },
      });
    }
    const sort: SnapshotSort = input.sort ?? "surt_time";
    const limit = Math.min(Math.max(input.limit ?? 100, 1), this.config.maxSearchLimit);
    const filter: SnapshotFilter = {
      url: input.url,
      url_prefix: input.url_prefix,
      surt_prefix: input.surt_prefix,
      text: input.text,
      from,
      to,
      mime: input.mime,
      status: input.status,
      record_type: input.record_type,
    };
    if (input.url !== undefined) {
      const surt = computeSurt(input.url);
      if (surt !== null) {
        filter.surt = surt;
      }
    }
    const filtersHash = requestHash({
      archive_id: row.archive_id,
      filters: {
        url: input.url ?? null,
        url_prefix: input.url_prefix ?? null,
        surt_prefix: input.surt_prefix ?? null,
        text: input.text ?? null,
        from: from ?? null,
        to: to ?? null,
        mime: input.mime ?? null,
        status: input.status ?? null,
        record_type: input.record_type ?? null,
      },
      sort,
    });
    let cursorKey: [string, string, string] | undefined;
    if (input.cursor !== undefined) {
      const payload = decodeCursor(input.cursor);
      if (payload.a !== row.archive_id || payload.f !== filtersHash || payload.s !== sort) {
        throw new AppError("E_INVALID_ARGUMENT", "Cursor does not match the current query.", {
          details: { field: "cursor", reason: "query_mismatch" },
        });
      }
      const cursorRow = this.store.getSnapshot(row.archive_id, payload.i);
      if (!cursorRow) {
        throw new AppError("E_INVALID_ARGUMENT", "Cursor references an unknown snapshot.", {
          details: { field: "cursor", reason: "unknown_snapshot" },
        });
      }
      cursorKey =
        sort === "surt_time"
          ? [cursorRow.surt, cursorRow.timestamp, cursorRow.snapshot_id]
          : [cursorRow.timestamp, cursorRow.surt, cursorRow.snapshot_id];
    }
    const rows = this.store.searchSnapshots({
      archiveId: row.archive_id,
      filter,
      sort,
      limit: limit + 1,
      cursorKey,
    });
    const hasMore = rows.length > limit;
    const pageRows = rows.slice(0, limit);
    const items = pageRows.map(toSummary);
    let nextCursor: string | null = null;
    if (hasMore && items.length > 0) {
      const last = items[items.length - 1] as SnapshotSummary;
      nextCursor = encodeCursor({ v: 1, a: row.archive_id, f: filtersHash, s: sort, i: last.snapshot_id });
    }
    const totalEstimate = this.store.countSnapshots({
      archiveId: row.archive_id,
      filter,
      sort,
      limit: 0,
    });
    return {
      archive_id: row.archive_id,
      items,
      next_cursor: nextCursor,
      has_more: hasMore,
      total_estimate: totalEstimate,
      index: {
        built_at: indexStatus.indexed_at ?? nowIso(this.clock),
        records: indexStatus.records ?? 0,
      },
    };
  }

  async getSnapshotRef(
    input: { archive_id: string; snapshot_id: string },
    ctx: ServiceContext,
  ): Promise<SnapshotSummary> {
    requireScope(ctx, "read");
    const row = authorizeArchive(this.store.getArchive(input.archive_id), input.archive_id, ctx);
    await this.ensureIndex({ archive_id: row.archive_id }, ctx);
    const snapshot = this.store.getSnapshot(row.archive_id, input.snapshot_id);
    if (!snapshot) {
      throw new AppError("E_NOT_FOUND", "Snapshot not found.", {
        details: { resource: "snapshot", id: input.snapshot_id },
      });
    }
    return toSummary(snapshot);
  }
}

export { encodeCursor, decodeCursor };
