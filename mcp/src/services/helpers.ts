import { stat } from "node:fs/promises";
import path from "node:path";
import { AppError } from "../errors.js";
import { newEventId } from "../ids.js";
import type { ArtifactRef, Provenance } from "../result.js";
import type {
  ArchiveRow,
  ArtifactRow,
  IdempotencyRow,
  SqliteMetadataStore,
} from "../store/sqlite.js";
import type { ArchiveRecord, ArtifactRecord, Scope, ServiceContext } from "./types.js";

export function assertQuota(
  store: SqliteMetadataStore,
  ctx: ServiceContext,
  additional: { tenantBytes: number; agentBytes: number },
  limits: { tenantQuotaBytes: number; agentQuotaBytes: number },
): void {
  if (additional.tenantBytes > 0) {
    const tenant = store.getTenant(ctx.tenant_id);
    const max = tenant?.quota_bytes ?? limits.tenantQuotaBytes;
    const used = store.tenantUsageBytes(ctx.tenant_id);
    if (used + additional.tenantBytes > max) {
      throw new AppError("E_LIMIT_EXCEEDED", `Tenant storage quota exceeded (${max} bytes).`, {
        details: {
          limit: "TENANT_QUOTA_BYTES",
          max,
          actual: used + additional.tenantBytes,
          quota: "tenant",
        },
      });
    }
  }
  if (additional.agentBytes > 0) {
    const agent = store.getAgent(ctx.tenant_id, ctx.agent_id);
    const max = agent?.quota_bytes ?? limits.agentQuotaBytes;
    const used = store.agentUsageBytes(ctx.tenant_id, ctx.agent_id);
    if (used + additional.agentBytes > max) {
      throw new AppError("E_LIMIT_EXCEEDED", `Agent storage quota exceeded (${max} bytes).`, {
        details: {
          limit: "AGENT_QUOTA_BYTES",
          max,
          actual: used + additional.agentBytes,
          quota: "agent",
        },
      });
    }
  }
}

export function requireScope(ctx: ServiceContext, scope: Scope): void {
  if (ctx.scopes.includes(scope) || ctx.scopes.includes("admin")) {
    return;
  }
  throw new AppError("E_FORBIDDEN", `Missing required scope: ${scope}.`, {
    details: { required_scope: scope },
  });
}

export function authorizeArchive(row: ArchiveRow | null, archiveId: string, ctx: ServiceContext): ArchiveRow {
  if (!row || row.deleted_at !== null) {
    throw new AppError("E_NOT_FOUND", "Archive not found.", {
      details: { resource: "archive", id: archiveId },
    });
  }
  if (row.tenant_id !== ctx.tenant_id) {
    throw new AppError("E_NOT_FOUND", "Archive not found.", {
      details: { resource: "archive", id: archiveId },
    });
  }
  if (
    row.owner_agent_id !== ctx.agent_id &&
    row.visibility !== "tenant" &&
    !ctx.scopes.includes("admin")
  ) {
    throw new AppError("E_FORBIDDEN", "Archive is private to another agent.", {
      details: { reason: "private_archive" },
    });
  }
  return row;
}

export function authorizeArtifact(row: ArtifactRow | null, artifactId: string, ctx: ServiceContext): ArtifactRow {
  if (!row || row.deleted_at !== null) {
    throw new AppError("E_NOT_FOUND", "Artifact not found.", {
      details: { resource: "artifact", id: artifactId },
    });
  }
  if (row.tenant_id !== ctx.tenant_id) {
    throw new AppError("E_NOT_FOUND", "Artifact not found.", {
      details: { resource: "artifact", id: artifactId },
    });
  }
  if (row.agent_id !== ctx.agent_id && row.visibility !== "tenant" && !ctx.scopes.includes("admin")) {
    throw new AppError("E_FORBIDDEN", "Artifact is private to another agent.", {
      details: { reason: "private_artifact" },
    });
  }
  return row;
}

const WARC_TIMESTAMP_PATTERN = /^[0-9]{4,17}$/;

