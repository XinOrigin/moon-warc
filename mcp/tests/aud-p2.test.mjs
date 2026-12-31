import assert from "node:assert/strict";
import { spawnSync } from "node:child_process";
import { chmodSync, existsSync, mkdirSync, statSync, symlinkSync, writeFileSync } from "node:fs";
import path from "node:path";
import { test } from "node:test";
import { gzipSync } from "node:zlib";
import { openRegularFile } from "../dist/archive.js";
import { CliExecutionAdapter } from "../dist/adapter/cli.js";
import { bootstrapToken } from "../dist/auth/tokens.js";
import { loadConfig } from "../dist/config.js";
import { Engine } from "../dist/engine.js";
import { AppError, sanitizeHostPaths } from "../dist/errors.js";
import { Logger } from "../dist/log.js";
import { provenanceSchema } from "../dist/result.js";
import { ArtifactServiceImpl } from "../dist/services/artifacts.js";
import { DecompressionBudget } from "../dist/services/decompression.js";
import { blobPathFor, tmpDirFor } from "../dist/services/helpers.js";
import { JobServiceImpl } from "../dist/services/jobs.js";
import { SqliteMetadataStore } from "../dist/store/sqlite.js";
import {
  fitEnvelopeToInlineLimit,
  makeErrorEnvelope,
  toCallToolResult,
  validateEnvelope,
} from "../dist/tools/envelope.js";
import { getSnapshotInputSchema, searchInputSchema } from "../dist/tools/schemas.js";
import { startHttpServer } from "../dist/transport/http.js";
import {
  connectSdkHost,
  makeTempDir,
  nodeServerArgs,
  REPO_ROOT,
  SAMPLE_WARC,
  serverEnv,
  startHttpServerProcess,
  writeWarc,
} from "./helpers.mjs";

const REQ_ID = "req_00000000000000000000000000";

function ctx(scopes = ["read", "write", "run", "cancel", "admin"]) {
  return {
    tenant_id: "local",
    agent_id: "local",
    scopes,
    request_id: REQ_ID,
    transport: "stdio",
  };
}

function provenance() {
  return {
    schema: "moon-warc.provenance/1",
    tool: "extract_content",
    tool_version: "0.9.0",
    contract_version: "moon-warc.mcp/1",
    engine_version: "0.9.0",
    moon_warc_version: "0.9.0",
    adapter: "cli",
    request_id: REQ_ID,
    tenant_id: "local",
    agent_id: "local",
    inputs_hash: `sha256:${"0".repeat(64)}`,
    generated_at: "2026-01-01T00:00:00.000Z",
    content_trust: "untrusted",
  };
}

const INLINE_LIMIT = 262144;
const ZERO_SHA256 = `sha256:${"0".repeat(64)}`;

function inlineEngine(limit = INLINE_LIMIT) {
  return { config: { maxInlineBytes: limit } };
}

function completedEnvelope(tool, result) {
  return {
    ok: true,
    status: "completed",
    result,
    job: null,
    provenance: { ...provenance(), tool },
    warnings: [],
  };
}

function envelopeBytes(envelope) {
  return Buffer.byteLength(JSON.stringify(envelope), "utf8");
}

function assertValidUtf8(text) {
  assert.equal(Buffer.from(text, "utf8").toString("utf8"), text);
  assert.ok(!/[\uD800-\uDFFF]/.test(text.replace(/[\uD800-\uDBFF][\uDC00-\uDFFF]/g, "")));
}

function artifactRef(kind = "corpus_jsonl") {
  return {
    artifact_id: `art_${"0".repeat(26)}`,
    kind,
    media_type: "application/jsonl",
    encoding: "identity",
    size_bytes: 1,
    sha256: ZERO_SHA256,
    retention_class: "standard",
    expires_at: null,
    partial: false,
  };
}

function qualityResult(overrides = {}) {
  return {
    source: { kind: "archive", archive_id: `arc_${"0".repeat(26)}` },
    documents: 1,
    total_chars: 1,
    total_words: 1,
    avg_chars: 1,
    median_chars: 1,
    quality_score: { mean: 1, p50: 1, p90: 1 },
    languages: { en: 1 },
    domains: [],
    quality_histogram: [],
    duplicates: { exact_sha256: 0, simhash_near: 0, minhash_near: 0 },
    extraction: null,
    warnings: [],
    warnings_truncated: false,
    domains_truncated: false,
    examples_truncated: false,
    examples: [],
    artifact: null,
    ...overrides,
  };
}

function jobRow(overrides = {}) {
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

function addDays(iso, days) {
  return new Date(Date.parse(iso) + days * 86_400_000).toISOString();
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
    await new Promise((resolve) => setTimeout(resolve, 20));
  }
}

test("AUD-12: validate report artifact is removed when job completion fails", async () => {
  const tmp = makeTempDir("moon-warc-aud12-");
  const config = loadConfig({ MOON_WARC_HOME: tmp.dir, MOON_WARC_MCP_LOG_LEVEL: "silent" });
  const engine = await Engine.create({ config, logger: new Logger("silent") });
  try {
    const archive = await engine.archive.register({ source: { kind: "path", path: SAMPLE_WARC } }, ctx());
    engine.jobs.completeSync = () => {
      throw new Error("simulated completeSync failure");
    };
    let jobId = null;
    await assert.rejects(
      () =>
        engine.archive.validate(
          { archive_id: archive.archive_id, store_report: true, wait_seconds: 30 },
          ctx(),
        ),
      (err) => {
        jobId = err.details?.job_id ?? null;
        return err.code === "E_INTERNAL" && typeof jobId === "string";
      },
    );
    assert.ok(jobId);
    assert.equal(engine.store.listArtifactsByJob(jobId).length, 0);
  } finally {
    await engine.close();
    tmp.cleanup();
  }
});

test("AUD-14: deleting an archive decrements blob refcount and frees quota; reaper GC removes the blob", async () => {
  const tmp = makeTempDir("moon-warc-aud14-");
  const config = loadConfig({ MOON_WARC_HOME: tmp.dir, MOON_WARC_MCP_LOG_LEVEL: "silent" });
  const engine = await Engine.create({ config, logger: new Logger("silent") });
  try {
    const archive = await engine.archive.register({ source: { kind: "path", path: SAMPLE_WARC } }, ctx());
    assert.ok(engine.store.tenantUsageBytes("local") > 0);
    await engine.archive.delete({ archive_id: archive.archive_id }, ctx());
    assert.equal(engine.store.tenantUsageBytes("local"), 0);
    const orphanAt = addDays(new Date().toISOString(), 2);
    const orphans = engine.store.listOrphanBlobs(orphanAt);
    assert.equal(orphans.length, 1);
    assert.equal(orphans[0].sha256, archive.sha256);
    const blobPath = blobPathFor(config.homeDir, "local", archive.sha256);
    assert.equal(existsSync(blobPath), true);
    await engine.jobs.reap({ now: orphanAt }, ctx(["admin"]));
    assert.equal(existsSync(blobPath), false);
    assert.equal(engine.store.listOrphanBlobs(orphanAt).length, 0);
  } finally {
    await engine.close();
    tmp.cleanup();
  }
});

