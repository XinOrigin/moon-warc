import { createHash } from "node:crypto";
import { chmod, lstat, mkdir, open, readdir, readFile, realpath, rename, rm, stat, unlink } from "node:fs/promises";
import path from "node:path";
import { hashFile, isInsideRoot, noFollowOpenFlags } from "../archive.js";
import { canonicalJson, requestHash } from "../canonical.js";
import type { ServerConfig } from "../config.js";
import { AppError } from "../errors.js";
import { newArtifactId } from "../ids.js";
import type { Logger } from "../log.js";
import type { SqliteMetadataStore, ArtifactRow } from "../store/sqlite.js";
import {
  artifactDirFor,
  decodeKeysetCursor,
  encodeKeysetCursor,
  artifactRowToRecord,
  assertQuota,
  authorizeArtifact,
  expiryForRetention,
  nowIso,
  requireScope,
  writeAudit,
} from "./helpers.js";
import type {
  ArtifactKind,
  ArtifactPutInput,
  ArtifactRecord,
  ArtifactService,
  Page,
  ServiceContext,
} from "./types.js";

const FILENAME_PATTERN = /^[A-Za-z0-9._-]{1,128}$/;

async function copyAndHashSource(
  source: string,
  dest: string,
  maxBytes: number,
): Promise<{ sha256: string; sizeBytes: number }> {
  let src;
  try {
    src = await open(source, noFollowOpenFlags());
  } catch (err) {
    const code = (err as NodeJS.ErrnoException | undefined)?.code;
    if (code === "ELOOP" || code === "ENOENT" || code === "ENOTDIR") {
      throw new AppError("E_FORBIDDEN", "Artifact source must be a regular file inside the server-managed temp directory.", {
        details: { reason: "artifact_source_path" },
      });
    }
    throw new AppError("E_NOT_FOUND", "Artifact source file not found.", {
      details: { resource: "artifact_source" },
    });
  }
  let dst;
  try {
    const info = await src.stat();
    if (!info.isFile()) {
      throw new AppError("E_FORBIDDEN", "Artifact source must be a regular file.", {
        details: { reason: "artifact_source_path" },
      });
    }
    if (info.size > maxBytes) {
      throw new AppError("E_LIMIT_EXCEEDED", `File exceeds limit (${maxBytes} bytes).`, {
        details: { limit: "MAX_ARTIFACT_BYTES", max: maxBytes, actual: info.size },
      });
    }
    const hash = createHash("sha256");
    let size = 0;
    dst = await open(dest, "w", 0o600);
    const buffer = Buffer.alloc(64 * 1024);
    for (;;) {
      const { bytesRead } = await src.read(buffer, 0, buffer.length, size);
      if (bytesRead === 0) {
        break;
      }
      size += bytesRead;
      if (size > maxBytes) {
        throw new AppError("E_LIMIT_EXCEEDED", `File exceeds limit (${maxBytes} bytes).`, {
          details: { limit: "MAX_ARTIFACT_BYTES", max: maxBytes, actual: size },
        });
      }
      hash.update(buffer.subarray(0, bytesRead));
      let written = 0;
      while (written < bytesRead) {
        const result = await dst.write(buffer, written, bytesRead - written);
        written += result.bytesWritten;
      }
    }
    await dst.sync();
    return { sha256: `sha256:${hash.digest("hex")}`, sizeBytes: size };
  } finally {
    await src.close().catch(() => undefined);
    if (dst) {
      await dst.close().catch(() => undefined);
    }
  }
}

async function fsyncDir(dir: string): Promise<void> {
  try {
    const handle = await open(dir, "r");
    try {
      await handle.sync();
    } finally {
      await handle.close().catch(() => undefined);
    }
  } catch {
    // Directory fsync is best-effort (not supported on all platforms).
  }
}

