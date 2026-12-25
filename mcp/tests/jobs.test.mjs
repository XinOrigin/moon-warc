import assert from "node:assert/strict";
import { chmodSync, existsSync, mkdirSync, readFileSync, writeFileSync } from "node:fs";
import path from "node:path";
import { DatabaseSync } from "node:sqlite";
import { test } from "node:test";
import { loadConfig } from "../dist/config.js";
import { AppError } from "../dist/errors.js";
import { newJobId } from "../dist/ids.js";
import { Logger } from "../dist/log.js";
import { ArtifactServiceImpl } from "../dist/services/artifacts.js";
import { JobServiceImpl } from "../dist/services/jobs.js";
import { SqliteMetadataStore } from "../dist/store/sqlite.js";
import { connectSdkHost, makeTempDir, registerArchive, SAMPLE_WACZ } from "./helpers.mjs";

const PROVENANCE = {
  schema: "moon-warc.provenance/1",
  tool: "validate_archive",
  tool_version: "0.9.0",
  contract_version: "moon-warc.mcp/1",
  engine_version: "0.9.0",
  moon_warc_version: "0.8.8",
  adapter: "cli",
  request_id: "req_00000000000000000000000000",
  tenant_id: "local",
  agent_id: "local",
  inputs_hash: `sha256:${"0".repeat(64)}`,
  generated_at: "2026-01-01T00:00:00.000Z",
  content_trust: "untrusted",
};

function makeCtx(scopes = ["read", "write", "run", "cancel"]) {
  return {
    tenant_id: "local",
    agent_id: "local",
    scopes,
    request_id: "req_00000000000000000000000000",
    transport: "stdio",
  };
}

function sleep(ms) {
  return new Promise((resolve) => setTimeout(resolve, ms));
}

async function waitForState(jobs, jobId, ctx, state, timeoutMs = 3000) {
  const deadline = Date.now() + timeoutMs;
  for (;;) {
    const status = await jobs.get({ job_id: jobId }, ctx);
    if (status.state === state) {
      return status;
    }
    if (Date.now() >= deadline) {
      throw new Error(`timed out waiting for ${jobId} to reach ${state}; last=${status.state}`);
    }
    await sleep(20);
  }
}

async function openServices(env = {}) {
  const tmp = makeTempDir("moon-warc-jobs-");
  const config = loadConfig({
    MOON_WARC_HOME: tmp.dir,
    MOON_WARC_MCP_LOG_LEVEL: "silent",
    MOON_WARC_JOB_POLL_MS: "20",
    MOON_WARC_JOB_HEARTBEAT_SECONDS: "1",
    MOON_WARC_JOB_LEASE_SECONDS: "2",
    ...env,
  });
  const logger = new Logger("silent");
  const store = await SqliteMetadataStore.open(path.join(tmp.dir, "metadata.sqlite3"));
  const artifacts = new ArtifactServiceImpl(store, config, () => new Date(), logger);
  const jobs = new JobServiceImpl(store, config, () => new Date(), logger, artifacts);
  const ctx = makeCtx();
  store.ensureAgent("local", "local", new Date().toISOString());
  return { tmp, config, store, artifacts, jobs, ctx };
}

function makeJobRow(overrides) {
  const now = "2026-01-01T00:00:00.000Z";
  return {
    job_id: newJobId(),
    tenant_id: "local",
    agent_id: "local",
    tool_name: "validate_archive",
    archive_id: null,
    state: "queued",
    attempt: 0,
    max_attempts: 3,
    priority: 0,
    progress_json: "{}",
    request_json: "{}",
    request_hash: `sha256:${"0".repeat(64)}`,
    idempotency_key: null,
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
    ...overrides,
  };
}

