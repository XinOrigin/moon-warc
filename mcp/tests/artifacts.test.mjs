import assert from "node:assert/strict";
import { existsSync, mkdirSync, readdirSync, readFileSync, statSync, utimesSync, writeFileSync } from "node:fs";
import path from "node:path";
import { DatabaseSync } from "node:sqlite";
import { test } from "node:test";
import { loadConfig } from "../dist/config.js";
import { newJobId } from "../dist/ids.js";
import { Logger } from "../dist/log.js";
import { ArtifactServiceImpl } from "../dist/services/artifacts.js";
import { blobPathFor } from "../dist/services/helpers.js";
import { SqliteMetadataStore } from "../dist/store/sqlite.js";
import { makeTempDir } from "./helpers.mjs";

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

function makeSource(home, name, content) {
  const dir = path.join(home, "tenants", "local", "tmp", "req_test");
  mkdirSync(dir, { recursive: true });
  const file = path.join(dir, name);
  writeFileSync(file, content);
  return file;
}

function putInput(sourcePath, overrides = {}) {
  return {
    tenant_id: "local",
    agent_id: "local",
    kind: "validation_report",
    media_type: "application/json",
    encoding: "identity",
    filename: "report.json",
    source_path: sourcePath,
    retention_class: "ephemeral",
    visibility: "private",
    provenance: PROVENANCE,
    ...overrides,
  };
}

