import assert from "node:assert/strict";
import { chmodSync, existsSync, mkdirSync, readFileSync, readdirSync, unlinkSync, writeFileSync } from "node:fs";
import path from "node:path";
import { DatabaseSync } from "node:sqlite";
import { test } from "node:test";
import { loadConfig } from "../dist/config.js";
import { Logger } from "../dist/log.js";
import { ArtifactServiceImpl } from "../dist/services/artifacts.js";
import { JobServiceImpl } from "../dist/services/jobs.js";
import { SqliteMetadataStore } from "../dist/store/sqlite.js";
import { connectSdkHost, makeTempDir, registerArchive, SAMPLE_WACZ } from "./helpers.mjs";

const ARTIFACT_REQ_ID = "req_00000000000000000000000000";

function artifactCtx(overrides = {}) {
  return {
    tenant_id: "local",
    agent_id: "local",
    scopes: ["read", "write", "run", "cancel"],
    request_id: ARTIFACT_REQ_ID,
    transport: "stdio",
    ...overrides,
  };
}

function artifactProvenance(overrides = {}) {
  return {
    schema: "moon-warc.provenance/1",
    tool: "validate_archive",
    tool_version: "0.9.0",
    contract_version: "moon-warc.mcp/1",
    engine_version: "0.9.0",
    moon_warc_version: "0.9.0",
    adapter: "cli",
    request_id: ARTIFACT_REQ_ID,
    tenant_id: "local",
    agent_id: "local",
    inputs_hash: `sha256:${"0".repeat(64)}`,
    generated_at: "2026-01-01T00:00:00.000Z",
    content_trust: "untrusted",
    ...overrides,
  };
}

function listFilesRecursive(dir) {
  if (!existsSync(dir)) {
    return [];
  }
  const files = [];
  for (const entry of readdirSync(dir, { withFileTypes: true })) {
    const full = path.join(dir, entry.name);
    if (entry.isDirectory()) {
      files.push(...listFilesRecursive(full));
    } else {
      files.push(full);
    }
  }
  return files;
}

async function createArtifactHarness(options = {}) {
  const tmp = makeTempDir("moon-warc-artifacts-");
  const baseConfig = loadConfig({ MOON_WARC_HOME: tmp.dir, MOON_WARC_MCP_LOG_LEVEL: "silent", ...(options.env ?? {}) });
  const config = { ...baseConfig, ...(options.config ?? {}) };
  const logsDir = options.captureLogs ? path.join(tmp.dir, "logs") : null;
  const logger = new Logger(options.captureLogs ? "warn" : "silent", logsDir ? { logsDir } : {});
  const store = await SqliteMetadataStore.open(path.join(tmp.dir, "metadata.sqlite3"));
  let now = new Date(options.now ?? "2026-01-01T00:00:00.000Z");
  const artifacts = new ArtifactServiceImpl(store, config, () => now, logger);
  store.ensureAgent("local", "local", now.toISOString(), {
    tenantQuotaBytes: config.tenantQuotaBytes,
    agentQuotaBytes: config.agentQuotaBytes,
  });
  const sourceDir = path.join(tmp.dir, "tenants", "local", "tmp", "req_test");
  mkdirSync(sourceDir, { recursive: true, mode: 0o700 });
  let sourceCounter = 0;
  const writeSource = (content, name = `source-${sourceCounter++}.bin`) => {
    const file = path.join(sourceDir, name);
    writeFileSync(file, content);
    return file;
  };
  const put = (overrides = {}) => {
    const { content, ctx: putCtx, ...input } = overrides;
    const filename = input.filename ?? "report.json";
    const sourcePath = input.source_path ?? writeSource(content ?? JSON.stringify({ valid: true }));
    return artifacts.put(
      {
        tenant_id: "local",
        agent_id: "local",
        kind: "validation_report",
        media_type: "application/json",
        encoding: "identity",
        filename,
        source_path: sourcePath,
        retention_class: "standard",
        visibility: "private",
        provenance: artifactProvenance(),
        ...input,
      },
      putCtx ?? artifactCtx(),
    );
  };
  const logEntries = () => {
    if (!logsDir || !existsSync(logsDir)) {
      return [];
    }
    const entries = [];
    for (const name of readdirSync(logsDir)) {
      if (!name.endsWith(".jsonl")) {
        continue;
      }
      for (const line of readFileSync(path.join(logsDir, name), "utf8").split("\n")) {
        if (line.trim().length > 0) {
          entries.push(JSON.parse(line));
        }
      }
    }
    return entries;
  };
  return {
    tmp,
    config,
    logsDir,
    logger,
    store,
    artifacts,
    sourceDir,
    writeSource,
    put,
    logEntries,
    listFiles: listFilesRecursive,
    ctx: artifactCtx(),
    now: () => now,
    setNow(iso) {
      now = new Date(iso);
    },
    async close() {
      store.close();
      tmp.cleanup();
    },
  };
}