test("JobService worker claims once, heartbeats, completes with attempt and idempotency response", async () => {
  const { tmp, store, jobs, ctx } = await openServices();
  try {
    let calls = 0;
    jobs.registerExecutor("validate_archive", async (job, jobCtx, helpers) => {
      calls += 1;
      helpers.updateProgress({ phase: "validate", done: 0, total: null, unit: "records", pct: null });
      helpers.writeCheckpoint({ phase: "validate", records_processed: 1 });
      await sleep(20);
      return { ok: true, job_id: job.job_id };
    });
    jobs.start();
    const key = "job-idem-key-0001";
    const submitted = await jobs.submit(
      { tool_name: "validate_archive", request: { archive_id: "arc_x" }, request_hash: "sha256:abc", idempotency_key: key },
      ctx,
    );
    assert.equal(submitted.created, true);
    const status = await jobs.wait({ job_id: submitted.job.job_id, wait_seconds: 5 }, ctx);
    assert.equal(status.state, "succeeded");
    assert.equal(status.attempt, 1);
    assert.deepEqual(status.result, { ok: true, job_id: submitted.job.job_id });
    assert.equal(status.progress.pct, 100);
    assert.equal(calls, 1);

    const db = new DatabaseSync(path.join(tmp.dir, "metadata.sqlite3"));
    try {
      const attempts = db.prepare("SELECT * FROM job_attempts WHERE job_id = ?").all(submitted.job.job_id);
      assert.equal(attempts.length, 1);
      assert.equal(attempts[0].attempt, 1);
      assert.equal(attempts[0].state, "succeeded");
      const idem = db.prepare("SELECT * FROM idempotency_keys WHERE idempotency_key = ?").get(key);
      assert.equal(idem.job_id, submitted.job.job_id);
      assert.ok(idem.response_json);
      const actions = db
        .prepare("SELECT action FROM audit_events WHERE target_id = ? ORDER BY rowid")
        .all(submitted.job.job_id)
        .map((row) => row.action);
      assert.deepEqual(actions, ["submit_job", "complete_job"]);
    } finally {
      db.close();
    }

    const replay = await jobs.submit(
      { tool_name: "validate_archive", request: { archive_id: "arc_x" }, request_hash: "sha256:abc", idempotency_key: key },
      ctx,
    );
    assert.equal(replay.created, false);
    assert.equal(replay.idempotency_replayed, true);
    assert.equal(replay.job.job_id, submitted.job.job_id);
    await assert.rejects(
      () =>
        jobs.submit(
          { tool_name: "validate_archive", request: { archive_id: "arc_y" }, request_hash: "sha256:def", idempotency_key: key },
          ctx,
        ),
      (err) =>
        err.code === "E_IDEMPOTENCY_CONFLICT" &&
        err.details.existing_job_id === submitted.job.job_id &&
        err.details.existing_request_hash === "sha256:abc",
    );
    await jobs.stop();
  } finally {
    await jobs.stop();
    store.close();
    tmp.cleanup();
  }
});

test("JobService claims each job once across workers and enforces concurrency caps", async () => {
  const { tmp, store, jobs, ctx } = await openServices({
    MOON_WARC_WORKERS: "4",
    MOON_WARC_MAX_CONCURRENT_JOBS_PER_AGENT: "2",
    MOON_WARC_MAX_CONCURRENT_JOBS_PER_TENANT: "4",
  });
  try {
    let active = 0;
    let maxActive = 0;
    const seen = new Map();
    jobs.registerExecutor("validate_archive", async (job) => {
      active += 1;
      maxActive = Math.max(maxActive, active);
      seen.set(job.job_id, (seen.get(job.job_id) ?? 0) + 1);
      await sleep(30);
      active -= 1;
      return { ok: true };
    });
    jobs.start();
    const submitted = [];
    for (let i = 0; i < 2; i += 1) {
      submitted.push(
        await jobs.submit(
          { tool_name: "validate_archive", request: { i }, request_hash: `sha256:${i}` },
          ctx,
        ),
      );
    }
    await assert.rejects(
      () =>
        jobs.submit(
          { tool_name: "validate_archive", request: { i: 2 }, request_hash: "sha256:2" },
          ctx,
        ),
      (err) =>
        err.code === "E_RATE_LIMITED" &&
        err.details.scope === "agent" &&
        err.details.limit === "MAX_CONCURRENT_JOBS_PER_AGENT" &&
        err.details.max === 2,
    );
    const statuses = await Promise.all(
      submitted.map((entry) => jobs.wait({ job_id: entry.job.job_id, wait_seconds: 10 }, ctx)),
    );
    for (const status of statuses) {
      assert.equal(status.state, "succeeded");
      assert.equal(status.attempt, 1);
    }
    for (let i = 2; i < 5; i += 1) {
      const entry = await jobs.submit(
        { tool_name: "validate_archive", request: { i }, request_hash: `sha256:${i}` },
        ctx,
      );
      const status = await jobs.wait({ job_id: entry.job.job_id, wait_seconds: 10 }, ctx);
      assert.equal(status.state, "succeeded");
      assert.equal(status.attempt, 1);
    }
    assert.equal(seen.size, 5);
    for (const count of seen.values()) {
      assert.equal(count, 1);
    }
    assert.ok(maxActive <= 2, `maxActive ${maxActive} exceeded per-agent cap`);
    const db = new DatabaseSync(path.join(tmp.dir, "metadata.sqlite3"));
    try {
      const attempts = db.prepare("SELECT job_id, COUNT(*) AS count FROM job_attempts GROUP BY job_id").all();
      assert.equal(attempts.length, 5);
      for (const row of attempts) {
        assert.equal(row.count, 1);
      }
    } finally {
      db.close();
    }
    await jobs.stop();
  } finally {
    await jobs.stop();
    store.close();
    tmp.cleanup();
  }
});

