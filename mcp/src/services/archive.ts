import { constants } from "node:fs";
import { access, copyFile, link, mkdir, rm, stat, unlink, writeFile } from "node:fs/promises";
import path from "node:path";
import type { ExecutionAdapter } from "../adapter/types.js";
import {
  detectFormatFromFile,
  fetchUrlToFile,
  hashAndCopyFile,
  resolveJailedPath,
  type ArchiveFormat,
} from "../archive.js";
import { requestHash as hashRequest, stripControlFields } from "../canonical.js";
import { MAX_REPORT_BYTES, type ServerConfig } from "../config.js";
import { AppError, ERROR_CODES, isAppError, sanitizeMessage, type ErrorCode } from "../errors.js";
import { newArchiveId, newRequestId } from "../ids.js";
import type { Logger } from "../log.js";
import type { JobHandle, Progress } from "../result.js";
import type { ArchiveRow, JobRow, SqliteMetadataStore } from "../store/sqlite.js";
import type { ArtifactServiceImpl } from "./artifacts.js";
import type { DecompressionBudget } from "./decompression.js";
import {
  archiveRowToRecord,
  artifactRecordToRef,
  assertQuota,
  authorizeArchive,
  blobPathFor,
  checkIdempotency,
  decodeKeysetCursor,
  encodeKeysetCursor,
  ensureBlob,
  nowIso,
  parseJsonObject,
  requireScope,
  stripControlChars,
  tmpDirFor,
  writeAudit,
  writeIdempotency,
} from "./helpers.js";
import type { JobServiceImpl } from "./jobs.js";
import { buildProvenance } from "./provenance.js";
import type {
  ArchiveRecord,
  ArchiveService,
  ArtifactPutInput,
  ArtifactRecord,
  InspectArchiveInput,
  InspectReport,
  JobRunHelpers,
  JobSubmission,
  Page,
  RegisterArchiveInput,
  ServiceContext,
  ValidateArchiveInput,
  ValidateDiagnostic,
  ValidateReport,
} from "./types.js";

function jobHandleFromRow(row: {
  job_id: string;
  state: string;
  progress_json: string;
}): JobHandle {
  const progress = parseJsonObject<Progress>(row.progress_json, {
    phase: row.state,
    done: 0,
    total: null,
    unit: "records",
    pct: null,
  });
  const state = row.state === "running" || row.state === "cancelling" || row.state === "interrupted"
    ? row.state
    : "queued";
  return {
    job_id: row.job_id,
    state,
    progress,
    poll_after_ms: 1000,
    poll_tool: "get_job_status",
  };
}

function sanitizeMetadata(metadata: Record<string, string> | undefined): Record<string, string> {
  const out: Record<string, string> = {};
  if (!metadata) {
    return out;
  }
  for (const [key, value] of Object.entries(metadata)) {
    out[stripControlChars(key)] = stripControlChars(value);
  }
  return out;
}

function normalizeFormat(value: unknown): ArchiveFormat | null {
  return value === "warc" || value === "warc.gz" || value === "wacz" ? value : null;
}

async function blobPathExists(blobPath: string): Promise<boolean> {
  try {
    await access(blobPath);
    return true;
  } catch {
    return false;
  }
}

async function placeBlobAtomic(tmpFile: string, blobPath: string): Promise<boolean> {
  await mkdir(path.dirname(blobPath), { recursive: true, mode: 0o700 });
  try {
    await link(tmpFile, blobPath);
    return true;
  } catch (err) {
    const code = (err as NodeJS.ErrnoException).code;
    if (code === "EEXIST") {
      return false;
    }
    if (code === "EPERM" || code === "ENOTSUP" || code === "EXDEV" || code === "ENOSYS") {
      try {
        await copyFile(tmpFile, blobPath, constants.COPYFILE_EXCL);
        return true;
      } catch (copyErr) {
        if ((copyErr as NodeJS.ErrnoException).code === "EEXIST") {
          return false;
        }
        throw copyErr;
      }
    }
    throw err;
  }
}

function isUniqueConstraintError(err: unknown): boolean {
  return err instanceof Error && /UNIQUE constraint failed/i.test(err.message);
}

export class ArchiveServiceImpl implements ArchiveService {
  constructor(
    private readonly store: SqliteMetadataStore,
    private readonly config: ServerConfig,
    private readonly adapter: ExecutionAdapter,
    private readonly artifacts: ArtifactServiceImpl,
    private readonly jobs: JobServiceImpl,
    private readonly clock: () => Date,
    private readonly logger: Logger,
    private readonly decompression: DecompressionBudget,
  ) {
    this.jobs.registerExecutor("validate_archive", (job, ctx, signal, helpers) =>
      this.runValidateJob(job, ctx, signal, helpers),
    );
  }

  private readonly blobLocks = new Map<string, Promise<void>>();