function seedArchiveAndJob(homeDir, now) {
  const db = new DatabaseSync(path.join(homeDir, "metadata.sqlite3"));
  try {
    const insertArchive = db.prepare(
      `INSERT INTO archives (archive_id, tenant_id, owner_agent_id, visibility, sha256, size_bytes, format, source_kind, source_json, title, metadata_json, created_at)
       VALUES (?, 'local', 'local', 'private', ?, 1, 'warc', 'path', '{}', NULL, '{}', ?)`,
    );
    insertArchive.run("arc_00000000000000000000000001", `sha256:${"1".repeat(64)}`, now);
    insertArchive.run("arc_00000000000000000000000002", `sha256:${"2".repeat(64)}`, now);
    const insertJob = db.prepare(
      `INSERT INTO jobs (job_id, tenant_id, agent_id, tool_name, archive_id, state, request_json, request_hash, created_at, updated_at)
       VALUES (?, 'local', 'local', 'validate_archive', NULL, 'queued', '{}', ?, ?, ?)`,
    );
    insertJob.run("job_00000000000000000000000001", `sha256:${"3".repeat(64)}`, now, now);
    insertJob.run("job_00000000000000000000000002", `sha256:${"4".repeat(64)}`, now, now);
  } finally {
    db.close();
  }
}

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

