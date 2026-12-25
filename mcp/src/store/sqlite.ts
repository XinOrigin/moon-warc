import { chmodSync, mkdirSync } from "node:fs";
import path from "node:path";
import type { DatabaseSync, StatementSync } from "node:sqlite";
import type { ArchiveFormat } from "../archive.js";
import { AppError } from "../errors.js";
import { MIGRATIONS } from "./migrations.js";

export type Visibility = "private" | "tenant";
export type RetentionClass = "ephemeral" | "standard" | "pinned";
export type JobState =
  | "queued"
  | "running"
  | "cancelling"
  | "interrupted"
  | "succeeded"
  | "failed"
  | "cancelled";

export interface ArchiveRow {
  archive_id: string;
  tenant_id: string;
  owner_agent_id: string;
  visibility: Visibility;
  sha256: string;
  size_bytes: number;
  format: ArchiveFormat;
  source_kind: "path" | "url";
  source_json: string;
  title: string | null;
  metadata_json: string;
  indexed_at: string | null;
  indexed_sha256: string | null;
  indexed_records: number | null;
  created_at: string;
  deleted_at: string | null;
}

export interface SnapshotRow {
  archive_id: string;
  snapshot_id: string;
  surt: string;
  url: string;
  timestamp: string;
  record_type: string;
  http_status: number | null;
  mime: string | null;
  digest: string | null;
  offset: number;
  length: number;
  record_id: string | null;
}

export interface JobRow {
  job_id: string;
  tenant_id: string;
  agent_id: string;
  tool_name: string;
  archive_id: string | null;
  state: JobState;
  attempt: number;
  max_attempts: number;
  priority: number;
  progress_json: string;
  request_json: string;
  request_hash: string;
  idempotency_key: string | null;
  checkpoint_json: string | null;
  result_json: string | null;
  error_json: string | null;
  cancel_requested_at: string | null;
  cancel_reason: string | null;
  lease_owner: string | null;
  lease_expires_at: string | null;
  heartbeat_at: string | null;
  created_at: string;
  started_at: string | null;
  updated_at: string;
  finished_at: string | null;
}

export interface JobAttemptRow {
  job_id: string;
  attempt: number;
  state: string;
  worker_id: string | null;
  started_at: string;
  finished_at: string | null;
  error_json: string | null;
}

export interface ArtifactRow {
  artifact_id: string;
  tenant_id: string;
  agent_id: string;
  job_id: string | null;
  archive_id: string | null;
  kind: string;
  media_type: string;
  encoding: "identity" | "gzip";
  filename: string;
  storage_key: string;
  size_bytes: number;
  sha256: string;
  retention_class: RetentionClass;
  visibility: Visibility;
  partial: number;
  provenance_json: string;
  created_at: string;
  expires_at: string | null;
  deleted_at: string | null;
}

export interface IdempotencyRow {
  tenant_id: string;
  agent_id: string;
  tool_name: string;
  idempotency_key: string;
  request_hash: string;
  job_id: string | null;
  response_json: string | null;
  created_at: string;
  expires_at: string;
}

export interface TokenRow {
  token_id: string;
  token_hash: string;
  tenant_id: string;
  agent_id: string;
  scopes: string;
  created_at: string;
  expires_at: string | null;
  revoked_at: string | null;
  last_used_at: string | null;
}

export interface TenantRow {
  tenant_id: string;
  display_name: string | null;
  quota_bytes: number;
  created_at: string;
}

export interface AgentRow {
  tenant_id: string;
  agent_id: string;
  display_name: string | null;
  quota_bytes: number;
  created_at: string;
}

export interface AuditRow {
  event_id: string;
  tenant_id: string;
  agent_id: string;
  request_id: string | null;
  tool_name: string | null;
  action: string;
  target_type: string | null;
  target_id: string | null;
  outcome: string;
  error_code: string | null;
  detail_json: string | null;
  created_at: string;
}

export interface SnapshotFilter {
  url?: string;
  surt?: string;
  url_prefix?: string;
  surt_prefix?: string;
  text?: string;
  from?: string;
  to?: string;
  mime?: string;
  status?: number;
  record_type?: string;
}

export type SnapshotSort = "surt_time" | "time_asc" | "time_desc";

export interface SnapshotQuery {
  archiveId: string;
  filter: SnapshotFilter;
  sort: SnapshotSort;
  limit: number;
  cursorKey?: [string, string, string];
}

function prefixCondition(column: string, prefix: string, params: unknown[]): string {
  if (prefix.length === 0) {
    return "1 = 1";
  }
  const last = prefix.charCodeAt(prefix.length - 1);
  if (last < 0xffff) {
    const upper = `${prefix.slice(0, -1)}${String.fromCharCode(last + 1)}`;
    params.push(prefix, upper);
    return `(${column} >= ? AND ${column} < ?)`;
  }
  const escaped = prefix.replace(/[\\%_]/g, (ch) => `\\${ch}`);
  params.push(`${escaped}%`);
  return `(${column} LIKE ? ESCAPE '\\')`;
}

function buildSnapshotWhere(query: SnapshotQuery, includeCursor: boolean): { sql: string; params: unknown[] } {
  const params: unknown[] = [query.archiveId];
  const clauses: string[] = ["archive_id = ?"];
  const { filter } = query;
  if (filter.url !== undefined) {
    if (filter.surt !== undefined) {
      clauses.push("(surt = ? OR url = ?)");
      params.push(filter.surt, filter.url);
    } else {
      clauses.push("url = ?");
      params.push(filter.url);
    }
  }
  if (filter.url_prefix !== undefined) {
    clauses.push(prefixCondition("url", filter.url_prefix, params));
  }
  if (filter.surt_prefix !== undefined) {
    clauses.push(prefixCondition("surt", filter.surt_prefix, params));
  }
  if (filter.text !== undefined) {
    clauses.push("mw_contains_ci(url, ?) = 1");
    params.push(filter.text);
  }
  if (filter.from !== undefined) {
    clauses.push("timestamp >= ?");
    params.push(filter.from);
  }
  if (filter.to !== undefined) {
    clauses.push("timestamp <= ?");
    params.push(filter.to);
  }
  if (filter.mime !== undefined) {
    if (filter.mime.endsWith("*")) {
      clauses.push(prefixCondition("mime", filter.mime.slice(0, -1), params));
    } else {
      clauses.push("mime = ?");
      params.push(filter.mime);
    }
  }
  if (filter.status !== undefined) {
    clauses.push("http_status = ?");
    params.push(filter.status);
  }
  if (filter.record_type !== undefined) {
    clauses.push("record_type = ?");
    params.push(filter.record_type);
  }
  if (includeCursor && query.cursorKey) {
    const [a, b, c] = query.cursorKey;
    if (query.sort === "surt_time") {
      clauses.push("(surt > ? OR (surt = ? AND (timestamp > ? OR (timestamp = ? AND snapshot_id > ?))))");
      params.push(a, a, b, b, c);
    } else if (query.sort === "time_asc") {
      clauses.push("(timestamp > ? OR (timestamp = ? AND (surt > ? OR (surt = ? AND snapshot_id > ?))))");
      params.push(a, a, b, b, c);
    } else {
      clauses.push("(timestamp < ? OR (timestamp = ? AND (surt < ? OR (surt = ? AND snapshot_id < ?))))");
      params.push(a, a, b, b, c);
    }
  }
  return { sql: clauses.join(" AND "), params };
}