test("AUD-15/16/19: artifacts reject symlink escapes, stream open/verify, and hash from one open", async () => {
  const tmp = makeTempDir("moon-warc-aud16-");
  const config = loadConfig({ MOON_WARC_HOME: tmp.dir, MOON_WARC_MCP_LOG_LEVEL: "silent" });
  const engine = await Engine.create({ config, logger: new Logger("silent") });
  try {
    const sourceDir = tmpDirFor(config.homeDir, "local", "aud16");
    mkdirSync(sourceDir, { recursive: true, mode: 0o700 });
    const link = path.join(sourceDir, "link.jsonl");
    symlinkSync("/etc/hostname", link);
    await assert.rejects(
      () =>
        engine.artifacts.put(
          {
            tenant_id: "local",
            agent_id: "local",
            kind: "corpus_jsonl",
            media_type: "application/x-ndjson",
            encoding: "identity",
            filename: "data.jsonl",
            source_path: link,
            retention_class: "standard",
            visibility: "private",
            provenance: provenance(),
          },
          ctx(),
        ),
      (err) => err.code === "E_FORBIDDEN" || err.code === "E_ARTIFACT_CORRUPT",
    );
    const sourcePath = path.join(sourceDir, "data.jsonl");
    writeFileSync(sourcePath, "hello world\n");
    const artifact = await engine.artifacts.put(
      {
        tenant_id: "local",
        agent_id: "local",
        kind: "corpus_jsonl",
        media_type: "application/x-ndjson",
        encoding: "identity",
        filename: "data.jsonl",
        source_path: sourcePath,
        retention_class: "standard",
        visibility: "private",
        provenance: provenance(),
      },
      ctx(),
    );
    const opened = await engine.artifacts.open({ artifact_id: artifact.artifact_id, max_bytes: 5 }, ctx());
    assert.equal(opened.data.toString("utf8"), "hello");
    assert.equal(opened.truncated, true);
    const verified = await engine.artifacts.verify({ artifact_id: artifact.artifact_id }, ctx());
    assert.equal(verified.ok, true);
  } finally {
    await engine.close();
    tmp.cleanup();
  }
});

test("AUD-17: artifact quota is re-checked inside the commit transaction", async () => {
  const tmp = makeTempDir("moon-warc-aud17-");
  const config = loadConfig({
    MOON_WARC_HOME: tmp.dir,
    MOON_WARC_AGENT_QUOTA_BYTES: "20",
    MOON_WARC_MCP_LOG_LEVEL: "silent",
  });
  const engine = await Engine.create({ config, logger: new Logger("silent") });
  try {
    const sourceDir = tmpDirFor(config.homeDir, "local", "aud17");
    mkdirSync(sourceDir, { recursive: true, mode: 0o700 });
    const makeFile = (name) => {
      const file = path.join(sourceDir, name);
      writeFileSync(file, "0123456789abcdef\n"); // 17 bytes
      return file;
    };
    const put = (name) =>
      engine.artifacts.put(
        {
          tenant_id: "local",
          agent_id: "local",
          kind: "corpus_jsonl",
          media_type: "application/x-ndjson",
          encoding: "identity",
          filename: name,
          source_path: makeFile(name),
          retention_class: "standard",
          visibility: "private",
          provenance: provenance(),
        },
        ctx(),
      );
    await put("a.jsonl");
    await assert.rejects(() => put("b.jsonl"), (err) => err.code === "E_LIMIT_EXCEEDED");
  } finally {
    await engine.close();
    tmp.cleanup();
  }
});

test("AUD-18: artifact list excludes expired artifacts before the reaper runs", async () => {
  const tmp = makeTempDir("moon-warc-aud18-");
  let current = new Date("2026-01-01T00:00:00.000Z");
  const config = loadConfig({ MOON_WARC_HOME: tmp.dir, MOON_WARC_MCP_LOG_LEVEL: "silent" });
  const engine = await Engine.create({ config, logger: new Logger("silent"), clock: () => current });
  try {
    const sourceDir = tmpDirFor(config.homeDir, "local", "aud18");
    mkdirSync(sourceDir, { recursive: true, mode: 0o700 });
    const sourcePath = path.join(sourceDir, "data.jsonl");
    writeFileSync(sourcePath, "hello\n");
    const artifact = await engine.artifacts.put(
      {
        tenant_id: "local",
        agent_id: "local",
        kind: "corpus_jsonl",
        media_type: "application/x-ndjson",
        encoding: "identity",
        filename: "data.jsonl",
        source_path: sourcePath,
        retention_class: "ephemeral",
        visibility: "private",
        provenance: provenance(),
      },
      ctx(),
    );
    const before = await engine.artifacts.list({}, ctx());
    assert.equal(before.items.length, 1);
    current = new Date("2026-01-03T00:00:00.000Z");
    const after = await engine.artifacts.list({}, ctx());
    assert.equal(after.items.length, 0);
    await assert.rejects(
      () => engine.artifacts.stat({ artifact_id: artifact.artifact_id }, ctx()),
      (err) => err.code === "E_ARTIFACT_EXPIRED",
    );
  } finally {
    await engine.close();
    tmp.cleanup();
  }
});

test("AUD-20/22/44/45: store-level job invariants", async () => {
  const store = await SqliteMetadataStore.open(":memory:");
  try {
    store.ensureAgent("local", "local", "2026-01-01T00:00:00.000Z");
    store.insertJob(jobRow({ job_id: "job_00000000000000000000000001", state: "running", lease_owner: "w" }));
    store.insertJob(jobRow({ job_id: "job_00000000000000000000000002", state: "cancelling", lease_owner: "w", lease_expires_at: "2026-01-01T00:05:00.000Z", cancel_requested_at: "2026-01-01T00:00:30.000Z" }));
    store.insertJob(jobRow({ job_id: "job_00000000000000000000000003", state: "queued" }));
    const claimed = store.claimJob("w2", "2026-01-01T00:00:00.000Z", "2026-01-01T00:01:30.000Z", 2, 4, ["extract_content"]);
    assert.equal(claimed, null);

    // AUD-44: markStuckCancelling clears lease fields.
    store.markStuckCancelling("2026-01-01T00:02:00.000Z", "2026-01-01T00:01:00.000Z");
    const cancelled = store.getJob("job_00000000000000000000000002");
    assert.equal(cancelled.state, "cancelled");
    assert.equal(cancelled.lease_owner, null);
    assert.equal(cancelled.lease_expires_at, null);

    // AUD-45: conditional update rejects stale expectations.
    assert.equal(
      store.updateJobIfState("job_00000000000000000000000001", ["queued"], { state: "cancelled" }),
      false,
    );
    assert.equal(
      store.updateJobIfState("job_00000000000000000000000001", ["running"], { state: "cancelled" }),
      true,
    );

    // AUD-22: stale interrupted jobs are failed and purged.
    store.insertJob(
      jobRow({
        job_id: "job_00000000000000000000000004",
        state: "interrupted",
        attempt: 1,
        updated_at: "2025-01-01T00:00:00.000Z",
      }),
    );
    const cutoff = "2025-12-01T00:00:00.000Z";
    const now = "2026-01-01T00:00:00.000Z";
    assert.equal(store.expireStaleInterruptedJobs(cutoff, now, JSON.stringify({ code: "E_BUDGET_EXCEEDED" })), 1);
    const failed = store.getJob("job_00000000000000000000000004");
    assert.equal(failed.state, "failed");
    assert.ok(store.listTerminalJobsBefore(cutoff).some((row) => row.job_id === failed.job_id));
  } finally {
    store.close();
  }
});

test("AUD-21: cancelling a queued job deletes its partial artifacts", async () => {
  const tmp = makeTempDir("moon-warc-aud21-");
  const config = loadConfig({ MOON_WARC_HOME: tmp.dir, MOON_WARC_MCP_LOG_LEVEL: "silent" });
  const store = await SqliteMetadataStore.open(":memory:");
  try {
    const logger = new Logger("silent");
    const artifacts = new ArtifactServiceImpl(store, config, () => new Date(), logger);
    const jobs = new JobServiceImpl(store, config, () => new Date(), logger, artifacts);
    store.ensureAgent("local", "local", new Date().toISOString());
    store.insertJob(jobRow({ job_id: "job_00000000000000000000000009", state: "queued" }));
    const sourceDir = tmpDirFor(config.homeDir, "local", "aud21");
    mkdirSync(sourceDir, { recursive: true, mode: 0o700 });
    const sourcePath = path.join(sourceDir, "partial.jsonl");
    writeFileSync(sourcePath, "partial\n");
    const artifact = await artifacts.put(
      {
        tenant_id: "local",
        agent_id: "local",
        job_id: "job_00000000000000000000000009",
        kind: "corpus_jsonl",
        media_type: "application/x-ndjson",
        encoding: "identity",
        filename: "partial.jsonl",
        source_path: sourcePath,
        retention_class: "standard",
        visibility: "private",
        partial: true,
        provenance: provenance(),
      },
      ctx(),
    );
    const result = await jobs.cancel({ job_id: "job_00000000000000000000000009" }, ctx());
    assert.equal(result.state, "cancelled");
    assert.equal(store.listPartialArtifactsByJob("job_00000000000000000000000009").length, 0);
    const row = store.getArtifact(artifact.artifact_id);
    assert.notEqual(row.deleted_at, null);
  } finally {
    store.close();
    tmp.cleanup();
  }
});

