import assert from "node:assert/strict";
import os from "node:os";
import path from "node:path";
import { test } from "node:test";
import { resolveArchivePath, validatePathShape } from "../dist/archive.js";
import {
  DEFAULT_HTTP_PORT,
  DEFAULT_MAX_ARCHIVE_BYTES,
  DEFAULT_MAX_OUTPUT_BYTES,
  DEFAULT_TIMEOUT_MS,
  MAX_WORKERS,
  loadConfig,
} from "../dist/config.js";
import { Logger } from "../dist/log.js";
import { dataSchemas, makeResultSchema } from "../dist/result.js";
import { toCallToolResult } from "../dist/tools/envelope.js";
import { MCP_DIR, REPO_ROOT } from "./helpers.mjs";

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

test("loadConfig warns and falls back for invalid positive integers", () => {
  for (const value of ["invalid", "-1", "0", "1.5", String(Number.MAX_SAFE_INTEGER + 1)]) {
    const config = loadConfig({ MOON_WARC_MCP_TIMEOUT_MS: value });
    assert.equal(config.timeoutMs, DEFAULT_TIMEOUT_MS, value);
    assert.equal(config.warnings.length, 1, value);
    assert.match(config.warnings[0], /^MOON_WARC_MCP_TIMEOUT_MS=.*not a positive integer/);
  }
});

test("loadConfig accepts hard caps and warns when clamping larger values", () => {
  for (const [name, field, cap] of [
    ["MOON_WARC_MCP_WORKERS", "workers", MAX_WORKERS],
    ["MOON_WARC_MCP_MAX_ARCHIVE_BYTES", "maxArchiveBytes", DEFAULT_MAX_ARCHIVE_BYTES],
  ]) {
    const atCap = loadConfig({ [name]: String(cap) });
    assert.equal(atCap[field], cap, name);
    assert.deepEqual(atCap.warnings, []);

    const aboveCap = loadConfig({ [name]: String(cap + 1) });
    assert.equal(aboveCap[field], cap, name);
    assert.equal(aboveCap.warnings.length, 1, name);
    assert.match(aboveCap.warnings[0], new RegExp(`^${name}=.*exceeds hard cap ${cap}\\b`));
  }
});

test("loadConfig accepts HTTP ports 0 and 65535 and rejects invalid ports", () => {
  for (const port of [0, 65535]) {
    const config = loadConfig({ MOON_WARC_HTTP_PORT: String(port) });
    assert.equal(config.httpPort, port);
    assert.deepEqual(config.warnings, []);
  }

  for (const value of ["65536", "-1", "1.5", "invalid"]) {
    const config = loadConfig({ MOON_WARC_HTTP_PORT: value });
    assert.equal(config.httpPort, DEFAULT_HTTP_PORT, value);
    assert.equal(config.warnings.length, 1, value);
    assert.match(config.warnings[0], /^MOON_WARC_HTTP_PORT=.*not a port number/);
  }
});

test("loadConfig deduplicates canonical roots in first-seen order", () => {
  const src = path.join(MCP_DIR, "src");
  const config = loadConfig({
    MOON_WARC_ROOTS: [` ${src} `, "", MCP_DIR, `${src}${path.sep}.`, MCP_DIR].join(path.delimiter),
  });
  assert.deepEqual(config.roots, [src, MCP_DIR]);
  assert.deepEqual(config.warnings, []);
});

test("loadConfig defaults blank roots but warns when a list has no directories", () => {
  const defaultRoots = [...new Set([process.cwd(), REPO_ROOT])];
  for (const value of ["", "   "]) {
    const config = loadConfig({ MOON_WARC_ROOTS: value });
    assert.deepEqual(config.roots, defaultRoots);
    assert.deepEqual(config.warnings, []);
  }

  const empty = loadConfig({ MOON_WARC_ROOTS: ["", " ", ""].join(path.delimiter) });
  assert.deepEqual(empty.roots, [process.cwd()]);
  assert.equal(empty.warnings.length, 1);
  assert.match(empty.warnings[0], /^MOON_WARC_ROOTS is empty/);
});

test("loadConfig trims HTTP lists, drops empty entries and keeps the first occurrence", () => {
  const config = loadConfig({
    MOON_WARC_HTTP_PUBLIC_HOSTS: " b.example, ,a.example, b.example,",
    MOON_WARC_HTTP_ALLOWED_ORIGINS: "https://a.example, https://b.example,https://a.example ",
  });
  assert.deepEqual(config.httpPublicHosts, ["b.example", "a.example"]);
  assert.deepEqual(config.httpAllowedOrigins, ["https://a.example", "https://b.example"]);
  assert.deepEqual(config.warnings, []);
});

test("loadConfig parses HTTP boolean flags independently", () => {
  for (const [value, expected] of [
    ["1", true],
    ["true", true],
    ["yes", true],
    [" YeS ", true],
    ["0", false],
    ["false", false],
  ]) {
    const proxy = loadConfig({ MOON_WARC_HTTP_TRUSTED_PROXY: value });
    assert.equal(proxy.httpTrustedProxy, expected, value);
    assert.equal(proxy.httpAllowInsecureBind, false);
    assert.deepEqual(proxy.warnings, []);

    const bind = loadConfig({ MOON_WARC_HTTP_ALLOW_INSECURE_BIND: value });
    assert.equal(bind.httpAllowInsecureBind, expected, value);
    assert.equal(bind.httpTrustedProxy, false);
    assert.deepEqual(bind.warnings, []);
  }
});

test("makeResultSchema enforces success and error envelope branches", () => {
  const schema = makeResultSchema("inspect_archive", dataSchemas.inspect_archive);
  const provenance = {
    schema: "moon-warc.provenance/1",
    tool: "inspect_archive",
    tool_version: "0.9.0",
    contract_version: "moon-warc.mcp/1",
    engine_version: "0.9.0",
    moon_warc_version: "0.9.0",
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
