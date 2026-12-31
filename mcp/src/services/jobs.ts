import { randomBytes } from "node:crypto";
import { rm, unlink } from "node:fs/promises";
import { canonicalJson, requestHash } from "../canonical.js";
import {
  MAX_CONCURRENT_JOBS_PER_AGENT,
  MAX_CONCURRENT_JOBS_PER_TENANT,
  type ServerConfig,
} from "../config.js";
import { AppError, ERROR_CODES, isAppError, sanitizeHostPaths, sanitizeMessage, type ErrorCode } from "../errors.js";
import { newJobId, newRequestId } from "../ids.js";
import type { Logger } from "../log.js";
import type { JobHandle, Progress } from "../result.js";
import { SlidingWindowLimiter, type RateLimitDecision } from "../transport/rateLimit.js";
import type { JobRow, JobState, SqliteMetadataStore } from "../store/sqlite.js";
import type { ArtifactServiceImpl } from "./artifacts.js";
import {
  addDays,
  artifactRowToRef,
  blobPathFor,
  decodeKeysetCursor,
  encodeKeysetCursor,
  nowIso,
  parseJsonObject,
  requireScope,
  tmpDirFor,
  writeAudit,
  writeIdempotency,
} from "./helpers.js";
import type {
  ArtifactPutInput,
  ArtifactRecord,
  CancelJobResult,
  JobExecutor,
  JobProvenanceMeta,
  JobRunHelpers,
  JobService,
  JobStatus,
  Page,
  ResumeJobResult,
  ServiceContext,
  SubmitJobResult,
} from "./types.js";

const TERMINAL_STATES: JobState[] = ["succeeded", "failed", "cancelled"];
const MAX_CONCURRENT_PER_AGENT = 2;
const MAX_CONCURRENT_PER_TENANT = 4;
const LEASE_MS = 90_000;
const HEARTBEAT_MS = 15_000;
const WORKER_POLL_MS = 250;
const ERROR_CODE_SET = new Set<string>(ERROR_CODES);
const MAX_ERROR_DETAILS_CHARS = 4096;

function boundedErrorDetails(value: unknown): Record<string, unknown> | undefined {
  if (value === null || typeof value !== "object" || Array.isArray(value)) {
    return undefined;
  }
  const cleaned: Record<string, unknown> = {};
  for (const [key, entry] of Object.entries(value as Record<string, unknown>)) {
    if (entry !== undefined) {
      cleaned[key] = entry;
    }
  }
  if (Object.keys(cleaned).length === 0) {
    return undefined;
  }
  let serialized: string | undefined;
  try {
    serialized = JSON.stringify(cleaned);
  } catch {
    return { truncated: true };
  }
  if (serialized === undefined || serialized.length > MAX_ERROR_DETAILS_CHARS) {
    return { truncated: true };
  }
  return cleaned;
}

interface StoredJobError {
  code: ErrorCode;
  message: string;
  retryable: boolean;
  details?: Record<string, unknown>;
  source: "mcp" | "cli";
}

function parseStoredJobError(raw: string | null): StoredJobError | null {
  if (raw === null) {
    return null;
  }
  const parsed = parseJsonObject<Record<string, unknown>>(raw, {});
  const validCode = typeof parsed.code === "string" && ERROR_CODE_SET.has(parsed.code);
  const code: ErrorCode = validCode ? (parsed.code as ErrorCode) : "E_INTERNAL";
  const rawMessage = typeof parsed.message === "string" ? parsed.message : "Job failed.";
  const message = sanitizeMessage(sanitizeHostPaths(rawMessage), 1024);
  const retryable = validCode ? parsed.retryable === true : true;
  const details = boundedErrorDetails(parsed.details);
  const source = parsed.source === "cli" ? "cli" : "mcp";
  return { code, message, retryable, ...(details !== undefined ? { details } : {}), source };
}

class JobCancelledError extends Error {
  constructor() {
    super("Job was cancelled.");
    this.name = "JobCancelledError";
  }
}

function defaultProgress(state: JobState): Progress {
  return { phase: state, done: 0, total: null, unit: "records", pct: null };
}

function sleep(ms: number): Promise<void> {
  return new Promise((resolve) => setTimeout(resolve, ms));
}

function jobMetaFromRow(row: JobRow): JobProvenanceMeta {
  const checkpoint = parseJsonObject<Record<string, unknown>>(row.checkpoint_json, {});
  const requestId =
    typeof checkpoint.request_id === "string" && /^req_[0-9A-HJKMNP-TV-Z]{26}$/.test(checkpoint.request_id)
      ? checkpoint.request_id
      : `req_${row.job_id.slice(4)}`;
  const generatedAt =
    typeof checkpoint.generated_at === "string" && checkpoint.generated_at.length > 0
      ? checkpoint.generated_at
      : row.created_at;
  return { request_id: requestId, generated_at: generatedAt };
}

function initialCheckpoint(input: {
  request_hash: string;
  request_id: string;
  generated_at: string;
  phase: string;
}): string {
  return JSON.stringify({
    schema: "moon-warc.checkpoint/1",
    request_hash: input.request_hash,
    request_id: input.request_id,
    generated_at: input.generated_at,
    phase: input.phase,
    records_processed: 0,
    byte_offset: 0,
    documents_written: 0,
    temp_files: [],
    adapter_state: { cli_resume_supported: false },
    updated_at: input.generated_at,
  });
}