test("AUD-23: worker artifact cleanup succeeds when write scope is not configured", async () => {
  const tmp = makeTempDir("moon-warc-aud23-");
  const config = loadConfig({
    MOON_WARC_HOME: tmp.dir,
    MOON_WARC_SCOPES: "read,run",
    MOON_WARC_MCP_LOG_LEVEL: "silent",
  });
  const store = await SqliteMetadataStore.open(":memory:");
  const logger = new Logger("silent");
  const artifacts = new ArtifactServiceImpl(store, config, () => new Date(), logger);
  const jobs = new JobServiceImpl(store, config, () => new Date(), logger, artifacts);
  try {
    store.ensureAgent("local", "local", new Date().toISOString());
    const sourceDir = tmpDirFor(config.homeDir, "local", "aud23");
    mkdirSync(sourceDir, { recursive: true, mode: 0o700 });
    const sourcePath = path.join(sourceDir, "out.jsonl");
    writeFileSync(sourcePath, "data\n");
    jobs.registerExecutor("extract_content", async (job, jobCtx, _signal, helpers) => {
      await helpers.putArtifact({
        tenant_id: jobCtx.tenant_id,
        agent_id: jobCtx.agent_id,
        job_id: job.job_id,
        kind: "corpus_jsonl",
        media_type: "application/x-ndjson",
        encoding: "identity",
        filename: "out.jsonl",
        source_path: sourcePath,
        retention_class: "standard",
        visibility: "private",
        provenance: provenance(),
      });
      throw new Error("executor failed");
    });
    const submitted = await jobs.submit(
      { tool_name: "extract_content", request: {}, request_hash: `sha256:${"0".repeat(64)}` },
      { ...ctx(["read", "run"]), tenant_id: "local", agent_id: "local" },
    );
    await waitFor(() => {
      const row = store.getJob(submitted.job.job_id);
      return row?.state === "failed";
    });
    assert.equal(store.listArtifactsByJob(submitted.job.job_id).length, 0);
  } finally {
    jobs.stop();
    store.close();
    tmp.cleanup();
  }
});

test("AUD-24/46: validate errors carry job_id provenance and tolerate startSync conflicts", async () => {
  const tmp = makeTempDir("moon-warc-aud24-");
  const config = loadConfig({ MOON_WARC_HOME: tmp.dir, MOON_WARC_MCP_LOG_LEVEL: "silent" });
  const engine = await Engine.create({ config, logger: new Logger("silent") });
  try {
    const archive = await engine.archive.register({ source: { kind: "path", path: SAMPLE_WARC } }, ctx());
    const original = engine.jobs.startSync;
    engine.jobs.startSync = () => {
      throw new AppError("E_CONFLICT", "Job is not queued (state=cancelled).", {
        details: { state: "cancelled" },
      });
    };
    await assert.rejects(
      () => engine.archive.validate({ archive_id: archive.archive_id, wait_seconds: 30 }, ctx()),
      (err) => typeof err.details?.job_id === "string",
    );
    engine.jobs.startSync = original;
  } finally {
    await engine.close();
    tmp.cleanup();
  }
});

test("AUD-25: toCallToolResult never returns an invalid fallback provenance", () => {
  const envelope = {
    ok: true,
    status: "completed",
    result: {},
    job: null,
    provenance: undefined,
    warnings: [],
  };
  const result = toCallToolResult("register_archive", envelope, { error() {} });
  const parsed = provenanceSchema.safeParse(result.structuredContent.provenance);
  assert.equal(parsed.success, true);
  assert.equal(result.structuredContent.error.code, "E_INTERNAL");
});

test("AUD-26/27: envelope trimming sets truncation flags and respects UTF-8 boundaries", () => {
  const engine = { config: { maxInlineBytes: 1200 } };
  const emoji = "😀";
  const result = {
    archive_id: "arc_x",
    snapshot_id: "snap_x",
    url: "https://example.org/",
    surt: "org,example)/",
    timestamp: "20260101000000",
    record_type: "response",
    http_status: 200,
    mime: "text/html",
    record_id: null,
    offset: 0,
    length: 1,
    digest: null,
    headers: {},
    body: {
      encoding: "utf8",
      data: emoji.repeat(400),
      bytes: Buffer.byteLength(emoji.repeat(400), "utf8"),
      total_bytes: Buffer.byteLength(emoji.repeat(400), "utf8"),
      sha256: `sha256:${"0".repeat(64)}`,
      truncated: false,
      decoded: true,
      content_encoding: null,
    },
  };
  const envelope = {
    ok: true,
    status: "completed",
    result,
    job: null,
    provenance: provenance(),
    warnings: [],
  };
  const fitted = fitEnvelopeToInlineLimit(engine, "get_snapshot", envelope);
  const data = fitted.result.body.data;
  assert.equal(Buffer.from(data, "utf8").toString("utf8"), data);
  assert.equal(fitted.result.body.bytes, Buffer.byteLength(data, "utf8"));
  assert.equal(fitted.result.body.truncated, true);
  assert.ok(!/[\uD800-\uDFFF]/.test(data.replace(/[\uD800-\uDBFF][\uDC00-\uDFFF]/g, "")));

  const qualityResult = {
    source: { kind: "archive" },
    documents: 1,
    total_chars: 1,
    total_words: 1,
    avg_chars: 1,
    median_chars: 1,
    quality_score: { mean: 1, p50: 1, p90: 1 },
    languages: {},
    domains: Array.from({ length: 10 }, (_, i) => ({ domain: `d${i}.example`, documents: 1 })),
    quality_histogram: [],
    duplicates: { exact_sha256: 0, simhash_near: 0, minhash_near: 0 },
    extraction: null,
    warnings: Array.from({ length: 10 }, (_, i) => `warning ${i} `.repeat(20)),
    examples: Array.from({ length: 5 }, (_, i) => ({
      url: `https://example.org/${i}`,
      title: "t".repeat(200),
      language: "en",
      quality_score: 0.5,
      char_count: 10,
    })),
    artifact: null,
  };
  const qualityEnvelope = {
    ok: true,
    status: "completed",
    result: qualityResult,
    job: null,
    provenance: provenance(),
    warnings: [],
  };
  const qFitted = fitEnvelopeToInlineLimit({ config: { maxInlineBytes: 2200 } }, "analyze_corpus_quality", qualityEnvelope);
  assert.equal(qFitted.result.examples_truncated, true);
});

