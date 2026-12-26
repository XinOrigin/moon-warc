import assert from "node:assert/strict";
import { existsSync, mkdirSync, writeFileSync } from "node:fs";
import path from "node:path";
import { test } from "node:test";
import { loadConfig } from "../dist/config.js";
import { AppError } from "../dist/errors.js";
import { Logger } from "../dist/log.js";
import { ArtifactServiceImpl } from "../dist/services/artifacts.js";
import { tmpDirFor } from "../dist/services/helpers.js";
import { JobServiceImpl, jobErrorFromRow } from "../dist/services/jobs.js";
import { SqliteMetadataStore } from "../dist/store/sqlite.js";
import { makeTempDir } from "./helpers.mjs";

function makeContext(scopes = ["read", "write", "run", "cancel", "admin"]) {
  return {
    tenant_id: "local",
    agent_id: "local",
    scopes,
    request_id: "req_00000000000000000000000000",
    transport: "stdio",
  };
}

async function waitFor(predicate, timeoutMs = 3000) {
  const deadline = Date.now() + timeoutMs;
  for (;;) {
    const value = await predicate();
    if (value) {
      return value;
    }
    if (Date.now() >= deadline) {
      throw new Error("timed out waiting for condition");
    }
    await new Promise((resolve) => setTimeout(resolve, 10));
  }
}

async function openJobService(prefix, options = {}) {
  const tmp = makeTempDir(prefix);
  const baseConfig = loadConfig({ MOON_WARC_HOME: tmp.dir, MOON_WARC_MCP_LOG_LEVEL: "silent" });
  const config = options.config ? { ...baseConfig, ...options.config } : baseConfig;
  const logger = new Logger("silent");
  const store = await SqliteMetadataStore.open(path.join(tmp.dir, "metadata.sqlite3"));
  let now = options.now ?? new Date("2026-01-01T00:00:00.000Z");
  const jobs = new JobServiceImpl(store, config, () => now, logger);
  const ctx = makeContext();
  store.ensureAgent("local", "local", now.toISOString());
  return {
    tmp,
    config,
    logger,
    store,
    jobs,
    ctx,
    now: () => now,
    advance: (ms) => {
      now = new Date(now.getTime() + ms);
    },
    close: () => {
      jobs.stop();
      store.close();
      tmp.cleanup();
    },
  };
}

function makeProvenance(job, ctx, helpers) {
  return {
    schema: "moon-warc.provenance/1",
    tool: "extract_content",
    tool_version: "0.9.0",
    contract_version: "moon-warc.mcp/1",
    engine_version: "0.9.0",
    moon_warc_version: "0.9.0",
    adapter: "cli",
    request_id: helpers.meta.request_id,
    tenant_id: ctx.tenant_id,
    agent_id: ctx.agent_id,
    inputs_hash: job.request_hash,
    generated_at: helpers.meta.generated_at,
    content_trust: "untrusted",
    job_id: job.job_id,
  };
}

test("worker claims a queued job, runs the executor, and records completion and idempotency", async () => {
  const tmp = makeTempDir("moon-warc-worker-");
  try {
    const config = loadConfig({ MOON_WARC_HOME: tmp.dir, MOON_WARC_MCP_LOG_LEVEL: "silent" });
    const logger = new Logger("silent");
    const store = await SqliteMetadataStore.open(path.join(tmp.dir, "metadata.sqlite3"));
    const now = new Date("2026-01-01T00:00:00.000Z");
    const jobs = new JobServiceImpl(store, config, () => now, logger);
    const ctx = makeContext();
    store.ensureAgent("local", "local", now.toISOString());
    jobs.registerExecutor("extract_content", async (job, _ctx, _signal, helpers) => {
      helpers.updateProgress({ phase: "done", done: 1, total: 1, unit: "records", pct: 100 });
      helpers.writeCheckpoint({ phase: "done", records_processed: 1, documents_written: 1 });
      return { ok: true, job_id: job.job_id };
    });
    const submitted = await jobs.submit(
      {
        tool_name: "extract_content",
        request: { archive_id: "arc_x" },
        request_hash: "sha256:abc",
        idempotency_key: "worker-complete-key-0001",
      },
      ctx,
    );
    const jobId = submitted.job.job_id;
    const row = await waitFor(() => {
      const current = store.getJob(jobId);
      return current?.state === "succeeded" ? current : null;
    });
    assert.equal(row.attempt, 1);
    assert.deepEqual(JSON.parse(row.result_json), { ok: true, job_id: jobId });
    assert.equal(JSON.parse(row.progress_json).phase, "done");
    assert.equal(JSON.parse(row.checkpoint_json).phase, "done");
    assert.equal(row.finished_at, now.toISOString());
    const idem = store.getIdempotency("local", "local", "extract_content", "worker-complete-key-0001");
    assert.equal(idem.job_id, jobId);
    assert.deepEqual(JSON.parse(idem.response_json), { ok: true, job_id: jobId });
    const attempts = store.listJobAttempts(jobId);
    assert.equal(attempts.length, 1);
    assert.equal(attempts[0].state, "succeeded");
    const audit = store.listAuditEvents("local", 20);
    assert.ok(audit.some((event) => event.action === "complete_job" && event.target_id === jobId));
    jobs.stop();
    store.close();
  } finally {
    tmp.cleanup();
  }
});

