import assert from "node:assert/strict";
import os from "node:os";
import path from "node:path";
import { test } from "node:test";
import { resolveArchivePath, validatePathShape } from "../dist/archive.js";
import {
  DEFAULT_MAX_ARCHIVE_BYTES,
  DEFAULT_MAX_OUTPUT_BYTES,
  DEFAULT_TIMEOUT_MS,
  loadConfig,
} from "../dist/config.js";
import { REPO_ROOT } from "./helpers.mjs";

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
