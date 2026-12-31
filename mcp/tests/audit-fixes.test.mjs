import assert from "node:assert/strict";
import { spawnSync } from "node:child_process";
import fs, { existsSync, mkdirSync, readFileSync, writeFileSync } from "node:fs";
import { syncBuiltinESMExports } from "node:module";
import os from "node:os";
import path from "node:path";
import { DatabaseSync } from "node:sqlite";
import { crc32, deflateRawSync, gzipSync } from "node:zlib";
import { test } from "node:test";
import {
  classifyIp,
  classifyIpv4,
  isInsideRoot,
  resolveArchivePath,
  resolveJailedPath,
  validatePathShape,
} from "../dist/archive.js";
import { loadConfig } from "../dist/config.js";
import { Engine } from "../dist/engine.js";
import { Logger } from "../dist/log.js";
import { ArtifactServiceImpl } from "../dist/services/artifacts.js";
import { DecompressionBudget } from "../dist/services/decompression.js";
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

function buildZip(entries, options = {}) {
  const {
    comment = Buffer.alloc(0),
    zip64Eocd = false,
    zip64Entries = false,
    corruptCentral = null,
    localOffsetOverride = null,
    compressedSizeOverride = null,
  } = options;
  const localChunks = [];
  const centralChunks = [];
  const records = [];
  let offset = 0;
  for (const entry of entries) {
    const name = Buffer.from(entry.name, "utf8");
    const method = entry.method ?? 0;
    const raw = Buffer.isBuffer(entry.data) ? entry.data : Buffer.from(entry.data ?? "", "utf8");
    const data = method === 8 ? deflateRawSync(raw) : raw;
    const crc = crc32(raw) >>> 0;
    const localOffset = offset;
    const localHeader = Buffer.alloc(30);
    localHeader.writeUInt32LE(0x04034b50, 0);
    localHeader.writeUInt16LE(20, 4);
    localHeader.writeUInt16LE(0, 6);
    localHeader.writeUInt16LE(method, 8);
    localHeader.writeUInt16LE(0, 10);
    localHeader.writeUInt16LE(0, 12);
    localHeader.writeUInt32LE(crc, 14);
    localHeader.writeUInt32LE(data.length, 18);
    localHeader.writeUInt32LE(raw.length, 22);
    localHeader.writeUInt16LE(name.length, 26);
    localHeader.writeUInt16LE(0, 28);
    localChunks.push(localHeader, name, data);
    offset += 30 + name.length + data.length;
    records.push({ name, method, crc, compressedSize: data.length, uncompressedSize: raw.length, localOffset });
  }
  const centralStart = offset;
  let centralSize = 0;
  records.forEach((record, index) => {
    let extra = Buffer.alloc(0);
    let compressedField = record.compressedSize;
    let uncompressedField = record.uncompressedSize;
    let offsetField = record.localOffset;
    if (zip64Entries) {
      compressedField = 0xffffffff;
      uncompressedField = 0xffffffff;
      offsetField = 0xffffffff;
      extra = Buffer.alloc(28);
      extra.writeUInt16LE(0x0001, 0);
      extra.writeUInt16LE(24, 2);
      extra.writeBigUInt64LE(BigInt(record.uncompressedSize), 4);
      extra.writeBigUInt64LE(BigInt(record.compressedSize), 12);
      extra.writeBigUInt64LE(BigInt(record.localOffset), 20);
    }
    if (typeof localOffsetOverride === "function") {
      offsetField = localOffsetOverride(record, index);
    } else if (localOffsetOverride !== null) {
      offsetField = localOffsetOverride;
    }
    if (typeof compressedSizeOverride === "function") {
      compressedField = compressedSizeOverride(record, index);
    } else if (compressedSizeOverride !== null) {
      compressedField = compressedSizeOverride;
    }
    const central = Buffer.alloc(46);
    central.writeUInt32LE(0x02014b50, 0);
    central.writeUInt16LE(20, 4);
    central.writeUInt16LE(20, 6);
    central.writeUInt16LE(0, 8);
    central.writeUInt16LE(record.method, 10);
    central.writeUInt16LE(0, 12);
    central.writeUInt16LE(0, 14);
    central.writeUInt32LE(record.crc, 16);
    central.writeUInt32LE(compressedField >>> 0, 20);
    central.writeUInt32LE(uncompressedField >>> 0, 24);
    central.writeUInt16LE(record.name.length, 28);
    central.writeUInt16LE(extra.length, 30);
    central.writeUInt16LE(0, 32);
    central.writeUInt16LE(0, 34);
    central.writeUInt16LE(0, 36);
    central.writeUInt32LE(0, 38);
    central.writeUInt32LE(offsetField >>> 0, 42);
    centralChunks.push(central, record.name, extra);
    centralSize += 46 + record.name.length + extra.length;
  });
  let central = Buffer.concat(centralChunks);
  if (corruptCentral === "signature" && central.length >= 4) {
    central.writeUInt32LE(0xdeadbeef, 0);
  } else if (corruptCentral === "truncate" && central.length > 46) {
    central = central.subarray(0, central.length - 10);
    centralSize = central.length;
  } else if (corruptCentral === "trailing") {
    central = Buffer.concat([central, Buffer.from([0, 0, 0, 0])]);
    centralSize = central.length;
  }
  const chunks = [...localChunks, central];
  let cdOffset = centralStart;
  let cdSize = centralSize;
  let entryCount = records.length;
  if (zip64Eocd) {
    const zip64EocdOffset = centralStart + centralSize;
    const zip64Record = Buffer.alloc(56);
    zip64Record.writeUInt32LE(0x06064b50, 0);
    zip64Record.writeBigUInt64LE(44n, 4);
    zip64Record.writeUInt16LE(45, 12);
    zip64Record.writeUInt16LE(45, 14);
    zip64Record.writeUInt32LE(0, 16);
    zip64Record.writeUInt32LE(0, 20);
    zip64Record.writeBigUInt64LE(BigInt(entryCount), 24);
    zip64Record.writeBigUInt64LE(BigInt(entryCount), 32);
    zip64Record.writeBigUInt64LE(BigInt(centralSize), 40);
    zip64Record.writeBigUInt64LE(BigInt(centralStart), 48);
    const locator = Buffer.alloc(20);
    locator.writeUInt32LE(0x07064b50, 0);
    locator.writeUInt32LE(0, 4);
    locator.writeBigUInt64LE(BigInt(zip64EocdOffset), 8);
    locator.writeUInt32LE(1, 16);
    chunks.push(zip64Record, locator);
    cdOffset = 0xffffffff;
    cdSize = 0xffffffff;
    entryCount = 0xffff;
  }
  const eocd = Buffer.alloc(22);
  eocd.writeUInt32LE(0x06054b50, 0);
  eocd.writeUInt16LE(0, 4);
  eocd.writeUInt16LE(0, 6);
  eocd.writeUInt16LE(entryCount === 0xffff ? 0xffff : entryCount, 8);
  eocd.writeUInt16LE(entryCount === 0xffff ? 0xffff : entryCount, 10);
  eocd.writeUInt32LE(cdSize, 12);
  eocd.writeUInt32LE(cdOffset, 16);
  eocd.writeUInt16LE(comment.length, 20);
  chunks.push(eocd, comment);
  return Buffer.concat(chunks);
}

