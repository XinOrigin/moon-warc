import { createHash } from "node:crypto";
import { chmod, mkdir, open, readFile, readdir, rename, rm, stat, unlink } from "node:fs/promises";
import path from "node:path";
import type { ServerConfig } from "../config.js";
import { AppError } from "../errors.js";
import { newArtifactId } from "../ids.js";
import type { Logger } from "../log.js";
import type { SqliteMetadataStore, ArtifactRow } from "../store/sqlite.js";
import {
  addHours,
  artifactDirFor,
  artifactRowToRecord,
  authorizeArtifact,
  blobPathFor,
  expiryForRetention,
  nowIso,
  parseJsonObject,
  requireScope,
  writeAudit,
} from "./helpers.js";
import type {
  ArtifactKind,
  ArtifactPutInput,
  ArtifactRecord,
  ArtifactService,
  GcReport,
  Page,
  ServiceContext,
} from "./types.js";

const FILENAME_PATTERN = /^[A-Za-z0-9._-]{1,128}$/;

async function copyAndHash(
  sourcePath: string,
  destPath: string,
  maxBytes: number,
  signal?: AbortSignal,
): Promise<{ sha256: string; sizeBytes: number }> {
  let src;
  try {
    src = await open(sourcePath, "r");
  } catch {
    throw new AppError("E_NOT_FOUND", "Artifact source file not found.", {
      details: { resource: "artifact_source" },
    });
  }
  let dst;
  try {
    const info = await src.stat();
    if (!info.isFile()) {
      throw new AppError("E_NOT_FOUND", "Artifact source is not a regular file.", {
        details: { resource: "artifact_source" },
      });
    }
    if (info.size > maxBytes) {
      throw new AppError("E_LIMIT_EXCEEDED", `Artifact exceeds MAX_ARTIFACT_BYTES (${maxBytes}).`, {
        details: { limit: "MAX_ARTIFACT_BYTES", max: maxBytes, actual: info.size },
      });
    }
    dst = await open(destPath, "w", 0o600);
    const hash = createHash("sha256");
    const buffer = Buffer.alloc(64 * 1024);
    let position = 0;
    let size = 0;
    for (;;) {
      const { bytesRead } = await src.read(buffer, 0, buffer.length, position);
      if (bytesRead === 0) {
        break;
      }
      if (signal?.aborted) {
        throw new AppError("E_BUDGET_EXCEEDED", "Operation cancelled.", {
          details: { budget: "cancellation" },
        });
      }
      size += bytesRead;
      if (size > maxBytes) {
        throw new AppError("E_LIMIT_EXCEEDED", `Artifact exceeds MAX_ARTIFACT_BYTES (${maxBytes}).`, {
          details: { limit: "MAX_ARTIFACT_BYTES", max: maxBytes, actual: size },
        });
      }
      hash.update(buffer.subarray(0, bytesRead));
      let written = 0;
      while (written < bytesRead) {
        const result = await dst.write(buffer, written, bytesRead - written);
        written += result.bytesWritten;
      }
      position += bytesRead;
    }
    await dst.sync();
    return { sha256: `sha256:${hash.digest("hex")}`, sizeBytes: size };
  } catch (err) {
    await unlink(destPath).catch(() => undefined);
    throw err;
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
  } catch {}
}

async function writeFileAtomic(dest: string, content: string): Promise<void> {
  const tmp = `${dest}.tmp`;
  try {
    const handle = await open(tmp, "w", 0o600);
    try {
      await handle.writeFile(content, "utf8");
      await handle.sync();
    } finally {
      await handle.close().catch(() => undefined);
    }
    await rename(tmp, dest);
    await chmod(dest, 0o600);
    await fsyncDir(path.dirname(dest));
  } catch (err) {
    await unlink(tmp).catch(() => undefined);
    throw err;
  }
}