test("reaper marks expired leases interrupted and resume runs a second attempt", async () => {
  const tmp = makeTempDir("moon-warc-reap-");
  try {
    const config = loadConfig({ MOON_WARC_HOME: tmp.dir, MOON_WARC_MCP_LOG_LEVEL: "silent" });
    const logger = new Logger("silent");
    const store = await SqliteMetadataStore.open(path.join(tmp.dir, "metadata.sqlite3"));
    let now = new Date("2026-01-01T00:00:00.000Z");
    const jobs = new JobServiceImpl(store, config, () => now, logger);
    const ctx = makeContext();
    store.ensureAgent("local", "local", now.toISOString());
    const submitted = await jobs.submit(
      { tool_name: "extract_content", request: { archive_id: "arc_x" }, request_hash: "sha256:abc" },
      ctx,
    );
    const jobId = submitted.job.job_id;
    const { attempt } = jobs.startSync(jobId, ctx);
    assert.equal(attempt, 1);
    now = new Date(now.getTime() + 120_000);
    const reaped = await jobs.reap({ now: now.toISOString() }, ctx);
    assert.equal(reaped.interrupted, 1);
    const interrupted = store.getJob(jobId);
    assert.equal(interrupted.state, "interrupted");
    assert.equal(interrupted.attempt, 1);
    assert.equal(store.listJobAttempts(jobId)[0].state, "interrupted");
    const status = await jobs.get({ job_id: jobId }, ctx);
    assert.equal(status.resumable, true);

    const resumed = await jobs.resume({ job_id: jobId }, ctx);
    assert.equal(resumed.resumed, true);
    assert.equal(resumed.state, "queued");
    jobs.registerExecutor("extract_content", async (job) => ({ ok: true, job_id: job.job_id }));
    jobs.wake();
    const row = await waitFor(() => {
      const current = store.getJob(jobId);
      return current?.state === "succeeded" ? current : null;
    });
    assert.equal(row.attempt, 2);
    assert.deepEqual(JSON.parse(row.result_json), { ok: true, job_id: jobId });
    const attempts = store.listJobAttempts(jobId);
    assert.deepEqual(attempts.map((entry) => entry.state), ["interrupted", "succeeded"]);
    jobs.stop();
    store.close();
  } finally {
    tmp.cleanup();
  }
});