test("claimJob is transactional across connections", async () => {
  const { tmp, store, jobs, ctx } = await openServices();
  try {
    const submitted = await jobs.submit(
      { tool_name: "validate_archive", request: { a: 1 }, request_hash: "sha256:a" },
      ctx,
    );
    const store2 = await SqliteMetadataStore.open(path.join(tmp.dir, "metadata.sqlite3"));
    try {
      const now = new Date().toISOString();
      const lease = new Date(Date.now() + 60_000).toISOString();
      const first = store.claimJob("w1", now, lease, 2, 4, ["validate_archive"]);
      const second = store2.claimJob("w2", now, lease, 2, 4, ["validate_archive"]);
      assert.ok(first);
      assert.equal(second, null);
      assert.equal(first.job_id, submitted.job.job_id);
      assert.equal(first.attempt, 1);
      assert.equal(first.lease_owner, "w1");
      const db = new DatabaseSync(path.join(tmp.dir, "metadata.sqlite3"));
      try {
        const attempts = db.prepare("SELECT COUNT(*) AS count FROM job_attempts WHERE job_id = ?").get(submitted.job.job_id);
        assert.equal(attempts.count, 1);
      } finally {
        db.close();
      }
    } finally {
      store2.close();
    }
  } finally {
    store.close();
    tmp.cleanup();
  }
});

test("lease expiry marks job interrupted and resume reuses the same job with attempt 2", async () => {
  const { tmp, store, jobs, ctx } = await openServices();
  try {
    const adminCtx = makeCtx(["admin"]);
    const submitted = await jobs.submit(
      { tool_name: "validate_archive", request: { archive_id: "arc_x" }, request_hash: "sha256:abc" },
      ctx,
    );
    const jobId = submitted.job.job_id;
    const now = new Date();
    const lease = new Date(now.getTime() + 60_000).toISOString();
    const claimed = store.claimJob("w1", now.toISOString(), lease, 2, 4, ["validate_archive"]);
    assert.ok(claimed);
    assert.equal(claimed.attempt, 1);
    assert.equal(jobs.heartbeat(jobId, "w1"), true);
    assert.equal(jobs.heartbeat(jobId, "w2"), false);
    store.updateJob(jobId, { lease_expires_at: new Date(now.getTime() - 1000).toISOString() });
    const reap = await jobs.reap({ now: now.toISOString() }, adminCtx);
    assert.equal(reap.interrupted, 1);
    const interrupted = await jobs.get({ job_id: jobId }, ctx);
    assert.equal(interrupted.state, "interrupted");
    assert.equal(interrupted.resumable, true);
    assert.equal(interrupted.attempt, 1);
    const db = new DatabaseSync(path.join(tmp.dir, "metadata.sqlite3"));
    try {
      const row = db.prepare("SELECT lease_owner, lease_expires_at FROM jobs WHERE job_id = ?").get(jobId);
      assert.equal(row.lease_owner, null);
      assert.equal(row.lease_expires_at, null);
      const attempt = db.prepare("SELECT state FROM job_attempts WHERE job_id = ? AND attempt = 1").get(jobId);
      assert.equal(attempt.state, "interrupted");
    } finally {
      db.close();
    }
    const resumed = await jobs.resume({ job_id: jobId }, ctx);
    assert.equal(resumed.resumed, true);
    assert.equal(resumed.state, "queued");
    assert.equal(resumed.attempt, 1);
    const claimed2 = store.claimJob("w2", now.toISOString(), lease, 2, 4, ["validate_archive"]);
    assert.ok(claimed2);
    assert.equal(claimed2.attempt, 2);
    const completed = store.completeJobLease(
      jobId,
      "w2",
      2,
      JSON.stringify({ ok: true }),
      JSON.stringify({ phase: "done", done: 1, total: 1, unit: "records", pct: 100 }),
      now.toISOString(),
    );
    assert.equal(completed, true);
    const final = await jobs.get({ job_id: jobId }, ctx);
    assert.equal(final.state, "succeeded");
    assert.equal(final.attempt, 2);
  } finally {
    store.close();
    tmp.cleanup();
  }
});