async function assertLimitExceeded(fn, max, minActual = max + 1) {
  await assert.rejects(fn, (err) => {
    assert.equal(err.code, "E_LIMIT_EXCEEDED");
    assert.equal(err.details?.limit, "MAX_DECOMPRESSED_BYTES");
    assert.equal(err.details?.max, max);
    assert.ok(err.details?.actual >= minActual, `actual ${err.details?.actual} < ${minActual}`);
    return true;
  });
}

async function assertCancelled(fn) {
  await assert.rejects(fn, (err) => {
    assert.equal(err.code, "E_BUDGET_EXCEEDED");
    assert.equal(err.details?.budget, "cancellation");
    return true;
  });
}

test("T29-01 multi-member gzip counts every member and enforces the budget", async () => {
  const tmp = makeTempDir("moon-warc-t29-multigz-");
  try {
    const member = Buffer.alloc(1024, 0x61);
    const multiPath = path.join(tmp.dir, "multi.warc.gz");
    writeFileSync(multiPath, Buffer.concat([gzipSync(member), gzipSync(member), gzipSync(member)]));
    const okBudget = new DecompressionBudget(3072);
    assert.equal(await okBudget.consume("scope", "arc", multiPath, "gzip"), 3072);
    const tightBudget = new DecompressionBudget(3071);
    await assertLimitExceeded(() => tightBudget.consume("scope", "arc", multiPath, "gzip"), 3071, 3072);

    const bombMember = gzipSync(Buffer.alloc(64 * 1024));
    const bombPath = path.join(tmp.dir, "multi-bomb.warc.gz");
    writeFileSync(bombPath, Buffer.concat(Array.from({ length: 64 }, () => bombMember)));
    const bombBudget = new DecompressionBudget(1024 * 1024);
    await assertLimitExceeded(
      () => bombBudget.consume("scope", "bomb", bombPath, "gzip"),
      1024 * 1024,
      1024 * 1024 + 1,
    );
  } finally {
    tmp.cleanup();
  }
});

test("T29-02 truncated gzip is measured partially and never cached as complete", async () => {
  const tmp = makeTempDir("moon-warc-t29-truncgz-");
  try {
    const payload = Buffer.from("x".repeat(200_000));
    const gz = gzipSync(payload);
    const missingTrailer = path.join(tmp.dir, "missing-trailer.warc.gz");
    writeFileSync(missingTrailer, gz.subarray(0, gz.length - 8));
    const budget = new DecompressionBudget(payload.length);
    assert.equal(await budget.consume("scope", "arc", missingTrailer, "gzip"), payload.length);
    await assertLimitExceeded(
      () => budget.consume("scope", "arc", missingTrailer, "gzip"),
      payload.length,
      payload.length + 1,
    );

    const midTruncated = path.join(tmp.dir, "mid-truncated.warc.gz");
    writeFileSync(midTruncated, gz.subarray(0, gz.length - 100));
    const partialBudget = new DecompressionBudget(payload.length);
    const partial = await partialBudget.consume("scope", "arc2", midTruncated, "gzip");
    assert.ok(partial > 0 && partial < payload.length, `partial=${partial}`);
  } finally {
    tmp.cleanup();
  }
});

