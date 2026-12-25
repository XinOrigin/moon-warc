import assert from "node:assert/strict";
import { existsSync, mkdirSync, writeFileSync } from "node:fs";
import path from "node:path";
import { test } from "node:test";
import { loadConfig } from "../dist/config.js";
import { Logger } from "../dist/log.js";
import { ArtifactServiceImpl } from "../dist/services/artifacts.js";
import { tmpDirFor } from "../dist/services/helpers.js";
import { JobServiceImpl } from "../dist/services/jobs.js";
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