test("JobService cancel handles queued, running, grace timeout, idempotency, and partial artifact cleanup", async () => {
  const { tmp, store, jobs, ctx } = await openServices();
  try {
    const queued = await jobs.submit(
      { tool_name: "validate_archive", request: { q: 1 }, request_hash: "sha256:q" },
      ctx,
    );
    const queuedCancel = await jobs.cancel({ job_id: queued.job.job_id, reason: "queued cancel" }, ctx);
    assert.equal(queuedCancel.state, "cancelled");
    assert.equal(queuedCancel.already_terminal, false);
    assert.equal(queuedCancel.cancel_requested, true);
    assert.equal(queuedCancel.resumable, true);
    const queuedAgain = await jobs.cancel({ job_id: queued.job.job_id }, ctx);
    assert.equal(queuedAgain.already_terminal, true);
    await assert.rejects(
      () => jobs.cancel({ job_id: queued.job.job_id }, { ...ctx, agent_id: "other" }),
      (err) => err.code === "E_FORBIDDEN",
    );
    await assert.rejects(
      () => jobs.cancel({ job_id: queued.job.job_id }, { ...ctx, tenant_id: "other" }),
      (err) => err.code === "E_NOT_FOUND",
    );

    let startedResolve;
    const started = new Promise((resolve) => {
      startedResolve = resolve;
    });
    let aborted = false;
    jobs.registerExecutor("validate_archive", async (job, jobCtx, helpers) => {
      const source = path.join(tmp.dir, "tenants", "local", "tmp", job.job_id, "partial.json");
      mkdirSync(path.dirname(source), { recursive: true });
      writeFileSync(source, "partial");
      await helpers.putArtifact({
        tenant_id: "local",
        agent_id: "local",
        job_id: job.job_id,
        kind: "validation_report",
        media_type: "application/json",
        encoding: "identity",
        filename: "partial.json",
        source_path: source,
        retention_class: "ephemeral",
        visibility: "private",
        provenance: PROVENANCE,
        partial: true,
      });
      startedResolve();
      await new Promise((resolve) => {
        jobCtx.signal.addEventListener(
          "abort",
          () => {
            aborted = true;
            resolve();
          },
          { once: true },
        );
      });
      throw new Error("cancelled");
    });
    jobs.start();
    const running = await jobs.submit(
      { tool_name: "validate_archive", request: { r: 1 }, request_hash: "sha256:r" },
      ctx,
    );
    await started;
    const cancelled = await jobs.cancel({ job_id: running.job.job_id, grace_seconds: 5 }, ctx);
    assert.equal(cancelled.state, "cancelled");
    assert.equal(cancelled.already_terminal, false);
    assert.equal(cancelled.artifacts.length, 0);
    assert.equal(cancelled.resumable, true);
    assert.equal(aborted, true);
    const db = new DatabaseSync(path.join(tmp.dir, "metadata.sqlite3"));
    try {
      const artifacts = db.prepare("SELECT * FROM artifacts WHERE job_id = ?").all(running.job.job_id);
      assert.equal(artifacts.length, 1);
      assert.ok(artifacts[0].deleted_at);
      const attempt = db.prepare("SELECT state FROM job_attempts WHERE job_id = ? AND attempt = 1").get(running.job.job_id);
      assert.equal(attempt.state, "cancelled");
      const job = db.prepare("SELECT checkpoint_json FROM jobs WHERE job_id = ?").get(running.job.job_id);
      assert.ok(job.checkpoint_json);
    } finally {
      db.close();
    }
    jobs.registerExecutor("validate_archive", async () => {
      await sleep(300);
      return { ok: true };
    });
    const slow = await jobs.submit(
      { tool_name: "validate_archive", request: { s: 1 }, request_hash: "sha256:s" },
      ctx,
    );
    await waitForState(jobs, slow.job.job_id, ctx, "running");
    const grace = await jobs.cancel({ job_id: slow.job.job_id, grace_seconds: 0 }, ctx);
    assert.equal(grace.state, "cancelling");
    assert.equal(grace.already_terminal, false);
    assert.equal(grace.poll_after_ms, 500);
    const slowFinal = await jobs.wait({ job_id: slow.job.job_id, wait_seconds: 3 }, ctx);
    assert.equal(slowFinal.state, "cancelled");

    jobs.registerExecutor("validate_archive", async () => ({ ok: true }));
    const okJob = await jobs.submit(
      { tool_name: "validate_archive", request: { ok: 1 }, request_hash: "sha256:ok" },
      ctx,
    );
    const okStatus = await jobs.wait({ job_id: okJob.job.job_id, wait_seconds: 3 }, ctx);
    assert.equal(okStatus.state, "succeeded");
    await assert.rejects(
      () => jobs.cancel({ job_id: okJob.job.job_id }, ctx),
      (err) => err.code === "E_JOB_NOT_CANCELLABLE" && err.details.state === "succeeded",
    );
    await jobs.stop();
  } finally {
    await jobs.stop();
    store.close();
    tmp.cleanup();
  }
});