test("T29-03 gzip bomb over budget fails with E_LIMIT_EXCEEDED", async () => {
  const tmp = makeTempDir("moon-warc-t29-bomb-");
  try {
    const bombPath = path.join(tmp.dir, "bomb.warc.gz");
    writeFileSync(bombPath, gzipSync(Buffer.alloc(8 * 1024 * 1024)));
    const budget = new DecompressionBudget(1024 * 1024);
    await assertLimitExceeded(
      () => budget.consume("scope", "arc", bombPath, "gzip"),
      1024 * 1024,
      1024 * 1024 + 1,
    );
  } finally {
    tmp.cleanup();
  }
});

test("T29-04 WACZ entries are measured cumulatively and enforce the budget", async () => {
  const tmp = makeTempDir("moon-warc-t29-wacz-");
  try {
    const datapackage = Buffer.from('{"wacz_version":"1.1.1","resources":[]}');
    const first = Buffer.alloc(2048, 0x62);
    const second = Buffer.alloc(1024, 0x63);
    const cdx = Buffer.from("com,example)/ 20260101000000 {}");
    const waczPath = path.join(tmp.dir, "multi.wacz");
    writeFileSync(
      waczPath,
      buildZip([
        { name: "datapackage.json", data: datapackage },
        { name: "archive/part-00001.warc.gz", data: gzipSync(first) },
        { name: "archive/part-00002.warc.gz", data: gzipSync(second) },
        { name: "index/index.cdx", data: cdx },
      ]),
    );
    const expected = datapackage.length + first.length + second.length + cdx.length;
    const okBudget = new DecompressionBudget(expected);
    assert.equal(await okBudget.consume("scope", "arc", waczPath, "wacz"), expected);
    const tightBudget = new DecompressionBudget(expected - 1);
    await assertLimitExceeded(() => tightBudget.consume("scope", "arc", waczPath, "wacz"), expected - 1, expected);

    const bigEntry = Buffer.alloc(2 * 1024 * 1024, 0x64);
    const bigPath = path.join(tmp.dir, "big-entry.wacz");
    writeFileSync(bigPath, buildZip([{ name: "archive/big.warc.gz", data: gzipSync(bigEntry) }]));
    const bigBudget = new DecompressionBudget(1024 * 1024);
    await assertLimitExceeded(
      () => bigBudget.consume("scope", "big", bigPath, "wacz"),
      1024 * 1024,
      1024 * 1024 + 1,
    );
  } finally {
    tmp.cleanup();
  }
});

test("T29-05 ZIP64 WACZ EOCD and entry sentinels are measured correctly", async () => {
  const tmp = makeTempDir("moon-warc-t29-zip64-");
  try {
    const payload = Buffer.alloc(4096, 0x65);
    const entry = { name: "archive/zip64.warc.gz", data: gzipSync(payload) };
    const variants = [
      ["zip64-eocd", { zip64Eocd: true }],
      ["zip64-entries", { zip64Entries: true }],
      ["zip64-both", { zip64Eocd: true, zip64Entries: true }],
    ];
    for (const [label, options] of variants) {
      const filePath = path.join(tmp.dir, `${label}.wacz`);
      writeFileSync(filePath, buildZip([entry], options));
      const okBudget = new DecompressionBudget(payload.length);
      assert.equal(await okBudget.consume("scope", label, filePath, "wacz"), payload.length, label);
      const tightBudget = new DecompressionBudget(payload.length - 1);
      await assertLimitExceeded(
        () => tightBudget.consume("scope", label, filePath, "wacz"),
        payload.length - 1,
        payload.length,
      );
    }
  } finally {
    tmp.cleanup();
  }
});

test("T29-06 WACZ with an EOCD comment (including fake signature bytes) is measured correctly", async () => {
  const tmp = makeTempDir("moon-warc-t29-comment-");
  try {
    const payload = Buffer.alloc(4096, 0x66);
    const entry = { name: "archive/comment.warc.gz", data: gzipSync(payload) };
    const comments = [
      ["plain", Buffer.from("a normal archive comment")],
      [
        "fake-signature",
        Buffer.concat([Buffer.from("note:"), Buffer.from([0x50, 0x4b, 0x05, 0x06]), Buffer.alloc(64, 0x41)]),
      ],
    ];
    for (const [label, comment] of comments) {
      const filePath = path.join(tmp.dir, `${label}.wacz`);
      writeFileSync(filePath, buildZip([entry], { comment }));
      const okBudget = new DecompressionBudget(payload.length);
      assert.equal(await okBudget.consume("scope", label, filePath, "wacz"), payload.length, label);
      const tightBudget = new DecompressionBudget(payload.length - 1);
      await assertLimitExceeded(
        () => tightBudget.consume("scope", label, filePath, "wacz"),
        payload.length - 1,
        payload.length,
      );
    }
  } finally {
    tmp.cleanup();
  }
});