function orderBy(sort: SnapshotSort): string {
  if (sort === "surt_time") {
    return "surt ASC, timestamp ASC, snapshot_id ASC";
  }
  if (sort === "time_asc") {
    return "timestamp ASC, surt ASC, snapshot_id ASC";
  }
  return "timestamp DESC, surt DESC, snapshot_id DESC";
}

export class SqliteMetadataStore {
  private readonly statements = new Map<string, StatementSync>();
  private txDepth = 0;

  private constructor(
    private readonly db: DatabaseSync,
    readonly dbPath: string,
  ) {}

  static async open(dbPath: string): Promise<SqliteMetadataStore> {
    let sqlite: typeof import("node:sqlite");
    try {
      sqlite = await import("node:sqlite");
    } catch (err) {
      throw new AppError(
        "E_INTERNAL",
        `node:sqlite is unavailable on Node ${process.version}. moon-warc MCP requires Node.js >= 22.13 (or --experimental-sqlite on Node 22.5-22.12).`,
        { cause: err },
      );
    }
    if (dbPath !== ":memory:") {
      mkdirSync(path.dirname(dbPath), { recursive: true, mode: 0o700 });
    }
    const db = new sqlite.DatabaseSync(dbPath);
    const store = new SqliteMetadataStore(db, dbPath);
    store.configure();
    store.migrate();
    store.restrictFilePermissions();
    return store;
  }

  private configure(): void {
    this.db.exec("PRAGMA journal_mode = WAL;");
    this.db.exec("PRAGMA foreign_keys = ON;");
    this.db.exec("PRAGMA busy_timeout = 5000;");
    this.db.exec("PRAGMA synchronous = NORMAL;");
    this.db.exec("PRAGMA temp_store = MEMORY;");
    this.db.function("mw_contains_ci", { deterministic: true }, (haystack, needle) =>
      String(haystack ?? "").toLocaleLowerCase().includes(String(needle ?? "").toLocaleLowerCase()) ? 1 : 0,
    );
  }

  private restrictFilePermissions(): void {
    if (this.dbPath === ":memory:") {
      return;
    }
    for (const file of [this.dbPath, `${this.dbPath}-wal`, `${this.dbPath}-shm`]) {
      try {
        chmodSync(file, 0o600);
      } catch {
        // WAL/SHM files may not exist yet; they are chmod-ed on the next open.
      }
    }
  }

  private migrate(): void {
    this.db.exec("CREATE TABLE IF NOT EXISTS schema_migrations (version INTEGER PRIMARY KEY, applied_at TEXT NOT NULL);");
    const row = this.db.prepare("SELECT COALESCE(MAX(version), 0) AS version FROM schema_migrations").get() as
      | { version: number }
      | undefined;
    let current = row?.version ?? 0;
    for (const migration of MIGRATIONS) {
      if (migration.version <= current) {
        continue;
      }
      this.transaction(() => {
        this.db.exec(migration.sql);
        this.db
          .prepare("INSERT INTO schema_migrations (version, applied_at) VALUES (?, ?)")
          .run(migration.version, new Date().toISOString());
      });
      current = migration.version;
    }
  }

  close(): void {
    this.statements.clear();
    this.db.close();
  }

  private stmt(sql: string): StatementSync {
    let statement = this.statements.get(sql);
    if (!statement) {
      statement = this.db.prepare(sql);
      this.statements.set(sql, statement);
    }
    return statement;
  }

  transaction<T>(fn: () => T): T {
    if (this.txDepth > 0) {
      return fn();
    }
    this.db.exec("BEGIN IMMEDIATE");
    this.txDepth += 1;
    try {
      const result = fn();
      this.db.exec("COMMIT");
      return result;
    } catch (err) {
      try {
        this.db.exec("ROLLBACK");
      } catch {
        // Ignore rollback errors.
      }
      throw err;
    } finally {
      this.txDepth -= 1;
    }
  }

  ensureAgent(
    tenantId: string,
    agentId: string,
    now: string,
    quotas?: { tenantQuotaBytes?: number; agentQuotaBytes?: number },
  ): void {
    const tenantQuota = quotas?.tenantQuotaBytes ?? 10 * 1024 * 1024 * 1024;
    const agentQuota = quotas?.agentQuotaBytes ?? 4 * 1024 * 1024 * 1024;
    this.transaction(() => {
      this.stmt(
        "INSERT OR IGNORE INTO tenants (tenant_id, display_name, quota_bytes, created_at) VALUES (?, NULL, ?, ?)",
      ).run(tenantId, tenantQuota, now);
      this.stmt(
        "INSERT OR IGNORE INTO agents (tenant_id, agent_id, display_name, quota_bytes, created_at) VALUES (?, ?, NULL, ?, ?)",
      ).run(tenantId, agentId, agentQuota, now);
    });
  }

  getTenant(tenantId: string): TenantRow | null {
    const row = this.stmt("SELECT * FROM tenants WHERE tenant_id = ?").get(tenantId) as TenantRow | undefined;
    return row ? { ...row } : null;
  }

  getAgent(tenantId: string, agentId: string): AgentRow | null {
    const row = this.stmt("SELECT * FROM agents WHERE tenant_id = ? AND agent_id = ?").get(tenantId, agentId) as
      | AgentRow
      | undefined;
    return row ? { ...row } : null;
  }

  tenantUsageBytes(tenantId: string): number {
    const blobs = this.stmt("SELECT COALESCE(SUM(size_bytes), 0) AS total FROM blobs WHERE tenant_id = ? AND refcount > 0").get(tenantId) as
      | { total: number }
      | undefined;
    const artifacts = this.stmt(
      "SELECT COALESCE(SUM(size_bytes), 0) AS total FROM artifacts WHERE tenant_id = ? AND deleted_at IS NULL",
    ).get(tenantId) as { total: number } | undefined;
    return Number(blobs?.total ?? 0) + Number(artifacts?.total ?? 0);
  }