test("cancelling a running job aborts the executor, deletes committed artifacts, and cleans temp files", async () => {
  const tmp = makeTempDir("moon-warc-cancel-");
  try {
    const config = loadConfig({ MOON_WARC_HOME: tmp.dir, MOON_WARC_MCP_LOG_LEVEL: "silent" });
    const logger = new Logger("silent");
    const store = await SqliteMetadataStore.open(path.join(tmp.dir, "metadata.sqlite3"));
    const now = new Date("2026-01-01T00:00:00.000Z");
    const artifacts = new ArtifactServiceImpl(store, config, () => now, logger);
    const jobs = new JobServiceImpl(store, config, () => now, logger, artifacts);
    const ctx = makeContext();
    store.ensureAgent("local", "local", now.toISOString());
    let artifactId = null;
    jobs.registerExecutor("extract_content", async (job, jobCtx, signal, helpers) => {
      const dir = tmpDirFor(config.homeDir, jobCtx.tenant_id, job.job_id);
      mkdirSync(dir, { recursive: true, mode: 0o700 });
      const filePath = path.join(dir, "corpus.jsonl");
      writeFileSync(filePath, '{"record_id":"r1"}\n', { mode: 0o600 });
      const record = await helpers.putArtifact({
        tenant_id: jobCtx.tenant_id,
        agent_id: jobCtx.agent_id,
        job_id: job.job_id,
        kind: "corpus_jsonl",
        media_type: "application/x-ndjson",
        encoding: "identity",
        filename: "corpus.jsonl",
        source_path: filePath,
        retention_class: "standard",
        visibility: "private",
        provenance: makeProvenance(job, jobCtx, helpers),
      });
      artifactId = record.artifact_id;
      await new Promise((resolve) => {
        if (signal.aborted) {
          resolve();
        } else {
          signal.addEventListener("abort", resolve, { once: true });
        }
      });
      throw new Error("aborted");
    });
    const submitted = await jobs.submit(
      { tool_name: "extract_content", request: { archive_id: "arc_x" }, request_hash: "sha256:abc" },
      ctx,
    );
    const jobId = submitted.job.job_id;
    await waitFor(() => artifactId !== null);
    const cancelled = await jobs.cancel({ job_id: jobId, reason: "test cancel", grace_seconds: 5 }, ctx);
    assert.equal(cancelled.state, "cancelled");
    assert.equal(cancelled.resumable, true);
    assert.deepEqual(cancelled.artifacts, []);
    assert.equal(cancelled.already_terminal, false);
    const artifactRow = store.getArtifact(artifactId);
    assert.ok(artifactRow.deleted_at);
    const artifactDir = path.join(config.homeDir, "tenants", "local", "artifacts", artifactId);
    assert.equal(existsSync(path.join(artifactDir, "corpus.jsonl")), false);
    assert.equal(existsSync(path.join(artifactDir, "provenance.json")), false);
    const jobDir = tmpDirFor(config.homeDir, "local", jobId);
    assert.equal(existsSync(jobDir), false);
    const attempts = store.listJobAttempts(jobId);
    assert.equal(attempts[0].state, "cancelled");
    jobs.stop();
    store.close();
  } finally {
    tmp.cleanup();
  }
});

test("worker fails jobs that exceed MAX_JOB_SECONDS with E_BUDGET_EXCEEDED", async () => {
  const tmp = makeTempDir("moon-warc-budget-");
  try {
    const baseConfig = loadConfig({ MOON_WARC_HOME: tmp.dir, MOON_WARC_MCP_LOG_LEVEL: "silent" });
    const config = { ...baseConfig, maxJobSeconds: 1 };
    const logger = new Logger("silent");
    const store = await SqliteMetadataStore.open(path.join(tmp.dir, "metadata.sqlite3"));
    const now = new Date("2026-01-01T00:00:00.000Z");
    const jobs = new JobServiceImpl(store, config, () => now, logger);
    const ctx = makeContext();
    store.ensureAgent("local", "local", now.toISOString());
    jobs.registerExecutor("extract_content", async (_job, _ctx, signal) => {
      await new Promise((resolve) => {
        if (signal.aborted) {
          resolve();
        } else {
          signal.addEventListener("abort", resolve, { once: true });
        }
      });
      throw new Error("budget aborted");
    });
    const submitted = await jobs.submit(
      { tool_name: "extract_content", request: { archive_id: "arc_x" }, request_hash: "sha256:abc" },
      ctx,
    );
    const jobId = submitted.job.job_id;
    const row = await waitFor(() => {
      const current = store.getJob(jobId);
      return current?.state === "failed" ? current : null;
    }, 4000);
    const error = JSON.parse(row.error_json);
    assert.equal(error.code, "E_BUDGET_EXCEEDED");
    assert.equal(error.retryable, false);
    assert.equal(store.listJobAttempts(jobId)[0].state, "failed");
    jobs.stop();
    store.close();
  } finally {
    tmp.cleanup();
  }
});