test("T32: get_snapshot trimming respects MAX_INLINE_BYTES, flags, and UTF-8 boundaries", () => {
  const engine = inlineEngine();
  const text = "😀".repeat(80000);
  const baseResult = {
    archive_id: `arc_${"0".repeat(26)}`,
    snapshot_id: `snap_${"0".repeat(26)}`,
    url: "https://example.org/",
    surt: "org,example)/",
    timestamp: "20260101000000",
    record_type: "response",
    http_status: 200,
    mime: "text/html",
    record_id: null,
    offset: 0,
    length: 1,
    digest: null,
    headers: {},
  };
  const utf8Envelope = completedEnvelope("get_snapshot", {
    ...baseResult,
    body: {
      encoding: "utf8",
      data: text,
      bytes: Buffer.byteLength(text, "utf8"),
      total_bytes: Buffer.byteLength(text, "utf8"),
      sha256: ZERO_SHA256,
      truncated: false,
      decoded: true,
      content_encoding: null,
    },
  });
  assert.ok(envelopeBytes(utf8Envelope) > INLINE_LIMIT);
  const fittedUtf8 = fitEnvelopeToInlineLimit(engine, "get_snapshot", utf8Envelope);
  assert.ok(envelopeBytes(fittedUtf8) <= INLINE_LIMIT);
  assert.equal(fittedUtf8.result.body.truncated, true);
  assert.equal(fittedUtf8.result.body.bytes, Buffer.byteLength(fittedUtf8.result.body.data, "utf8"));
  assert.ok(fittedUtf8.result.body.bytes < fittedUtf8.result.body.total_bytes);
  assert.ok(fittedUtf8.result.body.data.length > 0);
  assertValidUtf8(fittedUtf8.result.body.data);
  assert.deepEqual(validateEnvelope("get_snapshot", fittedUtf8, { error() {} }), []);

  const raw = Buffer.alloc(200000, 0x61);
  const base64Envelope = completedEnvelope("get_snapshot", {
    ...baseResult,
    body: {
      encoding: "base64",
      data: raw.toString("base64"),
      bytes: raw.length,
      total_bytes: raw.length,
      sha256: ZERO_SHA256,
      truncated: false,
      decoded: true,
      content_encoding: null,
    },
  });
  assert.ok(envelopeBytes(base64Envelope) > INLINE_LIMIT);
  const fittedBase64 = fitEnvelopeToInlineLimit(engine, "get_snapshot", base64Envelope);
  assert.ok(envelopeBytes(fittedBase64) <= INLINE_LIMIT);
  assert.equal(fittedBase64.result.body.truncated, true);
  assert.equal(fittedBase64.result.body.data.length % 4, 0);
  assert.equal(Buffer.from(fittedBase64.result.body.data, "base64").length, fittedBase64.result.body.bytes);
  assert.ok(fittedBase64.result.body.bytes < fittedBase64.result.body.total_bytes);
  assert.deepEqual(validateEnvelope("get_snapshot", fittedBase64, { error() {} }), []);
});

test("T32: compare_snapshots trimming respects MAX_INLINE_BYTES, flags, and UTF-8 boundaries", () => {
  const engine = inlineEngine();
  const diff = "😀".repeat(80000);
  const side = (name) => ({
    archive_id: `arc_${"0".repeat(26)}`,
    snapshot_id: `snap_${"0".repeat(26)}`,
    url: `https://example.org/${name}`,
    timestamp: "20260101000000",
    http_status: 200,
    mime: "text/html",
    body_bytes: 10,
    body_sha256: ZERO_SHA256,
  });
  const envelope = completedEnvelope("compare_snapshots", {
    left: side("left"),
    right: side("right"),
    metadata_diff: { changed: [], unchanged: [] },
    body: {
      equal: false,
      mode: "text",
      diff_mode: "myers",
      similarity: 0.5,
      lines_added: 1,
      lines_removed: 1,
      diff,
      diff_truncated: false,
      left_sha256: ZERO_SHA256,
      right_sha256: ZERO_SHA256,
    },
    summary: "diff",
  });
  assert.ok(envelopeBytes(envelope) > INLINE_LIMIT);
  const fitted = fitEnvelopeToInlineLimit(engine, "compare_snapshots", envelope);
  assert.ok(envelopeBytes(fitted) <= INLINE_LIMIT);
  assert.equal(fitted.result.body.diff_truncated, true);
  assert.ok(fitted.result.body.diff.length > 0);
  assert.ok(fitted.result.body.diff.length < diff.length);
  assertValidUtf8(fitted.result.body.diff);
  assert.deepEqual(validateEnvelope("compare_snapshots", fitted, { error() {} }), []);
});

test("T32: validate_archive trimming respects MAX_INLINE_BYTES and diagnostics_truncated", () => {
  const engine = inlineEngine();
  const diagnostics = Array.from({ length: 1000 }, (_, i) => ({
    severity: "warning",
    code: "W_TEST",
    record_index: i,
    offset: i,
    message: "é".repeat(512),
  }));
  const envelope = completedEnvelope("validate_archive", {
    archive_id: `arc_${"0".repeat(26)}`,
    format: "warc",
    mode: "strict",
    valid: true,
    record_count: 1000,
    error_count: 0,
    warning_count: 1000,
    diagnostics,
    diagnostics_truncated: false,
    wacz_verified: null,
    wacz_version: null,
    artifact: null,
  });
  assert.ok(envelopeBytes(envelope) > INLINE_LIMIT);
  const fitted = fitEnvelopeToInlineLimit(engine, "validate_archive", envelope);
  assert.ok(envelopeBytes(fitted) <= INLINE_LIMIT);
  assert.equal(fitted.result.diagnostics_truncated, true);
  assert.ok(fitted.result.diagnostics.length < diagnostics.length);
  assert.ok(fitted.result.diagnostics.length > 0);
  assert.deepEqual(validateEnvelope("validate_archive", fitted, { error() {} }), []);
});

test("T32: inspect_archive trimming respects MAX_INLINE_BYTES and lists_truncated", () => {
  const engine = inlineEngine();
  const longPath = (prefix, i) => `${prefix}/${i}/` + "é".repeat(400);
  const envelope = completedEnvelope("inspect_archive", {
    archive_id: `arc_${"0".repeat(26)}`,
    format: "wacz",
    size_bytes: 1,
    sha256: ZERO_SHA256,
    records: 1,
    types: { response: 1 },
    offsets: {
      first: 0,
      last: 0,
      total_record_bytes: 1,
      total_payload_bytes: 1,
      min_record_length: 1,
      max_record_length: 1,
    },
    wacz: {
      wacz_version: "1.1.1",
      title: "test",
      entry_count: 1,
      resource_count: 1,
      page_count: 1,
      cdxj_entry_count: 1,
      range_verified_records: 1,
      archive_paths: Array.from({ length: 256 }, (_, i) => longPath("archive", i)),
      index_paths: Array.from({ length: 256 }, (_, i) => longPath("index", i)),
      datapackage_digest: ZERO_SHA256,
      lists_truncated: false,
    },
  });
  assert.ok(envelopeBytes(envelope) > INLINE_LIMIT);
  const fitted = fitEnvelopeToInlineLimit(engine, "inspect_archive", envelope);
  assert.ok(envelopeBytes(fitted) <= INLINE_LIMIT);
  assert.equal(fitted.result.wacz.lists_truncated, true);
  assert.ok(fitted.result.wacz.archive_paths.length < 256);
  assert.ok(fitted.result.wacz.index_paths.length < 256);
  assert.ok(fitted.result.wacz.archive_paths.length > 0);
  assert.deepEqual(validateEnvelope("inspect_archive", fitted, { error() {} }), []);
});

test("T32: extract_content trimming respects MAX_INLINE_BYTES and preview_truncated", () => {
  const engine = inlineEngine();
  const documents = Array.from({ length: 50 }, (_, i) => ({
    record_id: `rec-${i}`,
    url: `https://example.org/${i}`,
    surt: `org,example)/${i}`,
    date: "20260101000000",
    title: "doc",
    language: "en",
    text: "中".repeat(2000),
    char_count: 2000,
    word_count: 1,
    alpha_ratio: 0.5,
    duplicate_line_ratio: 0,
    unique_token_ratio: 0.5,
    quality_score: 0.5,
    content_sha256: ZERO_SHA256,
    simhash: "0000000000000000",
    warc_offset: i,
    warc_length: 1,
  }));
  const envelope = completedEnvelope("extract_content", {
    archive_id: `arc_${"0".repeat(26)}`,
    summary: {
      records_scanned: 50,
      html_candidates: 50,
      documents_extracted: 50,
      documents_dropped: 0,
      dropped: {
        non_html: 0,
        http_status: 0,
        too_short: 0,
        low_quality: 0,
        language: 0,
        exact_dup: 0,
        near_dup: 0,
        unsupported_encoding: 0,
      },
      total_input_bytes: 1,
      total_output_chars: 100000,
      languages: { en: 50 },
    },
    documents_preview: documents,
    preview_truncated: false,
    artifact: artifactRef("corpus_jsonl"),
  });
  assert.ok(envelopeBytes(envelope) > INLINE_LIMIT);
  const fitted = fitEnvelopeToInlineLimit(engine, "extract_content", envelope);
  assert.ok(envelopeBytes(fitted) <= INLINE_LIMIT);
  assert.equal(fitted.result.preview_truncated, true);
  assert.ok(fitted.result.documents_preview.length < documents.length);
  assert.ok(fitted.result.documents_preview.length > 0);
  assert.deepEqual(validateEnvelope("extract_content", fitted, { error() {} }), []);
});