  agentUsageBytes(tenantId: string, agentId: string): number {
    const archives = this.stmt(
      "SELECT COALESCE(SUM(size_bytes), 0) AS total FROM archives WHERE tenant_id = ? AND owner_agent_id = ? AND deleted_at IS NULL",
    ).get(tenantId, agentId) as { total: number } | undefined;
    const artifacts = this.stmt(
      "SELECT COALESCE(SUM(size_bytes), 0) AS total FROM artifacts WHERE tenant_id = ? AND agent_id = ? AND deleted_at IS NULL",
    ).get(tenantId, agentId) as { total: number } | undefined;
    return Number(archives?.total ?? 0) + Number(artifacts?.total ?? 0);
  }

  countActiveJobs(tenantId: string, agentId?: string): number {
    const row =
      agentId === undefined
        ? (this.stmt(
            "SELECT COUNT(*) AS count FROM jobs WHERE tenant_id = ? AND state IN ('queued', 'running', 'cancelling')",
          ).get(tenantId) as { count: number } | undefined)
        : (this.stmt(
            "SELECT COUNT(*) AS count FROM jobs WHERE tenant_id = ? AND agent_id = ? AND state IN ('queued', 'running', 'cancelling')",
          ).get(tenantId, agentId) as { count: number } | undefined);
    return Number(row?.count ?? 0);
  }

  insertToken(row: TokenRow): void {
    this.stmt(
      `INSERT INTO tokens (token_id, token_hash, tenant_id, agent_id, scopes, created_at, expires_at, revoked_at, last_used_at)
       VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)`,
    ).run(
      row.token_id,
      row.token_hash,
      row.tenant_id,
      row.agent_id,
      row.scopes,
      row.created_at,
      row.expires_at,
      row.revoked_at,
      row.last_used_at,
    );
  }

  getTokenByHash(tokenHash: string): TokenRow | null {
    const row = this.stmt("SELECT * FROM tokens WHERE token_hash = ?").get(tokenHash) as TokenRow | undefined;
    return row ? { ...row } : null;
  }

  getTokenById(tokenId: string): TokenRow | null {
    const row = this.stmt("SELECT * FROM tokens WHERE token_id = ?").get(tokenId) as TokenRow | undefined;
    return row ? { ...row } : null;
  }

  updateTokenBinding(tokenId: string, tenantId: string, agentId: string, scopes: string): void {
    this.stmt("UPDATE tokens SET tenant_id = ?, agent_id = ?, scopes = ? WHERE token_id = ?").run(
      tenantId,
      agentId,
      scopes,
      tokenId,
    );
  }

  listTokens(tenantId?: string): TokenRow[] {
    const rows =
      tenantId === undefined
        ? (this.stmt("SELECT * FROM tokens ORDER BY created_at ASC, token_id ASC").all() as unknown as TokenRow[])
        : (this.stmt("SELECT * FROM tokens WHERE tenant_id = ? ORDER BY created_at ASC, token_id ASC").all(
            tenantId,
          ) as unknown as TokenRow[]);
    return rows.map((row) => ({ ...row }));
  }

  revokeToken(tokenId: string, revokedAt: string): boolean {
    const result = this.stmt("UPDATE tokens SET revoked_at = ? WHERE token_id = ? AND revoked_at IS NULL").run(
      revokedAt,
      tokenId,
    );
    return Number(result.changes) > 0;
  }

  touchToken(tokenId: string, now: string): void {
    this.stmt("UPDATE tokens SET last_used_at = ? WHERE token_id = ?").run(now, tokenId);
  }

  getArchive(archiveId: string): ArchiveRow | null {
    const row = this.stmt("SELECT * FROM archives WHERE archive_id = ?").get(archiveId) as ArchiveRow | undefined;
    return row ? { ...row } : null;
  }

  findArchiveByContent(
    tenantId: string,
    ownerAgentId: string,
    sha256: string,
    sizeBytes: number,
  ): ArchiveRow | null {
    const row = this.stmt(
      "SELECT * FROM archives WHERE tenant_id = ? AND owner_agent_id = ? AND sha256 = ? AND size_bytes = ? AND deleted_at IS NULL",
    ).get(tenantId, ownerAgentId, sha256, sizeBytes) as ArchiveRow | undefined;
    return row ? { ...row } : null;
  }

  findDeletedArchiveByContent(
    tenantId: string,
    ownerAgentId: string,
    sha256: string,
    sizeBytes: number,
  ): ArchiveRow | null {
    const row = this.stmt(
      "SELECT * FROM archives WHERE tenant_id = ? AND owner_agent_id = ? AND sha256 = ? AND size_bytes = ? AND deleted_at IS NOT NULL ORDER BY deleted_at DESC LIMIT 1",
    ).get(tenantId, ownerAgentId, sha256, sizeBytes) as ArchiveRow | undefined;
    return row ? { ...row } : null;
  }

  restoreArchive(row: ArchiveRow): void {
    this.stmt(
      `UPDATE archives SET visibility = ?, format = ?, source_kind = ?, source_json = ?, title = ?,
        metadata_json = ?, indexed_at = ?, indexed_sha256 = ?, indexed_records = ?, created_at = ?, deleted_at = ?
       WHERE archive_id = ?`,
    ).run(
      row.visibility,
      row.format,
      row.source_kind,
      row.source_json,
      row.title,
      row.metadata_json,
      row.indexed_at,
      row.indexed_sha256,
      row.indexed_records,
      row.created_at,
      row.deleted_at,
      row.archive_id,
    );
  }

  insertArchive(row: ArchiveRow): void {
    this.stmt(
      `INSERT INTO archives (
        archive_id, tenant_id, owner_agent_id, visibility, sha256, size_bytes, format,
        source_kind, source_json, title, metadata_json, indexed_at, indexed_sha256,
        indexed_records, created_at, deleted_at
      ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)`,
    ).run(
      row.archive_id,
      row.tenant_id,
      row.owner_agent_id,
      row.visibility,
      row.sha256,
      row.size_bytes,
      row.format,
      row.source_kind,
      row.source_json,
      row.title,
      row.metadata_json,
      row.indexed_at,
      row.indexed_sha256,
      row.indexed_records,
      row.created_at,
      row.deleted_at,
    );
  }

  updateArchiveIndex(archiveId: string, indexedAt: string, indexedSha256: string, records: number): void {
    this.stmt(
      "UPDATE archives SET indexed_at = ?, indexed_sha256 = ?, indexed_records = ? WHERE archive_id = ?",
    ).run(indexedAt, indexedSha256, records, archiveId);
  }

