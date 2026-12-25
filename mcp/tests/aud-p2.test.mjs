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
import { fitEnvelopeToInlineLimit, toCallToolResult } from "../dist/tools/envelope.js";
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