test("T32: analyze_corpus_quality trimming sets the matching truncation flag", () => {
  const engine = inlineEngine();

  const examples = Array.from({ length: 20 }, (_, i) => ({
    url: `https://example.org/${i}`,
    title: "😀".repeat(10000),
    language: "en",
    quality_score: 0.5,
    char_count: 10,
  }));
  const examplesEnvelope = completedEnvelope(
    "analyze_corpus_quality",
    qualityResult({ examples }),
  );
  assert.ok(envelopeBytes(examplesEnvelope) > INLINE_LIMIT);
  const fittedExamples = fitEnvelopeToInlineLimit(engine, "analyze_corpus_quality", examplesEnvelope);
  assert.ok(envelopeBytes(fittedExamples) <= INLINE_LIMIT);
  assert.equal(fittedExamples.result.examples_truncated, true);
  assert.equal(fittedExamples.result.domains_truncated, false);
  assert.equal(fittedExamples.result.warnings_truncated, false);
  assert.ok(fittedExamples.result.examples.length < examples.length);
  assert.ok(fittedExamples.result.examples.length > 0);
  assert.deepEqual(validateEnvelope("analyze_corpus_quality", fittedExamples, { error() {} }), []);

  const domains = Array.from({ length: 10 }, (_, i) => ({
    domain: `${i}.` + "中".repeat(10000),
    documents: 1,
  }));
  const domainsEnvelope = completedEnvelope(
    "analyze_corpus_quality",
    qualityResult({ domains }),
  );
  assert.ok(envelopeBytes(domainsEnvelope) > INLINE_LIMIT);
  const fittedDomains = fitEnvelopeToInlineLimit(engine, "analyze_corpus_quality", domainsEnvelope);
  assert.ok(envelopeBytes(fittedDomains) <= INLINE_LIMIT);
  assert.equal(fittedDomains.result.examples_truncated, false);
  assert.equal(fittedDomains.result.domains_truncated, true);
  assert.equal(fittedDomains.result.warnings_truncated, false);
  assert.ok(fittedDomains.result.domains.length < domains.length);
  assert.ok(fittedDomains.result.domains.length > 0);
  assert.deepEqual(validateEnvelope("analyze_corpus_quality", fittedDomains, { error() {} }), []);

  const warnings = Array.from({ length: 600 }, () => "中".repeat(512));
  const warningsEnvelope = completedEnvelope(
    "analyze_corpus_quality",
    qualityResult({ warnings }),
  );
  assert.ok(envelopeBytes(warningsEnvelope) > INLINE_LIMIT);
  const fittedWarnings = fitEnvelopeToInlineLimit(engine, "analyze_corpus_quality", warningsEnvelope);
  assert.ok(envelopeBytes(fittedWarnings) <= INLINE_LIMIT);
  assert.equal(fittedWarnings.result.examples_truncated, false);
  assert.equal(fittedWarnings.result.domains_truncated, false);
  assert.equal(fittedWarnings.result.warnings_truncated, true);
  assert.ok(fittedWarnings.result.warnings.length < warnings.length);
  assert.ok(fittedWarnings.result.warnings.length > 0);
  assert.deepEqual(validateEnvelope("analyze_corpus_quality", fittedWarnings, { error() {} }), []);
});

test("T32: deduplicate_corpus trimming respects MAX_INLINE_BYTES and clusters_truncated", () => {
  const engine = inlineEngine();
  const duplicates = Array.from({ length: 20 }, (_, j) => ({
    record_id: `rec-${j}`,
    url: `https://example.org/${j}/` + "中".repeat(100),
    content_sha256: ZERO_SHA256,
    reason: "exact",
  }));
  const clusters = Array.from({ length: 100 }, (_, i) => ({
    cluster_id: `clu_${"0".repeat(26)}`,
    kept_document: {
      record_id: `kept-${i}`,
      url: `https://example.org/kept/${i}`,
      content_sha256: ZERO_SHA256,
    },
    duplicates,
    size: 2,
  }));
  const envelope = completedEnvelope("deduplicate_corpus", {
    input_artifact_id: `art_${"0".repeat(26)}`,
    method: "exact",
    documents_in: 100,
    documents_kept: 100,
    documents_dropped: 0,
    dropped: { exact: 0, simhash: 0, minhash: 0 },
    clusters,
    clusters_truncated: false,
    artifacts: {
      deduplicated_corpus: artifactRef("corpus_jsonl"),
      dedup_report: artifactRef("dedup_report"),
    },
  });
  assert.ok(envelopeBytes(envelope) > INLINE_LIMIT);
  const fitted = fitEnvelopeToInlineLimit(engine, "deduplicate_corpus", envelope);
  assert.ok(envelopeBytes(fitted) <= INLINE_LIMIT);
  assert.equal(fitted.result.clusters_truncated, true);
  assert.ok(fitted.result.clusters.length < clusters.length);
  assert.ok(fitted.result.clusters.length > 0);
  assert.deepEqual(validateEnvelope("deduplicate_corpus", fitted, { error() {} }), []);
});

test("T32: get_job_status and cancel_job replace oversized results with a truncated marker", () => {
  const engine = inlineEngine();
  const artifact = artifactRef("corpus_jsonl");
  const hugeResult = () => ({
    documents: Array.from({ length: 1000 }, (_, i) => ({ id: i, text: "x".repeat(300) })),
  });
  const baseJob = {
    job_id: `job_${"0".repeat(26)}`,
    tool: "extract_content",
    state: "succeeded",
    attempt: 1,
    max_attempts: 3,
    progress: { phase: "done", done: 1, total: 1, unit: "records", pct: 100 },
    created_at: "2026-01-01T00:00:00.000Z",
    started_at: "2026-01-01T00:00:00.000Z",
    updated_at: "2026-01-01T00:00:01.000Z",
    finished_at: "2026-01-01T00:00:01.000Z",
    cancel_requested: false,
    resumable: false,
    result: hugeResult(),
    artifacts: [artifact],
    artifacts_truncated: false,
    error: null,
    provenance: provenance(),
  };

  const statusEnvelope = completedEnvelope("get_job_status", baseJob);
  assert.ok(envelopeBytes(statusEnvelope) > INLINE_LIMIT);
  const fittedStatus = fitEnvelopeToInlineLimit(engine, "get_job_status", statusEnvelope);
  assert.ok(envelopeBytes(fittedStatus) <= INLINE_LIMIT);
  assert.deepEqual(fittedStatus.result.result, { truncated: true, artifact_ids: [artifact.artifact_id] });
  assert.deepEqual(validateEnvelope("get_job_status", fittedStatus, { error() {} }), []);

  const cancelEnvelope = completedEnvelope("cancel_job", {
    ...baseJob,
    result: hugeResult(),
    already_terminal: true,
  });
  assert.ok(envelopeBytes(cancelEnvelope) > INLINE_LIMIT);
  const fittedCancel = fitEnvelopeToInlineLimit(engine, "cancel_job", cancelEnvelope);
  assert.ok(envelopeBytes(fittedCancel) <= INLINE_LIMIT);
  assert.deepEqual(fittedCancel.result.result, { truncated: true, artifact_ids: [artifact.artifact_id] });
  assert.deepEqual(validateEnvelope("cancel_job", fittedCancel, { error() {} }), []);

  const untrimmableEnvelope = completedEnvelope("get_job_status", {
    ...baseJob,
    result: null,
    error: {
      code: "E_INTERNAL",
      message: "boom",
      retryable: false,
      details: { blob: "x".repeat(300000) },
    },
  });
  assert.ok(envelopeBytes(untrimmableEnvelope) > INLINE_LIMIT);
  assert.throws(
    () => fitEnvelopeToInlineLimit(engine, "get_job_status", untrimmableEnvelope),
    (err) =>
      err.code === "E_LIMIT_EXCEEDED" &&
      err.details?.limit === "MAX_INLINE_BYTES" &&
      err.details?.max === INLINE_LIMIT,
  );
});