  listArchives(
    tenantId: string,
    agentId: string,
    visibility: "private" | "tenant" | "all",
    limit: number,
    cursorKey?: [string, string],
  ): ArchiveRow[] {
    const params: unknown[] = [tenantId];
    let sql = "SELECT * FROM archives WHERE tenant_id = ? AND deleted_at IS NULL";
    if (visibility === "private") {
      sql += " AND owner_agent_id = ?";
      params.push(agentId);
    } else if (visibility === "tenant") {
      sql += " AND visibility = 'tenant'";
    } else {
      sql += " AND (owner_agent_id = ? OR visibility = 'tenant')";
      params.push(agentId);
    }
    if (cursorKey) {
      sql += " AND (created_at < ? OR (created_at = ? AND archive_id > ?))";
      params.push(cursorKey[0], cursorKey[0], cursorKey[1]);
    }
    sql += " ORDER BY created_at DESC, archive_id ASC LIMIT ?";
    params.push(limit);
    const rows = this.db.prepare(sql).all(...(params as never[])) as unknown as ArchiveRow[];
    return rows.map((row) => ({ ...row }));
  }

  softDeleteArchive(archiveId: string, deletedAt: string): void {
    this.stmt("UPDATE archives SET deleted_at = ? WHERE archive_id = ? AND deleted_at IS NULL").run(
      deletedAt,
      archiveId,
    );
  }

  hasArchiveReference(tenantId: string, sha256: string): boolean {
    const row = this.stmt(
      "SELECT 1 AS present FROM archives WHERE tenant_id = ? AND sha256 = ? LIMIT 1",
    ).get(tenantId, sha256) as { present: number } | undefined;
    return row !== undefined;
  }

  ensureBlobRow(tenantId: string, sha256: string, sizeBytes: number, now: string): void {
    this.stmt(
      `INSERT INTO blobs (tenant_id, sha256, size_bytes, refcount, created_at)
       VALUES (?, ?, ?, 1, ?)
       ON CONFLICT(tenant_id, sha256) DO UPDATE SET size_bytes = excluded.size_bytes`,
    ).run(tenantId, sha256, sizeBytes, now);
  }

  upsertBlob(tenantId: string, sha256: string, sizeBytes: number, now: string): void {
    this.stmt(
      `INSERT INTO blobs (tenant_id, sha256, size_bytes, refcount, created_at)
       VALUES (?, ?, ?, 1, ?)
       ON CONFLICT(tenant_id, sha256) DO UPDATE SET refcount = refcount + 1`,
    ).run(tenantId, sha256, sizeBytes, now);
  }

  decrementBlobRefcount(tenantId: string, sha256: string): void {
    this.stmt(
      "UPDATE blobs SET refcount = CASE WHEN refcount > 0 THEN refcount - 1 ELSE 0 END WHERE tenant_id = ? AND sha256 = ?",
    ).run(tenantId, sha256);
  }

  replaceSnapshots(
    archiveId: string,
    rows: SnapshotRow[],
    indexedAt: string,
    indexedSha256: string,
  ): void {
    this.transaction(() => {
      this.stmt("DELETE FROM snapshots WHERE archive_id = ?").run(archiveId);
      const insert = this.stmt(
        `INSERT INTO snapshots (
          archive_id, snapshot_id, surt, url, timestamp, record_type, http_status,
          mime, digest, offset, length, record_id
        ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)`,
      );
      for (const row of rows) {
        insert.run(
          row.archive_id,
          row.snapshot_id,
          row.surt,
          row.url,
          row.timestamp,
          row.record_type,
          row.http_status,
          row.mime,
          row.digest,
          row.offset,
          row.length,
          row.record_id,
        );
      }
      this.updateArchiveIndex(archiveId, indexedAt, indexedSha256, rows.length);
    });
  }

  getSnapshot(archiveId: string, snapshotId: string): SnapshotRow | null {
    const row = this.stmt("SELECT * FROM snapshots WHERE archive_id = ? AND snapshot_id = ?").get(
      archiveId,
      snapshotId,
    ) as SnapshotRow | undefined;
    return row ? { ...row } : null;
  }

  findSnapshotByUrl(
    archiveId: string,
    url: string,
    surt: string | null,
    timestampRange: { from: string; to: string } | null,
  ): SnapshotRow | null {
    const params: unknown[] = [archiveId];
    let sql = "SELECT * FROM snapshots WHERE archive_id = ?";
    if (surt !== null) {
      sql += " AND (url = ? OR surt = ?)";
      params.push(url, surt);
    } else {
      sql += " AND url = ?";
      params.push(url);
    }
    sql += " AND record_type IN ('response', 'revisit', 'resource', 'conversion')";
    if (timestampRange) {
      sql += " AND timestamp >= ? AND timestamp <= ?";
      params.push(timestampRange.from, timestampRange.to);
    }
    sql += " ORDER BY timestamp DESC, offset DESC, snapshot_id DESC LIMIT 1";
    const row = this.db.prepare(sql).get(...(params as never[])) as SnapshotRow | undefined;
    return row ? { ...row } : null;
  }

  searchSnapshots(query: SnapshotQuery): SnapshotRow[] {
    const where = buildSnapshotWhere(query, true);
    const sql = `SELECT * FROM snapshots WHERE ${where.sql} ORDER BY ${orderBy(query.sort)} LIMIT ?`;
    const rows = this.db
      .prepare(sql)
      .all(...([...where.params, query.limit] as never[])) as unknown as SnapshotRow[];
    return rows.map((row) => ({ ...row }));
  }

  countSnapshots(query: SnapshotQuery): number {
    const where = buildSnapshotWhere(query, false);
    const row = this.db
      .prepare(`SELECT COUNT(*) AS count FROM snapshots WHERE ${where.sql}`)
      .get(...(where.params as never[])) as { count: number } | undefined;
    return row?.count ?? 0;
  }

  insertJob(row: JobRow): void {
    this.stmt(
      `INSERT INTO jobs (
        job_id, tenant_id, agent_id, tool_name, archive_id, state, attempt, max_attempts,
        priority, progress_json, request_json, request_hash, idempotency_key, checkpoint_json,
        result_json, error_json, cancel_requested_at, cancel_reason, lease_owner,
        lease_expires_at, heartbeat_at, created_at, started_at, updated_at, finished_at
      ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)`,
    ).run(
      row.job_id,
      row.tenant_id,
      row.agent_id,
      row.tool_name,
      row.archive_id,
      row.state,
      row.attempt,
      row.max_attempts,
      row.priority,
      row.progress_json,
      row.request_json,
      row.request_hash,
      row.idempotency_key,
      row.checkpoint_json,
      row.result_json,
      row.error_json,
      row.cancel_requested_at,
      row.cancel_reason,
      row.lease_owner,
      row.lease_expires_at,
      row.heartbeat_at,
      row.created_at,
      row.started_at,
      row.updated_at,
      row.finished_at,
    );
  }