test("JobService resume reuses failed and cancelled jobs and enforces preconditions", async () => {
  const { tmp, store, jobs, ctx } = await openServices();
  try {
    let failFirst = true;
    jobs.registerExecutor("validate_archive", async (job) => {
      if (failFirst) {
        failFirst = false;
        throw new AppError("E_INTERNAL", "transient");
      }
      return { ok: true, attempt: job.attempt };
    });
    jobs.start();
    const key = "resume-failed-key-0001";
    const first = await jobs.submit(
      { tool_name: "validate_archive", request: { a: 1 }, request_hash: "sha256:a", idempotency_key: key },
      ctx,
    );
    const failed = await jobs.wait({ job_id: first.job.job_id, wait_seconds: 5 }, ctx);
    assert.equal(failed.state, "failed");
    assert.equal(failed.error.code, "E_INTERNAL");
    assert.equal(failed.error.retryable, true);
    assert.equal(failed.resumable, true);
    const replay = await jobs.submit(
      { tool_name: "validate_archive", request: { a: 1 }, request_hash: "sha256:a", idempotency_key: key },
      ctx,
    );
    assert.equal(replay.created, false);
    assert.equal(replay.job.state, "failed");
    const resumed = await jobs.resume({ job_id: first.job.job_id }, ctx);
    assert.equal(resumed.resumed, true);
    assert.equal(resumed.state, "queued");
    const done = await jobs.wait({ job_id: first.job.job_id, wait_seconds: 5 }, ctx);
    assert.equal(done.state, "succeeded");
    assert.equal(done.attempt, 2);
    assert.deepEqual(done.result, { ok: true, attempt: 2 });
    const noop = await jobs.resume({ job_id: first.job.job_id }, ctx);
    assert.equal(noop.resumed, false);
    assert.equal(noop.state, "succeeded");

    jobs.registerExecutor("validate_archive", async () => {
      throw new AppError("E_ADAPTER_ERROR", "bad");
    });
    const second = await jobs.submit(
      { tool_name: "validate_archive", request: { b: 1 }, request_hash: "sha256:b" },
      ctx,
    );
    const failed2 = await jobs.wait({ job_id: second.job.job_id, wait_seconds: 5 }, ctx);
    assert.equal(failed2.state, "failed");
    assert.equal(failed2.error.retryable, false);
    assert.equal(failed2.resumable, false);
    await assert.rejects(
      () => jobs.resume({ job_id: second.job.job_id }, ctx),
      (err) => err.code === "E_JOB_NOT_RESUMABLE" && err.details.state === "failed",
    );

    jobs.registerExecutor("validate_archive", async () => {
      throw new AppError("E_INTERNAL", "transient");
    });
    const third = await jobs.submit(
      { tool_name: "validate_archive", request: { c: 1 }, request_hash: "sha256:c", max_attempts: 1 },
      ctx,
    );
    const failed3 = await jobs.wait({ job_id: third.job.job_id, wait_seconds: 5 }, ctx);
    assert.equal(failed3.state, "failed");
    assert.equal(failed3.resumable, false);
    await assert.rejects(
      () => jobs.resume({ job_id: third.job.job_id }, ctx),
      (err) => err.code === "E_JOB_NOT_RESUMABLE" && err.details.attempt === 1 && err.details.max_attempts === 1,
    );

    let block = true;
    jobs.registerExecutor("validate_archive", async (job, jobCtx) => {
      if (block) {
        await new Promise((resolve) => {
          jobCtx.signal.addEventListener("abort", resolve, { once: true });
        });
        throw new Error("cancelled");
      }
      return { ok: true };
    });
    const fourth = await jobs.submit(
      { tool_name: "validate_archive", request: { d: 1 }, request_hash: "sha256:d" },
      ctx,
    );
    await waitForState(jobs, fourth.job.job_id, ctx, "running");
    const cancelled = await jobs.cancel({ job_id: fourth.job.job_id, grace_seconds: 5 }, ctx);
    assert.equal(cancelled.state, "cancelled");
    block = false;
    const resumed4 = await jobs.resume({ job_id: fourth.job.job_id }, ctx);
    assert.equal(resumed4.resumed, true);
    const done4 = await jobs.wait({ job_id: fourth.job.job_id, wait_seconds: 5 }, ctx);
    assert.equal(done4.state, "succeeded");
    assert.equal(done4.attempt, 2);
    await jobs.stop();
  } finally {
    await jobs.stop();
    store.close();
    tmp.cleanup();
  }
});