async function hashFileStream(filePath: string): Promise<string | null> {
  let handle;
  try {
    handle = await open(filePath, "r");
  } catch {
    return null;
  }
  try {
    const hash = createHash("sha256");
    const buffer = Buffer.alloc(64 * 1024);
    let position = 0;
    for (;;) {
      const { bytesRead } = await handle.read(buffer, 0, buffer.length, position);
      if (bytesRead === 0) {
        break;
      }
      hash.update(buffer.subarray(0, bytesRead));
      position += bytesRead;
    }
    return `sha256:${hash.digest("hex")}`;
  } finally {
    await handle.close().catch(() => undefined);
  }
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
      throw new AppError("E_ARTIFACT_EXPIRED", "Artifact has expired or was deleted.", {
        details: { artifact_id: artifactId, expired_at: row.expires_at ?? row.deleted_at ?? undefined },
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
    const root = path.resolve(this.config.homeDir, expectedPrefix);
    const full = path.resolve(this.config.homeDir, row.storage_key);
    if (!full.startsWith(`${root}${path.sep}`)) {
      throw new AppError("E_ARTIFACT_CORRUPT", "Artifact storage key is invalid.", {
        details: { artifact_id: row.artifact_id },
      });
    }
    return full;
  }

  private async recordWithSidecar(row: ArtifactRow): Promise<ArtifactRecord> {
    const record = artifactRowToRecord(row);
    const filePath = this.artifactFilePath(row);
    const sidecarPath = path.join(path.dirname(filePath), "provenance.json");
    try {
      const raw = await readFile(sidecarPath, "utf8");
      const parsed: unknown = JSON.parse(raw);
      if (parsed !== null && typeof parsed === "object" && !Array.isArray(parsed)) {
        record.provenance = parsed as ArtifactRecord["provenance"];
        return record;
      }
    } catch {}
    this.logger.warn("artifact provenance sidecar missing; using metadata provenance", {
      artifact_id: row.artifact_id,
    });
    return record;
  }

  private checkQuota(tenantId: string, agentId: string, sizeBytes: number): void {
    const tenantUsage = this.store.tenantUsageBytes(tenantId);
    if (tenantUsage + sizeBytes > this.config.tenantQuotaBytes) {
      throw new AppError("E_LIMIT_EXCEEDED", "Tenant storage quota exceeded.", {
        details: {
          limit: "TENANT_QUOTA_BYTES",
          quota: "tenant",
          max: this.config.tenantQuotaBytes,
          actual: tenantUsage + sizeBytes,
        },
      });
    }
    const agentUsage = this.store.agentUsageBytes(tenantId, agentId);
    if (agentUsage + sizeBytes > this.config.agentQuotaBytes) {
      throw new AppError("E_LIMIT_EXCEEDED", "Agent storage quota exceeded.", {
        details: {
          limit: "AGENT_QUOTA_BYTES",
          quota: "agent",
          max: this.config.agentQuotaBytes,
          actual: agentUsage + sizeBytes,
        },
      });
    }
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
    let info;
    try {
      info = await stat(input.source_path);
    } catch {
      throw new AppError("E_NOT_FOUND", "Artifact source file not found.", {
        details: { resource: "artifact_source" },
      });
    }
    if (!info.isFile()) {
      throw new AppError("E_NOT_FOUND", "Artifact source is not a regular file.", {
        details: { resource: "artifact_source" },
      });
    }
    if (info.size > this.config.maxArtifactBytes) {
      throw new AppError("E_LIMIT_EXCEEDED", `Artifact exceeds MAX_ARTIFACT_BYTES (${this.config.maxArtifactBytes}).`, {
        details: { limit: "MAX_ARTIFACT_BYTES", max: this.config.maxArtifactBytes, actual: info.size },
      });
    }
    this.checkQuota(input.tenant_id, input.agent_id, info.size);
    const artifactId = newArtifactId(this.clock().getTime());
    const createdAt = nowIso(this.clock);
    const expiresAt = expiryForRetention(input.retention_class, createdAt);
    const dir = artifactDirFor(this.config.homeDir, input.tenant_id, artifactId);
    const target = path.join(dir, input.filename);
    const storageKey = `tenants/${input.tenant_id}/artifacts/${artifactId}/${input.filename}`;
    const provenance = { ...input.provenance, artifact_ids: [artifactId] };
    await mkdir(dir, { recursive: true, mode: 0o700 });
    try {
      const copied = await copyAndHash(input.source_path, `${target}.tmp`, this.config.maxArtifactBytes, ctx.signal);
      await rename(`${target}.tmp`, target);
      await chmod(target, 0o600);
      await fsyncDir(dir);
      await writeFileAtomic(path.join(dir, "provenance.json"), JSON.stringify(provenance, null, 2));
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
        size_bytes: copied.sizeBytes,
        sha256: copied.sha256,
        retention_class: input.retention_class,
        visibility: input.visibility,
        partial: input.partial ? 1 : 0,
        provenance_json: JSON.stringify(provenance),
        created_at: createdAt,
        expires_at: expiresAt,
        deleted_at: null,
      };
      this.store.transaction(() => {
        this.checkQuota(input.tenant_id, input.agent_id, copied.sizeBytes);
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
      this.logger.debug("artifact committed", {
        artifact_id: artifactId,
        kind: input.kind,
        size_bytes: row.size_bytes,
      });
      return artifactRowToRecord(row);
    } catch (err) {
      await rm(dir, { recursive: true, force: true }).catch(() => undefined);
      throw err;
    }
  }

  async stat(input: { artifact_id: string }, ctx: ServiceContext): Promise<ArtifactRecord> {
    requireScope(ctx, "read");
    const row = this.loadArtifact(input.artifact_id, ctx);
    return this.recordWithSidecar(row);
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
      handle = await open(filePath, "r");
    } catch {
      throw new AppError("E_ARTIFACT_CORRUPT", "Artifact file is missing.", {
        details: { artifact_id: row.artifact_id },
      });
    }
    try {
      const hash = createHash("sha256");
      const chunks: Buffer[] = [];
      let collected = 0;
      let total = 0;
      const buffer = Buffer.alloc(64 * 1024);
      for (;;) {
        const { bytesRead } = await handle.read(buffer, 0, buffer.length, total);
        if (bytesRead === 0) {
          break;
        }
        const chunk = buffer.subarray(0, bytesRead);
        hash.update(chunk);
        total += bytesRead;
        if (collected < maxBytes) {
          const take = Math.min(bytesRead, maxBytes - collected);
          chunks.push(Buffer.from(chunk.subarray(0, take)));
          collected += take;
        }
      }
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
      return {
        data: Buffer.concat(chunks),
        truncated: total > maxBytes,
        artifact: await this.recordWithSidecar(row),
      };
    } finally {
      await handle.close().catch(() => undefined);
    }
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
    const rows = this.store.listArtifacts({
      tenantId: ctx.tenant_id,
      agentId: ctx.agent_id,
      jobId: input.job_id,
      archiveId: input.archive_id,
      kind: input.kind,
      limit,
    });
    const items = rows.map((row) => artifactRowToRecord(row));
    return { items, next_cursor: null, has_more: false, total_estimate: items.length };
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
    await this.removeArtifactFiles(row);
    return { artifact_id: row.artifact_id, deleted_at: deletedAt };
  }

  async verify(input: { artifact_id: string }, ctx: ServiceContext): Promise<{ artifact_id: string; ok: boolean; expected_sha256: string; actual_sha256: string }> {
    requireScope(ctx, "read");
    const row = this.store.getArtifact(input.artifact_id);
    if (!row || row.tenant_id !== ctx.tenant_id) {
      throw new AppError("E_NOT_FOUND", "Artifact not found.", {
        details: { resource: "artifact", id: input.artifact_id },
      });
    }
    authorizeArtifact(row, input.artifact_id, ctx);
    const actual = await hashFileStream(this.artifactFilePath(row));
    if (actual === null) {
      return {
        artifact_id: row.artifact_id,
        ok: false,
        expected_sha256: row.sha256,
        actual_sha256: "sha256:missing",
      };
    }
    return {
      artifact_id: row.artifact_id,
      ok: actual === row.sha256,
      expected_sha256: row.sha256,
      actual_sha256: actual,
    };
  }

  async deletePartialForJob(jobId: string, _ctx: ServiceContext): Promise<number> {
    const rows = this.store.listPartialArtifactsByJob(jobId);
    if (rows.length === 0) {
      return 0;
    }
    const deletedAt = nowIso(this.clock);
    for (const row of rows) {
      this.store.markArtifactDeleted(row.artifact_id, deletedAt);
      await this.removeArtifactFiles(row);
    }
    return rows.length;
  }

  private async removeArtifactFiles(row: ArtifactRow): Promise<void> {
    try {
      const filePath = this.artifactFilePath(row);
      await unlink(filePath).catch(() => undefined);
      await unlink(path.join(path.dirname(filePath), "provenance.json")).catch(() => undefined);
    } catch {}
  }

  async gc(input: { now: string; dry_run?: boolean }, ctx: ServiceContext): Promise<GcReport> {
    requireScope(ctx, "admin");
    const dryRun = input.dry_run === true;
    let expired = 0;
    let deleted = 0;
    if (dryRun) {
      expired = this.store.countExpiredArtifacts(input.now);
    } else {
      for (;;) {
        const rows = this.store.listExpiredArtifacts(input.now, 100);
        if (rows.length === 0) {
          break;
        }
        for (const row of rows) {
          this.store.markArtifactDeleted(row.artifact_id, input.now);
          await this.removeArtifactFiles(row);
          deleted += 1;
        }
        expired += rows.length;
      }
    }
    const partialCutoff = addHours(input.now, -24);
    let partialDeleted = 0;
    if (dryRun) {
      partialDeleted = this.store.countPartialArtifacts(partialCutoff);
    } else {
      for (;;) {
        const rows = this.store.listPartialArtifacts(partialCutoff, 100);
        if (rows.length === 0) {
          break;
        }
        for (const row of rows) {
          this.store.markArtifactDeleted(row.artifact_id, input.now);
          await this.removeArtifactFiles(row);
          partialDeleted += 1;
        }
      }
    }
    const tempCutoff = Date.parse(addHours(input.now, -24));
    const resumable = new Set<string>();
    for (const row of this.store.listResumableCheckpoints()) {
      const checkpoint = parseJsonObject<Record<string, unknown>>(row.checkpoint_json, {});
      if (Array.isArray(checkpoint.temp_files) && checkpoint.temp_files.length > 0) {
        resumable.add(row.job_id);
      }
    }
    let orphanTemps = 0;
    const tenantsDir = path.join(this.config.homeDir, "tenants");
    let tenantEntries: Array<{ name: string; isDirectory(): boolean }> = [];
    try {
      tenantEntries = await readdir(tenantsDir, { withFileTypes: true });
    } catch {
      tenantEntries = [];
    }
    for (const tenantEntry of tenantEntries) {
      if (!tenantEntry.isDirectory()) {
        continue;
      }
      const tmpDir = path.join(tenantsDir, tenantEntry.name, "tmp");
      let entries: Array<{ name: string; isDirectory(): boolean }> = [];
      try {
        entries = await readdir(tmpDir, { withFileTypes: true });
      } catch {
        continue;
      }
      for (const entry of entries) {
        if (!entry.isDirectory() || resumable.has(entry.name)) {
          continue;
        }
        const entryPath = path.join(tmpDir, entry.name);
        let info;
        try {
          info = await stat(entryPath);
        } catch {
          continue;
        }
        if (info.mtimeMs >= tempCutoff) {
          continue;
        }
        orphanTemps += 1;
        if (!dryRun) {
          await rm(entryPath, { recursive: true, force: true }).catch(() => undefined);
        }
      }
    }
    const blobCutoff = addHours(input.now, -24);
    let orphanBlobs = 0;
    if (dryRun) {
      orphanBlobs = this.store.countOrphanBlobs(blobCutoff);
    } else {
      for (;;) {
        const rows = this.store.listOrphanBlobs(blobCutoff, 100);
        if (rows.length === 0) {
          break;
        }
        for (const row of rows) {
          this.store.deleteBlob(row.tenant_id, row.sha256);
          await unlink(blobPathFor(this.config.homeDir, row.tenant_id, row.sha256)).catch(() => undefined);
          orphanBlobs += 1;
        }
      }
    }
    return {
      expired,
      deleted,
      partial_deleted: partialDeleted,
      orphan_temps: orphanTemps,
      orphan_blobs: orphanBlobs,
    };
  }
}