test("ArtifactService validates provenance sidecars and detects tampered or missing files", async () => {
  const h = await createArtifactHarness({ captureLogs: true });
  try {
    const artifact = await h.put({ content: "original-bytes\n" });
    const filePath = path.join(h.config.homeDir, artifact.storage_key);
    const sidecarPath = path.join(path.dirname(filePath), "provenance.json");
    assert.equal((await h.artifacts.verify({ artifact_id: artifact.artifact_id }, h.ctx)).ok, true);
    assert.equal(
      (await h.artifacts.open({ artifact_id: artifact.artifact_id }, h.ctx)).data.toString("utf8"),
      "original-bytes\n",
    );

    unlinkSync(sidecarPath);
    assert.equal((await h.artifacts.verify({ artifact_id: artifact.artifact_id }, h.ctx)).ok, false);
    const fallbackRead = await h.artifacts.readText({ artifact_id: artifact.artifact_id }, h.ctx);
    assert.equal(fallbackRead.text, "original-bytes\n");
    assert.equal(fallbackRead.artifact.provenance.tool, "validate_archive");
    const resolved = await h.artifacts.resolveFile({ artifact_id: artifact.artifact_id }, h.ctx);
    assert.equal(resolved.path, filePath);
    const missingWarnings = h
      .logEntries()
      .filter((entry) => entry.message.includes("sidecar missing or invalid"));
    assert.ok(missingWarnings.length >= 2);
    assert.ok(
      missingWarnings.every(
        (entry) => entry.fields.reason === "missing" && entry.fields.artifact_id === artifact.artifact_id,
      ),
    );

    writeFileSync(sidecarPath, "{not-json");
    assert.equal((await h.artifacts.verify({ artifact_id: artifact.artifact_id }, h.ctx)).ok, false);
    assert.equal(
      (await h.artifacts.open({ artifact_id: artifact.artifact_id }, h.ctx)).data.toString("utf8"),
      "original-bytes\n",
    );
    writeFileSync(sidecarPath, "[]");
    assert.equal((await h.artifacts.verify({ artifact_id: artifact.artifact_id }, h.ctx)).ok, false);
    writeFileSync(sidecarPath, JSON.stringify({ schema: "moon-warc.provenance/1" }));
    assert.equal((await h.artifacts.verify({ artifact_id: artifact.artifact_id }, h.ctx)).ok, false);
    writeFileSync(sidecarPath, JSON.stringify(artifactProvenance({ tool: "tampered_tool" })));
    assert.equal((await h.artifacts.verify({ artifact_id: artifact.artifact_id }, h.ctx)).ok, false);
    const invalidWarnings = h
      .logEntries()
      .filter((entry) => entry.message.includes("sidecar missing or invalid") && entry.fields.reason === "invalid");
    assert.ok(invalidWarnings.length >= 1);

    writeFileSync(sidecarPath, JSON.stringify(artifactProvenance(), null, 2));
    assert.equal((await h.artifacts.verify({ artifact_id: artifact.artifact_id }, h.ctx)).ok, true);

    writeFileSync(filePath, "tampered-bytes\n");
    for (const call of [
      () => h.artifacts.open({ artifact_id: artifact.artifact_id }, h.ctx),
      () => h.artifacts.readText({ artifact_id: artifact.artifact_id }, h.ctx),
      () => h.artifacts.resolveFile({ artifact_id: artifact.artifact_id }, h.ctx),
    ]) {
      await assert.rejects(call, (err) => {
        assert.equal(err.code, "E_ARTIFACT_CORRUPT");
        assert.equal(err.details.artifact_id, artifact.artifact_id);
        assert.equal(err.details.expected_sha256, artifact.sha256);
        assert.match(err.details.actual_sha256, /^sha256:[0-9a-f]{64}$/);
        assert.notEqual(err.details.actual_sha256, artifact.sha256);
        return true;
      });
    }
    const tampered = await h.artifacts.verify({ artifact_id: artifact.artifact_id }, h.ctx);
    assert.equal(tampered.ok, false);
    assert.equal(tampered.expected_sha256, artifact.sha256);
    assert.notEqual(tampered.actual_sha256, artifact.sha256);

    unlinkSync(filePath);
    await assert.rejects(
      () => h.artifacts.open({ artifact_id: artifact.artifact_id }, h.ctx),
      (err) => err.code === "E_ARTIFACT_CORRUPT" && err.details.actual_sha256 === "sha256:missing",
    );
    await assert.rejects(
      () => h.artifacts.resolveFile({ artifact_id: artifact.artifact_id }, h.ctx),
      (err) => err.code === "E_ARTIFACT_CORRUPT" && err.details.actual_sha256 === "sha256:missing",
    );
    const missing = await h.artifacts.verify({ artifact_id: artifact.artifact_id }, h.ctx);
    assert.equal(missing.ok, false);
    assert.equal(missing.actual_sha256, "sha256:missing");
  } finally {
    await h.close();
  }
});