test("T29-07 non-STORE compression methods are inflated or treated as incomplete", async () => {
  const tmp = makeTempDir("moon-warc-t29-method-");
  try {
    const payload = Buffer.alloc(4096, 0x67);
    const gz = gzipSync(payload);
    const deflatedPath = path.join(tmp.dir, "deflated.wacz");
    writeFileSync(
      deflatedPath,
      buildZip([
        { name: "archive/deflated.warc.gz", method: 8, data: gz },
        { name: "index/index.cdx", method: 8, data: Buffer.from("c".repeat(1000)) },
      ]),
    );
    const expected = payload.length + 1000;
    const okBudget = new DecompressionBudget(expected);
    assert.equal(await okBudget.consume("scope", "deflated", deflatedPath, "wacz"), expected);
    const tightBudget = new DecompressionBudget(expected - 1);
    await assertLimitExceeded(
      () => tightBudget.consume("scope", "deflated", deflatedPath, "wacz"),
      expected - 1,
      expected,
    );

    const unsupportedBytes = buildZip([{ name: "archive/unsupported.warc.gz", method: 12, data: gz }]);
    const unsupportedPath = path.join(tmp.dir, "unsupported.wacz");
    writeFileSync(unsupportedPath, unsupportedBytes);
    const fileSize = unsupportedBytes.length;
    const fallbackBudget = new DecompressionBudget(fileSize);
    assert.equal(await fallbackBudget.consume("scope", "unsupported", unsupportedPath, "wacz"), fileSize);
    await assertLimitExceeded(
      () => fallbackBudget.consume("scope", "unsupported", unsupportedPath, "wacz"),
      fileSize,
      fileSize + 1,
    );
    const tinyBudget = new DecompressionBudget(fileSize - 1);
    await assertLimitExceeded(
      () => tinyBudget.consume("scope", "unsupported2", unsupportedPath, "wacz"),
      fileSize - 1,
      fileSize,
    );
  } finally {
    tmp.cleanup();
  }
});

test("T29-08 corrupted central directory falls back to file size and is not cached", async () => {
  const tmp = makeTempDir("moon-warc-t29-cd-");
  try {
    const payload = Buffer.alloc(4096, 0x68);
    const entry = { name: "archive/part-00001.warc.gz", data: gzipSync(payload) };
    for (const corruptCentral of ["signature", "truncate", "trailing"]) {
      const bytes = buildZip([entry], { corruptCentral });
      const filePath = path.join(tmp.dir, `${corruptCentral}.wacz`);
      writeFileSync(filePath, bytes);
      const fileSize = bytes.length;
      const budget = new DecompressionBudget(fileSize);
      assert.equal(await budget.consume("scope", corruptCentral, filePath, "wacz"), fileSize, corruptCentral);
      await assertLimitExceeded(
        () => budget.consume("scope", corruptCentral, filePath, "wacz"),
        fileSize,
        fileSize + 1,
      );
      const tinyBudget = new DecompressionBudget(fileSize - 1);
      await assertLimitExceeded(
        () => tinyBudget.consume("scope", corruptCentral, filePath, "wacz"),
        fileSize - 1,
        fileSize,
      );
    }
  } finally {
    tmp.cleanup();
  }
});

test("T29-09 corrupted local headers and out-of-bounds entries fall back to file size", async () => {
  const tmp = makeTempDir("moon-warc-t29-local-");
  try {
    const payload = Buffer.alloc(4096, 0x69);
    const entry = { name: "archive/part-00001.warc.gz", data: gzipSync(payload) };
    const base = buildZip([entry]);
    const storeEntry = { name: "index/index.cdx", data: Buffer.from("x".repeat(500)) };
    const badSignature = Buffer.from(base);
    badSignature.writeUInt32LE(0xdeadbeef, 0);
    const cases = [
      ["offset-beyond-eof", buildZip([entry], { localOffsetOverride: base.length + 1024 })],
      ["size-beyond-eof", buildZip([entry], { compressedSizeOverride: 0x7fffffff })],
      ["store-size-beyond-eof", buildZip([storeEntry], { compressedSizeOverride: 0x7fffffff })],
      ["bad-local-signature", badSignature],
    ];
    for (const [label, bytes] of cases) {
      const filePath = path.join(tmp.dir, `${label}.wacz`);
      writeFileSync(filePath, bytes);
      const size = bytes.length;
      const budget = new DecompressionBudget(size);
      assert.equal(await budget.consume("scope", label, filePath, "wacz"), size, label);
      const tinyBudget = new DecompressionBudget(size - 1);
      await assertLimitExceeded(
        () => tinyBudget.consume("scope", label, filePath, "wacz"),
        size - 1,
        size,
      );
    }
  } finally {
    tmp.cleanup();
  }
});