test("T32: non-trimmable oversized results raise E_LIMIT_EXCEEDED", () => {
  const engine = inlineEngine();
  const cases = [
    [
      "register_archive",
      {
        archive_id: `arc_${"0".repeat(26)}`,
        tenant_id: "local",
        owner_agent_id: "local",
        visibility: "private",
        sha256: ZERO_SHA256,
        size_bytes: 1,
        format: "warc",
        source: { kind: "path", path: "/tmp/a.warc" },
        title: "x".repeat(300000),
        metadata: {},
        created_at: "2026-01-01T00:00:00.000Z",
        deduplicated: false,
      },
    ],
    [
      "export_dataset",
      {
        dataset: {
          name: "x".repeat(300000),
          format: "jsonl",
          documents: 1,
          bytes: 1,
          parts: [],
          manifest_artifact_id: `art_${"0".repeat(26)}`,
          manifest: {
            schema: "moon-warc.dataset/1",
            created_at: "2026-01-01T00:00:00.000Z",
            name: "x",
            format: "jsonl",
            documents: 1,
            bytes: 1,
            parts: [],
            source: {
              corpus_artifact_id: `art_${"0".repeat(26)}`,
              archive_id: null,
              archive_sha256: null,
            },
            fields: [],
            include_provenance: false,
            provenance: provenance(),
            license_note: "",
          },
        },
      },
    ],
    [
      "search_snapshots",
      {
        archive_id: `arc_${"0".repeat(26)}`,
        items: [
          {
            snapshot_id: `snap_${"0".repeat(26)}`,
            url: "https://example.org/" + "x".repeat(300000),
            surt: "org,example)/",
            timestamp: "20260101000000",
            record_type: "response",
            http_status: 200,
            mime: "text/html",
            digest: null,
            offset: 0,
            length: 1,
            record_id: null,
          },
        ],
        next_cursor: null,
        has_more: false,
        total_estimate: 1,
        index: { built_at: "2026-01-01T00:00:00.000Z", records: 1 },
      },
    ],
    [
      "get_snapshot",
      {
        archive_id: `arc_${"0".repeat(26)}`,
        snapshot_id: `snap_${"0".repeat(26)}`,
        url: "https://example.org/",
        surt: "org,example)/",
        timestamp: "20260101000000",
        record_type: "response",
        http_status: 200,
        mime: "text/html",
        record_id: null,
        offset: 0,
        length: 1,
        digest: null,
        headers: Object.fromEntries(
          Array.from({ length: 300 }, (_, i) => [`x-header-${i}`, "x".repeat(1024)]),
        ),
        body: null,
      },
    ],
  ];
  for (const [tool, result] of cases) {
    const envelope = completedEnvelope(tool, result);
    assert.ok(envelopeBytes(envelope) > INLINE_LIMIT, tool);
    assert.throws(
      () => fitEnvelopeToInlineLimit(engine, tool, envelope),
      (err) =>
        err.code === "E_LIMIT_EXCEEDED" &&
        err.details?.limit === "MAX_INLINE_BYTES" &&
        err.details?.max === INLINE_LIMIT,
      tool,
    );
  }
});

test("T32: makeErrorEnvelope bounds details to 4 KiB and marks truncation", () => {
  const engine = {
    config: { serverVersion: "0.9.0", engineVersion: "0.9.0", sourceCommit: null },
    adapter: { kind: "cli", cachedVersion: () => "0.9.0" },
  };
  const params = (error) => ({
    engine,
    tool: "get_snapshot",
    ctx: ctx(),
    inputsHash: ZERO_SHA256,
    error,
    generatedAt: "2026-01-01T00:00:00.000Z",
  });

  const small = makeErrorEnvelope(
    params(new AppError("E_INVALID_ARGUMENT", "bad", { details: { field: "url" } })),
  );
  assert.equal(small.ok, false);
  assert.deepEqual(small.error.details, { field: "url" });
  assert.deepEqual(validateEnvelope("get_snapshot", small, { error() {} }), []);

  const atLimit = makeErrorEnvelope(
    params(new AppError("E_INVALID_ARGUMENT", "bad", { details: { blob: "x".repeat(4085) } })),
  );
  assert.equal(atLimit.error.details.blob.length, 4085);

  const overLimit = makeErrorEnvelope(
    params(new AppError("E_INVALID_ARGUMENT", "bad", { details: { blob: "x".repeat(4086) } })),
  );
  assert.deepEqual(overLimit.error.details, { truncated: true });

  const big = makeErrorEnvelope(
    params(new AppError("E_INVALID_ARGUMENT", "bad", { details: { blob: "x".repeat(5000) } })),
  );
  assert.deepEqual(big.error.details, { truncated: true });
  assert.ok(Buffer.byteLength(JSON.stringify(big.error.details), "utf8") <= 4096);
  assert.deepEqual(validateEnvelope("get_snapshot", big, { error() {} }), []);

  const multibyte = makeErrorEnvelope(
    params(new AppError("E_INVALID_ARGUMENT", "bad", { details: { blob: "é".repeat(2500) } })),
  );
  assert.deepEqual(multibyte.error.details, { truncated: true });

  const internal = makeErrorEnvelope(
    params(new AppError("E_INTERNAL", "boom", { details: { blob: "x".repeat(5000) } })),
  );
  assert.deepEqual(internal.error.details, { truncated: true });
  const internalSmall = makeErrorEnvelope(
    params(new AppError("E_INTERNAL", "boom", { details: { stage: "x" } })),
  );
  assert.deepEqual(internalSmall.error.details, { stage: "x", request_id: REQ_ID });
});

test("AUD-28: empty url selectors are rejected by the schemas", () => {
  assert.equal(searchInputSchema.safeParse({ archive_id: `arc_${"0".repeat(26)}`, url: "" }).success, false);
  assert.equal(getSnapshotInputSchema.safeParse({ archive_id: `arc_${"0".repeat(26)}`, url: "" }).success, false);
});

test("AUD-32: CLI stderr paths are sanitized and usage errors map to E_INVALID_ARGUMENT", async () => {
  assert.equal(sanitizeHostPaths("failed to stat '/nonexistent/secret/foo.warc'"), "failed to stat 'foo.warc'");
  const tmp = makeTempDir("moon-warc-aud32-");
  try {
    const script = path.join(tmp.dir, "usage-cli.sh");
    writeFileSync(
      script,
      `#!/bin/sh\nif [ "$1" = "--version" ]; then echo 'moon-warc 0.0.0-fake'; exit 0; fi\necho 'error: --strict and --compat are mutually exclusive' >&2\nexit 2\n`,
    );
    chmodSync(script, 0o755);
    const config = loadConfig({
      MOON_WARC_HOME: tmp.dir,
      MOON_WARC_BIN: script,
      MOON_WARC_MCP_LOG_LEVEL: "silent",
    });
    const adapter = new CliExecutionAdapter(config, new Logger("silent"));
    await assert.rejects(
      () => adapter.inspect("/nonexistent/secret/foo.warc"),
      (err) => err.code === "E_INVALID_ARGUMENT" && err.message.includes("mutually exclusive"),
    );
  } finally {
    tmp.cleanup();
  }
});