test("ArtifactService enforces retention expiry on reads, list filtering, and GC", async () => {
  const h = await createArtifactHarness();
  try {
    const ephemeral = await h.put({ filename: "ephemeral.json", retention_class: "ephemeral", content: "e" });
    const standard = await h.put({ filename: "standard.json", retention_class: "standard", content: "s" });
    const pinned = await h.put({ filename: "pinned.json", retention_class: "pinned", content: "p" });
    assert.equal(ephemeral.expires_at, "2026-01-02T00:00:00.000Z");
    assert.equal(standard.expires_at, "2026-01-31T00:00:00.000Z");
    assert.equal(pinned.expires_at, null);
    assert.equal(ephemeral.retention_class, "ephemeral");
    assert.equal(standard.retention_class, "standard");
    assert.equal(pinned.retention_class, "pinned");

    const all = await h.artifacts.list({}, h.ctx);
    assert.deepEqual(
      all.items.map((item) => item.artifact_id),
      [ephemeral.artifact_id, standard.artifact_id, pinned.artifact_id],
    );

    h.setNow("2026-01-02T00:00:00.000Z");
    for (const call of [
      () => h.artifacts.stat({ artifact_id: ephemeral.artifact_id }, h.ctx),
      () => h.artifacts.open({ artifact_id: ephemeral.artifact_id }, h.ctx),
      () => h.artifacts.readText({ artifact_id: ephemeral.artifact_id }, h.ctx),
      () => h.artifacts.resolveFile({ artifact_id: ephemeral.artifact_id }, h.ctx),
      () => h.artifacts.verify({ artifact_id: ephemeral.artifact_id }, h.ctx),
    ]) {
      await assert.rejects(call, (err) => {
        assert.equal(err.code, "E_ARTIFACT_EXPIRED");
        assert.equal(err.details.artifact_id, ephemeral.artifact_id);
        assert.equal(err.details.expired_at, "2026-01-02T00:00:00.000Z");
        return true;
      });
    }
    const afterEphemeral = await h.artifacts.list({}, h.ctx);
    assert.deepEqual(
      afterEphemeral.items.map((item) => item.artifact_id),
      [standard.artifact_id, pinned.artifact_id],
    );
    assert.equal((await h.artifacts.stat({ artifact_id: standard.artifact_id }, h.ctx)).artifact_id, standard.artifact_id);
    assert.equal((await h.artifacts.stat({ artifact_id: pinned.artifact_id }, h.ctx)).artifact_id, pinned.artifact_id);

    const ephemeralPath = path.join(h.config.homeDir, ephemeral.storage_key);
    const dryRun = await h.artifacts.gc(
      { now: "2026-01-02T00:00:00.000Z", dry_run: true },
      artifactCtx({ scopes: ["admin"] }),
    );
    assert.equal(dryRun.expired, 1);
    assert.equal(dryRun.deleted, 0);
    assert.equal(existsSync(ephemeralPath), true);

    h.setNow("2026-01-31T00:00:00.000Z");
    await assert.rejects(
      () => h.artifacts.stat({ artifact_id: standard.artifact_id }, h.ctx),
      (err) => err.code === "E_ARTIFACT_EXPIRED" && err.details.expired_at === "2026-01-31T00:00:00.000Z",
    );
    const afterStandard = await h.artifacts.list({}, h.ctx);
    assert.deepEqual(
      afterStandard.items.map((item) => item.artifact_id),
      [pinned.artifact_id],
    );
    assert.equal((await h.artifacts.readText({ artifact_id: pinned.artifact_id }, h.ctx)).text, "p");

    const gc = await h.artifacts.gc({ now: "2026-01-31T00:00:00.000Z" }, artifactCtx({ scopes: ["admin"] }));
    assert.equal(gc.expired, 2);
    assert.equal(existsSync(ephemeralPath), false);
    assert.equal(existsSync(path.join(h.config.homeDir, standard.storage_key)), false);
    assert.equal(existsSync(path.join(h.config.homeDir, pinned.storage_key)), true);
    assert.equal((await h.artifacts.stat({ artifact_id: pinned.artifact_id }, h.ctx)).artifact_id, pinned.artifact_id);
  } finally {
    await h.close();
  }
});