export function normalizeWarcTimestamp(value: string | undefined, fallback = "00000000000000000"): string {
  if (value !== undefined && WARC_TIMESTAMP_PATTERN.test(value)) {
    return value.padEnd(17, "0");
  }
  if (WARC_TIMESTAMP_PATTERN.test(fallback)) {
    return fallback.padEnd(17, "0");
  }
  return "00000000000000000";
}

export function nowIso(clock: () => Date): string {
  return clock().toISOString();
}

export function addHours(iso: string, hours: number): string {
  return new Date(Date.parse(iso) + hours * 3_600_000).toISOString();
}

export function addDays(iso: string, days: number): string {
  return new Date(Date.parse(iso) + days * 86_400_000).toISOString();
}

export function expiryForRetention(retention: "ephemeral" | "standard" | "pinned", createdAt: string): string | null {
  if (retention === "ephemeral") {
    return addHours(createdAt, 24);
  }
  if (retention === "standard") {
    return addDays(createdAt, 30);
  }
  return null;
}

export function blobPathFor(homeDir: string, tenantId: string, sha256: string): string {
  const hex = sha256.startsWith("sha256:") ? sha256.slice("sha256:".length) : sha256;
  return path.join(homeDir, "tenants", tenantId, "blobs", "sha256", hex.slice(0, 2), hex.slice(2, 4), hex);
}

export async function ensureBlob(homeDir: string, tenantId: string, sha256: string): Promise<string> {
  const blobPath = blobPathFor(homeDir, tenantId, sha256);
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
  return blobPath;
}

export function encodeKeysetCursor(queryHash: string, key: string[]): string {
  return Buffer.from(JSON.stringify({ v: 1, q: queryHash, k: key }), "utf8").toString("base64url");
}

export function decodeKeysetCursor(raw: string): { queryHash: string; key: string[] } {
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
  const payload = parsed as Partial<{ v: unknown; q: unknown; k: unknown }>;
  if (
    payload.v !== 1 ||
    typeof payload.q !== "string" ||
    !Array.isArray(payload.k) ||
    payload.k.length !== 2 ||
    payload.k.some((entry) => typeof entry !== "string")
  ) {
    throw new AppError("E_INVALID_ARGUMENT", "Cursor is invalid or has an unsupported version.", {
      details: { field: "cursor", reason: "invalid" },
    });
  }
  return { queryHash: payload.q, key: payload.k as string[] };
}

export function tmpDirFor(homeDir: string, tenantId: string, requestId: string): string {
  return path.join(homeDir, "tenants", tenantId, "tmp", requestId);
}

export function artifactDirFor(homeDir: string, tenantId: string, artifactId: string): string {
  return path.join(homeDir, "tenants", tenantId, "artifacts", artifactId);
}

export function parseJsonObject<T>(raw: string | null, fallback: T): T {
  if (raw === null) {
    return fallback;
  }
  try {
    const value: unknown = JSON.parse(raw);
    if (value !== null && typeof value === "object" && !Array.isArray(value)) {
      return value as T;
    }
  } catch {
    // Fall through to fallback.
  }
  return fallback;
}

export function archiveRowToRecord(row: ArchiveRow, deduplicated: boolean): ArchiveRecord {
  const source = parseJsonObject<ArchiveRecord["source"]>(row.source_json, { kind: row.source_kind });
  const metadata = parseJsonObject<Record<string, string>>(row.metadata_json, {});
  return {
    archive_id: row.archive_id,
    tenant_id: row.tenant_id,
    owner_agent_id: row.owner_agent_id,
    visibility: row.visibility,
    sha256: row.sha256,
    size_bytes: row.size_bytes,
    format: row.format,
    source,
    title: row.title,
    metadata,
    created_at: row.created_at,
    deduplicated,
  };
}