  private async withBlobLock<T>(key: string, fn: () => Promise<T>): Promise<T> {
    const previous = this.blobLocks.get(key) ?? Promise.resolve();
    let release!: () => void;
    const current = new Promise<void>((resolve) => {
      release = resolve;
    });
    const chained = previous.then(() => current);
    this.blobLocks.set(key, chained);
    await previous;
    try {
      return await fn();
    } finally {
      release();
      if (this.blobLocks.get(key) === chained) {
        this.blobLocks.delete(key);
      }
    }
  }

  async register(input: RegisterArchiveInput, ctx: ServiceContext): Promise<ArchiveRecord> {
    const now = nowIso(this.clock);
    const semantic = stripControlFields(input as unknown as Record<string, unknown>);
    const requestHash = hashRequest(semantic);
    const idempotencyKey = input.idempotency_key;
    try {
      requireScope(ctx, "write");
      if (input.source.kind === "path" && ctx.transport === "http") {
        throw new AppError("E_FORBIDDEN", "Local path sources are not allowed over HTTP transport.", {
          details: { reason: "http_path_source_forbidden" },
        });
      }
      this.store.ensureAgent(ctx.tenant_id, ctx.agent_id, now);
      if (idempotencyKey) {
        const existing = checkIdempotency(this.store, ctx, "register_archive", idempotencyKey, requestHash, now);
        if (existing?.response_json) {
          const record = parseJsonObject<ArchiveRecord | null>(existing.response_json, null);
          if (record) {
            return { ...record, idempotency_replayed: true };
          }
        }
      }
      const visibility = input.visibility ?? "private";
      const title = input.title !== undefined ? stripControlChars(input.title).slice(0, this.config.maxTitleChars) : null;
      const metadata = sanitizeMetadata(input.metadata);
      const requestId = ctx.request_id || newRequestId();
      const tmpDir = tmpDirFor(this.config.homeDir, ctx.tenant_id, requestId);
      await mkdir(tmpDir, { recursive: true, mode: 0o700 });
      let tmpFile: string;
      let sha256: string;
      let sizeBytes: number;
      let format: ArchiveFormat | null;
      let sourceRecord: ArchiveRecord["source"];
      try {
        if (input.source.kind === "path") {
          const jailed = await resolveJailedPath(input.source.path, {
            roots: this.config.roots,
            cwd: process.cwd(),
          });
          if (jailed.sizeBytes > this.config.maxArchiveBytes) {
            throw new AppError("E_LIMIT_EXCEEDED", `Archive exceeds MAX_ARCHIVE_BYTES (${this.config.maxArchiveBytes}).`, {
              details: { limit: "MAX_ARCHIVE_BYTES", max: this.config.maxArchiveBytes, actual: jailed.sizeBytes },
            });
          }
          format = await detectFormatFromFile(jailed.resolvedPath);
          if (format === null) {
            throw new AppError("E_UNSUPPORTED_FORMAT", "Unrecognized archive format.", {
              details: { detected: "unknown" },
              hint: "Expected a .warc, .warc.gz, or .wacz file.",
            });
          }
          tmpFile = path.join(tmpDir, "archive.tmp");
          const copied = await hashAndCopyFile(jailed.resolvedPath, tmpFile, {
            maxBytes: this.config.maxArchiveBytes,
            signal: ctx.signal,
          });
          sha256 = copied.sha256;
          sizeBytes = copied.sizeBytes;
          sourceRecord = { kind: "path", path: input.source.path };
        } else {
          const fetched = await fetchUrlToFile(input.source.url, tmpDir, {
            maxRedirects: this.config.maxRedirects,
            maxBytes: this.config.maxUrlFetchBytes,
            timeoutMs: this.config.urlFetchTimeoutMs,
            testAllowOrigin: this.config.testAllowOrigin,
            userAgent: `moon-warc/${this.config.serverVersion}`,
          });
          if (fetched.sizeBytes > this.config.maxArchiveBytes) {
            await unlink(fetched.tempPath).catch(() => undefined);
            throw new AppError("E_LIMIT_EXCEEDED", `Archive exceeds MAX_ARCHIVE_BYTES (${this.config.maxArchiveBytes}).`, {
              details: { limit: "MAX_ARCHIVE_BYTES", max: this.config.maxArchiveBytes, actual: fetched.sizeBytes },
            });
          }
          format = await detectFormatFromFile(fetched.tempPath);
          if (format === null) {
            await unlink(fetched.tempPath).catch(() => undefined);
            throw new AppError("E_UNSUPPORTED_FORMAT", "Unrecognized archive format.", {
              details: { detected: "unknown" },
              hint: "Expected a .warc, .warc.gz, or .wacz file.",
            });
          }
          tmpFile = fetched.tempPath;
          sha256 = fetched.sha256;
          sizeBytes = fetched.sizeBytes;
          const sanitizedUrl = new URL(input.source.url);
          sanitizedUrl.hash = "";
          sourceRecord = {
            kind: "url",
            url: sanitizedUrl.toString(),
            final_url: fetched.finalUrl,
            fetched_bytes: fetched.fetchedBytes,
            ...(fetched.contentType ? { content_type: fetched.contentType } : {}),
          };
        }
        if (input.format_hint !== undefined && input.format_hint !== format) {
          throw new AppError("E_UNSUPPORTED_FORMAT", "format_hint does not match the format detected from magic bytes.", {
            details: { detected: format, format_hint: input.format_hint },
            hint: "Omit format_hint or pass the format matching the archive magic bytes.",
          });
        }
        if (format === null) {
          throw new AppError("E_UNSUPPORTED_FORMAT", "Unrecognized archive format.", {
            details: { detected: "unknown" },
          });
        }
        const archiveFormat: ArchiveFormat = format;
        return await this.withBlobLock(`${ctx.tenant_id}\u0000${sha256}`, async () => {
          if (idempotencyKey) {
            const replay = checkIdempotency(this.store, ctx, "register_archive", idempotencyKey, requestHash, now);
            if (replay?.response_json) {
              const record = parseJsonObject<ArchiveRecord | null>(replay.response_json, null);
              if (record) {
                return { ...record, idempotency_replayed: true };
              }
            }
          }
          const existing = this.store.findArchiveByContent(ctx.tenant_id, ctx.agent_id, sha256, sizeBytes);
          if (existing) {
            const record = archiveRowToRecord(existing, true);
            this.store.transaction(() => {
              if (idempotencyKey) {
                writeIdempotency(
                  this.store,
                  ctx,
                  "register_archive",
                  idempotencyKey,
                  requestHash,
                  null,
                  JSON.stringify(record),
                  now,
                );
              }
              writeAudit(this.store, ctx, {
                tool: "register_archive",
                action: "register_archive",
                targetType: "archive",
                targetId: existing.archive_id,
                outcome: "success",
                detail: { deduplicated: true, format: existing.format, size_bytes: existing.size_bytes },
                now,
              });
            });
            return record;
          }
          const deleted = this.store.findDeletedArchiveByContent(ctx.tenant_id, ctx.agent_id, sha256, sizeBytes);
          if (deleted) {
            const blobPath = blobPathFor(this.config.homeDir, ctx.tenant_id, sha256);
            const blobExists = await blobPathExists(blobPath);
            assertQuota(
              this.store,
              ctx,
              { tenantBytes: blobExists ? 0 : sizeBytes, agentBytes: sizeBytes },
              { tenantQuotaBytes: this.config.tenantQuotaBytes, agentQuotaBytes: this.config.agentQuotaBytes },
            );
            const blobCreated = await placeBlobAtomic(tmpFile, blobPath);
            const restored: ArchiveRow = {
              ...deleted,
              visibility,
              format: archiveFormat,
              source_kind: sourceRecord.kind,
              source_json: JSON.stringify(sourceRecord),
              title,
              metadata_json: JSON.stringify(metadata),
              indexed_at: null,
              indexed_sha256: null,
              indexed_records: null,
              created_at: now,
              deleted_at: null,
            };
            const record = archiveRowToRecord(restored, false);
            try {
              this.store.transaction(() => {
                if (blobCreated) {
                  this.store.ensureBlobRow(ctx.tenant_id, sha256, sizeBytes, now);
                } else {
                  this.store.upsertBlob(ctx.tenant_id, sha256, sizeBytes, now);
                }
                this.store.restoreArchive(restored);
                if (idempotencyKey) {
                  writeIdempotency(
                    this.store,
                    ctx,
                    "register_archive",
                    idempotencyKey,
                    requestHash,
                    null,
                    JSON.stringify(record),
                    now,
                  );
                }
                writeAudit(this.store, ctx, {
                  tool: "register_archive",
                  action: "register_archive",
                  targetType: "archive",
                  targetId: restored.archive_id,
                  outcome: "success",
                  detail: { restored: true, format, size_bytes: sizeBytes },
                  now,
                });
              });
            } catch (err) {
              if (blobCreated && !this.store.hasArchiveReference(ctx.tenant_id, sha256)) {
                await unlink(blobPath).catch(() => undefined);
              }
              if (isUniqueConstraintError(err)) {
                const winner = this.store.findArchiveByContent(ctx.tenant_id, ctx.agent_id, sha256, sizeBytes);
                if (winner) {
                  return archiveRowToRecord(winner, true);
                }
              }
              throw err;
            }
            return record;
          }
          let archiveId = newArchiveId(this.clock().getTime());
          while (this.store.getArchive(archiveId) !== null) {
            archiveId = newArchiveId(this.clock().getTime());
          }
          const blobPath = blobPathFor(this.config.homeDir, ctx.tenant_id, sha256);
          const blobExists = await blobPathExists(blobPath);
          assertQuota(
            this.store,
            ctx,
            { tenantBytes: blobExists ? 0 : sizeBytes, agentBytes: sizeBytes },
            { tenantQuotaBytes: this.config.tenantQuotaBytes, agentQuotaBytes: this.config.agentQuotaBytes },
          );
          const blobCreated = await placeBlobAtomic(tmpFile, blobPath);
          const row: ArchiveRow = {
            archive_id: archiveId,
            tenant_id: ctx.tenant_id,
            owner_agent_id: ctx.agent_id,
            visibility,
            sha256,
            size_bytes: sizeBytes,
            format: archiveFormat,
            source_kind: sourceRecord.kind,
            source_json: JSON.stringify(sourceRecord),
            title,
            metadata_json: JSON.stringify(metadata),
            indexed_at: null,
            indexed_sha256: null,
            indexed_records: null,
            created_at: now,
            deleted_at: null,
          };
          const record = archiveRowToRecord(row, false);
          try {
            this.store.transaction(() => {
              this.store.upsertBlob(ctx.tenant_id, sha256, sizeBytes, now);
              this.store.insertArchive(row);
              if (idempotencyKey) {
                writeIdempotency(
                  this.store,
                  ctx,
                  "register_archive",
                  idempotencyKey,
                  requestHash,
                  null,
                  JSON.stringify(record),
                  now,
                );
              }
              writeAudit(this.store, ctx, {
                tool: "register_archive",
                action: "register_archive",
                targetType: "archive",
                targetId: archiveId,
                outcome: "success",
                detail: { deduplicated: false, format, size_bytes: sizeBytes },
                now,
              });
            });
          } catch (err) {
            if (blobCreated && !this.store.hasArchiveReference(ctx.tenant_id, sha256)) {
              await unlink(blobPath).catch(() => undefined);
            }
            if (isUniqueConstraintError(err)) {
              const winner = this.store.findArchiveByContent(ctx.tenant_id, ctx.agent_id, sha256, sizeBytes);
              if (winner) {
                const winnerRecord = archiveRowToRecord(winner, true);
                this.store.transaction(() => {
                  if (idempotencyKey) {
                    writeIdempotency(
                      this.store,
                      ctx,
                      "register_archive",
                      idempotencyKey,
                      requestHash,
                      null,
                      JSON.stringify(winnerRecord),
                      now,
                    );
                  }
                  writeAudit(this.store, ctx, {
                    tool: "register_archive",
                    action: "register_archive",
                    targetType: "archive",
                    targetId: winner.archive_id,
                    outcome: "success",
                    detail: { deduplicated: true, format: winner.format, size_bytes: winner.size_bytes },
                    now,
                  });
                });
                return winnerRecord;
              }
            }
            throw err;
          }
          return record;
        });
      } finally {
        await rm(tmpDir, { recursive: true, force: true }).catch(() => undefined);
      }
    } catch (err) {
      const appErr = isAppError(err)
        ? err
        : new AppError("E_INTERNAL", err instanceof Error ? err.message : String(err));
      try {
        writeAudit(this.store, ctx, {
          tool: "register_archive",
          action: "register_archive",
          targetType: "archive",
          outcome: "error",
          errorCode: appErr.code,
          now,
        });
      } catch {
        // Audit failures must not mask the original error.
      }
      throw appErr;
    }
  }

