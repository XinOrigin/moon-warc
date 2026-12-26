import { mkdir, rm } from "node:fs/promises";
import path from "node:path";
import type { ExecutionAdapter, IndexRecord } from "../adapter/types.js";
import { computeSurt } from "../archive.js";
import { requestHash } from "../canonical.js";
import type { ServerConfig } from "../config.js";
import { AppError, isAppError } from "../errors.js";
import type { Logger } from "../log.js";
import type { SnapshotRow, SqliteMetadataStore, SnapshotFilter, SnapshotSort } from "../store/sqlite.js";
import type { DecompressionBudget } from "./decompression.js";
import {
  authorizeArchive,
  ensureBlob,
  normalizeWarcTimestamp,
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

function toSnapshotRow(record: IndexRecord, archiveId: string): SnapshotRow {
  return {
    archive_id: archiveId,
    snapshot_id: record.snapshot_id,
    surt: record.surt,
    url: record.url,
    timestamp: normalizeWarcTimestamp(record.timestamp),
    record_type: record.record_type.toLowerCase(),
    http_status: record.status,
    mime: record.mime,
    digest: record.digest,
    offset: record.offset,
    length: record.length,
    record_id: record.record_id,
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
  private readonly indexBuilds = new Map<string, Promise<IndexStatus>>();

  constructor(
    private readonly store: SqliteMetadataStore,
    private readonly config: ServerConfig,
    private readonly adapter: ExecutionAdapter,
    private readonly clock: () => Date,
    private readonly logger: Logger,
    private readonly decompression: DecompressionBudget,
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
    const inFlight = this.indexBuilds.get(row.archive_id);
    if (inFlight !== undefined) {
      return inFlight;
    }
    const build = this.buildIndex(row.archive_id, ctx).finally(() => {
      this.indexBuilds.delete(row.archive_id);
    });
    this.indexBuilds.set(row.archive_id, build);
    return build;
  }

  private async buildIndex(archiveId: string, ctx: ServiceContext): Promise<IndexStatus> {
    const row = authorizeArchive(this.store.getArchive(archiveId), archiveId, ctx);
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
    const blobPath = await ensureBlob(this.config.homeDir, row.tenant_id, row.sha256);
    await this.decompression.consume(ctx.request_id, row.archive_id, blobPath, row.format, { signal: ctx.signal });
    const tmpDir = tmpDirFor(this.config.homeDir, ctx.tenant_id, ctx.request_id);
    await mkdir(tmpDir, { recursive: true, mode: 0o700 });
    const outPath = path.join(tmpDir, "index.jsonl");
    try {
      const output = await this.adapter.index(blobPath, outPath, row.archive_id, { signal: ctx.signal });
      if (output.records.length > this.config.maxRecords) {
        throw new AppError("E_LIMIT_EXCEEDED", `Snapshot index exceeds MAX_RECORDS (${this.config.maxRecords}).`, {
          details: { limit: "MAX_RECORDS", max: this.config.maxRecords, actual: output.records.length },
        });
      }
      const byId = new Map<string, SnapshotRow>();
      for (const record of output.records) {
        const parsed = toSnapshotRow(record, row.archive_id);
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