function publicErrorFromJson(raw: string | null): JobStatus["error"] {
  const stored = parseStoredJobError(raw);
  if (!stored) {
    return null;
  }
  return {
    code: stored.code,
    message: stored.message,
    retryable: stored.retryable,
    ...(stored.details !== undefined ? { details: stored.details } : {}),
  };
}

export function jobErrorFromRow(row: JobRow): AppError | null {
  const stored = parseStoredJobError(row.error_json);
  if (!stored) {
    return null;
  }
  return new AppError(stored.code, stored.message, {
    retryable: stored.retryable,
    details: stored.details,
    source: stored.source,
  });
}

function errorToJson(err: AppError): string {
  const details = boundedErrorDetails(err.details);
  return JSON.stringify({
    code: err.code,
    message: sanitizeMessage(sanitizeHostPaths(err.message), 1024),
    retryable: err.retryable,
    ...(details !== undefined ? { details } : {}),
    source: err.source,
  });
}

export class JobServiceImpl implements JobService {
  private readonly executors = new Map<string, JobExecutor>();
  private readonly workerId: string;
  private readonly activeRuns = new Map<string, { abort: AbortController; workerId: string; cancelRequested: boolean }>();
  private readonly submitLimiter: SlidingWindowLimiter;
  private readonly syncHeartbeats = new Map<string, NodeJS.Timeout>();
  private activeWorkers = 0;
  private stopped = false;
  private stopping = false;
  private wakeResolvers: Array<() => void> = [];

  constructor(
    private readonly store: SqliteMetadataStore,
    private readonly config: ServerConfig,
    private readonly clock: () => Date,
    private readonly logger: Logger,
    private readonly artifacts?: ArtifactServiceImpl,
  ) {
    this.workerId = `worker-${process.pid}-${randomBytes(4).toString("hex")}`;
    this.submitLimiter = new SlidingWindowLimiter(this.config.jobSubmitRpm, 60_000, () => this.clock().getTime());
  }

  checkSubmitRate(tenantId: string, agentId: string, count = 1): RateLimitDecision {
    return this.submitLimiter.checkMany(`${tenantId}:${agentId}`, count);
  }

  registerExecutor(toolName: string, executor: JobExecutor): void {
    this.executors.set(toolName, executor);
    if (this.store.hasQueuedJobs([toolName])) {
      this.wake();
    }
  }

  wake(): void {
    if (this.stopped) {
      return;
    }
    const resolvers = this.wakeResolvers;
    this.wakeResolvers = [];
    for (const resolve of resolvers) {
      resolve();
    }
    const toolNames = [...this.executors.keys()];
    if (!this.store.hasQueuedJobs(toolNames)) {
      return;
    }
    const target = Math.max(1, this.config.workers ?? 1);
    while (this.activeWorkers < target) {
      this.activeWorkers += 1;
      void this.workerLoop().finally(() => {
        this.activeWorkers -= 1;
        if (!this.stopped && this.activeWorkers === 0 && this.store.hasQueuedJobs([...this.executors.keys()])) {
          this.wake();
        }
      });
    }
  }

  stop(): void {
    this.stopped = true;
    this.stopping = true;
    for (const timer of this.syncHeartbeats.values()) {
      clearInterval(timer);
    }
    this.syncHeartbeats.clear();
    for (const run of this.activeRuns.values()) {
      run.abort.abort();
    }
    const resolvers = this.wakeResolvers;
    this.wakeResolvers = [];
    for (const resolve of resolvers) {
      resolve();
    }
  }

  private waitForWake(ms: number): Promise<void> {
    return new Promise((resolve) => {
      let settled = false;
      const finish = (): void => {
        if (settled) {
          return;
        }
        settled = true;
        clearTimeout(timer);
        const index = this.wakeResolvers.indexOf(finish);
        if (index >= 0) {
          this.wakeResolvers.splice(index, 1);
        }
        resolve();
      };
      const timer = setTimeout(finish, ms);
      timer.unref?.();
      this.wakeResolvers.push(finish);
    });
  }

  private async workerLoop(): Promise<void> {
    let consecutiveErrors = 0;
    while (!this.stopped) {
      try {
        const toolNames = [...this.executors.keys()];
        const now = nowIso(this.clock);
        const leaseExpires = new Date(this.clock().getTime() + LEASE_MS).toISOString();
        const job = this.store.claimJob(
          this.workerId,
          now,
          leaseExpires,
          MAX_CONCURRENT_PER_AGENT,
          MAX_CONCURRENT_PER_TENANT,
          toolNames,
        );
        if (!job) {
          if (!this.store.hasQueuedJobs(toolNames)) {
            return;
          }
          await this.waitForWake(WORKER_POLL_MS);
          continue;
        }
        consecutiveErrors = 0;
        await this.runJob(job);
      } catch (err) {
        consecutiveErrors += 1;
        this.logger.error("worker loop iteration failed", {
          error: err instanceof Error ? err.message : String(err),
          consecutive_errors: consecutiveErrors,
        });
        if (consecutiveErrors >= 10) {
          this.logger.error("worker loop stopped after repeated failures");
          return;
        }
        await sleep(WORKER_POLL_MS);
      }
    }
  }