test("ArtifactService delete is idempotent, owner-scoped, and removes files", async () => {
  const h = await createArtifactHarness();
  try {
    const artifact = await h.put({ content: "delete-me" });
    const filePath = path.join(h.config.homeDir, artifact.storage_key);
    const sidecarPath = path.join(path.dirname(filePath), "provenance.json");

    await assert.rejects(
      () => h.artifacts.delete({ artifact_id: artifact.artifact_id }, artifactCtx({ agent_id: "other" })),
      (err) => err.code === "E_FORBIDDEN" && err.details.reason === "artifact_owner",
    );
    await assert.rejects(
      () => h.artifacts.delete({ artifact_id: artifact.artifact_id }, artifactCtx({ scopes: ["read"] })),
      (err) => err.code === "E_FORBIDDEN" && err.details.required_scope === "write",
    );

    const first = await h.artifacts.delete({ artifact_id: artifact.artifact_id }, h.ctx);
    assert.equal(first.artifact_id, artifact.artifact_id);
    assert.equal(first.deleted_at, "2026-01-01T00:00:00.000Z");
    assert.equal(existsSync(filePath), false);
    assert.equal(existsSync(sidecarPath), false);
    for (const call of [
      () => h.artifacts.stat({ artifact_id: artifact.artifact_id }, h.ctx),
      () => h.artifacts.open({ artifact_id: artifact.artifact_id }, h.ctx),
      () => h.artifacts.readText({ artifact_id: artifact.artifact_id }, h.ctx),
    ]) {
      await assert.rejects(
        call,
        (err) =>
          err.code === "E_ARTIFACT_EXPIRED" &&
          err.details.artifact_id === artifact.artifact_id &&
          err.details.expired_at === first.deleted_at,
      );
    }
    assert.equal((await h.artifacts.list({}, h.ctx)).items.length, 0);

    h.setNow("2026-01-05T00:00:00.000Z");
    const second = await h.artifacts.delete({ artifact_id: artifact.artifact_id }, h.ctx);
    assert.deepEqual(second, first);
    const db = new DatabaseSync(path.join(h.config.homeDir, "metadata.sqlite3"));
    try {
      const audits = db
        .prepare("SELECT * FROM audit_events WHERE action = 'delete_artifact' AND target_id = ?")
        .all(artifact.artifact_id);
      assert.equal(audits.length, 1);
      const row = db.prepare("SELECT deleted_at FROM artifacts WHERE artifact_id = ?").get(artifact.artifact_id);
      assert.equal(row.deleted_at, first.deleted_at);
    } finally {
      db.close();
    }

    h.store.ensureAgent("local", "other", h.now().toISOString(), {
      tenantQuotaBytes: h.config.tenantQuotaBytes,
      agentQuotaBytes: h.config.agentQuotaBytes,
    });
    const other = await h.put({
      filename: "other.json",
      agent_id: "other",
      ctx: artifactCtx({ agent_id: "other" }),
      content: "other-agent",
    });
    await assert.rejects(
      () => h.artifacts.delete({ artifact_id: other.artifact_id }, h.ctx),
      (err) => err.code === "E_FORBIDDEN",
    );
    const adminDelete = await h.artifacts.delete({ artifact_id: other.artifact_id }, artifactCtx({ scopes: ["admin"] }));
    assert.equal(adminDelete.artifact_id, other.artifact_id);
    await assert.rejects(
      () => h.artifacts.delete({ artifact_id: "art_00000000000000000000000000" }, h.ctx),
      (err) => err.code === "E_NOT_FOUND",
    );
    await assert.rejects(
      () =>
        h.artifacts.delete(
          { artifact_id: other.artifact_id },
          artifactCtx({ tenant_id: "other-tenant", scopes: ["admin"] }),
        ),
      (err) => err.code === "E_NOT_FOUND",
    );
  } finally {
    await h.close();
  }
});