  async inspect(input: InspectArchiveInput, ctx: ServiceContext): Promise<InspectReport> {
    requireScope(ctx, "read");
    const row = authorizeArchive(this.store.getArchive(input.archive_id), input.archive_id, ctx);
    const blobPath = await ensureBlob(this.config.homeDir, row.tenant_id, row.sha256);
    await this.decompression.consume(ctx.request_id, row.archive_id, blobPath, row.format, { signal: ctx.signal });
    const output = await this.adapter.inspect(blobPath, { signal: ctx.signal });
    const records = Number(output.records ?? 0);
    if (records > this.config.maxRecords) {
      throw new AppError("E_LIMIT_EXCEEDED", `Archive exceeds MAX_RECORDS (${this.config.maxRecords}).`, {
        details: { limit: "MAX_RECORDS", max: this.config.maxRecords, actual: records },
      });
    }
    const format = normalizeFormat(output.format) ?? row.format;
    const includeWacz = input.include_wacz !== false;
    let wacz: InspectReport["wacz"] = null;
    if (includeWacz && output.wacz) {
      const archivePaths = Array.isArray(output.wacz.archive_paths) ? output.wacz.archive_paths : [];
      const indexPaths = Array.isArray(output.wacz.index_paths) ? output.wacz.index_paths : [];
      const listsTruncated = archivePaths.length > 256 || indexPaths.length > 256;
      wacz = {
        wacz_version: String(output.wacz.wacz_version ?? ""),
        title: output.wacz.title ?? null,
        entry_count: Number(output.wacz.entry_count ?? 0),
        resource_count: Number(output.wacz.resource_count ?? 0),
        page_count: Number(output.wacz.page_count ?? 0),
        cdxj_entry_count: Number(output.wacz.cdxj_entry_count ?? 0),
        range_verified_records: Number(output.wacz.range_verified_records ?? 0),
        archive_paths: archivePaths.slice(0, 256),
        index_paths: indexPaths.slice(0, 256),
        datapackage_digest: String(output.wacz.datapackage_digest ?? ""),
        lists_truncated: listsTruncated,
      };
    }
    const warnings: import("../result.js").Warning[] = [];
    if (typeof output.noise_lines === "number" && output.noise_lines > 0) {
      warnings.push({
        code: "CLI_STDOUT_NOISE",
        message: `Ignored ${output.noise_lines} non-JSON line(s) printed by the engine wrapper before the JSON payload.`,
      });
    }
    return {
      archive_id: row.archive_id,
      format,
      size_bytes: row.size_bytes,
      sha256: row.sha256,
      records,
      types: output.types ?? {},
      offsets: {
        first: output.offsets?.first ?? null,
        last: output.offsets?.last ?? null,
        total_record_bytes: Number(output.offsets?.total_record_bytes ?? 0),
        total_payload_bytes: Number(output.offsets?.total_payload_bytes ?? 0),
        min_record_length: output.offsets?.min_record_length ?? null,
        max_record_length: output.offsets?.max_record_length ?? null,
      },
      wacz,
      ...(warnings.length > 0 ? { warnings } : {}),
    };
  }

