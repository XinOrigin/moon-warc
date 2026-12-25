import assert from "node:assert/strict";
import fs, { existsSync, mkdirSync, readFileSync, writeFileSync } from "node:fs";
import { syncBuiltinESMExports } from "node:module";
import path from "node:path";
import { DatabaseSync } from "node:sqlite";
import { gzipSync } from "node:zlib";
import { test } from "node:test";
import { classifyIp } from "../dist/archive.js";
import { loadConfig } from "../dist/config.js";
import { Engine } from "../dist/engine.js";
import { Logger } from "../dist/log.js";
import { ArtifactServiceImpl } from "../dist/services/artifacts.js";
import { tmpDirFor } from "../dist/services/helpers.js";
import { JobServiceImpl } from "../dist/services/jobs.js";
import { SqliteMetadataStore } from "../dist/store/sqlite.js";
import {
  makeTempDir,
  rawHttpRequest,
  REPO_ROOT,
  SAMPLE_WARC,
  sha256File,
  startHttpServerProcess,
} from "./helpers.mjs";

function makeContext(scopes = ["read", "write", "run", "cancel", "admin"]) {
  return {
    tenant_id: "local",
    agent_id: "local",
    scopes,
    request_id: "req_00000000000000000000000000",
    transport: "stdio",
  };
}

function silentLogger() {
  return new Logger("silent");
}

function fakeAdapter(overrides = {}) {
  return {
    kind: "native",
    resolveCommand: async () => ({ file: "fake", args: [], cwd: REPO_ROOT, mode: "binary" }),
    version: async () => "0.9.0",
    cachedVersion: () => "0.9.0",
    inspect: async () => {
      throw new Error("not implemented");
    },
    validate: async () => ({ valid: true }),
    index: async () => {
      throw new Error("not implemented");
    },
    snapshot: async () => {
      throw new Error("not implemented");
    },
    extract: async () => {
      throw new Error("not implemented");
    },
    dedup: async () => {
      throw new Error("not implemented");
    },
    quality: async () => {
      throw new Error("not implemented");
    },
    export: async () => {
      throw new Error("not implemented");
    },
    killAll: () => {},
    ...overrides,
  };
}