test("cancel rejects succeeded and failed jobs and is idempotent for cancelled jobs", async () => {
  const env = await openJobService("moon-warc-cancel-guards-");
  try {
    const { jobs, store, ctx } = env;
    const succeeded = await jobs.submit(
      { tool_name: "validate_archive", request: { archive_id: "arc_ok" }, request_hash: "sha256:ok" },
      ctx,
    );
    const okRun = jobs.startSync(succeeded.job.job_id, ctx);
    assert.equal(jobs.completeSync(succeeded.job.job_id, okRun.attempt, { valid: true }, ctx), true);
    await assert.rejects(
      () => jobs.cancel({ job_id: succeeded.job.job_id }, ctx),
      (err) => err.code === "E_JOB_NOT_CANCELLABLE" && err.details?.state === "succeeded",
    );

    const failed = await jobs.submit(
      { tool_name: "validate_archive", request: { archive_id: "arc_bad" }, request_hash: "sha256:bad" },
      ctx,
    );
    const badRun = jobs.startSync(failed.job.job_id, ctx);
    assert.equal(
      jobs.failSync(failed.job.job_id, badRun.attempt, new AppError("E_INVALID_ARGUMENT", "bad archive"), ctx),
      true,
    );
    await assert.rejects(
      () => jobs.cancel({ job_id: failed.job.job_id }, ctx),
      (err) => err.code === "E_JOB_NOT_CANCELLABLE" && err.details?.state === "failed",
    );

    const queued = await jobs.submit(
      { tool_name: "validate_archive", request: { archive_id: "arc_q" }, request_hash: "sha256:q" },
      ctx,
    );
    const cancelled = await jobs.cancel(
      { job_id: queued.job.job_id, reason: "  user\trequested\ncancel  " },
      ctx,
    );
    assert.equal(cancelled.state, "cancelled");
    assert.equal(cancelled.already_terminal, false);
    assert.equal(cancelled.cancel_requested, true);
    assert.equal(cancelled.resumable, true);
    const row = store.getJob(queued.job.job_id);
    assert.equal(row.cancel_reason, "user requested cancel");
    assert.ok(row.cancel_requested_at);
    assert.ok(row.finished_at);
    assert.equal(row.lease_owner, null);
    const again = await jobs.cancel({ job_id: queued.job.job_id }, ctx);
    assert.equal(again.state, "cancelled");
    assert.equal(again.already_terminal, true);

    const interrupted = await jobs.submit(
      { tool_name: "validate_archive", request: { archive_id: "arc_i" }, request_hash: "sha256:i" },
      ctx,
    );
    jobs.startSync(interrupted.job.job_id, ctx);
    env.advance(120_000);
    const reaped = await jobs.reap({ now: env.now().toISOString() }, ctx);
    assert.equal(reaped.interrupted, 1);
    assert.equal(store.getJob(interrupted.job.job_id).state, "interrupted");
    const cancelledInterrupted = await jobs.cancel({ job_id: interrupted.job.job_id }, ctx);
    assert.equal(cancelledInterrupted.state, "cancelled");
    assert.equal(cancelledInterrupted.already_terminal, false);
  } finally {
    env.close();
  }
});

test("cancel on a running job returns cancelling after grace timeout and worker acknowledges cancellation", async () => {
  const env = await openJobService("moon-warc-cancel-grace-");
  try {
    const { jobs, store, ctx } = env;
    let started = false;
    jobs.registerExecutor("extract_content", async (_job, _ctx, signal) => {
      started = true;
      await new Promise((resolve) => {
        if (signal.aborted) {
          resolve();
        } else {
          signal.addEventListener("abort", resolve, { once: true });
        }
      });
      throw new Error("aborted");
    });
    const submitted = await jobs.submit(
      { tool_name: "extract_content", request: { archive_id: "arc_x" }, request_hash: "sha256:abc" },
      ctx,
    );
    const jobId = submitted.job.job_id;
    await waitFor(() => started);
    const pending = await jobs.cancel({ job_id: jobId, grace_seconds: 0 }, ctx);
    assert.equal(pending.state, "cancelling");
    assert.equal(pending.already_terminal, false);
    assert.equal(pending.poll_after_ms, 500);
    assert.equal(pending.cancel_requested, true);
    const row = await waitFor(() => {
      const current = store.getJob(jobId);
      return current?.state === "cancelled" ? current : null;
    });
    assert.ok(row.finished_at);
    assert.equal(store.listJobAttempts(jobId)[0].state, "cancelled");
    const status = await jobs.get({ job_id: jobId }, ctx);
    assert.equal(status.state, "cancelled");
    assert.equal(status.resumable, true);
  } finally {
    env.close();
  }
});