test("T29-10 decompression budget accumulates across calls, resources, and scopes", async () => {
  const tmp = makeTempDir("moon-warc-t29-cumulative-");
  try {
    const a = Buffer.alloc(1000, 0x6a);
    const b = Buffer.alloc(1500, 0x6b);
    const pathA = path.join(tmp.dir, "a.warc.gz");
    const pathB = path.join(tmp.dir, "b.warc.gz");
    writeFileSync(pathA, gzipSync(a));
    writeFileSync(pathB, gzipSync(b));

    const sameBudget = new DecompressionBudget(2000);
    assert.equal(await sameBudget.consume("scope", "res", pathA, "gzip"), 1000);
    assert.equal(await sameBudget.consume("scope", "res", pathA, "gzip"), 1000);
    await assertLimitExceeded(() => sameBudget.consume("scope", "res", pathA, "gzip"), 2000, 2001);

    const crossFileBudget = new DecompressionBudget(2500);
    assert.equal(await crossFileBudget.consume("scope", "res", pathA, "gzip"), 1000);
    assert.equal(await crossFileBudget.consume("scope", "res", pathB, "gzip"), 1500);
    await assertLimitExceeded(() => crossFileBudget.consume("scope", "res", pathA, "gzip"), 2500, 2501);

    const partialBudget = new DecompressionBudget(1500);
    assert.equal(await partialBudget.consume("scope", "res", pathA, "gzip"), 1000);
    await assertLimitExceeded(() => partialBudget.consume("scope", "res", pathB, "gzip"), 1500, 1501);

    const resourceBudget = new DecompressionBudget(1000);
    assert.equal(await resourceBudget.consume("scope", "res1", pathA, "gzip"), 1000);
    assert.equal(await resourceBudget.consume("scope", "res2", pathA, "gzip"), 1000);
    await assertLimitExceeded(() => resourceBudget.consume("scope", "res2", pathA, "gzip"), 1000, 1001);

    const scopeBudget = new DecompressionBudget(1000);
    assert.equal(await scopeBudget.consume("scope1", "res", pathA, "gzip"), 1000);
    assert.equal(await scopeBudget.consume("scope2", "res", pathA, "gzip"), 1000);

    const warcPath = path.join(tmp.dir, "plain.warc");
    writeFileSync(warcPath, Buffer.alloc(1000, 0x6c));
    const warcBudget = new DecompressionBudget(1000);
    assert.equal(await warcBudget.consume("scope", "warc", warcPath, "warc"), 1000);
    await assertLimitExceeded(() => warcBudget.consume("scope", "warc", warcPath, "warc"), 1000, 1001);
  } finally {
    tmp.cleanup();
  }
});

test("T29-11 AbortSignal cancellation returns E_BUDGET_EXCEEDED without charging the budget", async () => {
  const tmp = makeTempDir("moon-warc-t29-abort-");
  try {
    const payload = Buffer.alloc(1024, 0x6d);
    const gzPath = path.join(tmp.dir, "abort.warc.gz");
    writeFileSync(gzPath, gzipSync(payload));
    const warcPath = path.join(tmp.dir, "abort.warc");
    writeFileSync(warcPath, payload);
    const waczPath = path.join(tmp.dir, "abort.wacz");
    writeFileSync(waczPath, buildZip([{ name: "archive/abort.warc.gz", data: gzipSync(payload) }]));

    const preAborted = new AbortController();
    preAborted.abort();
    const preBudget = new DecompressionBudget(payload.length);
    await assertCancelled(() => preBudget.consume("scope", "gz", gzPath, "gzip", { signal: preAborted.signal }));
    await assertCancelled(() => preBudget.consume("scope", "warc", warcPath, "warc", { signal: preAborted.signal }));
    await assertCancelled(() => preBudget.consume("scope", "wacz", waczPath, "wacz", { signal: preAborted.signal }));
    assert.equal(await preBudget.consume("scope", "gz", gzPath, "gzip"), payload.length);

    const cachedBudget = new DecompressionBudget(payload.length);
    assert.equal(await cachedBudget.consume("scope", "gz", gzPath, "gzip"), payload.length);
    await assertCancelled(() =>
      cachedBudget.consume("scope", "gz", gzPath, "gzip", { signal: preAborted.signal }),
    );

    const largePayload = Buffer.alloc(16 * 1024 * 1024, 0x6e);
    const largePath = path.join(tmp.dir, "large.warc.gz");
    writeFileSync(largePath, gzipSync(largePayload));
    const midController = new AbortController();
    const midBudget = new DecompressionBudget(largePayload.length);
    const pending = midBudget.consume("scope", "large", largePath, "gzip", { signal: midController.signal });
    midController.abort();
    await assertCancelled(() => pending);
    assert.equal(await midBudget.consume("scope", "large", largePath, "gzip"), largePayload.length);

    const waczController = new AbortController();
    const waczBudget = new DecompressionBudget(payload.length);
    const waczPending = waczBudget.consume("scope", "wacz", waczPath, "wacz", { signal: waczController.signal });
    waczController.abort();
    await assertCancelled(() => waczPending);
    assert.equal(await waczBudget.consume("scope", "wacz", waczPath, "wacz"), payload.length);
  } finally {
    tmp.cleanup();
  }
});