export function artifactRowToRecord(row: ArtifactRow): ArtifactRecord {
  const provenance = parseJsonObject<Provenance>(row.provenance_json, {
    schema: "moon-warc.provenance/1",
    tool: "unknown",
    tool_version: "0.9.0",
    contract_version: "moon-warc.mcp/1",
    engine_version: "0.9.0",
    moon_warc_version: "unknown",
    adapter: "cli",
    request_id: "req_00000000000000000000000000",
    tenant_id: row.tenant_id,
    agent_id: row.agent_id,
    inputs_hash: "sha256:0000000000000000000000000000000000000000000000000000000000000000",
    generated_at: row.created_at,
    content_trust: "trusted",
  });
  return {
    artifact_id: row.artifact_id,
    kind: row.kind as ArtifactRecord["kind"],
    media_type: row.media_type,
    encoding: row.encoding,
    size_bytes: row.size_bytes,
    sha256: row.sha256,
    retention_class: row.retention_class,
    expires_at: row.expires_at,
    partial: row.partial !== 0,
    tenant_id: row.tenant_id,
    agent_id: row.agent_id,
    job_id: row.job_id,
    archive_id: row.archive_id,
    filename: row.filename,
    storage_key: row.storage_key,
    visibility: row.visibility,
    created_at: row.created_at,
    deleted_at: row.deleted_at,
    provenance,
  };
}

export function artifactRowToRef(row: ArtifactRow): ArtifactRef {
  return {
    artifact_id: row.artifact_id,
    kind: row.kind as ArtifactRef["kind"],
    media_type: row.media_type,
    encoding: row.encoding,
    size_bytes: row.size_bytes,
    sha256: row.sha256,
    retention_class: row.retention_class,
    expires_at: row.expires_at,
    partial: row.partial !== 0,
  };
}

export function artifactRecordToRef(record: ArtifactRecord): ArtifactRef {
  return {
    artifact_id: record.artifact_id,
    kind: record.kind,
    media_type: record.media_type,
    encoding: record.encoding,
    size_bytes: record.size_bytes,
    sha256: record.sha256,
    retention_class: record.retention_class,
    expires_at: record.expires_at,
    partial: record.partial,
  };
}

export function checkIdempotency(
  store: SqliteMetadataStore,
  ctx: ServiceContext,
  toolName: string,
  key: string,
  requestHash: string,
  now: string,
): IdempotencyRow | null {
  const row = store.getIdempotency(ctx.tenant_id, ctx.agent_id, toolName, key);
  if (!row) {
    return null;
  }
  if (row.expires_at <= now) {
    store.deleteIdempotency(ctx.tenant_id, ctx.agent_id, toolName, key);
    return null;
  }
  if (row.request_hash !== requestHash) {
    throw new AppError("E_IDEMPOTENCY_CONFLICT", "Idempotency key was reused with different arguments.", {
      details: {
        existing_job_id: row.job_id ?? undefined,
        existing_request_hash: row.request_hash,
      },
    });
  }
  return row;
}

export function writeIdempotency(
  store: SqliteMetadataStore,
  ctx: ServiceContext,
  toolName: string,
  key: string,
  requestHash: string,
  jobId: string | null,
  responseJson: string | null,
  now: string,
): void {
  store.putIdempotency({
    tenant_id: ctx.tenant_id,
    agent_id: ctx.agent_id,
    tool_name: toolName,
    idempotency_key: key,
    request_hash: requestHash,
    job_id: jobId,
    response_json: responseJson,
    created_at: now,
    expires_at: addHours(now, 24),
  });
}

export function writeAudit(
  store: SqliteMetadataStore,
  ctx: ServiceContext,
  entry: {
    tool: string;
    action: string;
    targetType?: string;
    targetId?: string;
    outcome: "success" | "error" | "denied";
    errorCode?: string;
    detail?: Record<string, unknown>;
    now: string;
  },
): void {
  let detailJson: string | null = null;
  if (entry.detail) {
    const raw = JSON.stringify(entry.detail);
    detailJson = raw.length <= 4096 ? raw : JSON.stringify({ truncated: true });
  }
  store.insertAudit({
    event_id: newEventId(),
    tenant_id: ctx.tenant_id,
    agent_id: ctx.agent_id,
    request_id: ctx.request_id,
    tool_name: entry.tool,
    action: entry.action,
    target_type: entry.targetType ?? null,
    target_id: entry.targetId ?? null,
    outcome: entry.outcome,
    error_code: entry.errorCode ?? null,
    detail_json: detailJson,
    created_at: entry.now,
  });
}

export function stripControlChars(value: string): string {
  return value.replace(/[\u0000-\u0008\u000b\u000c\u000e-\u001f\u007f-\u009f]/g, "");
}