async function writeFileAtomic(dest: string, content: string): Promise<void> {
  const tmp = `${dest}.tmp`;
  const handle = await open(tmp, "w", 0o600);
  try {
    await handle.writeFile(content, "utf8");
    await handle.sync();
  } finally {
    await handle.close().catch(() => undefined);
  }
  await rename(tmp, dest);
  await chmod(dest, 0o600);
}

export class ArtifactServiceImpl implements ArtifactService {
  constructor(
    private readonly store: SqliteMetadataStore,
    private readonly config: ServerConfig,
    private readonly clock: () => Date,
    private readonly logger: Logger,
  ) {}

  private loadArtifact(artifactId: string, ctx: ServiceContext): ArtifactRow {
    const row = this.store.getArtifact(artifactId);
    if (!row) {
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
    const now = nowIso(this.clock);
    if (row.deleted_at !== null || (row.expires_at !== null && row.expires_at <= now)) {
      const expiredAt =
        row.deleted_at !== null && (row.expires_at === null || row.deleted_at <= row.expires_at)
          ? row.deleted_at
          : row.expires_at ?? undefined;
      throw new AppError("E_ARTIFACT_EXPIRED", "Artifact has expired or was deleted.", {
        details: { artifact_id: artifactId, expired_at: expiredAt },
      });
    }
    return row;
  }

  private artifactFilePath(row: ArtifactRow): string {
    const expectedPrefix = `tenants/${row.tenant_id}/artifacts/${row.artifact_id}/`;
    if (!row.storage_key.startsWith(expectedPrefix) || row.storage_key.includes("..")) {
      throw new AppError("E_ARTIFACT_CORRUPT", "Artifact storage key is invalid.", {
        details: { artifact_id: row.artifact_id },
      });
    }
    return path.join(this.config.homeDir, row.storage_key);
  }

  private sidecarPath(row: ArtifactRow): string {
    return path.join(path.dirname(this.artifactFilePath(row)), "provenance.json");
  }

  private async checkSidecar(row: ArtifactRow): Promise<{ present: boolean; valid: boolean }> {
    let raw: string;
    try {
      raw = await readFile(this.sidecarPath(row), "utf8");
    } catch {
      return { present: false, valid: false };
    }
    try {
      const parsed: unknown = JSON.parse(raw);
      if (parsed === null || typeof parsed !== "object" || Array.isArray(parsed)) {
        return { present: true, valid: false };
      }
      if ((parsed as Record<string, unknown>).schema !== "moon-warc.provenance/1") {
        return { present: true, valid: false };
      }
      let stored: unknown;
      try {
        stored = JSON.parse(row.provenance_json);
      } catch {
        return { present: true, valid: false };
      }
      if (stored === null || typeof stored !== "object" || Array.isArray(stored)) {
        return { present: true, valid: false };
      }
      return { present: true, valid: canonicalJson(parsed) === canonicalJson(stored) };
    } catch {
      return { present: true, valid: false };
    }
  }

  private async warnSidecarFallback(row: ArtifactRow): Promise<void> {
    const sidecar = await this.checkSidecar(row);
    if (sidecar.present && sidecar.valid) {
      return;
    }
    this.logger.warn("artifact provenance sidecar missing or invalid; falling back to artifacts.provenance_json", {
      artifact_id: row.artifact_id,
      sidecar: "provenance.json",
      reason: sidecar.present ? "invalid" : "missing",
    });
  }

  async put(input: ArtifactPutInput, ctx: ServiceContext): Promise<ArtifactRecord> {
    if (!FILENAME_PATTERN.test(input.filename) || input.filename.startsWith(".") || input.filename.includes("..")) {
      throw new AppError("E_INVALID_ARGUMENT", "Artifact filename is not allowed.", {
        details: { field: "filename" },
      });
    }
    const tmpRoot = path.join(this.config.homeDir, "tenants", input.tenant_id, "tmp");
    const relative = path.relative(tmpRoot, path.resolve(input.source_path));
    if (relative.startsWith("..") || path.isAbsolute(relative)) {
      throw new AppError("E_FORBIDDEN", "Artifact source must be a server-managed temp file.", {
        details: { reason: "artifact_source_path" },
      });
    }
    let resolvedSource: string;
    try {
      resolvedSource = await realpath(input.source_path);
      const resolvedRoot = await realpath(tmpRoot);
      if (!isInsideRoot(resolvedSource, resolvedRoot)) {
        throw new AppError("E_FORBIDDEN", "Artifact source must be a server-managed temp file.", {
          details: { reason: "artifact_source_path" },
        });
      }
    } catch (err) {
      if (err instanceof AppError) {
        throw err;
      }
      throw new AppError("E_NOT_FOUND", "Artifact source file not found.", {
        details: { resource: "artifact_source" },
      });
    }
    const artifactId = newArtifactId();
    const createdAt = nowIso(this.clock);
    const expiresAt = expiryForRetention(input.retention_class, createdAt);
    const dir = artifactDirFor(this.config.homeDir, input.tenant_id, artifactId);
    const target = path.join(dir, input.filename);
    const storageKey = `tenants/${input.tenant_id}/artifacts/${artifactId}/${input.filename}`;
    await mkdir(dir, { recursive: true, mode: 0o700 });
    let sourceHash: { sha256: string; sizeBytes: number };
    try {
      sourceHash = await copyAndHashSource(resolvedSource, `${target}.tmp`, this.config.maxArtifactBytes);
      await rename(`${target}.tmp`, target);
      await chmod(target, 0o600);
      await fsyncDir(dir);
      await writeFileAtomic(path.join(dir, "provenance.json"), JSON.stringify(input.provenance, null, 2));
      assertQuota(
        this.store,
        ctx,
        { tenantBytes: sourceHash.sizeBytes, agentBytes: sourceHash.sizeBytes },
        { tenantQuotaBytes: this.config.tenantQuotaBytes, agentQuotaBytes: this.config.agentQuotaBytes },
      );
    } catch (err) {
      await unlink(target).catch(() => undefined);
      await unlink(`${target}.tmp`).catch(() => undefined);
      await unlink(path.join(dir, "provenance.json")).catch(() => undefined);
      throw err;
    }
    const sha256 = sourceHash.sha256;
    const row: ArtifactRow = {
      artifact_id: artifactId,
      tenant_id: input.tenant_id,
      agent_id: input.agent_id,
      job_id: input.job_id ?? null,
      archive_id: input.archive_id ?? null,
      kind: input.kind,
      media_type: input.media_type,
      encoding: input.encoding,
      filename: input.filename,
      storage_key: storageKey,
      size_bytes: sourceHash.sizeBytes,
      sha256,
      retention_class: input.retention_class,
      visibility: input.visibility,
      partial: input.partial ? 1 : 0,
      provenance_json: JSON.stringify(input.provenance),
      created_at: createdAt,
      expires_at: expiresAt,
      deleted_at: null,
    };
    try {
      this.store.transaction(() => {
        assertQuota(
          this.store,
          ctx,
          { tenantBytes: sourceHash.sizeBytes, agentBytes: sourceHash.sizeBytes },
          { tenantQuotaBytes: this.config.tenantQuotaBytes, agentQuotaBytes: this.config.agentQuotaBytes },
        );
        this.store.insertArtifact(row);
        writeAudit(this.store, ctx, {
          tool: input.provenance.tool,
          action: "commit_artifact",
          targetType: "artifact",
          targetId: artifactId,
          outcome: "success",
          detail: { kind: input.kind, size_bytes: row.size_bytes },
          now: createdAt,
        });
      });
    } catch (err) {
      await unlink(target).catch(() => undefined);
      await unlink(path.join(dir, "provenance.json")).catch(() => undefined);
      throw err;
    }
    this.logger.debug("artifact committed", { artifact_id: artifactId, kind: input.kind, size_bytes: row.size_bytes });
    return artifactRowToRecord(row);
  }

  async stat(input: { artifact_id: string }, ctx: ServiceContext): Promise<ArtifactRecord> {
    requireScope(ctx, "read");
    const row = this.loadArtifact(input.artifact_id, ctx);
    return artifactRowToRecord(row);
  }

  async open(
    input: { artifact_id: string; max_bytes?: number },
    ctx: ServiceContext,
  ): Promise<{ data: Buffer; truncated: boolean; artifact: ArtifactRecord }> {
    requireScope(ctx, "read");
    const row = this.loadArtifact(input.artifact_id, ctx);
    const maxBytes = Math.min(Math.max(input.max_bytes ?? 1024 * 1024, 1), 16 * 1024 * 1024);
    const filePath = this.artifactFilePath(row);
    let handle;
    try {
      handle = await open(filePath, noFollowOpenFlags());
    } catch {
      throw new AppError("E_ARTIFACT_CORRUPT", "Artifact file is missing.", {
        details: {
          artifact_id: row.artifact_id,
          expected_sha256: row.sha256,
          actual_sha256: "sha256:missing",
        },
      });
    }
    let prefix: Buffer;
    let totalBytes = 0;
    try {
      const hash = createHash("sha256");
      const chunks: Buffer[] = [];
      let collected = 0;
      const buffer = Buffer.alloc(64 * 1024);
      for (;;) {
        const { bytesRead } = await handle.read(buffer, 0, buffer.length, totalBytes);
        if (bytesRead === 0) {
          break;
        }
        hash.update(buffer.subarray(0, bytesRead));
        totalBytes += bytesRead;
        if (collected < maxBytes) {
          const take = Math.min(bytesRead, maxBytes - collected);
          chunks.push(Buffer.from(buffer.subarray(0, take)));
          collected += take;
        }
      }
      prefix = Buffer.concat(chunks, collected);
      const actualSha = `sha256:${hash.digest("hex")}`;
      if (actualSha !== row.sha256) {
        throw new AppError("E_ARTIFACT_CORRUPT", "Artifact SHA-256 mismatch on read.", {
          details: {
            artifact_id: row.artifact_id,
            expected_sha256: row.sha256,
            actual_sha256: actualSha,
          },
        });
      }
    } finally {
      await handle.close().catch(() => undefined);
    }
    await this.warnSidecarFallback(row);
    return {
      data: prefix,
      truncated: totalBytes > maxBytes,
      artifact: artifactRowToRecord(row),
    };
  }

  async readText(
    input: { artifact_id: string; max_bytes?: number },
    ctx: ServiceContext,
  ): Promise<{ text: string; truncated: boolean; artifact: ArtifactRecord }> {
    const opened = await this.open(input, ctx);
    return {
      text: opened.data.toString("utf8"),
      truncated: opened.truncated,
      artifact: opened.artifact,
    };
  }

  async list(
    input: { job_id?: string; archive_id?: string; kind?: ArtifactKind; cursor?: string; limit?: number },
    ctx: ServiceContext,
  ): Promise<Page<ArtifactRecord>> {
    requireScope(ctx, "read");
    const limit = Math.min(Math.max(input.limit ?? 50, 1), 100);
    const queryHash = requestHash({
      job_id: input.job_id ?? null,
      archive_id: input.archive_id ?? null,
      kind: input.kind ?? null,
    });
    let cursorKey: [string, string] | undefined;
    if (input.cursor !== undefined) {
      const payload = decodeKeysetCursor(input.cursor);
      if (payload.queryHash !== queryHash) {
        throw new AppError("E_INVALID_ARGUMENT", "Cursor does not match the current query.", {
          details: { field: "cursor", reason: "query_mismatch" },
        });
      }
      cursorKey = [payload.key[0] as string, payload.key[1] as string];
    }
    const rows = this.store.listArtifacts({
      tenantId: ctx.tenant_id,
      agentId: ctx.agent_id,
      jobId: input.job_id,
      archiveId: input.archive_id,
      kind: input.kind,
      now: nowIso(this.clock),
      limit: limit + 1,
      cursorKey,
    });
    const hasMore = rows.length > limit;
    const pageRows = rows.slice(0, limit);
    const items = pageRows.map((row) => artifactRowToRecord(row));
    const last = pageRows[pageRows.length - 1];
    const nextCursor = hasMore && last ? encodeKeysetCursor(queryHash, [last.created_at, last.artifact_id]) : null;
    return { items, next_cursor: nextCursor, has_more: hasMore, total_estimate: items.length };
  }

  async delete(input: { artifact_id: string }, ctx: ServiceContext): Promise<{ artifact_id: string; deleted_at: string }> {
    requireScope(ctx, "write");
    const row = this.store.getArtifact(input.artifact_id);
    if (!row || row.tenant_id !== ctx.tenant_id) {
      throw new AppError("E_NOT_FOUND", "Artifact not found.", {
        details: { resource: "artifact", id: input.artifact_id },
      });
    }
    if (row.agent_id !== ctx.agent_id && !ctx.scopes.includes("admin")) {
      throw new AppError("E_FORBIDDEN", "Only the owning agent may delete an artifact.", {
        details: { reason: "artifact_owner" },
      });
    }
    if (row.deleted_at !== null) {
      return { artifact_id: row.artifact_id, deleted_at: row.deleted_at };
    }
    const deletedAt = nowIso(this.clock);
    this.store.transaction(() => {
      this.store.markArtifactDeleted(row.artifact_id, deletedAt);
      writeAudit(this.store, ctx, {
        tool: "artifact_service",
        action: "delete_artifact",
        targetType: "artifact",
        targetId: row.artifact_id,
        outcome: "success",
        now: deletedAt,
      });
    });
    const filePath = this.artifactFilePath(row);
    await unlink(filePath).catch(() => undefined);
    await unlink(path.join(path.dirname(filePath), "provenance.json")).catch(() => undefined);
    return { artifact_id: row.artifact_id, deleted_at: deletedAt };
  }

  async resolveFile(
    input: { artifact_id: string },
    ctx: ServiceContext,
  ): Promise<{ path: string; artifact: ArtifactRecord }> {
    requireScope(ctx, "read");
    const row = this.loadArtifact(input.artifact_id, ctx);
    const filePath = this.artifactFilePath(row);
    let hash: { sha256: string; sizeBytes: number };
    try {
      hash = await hashFile(filePath, {
        maxBytes: this.config.maxArtifactBytes,
        limitName: "MAX_ARTIFACT_BYTES",
      });
    } catch {
      throw new AppError("E_ARTIFACT_CORRUPT", "Artifact file is missing.", {
        details: {
          artifact_id: row.artifact_id,
          expected_sha256: row.sha256,
          actual_sha256: "sha256:missing",
        },
      });
    }
    if (hash.sha256 !== row.sha256) {
      throw new AppError("E_ARTIFACT_CORRUPT", "Artifact SHA-256 mismatch on read.", {
        details: {
          artifact_id: row.artifact_id,
          expected_sha256: row.sha256,
          actual_sha256: hash.sha256,
        },
      });
    }
    await this.warnSidecarFallback(row);
    return { path: filePath, artifact: artifactRowToRecord(row) };
  }

  async verify(input: { artifact_id: string }, ctx: ServiceContext): Promise<{ artifact_id: string; ok: boolean; expected_sha256: string; actual_sha256: string }> {
    requireScope(ctx, "read");
    const row = this.loadArtifact(input.artifact_id, ctx);
    const filePath = this.artifactFilePath(row);
    let actual: string;
    try {
      actual = (await hashFile(filePath, { maxBytes: this.config.maxArtifactBytes })).sha256;
    } catch {
      return {
        artifact_id: row.artifact_id,
        ok: false,
        expected_sha256: row.sha256,
        actual_sha256: "sha256:missing",
      };
    }
    const sidecar = await this.checkSidecar(row);
    return {
      artifact_id: row.artifact_id,
      ok: actual === row.sha256 && sidecar.present && sidecar.valid,
      expected_sha256: row.sha256,
      actual_sha256: actual,
    };
  }

  async gc(input: { now: string; dry_run?: boolean }, ctx: ServiceContext): Promise<{ expired: number; deleted: number }> {
    requireScope(ctx, "admin");
    const expiredRows = this.store.listExpiredArtifacts(input.now);
    const cutoff = new Date(Date.parse(input.now) - 86_400_000).toISOString();
    const partialRows = this.store.listPartialArtifacts(cutoff);
    const seen = new Set<string>();
    const rows: ArtifactRow[] = [];
    for (const row of [...expiredRows, ...partialRows]) {
      if (!seen.has(row.artifact_id)) {
        seen.add(row.artifact_id);
        rows.push(row);
      }
    }
    const orphanTemps = await this.listOrphanTempDirs(cutoff);
    const orphanArtifactDirs = await this.listOrphanArtifactDirs(cutoff);
    if (input.dry_run) {
      return { expired: expiredRows.length, deleted: 0 };
    }
    let deleted = 0;
    for (const row of rows) {
      this.store.markArtifactDeleted(row.artifact_id, input.now);
      const filePath = this.artifactFilePath(row);
      await unlink(filePath).catch(() => undefined);
      await unlink(path.join(path.dirname(filePath), "provenance.json")).catch(() => undefined);
      deleted += 1;
    }
    for (const dir of orphanTemps) {
      await rm(dir, { recursive: true, force: true }).catch(() => undefined);
    }
    for (const dir of orphanArtifactDirs) {
      await rm(dir, { recursive: true, force: true }).catch(() => undefined);
      deleted += 1;
    }
    return { expired: expiredRows.length, deleted };
  }

  private async listOrphanArtifactDirs(cutoff: string): Promise<string[]> {
    const tenantsRoot = path.join(this.config.homeDir, "tenants");
    const orphans: string[] = [];
    let tenants: string[];
    try {
      tenants = await readdir(tenantsRoot);
    } catch {
      return orphans;
    }
    for (const tenant of tenants) {
      const artifactsRoot = path.join(tenantsRoot, tenant, "artifacts");
      let entries: string[];
      try {
        entries = await readdir(artifactsRoot);
      } catch {
        continue;
      }
      for (const entry of entries) {
        const dir = path.join(artifactsRoot, entry);
        let info;
        try {
          info = await lstat(dir);
        } catch {
          continue;
        }
        if (!info.isDirectory() || info.mtime.toISOString() >= cutoff) {
          continue;
        }
        const row = this.store.getArtifact(entry);
        if (row && row.deleted_at === null) {
          continue;
        }
        orphans.push(dir);
      }
    }
    return orphans;
  }

  private async listOrphanTempDirs(cutoff: string): Promise<string[]> {
    const activeJobs = new Set(
      this.store
        .listJobsByStates(["queued", "running", "cancelling", "interrupted"])
        .map((job) => job.job_id),
    );
    const tenantsRoot = path.join(this.config.homeDir, "tenants");
    const orphans: string[] = [];
    let tenants: string[];
    try {
      tenants = await readdir(tenantsRoot);
    } catch {
      return orphans;
    }
    for (const tenant of tenants) {
      const tmpRoot = path.join(tenantsRoot, tenant, "tmp");
      let entries: string[];
      try {
        entries = await readdir(tmpRoot);
      } catch {
        continue;
      }
      for (const entry of entries) {
        if (activeJobs.has(entry)) {
          continue;
        }
        const dir = path.join(tmpRoot, entry);
        try {
          const info = await stat(dir);
          if (info.isDirectory() && info.mtime.toISOString() < cutoff) {
            orphans.push(dir);
          }
        } catch {
          continue;
        }
      }
    }
    return orphans;
  }
}