test("resume rejects non-resumable states and treats active or succeeded jobs as no-ops", async () => {
  const env = await openJobService("moon-warc-resume-guards-");
  try {
    const { jobs, store, ctx } = env;
    const submitted = await jobs.submit(
      { tool_name: "validate_archive", request: { archive_id: "arc_r" }, request_hash: "sha256:r" },
      ctx,
    );
    const jobId = submitted.job.job_id;
    const queuedNoop = await jobs.resume({ job_id: jobId }, ctx);
    assert.equal(queuedNoop.resumed, false);
    assert.equal(queuedNoop.state, "queued");

    const { attempt } = jobs.startSync(jobId, ctx);
    assert.equal(attempt, 1);
    const runningNoop = await jobs.resume({ job_id: jobId }, ctx);
    assert.equal(runningNoop.resumed, false);
    assert.equal(runningNoop.state, "running");

    await assert.rejects(
      async () => jobs.startSync(jobId, ctx),
      (err) => err.code === "E_CONFLICT" && err.details?.state === "running" && err.details?.job_id === jobId,
    );
    await assert.rejects(
      async () => jobs.startSync("job_00000000000000000000000000", ctx),
      (err) => err.code === "E_NOT_FOUND",
    );

    const cancelling = await jobs.cancel({ job_id: jobId, grace_seconds: 0 }, ctx);
    assert.equal(cancelling.state, "cancelling");
    const cancellingNoop = await jobs.resume({ job_id: jobId }, ctx);
    assert.equal(cancellingNoop.resumed, false);
    assert.equal(cancellingNoop.state, "cancelling");
    assert.equal(jobs.cancelSync(jobId, ctx), true);
    assert.equal(store.getJob(jobId).state, "cancelled");

    const resumedCancelled = await jobs.resume({ job_id: jobId }, ctx);
    assert.equal(resumedCancelled.resumed, true);
    assert.equal(resumedCancelled.state, "queued");

    const secondRun = jobs.startSync(jobId, ctx);
    assert.equal(secondRun.attempt, 2);
    assert.equal(jobs.completeSync(jobId, secondRun.attempt, { valid: true }, ctx), true);
    const succeededNoop = await jobs.resume({ job_id: jobId }, ctx);
    assert.equal(succeededNoop.resumed, false);
    assert.equal(succeededNoop.state, "succeeded");
    assert.deepEqual(succeededNoop.result, { valid: true });

    const nonRetryable = await jobs.submit(
      { tool_name: "validate_archive", request: { archive_id: "arc_nr" }, request_hash: "sha256:nr" },
      ctx,
    );
    const nrRun = jobs.startSync(nonRetryable.job.job_id, ctx);
    assert.equal(
      jobs.failSync(nonRetryable.job.job_id, nrRun.attempt, new AppError("E_INVALID_ARGUMENT", "bad input"), ctx),
      true,
    );
    const nrStatus = await jobs.get({ job_id: nonRetryable.job.job_id }, ctx);
    assert.equal(nrStatus.state, "failed");
    assert.equal(nrStatus.resumable, false);
    await assert.rejects(
      () => jobs.resume({ job_id: nonRetryable.job.job_id }, ctx),
      (err) =>
        err.code === "E_JOB_NOT_RESUMABLE" &&
        err.details?.state === "failed" &&
        err.details?.attempt === 1 &&
        err.details?.max_attempts === 3,
    );

    const retryable = await jobs.submit(
      { tool_name: "validate_archive", request: { archive_id: "arc_rt" }, request_hash: "sha256:rt" },
      ctx,
    );
    const rtRun = jobs.startSync(retryable.job.job_id, ctx);
    assert.equal(
      jobs.failSync(retryable.job.job_id, rtRun.attempt, new AppError("E_UPSTREAM_TIMEOUT", "timed out"), ctx),
      true,
    );
    const rtStatus = await jobs.get({ job_id: retryable.job.job_id }, ctx);
    assert.equal(rtStatus.resumable, true);
    const resumedRetryable = await jobs.resume({ job_id: retryable.job.job_id }, ctx);
    assert.equal(resumedRetryable.resumed, true);
    assert.equal(resumedRetryable.state, "queued");
    assert.equal(resumedRetryable.attempt, 1);
    assert.equal(resumedRetryable.error, null);
    assert.equal(store.getJob(retryable.job.job_id).finished_at, null);
  } finally {
    env.close();
  }
});