  async validate(input: ValidateArchiveInput, ctx: ServiceContext): Promise<JobSubmission<ValidateReport>> {
    const now = nowIso(this.clock);
    let row: ArchiveRow;
    try {
      requireScope(ctx, "run");
      if (input.resume && !input.idempotency_key) {
        throw new AppError("E_INVALID_ARGUMENT", "resume requires idempotency_key.", {
          details: { field: "resume", reason: "requires_idempotency_key" },
        });
      }
      row = authorizeArchive(this.store.getArchive(input.archive_id), input.archive_id, ctx);
    } catch (err) {
      const appErr = isAppError(err)
        ? err
        : new AppError("E_INTERNAL", err instanceof Error ? err.message : String(err));
      try {
        writeAudit(this.store, ctx, {
          tool: "validate_archive",
          action: "validate_archive",
          targetType: "archive",
          targetId: input.archive_id,
          outcome: "error",
          errorCode: appErr.code,
          now,
        });
      } catch {
        // Audit failures must not mask the original error.
      }
      throw appErr;
    }
    const mode = input.mode ?? "strict";
    const maxDiagnostics = Math.min(Math.max(input.max_diagnostics ?? 200, 1), this.config.maxDiagnostics);
    const includeWacz = input.include_wacz !== false;
    const storeReport = input.store_report === true;
    const retention = input.retention ?? "ephemeral";
    const semantic = stripControlFields(input as unknown as Record<string, unknown>);
    const requestHash = hashRequest(semantic);
    this.store.ensureAgent(ctx.tenant_id, ctx.agent_id, now);
    const idempotencyKey = input.idempotency_key;
    const submitted = await this.jobs.submit(
      {
        tool_name: "validate_archive",
        archive_id: row.archive_id,
        request: semantic,
        request_hash: requestHash,
        idempotency_key: idempotencyKey,
        wake: false,
      },
      ctx,
    );
    let job: JobRow = submitted.job;
    if (!submitted.created) {
      if (job.state === "succeeded") {
        const report = parseJsonObject<ValidateReport | null>(job.result_json, null);
        if (report) {
          return { status: "completed", result: report, job_id: job.job_id, idempotency_replayed: true };
        }
        throw new AppError("E_INTERNAL", "Succeeded job has no stored result.", {
          details: { job_id: job.job_id },
        });
      }
      if (job.state === "queued" || job.state === "running" || job.state === "cancelling") {
        return { status: "accepted", job: jobHandleFromRow(job) };
      }
      if (job.state === "interrupted" || job.state === "failed" || job.state === "cancelled") {
        if (input.resume !== true) {
          if (job.state === "interrupted") {
            return { status: "accepted", job: jobHandleFromRow(job) };
          }
          if (job.state === "failed") {
            const stored = parseJsonObject<{
              code?: string;
              message?: string;
              retryable?: boolean;
              details?: Record<string, unknown>;
            }>(job.error_json, {});
            const code = typeof stored.code === "string" && (ERROR_CODES as readonly string[]).includes(stored.code)
              ? (stored.code as ErrorCode)
              : "E_INTERNAL";
            throw new AppError(code, stored.message ?? "Job failed.", {
              retryable: stored.retryable,
              details: {
                ...(stored.details ?? {}),
                job_id: job.job_id,
                state: job.state,
                attempt: job.attempt,
                max_attempts: job.max_attempts,
              },
            });
          }
          throw new AppError("E_JOB_NOT_RESUMABLE", "Job was cancelled; pass resume:true to resume it.", {
            details: {
              state: job.state,
              attempt: job.attempt,
              max_attempts: job.max_attempts,
              job_id: job.job_id,
            },
          });
        }
        const resumed = await this.jobs.resume({ job_id: job.job_id, wake: false }, ctx);
        if (!resumed.resumed) {
          const current = this.store.getJob(job.job_id) ?? job;
          if (current.state === "succeeded") {
            const report = parseJsonObject<ValidateReport | null>(current.result_json, null);
            if (report) {
              return { status: "completed", result: report, job_id: current.job_id, idempotency_replayed: true };
            }
            throw new AppError("E_INTERNAL", "Succeeded job has no stored result.", {
              details: { job_id: current.job_id },
            });
          }
          if (
            current.state === "queued" ||
            current.state === "running" ||
            current.state === "cancelling" ||
            current.state === "interrupted"
          ) {
            return { status: "accepted", job: jobHandleFromRow(current) };
          }
          throw new AppError("E_JOB_NOT_RESUMABLE", `Job is ${current.state}.`, {
            details: { state: current.state, attempt: current.attempt, max_attempts: current.max_attempts },
          });
        }
        job = this.store.getJob(job.job_id) ?? job;
      }
    }
    if (input.async === true || input.wait_seconds === 0) {
      this.jobs.wake();
      return { status: "accepted", job: jobHandleFromRow(job) };
    }
    const runPromise = this.executeValidate(
      job,
      row,
      {
        mode,
        maxDiagnostics,
        includeWacz,
        storeReport,
        retention,
        requestHash,
        idempotencyKey,
        generatedAt: now,
      },
      ctx,
    );
    const waitMs = Math.min(Math.max(input.wait_seconds ?? 30, 0), 60) * 1000;
    let timer: NodeJS.Timeout | undefined;
    const timeout = new Promise<"timeout">((resolve) => {
      timer = setTimeout(() => resolve("timeout"), waitMs);
    });
    try {
      const outcome = await Promise.race([
        runPromise.then((report) => ({ kind: "done" as const, report })),
        timeout.then(() => ({ kind: "timeout" as const })),
      ]);
      if (outcome.kind === "timeout") {
        runPromise.catch(() => undefined);
        const current = this.store.getJob(job.job_id) ?? job;
        return { status: "accepted", job: jobHandleFromRow(current) };
      }
      return { status: "completed", result: outcome.report, job_id: job.job_id };
    } finally {
      if (timer) {
        clearTimeout(timer);
      }
    }
  }

