import assert from "node:assert/strict";
import { writeFileSync } from "node:fs";
import os from "node:os";
import path from "node:path";
import { test } from "node:test";
import { gzipSync } from "node:zlib";
import { resolveArchivePath, validatePathShape } from "../dist/archive.js";
import {
  DEFAULT_MAX_ARCHIVE_BYTES,
  DEFAULT_MAX_OUTPUT_BYTES,
  DEFAULT_TIMEOUT_MS,
  loadConfig,
} from "../dist/config.js";
import { Logger } from "../dist/log.js";
import { dataSchemas, makeResultSchema } from "../dist/result.js";
import { extractSnapshotFromArchive } from "../dist/snapshot.js";
import { toCallToolResult } from "../dist/tools/envelope.js";
import { makeTempDir, REPO_ROOT } from "./helpers.mjs";

test("resolveArchivePath resolves relative paths and expands ~", () => {
  assert.equal(resolveArchivePath("docs/sample-cli.warc", "/tmp/base"), "/tmp/base/docs/sample-cli.warc");
  assert.equal(resolveArchivePath("/abs/archive.wacz", "/tmp/base"), "/abs/archive.wacz");
  assert.equal(resolveArchivePath("~/archive.wacz", "/tmp/base"), path.join(os.homedir(), "archive.wacz"));
  assert.equal(resolveArchivePath("~", "/tmp/base"), os.homedir());
});

test("resolveArchivePath rejects empty paths and NUL bytes", () => {
  assert.throws(() => resolveArchivePath("", "/tmp"), (err) => err.code === "E_INVALID_ARGUMENT");
  assert.throws(() => resolveArchivePath("bad\0path.warc", "/tmp"), (err) => err.code === "E_INVALID_ARGUMENT");
  assert.throws(() => validatePathShape("../escape.warc", 2), (err) => err.code === "E_PATH_OUTSIDE_ROOT");
  assert.throws(() => validatePathShape("C:\\escape.warc", 2), (err) => err.code === "E_PATH_OUTSIDE_ROOT");
  assert.throws(() => validatePathShape("\\\\server\\share\\x.warc", 2), (err) => err.code === "E_PATH_OUTSIDE_ROOT");
});

test("loadConfig derives defaults and validates env overrides", () => {
  const defaults = loadConfig({});
  assert.equal(defaults.rootDir, REPO_ROOT);
  assert.equal(defaults.engineMode, "auto");
  assert.equal(defaults.adapter, "cli");
  assert.equal(defaults.binaryPath, null);
  assert.equal(defaults.timeoutMs, DEFAULT_TIMEOUT_MS);
  assert.equal(defaults.maxOutputBytes, DEFAULT_MAX_OUTPUT_BYTES);
  assert.equal(defaults.maxArchiveBytes, DEFAULT_MAX_ARCHIVE_BYTES);
  assert.equal(defaults.logLevel, "info");
  assert.deepEqual(defaults.warnings, []);
  assert.equal(defaults.serverVersion, "0.9.0");
  assert.equal(defaults.tenantId, "local");
  assert.equal(defaults.agentId, "local");
  assert.deepEqual(defaults.scopes, ["read", "write", "run", "cancel"]);
  assert.ok(defaults.roots.includes(REPO_ROOT));
  assert.equal(defaults.homeDir, path.join(os.homedir(), ".moon-warc"));

  const custom = loadConfig({
    MOON_WARC_ROOT: "/tmp/moon-root",
    MOON_WARC_HOME: "/tmp/moon-home",
    MOON_WARC_ROOTS: "/tmp/root-a:/tmp/root-b",
    MOON_WARC_BIN: "/tmp/bin/moon-warc",
    MOON_WARC_ENGINE: "moon-run",
    MOON_WARC_MCP_TIMEOUT_MS: "1234",
    MOON_WARC_MCP_MAX_OUTPUT_BYTES: "2048",
    MOON_WARC_MCP_MAX_STDERR_BYTES: "512",
    MOON_WARC_MCP_MAX_ARCHIVE_BYTES: "4096",
    MOON_WARC_MCP_LOG_LEVEL: "debug",
    MOON_WARC_TENANT_ID: "acme",
    MOON_WARC_AGENT_ID: "agent-1",
    MOON_WARC_SCOPES: "read,run",
  });
  assert.equal(custom.rootDir, "/tmp/moon-root");
  assert.equal(custom.homeDir, "/tmp/moon-home");
  assert.deepEqual(custom.roots, ["/tmp/root-a", "/tmp/root-b"]);
  assert.equal(custom.binaryPath, "/tmp/bin/moon-warc");
  assert.equal(custom.engineMode, "moon-run");
  assert.equal(custom.timeoutMs, 1234);
  assert.equal(custom.maxOutputBytes, 2048);
  assert.equal(custom.maxStderrBytes, 512);
  assert.equal(custom.maxArchiveBytes, 4096);
  assert.equal(custom.logLevel, "debug");
  assert.equal(custom.tenantId, "acme");
  assert.equal(custom.agentId, "agent-1");
  assert.deepEqual(custom.scopes, ["read", "run"]);
  assert.deepEqual(custom.warnings, []);

  const invalid = loadConfig({
    MOON_WARC_ENGINE: "bogus",
    MOON_WARC_ADAPTER: "native",
    MOON_WARC_MCP_TIMEOUT_MS: "-5",
    MOON_WARC_MCP_MAX_OUTPUT_BYTES: "abc",
    MOON_WARC_MCP_LOG_LEVEL: "loud",
    MOON_WARC_TENANT_ID: "BAD TENANT",
    MOON_WARC_SCOPES: "read,bogus",
  });
  assert.equal(invalid.engineMode, "auto");
  assert.equal(invalid.adapter, "cli");
  assert.equal(invalid.timeoutMs, DEFAULT_TIMEOUT_MS);
  assert.equal(invalid.maxOutputBytes, DEFAULT_MAX_OUTPUT_BYTES);
  assert.equal(invalid.logLevel, "info");
  assert.equal(invalid.tenantId, "local");
  assert.deepEqual(invalid.scopes, ["read"]);
  assert.equal(invalid.warnings.length, 7);
});