test("T29-12 WACZ with a corrupt gzip entry falls back to file size", async () => {
  const tmp = makeTempDir("moon-warc-t29-corrupt-entry-");
  try {
    const bytes = buildZip([{ name: "archive/corrupt.warc.gz", data: Buffer.from("not a gzip stream") }]);
    const filePath = path.join(tmp.dir, "corrupt-entry.wacz");
    writeFileSync(filePath, bytes);
    const fileSize = bytes.length;
    const budget = new DecompressionBudget(fileSize);
    assert.equal(await budget.consume("scope", "arc", filePath, "wacz"), fileSize);
    await assertLimitExceeded(
      () => budget.consume("scope", "arc", filePath, "wacz"),
      fileSize,
      fileSize + 1,
    );
  } finally {
    tmp.cleanup();
  }
});

test("AUD-09 SSRF IPv4 classifier covers special-purpose ranges and malformed literals", () => {
  const blocked = [
    ["127.0.0.1", "loopback"],
    ["127.255.255.254", "loopback"],
    ["169.254.169.254", "link_local"],
    ["169.254.0.1", "link_local"],
    ["0.0.0.0", "private_ip"],
    ["10.0.0.1", "private_ip"],
    ["172.16.0.1", "private_ip"],
    ["172.31.255.255", "private_ip"],
    ["192.168.1.1", "private_ip"],
    ["100.64.0.1", "private_ip"],
    ["100.127.255.255", "private_ip"],
    ["224.0.0.1", "private_ip"],
    ["239.255.255.255", "private_ip"],
    ["240.0.0.1", "private_ip"],
    ["255.255.255.255", "private_ip"],
    ["192.0.0.1", "private_ip"],
    ["192.0.2.1", "private_ip"],
    ["192.31.196.1", "private_ip"],
    ["192.52.193.1", "private_ip"],
    ["192.88.99.1", "private_ip"],
    ["192.175.48.1", "private_ip"],
    ["198.18.0.1", "private_ip"],
    ["198.19.255.255", "private_ip"],
    ["198.51.100.1", "private_ip"],
    ["203.0.113.1", "private_ip"],
  ];
  for (const [ip, reason] of blocked) {
    assert.equal(classifyIp(ip), reason, ip);
  }
  for (const ip of [
    "8.8.8.8",
    "1.1.1.1",
    "93.184.216.34",
    "172.15.255.255",
    "172.32.0.1",
    "100.63.255.255",
    "100.128.0.1",
    "192.0.1.1",
    "192.0.3.1",
    "198.20.0.1",
    "198.51.99.1",
    "203.0.112.1",
    "223.255.255.255",
  ]) {
    assert.equal(classifyIp(ip), null, ip);
  }
  for (const malformed of [
    "",
    "not-an-ip",
    "1..2.3",
    "8.8.8.8 ",
    " 8.8.8.8",
    "010.0.0.1",
    "08.8.8.8",
    "0x7f.0.0.1",
    "8.8.8",
    "8.8.8.8.8",
    "256.0.0.1",
    "8.8.8.-1",
    "8.8.8.a",
  ]) {
    assert.equal(classifyIp(malformed), "private_ip", JSON.stringify(malformed));
  }
  for (const malformed of ["1..2.3", "8.8.8.8 ", "010.0.0.1", "08.8.8.8", "0x7f.0.0.1", "256.0.0.1"]) {
    assert.equal(classifyIpv4(malformed), "private_ip", JSON.stringify(malformed));
  }
});