test("ArtifactService writes atomically with sha256, sidecar provenance, retention, and streaming verification", async () => {
  const tmp = makeTempDir("moon-warc-artifacts-atomic-");
  try {
    const config = loadConfig({ MOON_WARC_HOME: tmp.dir, MOON_WARC_MCP_LOG_LEVEL: "silent" });
    const store = await SqliteMetadataStore.open(path.join(tmp.dir, "metadata.sqlite3"));
    let now = new Date("2026-01-01T00:00:00.000Z");
    const artifacts = new ArtifactServiceImpl(store, config, () => now, new Logger("silent"));
    const ctx = makeCtx();
    store.ensureAgent("local", "local", now.toISOString());
    const source = makeSource(tmp.dir, "report.json", "hello artifact\n");

    const ephemeral = await artifacts.put(putInput(source), ctx);
    assert.equal(ephemeral.expires_at, "2026-01-02T00:00:00.000Z");
    assert.equal(ephemeral.partial, false);
    assert.equal(ephemeral.size_bytes, 15);
    assert.match(ephemeral.sha256, /^sha256:[0-9a-f]{64}$/);
    const dir = path.join(tmp.dir, "tenants", "local", "artifacts", ephemeral.artifact_id);
    const filePath = path.join(dir, "report.json");
    const sidecarPath = path.join(dir, "provenance.json");
    assert.ok(existsSync(filePath));
    assert.ok(existsSync(sidecarPath));
    assert.deepEqual(readdirSync(dir).sort(), ["provenance.json", "report.json"]);
    assert.equal(readFileSync(filePath, "utf8"), "hello artifact\n");
    if (process.platform !== "win32") {
      assert.equal(statSync(filePath).mode & 0o777, 0o600);
    }
    const sidecar = JSON.parse(readFileSync(sidecarPath, "utf8"));
    assert.deepEqual(sidecar.artifact_ids, [ephemeral.artifact_id]);
    assert.equal(sidecar.schema, "moon-warc.provenance/1");
    const row = store.getArtifact(ephemeral.artifact_id);
    assert.deepEqual(JSON.parse(row.provenance_json), sidecar);

    const partialOpen = await artifacts.open({ artifact_id: ephemeral.artifact_id, max_bytes: 5 }, ctx);
    assert.equal(partialOpen.data.toString("utf8"), "hello");
    assert.equal(partialOpen.truncated, true);
    assert.deepEqual(partialOpen.artifact.provenance, sidecar);
    const full = await artifacts.readText({ artifact_id: ephemeral.artifact_id }, ctx);
    assert.equal(full.text, "hello artifact\n");
    assert.equal(full.truncated, false);
    assert.equal((await artifacts.verify({ artifact_id: ephemeral.artifact_id }, ctx)).ok, true);

    writeFileSync(filePath, "tampered");
    await assert.rejects(
      () => artifacts.readText({ artifact_id: ephemeral.artifact_id }, ctx),
      (err) =>
        err.code === "E_ARTIFACT_CORRUPT" &&
        err.details.artifact_id === ephemeral.artifact_id &&
        err.details.expected_sha256 === ephemeral.sha256 &&
        err.details.actual_sha256 !== ephemeral.sha256,
    );
    assert.equal((await artifacts.verify({ artifact_id: ephemeral.artifact_id }, ctx)).ok, false);
    writeFileSync(filePath, "hello artifact\n");
    const { unlinkSync } = await import("node:fs");
    unlinkSync(sidecarPath);
    const fallback = await artifacts.stat({ artifact_id: ephemeral.artifact_id }, ctx);
    assert.equal(fallback.provenance.schema, "moon-warc.provenance/1");
    assert.equal(fallback.provenance.tool, "validate_archive");

    const standard = await artifacts.put(putInput(source, { retention_class: "standard" }), ctx);
    assert.equal(standard.expires_at, "2026-01-31T00:00:00.000Z");
    const pinned = await artifacts.put(putInput(source, { retention_class: "pinned" }), ctx);
    assert.equal(pinned.expires_at, null);

    now = new Date("2026-01-02T00:00:01.000Z");
    await assert.rejects(
      () => artifacts.stat({ artifact_id: ephemeral.artifact_id }, ctx),
      (err) => err.code === "E_ARTIFACT_EXPIRED",
    );
    const gc1 = await artifacts.gc({ now: now.toISOString() }, makeCtx(["admin"]));
    assert.equal(gc1.expired, 1);
    assert.equal(gc1.deleted, 1);
    assert.equal(existsSync(filePath), false);
    assert.equal((await artifacts.stat({ artifact_id: standard.artifact_id }, ctx)).artifact_id, standard.artifact_id);
    assert.equal((await artifacts.stat({ artifact_id: pinned.artifact_id }, ctx)).artifact_id, pinned.artifact_id);

    now = new Date("2026-02-01T00:00:01.000Z");
    const gc2 = await artifacts.gc({ now: now.toISOString() }, makeCtx(["admin"]));
    assert.equal(gc2.expired, 1);
    assert.equal(gc2.deleted, 1);
    await assert.rejects(
      () => artifacts.stat({ artifact_id: standard.artifact_id }, ctx),
      (err) => err.code === "E_ARTIFACT_EXPIRED",
    );
    assert.equal((await artifacts.stat({ artifact_id: pinned.artifact_id }, ctx)).artifact_id, pinned.artifact_id);
    store.close();
  } finally {
    tmp.cleanup();
  }
});