test("ArtifactService list paginates with keyset cursors bound to query filters", async () => {
  const h = await createArtifactHarness();
  try {
    seedArchiveAndJob(h.config.homeDir, "2026-01-01T00:00:00.000Z");
    const specs = [
      { kind: "validation_report", job_id: "job_00000000000000000000000001", archive_id: "arc_00000000000000000000000001" },
      { kind: "corpus_jsonl", job_id: "job_00000000000000000000000001", archive_id: "arc_00000000000000000000000001" },
      { kind: "validation_report", job_id: "job_00000000000000000000000001" },
      { kind: "corpus_jsonl", job_id: "job_00000000000000000000000002" },
      { kind: "validation_report" },
    ];
    const created = [];
    for (let index = 0; index < specs.length; index += 1) {
      h.setNow(new Date(Date.parse("2026-01-01T00:00:00.000Z") + index * 1000).toISOString());
      created.push(await h.put({ filename: `item-${index}.json`, content: `item-${index}`, ...specs[index] }));
    }

    const seen = [];
    let cursor;
    let pages = 0;
    for (;;) {
      const page = await h.artifacts.list({ limit: 2, ...(cursor ? { cursor } : {}) }, h.ctx);
      pages += 1;
      seen.push(...page.items.map((item) => item.artifact_id));
      assert.equal(page.total_estimate, page.items.length);
      if (!page.has_more) {
        assert.equal(page.next_cursor, null);
        break;
      }
      assert.ok(page.next_cursor);
      cursor = page.next_cursor;
    }
    assert.equal(pages, 3);
    assert.deepEqual(seen, created.map((item) => item.artifact_id));

    const kindPage = await h.artifacts.list({ kind: "validation_report", limit: 1 }, h.ctx);
    assert.equal(kindPage.has_more, true);
    const kindCursor = kindPage.next_cursor;
    for (const filters of [{ kind: "corpus_jsonl" }, {}, { kind: "validation_report", job_id: "job_00000000000000000000000001" }]) {
      await assert.rejects(
        () => h.artifacts.list({ ...filters, cursor: kindCursor }, h.ctx),
        (err) =>
          err.code === "E_INVALID_ARGUMENT" && err.details.field === "cursor" && err.details.reason === "query_mismatch",
      );
    }
    const jobPage = await h.artifacts.list({ job_id: "job_00000000000000000000000001", limit: 1 }, h.ctx);
    await assert.rejects(
      () => h.artifacts.list({ job_id: "job_00000000000000000000000002", cursor: jobPage.next_cursor }, h.ctx),
      (err) => err.code === "E_INVALID_ARGUMENT" && err.details.reason === "query_mismatch",
    );
    const archivePage = await h.artifacts.list({ archive_id: "arc_00000000000000000000000001", limit: 1 }, h.ctx);
    await assert.rejects(
      () => h.artifacts.list({ archive_id: "arc_00000000000000000000000002", cursor: archivePage.next_cursor }, h.ctx),
      (err) => err.code === "E_INVALID_ARGUMENT" && err.details.reason === "query_mismatch",
    );

    const badCursors = [
      "not-a-cursor",
      Buffer.from("{}", "utf8").toString("base64url"),
      Buffer.from(JSON.stringify({ v: 2, q: "x", k: ["a", "b"] }), "utf8").toString("base64url"),
      Buffer.from(JSON.stringify({ v: 1, q: "x", k: ["only-one"] }), "utf8").toString("base64url"),
    ];
    for (const bad of badCursors) {
      await assert.rejects(
        () => h.artifacts.list({ cursor: bad }, h.ctx),
        (err) => err.code === "E_INVALID_ARGUMENT" && err.details.field === "cursor",
      );
    }

    const byKind = await h.artifacts.list({ kind: "corpus_jsonl" }, h.ctx);
    assert.deepEqual(
      byKind.items.map((item) => item.artifact_id),
      [created[1].artifact_id, created[3].artifact_id],
    );
    const byJob = await h.artifacts.list({ job_id: "job_00000000000000000000000001" }, h.ctx);
    assert.deepEqual(
      byJob.items.map((item) => item.artifact_id),
      [created[0].artifact_id, created[1].artifact_id, created[2].artifact_id],
    );
    const byArchive = await h.artifacts.list({ archive_id: "arc_00000000000000000000000001" }, h.ctx);
    assert.deepEqual(
      byArchive.items.map((item) => item.artifact_id),
      [created[0].artifact_id, created[1].artifact_id],
    );

    h.store.ensureAgent("local", "other", h.now().toISOString(), {
      tenantQuotaBytes: h.config.tenantQuotaBytes,
      agentQuotaBytes: h.config.agentQuotaBytes,
    });
    const privateOther = await h.put({
      filename: "private.json",
      agent_id: "other",
      ctx: artifactCtx({ agent_id: "other" }),
      content: "private",
    });
    const tenantOther = await h.put({
      filename: "tenant.json",
      agent_id: "other",
      visibility: "tenant",
      ctx: artifactCtx({ agent_id: "other" }),
      content: "tenant",
    });
    const localList = await h.artifacts.list({}, h.ctx);
    assert.ok(!localList.items.some((item) => item.artifact_id === privateOther.artifact_id));
    assert.ok(localList.items.some((item) => item.artifact_id === tenantOther.artifact_id));
    const otherList = await h.artifacts.list({}, artifactCtx({ agent_id: "other" }));
    assert.ok(otherList.items.some((item) => item.artifact_id === privateOther.artifact_id));
    assert.ok(otherList.items.some((item) => item.artifact_id === tenantOther.artifact_id));
  } finally {
    await h.close();
  }
});