test("AUD-09 SSRF IPv6 classifier covers special-purpose, transition, and mapped boundaries", () => {
  const blocked = [
    ["::1", "loopback"],
    ["0:0:0:0:0:0:0:1", "loopback"],
    ["fe80::1", "link_local"],
    ["febf::1", "link_local"],
    ["fe80::1%eth0", "link_local"],
    ["::", "private_ip"],
    ["::0.0.0.0", "private_ip"],
    ["::127.0.0.1", "private_ip"],
    ["::7f00:1", "private_ip"],
    ["::ffff:127.0.0.1", "private_ip"],
    ["::ffff:10.0.0.1", "private_ip"],
    ["::ffff:169.254.169.254", "private_ip"],
    ["::ffff:192.168.1.1", "private_ip"],
    ["::ffff:0.0.0.0", "private_ip"],
    ["::ffff:255.255.255.255", "private_ip"],
    ["::ffff:0:127.0.0.1", "private_ip"],
    ["::ffff:0:8.8.8.8", "private_ip"],
    ["64:ff9b::7f00:1", "private_ip"],
    ["64:ff9b::a9fe:a9fe", "private_ip"],
    ["64:ff9b::8.8.8.8", "private_ip"],
    ["64:ff9b:1::1", "private_ip"],
    ["100::1", "private_ip"],
    ["2001::1", "private_ip"],
    ["2001:0:4136:e378:8000:63bf:3fff:fdd2", "private_ip"],
    ["2001:1::1", "private_ip"],
    ["2001:2::1", "private_ip"],
    ["2001:3::1", "private_ip"],
    ["2001:4:112::1", "private_ip"],
    ["2001:10::1", "private_ip"],
    ["2001:20::1", "private_ip"],
    ["2001:30::1", "private_ip"],
    ["2001:db8::1", "private_ip"],
    ["2002:7f00:1::", "private_ip"],
    ["2002:808:808::", "private_ip"],
    ["3fff::1", "private_ip"],
    ["5f00::1", "private_ip"],
    ["fc00::1", "private_ip"],
    ["fd12::1", "private_ip"],
    ["fec0::1", "private_ip"],
    ["ff02::1", "private_ip"],
    ["ff00::1", "private_ip"],
  ];
  for (const [ip, reason] of blocked) {
    assert.equal(classifyIp(ip), reason, ip);
  }
  for (const ip of [
    "2001:4860:4860::8888",
    "2606:4700:4700::1111",
    "::ffff:8.8.8.8",
    "::ffff:1.1.1.1",
    "2001:200::1",
    "2001:db9::1",
    "3fff:1000::1",
    "5f01::1",
    "fe7f::1",
  ]) {
    assert.equal(classifyIp(ip), null, ip);
  }
  for (const malformed of ["", "not-an-ip", "1:2:3:4:5:6:7:8:9", "::1::2", "1:2:3:4:5:6:7:8::", "::gg", "1.2.3"]) {
    assert.equal(classifyIp(malformed), "private_ip", JSON.stringify(malformed));
  }
});