  private async runJob(job: JobRow): Promise<void> {
    const workerId = this.workerId;
    const abort = new AbortController();
    const activeRun = { abort, workerId, cancelRequested: false };
    this.activeRuns.set(job.job_id, activeRun);
    const meta = jobMetaFromRow(job);
    const ctx: ServiceContext = {
      tenant_id: job.tenant_id,
      agent_id: job.agent_id,
      scopes: [...this.config.scopes],
      request_id: meta.request_id,
      transport: "stdio",
      signal: abort.signal,
    };
    const createdArtifacts: string[] = [];
    let checkpoint = parseJsonObject<Record<string, unknown>>(job.checkpoint_json, {});
    let leaseLost = false;
    let budgetExceeded = false;
    let committed = false;
    const helpers: JobRunHelpers = {
      meta,
      updateProgress: (progress: Progress): void => {
        this.store.updateJobProgressLease(job.job_id, workerId, JSON.stringify(progress), nowIso(this.clock));
      },
      writeCheckpoint: (patch: Record<string, unknown>): void => {
        const now = nowIso(this.clock);
        checkpoint = {
          ...checkpoint,
          ...patch,
          schema: "moon-warc.checkpoint/1",
          request_hash: job.request_hash,
          request_id: meta.request_id,
          generated_at: meta.generated_at,
          updated_at: now,
        };
        this.store.updateJobCheckpointLease(job.job_id, workerId, JSON.stringify(checkpoint), now);
      },
      putArtifact: async (input: ArtifactPutInput): Promise<ArtifactRecord> => {
        if (abort.signal.aborted) {
          throw new JobCancelledError();
        }
        if (!this.artifacts) {
          throw new AppError("E_INTERNAL", "Artifact service is not available to the job worker.");
        }
        const record = await this.artifacts.put({ ...input, partial: true }, ctx);
        createdArtifacts.push(record.artifact_id);
        if (abort.signal.aborted) {
          await this.deleteArtifactRecord(record.artifact_id, ctx);
          throw new JobCancelledError();
        }
        return { ...record, partial: false };
      },
      deleteArtifact: async (artifactId: string): Promise<void> => {
        await this.deleteArtifactRecord(artifactId, ctx);
        const index = createdArtifacts.indexOf(artifactId);
        if (index >= 0) {
          createdArtifacts.splice(index, 1);
        }
      },
    };
    const heartbeat = setInterval(() => {
      const now = nowIso(this.clock);
      const leaseExpires = new Date(this.clock().getTime() + LEASE_MS).toISOString();
      if (!this.store.heartbeatJob(job.job_id, workerId, now, leaseExpires)) {
        leaseLost = true;
        abort.abort();
      }
    }, HEARTBEAT_MS);
    heartbeat.unref?.();
    const wallClock = setTimeout(() => {
      budgetExceeded = true;
      abort.abort();
    }, this.config.maxJobSeconds * 1000);
    wallClock.unref?.();
    try {
      const current = this.store.getJob(job.job_id);
      if (!current || current.state === "cancelling" || current.cancel_requested_at !== null) {
        await this.deleteArtifacts(createdArtifacts, ctx);
        await this.markCancelled(job, workerId, ctx);
        return;
      }
      const executor = this.executors.get(job.tool_name);
      if (!executor) {
        throw new AppError("E_INTERNAL", `No executor registered for ${job.tool_name}.`);
      }
      await sleep(120);
      if (abort.signal.aborted) {
        if (budgetExceeded && !activeRun.cancelRequested) {
          throw new AppError("E_BUDGET_EXCEEDED", `Job exceeded MAX_JOB_SECONDS (${this.config.maxJobSeconds}).`, {
            details: { budget: "MAX_JOB_SECONDS", limit: this.config.maxJobSeconds },
          });
        }
        throw new JobCancelledError();
      }
      const result = await executor(job, ctx, abort.signal, helpers);
      if (abort.signal.aborted || leaseLost) {
        await this.deleteArtifacts(createdArtifacts, ctx);
        if (this.stopping || leaseLost) {
          return;
        }
        if (budgetExceeded && !activeRun.cancelRequested) {
          const appErr = new AppError("E_BUDGET_EXCEEDED", `Job exceeded MAX_JOB_SECONDS (${this.config.maxJobSeconds}).`, {
            details: { budget: "MAX_JOB_SECONDS", limit: this.config.maxJobSeconds },
          });
          const now = nowIso(this.clock);
          const failed = this.store.failJobLease(job.job_id, workerId, errorToJson(appErr), now);
          if (failed) {
            this.safeWriteAudit(ctx, {
              tool: job.tool_name,
              action: "fail_job",
              targetType: "job",
              targetId: job.job_id,
              outcome: "error",
              errorCode: appErr.code,
              now,
            });
          }
          return;
        }
        await this.markCancelled(job, workerId, ctx);
        return;
      }
      const now = nowIso(this.clock);
      const progress: Progress = { phase: "done", done: 1, total: 1, unit: "records", pct: 100 };
      const completed = this.store.transaction(() => {
        const ok = this.store.completeJobLease(
          job.job_id,
          workerId,
          JSON.stringify(result),
          JSON.stringify(progress),
          now,
        );
        if (ok) {
          this.store.commitJobArtifacts(job.job_id);
        }
        if (ok && job.idempotency_key) {
          this.store.setIdempotencyResponse(
            job.tenant_id,
            job.agent_id,
            job.tool_name,
            job.idempotency_key,
            JSON.stringify(result),
          );
        }
        return ok;
      });
      if (!completed) {
        await this.deleteArtifacts(createdArtifacts, ctx);
        const latest = this.store.getJob(job.job_id);
        if (latest && (latest.state === "cancelling" || latest.cancel_requested_at !== null)) {
          await this.markCancelled(job, workerId, ctx);
        }
        return;
      }
      committed = true;
      this.safeWriteAudit(ctx, {
        tool: job.tool_name,
        action: "complete_job",
        targetType: "job",
        targetId: job.job_id,
        outcome: "success",
        now,
      });
      await this.cleanupJobTmp(job);
    } catch (err) {
      try {
        if (!committed) {
          await this.deleteArtifacts(createdArtifacts, ctx);
        }
        if (this.stopping) {
          return;
        }
        const latest = this.store.getJob(job.job_id);
        const cancelRequested =
          activeRun.cancelRequested ||
          latest?.state === "cancelling" ||
          latest?.cancel_requested_at !== null;
        const cancelled = cancelRequested || leaseLost || err instanceof JobCancelledError;
        if (cancelled && !leaseLost) {
          await this.markCancelled(job, workerId, ctx);
        } else if (!leaseLost) {
          const appErr = budgetExceeded
            ? new AppError("E_BUDGET_EXCEEDED", `Job exceeded MAX_JOB_SECONDS (${this.config.maxJobSeconds}).`, {
                details: { budget: "MAX_JOB_SECONDS", limit: this.config.maxJobSeconds },
              })
            : isAppError(err)
              ? err
              : new AppError("E_INTERNAL", err instanceof Error ? err.message : String(err));
          const now = nowIso(this.clock);
          const failed = this.store.failJobLease(job.job_id, workerId, errorToJson(appErr), now);
          if (failed) {
            this.safeWriteAudit(ctx, {
              tool: job.tool_name,
              action: "fail_job",
              targetType: "job",
              targetId: job.job_id,
              outcome: "error",
              errorCode: appErr.code,
              now,
            });
            await this.cleanupJobTmp(job);
          }
        }
      } catch (cleanupErr) {
        this.logger.error("job failure cleanup encountered an error", {
          job_id: job.job_id,
          error: cleanupErr instanceof Error ? cleanupErr.message : String(cleanupErr),
        });
      }
    } finally {
      clearInterval(heartbeat);
      clearTimeout(wallClock);
      this.activeRuns.delete(job.job_id);
    }
  }

