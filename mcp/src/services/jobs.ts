import { canonicalJson } from "../canonical.js";
import {
  MAX_CONCURRENT_JOBS_PER_AGENT,
  MAX_CONCURRENT_JOBS_PER_TENANT,
  type ServerConfig,
} from "../config.js";
import { AppError, isAppError, sanitizeMessage } from "../errors.js";
import { newJobId } from "../ids.js";
import type { Logger } from "../log.js";
import type { Progress } from "../result.js";
import type { JobRow, JobState, SqliteMetadataStore } from "../store/sqlite.js";
import {
  addDays,
  artifactRowToRef,
  nowIso,
  parseJsonObject,
  requireScope,
  writeAudit,
  writeIdempotency,
} from "./helpers.js";
import type {
  CancelJobResult,
  JobService,
  JobStatus,
  Page,
  ResumeJobResult,
  ServiceContext,
  SubmitJobResult,
} from "./types.js";

const TERMINAL_STATES: JobState[] = ["succeeded", "failed", "cancelled"];

function defaultProgress(state: JobState): Progress {
  return { phase: state, done: 0, total: null, unit: "records", pct: null };
}

function sleep(ms: number): Promise<void> {
  return new Promise((resolve) => setTimeout(resolve, ms));
}

export class JobServiceImpl implements JobService {
  constructor(
    private readonly store: SqliteMetadataStore,
    private readonly config: ServerConfig,
    private readonly clock: () => Date,
    private readonly logger: Logger,
  ) {}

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
    return this.store.transaction(() => {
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
        checkpoint_json: null,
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
      const leaseExpires = new Date(this.clock().getTime() + 90_000).toISOString();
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
        tool: "validate_archive",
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
    const errorJson = JSON.stringify({
      code: err.code,
      message: sanitizeMessage(err.message, 1024),
      retryable: err.retryable,
      details: err.details,
    });
    this.store.transaction(() => {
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
        tool: "validate_archive",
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
    const error = row.error_json
      ? parseJsonObject<JobStatus["error"]>(row.error_json, null)
      : null;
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

  async wait(input: { job_id: string; wait_seconds: number }, ctx: ServiceContext): Promise<JobStatus> {
    requireScope(ctx, "read");
    const deadline = Date.now() + Math.min(Math.max(input.wait_seconds, 0), 60) * 1000;
    for (;;) {
      const status = await this.get({ job_id: input.job_id }, ctx);
      if (TERMINAL_STATES.includes(status.state) || Date.now() >= deadline) {
        return status;
      }
      await sleep(100);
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
    const reason = input.reason ? sanitizeMessage(input.reason, 256) : null;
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
          now,
        });
      });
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
          now,
        });
      });
    }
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
      await sleep(100);
    }
  }

  async resume(input: { job_id: string }, ctx: ServiceContext): Promise<ResumeJobResult> {
    requireScope(ctx, "run");
    const now = nowIso(this.clock);
    return this.store.transaction(() => {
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
        const error = row.error_json ? parseJsonObject<JobStatus["error"]>(row.error_json, null) : null;
        if (error?.retryable !== true) {
          throw new AppError("E_JOB_NOT_RESUMABLE", "Job failed with a non-retryable error.", {
            details: { state: row.state, attempt: row.attempt, max_attempts: row.max_attempts },
          });
        }
      }
      this.store.updateJob(row.job_id, {
        state: "queued",
        error_json: null,
        finished_at: null,
        cancel_requested_at: null,
        cancel_reason: null,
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

  async reap(input: { now: string }, ctx: ServiceContext): Promise<{ interrupted: number; expired_artifacts: number }> {
    requireScope(ctx, "admin");
    const interrupted = this.store.reapExpiredLeases(input.now);
    const cutoff = new Date(Date.parse(input.now) - 60_000).toISOString();
    this.store.markStuckCancelling(input.now, cutoff);
    this.store.deleteExpiredIdempotency(input.now);
    this.store.deleteExpiredAudit(addDays(input.now, -90));
    const expired = this.store.listExpiredArtifacts(input.now).length;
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