test("ArtifactService enforces tenant and agent quotas without leaving orphan files", async () => {
  const h = await createArtifactHarness({
    env: { MOON_WARC_AGENT_QUOTA_BYTES: "20", MOON_WARC_TENANT_QUOTA_BYTES: "100" },
  });
  try {
    const first = await h.put({ filename: "a.json", content: "0123456789abcdef\n" });
    assert.equal(first.size_bytes, 17);
    await assert.rejects(
      () => h.put({ filename: "b.json", content: "0123456789abcdef\n" }),
      (err) => {
        assert.equal(err.code, "E_LIMIT_EXCEEDED");
        assert.equal(err.details.limit, "AGENT_QUOTA_BYTES");
        assert.equal(err.details.quota, "agent");
        assert.equal(err.details.max, 20);
        assert.equal(err.details.actual, 34);
        return true;
      },
    );
    const firstPath = path.join(h.config.homeDir, first.storage_key);
    assert.deepEqual(
      h.listFiles(path.join(h.config.homeDir, "tenants", "local", "artifacts")).sort(),
      [firstPath, path.join(path.dirname(firstPath), "provenance.json")].sort(),
    );

    await h.artifacts.delete({ artifact_id: first.artifact_id }, h.ctx);
    const pinned = await h.put({ filename: "pinned.json", retention_class: "pinned", content: "0123456789abcdef\n" });
    assert.equal(pinned.expires_at, null);
    await assert.rejects(
      () => h.put({ filename: "c.json", content: "0123456789abcdef\n" }),
      (err) => err.code === "E_LIMIT_EXCEEDED" && err.details.limit === "AGENT_QUOTA_BYTES",
    );
  } finally {
    await h.close();
  }

  const tenantHarness = await createArtifactHarness({
    env: { MOON_WARC_TENANT_QUOTA_BYTES: "20", MOON_WARC_AGENT_QUOTA_BYTES: "100" },
  });
  try {
    await tenantHarness.put({ filename: "a.json", content: "0123456789abcdef\n" });
    await assert.rejects(
      () => tenantHarness.put({ filename: "b.json", content: "0123456789abcdef\n" }),
      (err) =>
        err.code === "E_LIMIT_EXCEEDED" &&
        err.details.limit === "TENANT_QUOTA_BYTES" &&
        err.details.quota === "tenant" &&
        err.details.max === 20 &&
        err.details.actual === 34,
    );
    assert.equal(
      tenantHarness.listFiles(path.join(tenantHarness.config.homeDir, "tenants", "local", "artifacts")).length,
      2,
    );
  } finally {
    await tenantHarness.close();
  }

  const sizeHarness = await createArtifactHarness({ config: { maxArtifactBytes: 8 } });
  try {
    await assert.rejects(
      () => sizeHarness.put({ filename: "big.json", content: "0123456789" }),
      (err) =>
        err.code === "E_LIMIT_EXCEEDED" &&
        err.details.limit === "MAX_ARTIFACT_BYTES" &&
        err.details.max === 8,
    );
    assert.deepEqual(
      sizeHarness.listFiles(path.join(sizeHarness.config.homeDir, "tenants", "local", "artifacts")),
      [],
    );
  } finally {
    await sizeHarness.close();
  }
});