  private safeWriteAudit(
    ctx: ServiceContext,
    entry: Parameters<typeof writeAudit>[2],
  ): void {
    try {
      writeAudit(this.store, ctx, entry);
    } catch (err) {
      this.logger.error("audit write failed", {
        action: entry.action,
        error: err instanceof Error ? err.message : String(err),
      });
    }
  }

  private internalCleanupContext(ctx: ServiceContext): ServiceContext {
    const scopes = new Set(ctx.scopes);
    scopes.add("write");
    scopes.add("admin");
    return { ...ctx, scopes: [...scopes] };
  }

  private async purgePartialArtifacts(jobId: string, ctx: ServiceContext): Promise<void> {
    for (const row of this.store.listPartialArtifactsByJob(jobId)) {
      await this.deleteArtifactRecord(row.artifact_id, this.internalCleanupContext(ctx));
    }
  }

  private async markCancelled(job: JobRow, workerId: string, ctx: ServiceContext): Promise<void> {
    const now = nowIso(this.clock);
    const cancelled = this.store.cancelJobLease(job.job_id, workerId, now);
    if (cancelled) {
      this.safeWriteAudit(ctx, {
        tool: job.tool_name,
        action: "cancel_job",
        targetType: "job",
        targetId: job.job_id,
        outcome: "success",
        now,
      });
    }
    await this.purgePartialArtifacts(job.job_id, ctx);
    await this.cleanupJobTmp(job);
  }

  private async cleanupJobTmp(job: JobRow): Promise<void> {
    await rm(tmpDirFor(this.config.homeDir, job.tenant_id, job.job_id), {
      recursive: true,
      force: true,
    }).catch(() => undefined);
  }

  private async deleteArtifacts(artifactIds: string[], ctx: ServiceContext): Promise<void> {
    for (const artifactId of artifactIds) {
      await this.deleteArtifactRecord(artifactId, ctx);
    }
    artifactIds.length = 0;
  }

  private async deleteArtifactRecord(artifactId: string, ctx: ServiceContext): Promise<void> {
    if (!this.artifacts) {
      return;
    }
    try {
      await this.artifacts.delete({ artifact_id: artifactId }, this.internalCleanupContext(ctx));
    } catch (err) {
      this.logger.warn("failed to delete artifact during job cleanup", {
        artifact_id: artifactId,
        error: err instanceof Error ? err.message : String(err),
      });
    }
  }