async function waitFor(predicate, timeoutMs = 5000) {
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

function makeProvenance(tool = "extract_content") {
  return {
    schema: "moon-warc.provenance/1",
    tool,
    tool_version: "0.9.0",
    contract_version: "moon-warc.mcp/1",
    engine_version: "0.9.0",
    moon_warc_version: "0.9.0",
    adapter: "cli",
    request_id: "req_00000000000000000000000000",
    tenant_id: "local",
    agent_id: "local",
    inputs_hash: "sha256:" + "0".repeat(64),
    generated_at: "2026-01-01T00:00:00.000Z",
    content_trust: "untrusted",
  };
}

test("AUD-01 concurrent register_archive of identical content keeps the shared blob", async () => {
  const tmp = makeTempDir("moon-warc-aud01-");
  const originalLink = fs.promises.link;
  let arrivals = 0;
  let releaseBarrier;
  const barrier = new Promise((resolve) => {
    releaseBarrier = resolve;
  });
  fs.promises.link = async (...args) => {
    arrivals += 1;
    if (arrivals === 2) {
      releaseBarrier();
    }
    await barrier;
    return originalLink(...args);
  };
  syncBuiltinESMExports();
  try {
    const env = {
      MOON_WARC_HOME: tmp.dir,
      MOON_WARC_MCP_LOG_LEVEL: "silent",
      MOON_WARC_ROOTS: `${REPO_ROOT}${path.delimiter}${tmp.dir}`,
    };
    const config = loadConfig(env);
    const engineA = await Engine.create({ config, logger: silentLogger(), adapter: fakeAdapter() });
    const engineB = await Engine.create({ config, logger: silentLogger(), adapter: fakeAdapter() });
    try {
      const ctxA = engineA.createContext();
      const ctxB = engineB.createContext({ request_id: "req_00000000000000000000000001" });
      const results = await Promise.all([
        engineA.archive.register({ source: { kind: "path", path: SAMPLE_WARC } }, ctxA),
        engineB.archive.register({ source: { kind: "path", path: SAMPLE_WARC } }, ctxB),
      ]);
      assert.equal(results[0].archive_id, results[1].archive_id);
      assert.equal([results[0].deduplicated, results[1].deduplicated].filter((value) => value === false).length, 1);
      assert.equal(arrivals >= 2, true);
      const record = results[0];
      const hex = record.sha256.replace(/^sha256:/, "");
      const blobPath = path.join(tmp.dir, "tenants", "local", "blobs", "sha256", hex.slice(0, 2), hex.slice(2, 4), hex);
      assert.equal(existsSync(blobPath), true);
      assert.equal(sha256File(blobPath), hex);
      const db = new DatabaseSync(path.join(tmp.dir, "metadata.sqlite3"));
      try {
        const rows = db.prepare("SELECT COUNT(*) AS count FROM archives").get();
        assert.equal(rows.count, 1);
      } finally {
        db.close();
      }
    } finally {
      await engineA.close();
      await engineB.close();
    }
  } finally {
    fs.promises.link = originalLink;
    syncBuiltinESMExports();
    tmp.cleanup();
  }
});

test("AUD-03 cancel_job aborts an in-flight synchronous validate_archive", async () => {
  const tmp = makeTempDir("moon-warc-aud03-");
  try {
    const env = {
      MOON_WARC_HOME: tmp.dir,
      MOON_WARC_MCP_LOG_LEVEL: "silent",
      MOON_WARC_ROOTS: `${REPO_ROOT}${path.delimiter}${tmp.dir}`,
    };
    const config = loadConfig(env);
    let adapterAborted = false;
    const adapter = fakeAdapter({
      validate: (_path, _mode, options = {}) =>
        new Promise((_resolve, reject) => {
          const signal = options.signal;
          if (signal?.aborted) {
            adapterAborted = true;
            reject(new Error("aborted"));
            return;
          }
          signal?.addEventListener(
            "abort",
            () => {
              adapterAborted = true;
              reject(new Error("aborted"));
            },
            { once: true },
          );
        }),
    });
    const engine = await Engine.create({ config, logger: silentLogger(), adapter });
    try {
      const ctx = engine.createContext();
      const record = await engine.archive.register({ source: { kind: "path", path: SAMPLE_WARC } }, ctx);
      const validatePromise = engine.archive.validate(
        { archive_id: record.archive_id, wait_seconds: 60, store_report: true },
        ctx,
      );
      const validateRejected = validatePromise.then(
        () => null,
        (err) => err,
      );
      const job = await waitFor(() => {
        const jobs = engine.store.listJobs("local", "local", undefined, 10);
        return jobs.find((entry) => entry.tool_name === "validate_archive" && entry.state === "running") ?? null;
      });
      const cancelled = await engine.jobs.cancel({ job_id: job.job_id, reason: "test", grace_seconds: 5 }, ctx);
      assert.equal(cancelled.state, "cancelled");
      assert.equal(cancelled.already_terminal, false);
      const validateError = await validateRejected;
      assert.ok(validateError);
      assert.equal(adapterAborted, true);
      const finalJob = engine.store.getJob(job.job_id);
      assert.equal(finalJob.state, "cancelled");
      assert.equal(finalJob.state === "succeeded", false);
    } finally {
      await engine.close();
    }
  } finally {
    tmp.cleanup();
  }
});

test("AUD-11 stale sync validate lease is not overwritten by completion", async () => {
  const tmp = makeTempDir("moon-warc-aud11-");
  try {
    const config = loadConfig({ MOON_WARC_HOME: tmp.dir, MOON_WARC_MCP_LOG_LEVEL: "silent" });
    const store = await SqliteMetadataStore.open(path.join(tmp.dir, "metadata.sqlite3"));
    let now = new Date("2026-01-01T00:00:00.000Z");
    const jobs = new JobServiceImpl(store, config, () => now, silentLogger());
    const ctx = makeContext();
    store.ensureAgent("local", "local", now.toISOString());
    const submitted = await jobs.submit(
      { tool_name: "validate_archive", request: { archive_id: "arc_x" }, request_hash: "sha256:abc" },
      ctx,
    );
    const jobId = submitted.job.job_id;
    const sync = jobs.startSync(jobId, ctx);
    assert.equal(sync.attempt, 1);
    now = new Date(now.getTime() + 120_000);
    const reaped = await jobs.reap({ now: now.toISOString() }, ctx);
    assert.equal(reaped.interrupted, 1);
    const before = store.getJob(jobId);
    assert.equal(before.state, "interrupted");
    const completed = jobs.completeSync(jobId, sync.attempt, { valid: true, archive_id: "arc_x" }, ctx);
    assert.equal(completed, false);
    const after = store.getJob(jobId);
    assert.equal(after.state, "interrupted");
    assert.equal(after.result_json, null);
    jobs.stop();
    store.close();
  } finally {
    tmp.cleanup();
  }
});

test("AUD-05 corpus artifact decompression is capped with E_LIMIT_EXCEEDED", async () => {
  const tmp = makeTempDir("moon-warc-aud05-");
  try {
    const env = {
      MOON_WARC_HOME: tmp.dir,
      MOON_WARC_MCP_LOG_LEVEL: "silent",
      MOON_WARC_ROOTS: `${REPO_ROOT}${path.delimiter}${tmp.dir}`,
      MOON_WARC_MCP_MAX_DECOMPRESSED_BYTES: "2048",
    };
    const config = loadConfig(env);
    const engine = await Engine.create({ config, logger: silentLogger(), adapter: fakeAdapter() });
    try {
      const ctx = engine.createContext();
      const tmpRoot = path.join(tmp.dir, "tenants", "local", "tmp", "req_seed");
      mkdirSync(tmpRoot, { recursive: true, mode: 0o700 });
      const gzPath = path.join(tmpRoot, "corpus.jsonl.gz");
      const lines = Array.from({ length: 40 }, (_, index) => JSON.stringify({ id: index, text: "x".repeat(200) })).join("\n") + "\n";
      writeFileSync(gzPath, gzipSync(Buffer.from(lines, "utf8")));
      const artifact = await engine.artifacts.put(
        {
          tenant_id: "local",
          agent_id: "local",
          kind: "corpus_jsonl",
          media_type: "application/x-ndjson",
          encoding: "gzip",
          filename: "corpus.jsonl.gz",
          source_path: gzPath,
          retention_class: "standard",
          visibility: "private",
          provenance: makeProvenance("extract_content"),
        },
        ctx,
      );
      await assert.rejects(
        () => engine.corpus.analyzeQuality({ corpus_artifact_id: artifact.artifact_id, wait_seconds: 10 }, ctx),
        (err) =>
          err.code === "E_LIMIT_EXCEEDED" &&
          err.details?.limit === "MAX_DECOMPRESSED_BYTES" &&
          err.details?.max === 2048,
      );
    } finally {
      await engine.close();
    }
  } finally {
    tmp.cleanup();
  }
});

test("AUD-06 post-commit audit failure does not delete committed job artifacts", async () => {
  const tmp = makeTempDir("moon-warc-aud06-");
  try {
    const config = loadConfig({ MOON_WARC_HOME: tmp.dir, MOON_WARC_MCP_LOG_LEVEL: "silent" });
    const store = await SqliteMetadataStore.open(path.join(tmp.dir, "metadata.sqlite3"));
    const now = new Date("2026-01-01T00:00:00.000Z");
    const artifacts = new ArtifactServiceImpl(store, config, () => now, silentLogger());
    const jobs = new JobServiceImpl(store, config, () => now, silentLogger(), artifacts);
    const ctx = makeContext();
    store.ensureAgent("local", "local", now.toISOString());
    let artifactId = null;
    jobs.registerExecutor("extract_content", async (job, jobCtx, _signal, helpers) => {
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
        provenance: makeProvenance("extract_content"),
      });
      artifactId = record.artifact_id;
      return { artifact: record.artifact_id };
    });
    const originalInsertAudit = store.insertAudit.bind(store);
    let tripped = false;
    store.insertAudit = (row) => {
      if (!tripped && row.action === "complete_job") {
        tripped = true;
        throw new Error("simulated audit failure");
      }
      return originalInsertAudit(row);
    };
    const submitted = await jobs.submit(
      { tool_name: "extract_content", request: { archive_id: "arc_x" }, request_hash: "sha256:abc" },
      ctx,
    );
    const jobId = submitted.job.job_id;
    const row = await waitFor(() => {
      const current = store.getJob(jobId);
      return current?.state === "succeeded" ? current : null;
    });
    assert.equal(tripped, true);
    assert.equal(JSON.parse(row.result_json).artifact, artifactId);
    const artifactRow = store.getArtifact(artifactId);
    assert.ok(artifactRow);
    assert.equal(artifactRow.deleted_at, null);
    jobs.stop();
    store.close();
  } finally {
    tmp.cleanup();
  }
});