test("ArtifactService handles concurrent puts atomically and enforces quota under races", async () => {
  const h = await createArtifactHarness();
  try {
    const results = await Promise.all(
      Array.from({ length: 6 }, (_, index) =>
        h.put({ filename: `concurrent-${index}.json`, content: `payload-${index}` }),
      ),
    );
    assert.equal(new Set(results.map((item) => item.artifact_id)).size, 6);
    for (let index = 0; index < results.length; index += 1) {
      const artifact = results[index];
      const filePath = path.join(h.config.homeDir, artifact.storage_key);
      assert.equal(readFileSync(filePath, "utf8"), `payload-${index}`);
      assert.equal(existsSync(path.join(path.dirname(filePath), "provenance.json")), true);
      assert.equal((await h.artifacts.verify({ artifact_id: artifact.artifact_id }, h.ctx)).ok, true);
    }
    const listed = await h.artifacts.list({ limit: 100 }, h.ctx);
    assert.equal(listed.items.length, 6);
  } finally {
    await h.close();
  }

  const limited = await createArtifactHarness({ env: { MOON_WARC_AGENT_QUOTA_BYTES: "20" } });
  try {
    const settled = await Promise.allSettled([
      limited.put({ filename: "race-a.json", content: "0123456789abcdef\n" }),
      limited.put({ filename: "race-b.json", content: "0123456789abcdef\n" }),
    ]);
    const fulfilled = settled.filter((entry) => entry.status === "fulfilled");
    const rejected = settled.filter((entry) => entry.status === "rejected");
    assert.equal(fulfilled.length, 1);
    assert.equal(rejected.length, 1);
    assert.equal(rejected[0].reason.code, "E_LIMIT_EXCEEDED");
    assert.equal(rejected[0].reason.details.limit, "AGENT_QUOTA_BYTES");
    const winner = fulfilled[0].value;
    const winnerPath = path.join(limited.config.homeDir, winner.storage_key);
    assert.deepEqual(
      limited.listFiles(path.join(limited.config.homeDir, "tenants", "local", "artifacts")).sort(),
      [winnerPath, path.join(path.dirname(winnerPath), "provenance.json")].sort(),
    );
    const listed = await limited.artifacts.list({}, limited.ctx);
    assert.deepEqual(
      listed.items.map((item) => item.artifact_id),
      [winner.artifact_id],
    );
    assert.equal((await limited.artifacts.verify({ artifact_id: winner.artifact_id }, limited.ctx)).ok, true);
  } finally {
    await limited.close();
  }
});

test("ArtifactService put rejects invalid filenames and non-temp sources", async () => {
  const h = await createArtifactHarness();
  try {
    for (const filename of [".hidden", "a/b.json", "..", "bad name.json", "x".repeat(129)]) {
      await assert.rejects(
        () => h.put({ filename, source_path: h.writeSource("x") }),
        (err) => err.code === "E_INVALID_ARGUMENT" && err.details.field === "filename",
      );
    }
    const outside = path.join(h.tmp.dir, "outside.json");
    writeFileSync(outside, "outside");
    await assert.rejects(
      () => h.put({ filename: "ok.json", source_path: outside }),
      (err) => err.code === "E_FORBIDDEN" && err.details.reason === "artifact_source_path",
    );
    await assert.rejects(
      () => h.put({ filename: "ok.json", source_path: path.join(h.sourceDir, "missing.json") }),
      (err) => err.code === "E_NOT_FOUND" && err.details.resource === "artifact_source",
    );
    assert.deepEqual(h.listFiles(path.join(h.config.homeDir, "tenants", "local", "artifacts")), []);
  } finally {
    await h.close();
  }
});