  private async runValidateJob(
    job: JobRow,
    ctx: ServiceContext,
    signal: AbortSignal,
    helpers: JobRunHelpers,
  ): Promise<ValidateReport> {
    const input = parseJsonObject<ValidateArchiveInput>(job.request_json, {} as ValidateArchiveInput);
    const archiveId = input.archive_id ?? job.archive_id ?? "";
    const row = authorizeArchive(this.store.getArchive(archiveId), archiveId, ctx);
    const params = {
      mode: input.mode ?? "strict",
      maxDiagnostics: Math.min(Math.max(input.max_diagnostics ?? 200, 1), this.config.maxDiagnostics),
      includeWacz: input.include_wacz !== false,
      storeReport: input.store_report === true,
      retention: input.retention ?? "ephemeral",
      requestHash: job.request_hash,
      idempotencyKey: job.idempotency_key ?? undefined,
      generatedAt: helpers.meta.generated_at,
    };
    helpers.updateProgress({ phase: "validate", done: 0, total: null, unit: "records", pct: null });
    const report = await this.performValidate(
      job,
      row,
      params,
      ctx,
      signal,
      (input) => helpers.putArtifact(input),
    );
    helpers.updateProgress({ phase: "done", done: 1, total: 1, unit: "records", pct: 100 });
    return report;
  }