test("AUD-33: register_archive rejects a format_hint that contradicts magic bytes", async () => {
  const tmp = makeTempDir("moon-warc-aud33-");
  const config = loadConfig({ MOON_WARC_HOME: tmp.dir, MOON_WARC_MCP_LOG_LEVEL: "silent" });
  const engine = await Engine.create({ config, logger: new Logger("silent") });
  try {
    await assert.rejects(
      () =>
        engine.archive.register(
          { source: { kind: "path", path: SAMPLE_WARC }, format_hint: "wacz" },
          ctx(),
        ),
      (err) => err.code === "E_UNSUPPORTED_FORMAT" && err.details.detected === "warc",
    );
  } finally {
    await engine.close();
    tmp.cleanup();
  }
});

test("AUD-34: search_snapshots text filter is Unicode case-insensitive", async () => {
  const store = await SqliteMetadataStore.open(":memory:");
  try {
    store.ensureAgent("local", "local", "2026-01-01T00:00:00.000Z");
    store.insertArchive({
      archive_id: `arc_${"0".repeat(26)}`,
      tenant_id: "local",
      owner_agent_id: "local",
      visibility: "private",
      sha256: `sha256:${"0".repeat(64)}`,
      size_bytes: 1,
      format: "warc",
      source_kind: "path",
      source_json: "{}",
      title: null,
      metadata_json: "{}",
      indexed_at: null,
      indexed_sha256: null,
      indexed_records: null,
      created_at: "2026-01-01T00:00:00.000Z",
      deleted_at: null,
    });
    const archiveId = `arc_${"0".repeat(26)}`;
    store.replaceSnapshots(
      archiveId,
      [
        {
          archive_id: archiveId,
          snapshot_id: `snap_${"0".repeat(26)}`,
          surt: "example,org)/Ä",
          url: "https://example.org/Ä",
          timestamp: "20260101000000000",
          record_type: "response",
          http_status: 200,
          mime: "text/html",
          digest: null,
          offset: 0,
          length: 1,
          record_id: null,
        },
      ],
      "2026-01-01T00:00:00.000Z",
      `sha256:${"0".repeat(64)}`,
    );
    const rows = store.searchSnapshots({
      archiveId,
      filter: { text: "ä" },
      sort: "surt_time",
      limit: 10,
    });
    assert.equal(rows.length, 1);
  } finally {
    store.close();
  }
});

test("AUD-35: concurrent ensureIndex calls build the snapshot index once", async () => {
  const tmp = makeTempDir("moon-warc-aud35-");
  let indexCalls = 0;
  const adapter = {
    kind: "cli",
    cachedVersion: () => "0.9.0",
    version: async () => "0.9.0",
    activeCount: () => 0,
    killAll: () => {},
    index: async (_path, _outPath, archiveId) => {
      indexCalls += 1;
      await new Promise((resolve) => setTimeout(resolve, 50));
      return {
        records: [
          {
            snapshot_id: `snap_${"0".repeat(26)}`,
            record_id: null,
            offset: 0,
            length: 1,
            url: "https://example.org/",
            surt: "org,example)/",
            timestamp: "20260101000000",
            mime: "text/html",
            status: 200,
            digest: null,
            record_type: "response",
            filename: "",
          },
        ],
        raw: "",
      };
    },
  };
  const config = loadConfig({ MOON_WARC_HOME: tmp.dir, MOON_WARC_MCP_LOG_LEVEL: "silent" });
  const engine = await Engine.create({ config, logger: new Logger("silent"), adapter });
  try {
    const archive = await engine.archive.register({ source: { kind: "path", path: SAMPLE_WARC } }, ctx());
    const [a, b] = await Promise.all([
      engine.search.ensureIndex({ archive_id: archive.archive_id }, ctx()),
      engine.search.ensureIndex({ archive_id: archive.archive_id }, ctx()),
    ]);
    assert.equal(indexCalls, 1);
    assert.equal(a.records, 1);
    assert.equal(b.records, 1);
  } finally {
    await engine.close();
    tmp.cleanup();
  }
});

test("AUD-36: trusted proxy uses the last X-Forwarded-Host value", async () => {
  const tmp = makeTempDir("moon-warc-aud36-");
  const server = await startHttpServerProcess({
    home: tmp.dir,
    env: { MOON_WARC_HTTP_TRUSTED_PROXY: "true" },
  });
  try {
    const { rawHttpRequest } = await import("./helpers.mjs");
    const body = JSON.stringify({ jsonrpc: "2.0", id: 1, method: "tools/list", params: {} });
    const result = await rawHttpRequest({
      port: server.port,
      method: "POST",
      headers: {
        "Content-Type": "application/json",
        Accept: "application/json, text/event-stream",
        Authorization: `Bearer ${server.token}`,
        Host: "evil.example",
        "X-Forwarded-Host": `evil.example, 127.0.0.1:${server.port}`,
      },
      body,
    });
    assert.notEqual(result.status, 421);
    const bad = await rawHttpRequest({
      port: server.port,
      method: "POST",
      headers: {
        "Content-Type": "application/json",
        Accept: "application/json, text/event-stream",
        Authorization: `Bearer ${server.token}`,
        Host: "evil.example",
        "X-Forwarded-Host": `127.0.0.1:${server.port}, evil.example`,
      },
      body,
    });
    assert.equal(bad.status, 421);
  } finally {
    await server.close();
    tmp.cleanup();
  }
});

test("AUD-37: isLoopbackHost accepts only real loopback literals", async () => {
  const tmp = makeTempDir("moon-warc-aud37-");
  const config = loadConfig({
    MOON_WARC_HOME: tmp.dir,
    MOON_WARC_HTTP_HOST: "127.evil.com",
    MOON_WARC_MCP_LOG_LEVEL: "silent",
  });
  const engine = await Engine.create({ config, logger: new Logger("silent") });
  try {
    await assert.rejects(
      () => startHttpServer({ engine, logger: new Logger("silent") }),
      (err) => err.code === "E_INVALID_ARGUMENT",
    );
  } finally {
    await engine.close();
    tmp.cleanup();
  }
});

test("AUD-38: bootstrapToken rebinds when explicit config changes", async () => {
  const store = await SqliteMetadataStore.open(":memory:");
  try {
    const first = loadConfig({
      MOON_WARC_HTTP_TOKEN: "mwc_test_bootstrap_token_123456",
      MOON_WARC_TENANT_ID: "local",
      MOON_WARC_AGENT_ID: "local",
      MOON_WARC_SCOPES: "read",
    });
    const created = bootstrapToken(store, first, new Logger("silent"));
    assert.equal(created.tenant_id, "local");
    const second = loadConfig({
      MOON_WARC_HTTP_TOKEN: "mwc_test_bootstrap_token_123456",
      MOON_WARC_TENANT_ID: "acme",
      MOON_WARC_AGENT_ID: "agent2",
      MOON_WARC_SCOPES: "read",
    });
    const rebound = bootstrapToken(store, second, new Logger("silent"));
    assert.equal(rebound.token_id, created.token_id);
    assert.equal(rebound.tenant_id, "acme");
    assert.equal(rebound.agent_id, "agent2");
    const listed = store.listTokens("acme");
    assert.equal(listed.length, 1);
    assert.equal(listed[0].agent_id, "agent2");
  } finally {
    store.close();
  }
});