test("failed and interrupted jobs stop resuming once max_attempts is exhausted", async () => {
  const env = await openJobService("moon-warc-attempt-limit-");
  try {
    const { jobs, store, ctx } = env;
    const submitted = await jobs.submit(
      {
        tool_name: "validate_archive",
        request: { archive_id: "arc_retry" },
        request_hash: "sha256:retry",
        max_attempts: 2,
      },
      ctx,
    );
    const jobId = submitted.job.job_id;
    for (let attemptNumber = 1; attemptNumber <= 2; attemptNumber += 1) {
      const { attempt } = jobs.startSync(jobId, ctx);
      assert.equal(attempt, attemptNumber);
      assert.equal(
        jobs.failSync(jobId, attempt, new AppError("E_UPSTREAM_TIMEOUT", "timed out"), ctx),
        true,
      );
      if (attemptNumber === 1) {
        const resumed = await jobs.resume({ job_id: jobId }, ctx);
        assert.equal(resumed.resumed, true);
        assert.equal(resumed.state, "queued");
      }
    }
    const status = await jobs.get({ job_id: jobId }, ctx);
    assert.equal(status.state, "failed");
    assert.equal(status.attempt, 2);
    assert.equal(status.max_attempts, 2);
    assert.equal(status.resumable, false);
    await assert.rejects(
      () => jobs.resume({ job_id: jobId }, ctx),
      (err) =>
        err.code === "E_JOB_NOT_RESUMABLE" &&
        err.details?.state === "failed" &&
        err.details?.attempt === 2 &&
        err.details?.max_attempts === 2,
    );
    assert.deepEqual(store.listJobAttempts(jobId).map((entry) => entry.state), ["failed", "failed"]);

    const interrupted = await jobs.submit(
      {
        tool_name: "validate_archive",
        request: { archive_id: "arc_int" },
        request_hash: "sha256:int",
        max_attempts: 1,
      },
      ctx,
    );
    jobs.startSync(interrupted.job.job_id, ctx);
    env.advance(120_000);
    await jobs.reap({ now: env.now().toISOString() }, ctx);
    assert.equal(store.getJob(interrupted.job.job_id).state, "interrupted");
    await assert.rejects(
      () => jobs.resume({ job_id: interrupted.job.job_id }, ctx),
      (err) =>
        err.code === "E_JOB_NOT_RESUMABLE" &&
        err.details?.state === "interrupted" &&
        err.details?.attempt === 1 &&
        err.details?.max_attempts === 1,
    );
  } finally {
    env.close();
  }
});

test("wait_seconds=0 returns immediately and wait_seconds timeout returns the latest non-terminal status", async () => {
  const env = await openJobService("moon-warc-wait-");
  try {
    const { jobs, ctx } = env;
    const submitted = await jobs.submit(
      { tool_name: "validate_archive", request: { archive_id: "arc_w" }, request_hash: "sha256:w" },
      ctx,
    );
    const jobId = submitted.job.job_id;
    const immediate = await jobs.wait({ job_id: jobId, wait_seconds: 0 }, ctx);
    assert.equal(immediate.state, "queued");
    assert.equal(immediate.job_id, jobId);

    const negative = await jobs.wait({ job_id: jobId, wait_seconds: -5 }, ctx);
    assert.equal(negative.state, "queued");
    const nonFinite = await jobs.wait({ job_id: jobId, wait_seconds: Number.NaN }, ctx);
    assert.equal(nonFinite.state, "queued");

    let settled = false;
    const pending = jobs.wait({ job_id: jobId, wait_seconds: 5 }, ctx).then((status) => {
      settled = true;
      return status;
    });
    await new Promise((resolve) => setTimeout(resolve, 80));
    assert.equal(settled, false);
    env.advance(6_000);
    const timedOut = await pending;
    assert.equal(timedOut.state, "queued");
    assert.equal(timedOut.job_id, jobId);
  } finally {
    env.close();
  }
});

test("wait wakes a queued job and returns once it reaches a terminal state", async () => {
  const env = await openJobService("moon-warc-wait-wake-");
  try {
    const { jobs, ctx } = env;
    jobs.registerExecutor("validate_archive", async (job) => ({ valid: true, job_id: job.job_id }));
    const submitted = await jobs.submit(
      {
        tool_name: "validate_archive",
        request: { archive_id: "arc_wake" },
        request_hash: "sha256:wake",
        wake: false,
      },
      ctx,
    );
    assert.equal(submitted.job.state, "queued");
    const status = await jobs.wait({ job_id: submitted.job.job_id, wait_seconds: 5 }, ctx);
    assert.equal(status.state, "succeeded");
    assert.deepEqual(status.result, { valid: true, job_id: submitted.job.job_id });
  } finally {
    env.close();
  }
});