test("AUD-07 HTTP rate limits count every JSON-RPC batch message", async () => {
  const tmp = makeTempDir("moon-warc-aud07-");
  const server = await startHttpServerProcess({
    home: tmp.dir,
    env: { MOON_WARC_HTTP_RATE_LIMIT_RPM: "3", MOON_WARC_HTTP_JOB_SUBMIT_RPM: "1" },
  });
  try {
    const headers = {
      "Content-Type": "application/json",
      Accept: "application/json, text/event-stream",
      Authorization: `Bearer ${server.token}`,
    };
    const batch = Array.from({ length: 4 }, (_, index) => ({
      jsonrpc: "2.0",
      id: index + 1,
      method: "tools/list",
      params: {},
    }));
    const limited = await rawHttpRequest({
      port: server.port,
      method: "POST",
      headers,
      body: JSON.stringify(batch),
    });
    assert.equal(limited.status, 429);
    assert.equal(JSON.parse(limited.body).error.data.code, "E_RATE_LIMITED");
    assert.equal(JSON.parse(limited.body).error.data.details.scope, "token");
  } finally {
    await server.close();
    tmp.cleanup();
  }
  const tmpJobs = makeTempDir("moon-warc-aud07-jobs-");
  const jobServer = await startHttpServerProcess({
    home: tmpJobs.dir,
    env: { MOON_WARC_HTTP_RATE_LIMIT_RPM: "100", MOON_WARC_HTTP_JOB_SUBMIT_RPM: "1" },
  });
  try {
    const headers = {
      "Content-Type": "application/json",
      Accept: "application/json, text/event-stream",
      Authorization: `Bearer ${jobServer.token}`,
    };
    const calls = [1, 2].map((id) => ({
      jsonrpc: "2.0",
      id,
      method: "tools/call",
      params: { name: "validate_archive", arguments: { archive_id: `arc_${"0".repeat(26)}` } },
    }));
    const limited = await rawHttpRequest({
      port: jobServer.port,
      method: "POST",
      headers,
      body: JSON.stringify(calls),
    });
    assert.equal(limited.status, 429);
    assert.equal(JSON.parse(limited.body).error.data.details.scope, "agent");
  } finally {
    await jobServer.close();
    tmpJobs.cleanup();
  }
});