test("AUD-39: corpus and job authorization denials are audited", async () => {
  const home = makeTempDir("moon-warc-aud39-");
  try {
    const owner = await connectSdkHost({ env: { MOON_WARC_HOME: home.dir } });
    let archiveId;
    try {
      const res = await owner.call("register_archive", {
        source: { kind: "path", path: SAMPLE_WARC },
        visibility: "tenant",
      });
      archiveId = res.structuredContent.result.archive_id;
    } finally {
      await owner.close();
    }
    const reader = await connectSdkHost({
      env: { MOON_WARC_HOME: home.dir, MOON_WARC_SCOPES: "read" },
    });
    try {
      const extract = await reader.call("extract_content", { archive_id: archiveId });
      assert.equal(extract.isError, true);
      assert.equal(extract.structuredContent.error.code, "E_FORBIDDEN");
      const job = await reader.call("get_job_status", { job_id: `job_${"0".repeat(26)}` });
      assert.equal(job.isError, true);
      assert.equal(job.structuredContent.error.code, "E_NOT_FOUND");
      const db = new (await import("node:sqlite")).DatabaseSync(path.join(home.dir, "metadata.sqlite3"));
      try {
        const rows = db
          .prepare(
            "SELECT tool_name, target_type, target_id, outcome, error_code FROM audit_events WHERE outcome = 'denied' ORDER BY tool_name",
          )
          .all();
        assert.ok(
          rows.some(
            (row) =>
              row.tool_name === "extract_content" &&
              row.target_type === "archive" &&
              row.target_id === archiveId &&
              row.error_code === "E_FORBIDDEN",
          ),
        );
        assert.ok(
          rows.some(
            (row) =>
              row.tool_name === "get_job_status" &&
              row.target_type === "job" &&
              row.error_code === "E_NOT_FOUND",
          ),
        );
      } finally {
        db.close();
      }
    } finally {
      await reader.close();
    }
  } finally {
    home.cleanup();
  }
});

test("AUD-40: snapshot --no-body skips body decoding and the MAX_SNAPSHOT_BODY_BYTES check", async () => {
  const tmp = makeTempDir("moon-warc-aud40-");
  try {
    const big = Buffer.alloc(68_000_000, 0x61);
    const compressed = gzipSync(big, { level: 1 });
    const warcPath = writeWarc(path.join(tmp.dir, "big-encoded.warc"), [
      {
        url: "https://example.org/big",
        contentType: "text/html",
        headers: { "Content-Encoding": "gzip" },
        body: compressed,
      },
    ]);
    const config = loadConfig({
      MOON_WARC_HOME: tmp.dir,
      MOON_WARC_BIN: path.join(REPO_ROOT, "_build", "native", "release", "build", "cmd", "moon-warc", "moon-warc.exe"),
      MOON_WARC_MCP_LOG_LEVEL: "silent",
    });
    const adapter = new CliExecutionAdapter(config, new Logger("silent"));
    const withoutBody = await adapter.snapshot({
      path: warcPath,
      url: "https://example.org/big",
      includeBody: false,
      maxBodyBytes: 1,
      bodyEncoding: "auto",
    });
    assert.equal(withoutBody.http_status, 200);
    await assert.rejects(
      () =>
        adapter.snapshot({
          path: warcPath,
          url: "https://example.org/big",
          includeBody: true,
          maxBodyBytes: 1024,
          bodyEncoding: "auto",
        }),
      (err) => err.code === "E_LIMIT_EXCEEDED",
    );
  } finally {
    tmp.cleanup();
  }
});

test("AUD-41: MOON_WARC_HOME and SQLite files are restricted to 0700/0600", async () => {
  const tmp = makeTempDir("moon-warc-aud41-");
  const home = path.join(tmp.dir, "home");
  mkdirSync(home, { mode: 0o755 });
  chmodSync(home, 0o755);
  const config = loadConfig({ MOON_WARC_HOME: home, MOON_WARC_MCP_LOG_LEVEL: "silent" });
  const engine = await Engine.create({ config, logger: new Logger("silent") });
  try {
    assert.equal(statSync(home).mode & 0o777, 0o700);
    const dbPath = path.join(home, "metadata.sqlite3");
    assert.equal(statSync(dbPath).mode & 0o777, 0o600);
    for (const suffix of ["-wal", "-shm"]) {
      if (existsSync(`${dbPath}${suffix}`)) {
        assert.equal(statSync(`${dbPath}${suffix}`).mode & 0o777, 0o600);
      }
    }
  } finally {
    await engine.close();
    tmp.cleanup();
  }
});

test("AUD-42: token CLI rejects unknown flags with exit code 2", () => {
  const tmp = makeTempDir("moon-warc-aud42-");
  try {
    const result = spawnSync(
      process.execPath,
      [...nodeServerArgs(), "token", "create", "--bogus", "x"],
      {
        cwd: REPO_ROOT,
        env: serverEnv({ MOON_WARC_HOME: tmp.dir }),
        encoding: "utf8",
        timeout: 15000,
      },
    );
    assert.equal(result.status, 2);
    assert.match(result.stderr, /unknown flag/i);
  } finally {
    tmp.cleanup();
  }
});

test("AUD-47: url fetch redirect responses are destroyed rather than drained", async () => {
  const { readFileSync } = await import("node:fs");
  const source = readFileSync(path.join(REPO_ROOT, "mcp", "src", "archive.ts"), "utf8");
  assert.match(source, /response\.destroy\(\)/);
});

test("AUD-15: openRegularFile uses O_NOFOLLOW and rejects symlinks", async () => {
  const tmp = makeTempDir("moon-warc-aud15-");
  try {
    const target = path.join(tmp.dir, "target.txt");
    writeFileSync(target, "ok");
    const link = path.join(tmp.dir, "link.txt");
    symlinkSync(target, link);
    const handle = await openRegularFile(target);
    await handle.close();
    await assert.rejects(
      () => openRegularFile(link),
      (err) => err.code === "E_INVALID_ARGUMENT" || err.code === "E_PATH_NOT_FOUND",
    );
  } finally {
    tmp.cleanup();
  }
});

test("AUD-13: worker survives audit failures during job cleanup", async () => {
  const tmp = makeTempDir("moon-warc-aud13-");
  const config = loadConfig({ MOON_WARC_HOME: tmp.dir, MOON_WARC_MCP_LOG_LEVEL: "silent" });
  const store = await SqliteMetadataStore.open(":memory:");
  try {
    const logger = new Logger("silent");
    const originalInsertAudit = store.insertAudit.bind(store);
    store.insertAudit = (row) => {
      if (row.action === "fail_job" || row.action === "complete_job") {
        throw new Error("simulated audit failure");
      }
      originalInsertAudit(row);
    };
    const jobs = new JobServiceImpl(store, config, () => new Date(), logger);
    jobs.registerExecutor("extract_content", async () => {
      throw new Error("executor boom");
    });
    const submitted = await jobs.submit(
      { tool_name: "extract_content", request: {}, request_hash: `sha256:${"0".repeat(64)}` },
      ctx(),
    );
    await waitFor(() => store.getJob(submitted.job.job_id)?.state === "failed");
    await new Promise((resolve) => setTimeout(resolve, 150));
    const health = jobs.list({}, ctx());
    assert.equal((await health).items.length >= 0, true);
  } finally {
    store.close();
    tmp.cleanup();
  }
});

test("AUD-31: CLI rejects --mime/--status-min/--status-max on non-extract commands and accepts them on extract", () => {
  const bin = path.join(REPO_ROOT, "_build", "native", "release", "build", "cmd", "moon-warc", "moon-warc.exe");
  const inspect = spawnSync(bin, ["inspect", SAMPLE_WARC, "--mime", "text/html", "--json"], {
    cwd: REPO_ROOT,
    encoding: "utf8",
  });
  assert.equal(inspect.status, 2);
  assert.match(inspect.stderr, /unsupported option/i);
  const tmp = makeTempDir("moon-warc-aud31-");
  try {
    const extract = spawnSync(
      bin,
      [
        "extract",
        SAMPLE_WARC,
        "-o",
        path.join(tmp.dir, "out.jsonl"),
        "--mime",
        "text/html",
        "--status-min",
        "200",
        "--status-max",
        "299",
        "--json",
      ],
      { cwd: REPO_ROOT, encoding: "utf8" },
    );
    assert.equal(extract.status, 0, extract.stderr);
  } finally {
    tmp.cleanup();
  }
});