  private async executeValidate(
    job: JobRow,
    row: ArchiveRow,
    params: {
      mode: "strict" | "compat";
      maxDiagnostics: number;
      includeWacz: boolean;
      storeReport: boolean;
      retention: "ephemeral" | "standard" | "pinned";
      requestHash: string;
      idempotencyKey?: string;
      generatedAt: string;
    },
    ctx: ServiceContext,
  ): Promise<ValidateReport> {
    let attempt = 0;
    let reportArtifactId: string | null = null;
    try {
      const sync = this.jobs.startSync(job.job_id, ctx);
      attempt = sync.attempt;
      const signal = ctx.signal ? AbortSignal.any([ctx.signal, sync.signal]) : sync.signal;
      const report = await this.performValidate(
        job,
        row,
        params,
        ctx,
        signal,
        async (input) => {
          const artifact = await this.artifacts.put(input, ctx);
          reportArtifactId = artifact.artifact_id;
          return artifact;
        },
      );
      const completed = this.store.transaction(() => {
        const ok = this.jobs.completeSync(job.job_id, attempt, report, ctx);
        if (!ok) {
          return false;
        }
        if (params.idempotencyKey) {
          this.store.setIdempotencyResponse(
            ctx.tenant_id,
            ctx.agent_id,
            "validate_archive",
            params.idempotencyKey,
            JSON.stringify(report),
          );
        }
        return true;
      });
      if (!completed) {
        const latest = this.store.getJob(job.job_id);
        if (latest && (latest.state === "cancelling" || latest.cancel_requested_at !== null)) {
          this.jobs.cancelSync(job.job_id, ctx);
        }
        throw new AppError("E_BUDGET_EXCEEDED", "Job lease was lost before completion.", {
          details: { budget: "cancellation", job_id: job.job_id },
        });
      }
      return report;
    } catch (err) {
      const appErr = isAppError(err)
        ? err
        : new AppError("E_INTERNAL", err instanceof Error ? err.message : String(err));
      if (reportArtifactId !== null) {
        await this.artifacts.delete({ artifact_id: reportArtifactId }, ctx).catch(() => undefined);
      }
      const latest = this.store.getJob(job.job_id);
      if (attempt > 0) {
        try {
          if (latest && (latest.state === "cancelling" || latest.cancel_requested_at !== null)) {
            this.jobs.cancelSync(job.job_id, ctx);
          } else {
            this.jobs.failSync(job.job_id, attempt, appErr, ctx);
          }
        } catch {
          // Preserve the original error.
        }
      }
      throw new AppError(appErr.code, appErr.message, {
        retryable: appErr.retryable,
        details: { ...(appErr.details ?? {}), job_id: job.job_id },
        hint: appErr.hint,
        source: appErr.source,
      });
    }
  }