test("AUD-08 unauthenticated HTTP failures are rate-limited and audit rows are bounded", async () => {
  const tmp = makeTempDir("moon-warc-aud08-");
  const server = await startHttpServerProcess({
    home: tmp.dir,
    env: { MOON_WARC_HTTP_RATE_LIMIT_RPM: "5" },
  });
  try {
    const headers = {
      "Content-Type": "application/json",
      Accept: "application/json, text/event-stream",
      Authorization: "Bearer mwc_invalid_token",
    };
    const body = JSON.stringify({ jsonrpc: "2.0", id: 1, method: "tools/list", params: {} });
    const statuses = [];
    for (let i = 0; i < 12; i += 1) {
      const response = await rawHttpRequest({ port: server.port, method: "POST", headers, body });
      statuses.push(response.status);
      if (response.status === 429) {
        assert.ok(Number(response.headers["retry-after"]) >= 1);
      }
    }
    assert.equal(statuses.slice(0, 5).every((status) => status === 401), true, JSON.stringify(statuses));
    assert.equal(statuses.slice(5).every((status) => status === 429), true, JSON.stringify(statuses));
    const db = new DatabaseSync(path.join(tmp.dir, "metadata.sqlite3"));
    try {
      const row = db
        .prepare("SELECT COUNT(*) AS count FROM audit_events WHERE action = 'authenticate' AND outcome = 'denied'")
        .get();
      assert.equal(row.count, 5);
    } finally {
      db.close();
    }
  } finally {
    await server.close();
    tmp.cleanup();
  }
});

test("AUD-09 SSRF IP classifier blocks IPv6 transition, site-local, and 192.88.99.0/24 ranges", () => {
  const blocked = [
    "192.88.99.1",
    "::127.0.0.1",
    "::7f00:1",
    "::ffff:127.0.0.1",
    "64:ff9b::7f00:1",
    "64:ff9b::a9fe:a9fe",
    "64:ff9b:1::1",
    "100::1",
    "2001::1",
    "2001:0:4136:e378:8000:63bf:3fff:fdd2",
    "2001:2::1",
    "2001:10::1",
    "2001:20::1",
    "2001:db8::1",
    "2002:7f00:1::",
    "3fff::1",
    "5f00::1",
    "fc00::1",
    "fd12::1",
    "fe80::1",
    "fec0::1",
    "ff02::1",
  ];
  for (const ip of blocked) {
    assert.notEqual(classifyIp(ip), null, ip);
  }
  for (const ip of ["8.8.8.8", "1.1.1.1", "2001:4860:4860::8888", "2606:4700:4700::1111"]) {
    assert.equal(classifyIp(ip), null, ip);
  }
});