  getJob(jobId: string): JobRow | null {
    const row = this.stmt("SELECT * FROM jobs WHERE job_id = ?").get(jobId) as JobRow | undefined;
    return row ? { ...row } : null;
  }

  listJobs(
    tenantId: string,
    agentId: string,
    state: JobState | undefined,
    limit: number,
    cursorKey?: [string, string],
  ): JobRow[] {
    const params: unknown[] = [tenantId, agentId];
    let sql = "SELECT * FROM jobs WHERE tenant_id = ? AND agent_id = ?";
    if (state !== undefined) {
      sql += " AND state = ?";
      params.push(state);
    }
    if (cursorKey) {
      sql += " AND (created_at < ? OR (created_at = ? AND job_id < ?))";
      params.push(cursorKey[0], cursorKey[0], cursorKey[1]);
    }
    sql += " ORDER BY created_at DESC, job_id DESC LIMIT ?";
    params.push(limit);
    const rows = this.db.prepare(sql).all(...(params as never[])) as unknown as JobRow[];
    return rows.map((row) => ({ ...row }));
  }

  updateJobIfState(
    jobId: string,
    expectedStates: JobState[],
    patch: Partial<
      Pick<
        JobRow,
        | "state"
        | "attempt"
        | "progress_json"
        | "checkpoint_json"
        | "result_json"
        | "error_json"
        | "cancel_requested_at"
        | "cancel_reason"
        | "lease_owner"
        | "lease_expires_at"
        | "heartbeat_at"
        | "started_at"
        | "updated_at"
        | "finished_at"
      >
    >,
  ): boolean {
    const entries = Object.entries(patch).filter(([, value]) => value !== undefined);
    if (entries.length === 0 || expectedStates.length === 0) {
      return false;
    }
    const assignments = entries.map(([key]) => `${key} = ?`).join(", ");
    const values = entries.map(([, value]) => value);
    const placeholders = expectedStates.map(() => "?").join(", ");
    const result = this.stmt(
      `UPDATE jobs SET ${assignments} WHERE job_id = ? AND state IN (${placeholders})`,
    ).run(...([...values, jobId, ...expectedStates] as never[]));
    return Number(result.changes) > 0;
  }

  updateJob(
    jobId: string,
    patch: Partial<
      Pick<
        JobRow,
        | "state"
        | "attempt"
        | "progress_json"
        | "checkpoint_json"
        | "result_json"
        | "error_json"
        | "cancel_requested_at"
        | "cancel_reason"
        | "lease_owner"
        | "lease_expires_at"
        | "heartbeat_at"
        | "started_at"
        | "updated_at"
        | "finished_at"
      >
    >,
  ): void {
    const entries = Object.entries(patch).filter(([, value]) => value !== undefined);
    if (entries.length === 0) {
      return;
    }
    const assignments = entries.map(([key]) => `${key} = ?`).join(", ");
    const values = entries.map(([, value]) => value);
    this.stmt(`UPDATE jobs SET ${assignments} WHERE job_id = ?`).run(...([...values, jobId] as never[]));
  }

  insertJobAttempt(row: JobAttemptRow): void {
    this.stmt(
      `INSERT INTO job_attempts (job_id, attempt, state, worker_id, started_at, finished_at, error_json)
       VALUES (?, ?, ?, ?, ?, ?, ?)`,
    ).run(row.job_id, row.attempt, row.state, row.worker_id, row.started_at, row.finished_at, row.error_json);
  }

  listJobAttempts(jobId: string): JobAttemptRow[] {
    const rows = this.stmt("SELECT * FROM job_attempts WHERE job_id = ? ORDER BY attempt ASC").all(
      jobId,
    ) as unknown as JobAttemptRow[];
    return rows.map((row) => ({ ...row }));
  }

  updateJobAttempt(jobId: string, attempt: number, state: string, finishedAt: string, errorJson: string | null): void {
    this.stmt(
      "UPDATE job_attempts SET state = ?, finished_at = ?, error_json = ? WHERE job_id = ? AND attempt = ?",
    ).run(state, finishedAt, errorJson, jobId, attempt);
  }

  insertArtifact(row: ArtifactRow): void {
    this.stmt(
      `INSERT INTO artifacts (
        artifact_id, tenant_id, agent_id, job_id, archive_id, kind, media_type, encoding,
        filename, storage_key, size_bytes, sha256, retention_class, visibility, partial,
        provenance_json, created_at, expires_at, deleted_at
      ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)`,
    ).run(
      row.artifact_id,
      row.tenant_id,
      row.agent_id,
      row.job_id,
      row.archive_id,
      row.kind,
      row.media_type,
      row.encoding,
      row.filename,
      row.storage_key,
      row.size_bytes,
      row.sha256,
      row.retention_class,
      row.visibility,
      row.partial,
      row.provenance_json,
      row.created_at,
      row.expires_at,
      row.deleted_at,
    );
  }

  getArtifact(artifactId: string): ArtifactRow | null {
    const row = this.stmt("SELECT * FROM artifacts WHERE artifact_id = ?").get(artifactId) as
      | ArtifactRow
      | undefined;
    return row ? { ...row } : null;
  }

  listArtifactsByJob(jobId: string, now?: string): ArtifactRow[] {
    if (now === undefined) {
      const rows = this.stmt(
        "SELECT * FROM artifacts WHERE job_id = ? AND deleted_at IS NULL ORDER BY created_at ASC, artifact_id ASC",
      ).all(jobId) as unknown as ArtifactRow[];
      return rows.map((row) => ({ ...row }));
    }
    const rows = this.stmt(
      `SELECT * FROM artifacts WHERE job_id = ? AND deleted_at IS NULL
         AND (expires_at IS NULL OR expires_at > ?)
       ORDER BY created_at ASC, artifact_id ASC`,
    ).all(jobId, now) as unknown as ArtifactRow[];
    return rows.map((row) => ({ ...row }));
  }

  listPartialArtifactsByJob(jobId: string): ArtifactRow[] {
    const rows = this.stmt(
      "SELECT * FROM artifacts WHERE job_id = ? AND partial = 1 AND deleted_at IS NULL ORDER BY created_at ASC, artifact_id ASC",
    ).all(jobId) as unknown as ArtifactRow[];
    return rows.map((row) => ({ ...row }));
  }