  async submit(
    input: {
      tool_name: string;
      archive_id?: string;
      request: unknown;
      request_hash: string;
      idempotency_key?: string;
      max_attempts?: number;
      priority?: number;
      wake?: boolean;
    },
    ctx: ServiceContext,
  ): Promise<SubmitJobResult> {
    requireScope(ctx, "run");
    if (ctx.submit_rate_checked !== true) {
      const decision = this.checkSubmitRate(ctx.tenant_id, ctx.agent_id);
      if (!decision.allowed) {
        throw new AppError("E_RATE_LIMITED", "Job submit rate limit exceeded.", {
          retryable: true,
          details: {
            retry_after_ms: decision.retryAfterMs,
            scope: "agent",
            limit: "JOB_SUBMIT_RPM",
            max: this.config.jobSubmitRpm,
          },
        });
      }
    }
    const now = nowIso(this.clock);
    const result = this.store.transaction(() => {
      this.store.ensureAgent(ctx.tenant_id, ctx.agent_id, now);
      const key = input.idempotency_key;
      if (key) {
        const existing = this.store.getIdempotency(ctx.tenant_id, ctx.agent_id, input.tool_name, key);
        if (existing) {
          if (existing.expires_at <= now) {
            this.store.deleteIdempotency(ctx.tenant_id, ctx.agent_id, input.tool_name, key);
          } else {
            if (existing.request_hash !== input.request_hash) {
              throw new AppError("E_IDEMPOTENCY_CONFLICT", "Idempotency key was reused with different arguments.", {
                details: {
                  existing_job_id: existing.job_id ?? undefined,
                  existing_request_hash: existing.request_hash,
                },
              });
            }
            if (existing.job_id) {
              const job = this.store.getJob(existing.job_id);
              if (job) {
                return { job, created: false, idempotency_replayed: job.state === "succeeded" };
              }
              this.store.deleteIdempotency(ctx.tenant_id, ctx.agent_id, input.tool_name, key);
            } else {
              throw new AppError("E_IDEMPOTENCY_CONFLICT", "Idempotency key is already bound to a non-job response.", {
                details: { existing_request_hash: existing.request_hash },
              });
            }
          }
        }
      }
      const activeTenant = this.store.countActiveJobs(ctx.tenant_id);
      if (activeTenant >= MAX_CONCURRENT_JOBS_PER_TENANT) {
        throw new AppError("E_RATE_LIMITED", "Tenant job concurrency limit exceeded.", {
          details: {
            scope: "tenant",
            retry_after_ms: 1000,
            limit: "MAX_CONCURRENT_JOBS_PER_TENANT",
            max: MAX_CONCURRENT_JOBS_PER_TENANT,
          },
        });
      }
      const activeAgent = this.store.countActiveJobs(ctx.tenant_id, ctx.agent_id);
      if (activeAgent >= MAX_CONCURRENT_JOBS_PER_AGENT) {
        throw new AppError("E_RATE_LIMITED", "Agent job concurrency limit exceeded.", {
          details: {
            scope: "agent",
            retry_after_ms: 1000,
            limit: "MAX_CONCURRENT_JOBS_PER_AGENT",
            max: MAX_CONCURRENT_JOBS_PER_AGENT,
          },
        });
      }
      const jobId = newJobId(this.clock().getTime());
      const row: JobRow = {
        job_id: jobId,
        tenant_id: ctx.tenant_id,
        agent_id: ctx.agent_id,
        tool_name: input.tool_name,
        archive_id: input.archive_id ?? null,
        state: "queued",
        attempt: 0,
        max_attempts: input.max_attempts ?? 3,
        priority: input.priority ?? 0,
        progress_json: JSON.stringify(defaultProgress("queued")),
        request_json: canonicalJson(input.request),
        request_hash: input.request_hash,
        idempotency_key: input.idempotency_key ?? null,
        checkpoint_json: initialCheckpoint({
          request_hash: input.request_hash,
          request_id: ctx.request_id,
          generated_at: now,
          phase: "queued",
        }),
        result_json: null,
        error_json: null,
        cancel_requested_at: null,
        cancel_reason: null,
        lease_owner: null,
        lease_expires_at: null,
        heartbeat_at: null,
        created_at: now,
        started_at: null,
        updated_at: now,
        finished_at: null,
      };
      this.store.insertJob(row);
      if (key) {
        writeIdempotency(this.store, ctx, input.tool_name, key, input.request_hash, jobId, null, now);
      }
      writeAudit(this.store, ctx, {
        tool: input.tool_name,
        action: "submit_job",
        targetType: "job",
        targetId: jobId,
        outcome: "success",
        detail: { archive_id: input.archive_id ?? null },
        now,
      });
      return { job: row, created: true, idempotency_replayed: false };
    });
    if (result.job.state === "queued" && input.wake !== false) {
      this.wake();
    }
    return result;
  }

  startSync(jobId: string, ctx: ServiceContext): { attempt: number; startedAt: string; signal: AbortSignal } {
    const now = nowIso(this.clock);
    const started = this.store.transaction(() => {
      const row = this.store.getJob(jobId);
      if (!row) {
        throw new AppError("E_NOT_FOUND", "Job not found.", { details: { resource: "job", id: jobId } });
      }
      if (row.state !== "queued") {
        throw new AppError("E_CONFLICT", `Job is not queued (state=${row.state}).`, {
          details: { state: row.state, job_id: jobId },
        });
      }
      const attempt = row.attempt + 1;
      const leaseExpires = new Date(this.clock().getTime() + LEASE_MS).toISOString();
      this.store.updateJob(jobId, {
        state: "running",
        attempt,
        lease_owner: "sync-worker",
        lease_expires_at: leaseExpires,
        heartbeat_at: now,
        started_at: row.started_at ?? now,
        updated_at: now,
        progress_json: JSON.stringify({ phase: "running", done: 0, total: null, unit: "records", pct: null }),
      });
      this.store.insertJobAttempt({
        job_id: jobId,
        attempt,
        state: "running",
        worker_id: "sync-worker",
        started_at: now,
        finished_at: null,
        error_json: null,
      });
      return { attempt, startedAt: now };
    });
    const abort = new AbortController();
    const activeRun = { abort, workerId: "sync-worker", cancelRequested: false };
    this.activeRuns.set(jobId, activeRun);
    const heartbeat = setInterval(() => {
      const heartbeatNow = nowIso(this.clock);
      const leaseExpires = new Date(this.clock().getTime() + LEASE_MS).toISOString();
      if (!this.store.heartbeatJob(jobId, "sync-worker", heartbeatNow, leaseExpires)) {
        activeRun.cancelRequested = true;
        abort.abort();
      }
    }, HEARTBEAT_MS);
    heartbeat.unref?.();
    this.syncHeartbeats.set(jobId, heartbeat);
    void ctx;
    return { ...started, signal: abort.signal };
  }