  private async performValidate(
    job: JobRow,
    row: ArchiveRow,
    params: {
      mode: "strict" | "compat";
      maxDiagnostics: number;
      includeWacz: boolean;
      storeReport: boolean;
      retention: "ephemeral" | "standard" | "pinned";
      requestHash: string;
      idempotencyKey?: string;
      generatedAt: string;
    },
    ctx: ServiceContext,
    signal: AbortSignal | undefined,
    putArtifact: (input: ArtifactPutInput) => Promise<ArtifactRecord>,
  ): Promise<ValidateReport> {
    const blobPath = await ensureBlob(this.config.homeDir, row.tenant_id, row.sha256);
    await this.decompression.consume(job.job_id, row.archive_id, blobPath, row.format, { signal });
    const output = await this.adapter.validate(blobPath, params.mode, { signal });
    if (signal?.aborted) {
      throw new AppError("E_BUDGET_EXCEEDED", "Operation cancelled.", {
        details: { budget: "cancellation" },
      });
    }
    const recordCount = Number(output.record_count ?? 0);
    if (recordCount > this.config.maxRecords) {
      throw new AppError("E_LIMIT_EXCEEDED", `Archive exceeds MAX_RECORDS (${this.config.maxRecords}).`, {
        details: { limit: "MAX_RECORDS", max: this.config.maxRecords, actual: recordCount },
      });
    }
      const allDiagnostics: ValidateDiagnostic[] = [];
      if (Array.isArray(output.diagnostics)) {
        for (const diag of output.diagnostics) {
          const severity = diag.severity === "warning" ? "warning" : "error";
          allDiagnostics.push({
            severity,
            code: String(diag.code ?? (severity === "error" ? "VALIDATION_ERROR" : "VALIDATION_WARNING")),
            record_index: Number.isInteger(diag.record_index) ? Number(diag.record_index) : -1,
            offset: Number.isInteger(diag.offset) && Number(diag.offset) >= 0 ? Number(diag.offset) : 0,
            message: sanitizeMessage(String(diag.message ?? ""), 512),
          });
        }
      }
      const valid = output.valid === true;
      let errorCount = Number(output.error_count ?? 0);
      const warningCount = Number(output.warning_count ?? 0);
      if (!valid && typeof output.error === "string" && output.error.length > 0 && allDiagnostics.length === 0) {
        const code = /truncat|trailing .*incomplete|unexpectedeof|unexpected eof|eof/i.test(output.error)
          ? "TRUNCATED_ARCHIVE"
          : "PARSE_ERROR";
        allDiagnostics.push({
          severity: "error",
          code,
          record_index: -1,
          offset: 0,
          message: sanitizeMessage(output.error, 512),
        });
        if (errorCount === 0) {
          errorCount = 1;
        }
      }
      const diagnosticsTruncated = allDiagnostics.length > params.maxDiagnostics;
      const diagnostics = allDiagnostics.slice(0, params.maxDiagnostics);
      const report: ValidateReport = {
        archive_id: row.archive_id,
        format: normalizeFormat(output.format) ?? row.format,
        mode: params.mode,
        valid,
        record_count: recordCount,
        error_count: errorCount,
        warning_count: warningCount,
        diagnostics,
        diagnostics_truncated: diagnosticsTruncated,
        wacz_verified: row.format === "wacz" && params.includeWacz ? (output.wacz_verified ?? null) : null,
        wacz_version: row.format === "wacz" && params.includeWacz ? (output.wacz_version ?? null) : null,
        artifact: null,
      };
      if (params.storeReport) {
        const tmpDir = tmpDirFor(this.config.homeDir, ctx.tenant_id, job.job_id);
        await mkdir(tmpDir, { recursive: true, mode: 0o700 });
        const reportPath = path.join(tmpDir, "report.json");
        const fullReport: ValidateReport = {
          ...report,
          diagnostics: allDiagnostics.slice(0, this.config.maxDiagnostics),
          diagnostics_truncated: allDiagnostics.length > this.config.maxDiagnostics,
        };
        const reportJson = JSON.stringify(fullReport, null, 2);
        const reportBytes = Buffer.byteLength(reportJson, "utf8");
        if (reportBytes > MAX_REPORT_BYTES) {
          throw new AppError("E_LIMIT_EXCEEDED", `Validation report exceeds MAX_REPORT_BYTES (${MAX_REPORT_BYTES}).`, {
            details: { limit: "MAX_REPORT_BYTES", max: MAX_REPORT_BYTES, actual: reportBytes },
          });
        }
        await writeFile(reportPath, reportJson, { mode: 0o600 });
        try {
          const artifactProvenance = buildProvenance({
            config: this.config,
            adapter: this.adapter,
            tool: "validate_archive",
            ctx,
            inputsHash: params.requestHash,
            contentTrust: "untrusted",
            generatedAt: params.generatedAt,
            archiveId: row.archive_id,
            archiveSha256: row.sha256,
            jobId: job.job_id,
          });
          const artifact = await putArtifact({
            tenant_id: ctx.tenant_id,
            agent_id: ctx.agent_id,
            job_id: job.job_id,
            archive_id: row.archive_id,
            kind: "validation_report",
            media_type: "application/json",
            encoding: "identity",
            filename: "report.json",
            source_path: reportPath,
            retention_class: params.retention,
            visibility: row.visibility,
            provenance: artifactProvenance,
          });
          report.artifact = artifactRecordToRef(artifact);
        } finally {
          await rm(tmpDir, { recursive: true, force: true }).catch(() => undefined);
        }
      }
      return report;
  }