  listArtifacts(filters: {
    tenantId: string;
    agentId: string;
    jobId?: string;
    archiveId?: string;
    kind?: string;
    now?: string;
    limit: number;
    cursorKey?: [string, string];
  }): ArtifactRow[] {
    const params: unknown[] = [filters.tenantId];
    const clauses = ["tenant_id = ?", "deleted_at IS NULL", "(agent_id = ? OR visibility = 'tenant')"];
    params.push(filters.agentId);
    if (filters.now !== undefined) {
      clauses.push("(expires_at IS NULL OR expires_at > ?)");
      params.push(filters.now);
    }
    if (filters.jobId !== undefined) {
      clauses.push("job_id = ?");
      params.push(filters.jobId);
    }
    if (filters.archiveId !== undefined) {
      clauses.push("archive_id = ?");
      params.push(filters.archiveId);
    }
    if (filters.kind !== undefined) {
      clauses.push("kind = ?");
      params.push(filters.kind);
    }
    if (filters.cursorKey) {
      clauses.push("(created_at > ? OR (created_at = ? AND artifact_id > ?))");
      params.push(filters.cursorKey[0], filters.cursorKey[0], filters.cursorKey[1]);
    }
    const rows = this.db
      .prepare(
        `SELECT * FROM artifacts WHERE ${clauses.join(" AND ")} ORDER BY created_at ASC, artifact_id ASC LIMIT ?`,
      )
      .all(...([...params, filters.limit] as never[])) as unknown as ArtifactRow[];
    return rows.map((row) => ({ ...row }));
  }

  commitJobArtifacts(jobId: string): void {
    this.stmt("UPDATE artifacts SET partial = 0 WHERE job_id = ? AND partial = 1").run(jobId);
  }

  markArtifactDeleted(artifactId: string, deletedAt: string): void {
    this.stmt("UPDATE artifacts SET deleted_at = ? WHERE artifact_id = ? AND deleted_at IS NULL").run(
      deletedAt,
      artifactId,
    );
  }

  listExpiredArtifacts(now: string, limit = 100): ArtifactRow[] {
    const rows = this.stmt(
      "SELECT * FROM artifacts WHERE deleted_at IS NULL AND expires_at IS NOT NULL AND expires_at <= ? ORDER BY expires_at ASC LIMIT ?",
    ).all(now, limit) as unknown as ArtifactRow[];
    return rows.map((row) => ({ ...row }));
  }

  getIdempotency(
    tenantId: string,
    agentId: string,
    toolName: string,
    key: string,
  ): IdempotencyRow | null {
    const row = this.stmt(
      "SELECT * FROM idempotency_keys WHERE tenant_id = ? AND agent_id = ? AND tool_name = ? AND idempotency_key = ?",
    ).get(tenantId, agentId, toolName, key) as IdempotencyRow | undefined;
    return row ? { ...row } : null;
  }

  putIdempotency(row: IdempotencyRow): void {
    this.stmt(
      `INSERT INTO idempotency_keys (
        tenant_id, agent_id, tool_name, idempotency_key, request_hash, job_id, response_json, created_at, expires_at
      ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
      ON CONFLICT(tenant_id, agent_id, tool_name, idempotency_key) DO UPDATE SET
        request_hash = excluded.request_hash,
        job_id = excluded.job_id,
        response_json = excluded.response_json,
        created_at = excluded.created_at,
        expires_at = excluded.expires_at`,
    ).run(
      row.tenant_id,
      row.agent_id,
      row.tool_name,
      row.idempotency_key,
      row.request_hash,
      row.job_id,
      row.response_json,
      row.created_at,
      row.expires_at,
    );
  }

  setIdempotencyResponse(
    tenantId: string,
    agentId: string,
    toolName: string,
    key: string,
    responseJson: string,
  ): void {
    this.stmt(
      "UPDATE idempotency_keys SET response_json = ? WHERE tenant_id = ? AND agent_id = ? AND tool_name = ? AND idempotency_key = ?",
    ).run(responseJson, tenantId, agentId, toolName, key);
  }

  deleteIdempotency(tenantId: string, agentId: string, toolName: string, key: string): void {
    this.stmt(
      "DELETE FROM idempotency_keys WHERE tenant_id = ? AND agent_id = ? AND tool_name = ? AND idempotency_key = ?",
    ).run(tenantId, agentId, toolName, key);
  }

  deleteExpiredIdempotency(now: string): number {
    const result = this.stmt("DELETE FROM idempotency_keys WHERE expires_at <= ?").run(now);
    return Number(result.changes);
  }

  insertAudit(row: AuditRow): void {
    this.stmt(
      `INSERT INTO audit_events (
        event_id, tenant_id, agent_id, request_id, tool_name, action, target_type,
        target_id, outcome, error_code, detail_json, created_at
      ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)`,
    ).run(
      row.event_id,
      row.tenant_id,
      row.agent_id,
      row.request_id,
      row.tool_name,
      row.action,
      row.target_type,
      row.target_id,
      row.outcome,
      row.error_code,
      row.detail_json,
      row.created_at,
    );
  }

  listAuditEvents(tenantId: string, limit = 100): AuditRow[] {
    const rows = this.stmt(
      "SELECT * FROM audit_events WHERE tenant_id = ? ORDER BY created_at DESC, event_id DESC LIMIT ?",
    ).all(tenantId, limit) as unknown as AuditRow[];
    return rows.map((row) => ({ ...row }));
  }

  reapExpiredLeases(now: string): number {
    return this.transaction(() => {
      const expired = this.db
        .prepare(
          "SELECT job_id, attempt FROM jobs WHERE state = 'running' AND lease_expires_at IS NOT NULL AND lease_expires_at < ?",
        )
        .all(now) as Array<{ job_id: string; attempt: number }>;
      for (const row of expired) {
        this.stmt(
          "UPDATE job_attempts SET state = 'interrupted', finished_at = ? WHERE job_id = ? AND attempt = ?",
        ).run(now, row.job_id, row.attempt);
      }
      const result = this.stmt(
        "UPDATE jobs SET state = 'interrupted', lease_owner = NULL, lease_expires_at = NULL, updated_at = ? WHERE state = 'running' AND lease_expires_at IS NOT NULL AND lease_expires_at < ?",
      ).run(now, now);
      return Number(result.changes);
    });
  }

  markStuckCancelling(now: string, cutoff: string): number {
    return this.transaction(() => {
      const stuck = this.db
        .prepare(
          "SELECT job_id, attempt FROM jobs WHERE state = 'cancelling' AND cancel_requested_at IS NOT NULL AND cancel_requested_at < ?",
        )
        .all(cutoff) as Array<{ job_id: string; attempt: number }>;
      for (const row of stuck) {
        this.stmt(
          "UPDATE job_attempts SET state = 'cancelled', finished_at = ? WHERE job_id = ? AND attempt = ?",
        ).run(now, row.job_id, row.attempt);
      }
      const result = this.stmt(
        "UPDATE jobs SET state = 'cancelled', lease_owner = NULL, lease_expires_at = NULL, finished_at = ?, updated_at = ? WHERE state = 'cancelling' AND cancel_requested_at IS NOT NULL AND cancel_requested_at < ?",
      ).run(now, now, cutoff);
      return Number(result.changes);
    });
  }