  private finishSyncRun(jobId: string): void {
    const timer = this.syncHeartbeats.get(jobId);
    if (timer) {
      clearInterval(timer);
      this.syncHeartbeats.delete(jobId);
    }
    const active = this.activeRuns.get(jobId);
    if (active?.workerId === "sync-worker") {
      this.activeRuns.delete(jobId);
    }
  }

  completeSync(jobId: string, attempt: number, result: unknown, ctx: ServiceContext): boolean {
    const now = nowIso(this.clock);
    const progress: Progress = { phase: "completed", done: 1, total: 1, unit: "records", pct: 100 };
    try {
      return this.store.transaction(() => {
        const ok = this.store.completeSyncJob(
          jobId,
          attempt,
          JSON.stringify(result),
          JSON.stringify(progress),
          now,
        );
        if (!ok) {
          return false;
        }
        writeAudit(this.store, ctx, {
          tool: "validate_archive",
          action: "complete_job",
          targetType: "job",
          targetId: jobId,
          outcome: "success",
          now,
        });
        return true;
      });
    } finally {
      this.finishSyncRun(jobId);
    }
  }

  failSync(jobId: string, attempt: number, err: AppError, ctx: ServiceContext): boolean {
    const now = nowIso(this.clock);
    const errorJson = errorToJson(err);
    try {
      return this.store.transaction(() => {
        const ok = this.store.failSyncJob(jobId, attempt, errorJson, now);
        if (!ok) {
          return false;
        }
        writeAudit(this.store, ctx, {
          tool: "validate_archive",
          action: "fail_job",
          targetType: "job",
          targetId: jobId,
          outcome: "error",
          errorCode: err.code,
          now,
        });
        return true;
      });
    } finally {
      this.finishSyncRun(jobId);
    }
  }

  cancelSync(jobId: string, ctx: ServiceContext, reason?: string): boolean {
    const now = nowIso(this.clock);
    try {
      const cancelled = this.store.cancelJobLease(jobId, "sync-worker", now);
      if (cancelled) {
        writeAudit(this.store, ctx, {
          tool: "validate_archive",
          action: "cancel_job",
          targetType: "job",
          targetId: jobId,
          outcome: "success",
          detail: reason ? { reason } : undefined,
          now,
        });
      }
      return cancelled;
    } finally {
      this.finishSyncRun(jobId);
    }
  }


  private loadVisibleJob(jobId: string, ctx: ServiceContext): JobRow {
    const row = this.store.getJob(jobId);
    if (!row || row.tenant_id !== ctx.tenant_id) {
      throw new AppError("E_NOT_FOUND", "Job not found.", {
        details: { resource: "job", id: jobId },
      });
    }
    if (row.agent_id !== ctx.agent_id && !ctx.scopes.includes("admin")) {
      throw new AppError("E_FORBIDDEN", "Job belongs to another agent.", {
        details: { reason: "job_owner" },
      });
    }
    return row;
  }

  private toStatus(
    row: JobRow,
    options: { includeResult: boolean; includeArtifacts: boolean },
  ): JobStatus {
    const progress = parseJsonObject<Progress>(row.progress_json, defaultProgress(row.state));
    const error = publicErrorFromJson(row.error_json);
    let result: unknown = null;
    if (options.includeResult && row.state === "succeeded" && row.result_json !== null) {
      try {
        result = JSON.parse(row.result_json);
      } catch {
        result = null;
      }
    }
    let artifacts: JobStatus["artifacts"] = [];
    let artifactsTruncated = false;
    if (options.includeArtifacts) {
      const rows = this.store.listArtifactsByJob(row.job_id, nowIso(this.clock)).filter((artifact) => artifact.partial === 0);
      artifactsTruncated = rows.length > 128;
      artifacts = rows.slice(0, 128).map((artifact) => artifactRowToRef(artifact));
    }
    const resumable =
      row.attempt < row.max_attempts &&
      (row.state === "interrupted" ||
        (row.state === "failed" && error?.retryable === true) ||
        row.state === "cancelled");
    return {
      job_id: row.job_id,
      tool: row.tool_name,
      state: row.state,
      attempt: row.attempt,
      max_attempts: row.max_attempts,
      progress,
      created_at: row.created_at,
      started_at: row.started_at,
      updated_at: row.updated_at,
      finished_at: row.finished_at,
      cancel_requested: row.cancel_requested_at !== null,
      resumable,
      result,
      artifacts,
      artifacts_truncated: artifactsTruncated,
      error,
    };
  }

  async get(
    input: { job_id: string; include_result?: boolean; include_artifacts?: boolean },
    ctx: ServiceContext,
  ): Promise<JobStatus> {
    requireScope(ctx, "read");
    const row = this.loadVisibleJob(input.job_id, ctx);
    return this.toStatus(row, {
      includeResult: input.include_result !== false,
      includeArtifacts: input.include_artifacts !== false,
    });
  }