test("JobService reaper purges expired jobs, idempotency keys, audit events, and old interrupted jobs", async () => {
  const { tmp, store, jobs, ctx } = await openServices();
  try {
    const adminCtx = makeCtx(["admin"]);
    const oldJob = makeJobRow({
      state: "succeeded",
      attempt: 1,
      finished_at: "2025-11-01T00:00:00.000Z",
      updated_at: "2025-11-01T00:00:00.000Z",
    });
    const recentJob = makeJobRow({
      state: "succeeded",
      attempt: 1,
      finished_at: "2026-01-01T00:00:00.000Z",
      updated_at: "2026-01-01T00:00:00.000Z",
    });
    const oldInterrupted = makeJobRow({
      state: "interrupted",
      attempt: 1,
      updated_at: "2025-11-01T00:00:00.000Z",
    });
    const stuckCancelling = makeJobRow({
      state: "cancelling",
      attempt: 1,
      cancel_requested_at: "2025-12-31T22:00:00.000Z",
      updated_at: "2025-12-31T22:00:00.000Z",
    });
    for (const row of [oldJob, recentJob, oldInterrupted, stuckCancelling]) {
      store.insertJob(row);
      if (row.attempt > 0) {
        store.insertJobAttempt({
          job_id: row.job_id,
          attempt: row.attempt,
          state: row.state,
          worker_id: "w1",
          started_at: row.created_at,
          finished_at: row.finished_at,
          error_json: null,
        });
      }
    }
    store.putIdempotency({
      tenant_id: "local",
      agent_id: "local",
      tool_name: "validate_archive",
      idempotency_key: "old-idem-key-0001",
      request_hash: "sha256:old",
      job_id: oldJob.job_id,
      response_json: null,
      created_at: "2025-11-01T00:00:00.000Z",
      expires_at: "2025-11-02T00:00:00.000Z",
    });
    store.insertAudit({
      event_id: "evt_old",
      tenant_id: "local",
      agent_id: "local",
      request_id: null,
      tool_name: "validate_archive",
      action: "old_event",
      target_type: "job",
      target_id: oldJob.job_id,
      outcome: "success",
      error_code: null,
      detail_json: null,
      created_at: "2025-09-01T00:00:00.000Z",
    });
    const reap = await jobs.reap({ now: "2026-01-01T00:00:00.000Z" }, adminCtx);
    assert.equal(reap.purged_jobs, 1);
    assert.equal(reap.stuck_cancelling, 1);
    assert.equal(store.getJob(oldJob.job_id), null);
    assert.equal(store.getJob(recentJob.job_id).state, "succeeded");
    const failedInterrupted = store.getJob(oldInterrupted.job_id);
    assert.equal(failedInterrupted.state, "failed");
    assert.equal(JSON.parse(failedInterrupted.error_json).code, "E_BUDGET_EXCEEDED");
    const cancelledStuck = store.getJob(stuckCancelling.job_id);
    assert.equal(cancelledStuck.state, "cancelled");
    assert.equal(cancelledStuck.finished_at, "2026-01-01T00:00:00.000Z");
    assert.equal(store.getIdempotency("local", "local", "validate_archive", "old-idem-key-0001"), null);
    const db = new DatabaseSync(path.join(tmp.dir, "metadata.sqlite3"));
    try {
      const attempts = db.prepare("SELECT COUNT(*) AS count FROM job_attempts WHERE job_id = ?").get(oldJob.job_id);
      assert.equal(attempts.count, 0);
      const audits = db.prepare("SELECT COUNT(*) AS count FROM audit_events WHERE event_id = 'evt_old'").get();
      assert.equal(audits.count, 0);
    } finally {
      db.close();
    }
    const status = await jobs.get({ job_id: recentJob.job_id }, ctx);
    assert.equal(status.state, "succeeded");
  } finally {
    store.close();
    tmp.cleanup();
  }
});