  deleteExpiredAudit(cutoff: string): number {
    const result = this.stmt("DELETE FROM audit_events WHERE created_at < ?").run(cutoff);
    return Number(result.changes);
  }

  claimJob(
    workerId: string,
    now: string,
    leaseExpiresAt: string,
    maxPerAgent: number,
    maxPerTenant: number,
    toolNames: string[],
  ): JobRow | null {
    if (toolNames.length === 0) {
      return null;
    }
    const placeholders = toolNames.map(() => "?").join(", ");
    return this.transaction(() => {
      const candidate = this.db
        .prepare(
          `SELECT j.* FROM jobs j
           WHERE j.state = 'queued'
             AND j.tool_name IN (${placeholders})
             AND (SELECT COUNT(*) FROM jobs r
                  WHERE r.state IN ('running', 'cancelling') AND r.tenant_id = j.tenant_id AND r.agent_id = j.agent_id) < ?
             AND (SELECT COUNT(*) FROM jobs r
                  WHERE r.state IN ('running', 'cancelling') AND r.tenant_id = j.tenant_id) < ?
           ORDER BY j.priority DESC, j.created_at ASC, j.job_id ASC
           LIMIT 1`,
        )
        .get(...([...toolNames, maxPerAgent, maxPerTenant] as never[])) as JobRow | undefined;
      if (!candidate) {
        return null;
      }
      const attempt = candidate.attempt + 1;
      const result = this.stmt(
        `UPDATE jobs
         SET state = 'running', attempt = attempt + 1, lease_owner = ?, lease_expires_at = ?,
             heartbeat_at = ?, started_at = COALESCE(started_at, ?), updated_at = ?
         WHERE job_id = ? AND state = 'queued'`,
      ).run(workerId, leaseExpiresAt, now, now, now, candidate.job_id);
      if (Number(result.changes) === 0) {
        return null;
      }
      this.insertJobAttempt({
        job_id: candidate.job_id,
        attempt,
        state: "running",
        worker_id: workerId,
        started_at: now,
        finished_at: null,
        error_json: null,
      });
      return this.getJob(candidate.job_id);
    });
  }

  hasQueuedJobs(toolNames: string[]): boolean {
    if (toolNames.length === 0) {
      return false;
    }
    const placeholders = toolNames.map(() => "?").join(", ");
    const row = this.db
      .prepare(`SELECT 1 AS present FROM jobs WHERE state = 'queued' AND tool_name IN (${placeholders}) LIMIT 1`)
      .get(...(toolNames as never[])) as { present: number } | undefined;
    return row !== undefined;
  }

  heartbeatJob(jobId: string, workerId: string, now: string, leaseExpiresAt: string): boolean {
    const result = this.stmt(
      `UPDATE jobs SET heartbeat_at = ?, lease_expires_at = ?, updated_at = ?
       WHERE job_id = ? AND lease_owner = ? AND state IN ('running', 'cancelling')`,
    ).run(now, leaseExpiresAt, now, jobId, workerId);
    return Number(result.changes) > 0;
  }

  updateJobProgressLease(jobId: string, workerId: string, progressJson: string, now: string): boolean {
    const result = this.stmt(
      `UPDATE jobs SET progress_json = ?, updated_at = ?
       WHERE job_id = ? AND lease_owner = ? AND state IN ('running', 'cancelling')`,
    ).run(progressJson, now, jobId, workerId);
    return Number(result.changes) > 0;
  }

  updateJobCheckpointLease(jobId: string, workerId: string, checkpointJson: string, now: string): boolean {
    const result = this.stmt(
      `UPDATE jobs SET checkpoint_json = ?, updated_at = ?
       WHERE job_id = ? AND lease_owner = ? AND state IN ('running', 'cancelling')`,
    ).run(checkpointJson, now, jobId, workerId);
    return Number(result.changes) > 0;
  }

  completeJobLease(
    jobId: string,
    workerId: string,
    resultJson: string,
    progressJson: string,
    now: string,
  ): boolean {
    return this.transaction(() => {
      const result = this.stmt(
        `UPDATE jobs
         SET state = 'succeeded', result_json = ?, progress_json = ?,
             lease_owner = NULL, lease_expires_at = NULL, finished_at = ?, updated_at = ?
         WHERE job_id = ? AND lease_owner = ? AND state = 'running'`,
      ).run(resultJson, progressJson, now, now, jobId, workerId);
      if (Number(result.changes) === 0) {
        return false;
      }
      this.stmt(
        `UPDATE job_attempts SET state = 'succeeded', finished_at = ?, error_json = NULL
         WHERE job_id = ? AND attempt = (SELECT attempt FROM jobs WHERE job_id = ?)`,
      ).run(now, jobId, jobId);
      return true;
    });
  }

  completeSyncJob(
    jobId: string,
    attempt: number,
    resultJson: string,
    progressJson: string,
    now: string,
  ): boolean {
    return this.transaction(() => {
      const result = this.stmt(
        `UPDATE jobs
         SET state = 'succeeded', result_json = ?, progress_json = ?,
             lease_owner = NULL, lease_expires_at = NULL, finished_at = ?, updated_at = ?
         WHERE job_id = ? AND attempt = ? AND state = 'running' AND lease_owner = 'sync-worker'`,
      ).run(resultJson, progressJson, now, now, jobId, attempt);
      if (Number(result.changes) === 0) {
        return false;
      }
      this.stmt(
        `UPDATE job_attempts SET state = 'succeeded', finished_at = ?, error_json = NULL
         WHERE job_id = ? AND attempt = ?`,
      ).run(now, jobId, attempt);
      return true;
    });
  }

  failSyncJob(jobId: string, attempt: number, errorJson: string, now: string): boolean {
    return this.transaction(() => {
      const result = this.stmt(
        `UPDATE jobs
         SET state = 'failed', error_json = ?, lease_owner = NULL, lease_expires_at = NULL,
             finished_at = ?, updated_at = ?
         WHERE job_id = ? AND attempt = ? AND state = 'running' AND lease_owner = 'sync-worker'`,
      ).run(errorJson, now, now, jobId, attempt);
      if (Number(result.changes) === 0) {
        return false;
      }
      this.stmt(
        `UPDATE job_attempts SET state = 'failed', finished_at = ?, error_json = ?
         WHERE job_id = ? AND attempt = ?`,
      ).run(now, errorJson, jobId, attempt);
      return true;
    });
  }