  async wait(
    input: { job_id: string; wait_seconds: number; include_result?: boolean; include_artifacts?: boolean },
    ctx: ServiceContext,
  ): Promise<JobStatus> {
    requireScope(ctx, "read");
    const waitSeconds = Number.isFinite(input.wait_seconds)
      ? Math.min(Math.max(input.wait_seconds, 0), 60)
      : 0;
    if (waitSeconds > 0) {
      const row = this.loadVisibleJob(input.job_id, ctx);
      if (row.state === "queued") {
        this.wake();
      }
    }
    const deadline = this.clock().getTime() + waitSeconds * 1000;
    for (;;) {
      const status = await this.get(
        {
          job_id: input.job_id,
          include_result: input.include_result,
          include_artifacts: input.include_artifacts,
        },
        ctx,
      );
      if (TERMINAL_STATES.includes(status.state) || this.clock().getTime() >= deadline) {
        return status;
      }
      await sleep(50);
    }
  }

  async cancel(
    input: { job_id: string; reason?: string; grace_seconds?: number },
    ctx: ServiceContext,
  ): Promise<CancelJobResult> {
    requireScope(ctx, "cancel");
    let row = this.loadVisibleJob(input.job_id, ctx);
    if (row.state === "succeeded" || row.state === "failed") {
      throw new AppError("E_JOB_NOT_CANCELLABLE", `Job is already ${row.state}.`, {
        details: { state: row.state },
      });
    }
    if (row.state === "cancelled") {
      return { ...this.toStatus(row, { includeResult: true, includeArtifacts: true }), already_terminal: true };
    }
    const now = nowIso(this.clock);
    const reason = input.reason ? sanitizeMessage(input.reason, 256) : null;
    if (row.state === "queued" || row.state === "interrupted") {
      const changed = this.store.transaction(() => {
        const ok = this.store.updateJobIfState(row.job_id, ["queued", "interrupted"], {
          state: "cancelled",
          cancel_requested_at: now,
          cancel_reason: reason,
          lease_owner: null,
          lease_expires_at: null,
          finished_at: now,
          updated_at: now,
        });
        if (ok) {
          writeAudit(this.store, ctx, {
            tool: "cancel_job",
            action: "cancel_job",
            targetType: "job",
            targetId: row.job_id,
            outcome: "success",
            now,
          });
        }
        return ok;
      });
      if (changed) {
        await this.purgePartialArtifacts(row.job_id, ctx);
        const updated = this.loadVisibleJob(row.job_id, ctx);
        return { ...this.toStatus(updated, { includeResult: true, includeArtifacts: true }), already_terminal: false };
      }
      row = this.loadVisibleJob(row.job_id, ctx);
      if (row.state === "succeeded" || row.state === "failed") {
        throw new AppError("E_JOB_NOT_CANCELLABLE", `Job is already ${row.state}.`, {
          details: { state: row.state },
        });
      }
      if (row.state === "cancelled") {
        return { ...this.toStatus(row, { includeResult: true, includeArtifacts: true }), already_terminal: true };
      }
    }
    if (row.state === "running") {
      const changed = this.store.transaction(() => {
        const ok = this.store.updateJobIfState(row.job_id, ["running"], {
          state: "cancelling",
          cancel_requested_at: now,
          cancel_reason: reason,
          updated_at: now,
        });
        if (ok) {
          writeAudit(this.store, ctx, {
            tool: "cancel_job",
            action: "cancel_job",
            targetType: "job",
            targetId: row.job_id,
            outcome: "success",
            now,
          });
        }
        return ok;
      });
      if (!changed) {
        const current = this.loadVisibleJob(row.job_id, ctx);
        if (current.state === "succeeded" || current.state === "failed") {
          throw new AppError("E_JOB_NOT_CANCELLABLE", `Job is already ${current.state}.`, {
            details: { state: current.state },
          });
        }
        if (current.state === "cancelled") {
          return { ...this.toStatus(current, { includeResult: true, includeArtifacts: true }), already_terminal: true };
        }
      }
    }
    const active = this.activeRuns.get(row.job_id);
    if (active) {
      active.cancelRequested = true;
      active.abort.abort();
    }
    const requestedGrace = input.grace_seconds ?? 5;
    const graceSeconds = Number.isFinite(requestedGrace) ? Math.min(Math.max(requestedGrace, 0), 30) : 5;
    const deadline = this.clock().getTime() + graceSeconds * 1000;
    for (;;) {
      const current = this.loadVisibleJob(row.job_id, ctx);
      if (TERMINAL_STATES.includes(current.state)) {
        return {
          ...this.toStatus(current, { includeResult: true, includeArtifacts: true }),
          already_terminal: false,
        };
      }
      if (this.clock().getTime() >= deadline) {
        return {
          ...this.toStatus(current, { includeResult: true, includeArtifacts: true }),
          already_terminal: false,
          poll_after_ms: 500,
        };
      }
      await sleep(50);
    }
  }