test("get_job_status and cancel_job tool contracts, async lifecycle, cancel/resume, and error codes", async () => {
  const tmp = makeTempDir("moon-warc-jobs-tools-");
  const marker = path.join(tmp.dir, "slow.marker");
  const script = path.join(tmp.dir, "fake-validate.sh");
  writeFileSync(
    script,
    `#!/bin/sh\nif [ "$1" = "--version" ]; then echo 'moon-warc 0.9.0-fake'; exit 0; fi\nif [ "$1" = "validate" ]; then\n  if [ ! -f '${marker}' ]; then touch '${marker}'; sleep 5; fi\n  echo '{"file":"x","format":"wacz","mode":"strict","valid":true,"record_count":5,"error_count":0,"warning_count":0,"diagnostics":[],"wacz_verified":true,"wacz_version":"1.1.1"}'\n  exit 0\nfi\nexit 2\n`,
  );
  chmodSync(script, 0o755);
  const host = await connectSdkHost({ env: { MOON_WARC_BIN: script, MOON_WARC_JOB_POLL_MS: "20" } });
  try {
    const record = await registerArchive(host, SAMPLE_WACZ);
    const key = "jobs-tool-key-0001";
    const accepted = await host.call("validate_archive", {
      archive_id: record.archive_id,
      idempotency_key: key,
      async: true,
      store_report: true,
    });
    assert.equal(accepted.isError, false);
    const jobId = accepted.structuredContent.job.job_id;
    let running = false;
    for (let attempt = 0; attempt < 100; attempt += 1) {
      const poll = await host.call("get_job_status", { job_id: jobId });
      if (poll.structuredContent.result.state === "running" && existsSync(marker)) {
        running = true;
        break;
      }
      await sleep(25);
    }
    assert.equal(running, true);

    const cancelled = await host.call("cancel_job", { job_id: jobId, reason: "test cancel", grace_seconds: 5 });
    assert.equal(cancelled.isError, false);
    const cancelSc = cancelled.structuredContent;
    assert.equal(cancelSc.ok, true);
    assert.equal(cancelSc.status, "completed");
    assert.equal(cancelSc.result.state, "cancelled");
    assert.equal(cancelSc.result.already_terminal, false);
    assert.equal(cancelSc.result.resumable, true);
    assert.equal(cancelSc.result.cancel_requested, true);
    assert.deepEqual(cancelSc.result.artifacts, []);
    assert.equal(cancelSc.result.error, null);
    assert.equal(cancelSc.result.provenance.job_id, jobId);
    assert.equal(cancelSc.result.provenance.content_trust, "mixed");
    assert.equal(cancelSc.provenance.job_id, jobId);
    assert.equal(cancelSc.provenance.archive_id, record.archive_id);
    assert.equal(cancelSc.provenance.archive_sha256, record.sha256);
    assert.equal(cancelSc.provenance.content_trust, "mixed");

    const cancelledAgain = await host.call("cancel_job", { job_id: jobId });
    assert.equal(cancelledAgain.isError, false);
    assert.equal(cancelledAgain.structuredContent.result.already_terminal, true);
    assert.equal(cancelledAgain.structuredContent.result.state, "cancelled");

    const cancelledStatus = await host.call("get_job_status", { job_id: jobId });
    assert.equal(cancelledStatus.isError, false);
    assert.equal(cancelledStatus.structuredContent.result.state, "cancelled");
    assert.equal(cancelledStatus.structuredContent.result.resumable, true);
    assert.equal(cancelledStatus.structuredContent.result.result, null);
    assert.deepEqual(cancelledStatus.structuredContent.result.artifacts, []);

    const resumed = await host.call("validate_archive", {
      archive_id: record.archive_id,
      idempotency_key: key,
      store_report: true,
      resume: true,
    });
    assert.equal(resumed.isError, false);
    assert.equal(resumed.structuredContent.status, "completed");
    assert.equal(resumed.structuredContent.provenance.job_id, jobId);
    assert.ok(resumed.structuredContent.result.artifact);
    assert.equal(resumed.structuredContent.result.artifact.partial, false);

    const status = await host.call("get_job_status", { job_id: jobId, wait_seconds: 5 });
    assert.equal(status.isError, false);
    const statusSc = status.structuredContent;
    assert.equal(statusSc.result.state, "succeeded");
    assert.equal(statusSc.result.job_id, jobId);
    assert.equal(statusSc.result.tool, "validate_archive");
    assert.ok(statusSc.result.attempt >= 2);
    assert.equal(statusSc.result.max_attempts, 3);
    assert.equal(statusSc.result.cancel_requested, false);
    assert.equal(statusSc.result.resumable, false);
    assert.equal(statusSc.result.error, null);
    assert.equal(statusSc.result.artifacts.length, 1);
    assert.equal(statusSc.result.artifacts[0].partial, false);
    assert.equal(statusSc.result.artifacts_truncated, false);
    assert.equal(statusSc.result.result.valid, true);
    assert.equal(statusSc.result.provenance.job_id, jobId);
    assert.equal(statusSc.result.provenance.content_trust, "mixed");
    assert.equal(statusSc.provenance.job_id, jobId);
    assert.equal(statusSc.provenance.archive_id, record.archive_id);
    assert.equal(statusSc.provenance.archive_sha256, record.sha256);
    assert.deepEqual(statusSc.provenance.artifact_ids, [statusSc.result.artifacts[0].artifact_id]);
    assert.equal(statusSc.provenance.content_trust, "mixed");

    const noResult = await host.call("get_job_status", {
      job_id: jobId,
      include_result: false,
      include_artifacts: false,
    });
    assert.equal(noResult.isError, false);
    assert.equal(noResult.structuredContent.result.result, null);
    assert.deepEqual(noResult.structuredContent.result.artifacts, []);

    const retry = await host.call("validate_archive", {
      archive_id: record.archive_id,
      idempotency_key: key,
      store_report: true,
    });
    assert.equal(retry.isError, false);
    assert.equal(retry.structuredContent.provenance.job_id, jobId);
    assert.equal(retry.structuredContent.provenance.idempotency_replayed, true);

    const notCancellable = await host.call("cancel_job", { job_id: jobId });
    assert.equal(notCancellable.isError, true);
    assert.deepEqual(Object.keys(notCancellable.structuredContent).sort(), ["error", "ok", "provenance"]);
    assert.equal(notCancellable.structuredContent.error.code, "E_JOB_NOT_CANCELLABLE");
    assert.equal(notCancellable.structuredContent.error.details.state, "succeeded");
    assert.equal(notCancellable.structuredContent.provenance.content_trust, "trusted");

    const missingJob = `job_${"0".repeat(26)}`;
    const missingStatus = await host.call("get_job_status", { job_id: missingJob });
    assert.equal(missingStatus.isError, true);
    assert.equal(missingStatus.structuredContent.error.code, "E_NOT_FOUND");
    const missingCancel = await host.call("cancel_job", { job_id: missingJob });
    assert.equal(missingCancel.isError, true);
    assert.equal(missingCancel.structuredContent.error.code, "E_NOT_FOUND");
    const badId = await host.call("get_job_status", { job_id: "job_123" });
    assert.equal(badId.isError, true);
    assert.match(badId.content[0].text, /Input validation error/);
    const badGrace = await host.call("cancel_job", { job_id: jobId, grace_seconds: 31 });
    assert.equal(badGrace.isError, true);
    assert.match(badGrace.content[0].text, /Input validation error/);

    const otherAgent = await connectSdkHost({
      env: { MOON_WARC_HOME: host.home, MOON_WARC_AGENT_ID: "agent-2", MOON_WARC_BIN: script },
    });
    try {
      const forbiddenStatus = await otherAgent.call("get_job_status", { job_id: jobId });
      assert.equal(forbiddenStatus.isError, true);
      assert.equal(forbiddenStatus.structuredContent.error.code, "E_FORBIDDEN");
      const forbiddenCancel = await otherAgent.call("cancel_job", { job_id: jobId });
      assert.equal(forbiddenCancel.isError, true);
      assert.equal(forbiddenCancel.structuredContent.error.code, "E_FORBIDDEN");
    } finally {
      await otherAgent.close();
    }
    const otherTenant = await connectSdkHost({
      env: { MOON_WARC_HOME: host.home, MOON_WARC_TENANT_ID: "tenant-2", MOON_WARC_BIN: script },
    });
    try {
      const hiddenStatus = await otherTenant.call("get_job_status", { job_id: jobId });
      assert.equal(hiddenStatus.isError, true);
      assert.equal(hiddenStatus.structuredContent.error.code, "E_NOT_FOUND");
      const hiddenCancel = await otherTenant.call("cancel_job", { job_id: jobId });
      assert.equal(hiddenCancel.isError, true);
      assert.equal(hiddenCancel.structuredContent.error.code, "E_NOT_FOUND");
    } finally {
      await otherTenant.close();
    }

    const artifact = statusSc.result.artifacts[0];
    const artifactDir = path.join(host.home, "tenants", "local", "artifacts", artifact.artifact_id);
    const sidecar = JSON.parse(readFileSync(path.join(artifactDir, "provenance.json"), "utf8"));
    assert.equal(sidecar.job_id, jobId);
    assert.equal(sidecar.archive_id, record.archive_id);
    assert.equal(sidecar.content_trust, "untrusted");
    assert.deepEqual(sidecar.artifact_ids, [artifact.artifact_id]);
  } finally {
    await host.close();
    tmp.cleanup();
  }
});