test("makeResultSchema enforces success and error envelope branches", () => {
  const schema = makeResultSchema("inspect_archive", dataSchemas.inspect_archive);
  const provenance = {
    schema: "moon-warc.provenance/1",
    tool: "inspect_archive",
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
  const result = {
    archive_id: "arc_x",
    format: "warc",
    size_bytes: 1,
    sha256: `sha256:${"0".repeat(64)}`,
    records: 0,
    types: {},
    offsets: {
      first: null,
      last: null,
      total_record_bytes: 0,
      total_payload_bytes: 0,
      min_record_length: null,
      max_record_length: null,
    },
    wacz: null,
  };
  const error = {
    code: "E_INTERNAL",
    message: "x",
    retryable: false,
    request_id: "req_00000000000000000000000000",
  };
  const job = {
    job_id: "job_00000000000000000000000000",
    state: "queued",
    progress: { phase: "queued", done: 0, total: null, unit: "records", pct: null },
    poll_after_ms: 1000,
    poll_tool: "get_job_status",
  };
  assert.equal(schema.safeParse({ ok: true, status: "completed", result, job: null, provenance, warnings: [] }).success, true);
  assert.equal(schema.safeParse({ ok: true, status: "completed", result, job: null, provenance, warnings: [], error }).success, false);
  assert.equal(schema.safeParse({ ok: true, status: "accepted", result: null, job, provenance, warnings: [] }).success, true);
  assert.equal(schema.safeParse({ ok: true, status: "accepted", result, job: null, provenance, warnings: [] }).success, false);
  assert.equal(schema.safeParse({ ok: false, error, provenance }).success, true);
  assert.equal(schema.safeParse({ ok: false, provenance }).success, false);
  assert.equal(schema.safeParse({ ok: false, error, provenance, status: "completed" }).success, false);
});

test("toCallToolResult upgrades envelope self-validation failures to E_INTERNAL", () => {
  const logger = new Logger("silent");
  const bad = {
    ok: true,
    status: "completed",
    result: { archive_id: "arc_x" },
    job: null,
    provenance: { request_id: "req_00000000000000000000000000" },
    warnings: [],
  };
  const res = toCallToolResult("inspect_archive", bad, logger);
  assert.equal(res.isError, true);
  assert.equal(res.structuredContent.ok, false);
  assert.equal(res.structuredContent.error.code, "E_INTERNAL");
  assert.ok(Array.isArray(res.structuredContent.error.details.issues));
  assert.equal(res.content[0].text, JSON.stringify(res.structuredContent));
});

test("fallback snapshot extractor rejects oversized ranges and gzip bombs before allocation", async () => {
  const tmp = makeTempDir("moon-warc-snapshot-budget-");
  try {
    const row = {
      archive_id: "arc_x",
      snapshot_id: "snap_x",
      surt: "example.test/",
      url: "https://example.test/",
      timestamp: "20260101000000000",
      record_type: "response",
      http_status: 200,
      mime: "text/plain",
      digest: null,
      offset: 0,
      length: 10_000_000_000,
      record_id: null,
    };
    const plain = path.join(tmp.dir, "plain.warc");
    writeFileSync(plain, Buffer.alloc(64));
    await assert.rejects(
      () => extractSnapshotFromArchive(plain, "warc", row, { maxBodyBytes: 1024, limitName: "MAX_SNAPSHOT_BODY_BYTES" }),
      (err) => err.code === "E_LIMIT_EXCEEDED" && err.details.limit === "MAX_SNAPSHOT_BODY_BYTES",
    );
    const gz = path.join(tmp.dir, "bomb.warc.gz");
    const compressed = gzipSync(Buffer.alloc(2 * 1024 * 1024, 0x41));
    writeFileSync(gz, compressed);
    await assert.rejects(
      () =>
        extractSnapshotFromArchive(
          gz,
          "warc.gz",
          { ...row, length: compressed.length },
          { maxBodyBytes: 1024, limitName: "MAX_SNAPSHOT_BODY_BYTES" },
        ),
      (err) => err.code === "E_LIMIT_EXCEEDED" && err.details.limit === "MAX_SNAPSHOT_BODY_BYTES",
    );
  } finally {
    tmp.cleanup();
  }
});