  async resume(input: { job_id: string; wake?: boolean }, ctx: ServiceContext): Promise<ResumeJobResult> {
    requireScope(ctx, "run");
    const now = nowIso(this.clock);
    const result = this.store.transaction(() => {
      const row = this.loadVisibleJob(input.job_id, ctx);
      if (row.state === "succeeded" || row.state === "queued" || row.state === "running" || row.state === "cancelling") {
        return { ...this.toStatus(row, { includeResult: true, includeArtifacts: true }), resumed: false };
      }
      if (row.attempt >= row.max_attempts) {
        throw new AppError("E_JOB_NOT_RESUMABLE", "Job has exhausted its attempts.", {
          details: { state: row.state, attempt: row.attempt, max_attempts: row.max_attempts },
        });
      }
      if (row.state === "failed") {
        const error = publicErrorFromJson(row.error_json);
        if (error?.retryable !== true) {
          throw new AppError("E_JOB_NOT_RESUMABLE", "Job failed with a non-retryable error.", {
            details: { state: row.state, attempt: row.attempt, max_attempts: row.max_attempts },
          });
        }
      }
      const checkpoint = parseJsonObject<Record<string, unknown>>(row.checkpoint_json, {});
      const nextCheckpoint = {
        ...checkpoint,
        schema: "moon-warc.checkpoint/1",
        request_hash: row.request_hash,
        request_id: ctx.request_id,
        generated_at: now,
        phase: "queued",
        updated_at: now,
      };
      const changed = this.store.updateJobIfState(row.job_id, [row.state], {
        state: "queued",
        error_json: null,
        finished_at: null,
        cancel_requested_at: null,
        cancel_reason: null,
        checkpoint_json: JSON.stringify(nextCheckpoint),
        updated_at: now,
      });
      if (!changed) {
        const latest = this.loadVisibleJob(row.job_id, ctx);
        return { ...this.toStatus(latest, { includeResult: true, includeArtifacts: true }), resumed: false };
      }
      writeAudit(this.store, ctx, {
        tool: "resume_job",
        action: "resume_job",
        targetType: "job",
        targetId: row.job_id,
        outcome: "success",
        now,
      });
      const updated = this.loadVisibleJob(row.job_id, ctx);
      return { ...this.toStatus(updated, { includeResult: true, includeArtifacts: true }), resumed: true };
    });
    if (result.resumed) {
      await this.purgePartialArtifacts(result.job_id, ctx);
      if (input.wake !== false) {
        this.wake();
      }
    }
    return result;
  }

  async list(
    input: { state?: JobState; cursor?: string; limit?: number },
    ctx: ServiceContext,
  ): Promise<Page<JobStatus>> {
    requireScope(ctx, "read");
    const limit = Math.min(Math.max(input.limit ?? 50, 1), 100);
    const queryHash = requestHash({ state: input.state ?? null });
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
    const rows = this.store.listJobs(ctx.tenant_id, ctx.agent_id, input.state, limit + 1, cursorKey);
    const hasMore = rows.length > limit;
    const pageRows = rows.slice(0, limit);
    const items = pageRows.map((row) => this.toStatus(row, { includeResult: false, includeArtifacts: false }));
    const last = pageRows[pageRows.length - 1];
    const nextCursor = hasMore && last ? encodeKeysetCursor(queryHash, [last.created_at, last.job_id]) : null;
    return { items, next_cursor: nextCursor, has_more: hasMore, total_estimate: items.length };
  }

  async reap(input: { now: string }, ctx: ServiceContext): Promise<{ interrupted: number; expired_artifacts: number }> {
    requireScope(ctx, "admin");
    const interrupted = this.store.reapExpiredLeases(input.now);
    const cutoff = new Date(Date.parse(input.now) - 60_000).toISOString();
    this.store.markStuckCancelling(input.now, cutoff);
    this.store.deleteExpiredIdempotency(input.now);
    this.store.deleteExpiredAudit(addDays(input.now, -90));
    let expired = this.store.listExpiredArtifacts(input.now).length;
    if (this.artifacts) {
      try {
        const report = await this.artifacts.gc({ now: input.now }, ctx);
        expired = report.expired;
      } catch (err) {
        this.logger.debug("artifact gc during reap failed", {
          error: err instanceof Error ? err.message : String(err),
        });
      }
    }
    const terminalCutoff = addDays(input.now, -30);
    this.store.expireStaleInterruptedJobs(
      terminalCutoff,
      input.now,
      errorToJson(
        new AppError("E_BUDGET_EXCEEDED", "Interrupted job was not resumed within the job retention window.", {
          details: { budget: "RETENTION_JOB_DAYS" },
        }),
      ),
    );
    for (const job of this.store.listTerminalJobsBefore(terminalCutoff)) {
      this.store.deleteJob(job.job_id);
    }
    const blobCutoff = addDays(input.now, -1);
    for (const blob of this.store.listOrphanBlobs(blobCutoff)) {
      this.store.deleteBlob(blob.tenant_id, blob.sha256);
      await unlink(blobPathFor(this.config.homeDir, blob.tenant_id, blob.sha256)).catch(() => undefined);
    }
    this.logger.debug("reaper completed", { interrupted, expired_artifacts: expired });
    return { interrupted, expired_artifacts: expired };
  }
}

export function errorToAppError(err: unknown): AppError {
  if (isAppError(err)) {
    return err;
  }
  return new AppError("E_INTERNAL", err instanceof Error ? err.message : String(err));
}

export function jobHandleFromRow(row: JobRow): JobHandle {
  const progress = parseJsonObject<Progress>(row.progress_json, defaultProgress(row.state));
  const state =
    row.state === "running" || row.state === "cancelling" || row.state === "interrupted"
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

export function jobMeta(row: JobRow): JobProvenanceMeta {
  return jobMetaFromRow(row);
}

export function newJobRequestId(): string {
  return newRequestId();
}