test("ArtifactService enforces quotas, guards, size limits, partial flags, and cleans up failures", async () => {
  const tmp = makeTempDir("moon-warc-artifacts-quota-");
  try {
    const config = loadConfig({
      MOON_WARC_HOME: tmp.dir,
      MOON_WARC_MCP_LOG_LEVEL: "silent",
      MOON_WARC_AGENT_QUOTA_BYTES: "50",
      MOON_WARC_TENANT_QUOTA_BYTES: "100",
    });
    const store = await SqliteMetadataStore.open(path.join(tmp.dir, "metadata.sqlite3"));
    const now = new Date("2026-01-01T00:00:00.000Z");
    const artifacts = new ArtifactServiceImpl(store, config, () => now, new Logger("silent"));
    const ctx = makeCtx();
    store.ensureAgent("local", "local", now.toISOString(), {
      tenantQuotaBytes: config.tenantQuotaBytes,
      agentQuotaBytes: config.agentQuotaBytes,
    });
    const source30 = makeSource(tmp.dir, "a.json", "x".repeat(30));
    const source20 = makeSource(tmp.dir, "b.json", "y".repeat(20));

    const first = await artifacts.put(putInput(source30), ctx);
    assert.equal(first.size_bytes, 30);
    await assert.rejects(
      () => artifacts.put(putInput(source30, { filename: "second.json" }), ctx),
      (err) =>
        err.code === "E_LIMIT_EXCEEDED" &&
        err.details.limit === "AGENT_QUOTA_BYTES" &&
        err.details.quota === "agent" &&
        err.details.max === 50,
    );
    const artifactDirs = readdirSync(path.join(tmp.dir, "tenants", "local", "artifacts"));
    assert.deepEqual(artifactDirs, [first.artifact_id]);

    await assert.rejects(
      () => artifacts.put(putInput(source20, { filename: "../escape.json" }), ctx),
      (err) => err.code === "E_INVALID_ARGUMENT",
    );
    await assert.rejects(
      () => artifacts.put(putInput(path.join(tmp.dir, "outside.json")), ctx),
      (err) => err.code === "E_FORBIDDEN",
    );
    await assert.rejects(
      () => artifacts.put(putInput(path.join(tmp.dir, "tenants", "local", "tmp", "missing.json")), ctx),
      (err) => err.code === "E_NOT_FOUND",
    );

    const partial = await artifacts.put(putInput(source20, { filename: "partial.json", partial: true }), ctx);
    assert.equal(partial.partial, true);
    assert.equal(store.listPartialArtifactsByJob("job_missing").length, 0);
    assert.equal(await artifacts.deletePartialForJob("job_missing", ctx), 0);
    assert.equal((await artifacts.stat({ artifact_id: partial.artifact_id }, ctx)).partial, true);
    await artifacts.delete({ artifact_id: partial.artifact_id }, ctx);
    assert.equal(existsSync(path.join(tmp.dir, partial.storage_key)), false);

    const smallConfig = { ...config, maxArtifactBytes: 10, agentQuotaBytes: 1000, tenantQuotaBytes: 1000 };
    const smallArtifacts = new ArtifactServiceImpl(store, smallConfig, () => now, new Logger("silent"));
    await assert.rejects(
      () => smallArtifacts.put(putInput(source20, { filename: "big.json" }), ctx),
      (err) => err.code === "E_LIMIT_EXCEEDED" && err.details.limit === "MAX_ARTIFACT_BYTES",
    );

    const quotaDb = new DatabaseSync(path.join(tmp.dir, "metadata.sqlite3"));
    try {
      quotaDb.prepare("UPDATE tenants SET quota_bytes = 40 WHERE tenant_id = 'local'").run();
    } finally {
      quotaDb.close();
    }
    const tenantConfig = { ...config, agentQuotaBytes: 1000, tenantQuotaBytes: 40 };
    const tenantArtifacts = new ArtifactServiceImpl(store, tenantConfig, () => now, new Logger("silent"));
    await assert.rejects(
      () => tenantArtifacts.put(putInput(source20, { filename: "tenant.json" }), ctx),
      (err) =>
        err.code === "E_LIMIT_EXCEEDED" &&
        err.details.limit === "TENANT_QUOTA_BYTES" &&
        err.details.quota === "tenant" &&
        err.details.max === 40,
    );
    store.close();
  } finally {
    tmp.cleanup();
  }
});