  failJobLease(jobId: string, workerId: string, errorJson: string, now: string): boolean {
    return this.transaction(() => {
      const result = this.stmt(
        `UPDATE jobs
         SET state = 'failed', error_json = ?, lease_owner = NULL, lease_expires_at = NULL,
             finished_at = ?, updated_at = ?
         WHERE job_id = ? AND lease_owner = ? AND state = 'running'`,
      ).run(errorJson, now, now, jobId, workerId);
      if (Number(result.changes) === 0) {
        return false;
      }
      this.stmt(
        `UPDATE job_attempts SET state = 'failed', finished_at = ?, error_json = ?
         WHERE job_id = ? AND attempt = (SELECT attempt FROM jobs WHERE job_id = ?)`,
      ).run(now, errorJson, jobId, jobId);
      return true;
    });
  }

  cancelJobLease(jobId: string, workerId: string, now: string): boolean {
    return this.transaction(() => {
      const result = this.stmt(
        `UPDATE jobs
         SET state = 'cancelled', lease_owner = NULL, lease_expires_at = NULL,
             finished_at = ?, updated_at = ?
         WHERE job_id = ?
           AND (state = 'cancelling' OR (state = 'running' AND cancel_requested_at IS NOT NULL))
           AND (lease_owner = ? OR lease_owner IS NULL)`,
      ).run(now, now, jobId, workerId);
      if (Number(result.changes) === 0) {
        return false;
      }
      this.stmt(
        `UPDATE job_attempts SET state = 'cancelled', finished_at = ?
         WHERE job_id = ? AND attempt = (SELECT attempt FROM jobs WHERE job_id = ?)`,
      ).run(now, jobId, jobId);
      return true;
    });
  }

  listJobsByStates(states: JobState[]): JobRow[] {
    if (states.length === 0) {
      return [];
    }
    const placeholders = states.map(() => "?").join(", ");
    const rows = this.db
      .prepare(`SELECT * FROM jobs WHERE state IN (${placeholders}) ORDER BY created_at ASC, job_id ASC`)
      .all(...(states as never[])) as unknown as JobRow[];
    return rows.map((row) => ({ ...row }));
  }

  listTerminalJobsBefore(cutoff: string, limit = 100): JobRow[] {
    const rows = this.stmt(
      `SELECT * FROM jobs
       WHERE state IN ('succeeded', 'failed', 'cancelled')
         AND finished_at IS NOT NULL AND finished_at <= ?
       ORDER BY finished_at ASC LIMIT ?`,
    ).all(cutoff, limit) as unknown as JobRow[];
    return rows.map((row) => ({ ...row }));
  }

  expireStaleInterruptedJobs(cutoff: string, now: string, errorJson: string): number {
    return this.transaction(() => {
      const stale = this.db
        .prepare(
          "SELECT job_id, attempt FROM jobs WHERE state = 'interrupted' AND updated_at < ?",
        )
        .all(cutoff) as Array<{ job_id: string; attempt: number }>;
      for (const row of stale) {
        this.stmt(
          "UPDATE job_attempts SET state = 'failed', finished_at = ?, error_json = ? WHERE job_id = ? AND attempt = ?",
        ).run(now, errorJson, row.job_id, row.attempt);
      }
      const result = this.stmt(
        `UPDATE jobs
         SET state = 'failed', error_json = ?, finished_at = ?, updated_at = ?
         WHERE state = 'interrupted' AND updated_at < ?`,
      ).run(errorJson, cutoff, now, cutoff);
      return Number(result.changes);
    });
  }

  deleteJob(jobId: string): void {
    this.stmt("DELETE FROM jobs WHERE job_id = ?").run(jobId);
  }

  listPartialArtifacts(cutoff: string, limit = 100): ArtifactRow[] {
    const rows = this.stmt(
      `SELECT * FROM artifacts
       WHERE partial = 1 AND deleted_at IS NULL
         AND (job_id IS NULL
              OR job_id IN (SELECT job_id FROM jobs WHERE state IN ('succeeded', 'failed', 'cancelled'))
              OR created_at < ?)
       ORDER BY created_at ASC LIMIT ?`,
    ).all(cutoff, limit) as unknown as ArtifactRow[];
    return rows.map((row) => ({ ...row }));
  }

  sumArtifactBytes(tenantId: string, agentId?: string): number {
    const row = agentId === undefined
      ? (this.stmt(
          "SELECT COALESCE(SUM(size_bytes), 0) AS total FROM artifacts WHERE tenant_id = ? AND deleted_at IS NULL",
        ).get(tenantId) as { total: number } | undefined)
      : (this.stmt(
          "SELECT COALESCE(SUM(size_bytes), 0) AS total FROM artifacts WHERE tenant_id = ? AND agent_id = ? AND deleted_at IS NULL",
        ).get(tenantId, agentId) as { total: number } | undefined);
    return Number(row?.total ?? 0);
  }

  getTenantQuota(tenantId: string): number {
    const row = this.stmt("SELECT quota_bytes FROM tenants WHERE tenant_id = ?").get(tenantId) as
      | { quota_bytes: number }
      | undefined;
    return Number(row?.quota_bytes ?? 10737418240);
  }

  getAgentQuota(tenantId: string, agentId: string): number {
    const row = this.stmt("SELECT quota_bytes FROM agents WHERE tenant_id = ? AND agent_id = ?").get(
      tenantId,
      agentId,
    ) as { quota_bytes: number } | undefined;
    return Number(row?.quota_bytes ?? 4294967296);
  }

  listOrphanBlobs(cutoff: string, limit = 100): Array<{ tenant_id: string; sha256: string; size_bytes: number }> {
    const rows = this.stmt(
      `SELECT b.tenant_id, b.sha256, b.size_bytes FROM blobs b
       WHERE b.refcount <= 0 AND b.created_at < ?
         AND NOT EXISTS (
           SELECT 1 FROM archives a
           WHERE a.tenant_id = b.tenant_id AND a.sha256 = b.sha256 AND a.deleted_at IS NULL
         )
       ORDER BY b.created_at ASC LIMIT ?`,
    ).all(cutoff, limit) as unknown as Array<{ tenant_id: string; sha256: string; size_bytes: number }>;
    return rows.map((row) => ({ ...row }));
  }

  deleteBlob(tenantId: string, sha256: string): void {
    this.stmt("DELETE FROM blobs WHERE tenant_id = ? AND sha256 = ?").run(tenantId, sha256);
  }
}