test("submit rejects idempotency conflicts and enforces agent and tenant concurrency limits", async () => {
  const env = await openJobService("moon-warc-submit-limits-");
  try {
    const { jobs, store, ctx } = env;
    const key = "idempotency-conflict-key-0001";
    const first = await jobs.submit(
      {
        tool_name: "validate_archive",
        request: { archive_id: "arc_a" },
        request_hash: "sha256:aaa",
        idempotency_key: key,
      },
      ctx,
    );
    assert.equal(first.created, true);
    const replay = await jobs.submit(
      {
        tool_name: "validate_archive",
        request: { archive_id: "arc_a" },
        request_hash: "sha256:aaa",
        idempotency_key: key,
      },
      ctx,
    );
    assert.equal(replay.created, false);
    assert.equal(replay.job.job_id, first.job.job_id);
    assert.equal(replay.idempotency_replayed, false);
    await assert.rejects(
      () =>
        jobs.submit(
          {
            tool_name: "validate_archive",
            request: { archive_id: "arc_b" },
            request_hash: "sha256:bbb",
            idempotency_key: key,
          },
          ctx,
        ),
      (err) =>
        err.code === "E_IDEMPOTENCY_CONFLICT" &&
        err.details?.existing_job_id === first.job.job_id &&
        err.details?.existing_request_hash === "sha256:aaa",
    );

    store.putIdempotency({
      tenant_id: "local",
      agent_id: "local",
      tool_name: "validate_archive",
      idempotency_key: "sync-response-key-0001",
      request_hash: "sha256:sync",
      job_id: null,
      response_json: JSON.stringify({ ok: true }),
      created_at: env.now().toISOString(),
      expires_at: new Date(env.now().getTime() + 86_400_000).toISOString(),
    });
    await assert.rejects(
      () =>
        jobs.submit(
          {
            tool_name: "validate_archive",
            request: { archive_id: "arc_sync" },
            request_hash: "sha256:sync",
            idempotency_key: "sync-response-key-0001",
          },
          ctx,
        ),
      (err) => err.code === "E_IDEMPOTENCY_CONFLICT" && err.details?.existing_request_hash === "sha256:sync",
    );

    const second = await jobs.submit(
      { tool_name: "validate_archive", request: { archive_id: "arc_c" }, request_hash: "sha256:ccc" },
      ctx,
    );
    assert.equal(second.created, true);
    await assert.rejects(
      () =>
        jobs.submit(
          { tool_name: "validate_archive", request: { archive_id: "arc_d" }, request_hash: "sha256:ddd" },
          ctx,
        ),
      (err) =>
        err.code === "E_RATE_LIMITED" &&
        err.retryable === true &&
        err.details?.scope === "agent" &&
        err.details?.limit === "MAX_CONCURRENT_JOBS_PER_AGENT" &&
        err.details?.max === 2,
    );

    const otherAgent = { ...ctx, agent_id: "agent-b" };
    const b1 = await jobs.submit(
      { tool_name: "validate_archive", request: { archive_id: "arc_e" }, request_hash: "sha256:eee" },
      otherAgent,
    );
    const b2 = await jobs.submit(
      { tool_name: "validate_archive", request: { archive_id: "arc_f" }, request_hash: "sha256:fff" },
      otherAgent,
    );
    assert.equal(b1.created, true);
    assert.equal(b2.created, true);
    await assert.rejects(
      () =>
        jobs.submit(
          { tool_name: "validate_archive", request: { archive_id: "arc_g" }, request_hash: "sha256:ggg" },
          otherAgent,
        ),
      (err) =>
        err.code === "E_RATE_LIMITED" &&
        err.retryable === true &&
        err.details?.scope === "tenant" &&
        err.details?.limit === "MAX_CONCURRENT_JOBS_PER_TENANT" &&
        err.details?.max === 4,
    );

    const firstRun = jobs.startSync(first.job.job_id, ctx);
    assert.equal(jobs.completeSync(first.job.job_id, firstRun.attempt, { valid: true }, ctx), true);
    const replayed = await jobs.submit(
      {
        tool_name: "validate_archive",
        request: { archive_id: "arc_a" },
        request_hash: "sha256:aaa",
        idempotency_key: key,
      },
      ctx,
    );
    assert.equal(replayed.created, false);
    assert.equal(replayed.job.job_id, first.job.job_id);
    assert.equal(replayed.idempotency_replayed, true);
    const afterComplete = await jobs.submit(
      { tool_name: "validate_archive", request: { archive_id: "arc_h" }, request_hash: "sha256:hhh" },
      ctx,
    );
    assert.equal(afterComplete.created, true);
  } finally {
    env.close();
  }
});

