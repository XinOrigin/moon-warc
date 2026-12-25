import { randomBytes } from "node:crypto";
import { rm } from "node:fs/promises";
import { canonicalJson } from "../canonical.js";
import type { ServerConfig } from "../config.js";
import { AppError, ERROR_CODES, isAppError, sanitizeMessage, type ErrorCode } from "../errors.js";
import { newJobId } from "../ids.js";
import type { Logger } from "../log.js";
import type { JobHandle, Progress } from "../result.js";
import type { JobRow, JobState, SqliteMetadataStore } from "../store/sqlite.js";
import type { ArtifactServiceImpl } from "./artifacts.js";
import {
  addDays,
  artifactRowToRef,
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
  ReapReport,
  ResumeJobResult,
  ServiceContext,
  SubmitJobResult,
} from "./types.js";

const TERMINAL_STATES: JobState[] = ["succeeded", "failed", "cancelled"];
const MAX_ARTIFACTS_PER_JOB = 128;
const CHECKPOINT_SCHEMA = "moon-warc.checkpoint/1";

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

function initialCheckpoint(input: {
  request_hash: string;
  request_id: string;
  generated_at: string;
  phase: string;
}): string {
  return JSON.stringify({
    schema: CHECKPOINT_SCHEMA,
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

function checkpointHasTempFiles(row: JobRow): boolean {
  const checkpoint = parseJsonObject<Record<string, unknown>>(row.checkpoint_json, {});
  return Array.isArray(checkpoint.temp_files) && checkpoint.temp_files.length > 0;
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

function publicErrorFromJson(raw: string | null): JobStatus["error"] {
  if (raw === null) {
    return null;
  }
  const parsed = parseJsonObject<Record<string, unknown>>(raw, {});
  const code = typeof parsed.code === "string" ? parsed.code : "E_INTERNAL";
  const message = typeof parsed.message === "string" ? sanitizeMessage(parsed.message, 1024) : "Job failed.";
  const retryable = parsed.retryable === true;
  const details =
    parsed.details !== null && typeof parsed.details === "object" && !Array.isArray(parsed.details)
      ? (parsed.details as Record<string, unknown>)
      : undefined;
  return { code, message, retryable, ...(details !== undefined ? { details } : {}) };
}

export function jobErrorFromRow(row: JobRow): AppError | null {
  if (row.error_json === null) {
    return null;
  }
  const parsed = parseJsonObject<Record<string, unknown>>(row.error_json, {});
  const rawCode = typeof parsed.code === "string" ? parsed.code : "E_INTERNAL";
  const code = (ERROR_CODES as readonly string[]).includes(rawCode) ? (rawCode as ErrorCode) : "E_INTERNAL";
  const message = typeof parsed.message === "string" ? parsed.message : "Job failed.";
  const retryable = parsed.retryable === true;
  const details =
    parsed.details !== null && typeof parsed.details === "object" && !Array.isArray(parsed.details)
      ? (parsed.details as Record<string, unknown>)
      : undefined;
  const source = parsed.source === "cli" ? "cli" : "mcp";
  return new AppError(code, message, { retryable, details, source });
}

function errorToJson(err: AppError): string {
  return JSON.stringify({
    code: err.code,
    message: sanitizeMessage(err.message, 1024),
    retryable: err.retryable,
    details: err.details,
    source: err.source,
  });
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

export class JobServiceImpl implements JobService {
  private readonly executors = new Map<string, JobExecutor>();
  private readonly workerId: string;
  private readonly activeRuns = new Map<string, { abort: AbortController; workerId: string; attempt: number }>();
  private readonly runPromises = new Set<Promise<void>>();
  private readonly loopPromises: Promise<void>[] = [];
  private started = false;
  private stopped = false;
  private wakeResolvers: Array<() => void> = [];

  constructor(
    private readonly store: SqliteMetadataStore,
    private readonly config: ServerConfig,
    private readonly clock: () => Date,
    private readonly logger: Logger,
    private readonly artifacts?: ArtifactServiceImpl,
  ) {
    this.workerId = `worker-${process.pid}-${randomBytes(4).toString("hex")}`;
  }

  registerExecutor(toolName: string, executor: JobExecutor): void {
    this.executors.set(toolName, executor);
    if (this.started && !this.stopped) {
      this.wake();
    }
  }

  start(): void {
    if (this.started || this.stopped) {
      return;
    }
    this.started = true;
    for (let index = 0; index < this.config.workers; index += 1) {
      const loop = this.workerLoop(index);
      this.loopPromises.push(loop);
    }
  }

  async stop(): Promise<void> {
    if (this.stopped) {
      return;
    }
    this.stopped = true;
    this.resolveWaiters();
    for (const run of this.activeRuns.values()) {
      run.abort.abort();
    }
    await Promise.race([
      Promise.allSettled([...this.loopPromises, ...this.runPromises]),
      sleep(6000),
    ]);
  }

  private resolveWaiters(): void {
    const resolvers = this.wakeResolvers;
    this.wakeResolvers = [];
    for (const resolve of resolvers) {
      resolve();
    }
  }

  wake(): void {
    if (this.stopped) {
      return;
    }
    this.resolveWaiters();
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

  private async workerLoop(index: number): Promise<void> {
    const workerId = `${this.workerId}-${index}`;
    while (!this.stopped) {
      const job = this.claimNext(workerId);
      if (!job) {
        await this.waitForWake(this.config.jobPollMs);
        continue;
      }
      const run = this.runJob(job, workerId);
      this.runPromises.add(run);
      try {
        await run;
      } finally {
        this.runPromises.delete(run);
      }
    }
  }

  claimNext(workerId: string): JobRow | null {
    const toolNames = [...this.executors.keys()];
    if (toolNames.length === 0) {
      return null;
    }
    const now = nowIso(this.clock);
    const leaseExpires = new Date(this.clock().getTime() + this.config.jobLeaseSeconds * 1000).toISOString();
    return this.store.claimJob(
      workerId,
      now,
      leaseExpires,
      this.config.maxConcurrentPerAgent,
      this.config.maxConcurrentPerTenant,
      toolNames,
    );
  }

  heartbeat(jobId: string, workerId: string): boolean {
    const now = nowIso(this.clock);
    const leaseExpires = new Date(this.clock().getTime() + this.config.jobLeaseSeconds * 1000).toISOString();
    return this.store.heartbeatJob(jobId, workerId, now, leaseExpires);
  }

  private async runJob(job: JobRow, workerId: string): Promise<void> {
    const attempt = job.attempt;
    const abort = new AbortController();
    this.activeRuns.set(job.job_id, { abort, workerId, attempt });
    const meta = jobMetaFromRow(job);
    const ctx: ServiceContext = {
      tenant_id: job.tenant_id,
      agent_id: job.agent_id,
      scopes: ["read", "write", "run", "cancel"],
      request_id: meta.request_id,
      transport: "stdio",
      signal: abort.signal,
    };
    const createdArtifacts: string[] = [];
    let checkpoint = parseJsonObject<Record<string, unknown>>(job.checkpoint_json, {});
    let leaseLost = false;
    let budgetExceeded = false;
    const now = (): string => nowIso(this.clock);
    const leaseExpires = (): string =>
      new Date(this.clock().getTime() + this.config.jobLeaseSeconds * 1000).toISOString();
    const helpers: JobRunHelpers = {
      meta,
      updateProgress: (progress: Progress): void => {
        if (abort.signal.aborted) {
          return;
        }
        if (!this.store.updateJobProgressLease(job.job_id, workerId, JSON.stringify(progress), now())) {
          leaseLost = true;
          abort.abort();
        }
      },
      writeCheckpoint: (patch: Record<string, unknown>): void => {
        if (abort.signal.aborted) {
          return;
        }
        checkpoint = {
          ...checkpoint,
          ...patch,
          schema: CHECKPOINT_SCHEMA,
          request_hash: job.request_hash,
          request_id: meta.request_id,
          generated_at: meta.generated_at,
          updated_at: now(),
        };
        if (!this.store.updateJobCheckpointLease(job.job_id, workerId, JSON.stringify(checkpoint), now())) {
          leaseLost = true;
          abort.abort();
        }
      },
      putArtifact: async (input: ArtifactPutInput): Promise<ArtifactRecord> => {
        if (abort.signal.aborted) {
          throw new JobCancelledError();
        }
        if (!this.artifacts) {
          throw new AppError("E_INTERNAL", "Artifact service is not available to the job worker.");
        }
        const record = await this.artifacts.put(
          { ...input, tenant_id: job.tenant_id, agent_id: job.agent_id, job_id: job.job_id },
          ctx,
        );
        createdArtifacts.push(record.artifact_id);
        if (abort.signal.aborted) {
          await this.deleteArtifactRecord(record.artifact_id, ctx);
          throw new JobCancelledError();
        }
        return record;
      },
    };
    const heartbeatTimer = setInterval(() => {
      if (!this.store.heartbeatJob(job.job_id, workerId, now(), leaseExpires())) {
        leaseLost = true;
        abort.abort();
      }
    }, this.config.jobHeartbeatSeconds * 1000);
    heartbeatTimer.unref?.();
    const cancelWatch = setInterval(() => {
      const latest = this.store.getJob(job.job_id);
      if (!latest || latest.state !== "running" || latest.cancel_requested_at !== null) {
        abort.abort();
      }
    }, 250);
    cancelWatch.unref?.();
    const wallClock = setTimeout(() => {
      budgetExceeded = true;
      abort.abort();
    }, this.config.maxJobSeconds * 1000);
    wallClock.unref?.();
    try {
      const latest = this.store.getJob(job.job_id);
      if (!latest || latest.state === "cancelling" || latest.cancel_requested_at !== null) {
        await this.deleteArtifacts(createdArtifacts, ctx);
        this.markCancelled(job, workerId, attempt);
        return;
      }
      if (this.artifacts) {
        await this.artifacts.deletePartialForJob(job.job_id, ctx).catch(() => undefined);
      }
      const executor = this.executors.get(job.tool_name);
      if (!executor) {
        throw new AppError("E_INTERNAL", `No executor registered for ${job.tool_name}.`);
      }
      const result = await executor(job, ctx, helpers);
      if (this.stopped) {
        await this.deleteArtifacts(createdArtifacts, ctx);
        this.markInterrupted(job, workerId, attempt);
        return;
      }
      if (leaseLost) {
        await this.deleteArtifacts(createdArtifacts, ctx);
        return;
      }
      const current = this.store.getJob(job.job_id);
      const cancelRequested =
        (abort.signal.aborted && !budgetExceeded) ||
        current?.state === "cancelling" ||
        current?.cancel_requested_at !== null;
      if (cancelRequested) {
        await this.deleteArtifacts(createdArtifacts, ctx);
        this.markCancelled(job, workerId, attempt);
        return;
      }
      if (budgetExceeded) {
        await this.deleteArtifacts(createdArtifacts, ctx);
        this.failJob(
          job,
          workerId,
          attempt,
          new AppError("E_BUDGET_EXCEEDED", `Job exceeded MAX_JOB_SECONDS (${this.config.maxJobSeconds}).`, {
            details: { budget: "MAX_JOB_SECONDS", limit: this.config.maxJobSeconds },
          }),
          ctx,
        );
        return;
      }
      const doneProgress: Progress = { phase: "done", done: 1, total: 1, unit: "records", pct: 100 };
      const completed = this.store.completeJobLease(
        job.job_id,
        workerId,
        attempt,
        JSON.stringify(result),
        JSON.stringify(doneProgress),
        now(),
        job.idempotency_key
          ? {
              tenantId: job.tenant_id,
              agentId: job.agent_id,
              toolName: job.tool_name,
              key: job.idempotency_key,
            }
          : undefined,
      );
      if (!completed) {
        await this.deleteArtifacts(createdArtifacts, ctx);
        const after = this.store.getJob(job.job_id);
        if (after && (after.state === "cancelling" || after.cancel_requested_at !== null)) {
          this.markCancelled(job, workerId, attempt);
        }
        return;
      }
      writeAudit(this.store, ctx, {
        tool: job.tool_name,
        action: "complete_job",
        targetType: "job",
        targetId: job.job_id,
        outcome: "success",
        now: now(),
      });
    } catch (err) {
      await this.deleteArtifacts(createdArtifacts, ctx);
      if (this.stopped) {
        this.markInterrupted(job, workerId, attempt);
        return;
      }
      if (leaseLost) {
        return;
      }
      const current = this.store.getJob(job.job_id);
      const cancelled =
        (abort.signal.aborted && !budgetExceeded) ||
        err instanceof JobCancelledError ||
        current?.state === "cancelling" ||
        current?.cancel_requested_at !== null;
      if (cancelled) {
        this.markCancelled(job, workerId, attempt);
        return;
      }
      const appErr = budgetExceeded
        ? new AppError("E_BUDGET_EXCEEDED", `Job exceeded MAX_JOB_SECONDS (${this.config.maxJobSeconds}).`, {
            details: { budget: "MAX_JOB_SECONDS", limit: this.config.maxJobSeconds },
          })
        : isAppError(err)
          ? err
          : new AppError("E_INTERNAL", err instanceof Error ? err.message : String(err));
      this.failJob(job, workerId, attempt, appErr, ctx);
    } finally {
      clearInterval(heartbeatTimer);
      clearInterval(cancelWatch);
      clearTimeout(wallClock);
      this.activeRuns.delete(job.job_id);
      const tempFiles = Array.isArray(checkpoint.temp_files) ? checkpoint.temp_files : [];
      if (tempFiles.length === 0) {
        await rm(tmpDirFor(this.config.homeDir, job.tenant_id, job.job_id), { recursive: true, force: true }).catch(
          () => undefined,
        );
      }
    }
  }

  private markCancelled(job: JobRow, workerId: string, attempt: number): void {
    this.store.cancelJobLease(job.job_id, workerId, attempt, nowIso(this.clock));
  }

  private markInterrupted(job: JobRow, workerId: string, attempt: number): void {
    this.store.interruptJobLease(job.job_id, workerId, attempt, nowIso(this.clock));
  }

  private failJob(job: JobRow, workerId: string, attempt: number, err: AppError, ctx: ServiceContext): void {
    const now = nowIso(this.clock);
    if (this.store.failJobLease(job.job_id, workerId, attempt, errorToJson(err), now)) {
      writeAudit(this.store, ctx, {
        tool: job.tool_name,
        action: "fail_job",
        targetType: "job",
        targetId: job.job_id,
        outcome: "error",
        errorCode: err.code,
        now,
      });
    }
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
      await this.artifacts.delete({ artifact_id: artifactId }, ctx);
    } catch (err) {
      this.logger.debug("failed to delete artifact during job cleanup", {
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
    },
    ctx: ServiceContext,
  ): Promise<SubmitJobResult> {
    requireScope(ctx, "run");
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
      if (activeTenant >= this.config.maxConcurrentPerTenant) {
        throw new AppError("E_RATE_LIMITED", "Tenant job concurrency limit exceeded.", {
          details: {
            scope: "tenant",
            retry_after_ms: 1000,
            limit: "MAX_CONCURRENT_JOBS_PER_TENANT",
            max: this.config.maxConcurrentPerTenant,
          },
        });
      }
      const activeAgent = this.store.countActiveJobs(ctx.tenant_id, ctx.agent_id);
      if (activeAgent >= this.config.maxConcurrentPerAgent) {
        throw new AppError("E_RATE_LIMITED", "Agent job concurrency limit exceeded.", {
          details: {
            scope: "agent",
            retry_after_ms: 1000,
            limit: "MAX_CONCURRENT_JOBS_PER_AGENT",
            max: this.config.maxConcurrentPerAgent,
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
    if (result.job.state === "queued") {
      this.wake();
    }
    return result;
  }

  startSync(jobId: string, ctx: ServiceContext): { attempt: number; startedAt: string } {
    const now = nowIso(this.clock);
    return this.store.transaction(() => {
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
      const leaseExpires = new Date(this.clock().getTime() + this.config.jobLeaseSeconds * 1000).toISOString();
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
  }

  completeSync(jobId: string, attempt: number, result: unknown, ctx: ServiceContext): void {
    const now = nowIso(this.clock);
    const progress: Progress = { phase: "completed", done: 1, total: 1, unit: "records", pct: 100 };
    this.store.transaction(() => {
      const row = this.store.getJob(jobId);
      this.store.updateJob(jobId, {
        state: "succeeded",
        result_json: JSON.stringify(result),
        progress_json: JSON.stringify(progress),
        lease_owner: null,
        lease_expires_at: null,
        finished_at: now,
        updated_at: now,
      });
      this.store.updateJobAttempt(jobId, attempt, "succeeded", now, null);
      writeAudit(this.store, ctx, {
        tool: row?.tool_name ?? "validate_archive",
        action: "complete_job",
        targetType: "job",
        targetId: jobId,
        outcome: "success",
        now,
      });
    });
  }

  failSync(jobId: string, attempt: number, err: AppError, ctx: ServiceContext): void {
    const now = nowIso(this.clock);
    const errorJson = errorToJson(err);
    this.store.transaction(() => {
      const row = this.store.getJob(jobId);
      this.store.updateJob(jobId, {
        state: "failed",
        error_json: errorJson,
        lease_owner: null,
        lease_expires_at: null,
        finished_at: now,
        updated_at: now,
      });
      this.store.updateJobAttempt(jobId, attempt, "failed", now, errorJson);
      writeAudit(this.store, ctx, {
        tool: row?.tool_name ?? "validate_archive",
        action: "fail_job",
        targetType: "job",
        targetId: jobId,
        outcome: "error",
        errorCode: err.code,
        now,
      });
    });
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
      const rows = this.store.listArtifactsByJob(row.job_id).filter((artifact) => artifact.partial === 0);
      artifactsTruncated = rows.length > MAX_ARTIFACTS_PER_JOB;
      artifacts = rows.slice(0, MAX_ARTIFACTS_PER_JOB).map((artifact) => artifactRowToRef(artifact));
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
    const waitSeconds = Math.min(Math.max(input.wait_seconds, 0), 60);
    if (waitSeconds > 0) {
      const row = this.loadVisibleJob(input.job_id, ctx);
      if (row.state === "queued") {
        this.wake();
      }
    }
    const deadline = Date.now() + waitSeconds * 1000;
    for (;;) {
      const status = await this.get(
        {
          job_id: input.job_id,
          include_result: input.include_result,
          include_artifacts: input.include_artifacts,
        },
        ctx,
      );
      if (TERMINAL_STATES.includes(status.state) || Date.now() >= deadline) {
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
    const row = this.loadVisibleJob(input.job_id, ctx);
    if (row.state === "succeeded" || row.state === "failed") {
      throw new AppError("E_JOB_NOT_CANCELLABLE", `Job is already ${row.state}.`, {
        details: { state: row.state },
      });
    }
    if (row.state === "cancelled") {
      return { ...this.toStatus(row, { includeResult: true, includeArtifacts: true }), already_terminal: true };
    }
    const now = nowIso(this.clock);
    const reason = input.reason ? sanitizeMessage(input.reason, 500) : null;
    if (row.state === "queued" || row.state === "interrupted") {
      this.store.transaction(() => {
        this.store.updateJob(row.job_id, {
          state: "cancelled",
          cancel_requested_at: now,
          cancel_reason: reason,
          finished_at: now,
          updated_at: now,
        });
        writeAudit(this.store, ctx, {
          tool: "cancel_job",
          action: "cancel_job",
          targetType: "job",
          targetId: row.job_id,
          outcome: "success",
          detail: { state: "cancelled" },
          now,
        });
      });
      if (this.artifacts) {
        await this.artifacts.deletePartialForJob(row.job_id, ctx).catch(() => undefined);
      }
      if (!checkpointHasTempFiles(row)) {
        await rm(tmpDirFor(this.config.homeDir, row.tenant_id, row.job_id), { recursive: true, force: true }).catch(
          () => undefined,
        );
      }
      const updated = this.loadVisibleJob(row.job_id, ctx);
      return { ...this.toStatus(updated, { includeResult: true, includeArtifacts: true }), already_terminal: false };
    }
    if (row.state === "running") {
      this.store.transaction(() => {
        this.store.updateJob(row.job_id, {
          state: "cancelling",
          cancel_requested_at: now,
          cancel_reason: reason,
          updated_at: now,
        });
        writeAudit(this.store, ctx, {
          tool: "cancel_job",
          action: "cancel_job",
          targetType: "job",
          targetId: row.job_id,
          outcome: "success",
          detail: { state: "cancelling" },
          now,
        });
      });
    }
    this.activeRuns.get(row.job_id)?.abort.abort();
    const graceSeconds = Math.min(Math.max(input.grace_seconds ?? 5, 0), 30);
    const deadline = Date.now() + graceSeconds * 1000;
    for (;;) {
      const current = this.loadVisibleJob(row.job_id, ctx);
      if (TERMINAL_STATES.includes(current.state)) {
        return {
          ...this.toStatus(current, { includeResult: true, includeArtifacts: true }),
          already_terminal: false,
        };
      }
      if (Date.now() >= deadline) {
        return {
          ...this.toStatus(current, { includeResult: true, includeArtifacts: true }),
          already_terminal: false,
          poll_after_ms: 500,
        };
      }
      await sleep(50);
    }
  }

  async resume(input: { job_id: string }, ctx: ServiceContext): Promise<ResumeJobResult> {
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
      if (row.checkpoint_json !== null) {
        const checkpoint = parseJsonObject<Record<string, unknown>>(row.checkpoint_json, {});
        if (checkpoint.schema !== CHECKPOINT_SCHEMA || checkpoint.request_hash !== row.request_hash) {
          throw new AppError("E_JOB_NOT_RESUMABLE", "Job checkpoint is invalid for resume.", {
            details: { state: row.state, attempt: row.attempt, max_attempts: row.max_attempts },
          });
        }
      }
      const checkpoint = parseJsonObject<Record<string, unknown>>(row.checkpoint_json, {});
      const nextCheckpoint = {
        ...checkpoint,
        schema: CHECKPOINT_SCHEMA,
        request_hash: row.request_hash,
        phase: "queued",
        resume_requested_at: now,
        updated_at: now,
      };
      this.store.updateJob(row.job_id, {
        state: "queued",
        result_json: null,
        error_json: null,
        finished_at: null,
        cancel_requested_at: null,
        cancel_reason: null,
        lease_owner: null,
        lease_expires_at: null,
        checkpoint_json: JSON.stringify(nextCheckpoint),
        updated_at: now,
      });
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
      this.wake();
    }
    return result;
  }

  async list(
    input: { state?: JobState; cursor?: string; limit?: number },
    ctx: ServiceContext,
  ): Promise<Page<JobStatus>> {
    requireScope(ctx, "read");
    const limit = Math.min(Math.max(input.limit ?? 50, 1), 100);
    const rows = this.store.listJobs(ctx.tenant_id, ctx.agent_id, input.state, limit);
    const items = rows.map((row) => this.toStatus(row, { includeResult: false, includeArtifacts: false }));
    return { items, next_cursor: null, has_more: false, total_estimate: items.length };
  }

  async reap(input: { now: string }, ctx: ServiceContext): Promise<ReapReport> {
    requireScope(ctx, "admin");
    const interrupted = this.store.reapExpiredLeases(input.now);
    const stuck = this.store.reapStuckCancelling(input.now, new Date(Date.parse(input.now) - 60_000).toISOString());
    for (const job of stuck) {
      if (this.artifacts) {
        await this.artifacts.deletePartialForJob(job.job_id, ctx).catch(() => undefined);
      }
      if (!checkpointHasTempFiles(job)) {
        await rm(tmpDirFor(this.config.homeDir, job.tenant_id, job.job_id), { recursive: true, force: true }).catch(
          () => undefined,
        );
      }
    }
    const oldInterrupted = this.store.failOldInterrupted(input.now, addDays(input.now, -30));
    this.store.deleteExpiredIdempotency(input.now);
    this.store.deleteExpiredAudit(addDays(input.now, -90));
    let expiredArtifacts = 0;
    let partialDeleted = 0;
    let orphanTemps = 0;
    let orphanBlobs = 0;
    if (this.artifacts) {
      const gc = await this.artifacts.gc({ now: input.now }, ctx);
      expiredArtifacts = gc.expired;
      partialDeleted = gc.partial_deleted ?? 0;
      orphanTemps = gc.orphan_temps ?? 0;
      orphanBlobs = gc.orphan_blobs ?? 0;
    }
    let purgedJobs = 0;
    const terminalCutoff = addDays(input.now, -30);
    for (;;) {
      const rows = this.store.listTerminalJobsBefore(terminalCutoff, 100);
      if (rows.length === 0) {
        break;
      }
      for (const row of rows) {
        this.store.deleteJob(row.job_id);
        purgedJobs += 1;
      }
    }
    this.logger.debug("reaper completed", {
      interrupted,
      expired_artifacts: expiredArtifacts,
      stuck_cancelling: stuck.length,
      old_interrupted: oldInterrupted,
      purged_jobs: purgedJobs,
    });
    return {
      interrupted,
      expired_artifacts: expiredArtifacts,
      stuck_cancelling: stuck.length,
      purged_jobs: purgedJobs,
      expired_partial_artifacts: partialDeleted,
      orphan_temps: orphanTemps,
      orphan_blobs: orphanBlobs,
    };
  }
}

export function errorToAppError(err: unknown): AppError {
  if (isAppError(err)) {
    return err;
  }
  return new AppError("E_INTERNAL", err instanceof Error ? err.message : String(err));
}