test("get_job_status trims oversized stored results with a truncated marker", async () => {
  const tmp = makeTempDir("moon-warc-jobs-trim-");
  const diagnostics = [];
  for (let i = 0; i < 1000; i += 1) {
    diagnostics.push({
      severity: "warning",
      code: `W${i}`,
      record_index: i,
      offset: i * 10,
      message: `diagnostic ${i} ${"x".repeat(480)}`,
    });
  }
  const report = {
    file: "x",
    format: "wacz",
    mode: "strict",
    valid: true,
    record_count: 1000,
    error_count: 0,
    warning_count: 1000,
    diagnostics,
    wacz_verified: true,
    wacz_version: "1.1.1",
  };
  const script = path.join(tmp.dir, "many.sh");
  writeFileSync(
    script,
    `#!/bin/sh\nif [ "$1" = "--version" ]; then echo 'moon-warc 0.9.0-many'; exit 0; fi\ncat <<'JSON'\n${JSON.stringify(report)}\nJSON\nexit 0\n`,
  );
  chmodSync(script, 0o755);
  const host = await connectSdkHost({ env: { MOON_WARC_BIN: script } });
  try {
    const record = await registerArchive(host, SAMPLE_WACZ);
    const validate = await host.call("validate_archive", {
      archive_id: record.archive_id,
      max_diagnostics: 1000,
      async: true,
    });
    assert.equal(validate.isError, false);
    const jobId = validate.structuredContent.job.job_id;
    const status = await host.call("get_job_status", { job_id: jobId, wait_seconds: 10 });
    assert.equal(status.isError, false);
    const sc = status.structuredContent;
    const serialized = Buffer.byteLength(JSON.stringify(sc), "utf8");
    assert.ok(serialized <= 262144, `serialized ${serialized} exceeds MAX_INLINE_BYTES`);
    assert.equal(sc.result.state, "succeeded");
    assert.equal(sc.result.result.truncated, true);
    assert.equal(sc.result.result.job_id, jobId);
    assert.ok(Array.isArray(sc.result.result.artifact_ids));
  } finally {
    await host.close();
    tmp.cleanup();
  }
});