test("jobErrorFromRow validates stored codes, sanitizes messages and host paths, and bounds details", async () => {
  const env = await openJobService("moon-warc-job-error-");
  try {
    const { jobs, store, ctx } = env;
    const submitted = await jobs.submit(
      { tool_name: "validate_archive", request: { archive_id: "arc_err" }, request_hash: "sha256:err" },
      ctx,
    );
    const jobId = submitted.job.job_id;
    const { attempt } = jobs.startSync(jobId, ctx);
    assert.equal(
      jobs.failSync(
        jobId,
        attempt,
        new AppError("E_ADAPTER_ERROR", "engine failed", {
          details: { exit_code: 2, stderr_tail: "boom" },
        }),
        ctx,
      ),
      true,
    );
    const validRow = store.getJob(jobId);
    const valid = jobErrorFromRow(validRow);
    assert.ok(valid);
    assert.equal(valid.code, "E_ADAPTER_ERROR");
    assert.equal(valid.message, "engine failed");
    assert.equal(valid.retryable, false);
    assert.deepEqual(valid.details, { exit_code: 2, stderr_tail: "boom" });
    assert.equal(valid.source, "mcp");
    assert.equal(jobErrorFromRow({ ...validRow, error_json: null }), null);

    const huge = await jobs.submit(
      { tool_name: "validate_archive", request: { archive_id: "arc_huge" }, request_hash: "sha256:huge" },
      ctx,
    );
    const hugeRun = jobs.startSync(huge.job.job_id, ctx);
    assert.equal(
      jobs.failSync(
        huge.job.job_id,
        hugeRun.attempt,
        new AppError("E_INTERNAL", "failed at /home/alice/secret.warc", {
          details: { blob: "y".repeat(5000) },
        }),
        ctx,
      ),
      true,
    );
    const stored = JSON.parse(store.getJob(huge.job.job_id).error_json);
    assert.equal(stored.message, "failed at secret.warc");
    assert.deepEqual(stored.details, { truncated: true });

    const corruptError = {
      code: "E_NOT_A_REAL_CODE",
      message: "failed reading /home/alice/private/archive.warc and C:\\Users\\alice\\secret\\copy.warc\u0000",
      retryable: false,
      details: { blob: "x".repeat(5000) },
      source: "cli",
    };
    store.updateJob(jobId, { error_json: JSON.stringify(corruptError) });
    const corruptRow = store.getJob(jobId);
    const corrupt = jobErrorFromRow(corruptRow);
    assert.ok(corrupt);
    assert.equal(corrupt.code, "E_INTERNAL");
    assert.equal(corrupt.message, "failed reading archive.warc and copy.warc");
    assert.equal(corrupt.retryable, true);
    assert.deepEqual(corrupt.details, { truncated: true });
    assert.equal(corrupt.source, "cli");
    assert.ok(!corrupt.message.includes("/home/alice"));
    assert.ok(!corrupt.message.includes("C:\\Users"));

    const status = await jobs.get({ job_id: jobId }, ctx);
    assert.equal(status.error.code, "E_INTERNAL");
    assert.equal(status.error.message, "failed reading archive.warc and copy.warc");
    assert.equal(status.error.retryable, true);
    assert.deepEqual(status.error.details, { truncated: true });
    assert.equal(status.resumable, true);

    store.updateJob(jobId, {
      error_json: JSON.stringify({
        code: "E_INTERNAL",
        message: `${"a".repeat(2000)}\u0007`,
        retryable: true,
        details: { items: [1, 2, 3] },
      }),
    });
    const long = jobErrorFromRow(store.getJob(jobId));
    assert.ok(long);
    assert.equal(long.code, "E_INTERNAL");
    assert.equal(long.message.length, 1024);
    assert.ok(long.message.endsWith("…"));
    assert.ok(!/[\u0000-\u001f\u007f-\u009f]/.test(long.message));
    assert.deepEqual(long.details, { items: [1, 2, 3] });

    store.updateJob(jobId, {
      error_json: JSON.stringify({ code: "E_INTERNAL", message: "no details", details: ["not", "object"] }),
    });
    const noDetails = jobErrorFromRow(store.getJob(jobId));
    assert.ok(noDetails);
    assert.equal(noDetails.details, undefined);
  } finally {
    env.close();
  }
});