test("AUD-09 path jail helpers enforce root boundaries, path shape, and file type", async () => {
  assert.equal(isInsideRoot("/root/a/x.warc", "/root/a"), true);
  assert.equal(isInsideRoot("/root/a", "/root/a"), true);
  assert.equal(isInsideRoot("/root/a/..hidden.warc", "/root/a"), true);
  assert.equal(isInsideRoot("/root/a/sub/..x", "/root/a"), true);
  assert.equal(isInsideRoot("/root/a/x.warc", "/root/a/"), true);
  assert.equal(isInsideRoot("/root/ab/x.warc", "/root/a"), false);
  assert.equal(isInsideRoot("/root/a/../b/x.warc", "/root/a"), false);
  assert.equal(isInsideRoot("/root/a/..", "/root/a"), false);
  assert.equal(isInsideRoot("/root/b/x.warc", "/root/a"), false);

  for (const valid of [
    "inside.warc",
    "sub/dir/inside.warc",
    "..hidden.warc",
    "a..b/c.warc",
    "-leading-dash.warc",
    "~",
    "~/x.warc",
    "a".repeat(4096),
  ]) {
    assert.doesNotThrow(() => validatePathShape(valid, 1), valid.slice(0, 32));
  }
  for (const invalid of ["", "a".repeat(4097), "bad\0path", "bad\npath", "bad\tpath", "bad\u001fpath", "bad\u007fpath"]) {
    assert.throws(
      () => validatePathShape(invalid, 1),
      (err) => err.code === "E_INVALID_ARGUMENT",
      JSON.stringify(invalid.slice(0, 16)),
    );
  }
  for (const outside of [
    "../escape.warc",
    "a/../b.warc",
    "a/..",
    "..",
    "a\\..\\b.warc",
    "C:\\x.warc",
    "c:x.warc",
    "\\\\server\\share\\x.warc",
    "//server/share/x.warc",
    "\\\\?\\C:\\x.warc",
  ]) {
    assert.throws(
      () => validatePathShape(outside, 2),
      (err) => err.code === "E_PATH_OUTSIDE_ROOT" && err.details?.root_count === 2,
      outside,
    );
  }

  assert.equal(resolveArchivePath("~/archive.wacz", "/tmp/base"), path.join(os.homedir(), "archive.wacz"));
  assert.equal(resolveArchivePath("~", "/tmp/base"), os.homedir());
  assert.equal(resolveArchivePath("~user/x.warc", "/tmp/base"), path.resolve("/tmp/base", "~user/x.warc"));
  assert.equal(resolveArchivePath("foo/~/bar.warc", "/tmp/base"), path.resolve("/tmp/base", "foo/~/bar.warc"));
  assert.throws(() => resolveArchivePath("bad\npath.warc", "/tmp/base"), (err) => err.code === "E_INVALID_ARGUMENT");

  const tmp = makeTempDir("moon-warc-t28-jail-");
  try {
    const root = path.join(tmp.dir, "root");
    const sibling = path.join(tmp.dir, "root-other");
    const outsideDir = path.join(tmp.dir, "outside");
    mkdirSync(root, { recursive: true });
    mkdirSync(sibling, { recursive: true });
    mkdirSync(outsideDir, { recursive: true });
    const warcBytes = "WARC/1.1\r\n";
    const inside = path.join(root, "inside.warc");
    const hidden = path.join(root, "..hidden.warc");
    const outside = path.join(outsideDir, "outside.warc");
    const siblingFile = path.join(sibling, "sibling.warc");
    writeFileSync(inside, warcBytes);
    writeFileSync(hidden, warcBytes);
    writeFileSync(outside, warcBytes);
    writeFileSync(siblingFile, warcBytes);
    const linkInside = path.join(root, "link-inside.warc");
    fs.symlinkSync(inside, linkInside);
    const linkEscape = path.join(root, "escape.warc");
    fs.symlinkSync(outside, linkEscape);
    const linkChain1 = path.join(root, "chain1.warc");
    const linkChain2 = path.join(root, "chain2.warc");
    fs.symlinkSync(linkChain2, linkChain1);
    fs.symlinkSync(outside, linkChain2);
    const linkDir = path.join(root, "dir-link");
    fs.symlinkSync(outsideDir, linkDir);
    const loopA = path.join(root, "loop-a.warc");
    const loopB = path.join(root, "loop-b.warc");
    fs.symlinkSync(loopB, loopA);
    fs.symlinkSync(loopA, loopB);

    const ok = await resolveJailedPath(inside, { roots: [root], cwd: tmp.dir });
    assert.equal(ok.resolvedPath, fs.realpathSync(inside));
    assert.equal(ok.sizeBytes, Buffer.byteLength(warcBytes));
    const rel = await resolveJailedPath("inside.warc", { roots: [root], cwd: root });
    assert.equal(rel.resolvedPath, fs.realpathSync(inside));
    const hiddenRes = await resolveJailedPath(hidden, { roots: [root], cwd: tmp.dir });
    assert.equal(hiddenRes.resolvedPath, fs.realpathSync(hidden));
    const linkRes = await resolveJailedPath(linkInside, { roots: [root], cwd: tmp.dir });
    assert.equal(linkRes.resolvedPath, fs.realpathSync(inside));
    const multi = await resolveJailedPath(siblingFile, { roots: [root, sibling], cwd: tmp.dir });
    assert.equal(multi.resolvedPath, fs.realpathSync(siblingFile));

    const expectError = async (input, code, details = {}) => {
      await assert.rejects(resolveJailedPath(input, { roots: [root], cwd: tmp.dir }), (err) => {
        assert.equal(err.code, code, `${input}: ${err.code} ${err.message}`);
        for (const [key, value] of Object.entries(details)) {
          assert.equal(err.details?.[key], value, `${input}: details.${key}`);
        }
        return true;
      });
    };
    await expectError(outside, "E_PATH_OUTSIDE_ROOT", { root_count: 1 });
    await expectError(siblingFile, "E_PATH_OUTSIDE_ROOT", { root_count: 1 });
    await expectError(linkEscape, "E_PATH_OUTSIDE_ROOT", { root_count: 1 });
    await expectError(linkChain1, "E_PATH_OUTSIDE_ROOT", { root_count: 1 });
    await expectError(`${root}/../outside/outside.warc`, "E_PATH_OUTSIDE_ROOT", { root_count: 1 });
    await expectError("sub/../inside.warc", "E_PATH_OUTSIDE_ROOT", { root_count: 1 });
    await expectError("C:\\Windows\\win.ini", "E_PATH_OUTSIDE_ROOT", { root_count: 1 });
    await expectError("\\\\server\\share\\x.warc", "E_PATH_OUTSIDE_ROOT", { root_count: 1 });
    await expectError(`${inside}\0.warc`, "E_INVALID_ARGUMENT");
    await expectError(`${inside}\n.warc`, "E_INVALID_ARGUMENT");
    await expectError("a".repeat(4097), "E_INVALID_ARGUMENT");
    await expectError(root, "E_PATH_NOT_FOUND", { reason: "not_regular_file" });
    await expectError(linkDir, "E_PATH_NOT_FOUND", { reason: "not_regular_file" });
    await expectError(path.join(root, "missing.warc"), "E_PATH_NOT_FOUND", { basename: "missing.warc" });
    await expectError(loopA, "E_INVALID_ARGUMENT", { reason: "invalid_path" });
    const fifo = path.join(root, "pipe.warc");
    if (spawnSync("mkfifo", [fifo]).status === 0) {
      await expectError(fifo, "E_PATH_NOT_FOUND", { reason: "not_regular_file" });
    }
    await assert.rejects(
      resolveJailedPath("~", { roots: [os.homedir()], cwd: tmp.dir }),
      (err) => err.code === "E_PATH_NOT_FOUND" && err.details?.reason === "not_regular_file",
    );
  } finally {
    tmp.cleanup();
  }
});