test("ArtifactService GC removes partial artifacts, orphan temp dirs, and orphan blobs with injected clock", async () => {
  const tmp = makeTempDir("moon-warc-artifacts-gc-");
  try {
    const config = loadConfig({ MOON_WARC_HOME: tmp.dir, MOON_WARC_MCP_LOG_LEVEL: "silent" });
    const store = await SqliteMetadataStore.open(path.join(tmp.dir, "metadata.sqlite3"));
    let now = new Date("2026-01-01T00:00:00.000Z");
    const artifacts = new ArtifactServiceImpl(store, config, () => now, new Logger("silent"));
    const ctx = makeCtx();
    const adminCtx = makeCtx(["admin"]);
    store.ensureAgent("local", "local", now.toISOString());

    const jobSucceeded = newJobId(now.getTime());
    const jobQueued = newJobId(now.getTime());
    const jobResumable = newJobId(now.getTime());
    const baseJob = {
      tenant_id: "local",
      agent_id: "local",
      tool_name: "validate_archive",
      archive_id: null,
      attempt: 1,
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
      created_at: now.toISOString(),
      started_at: now.toISOString(),
      updated_at: now.toISOString(),
      finished_at: null,
    };
    store.insertJob({ ...baseJob, job_id: jobSucceeded, state: "succeeded", finished_at: now.toISOString() });
    store.insertJob({ ...baseJob, job_id: jobQueued, state: "queued", attempt: 0 });
    store.insertJob({
      ...baseJob,
      job_id: jobResumable,
      state: "interrupted",
      checkpoint_json: JSON.stringify({ schema: "moon-warc.checkpoint/1", temp_files: ["x.partial"] }),
    });

    const source = makeSource(tmp.dir, "partial.json", "partial");
    const partialTerminal = await artifacts.put(
      putInput(source, { job_id: jobSucceeded, partial: true, retention_class: "pinned" }),
      ctx,
    );
    const partialOld = await artifacts.put(
      putInput(source, { job_id: jobQueued, partial: true, retention_class: "pinned" }),
      ctx,
    );

    const tmpRoot = path.join(tmp.dir, "tenants", "local", "tmp");
    const oldDir = path.join(tmpRoot, "req_orphan");
    const recentDir = path.join(tmpRoot, "req_recent");
    const resumableDir = path.join(tmpRoot, jobResumable);
    mkdirSync(oldDir, { recursive: true });
    mkdirSync(recentDir, { recursive: true });
    mkdirSync(resumableDir, { recursive: true });
    const oldTime = new Date("2026-01-01T00:00:00.000Z");
    const recentTime = new Date("2026-01-02T12:00:00.000Z");
    utimesSync(oldDir, oldTime, oldTime);
    utimesSync(resumableDir, oldTime, oldTime);
    utimesSync(recentDir, recentTime, recentTime);

    const oldBlobSha = `sha256:${"a".repeat(64)}`;
    const recentBlobSha = `sha256:${"b".repeat(64)}`;
    store.ensureBlobRow("local", oldBlobSha, 10, "2026-01-01T00:00:00.000Z");
    store.ensureBlobRow("local", recentBlobSha, 10, "2026-01-02T12:00:00.000Z");
    const { DatabaseSync } = await import("node:sqlite");
    const rawDb = new DatabaseSync(path.join(tmp.dir, "metadata.sqlite3"));
    try {
      rawDb.prepare("UPDATE blobs SET refcount = 0 WHERE tenant_id = 'local'").run();
    } finally {
      rawDb.close();
    }
    const oldBlobPath = blobPathFor(tmp.dir, "local", oldBlobSha);
    const recentBlobPath = blobPathFor(tmp.dir, "local", recentBlobSha);
    mkdirSync(path.dirname(oldBlobPath), { recursive: true });
    mkdirSync(path.dirname(recentBlobPath), { recursive: true });
    writeFileSync(oldBlobPath, "old");
    writeFileSync(recentBlobPath, "recent");

    now = new Date("2026-01-03T00:00:00.000Z");
    const gc = await artifacts.gc({ now: now.toISOString() }, adminCtx);
    assert.equal(gc.expired, 0);
    assert.equal(gc.deleted, 0);
    assert.equal(gc.partial_deleted, 2);
    assert.equal(gc.orphan_temps, 1);
    assert.equal(gc.orphan_blobs, 1);
    assert.equal(existsSync(path.join(tmp.dir, partialTerminal.storage_key)), false);
    assert.equal(existsSync(path.join(tmp.dir, partialOld.storage_key)), false);
    assert.equal(existsSync(oldDir), false);
    assert.equal(existsSync(recentDir), true);
    assert.equal(existsSync(resumableDir), true);
    assert.equal(existsSync(oldBlobPath), false);
    assert.equal(existsSync(recentBlobPath), true);
    assert.equal(store.getArtifact(partialTerminal.artifact_id).deleted_at, now.toISOString());
    store.close();
  } finally {
    tmp.cleanup();
  }
});