  async get(input: { archive_id: string }, ctx: ServiceContext): Promise<ArchiveRecord> {
    requireScope(ctx, "read");
    const row = authorizeArchive(this.store.getArchive(input.archive_id), input.archive_id, ctx);
    return archiveRowToRecord(row, false);
  }

  async list(
    input: { cursor?: string; limit?: number; visibility?: "private" | "tenant" | "all" },
    ctx: ServiceContext,
  ): Promise<Page<ArchiveRecord>> {
    requireScope(ctx, "read");
    const limit = Math.min(Math.max(input.limit ?? 50, 1), 100);
    const visibility = input.visibility ?? "all";
    const queryHash = hashRequest({ visibility });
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
    const rows = this.store.listArchives(ctx.tenant_id, ctx.agent_id, visibility, limit + 1, cursorKey);
    const hasMore = rows.length > limit;
    const pageRows = rows.slice(0, limit);
    const items = pageRows.map((row) => archiveRowToRecord(row, false));
    const last = pageRows[pageRows.length - 1];
    const nextCursor = hasMore && last ? encodeKeysetCursor(queryHash, [last.created_at, last.archive_id]) : null;
    return { items, next_cursor: nextCursor, has_more: hasMore, total_estimate: items.length };
  }

  async delete(input: { archive_id: string }, ctx: ServiceContext): Promise<{ archive_id: string; deleted_at: string }> {
    requireScope(ctx, "write");
    const row = this.store.getArchive(input.archive_id);
    if (!row || row.tenant_id !== ctx.tenant_id || row.deleted_at !== null) {
      throw new AppError("E_NOT_FOUND", "Archive not found.", {
        details: { resource: "archive", id: input.archive_id },
      });
    }
    if (row.owner_agent_id !== ctx.agent_id && !ctx.scopes.includes("admin")) {
      throw new AppError("E_FORBIDDEN", "Only the owning agent may delete an archive.", {
        details: { reason: "archive_owner" },
      });
    }
    const deletedAt = nowIso(this.clock);
    this.store.transaction(() => {
      this.store.softDeleteArchive(row.archive_id, deletedAt);
      this.store.decrementBlobRefcount(row.tenant_id, row.sha256);
      writeAudit(this.store, ctx, {
        tool: "archive_service",
        action: "delete_archive",
        targetType: "archive",
        targetId: row.archive_id,
        outcome: "success",
        now: deletedAt,
      });
    });
    return { archive_id: row.archive_id, deleted_at: deletedAt };
  }

  async openBlob(
    input: { archive_id: string },
    ctx: ServiceContext,
  ): Promise<{ path: string; size_bytes: number; sha256: string }> {
    requireScope(ctx, "read");
    const row = authorizeArchive(this.store.getArchive(input.archive_id), input.archive_id, ctx);
    const blobPath = await ensureBlob(this.config.homeDir, row.tenant_id, row.sha256);
    return { path: blobPath, size_bytes: row.size_bytes, sha256: row.sha256 };
  }
}
