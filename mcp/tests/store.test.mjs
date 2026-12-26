import assert from "node:assert/strict";
import { chmodSync, existsSync, readFileSync, writeFileSync } from "node:fs";
import path from "node:path";
import { DatabaseSync } from "node:sqlite";
import { test } from "node:test";
import { loadConfig } from "../dist/config.js";
import { Logger } from "../dist/log.js";
import { ArtifactServiceImpl } from "../dist/services/artifacts.js";
import { JobServiceImpl } from "../dist/services/jobs.js";
import { SqliteMetadataStore } from "../dist/store/sqlite.js";
import { connectSdkHost, makeTempDir, registerArchive, SAMPLE_WACZ } from "./helpers.mjs";

const EXPECTED_TABLES = [
  "agents",
  "archives",
  "artifacts",
  "audit_events",
  "blobs",
  "idempotency_keys",
  "job_attempts",
  "jobs",
  "schema_migrations",
  "snapshots",
  "tenants",
  "tokens",
];

function makeJobRow(overrides = {}) {
  const now = "2026-01-01T00:00:00.000Z";
  return {
    job_id: "job_00000000000000000000000001",
    tenant_id: "local",
    agent_id: "local",
    tool_name: "extract_content",
    archive_id: null,
    state: "queued",
    attempt: 0,
    max_attempts: 3,
    priority: 0,
    progress_json: JSON.stringify({ phase: "queued", done: 0, total: null, unit: "records", pct: null }),
    request_json: "{}",
    request_hash: "sha256:" + "0".repeat(64),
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

test("SQLite migrations create the full metadata schema with WAL and foreign keys", async () => {
  const host = await connectSdkHost();
  try {
    await registerArchive(host, SAMPLE_WACZ);
    const db = new DatabaseSync(path.join(host.home, "metadata.sqlite3"));
    try {
      const tables = db
        .prepare("SELECT name FROM sqlite_master WHERE type = 'table' ORDER BY name")
        .all()
        .map((row) => row.name);
      for (const table of EXPECTED_TABLES) {
        assert.ok(tables.includes(table), `missing table ${table}`);
      }
      const journal = db.prepare("PRAGMA journal_mode").get();
      assert.equal(String(journal.journal_mode).toLowerCase(), "wal");
      const migrations = db.prepare("SELECT version FROM schema_migrations ORDER BY version").all();
      assert.deepEqual(migrations.map((row) => row.version), [1]);
      const fk = db.prepare("PRAGMA foreign_keys").get();
      assert.equal(fk.foreign_keys, 1);
    } finally {
      db.close();
    }
  } finally {
    await host.close();
  }
});

test("expired idempotency keys are ignored and replaced", async () => {
  const host = await connectSdkHost();
  try {
    const db = new DatabaseSync(path.join(host.home, "metadata.sqlite3"));
    try {
      db.prepare(
        `INSERT INTO idempotency_keys (tenant_id, agent_id, tool_name, idempotency_key, request_hash, job_id, response_json, created_at, expires_at)
         VALUES ('local', 'local', 'register_archive', ?, 'sha256:deadbeef', NULL, NULL, '2020-01-01T00:00:00.000Z', '2020-01-02T00:00:00.000Z')`,
      ).run("expired-key-00000001");
    } finally {
      db.close();
    }
    const res = await host.call("register_archive", {
      source: { kind: "path", path: SAMPLE_WACZ },
      idempotency_key: "expired-key-00000001",
    });
    assert.equal(res.isError, false);
    assert.equal(res.structuredContent.provenance.idempotency_replayed, undefined);
    const check = new DatabaseSync(path.join(host.home, "metadata.sqlite3"));
    try {
      const row = check.prepare("SELECT * FROM idempotency_keys WHERE idempotency_key = ?").get("expired-key-00000001");
      assert.notEqual(row.request_hash, "sha256:deadbeef");
      assert.ok(row.expires_at > new Date().toISOString());
    } finally {
      check.close();
    }
  } finally {
    await host.close();
  }
});

test("audit events record successes and failures without secrets or archive content", async () => {
  const host = await connectSdkHost();
  try {
    await host.call("register_archive", { source: { kind: "path", path: path.join(host.home, "missing.warc") } });
    await registerArchive(host, SAMPLE_WACZ);
    const db = new DatabaseSync(path.join(host.home, "metadata.sqlite3"));
    try {
      const rows = db.prepare("SELECT * FROM audit_events WHERE action = 'register_archive' ORDER BY created_at ASC").all();
      assert.equal(rows.length, 2);
      const failure = rows.find((row) => row.outcome === "error");
      assert.ok(failure);
      assert.equal(failure.error_code, "E_PATH_NOT_FOUND");
      assert.equal(failure.tool_name, "register_archive");
      const success = rows.find((row) => row.outcome === "success");
      assert.ok(success);
      assert.match(success.target_id, /^arc_[0-9A-HJKMNP-TV-Z]{26}$/);
      for (const row of rows) {
        assert.ok((row.detail_json ?? "").length <= 4096);
        assert.ok(!(row.detail_json ?? "").includes("not an archive"));
      }
    } finally {
      db.close();
    }
  } finally {
    await host.close();
  }
});

test("ArtifactService enforces atomic writes, integrity verification, retention, and GC", async () => {
  const tmp = makeTempDir("moon-warc-artifacts-");
  try {
    const config = loadConfig({ MOON_WARC_HOME: tmp.dir, MOON_WARC_MCP_LOG_LEVEL: "silent" });
    const logger = new Logger("silent");
    const store = await SqliteMetadataStore.open(path.join(tmp.dir, "metadata.sqlite3"));
    let now = new Date("2026-01-01T00:00:00.000Z");
    const clock = () => now;
    const artifacts = new ArtifactServiceImpl(store, config, clock, logger);
    const ctx = {
      tenant_id: "local",
      agent_id: "local",
      scopes: ["read", "write", "run", "cancel"],
      request_id: "req_00000000000000000000000000",
      transport: "stdio",
    };
    store.ensureAgent("local", "local", now.toISOString());
    const tmpDir = path.join(tmp.dir, "tenants", "local", "tmp", "req_test");
    const source = path.join(tmpDir, "report.json");
    const { mkdirSync } = await import("node:fs");
    mkdirSync(tmpDir, { recursive: true });
    writeFileSync(source, JSON.stringify({ valid: true }));
    const provenance = {
      schema: "moon-warc.provenance/1",
      tool: "validate_archive",
      tool_version: "0.9.0",
      contract_version: "moon-warc.mcp/1",
      engine_version: "0.9.0",
      moon_warc_version: "0.9.0",
      adapter: "cli",
      request_id: "req_00000000000000000000000000",
      tenant_id: "local",
      agent_id: "local",
      inputs_hash: "sha256:" + "0".repeat(64),
      generated_at: now.toISOString(),
      content_trust: "untrusted",
    };
    const ephemeral = await artifacts.put(
      {
        tenant_id: "local",
        agent_id: "local",
        kind: "validation_report",
        media_type: "application/json",
        encoding: "identity",
        filename: "report.json",
        source_path: source,
        retention_class: "ephemeral",
        visibility: "private",
        provenance,
      },
      ctx,
    );
    assert.equal(ephemeral.expires_at, "2026-01-02T00:00:00.000Z");
    assert.equal(ephemeral.partial, false);
    const filePath = path.join(tmp.dir, ephemeral.storage_key);
    assert.ok(existsSync(filePath));
    assert.equal(readFileSync(filePath, "utf8"), JSON.stringify({ valid: true }));
    assert.ok(existsSync(path.join(path.dirname(filePath), "provenance.json")));

    const read = await artifacts.readText({ artifact_id: ephemeral.artifact_id }, ctx);
    assert.equal(read.text, JSON.stringify({ valid: true }));
    assert.equal(read.truncated, false);
    const verified = await artifacts.verify({ artifact_id: ephemeral.artifact_id }, ctx);
    assert.equal(verified.ok, true);

    writeFileSync(filePath, JSON.stringify({ valid: false }));
    await assert.rejects(
      () => artifacts.readText({ artifact_id: ephemeral.artifact_id }, ctx),
      (err) => err.code === "E_ARTIFACT_CORRUPT",
    );
    const tampered = await artifacts.verify({ artifact_id: ephemeral.artifact_id }, ctx);
    assert.equal(tampered.ok, false);

    const standard = await artifacts.put(
      {
        tenant_id: "local",
        agent_id: "local",
        kind: "validation_report",
        media_type: "application/json",
        encoding: "identity",
        filename: "report.json",
        source_path: source,
        retention_class: "standard",
        visibility: "private",
        provenance,
      },
      ctx,
    );
    assert.equal(standard.expires_at, "2026-01-31T00:00:00.000Z");
    const pinned = await artifacts.put(
      {
        tenant_id: "local",
        agent_id: "local",
        kind: "validation_report",
        media_type: "application/json",
        encoding: "identity",
        filename: "report.json",
        source_path: source,
        retention_class: "pinned",
        visibility: "private",
        provenance,
      },
      ctx,
    );
    assert.equal(pinned.expires_at, null);

    now = new Date("2026-01-02T00:00:01.000Z");
    await assert.rejects(
      () => artifacts.stat({ artifact_id: ephemeral.artifact_id }, ctx),
      (err) => err.code === "E_ARTIFACT_EXPIRED",
    );
    const gc = await artifacts.gc({ now: now.toISOString() }, { ...ctx, scopes: ["admin"] });
    assert.equal(gc.expired, 1);
    assert.equal(gc.deleted, 1);
    assert.equal(existsSync(filePath), false);
    const stillThere = await artifacts.stat({ artifact_id: standard.artifact_id }, ctx);
    assert.equal(stillThere.artifact_id, standard.artifact_id);
    store.close();
  } finally {
    tmp.cleanup();
  }
});

test("JobService supports queued cancel idempotency, resume, and terminal guards", async () => {
  const tmp = makeTempDir("moon-warc-jobs-");
  try {
    const config = loadConfig({ MOON_WARC_HOME: tmp.dir, MOON_WARC_MCP_LOG_LEVEL: "silent" });
    const logger = new Logger("silent");
    const store = await SqliteMetadataStore.open(path.join(tmp.dir, "metadata.sqlite3"));
    const now = new Date("2026-01-01T00:00:00.000Z");
    const jobs = new JobServiceImpl(store, config, () => now, logger);
    const ctx = {
      tenant_id: "local",
      agent_id: "local",
      scopes: ["read", "write", "run", "cancel"],
      request_id: "req_00000000000000000000000000",
      transport: "stdio",
    };
    store.ensureAgent("local", "local", now.toISOString());
    const submitted = await jobs.submit(
      { tool_name: "validate_archive", request: { archive_id: "x" }, request_hash: "sha256:abc" },
      ctx,
    );
    const job = submitted.job;
    assert.equal(submitted.created, true);
    assert.equal(job.state, "queued");
    const cancelled = await jobs.cancel({ job_id: job.job_id }, ctx);
    assert.equal(cancelled.state, "cancelled");
    assert.equal(cancelled.already_terminal, false);
    const again = await jobs.cancel({ job_id: job.job_id }, ctx);
    assert.equal(again.state, "cancelled");
    assert.equal(again.already_terminal, true);
    const resumed = await jobs.resume({ job_id: job.job_id }, ctx);
    assert.equal(resumed.state, "queued");
    assert.equal(resumed.resumable, false);

    const { attempt } = jobs.startSync(job.job_id, ctx);
    assert.equal(attempt, 1);
    jobs.completeSync(job.job_id, attempt, { valid: true }, ctx);
    const status = await jobs.get({ job_id: job.job_id }, ctx);
    assert.equal(status.state, "succeeded");
    assert.deepEqual(status.result, { valid: true });
    assert.equal(status.resumable, false);
    await assert.rejects(
      () => jobs.cancel({ job_id: job.job_id }, ctx),
      (err) => err.code === "E_JOB_NOT_CANCELLABLE",
    );
    store.close();
  } finally {
    tmp.cleanup();
  }
});

test("claimJob enforces per-agent and per-tenant running caps and priority order", async () => {
  const store = await SqliteMetadataStore.open(":memory:");
  try {
    const now = "2026-01-01T00:00:00.000Z";
    const lease = "2026-01-01T00:01:30.000Z";
    store.ensureAgent("local", "agent-a", now);
    store.ensureAgent("local", "agent-b", now);
    store.insertJob(
      makeJobRow({
        job_id: "job_00000000000000000000000001",
        agent_id: "agent-a",
        created_at: "2026-01-01T00:00:01.000Z",
      }),
    );
    store.insertJob(
      makeJobRow({
        job_id: "job_00000000000000000000000002",
        agent_id: "agent-a",
        created_at: "2026-01-01T00:00:02.000Z",
      }),
    );
    store.insertJob(
      makeJobRow({
        job_id: "job_00000000000000000000000003",
        agent_id: "agent-a",
        created_at: "2026-01-01T00:00:03.000Z",
      }),
    );
    store.insertJob(
      makeJobRow({
        job_id: "job_00000000000000000000000004",
        agent_id: "agent-b",
        created_at: "2026-01-01T00:00:04.000Z",
      }),
    );
    store.insertJob(
      makeJobRow({
        job_id: "job_00000000000000000000000005",
        agent_id: "agent-b",
        created_at: "2026-01-01T00:00:05.000Z",
      }),
    );
    store.insertJob(
      makeJobRow({
        job_id: "job_00000000000000000000000006",
        agent_id: "agent-b",
        created_at: "2026-01-01T00:00:06.000Z",
      }),
    );
    store.insertJob(
      makeJobRow({
        job_id: "job_00000000000000000000000007",
        agent_id: "agent-b",
        priority: 10,
        created_at: "2026-01-01T00:00:07.000Z",
      }),
    );

    const claimed = [];
    for (let i = 0; i < 4; i += 1) {
      const job = store.claimJob("w1", now, lease, 2, 4, ["extract_content"]);
      assert.ok(job);
      claimed.push(job.job_id);
    }
    assert.deepEqual(claimed, [
      "job_00000000000000000000000007",
      "job_00000000000000000000000001",
      "job_00000000000000000000000002",
      "job_00000000000000000000000004",
    ]);
    assert.equal(store.claimJob("w1", now, lease, 2, 4, ["extract_content"]), null);
    assert.equal(store.listJobsByStates(["running"]).length, 4);
    assert.equal(store.countActiveJobs("local"), 7);
    assert.equal(store.countActiveJobs("local", "agent-a"), 3);
    assert.equal(store.countActiveJobs("local", "agent-b"), 4);

    assert.equal(store.completeJobLease(claimed[1], "w1", "{}", "{}", now), true);
    const next = store.claimJob("w1", now, lease, 2, 4, ["extract_content"]);
    assert.ok(next);
    assert.equal(next.job_id, "job_00000000000000000000000003");
    assert.equal(next.attempt, 1);
    assert.equal(store.claimJob("w1", now, lease, 2, 4, ["extract_content"]), null);
  } finally {
    store.close();
  }
});

test("lease-checked job updates reject stale workers and terminal jobs", async () => {
  const store = await SqliteMetadataStore.open(":memory:");
  try {
    const now = "2026-01-01T00:00:00.000Z";
    const lease = "2026-01-01T00:01:30.000Z";
    store.ensureAgent("local", "local", now);
    store.insertJob(makeJobRow({ job_id: "job_00000000000000000000000001" }));
    store.insertJob(makeJobRow({ job_id: "job_00000000000000000000000002" }));
    const first = store.claimJob("w1", now, lease, 2, 4, ["extract_content"]);
    const second = store.claimJob("w1", now, lease, 2, 4, ["extract_content"]);
    assert.ok(first);
    assert.ok(second);

    assert.equal(store.heartbeatJob(first.job_id, "w2", now, lease), false);
    assert.equal(store.updateJobProgressLease(first.job_id, "w2", "{}", now), false);
    assert.equal(store.updateJobCheckpointLease(first.job_id, "w2", "{}", now), false);
    assert.equal(store.completeJobLease(first.job_id, "w2", "{}", "{}", now), false);
    assert.equal(store.failJobLease(first.job_id, "w2", "{}", now), false);
    assert.equal(store.cancelJobLease(first.job_id, "w2", now), false);

    assert.equal(store.heartbeatJob(first.job_id, "w1", now, lease), true);
    assert.equal(store.updateJobProgressLease(first.job_id, "w1", "{}", now), true);
    assert.equal(store.updateJobCheckpointLease(first.job_id, "w1", "{}", now), true);
    assert.equal(store.completeJobLease(first.job_id, "w1", "{}", "{}", now), true);
    assert.equal(store.failJobLease(first.job_id, "w1", "{}", now), false);
    assert.equal(store.cancelJobLease(first.job_id, "w1", now), false);
    assert.equal(store.getJob(first.job_id).state, "succeeded");

    assert.equal(store.cancelJobLease(second.job_id, "w1", now), false);
    assert.equal(
      store.updateJobIfState(second.job_id, ["running"], { state: "cancelling", cancel_requested_at: now }),
      true,
    );
    assert.equal(store.cancelJobLease(second.job_id, "w2", now), false);
    assert.equal(store.cancelJobLease(second.job_id, "w1", now), true);
    assert.equal(store.getJob(second.job_id).state, "cancelled");
    assert.equal(store.failJobLease(second.job_id, "w1", "{}", now), false);
    assert.equal(store.listJobAttempts(second.job_id)[0].state, "cancelled");
  } finally {
    store.close();
  }
});
