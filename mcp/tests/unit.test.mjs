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
import {
  AppError,
  ERROR_CODES,
  mapErrno,
  sanitizeHostPaths,
  sanitizeMessage,
  sanitizeStderrTail,
} from "../dist/errors.js";
import { encodeCrockfordBase32, snapshotIdFor } from "../dist/ids.js";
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


test("sanitizeHostPaths keeps basenames and surrounding punctuation for multiple absolute paths", () => {
  assert.equal(
    sanitizeHostPaths("/var/records/one.warc,/mnt/logs/two.warc (input='D:\\exports\\three.warc')"),
    "one.warc,two.warc (input='three.warc')",
  );
});

test("sanitizeHostPaths recognizes Windows drive paths with forward slashes and UNC paths", () => {
  assert.equal(sanitizeHostPaths("source=c:/exports/month/copy.warc"), "source=copy.warc");
  assert.equal(sanitizeHostPaths("\\\\files\\exports\\month\\copy.warc"), "copy.warc");
});

test("sanitizeHostPaths leaves URL paths and relative paths intact", () => {
  const urls = "https://example.org/warcs/D:/records/entry.warc //example.org/warcs/news.warc";
  const relative = "records/one.warc ./records/two.warc ../logs/three.warc .\\exports\\four.warc D:logs\\five.warc";
  assert.equal(sanitizeHostPaths(urls), urls);
  assert.equal(sanitizeHostPaths(relative), relative);
});

test("sanitizeMessage replaces controls, folds line breaks and trims whitespace", () => {
  assert.equal(sanitizeMessage(" \0read\u001ffailed\r\n\t on\u007f\u0085disk\u009f "), "read failed on disk");
});

test("sanitizeMessage counts the ellipsis within the length limit after cleaning", () => {
  const full = "x".repeat(1024);
  assert.equal(sanitizeMessage("  " + full + "\n"), full);
  assert.equal(sanitizeMessage(full + "y"), "x".repeat(1023) + "…");
  assert.equal(sanitizeMessage("abcdef", 4), "abc…");
});

test("sanitizeStderrTail removes host directories and folds controls before truncation", () => {
  const stderr = "read\0/var/records/one.warc\u001fD:\\exports\\two.warc\r\n";
  assert.equal(sanitizeStderrTail(stderr), "read one.warc two.warc");
  assert.equal(sanitizeStderrTail(stderr, 14), "read one.warc…");
  assert.equal(sanitizeStderrTail("x".repeat(513)), "x".repeat(511) + "…");
});

test("mapErrno reports only the basename for missing or inaccessible paths", () => {
  const target = "D:\\exports\\daily.warc";
  for (const code of ["ENOENT", "ENOTDIR"]) {
    const error = mapErrno({ code }, target);
    assert.ok(error instanceof AppError);
    assert.equal(error.code, "E_PATH_NOT_FOUND");
    assert.equal(error.message, "Path not found: daily.warc");
    assert.deepEqual(error.details, { basename: "daily.warc" });
  }
  const denied = mapErrno({ code: "EACCES" }, target);
  assert.equal(denied.code, "E_FORBIDDEN");
  assert.equal(denied.message, "Permission denied while accessing: daily.warc");
  assert.deepEqual(denied.details, { reason: "permission_denied" });
});

test("mapErrno sanitizes paths in ELOOP and unexpected filesystem error messages", () => {
  const target = "/var/records/cycle.warc";
  const cause = (code) => Object.assign(new Error(`${code}: realpath '${target}'`), { code });
  const loop = mapErrno(cause("ELOOP"), target);
  assert.equal(loop.code, "E_INVALID_ARGUMENT");
  assert.deepEqual(loop.details, { reason: "invalid_path" });
  assert.equal(loop.message, "Invalid path: ELOOP: realpath 'cycle.warc'");

  const unexpected = mapErrno(cause("EIO"), target);
  assert.equal(unexpected.code, "E_INTERNAL");
  assert.equal(unexpected.message, "Failed to access path: EIO: realpath 'cycle.warc'");
});

test("AppError defaults retryable by code and honors explicit overrides", () => {
  const retryable = ["E_UPSTREAM_TIMEOUT", "E_RATE_LIMITED", "E_INTERNAL"];
  for (const code of ERROR_CODES) {
    assert.equal(new AppError(code, "failure").retryable, retryable.includes(code), code);
  }
  assert.equal(new AppError("E_INTERNAL", "failure", { retryable: false }).retryable, false);
  assert.equal(new AppError("E_FORBIDDEN", "failure", { retryable: true }).retryable, true);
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

test("snapshotIdFor matches CLI snapshot_id_for known vectors", () => {
  const vectors = [
    ["arc_TEST", 0, 454, "snap_95X1KF613W0F3GYF0G5JPT14P0"],
    ["arc_TEST", 100, 120, "snap_FX7V34NXJ5J4NEC43BYGV7GDSR"],
    ["arc_TEST", 0, 0, "snap_V10EGQR59EWC88PHKTHSYASM44"],
    ["arc_01J0000000000000000000000", 123456789, 987654321, "snap_ZRKJ8W7MQ7FN37AWYRD8HTX3MG"],
    ["sample", 765, 1046, "snap_FN6KEPSQ2NM06KZ8N421MZ4M5G"],
  ];
  for (const [archiveId, offset, length, expected] of vectors) {
    assert.equal(snapshotIdFor(archiveId, offset, length), expected, `${archiveId}:${offset}:${length}`);
  }
  assert.equal(encodeCrockfordBase32(new Uint8Array(16)), "00000000000000000000000000");
  assert.equal(encodeCrockfordBase32(new Uint8Array(16).fill(255)), "ZZZZZZZZZZZZZZZZZZZZZZZZZW");
});
