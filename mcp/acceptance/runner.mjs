#!/usr/bin/env node
import { spawn, spawnSync } from "node:child_process";
import { createHash } from "node:crypto";
import { existsSync, mkdirSync, mkdtempSync, readFileSync, readdirSync, rmSync, writeFileSync } from "node:fs";
import os from "node:os";
import path from "node:path";
import { fileURLToPath } from "node:url";
import { isDeepStrictEqual } from "node:util";
import { gzipSync } from "node:zlib";

const ACCEPTANCE_DIR = path.dirname(fileURLToPath(import.meta.url));
const REPO_ROOT = path.resolve(ACCEPTANCE_DIR, "../..");
const FIXTURES_DIR = path.join(ACCEPTANCE_DIR, "fixtures");
const SUITE_DIR = path.join(ACCEPTANCE_DIR, "suite");
const WORKFLOWS_DIR = path.join(ACCEPTANCE_DIR, "workflows");
const EXPECTED_TOOLS = [
  "register_archive",
  "inspect_archive",
  "validate_archive",
  "search_snapshots",
  "get_snapshot",
  "compare_snapshots",
  "extract_content",
  "analyze_corpus_quality",
  "deduplicate_corpus",
  "export_dataset",
  "get_job_status",
  "cancel_job",
];
const TRUST = {
  register_archive: "mixed",
  inspect_archive: "untrusted",
  validate_archive: "untrusted",
  search_snapshots: "untrusted",
  get_snapshot: "untrusted",
  compare_snapshots: "untrusted",
  extract_content: "untrusted",
  analyze_corpus_quality: "untrusted",
  deduplicate_corpus: "untrusted",
  export_dataset: "untrusted",
  get_job_status: "mixed",
  cancel_job: "mixed",
};
const ARTIFACT_KINDS = [
  "validation_report",
  "inspect_report",
  "cdxj_index",
  "corpus_jsonl",
  "corpus_quality_report",
  "dedup_report",
  "dataset_export",
  "dataset_manifest",
  "snapshot_body",
  "comparison_report",
];
const B32 = "0123456789ABCDEFGHJKMNPQRSTVWXYZ";
const RE = {
  arc: /^arc_[0-9A-HJKMNP-TV-Z]{26}$/,
  snap: /^snap_[0-9A-HJKMNP-TV-Z]{26}$/,
  job: /^job_[0-9A-HJKMNP-TV-Z]{26}$/,
  art: /^art_[0-9A-HJKMNP-TV-Z]{26}$/,
  req: /^req_[0-9A-HJKMNP-TV-Z]{26}$/,
  sha: /^sha256:[0-9a-f]{64}$/,
  code: /^E_[A-Z_]+$/,
};

function parseArgs(argv) {
  const opts = {
    transport: "stdio",
    serverDir: REPO_ROOT,
    bin: null,
    only: null,
    workflow: null,
    out: path.join(ACCEPTANCE_DIR, "tasks"),
    summary: path.join(ACCEPTANCE_DIR, "summary.json"),
    summaryMd: path.join(ACCEPTANCE_DIR, "summary.md"),
    workflowsOut: path.join(ACCEPTANCE_DIR, "workflows.json"),
    timeoutMs: 120000,
    keepHome: false,
    verbose: false,
    url: null,
    token: null,
  };
  for (let i = 0; i < argv.length; i += 1) {
    const arg = argv[i];
    const next = () => {
      i += 1;
      if (i >= argv.length) throw new Error(`missing value for ${arg}`);
      return argv[i];
    };
    if (arg === "--transport") opts.transport = next();
    else if (arg === "--server-dir") opts.serverDir = path.resolve(next());
    else if (arg === "--bin") opts.bin = path.resolve(next());
    else if (arg === "--only") opts.only = next();
    else if (arg === "--workflow") opts.workflow = next();
    else if (arg === "--out") opts.out = path.resolve(next());
    else if (arg === "--summary") opts.summary = path.resolve(next());
    else if (arg === "--summary-md") opts.summaryMd = path.resolve(next());
    else if (arg === "--workflows-out") opts.workflowsOut = path.resolve(next());
    else if (arg === "--timeout") opts.timeoutMs = Number(next());
    else if (arg === "--keep-home") opts.keepHome = true;
    else if (arg === "--verbose") opts.verbose = true;
    else if (arg === "--url") opts.url = next();
    else if (arg === "--token") opts.token = next();
    else if (arg === "--help" || arg === "-h") {
      console.log("Usage: node mcp/acceptance/runner.mjs [--transport stdio|http] [--server-dir DIR] [--bin PATH] [--only A01,H01] [--workflow ID] [--out DIR] [--summary FILE] [--summary-md FILE] [--workflows-out FILE] [--timeout MS] [--keep-home] [--verbose]");
      process.exit(0);
    } else throw new Error(`unknown argument: ${arg}`);
  }
  if (!Number.isFinite(opts.timeoutMs) || opts.timeoutMs < 1000) throw new Error("--timeout must be >= 1000 ms");
  return opts;
}

function isObj(value) {
  return value !== null && typeof value === "object" && !Array.isArray(value);
}

function snapshotIdFor(archiveId, offset, length) {
  const digest = createHash("sha256").update(`${archiveId}\0${offset}\0${length}`, "utf8").digest().subarray(0, 16);
  let bits = 0;
  let value = 0;
  let out = "";
  for (const byte of digest) {
    value = (value << 8) | byte;
    bits += 8;
    while (bits >= 5) {
      out += B32[(value >>> (bits - 5)) & 31];
      bits -= 5;
    }
  }
  if (bits > 0) out += B32[(value << (5 - bits)) & 31];
  return `snap_${out}`;
}

function loadTasks() {
  const files = readdirSync(SUITE_DIR).filter((name) => name.endsWith(".json")).sort();
  const tasks = files.map((name) => JSON.parse(readFileSync(path.join(SUITE_DIR, name), "utf8")));
  for (const task of tasks) {
    for (const field of ["id", "workflow", "tool", "input", "expected", "assertions"]) {
      if (!(field in task)) throw new Error(`task ${task.id ?? "?"} missing field ${field}`);
    }
  }
  return tasks;
}

function loadRecipes() {
  return readdirSync(WORKFLOWS_DIR)
    .filter((name) => name.endsWith(".json"))
    .sort()
    .map((name) => JSON.parse(readFileSync(path.join(WORKFLOWS_DIR, name), "utf8")));
}

function resolveFixture(rel, generatedDir) {
  const generated = path.join(generatedDir, rel);
  if (existsSync(generated)) return generated;
  const committed = path.join(FIXTURES_DIR, rel);
  if (existsSync(committed)) return committed;
  throw new Error(`fixture not found: ${rel}`);
}

function warcRecord({ type, url, date, body, contentType, status = 200, headers = {}, recordId }) {
  const bodyBuf = Buffer.isBuffer(body) ? body : Buffer.from(body ?? "", "utf8");
  const lines = ["WARC/1.1", `WARC-Type: ${type}`, `WARC-Record-ID: ${recordId}`, `WARC-Date: ${date}`];
  if (url) lines.push(`WARC-Target-URI: ${url}`);
  let payload;
  if (type === "response") {
    const httpHeaders = { "Content-Type": contentType ?? "text/html; charset=utf-8", ...headers };
    const httpLines = [`HTTP/1.1 ${status} ${status === 200 ? "OK" : "Status"}`];
    for (const [key, value] of Object.entries(httpHeaders)) httpLines.push(`${key}: ${value}`);
    payload = Buffer.concat([Buffer.from(`${httpLines.join("\r\n")}\r\n\r\n`, "latin1"), bodyBuf]);
    lines.push("Content-Type: application/http; msgtype=response");
  } else {
    payload = bodyBuf;
    lines.push(`Content-Type: ${contentType ?? "application/warc-fields"}`);
  }
  lines.push(`Content-Length: ${payload.length}`);
  return Buffer.concat([Buffer.from(`${lines.join("\r\n")}\r\n\r\n`, "latin1"), payload, Buffer.from("\r\n\r\n", "latin1")]);
}

function writeBigWarc(filePath) {
  const body = Buffer.alloc(8 * 1024 * 1024 + 1, 0x41);
  const record = warcRecord({
    type: "response",
    url: "https://big.test/page",
    date: "2026-01-01T00:00:00Z",
    body,
    contentType: "text/html; charset=utf-8",
    recordId: "<urn:uuid:00000000-0000-4000-8000-00000000b16b>",
  });
  writeFileSync(filePath, record);
}

function writeLargeWarcGz(filePath) {
  let seed = 123456789;
  const next = () => {
    seed ^= seed << 13;
    seed ^= seed >>> 17;
    seed ^= seed << 5;
    return seed >>> 0;
  };
  const randomBuf = (size) => {
    const buf = Buffer.allocUnsafe(size);
    for (let i = 0; i < size; i += 4) buf.writeUInt32LE(next(), i);
    return buf;
  };
  const chunks = [];
  const info = Buffer.from("software: moon-warc-acceptance\r\nformat: WARC File Format 1.1\r\n", "latin1");
  chunks.push(
    gzipSync(
      warcRecord({
        type: "warcinfo",
        date: "2026-01-01T00:00:00Z",
        body: info,
        contentType: "application/warc-fields",
        recordId: "<urn:uuid:00000000-0000-4000-8000-000000000000>",
      }),
    ),
  );
  for (let i = 1; i <= 34; i += 1) {
    const record = warcRecord({
      type: "response",
      url: `https://large.test/page/${i}`,
      date: `2026-01-${String((i % 28) + 1).padStart(2, "0")}T00:00:00Z`,
      body: randomBuf(1000000),
      contentType: "application/octet-stream",
      recordId: `<urn:uuid:00000000-0000-4000-8000-${String(i).padStart(12, "0")}>`,
    });
    chunks.push(gzipSync(record));
  }
  writeFileSync(filePath, Buffer.concat(chunks));
}

function prepareFixtures(generatedDir, tasks) {
  const text = JSON.stringify(tasks);
  if (text.includes("$FIXTURE/big.warc")) writeBigWarc(path.join(generatedDir, "big.warc"));
  if (text.includes("$FIXTURE/large.warc.gz")) writeLargeWarcGz(path.join(generatedDir, "large.warc.gz"));
}

function needsSqliteFlag() {
  const probe = spawnSync(process.execPath, ["-e", "require('node:sqlite')"], { stdio: "ignore" });
  return probe.status !== 0;
}

function resolveBin(opts) {
  if (opts.bin) {
    if (!existsSync(opts.bin)) throw new Error(`--bin not found: ${opts.bin}`);
    return opts.bin;
  }
  const candidates = [
    ["_build", "native", "release", "build", "cmd", "moon-warc", "moon-warc.exe"],
    ["_build", "native", "release", "build", "cmd", "moon-warc", "moon-warc"],
    ["_build", "native", "debug", "build", "cmd", "moon-warc", "moon-warc.exe"],
    ["_build", "native", "debug", "build", "cmd", "moon-warc", "moon-warc"],
  ];
  for (const parts of candidates) {
    const candidate = path.join(opts.serverDir, ...parts);
    if (existsSync(candidate)) return candidate;
  }
  return null;
}

function probeCliVersion(bin) {
  if (!bin) return null;
  const result = spawnSync(bin, ["--version"], { encoding: "utf8", timeout: 15000 });
  if (result.status !== 0) return null;
  const match = /moon-warc\s+(\S+)/.exec(result.stdout ?? "");
  return match ? match[1] : null;
}

function gitCommit(dir) {
  const result = spawnSync("git", ["-C", dir, "rev-parse", "--short", "HEAD"], { encoding: "utf8" });
  if (result.status !== 0) return null;
  return (result.stdout ?? "").trim() || null;
}

function buildServerEnv(opts, ctx, bin) {
  const env = {
    ...process.env,
    MOON_WARC_HOME: ctx.homeDir,
    MOON_WARC_ROOTS: [ctx.serverDir, ctx.repoRoot, ctx.fixturesDir, ctx.generatedDir, os.tmpdir()].join(path.delimiter),
    MOON_WARC_MCP_LOG_LEVEL: "error",
  };
  if (bin) env.MOON_WARC_BIN = bin;
  if (ctx.serverCommit) env.MOON_WARC_SOURCE_COMMIT = ctx.serverCommit;
  return env;
}

function createStdioTransport({ serverDir, env, timeoutMs }) {
  const entry = path.join(serverDir, "mcp", "dist", "index.js");
  if (!existsSync(entry)) throw new Error(`MCP server not built: ${entry} (run cd mcp && npm ci && npm run build)`);
  const args = [...(needsSqliteFlag() ? ["--experimental-sqlite"] : []), entry];
  const child = spawn(process.execPath, args, { cwd: serverDir, env, stdio: ["pipe", "pipe", "pipe"] });
  let nextId = 0;
  let buffer = "";
  let closed = false;
  let exitInfo = null;
  const pending = new Map();
  const stderrChunks = [];
  const failAll = (err) => {
    for (const item of pending.values()) {
      clearTimeout(item.timer);
      item.reject(err);
    }
    pending.clear();
  };
  child.stdout.setEncoding("utf8");
  child.stdout.on("data", (chunk) => {
    buffer += chunk;
    let index;
    while ((index = buffer.indexOf("\n")) >= 0) {
      const line = buffer.slice(0, index).trim();
      buffer = buffer.slice(index + 1);
      if (!line) continue;
      let message;
      try {
        message = JSON.parse(line);
      } catch {
        continue;
      }
      if (message.id !== undefined && pending.has(message.id)) {
        const item = pending.get(message.id);
        pending.delete(message.id);
        clearTimeout(item.timer);
        if (message.error) item.reject(new Error(`JSON-RPC error ${message.error.code}: ${message.error.message}`));
        else item.resolve(message.result);
      }
    }
  });
  child.stderr.setEncoding("utf8");
  child.stderr.on("data", (chunk) => {
    stderrChunks.push(chunk);
    while (stderrChunks.join("").length > 65536) stderrChunks.shift();
  });
  child.on("error", (err) => {
    closed = true;
    failAll(err);
  });
  child.on("exit", (code, signal) => {
    closed = true;
    exitInfo = { code, signal };
    failAll(new Error(`MCP server exited (code=${code}, signal=${signal})`));
  });
  const request = (method, params, ms = timeoutMs) =>
    new Promise((resolve, reject) => {
      if (closed) {
        reject(new Error(`MCP server is not running${exitInfo ? ` (code=${exitInfo.code}, signal=${exitInfo.signal})` : ""}`));
        return;
      }
      const id = ++nextId;
      const timer = setTimeout(() => {
        pending.delete(id);
        reject(new Error(`timeout after ${ms}ms: ${method}`));
      }, ms);
      pending.set(id, { resolve, reject, timer });
      try {
        child.stdin.write(`${JSON.stringify({ jsonrpc: "2.0", id, method, params })}\n`);
      } catch (err) {
        clearTimeout(timer);
        pending.delete(id);
        reject(err);
      }
    });
  const notify = (method, params) => {
    if (closed) return;
    try {
      child.stdin.write(`${JSON.stringify({ jsonrpc: "2.0", method, params })}\n`);
    } catch {
      return;
    }
  };
  const stderrTail = () => stderrChunks.join("").slice(-4000);
  const close = async () => {
    if (closed) return;
    try {
      child.stdin.end();
    } catch {
      return;
    }
    child.kill("SIGTERM");
    await new Promise((resolve) => {
      const timer = setTimeout(() => {
        try {
          child.kill("SIGKILL");
        } catch {
          return;
        }
        resolve();
      }, 2000);
      child.once("close", () => {
        clearTimeout(timer);
        resolve();
      });
    });
  };
  return { request, notify, stderrTail, close, isClosed: () => closed };
}

function createHttpTransport() {
  return {
    stub: true,
    request: async () => {
      throw new Error("HTTP transport is reserved for Week 5");
    },
    notify: () => {},
    stderrTail: () => "",
    close: async () => {},
    isClosed: () => false,
  };
}

async function connectMcp(transport) {
  const init = await transport.request("initialize", {
    protocolVersion: "2026-07-28",
    capabilities: {},
    clientInfo: { name: "moon-warc-acceptance", version: "0.1.0" },
  });
  transport.notify("notifications/initialized", {});
  const list = await transport.request("tools/list", {});
  const tools = Array.isArray(list?.tools) ? list.tools : [];
  return { init, tools };
}

function check(condition, message, errors) {
  if (!condition) errors.push(message);
}

function checkStr(value, label, errors, { nullable = false, min = 0, max = Infinity } = {}) {
  if (nullable && value === null) return;
  check(typeof value === "string" && value.length >= min && value.length <= max, `${label} invalid`, errors);
}

function checkInt(value, label, errors, { nullable = false, min = 0 } = {}) {
  if (nullable && value === null) return;
  check(Number.isInteger(value) && value >= min, `${label} invalid`, errors);
}

function checkBool(value, label, errors) {
  check(typeof value === "boolean", `${label} invalid`, errors);
}

function checkEnum(value, values, label, errors) {
  check(values.includes(value), `${label} invalid`, errors);
}

function checkRegex(value, re, label, errors) {
  check(typeof value === "string" && re.test(value), `${label} invalid`, errors);
}

function checkObj(value, label, errors) {
  check(isObj(value), `${label} invalid`, errors);
}

function checkArray(value, label, errors) {
  check(Array.isArray(value), `${label} invalid`, errors);
}

function validateJobHandle(job, errors) {
  checkObj(job, "job handle", errors);
  if (!isObj(job)) return;
  checkRegex(job.job_id, RE.job, "job.job_id", errors);
  checkEnum(job.state, ["queued", "running", "cancelling", "interrupted"], "job.state", errors);
  checkObj(job.progress, "job.progress", errors);
  check(Number.isInteger(job.poll_after_ms) && job.poll_after_ms >= 250 && job.poll_after_ms <= 5000, "job.poll_after_ms invalid", errors);
  check(job.poll_tool === "get_job_status", "job.poll_tool invalid", errors);
}

function validateErrorBody(error, errors) {
  checkObj(error, "error body", errors);
  if (!isObj(error)) return;
  checkRegex(error.code, RE.code, "error.code", errors);
  checkStr(error.message, "error.message", errors, { max: 1024 });
  checkBool(error.retryable, "error.retryable", errors);
  checkRegex(error.request_id, RE.req, "error.request_id", errors);
  if (error.details !== undefined) checkObj(error.details, "error.details", errors);
}

function validateArtifactRef(artifact, label, errors) {
  checkObj(artifact, label, errors);
  if (!isObj(artifact)) return;
  checkRegex(artifact.artifact_id, RE.art, `${label}.artifact_id`, errors);
  checkEnum(artifact.kind, ARTIFACT_KINDS, `${label}.kind`, errors);
  checkStr(artifact.media_type, `${label}.media_type`, errors);
  checkEnum(artifact.encoding, ["identity", "gzip"], `${label}.encoding`, errors);
  checkInt(artifact.size_bytes, `${label}.size_bytes`, errors);
  checkRegex(artifact.sha256, RE.sha, `${label}.sha256`, errors);
  checkEnum(artifact.retention_class, ["ephemeral", "standard", "pinned"], `${label}.retention_class`, errors);
  check(artifact.expires_at === null || typeof artifact.expires_at === "string", `${label}.expires_at invalid`, errors);
  checkBool(artifact.partial, `${label}.partial`, errors);
}

function validateProvenance(tool, envelope, cliVersion) {
  const errors = [];
  const p = envelope.provenance;
  checkObj(p, "provenance", errors);
  if (!isObj(p)) return errors;
  check(p.schema === "moon-warc.provenance/1", "provenance.schema invalid", errors);
  check(p.tool === tool, "provenance.tool mismatch", errors);
  checkStr(p.tool_version, "provenance.tool_version", errors, { min: 1 });
  check(p.contract_version === "moon-warc.mcp/1", "provenance.contract_version invalid", errors);
  checkStr(p.engine_version, "provenance.engine_version", errors, { min: 1 });
  checkStr(p.moon_warc_version, "provenance.moon_warc_version", errors, { min: 1 });
  if (cliVersion) check(p.moon_warc_version === cliVersion, `provenance.moon_warc_version ${p.moon_warc_version} != CLI ${cliVersion}`, errors);
  checkEnum(p.adapter, ["cli", "native"], "provenance.adapter", errors);
  checkRegex(p.request_id, RE.req, "provenance.request_id", errors);
  checkStr(p.tenant_id, "provenance.tenant_id", errors, { min: 1 });
  checkStr(p.agent_id, "provenance.agent_id", errors, { min: 1 });
  checkRegex(p.inputs_hash, RE.sha, "provenance.inputs_hash", errors);
  check(typeof p.generated_at === "string" && !Number.isNaN(Date.parse(p.generated_at)), "provenance.generated_at invalid", errors);
  checkEnum(p.content_trust, ["trusted", "mixed", "untrusted"], "provenance.content_trust", errors);
  if (envelope.ok === true && TRUST[tool]) check(p.content_trust === TRUST[tool], `provenance.content_trust ${p.content_trust} != ${TRUST[tool]}`, errors);
  if (p.archive_id !== undefined) checkRegex(p.archive_id, RE.arc, "provenance.archive_id", errors);
  if (p.archive_sha256 !== undefined) checkRegex(p.archive_sha256, RE.sha, "provenance.archive_sha256", errors);
  if (p.snapshot_ids !== undefined) check(Array.isArray(p.snapshot_ids) && p.snapshot_ids.every((id) => RE.snap.test(id)), "provenance.snapshot_ids invalid", errors);
  if (p.job_id !== undefined) checkRegex(p.job_id, RE.job, "provenance.job_id", errors);
  if (p.artifact_ids !== undefined) check(Array.isArray(p.artifact_ids) && p.artifact_ids.every((id) => RE.art.test(id)), "provenance.artifact_ids invalid", errors);
  if (p.idempotency_replayed !== undefined) checkBool(p.idempotency_replayed, "provenance.idempotency_replayed", errors);
  if (p.warnings !== undefined) checkArray(p.warnings, "provenance.warnings", errors);
  if (envelope.ok === true && envelope.status === "completed" && isObj(envelope.result)) {
    const result = envelope.result;
    if (tool === "register_archive") {
      check(p.archive_id === result.archive_id, "provenance.archive_id mismatch", errors);
      check(p.archive_sha256 === result.sha256, "provenance.archive_sha256 mismatch", errors);
    } else if (tool === "inspect_archive" || tool === "search_snapshots") {
      check(p.archive_id === result.archive_id, "provenance.archive_id mismatch", errors);
      check(RE.sha.test(p.archive_sha256 ?? ""), "provenance.archive_sha256 missing", errors);
    } else if (tool === "validate_archive") {
      check(p.archive_id === result.archive_id, "provenance.archive_id mismatch", errors);
      check(RE.sha.test(p.archive_sha256 ?? ""), "provenance.archive_sha256 missing", errors);
      check(RE.job.test(p.job_id ?? ""), "provenance.job_id missing", errors);
      if (result.artifact) check(Array.isArray(p.artifact_ids) && p.artifact_ids.includes(result.artifact.artifact_id), "provenance.artifact_ids missing artifact", errors);
    } else if (tool === "get_snapshot") {
      check(p.archive_id === result.archive_id, "provenance.archive_id mismatch", errors);
      check(Array.isArray(p.snapshot_ids) && p.snapshot_ids.length === 1 && p.snapshot_ids[0] === result.snapshot_id, "provenance.snapshot_ids mismatch", errors);
    } else if (tool === "compare_snapshots") {
      const expected = [result.left?.snapshot_id, result.right?.snapshot_id];
      check(Array.isArray(p.snapshot_ids) && expected.every((id) => p.snapshot_ids.includes(id)), "provenance.snapshot_ids missing compared snapshots", errors);
      if (result.left?.archive_id === result.right?.archive_id) check(p.archive_id === result.left.archive_id, "provenance.archive_id mismatch", errors);
      else check(p.archive_id === undefined, "provenance.archive_id must be omitted for cross-archive compare", errors);
    }
  }
  return errors;
}

function validateResult(tool, result) {
  const errors = [];
  if (!isObj(result)) return ["result must be an object"];
  const formats = ["warc", "warc.gz", "wacz"];
  if (tool === "register_archive") {
    checkRegex(result.archive_id, RE.arc, "result.archive_id", errors);
    checkStr(result.tenant_id, "result.tenant_id", errors);
    checkStr(result.owner_agent_id, "result.owner_agent_id", errors);
    checkEnum(result.visibility, ["private", "tenant"], "result.visibility", errors);
    checkRegex(result.sha256, RE.sha, "result.sha256", errors);
    checkInt(result.size_bytes, "result.size_bytes", errors);
    checkEnum(result.format, formats, "result.format", errors);
    checkObj(result.source, "result.source", errors);
    check(result.title === null || typeof result.title === "string", "result.title invalid", errors);
    checkObj(result.metadata, "result.metadata", errors);
    checkStr(result.created_at, "result.created_at", errors);
    checkBool(result.deduplicated, "result.deduplicated", errors);
  } else if (tool === "inspect_archive") {
    checkRegex(result.archive_id, RE.arc, "result.archive_id", errors);
    checkEnum(result.format, formats, "result.format", errors);
    checkInt(result.size_bytes, "result.size_bytes", errors);
    checkRegex(result.sha256, RE.sha, "result.sha256", errors);
    checkInt(result.records, "result.records", errors);
    checkObj(result.types, "result.types", errors);
    checkObj(result.offsets, "result.offsets", errors);
    if (isObj(result.offsets)) {
      checkInt(result.offsets.first, "result.offsets.first", errors, { nullable: true });
      checkInt(result.offsets.last, "result.offsets.last", errors, { nullable: true });
      checkInt(result.offsets.total_record_bytes, "result.offsets.total_record_bytes", errors, { min: -Infinity });
      checkInt(result.offsets.total_payload_bytes, "result.offsets.total_payload_bytes", errors, { min: -Infinity });
      checkInt(result.offsets.min_record_length, "result.offsets.min_record_length", errors, { nullable: true });
      checkInt(result.offsets.max_record_length, "result.offsets.max_record_length", errors, { nullable: true });
    }
    if (result.wacz !== null) {
      checkObj(result.wacz, "result.wacz", errors);
      if (isObj(result.wacz)) {
        checkStr(result.wacz.wacz_version, "result.wacz.wacz_version", errors);
        checkArray(result.wacz.archive_paths, "result.wacz.archive_paths", errors);
        checkArray(result.wacz.index_paths, "result.wacz.index_paths", errors);
        checkBool(result.wacz.lists_truncated, "result.wacz.lists_truncated", errors);
      }
    }
  } else if (tool === "validate_archive") {
    checkRegex(result.archive_id, RE.arc, "result.archive_id", errors);
    checkEnum(result.format, formats, "result.format", errors);
    checkEnum(result.mode, ["strict", "compat"], "result.mode", errors);
    checkBool(result.valid, "result.valid", errors);
    checkInt(result.record_count, "result.record_count", errors);
    checkInt(result.error_count, "result.error_count", errors);
    checkInt(result.warning_count, "result.warning_count", errors);
    checkArray(result.diagnostics, "result.diagnostics", errors);
    if (Array.isArray(result.diagnostics)) {
      for (const [index, diagnostic] of result.diagnostics.entries()) {
        const label = `result.diagnostics[${index}]`;
        checkObj(diagnostic, label, errors);
        if (!isObj(diagnostic)) continue;
        checkEnum(diagnostic.severity, ["error", "warning"], `${label}.severity`, errors);
        checkStr(diagnostic.code, `${label}.code`, errors);
        checkInt(diagnostic.record_index, `${label}.record_index`, errors, { min: -1 });
        checkInt(diagnostic.offset, `${label}.offset`, errors);
        checkStr(diagnostic.message, `${label}.message`, errors);
      }
    }
    checkBool(result.diagnostics_truncated, "result.diagnostics_truncated", errors);
    check(result.wacz_verified === null || typeof result.wacz_verified === "boolean", "result.wacz_verified invalid", errors);
    check(result.wacz_version === null || typeof result.wacz_version === "string", "result.wacz_version invalid", errors);
    if (result.artifact !== null) validateArtifactRef(result.artifact, "result.artifact", errors);
  } else if (tool === "search_snapshots") {
    checkRegex(result.archive_id, RE.arc, "result.archive_id", errors);
    checkArray(result.items, "result.items", errors);
    check(result.next_cursor === null || typeof result.next_cursor === "string", "result.next_cursor invalid", errors);
    checkBool(result.has_more, "result.has_more", errors);
    check(result.total_estimate === null || Number.isInteger(result.total_estimate), "result.total_estimate invalid", errors);
    checkObj(result.index, "result.index", errors);
    if (Array.isArray(result.items)) {
      for (const [index, item] of result.items.entries()) {
        const label = `result.items[${index}]`;
        checkObj(item, label, errors);
        if (!isObj(item)) continue;
        checkRegex(item.snapshot_id, RE.snap, `${label}.snapshot_id`, errors);
        check(item.snapshot_id === snapshotIdFor(result.archive_id, item.offset, item.length), `${label}.snapshot_id not deterministic`, errors);
        checkStr(item.url, `${label}.url`, errors);
        checkStr(item.surt, `${label}.surt`, errors);
        checkStr(item.timestamp, `${label}.timestamp`, errors);
        checkInt(item.offset, `${label}.offset`, errors);
        checkInt(item.length, `${label}.length`, errors);
      }
    }
  } else if (tool === "get_snapshot") {
    checkRegex(result.archive_id, RE.arc, "result.archive_id", errors);
    checkRegex(result.snapshot_id, RE.snap, "result.snapshot_id", errors);
    check(result.snapshot_id === snapshotIdFor(result.archive_id, result.offset, result.length), "result.snapshot_id not deterministic", errors);
    checkStr(result.url, "result.url", errors);
    checkStr(result.surt, "result.surt", errors);
    checkStr(result.timestamp, "result.timestamp", errors);
    checkInt(result.offset, "result.offset", errors, { min: -Infinity });
    checkInt(result.length, "result.length", errors, { min: -Infinity });
    check(isObj(result.headers) && Object.keys(result.headers).length <= 64, "result.headers invalid", errors);
    if (isObj(result.headers)) check(Object.values(result.headers).every((value) => typeof value === "string"), "result.headers values invalid", errors);
    if (result.body !== null) {
      checkObj(result.body, "result.body", errors);
      if (isObj(result.body)) {
        checkEnum(result.body.encoding, ["utf8", "base64"], "result.body.encoding", errors);
        checkStr(result.body.data, "result.body.data", errors);
        checkInt(result.body.bytes, "result.body.bytes", errors);
        checkInt(result.body.total_bytes, "result.body.total_bytes", errors);
        checkRegex(result.body.sha256, RE.sha, "result.body.sha256", errors);
        checkBool(result.body.truncated, "result.body.truncated", errors);
        checkBool(result.body.decoded, "result.body.decoded", errors);
        check(result.body.content_encoding === null || typeof result.body.content_encoding === "string", "result.body.content_encoding invalid", errors);
        check(result.body.bytes <= result.body.total_bytes, "result.body.bytes exceeds total_bytes", errors);
        check(result.body.truncated === (result.body.bytes < result.body.total_bytes), "result.body.truncated inconsistent", errors);
      }
    }
  } else if (tool === "compare_snapshots") {
    for (const side of ["left", "right"]) {
      const summary = result[side];
      const label = `result.${side}`;
      checkObj(summary, label, errors);
      if (!isObj(summary)) continue;
      checkRegex(summary.archive_id, RE.arc, `${label}.archive_id`, errors);
      checkRegex(summary.snapshot_id, RE.snap, `${label}.snapshot_id`, errors);
      checkInt(summary.body_bytes, `${label}.body_bytes`, errors);
      checkRegex(summary.body_sha256, RE.sha, `${label}.body_sha256`, errors);
    }
    checkObj(result.metadata_diff, "result.metadata_diff", errors);
    if (isObj(result.metadata_diff)) {
      checkArray(result.metadata_diff.changed, "result.metadata_diff.changed", errors);
      checkArray(result.metadata_diff.unchanged, "result.metadata_diff.unchanged", errors);
    }
    checkObj(result.body, "result.body", errors);
    if (isObj(result.body)) {
      checkBool(result.body.equal, "result.body.equal", errors);
      checkEnum(result.body.mode, ["text", "metadata"], "result.body.mode", errors);
      check(result.body.similarity === null || (typeof result.body.similarity === "number" && result.body.similarity >= 0 && result.body.similarity <= 1), "result.body.similarity invalid", errors);
      checkInt(result.body.lines_added, "result.body.lines_added", errors);
      checkInt(result.body.lines_removed, "result.body.lines_removed", errors);
      check(result.body.diff === null || typeof result.body.diff === "string", "result.body.diff invalid", errors);
      checkBool(result.body.diff_truncated, "result.body.diff_truncated", errors);
      checkRegex(result.body.left_sha256, RE.sha, "result.body.left_sha256", errors);
      checkRegex(result.body.right_sha256, RE.sha, "result.body.right_sha256", errors);
    }
    checkStr(result.summary, "result.summary", errors);
  }
  return errors;
}

function validateEnvelope(tool, raw, cliVersion) {
  const envelopeErrors = [];
  const provenanceErrors = [];
  const resultErrors = [];
  if (!isObj(raw)) {
    return { envelope_ok: false, provenance_ok: false, result_ok: false, errors: ["tools/call result is not an object"] };
  }
  const envelope = raw.structuredContent;
  check(isObj(envelope), "structuredContent missing", envelopeErrors);
  check(Array.isArray(raw.content) && raw.content.length > 0 && raw.content[0]?.type === "text", "content[0] text missing", envelopeErrors);
  if (Array.isArray(raw.content) && raw.content[0]?.type === "text") {
    try {
      const parsed = JSON.parse(raw.content[0].text);
      if (isObj(envelope)) check(isDeepStrictEqual(parsed, envelope), "content[0].text does not match structuredContent", envelopeErrors);
    } catch {
      envelopeErrors.push("content[0].text is not valid JSON");
    }
  }
  check(typeof raw.isError === "boolean", "isError missing", envelopeErrors);
  if (!isObj(envelope)) {
    return { envelope_ok: false, provenance_ok: false, result_ok: false, errors: [...envelopeErrors, ...provenanceErrors, ...resultErrors] };
  }
  check(raw.isError === (envelope.ok === false), "isError does not match envelope.ok", envelopeErrors);
  const keys = Object.keys(envelope).sort();
  if (envelope.ok === true) {
    check(JSON.stringify(keys) === JSON.stringify(["job", "ok", "provenance", "result", "status", "warnings"]), `unexpected success envelope keys: ${keys.join(",")}`, envelopeErrors);
    check(envelope.status === "completed" || envelope.status === "accepted", "envelope.status invalid", envelopeErrors);
    check(Array.isArray(envelope.warnings), "envelope.warnings must be an array", envelopeErrors);
    if (envelope.status === "completed") {
      check(envelope.job === null, "completed envelope job must be null", envelopeErrors);
      check(isObj(envelope.result), "completed envelope result must be an object", envelopeErrors);
    }
    if (envelope.status === "accepted") {
      check(envelope.result === null, "accepted envelope result must be null", envelopeErrors);
      validateJobHandle(envelope.job, envelopeErrors);
    }
    check(Buffer.byteLength(JSON.stringify(envelope), "utf8") <= 262144, "envelope exceeds MAX_INLINE_BYTES", envelopeErrors);
  } else if (envelope.ok === false) {
    check(JSON.stringify(keys) === JSON.stringify(["error", "ok", "provenance"]), `unexpected error envelope keys: ${keys.join(",")}`, envelopeErrors);
    validateErrorBody(envelope.error, envelopeErrors);
  } else {
    envelopeErrors.push("envelope.ok must be boolean");
  }
  provenanceErrors.push(...validateProvenance(tool, envelope, cliVersion));
  if (envelope.ok === true && envelope.status === "completed") resultErrors.push(...validateResult(tool, envelope.result));
  return {
    envelope_ok: envelopeErrors.length === 0,
    provenance_ok: provenanceErrors.length === 0,
    result_ok: resultErrors.length === 0,
    errors: [...envelopeErrors, ...provenanceErrors, ...resultErrors],
  };
}

function getPath(obj, pathValue) {
  if (!pathValue) return obj;
  const parts = String(pathValue).replace(/\[(\d+)\]/g, ".$1").split(".").filter(Boolean);
  let current = obj;
  for (const part of parts) {
    if (current === null || current === undefined) return undefined;
    current = current[part];
  }
  return current;
}

function resolveValue(value, steps) {
  if (typeof value === "string" && value.startsWith("$")) {
    const match = /^\$([A-Za-z0-9_]+)\.(.+)$/.exec(value);
    if (match) {
      const base = steps[match[1]];
      if (!base) throw new Error(`unknown step ref ${value}`);
      return getPath(base, match[2]);
    }
  }
  return value;
}

function resolveInput(value, ctx) {
  if (typeof value === "string") {
    if (value.startsWith("$REPO/")) return path.join(ctx.repoRoot, value.slice(6));
    if (value.startsWith("$FIXTURE/")) return resolveFixture(value.slice(9), ctx.generatedDir);
    if (value.startsWith("$")) {
      const match = /^\$([A-Za-z0-9_]+)\.(.+)$/.exec(value);
      if (match) {
        const base = ctx.steps[match[1]];
        if (!base) throw new Error(`unknown step ref ${value}`);
        const resolved = getPath(base, match[2]);
        if (resolved === undefined) throw new Error(`unresolved step ref ${value}`);
        return resolved;
      }
    }
    return value;
  }
  if (Array.isArray(value)) return value.map((item) => resolveInput(item, ctx));
  if (isObj(value)) {
    const out = {};
    for (const [key, item] of Object.entries(value)) out[key] = resolveInput(item, ctx);
    return out;
  }
  return value;
}

function evalWhere(item, where, steps) {
  const actual = getPath(item, where.path);
  const expected = resolveValue(where.value, steps);
  return applyOp(where.op, actual, expected, where, steps);
}

function sizeOf(value) {
  if (value === null || value === undefined) return undefined;
  if (typeof value === "string" || Array.isArray(value)) return value.length;
  if (isObj(value)) return Object.keys(value).length;
  return undefined;
}

function applyOp(op, actual, expected, assertion, steps) {
  switch (op) {
    case "eq":
      return isDeepStrictEqual(actual, expected);
    case "ne":
      return !isDeepStrictEqual(actual, expected);
    case "gt":
      return typeof actual === "number" && typeof expected === "number" && actual > expected;
    case "gte":
      return typeof actual === "number" && typeof expected === "number" && actual >= expected;
    case "lt":
      return typeof actual === "number" && typeof expected === "number" && actual < expected;
    case "lte":
      return typeof actual === "number" && typeof expected === "number" && actual <= expected;
    case "exists":
      return actual !== undefined && actual !== null;
    case "not_exists":
      return actual === undefined || actual === null;
    case "contains":
      if (typeof actual === "string") return actual.includes(String(expected));
      if (Array.isArray(actual)) return actual.some((item) => isDeepStrictEqual(item, expected));
      return false;
    case "not_contains":
      if (typeof actual === "string") return !actual.includes(String(expected));
      if (Array.isArray(actual)) return !actual.some((item) => isDeepStrictEqual(item, expected));
      return true;
    case "matches":
      return typeof actual === "string" && new RegExp(String(expected)).test(actual);
    case "in":
      return Array.isArray(expected) && expected.some((item) => isDeepStrictEqual(actual, item));
    case "length_eq":
      return sizeOf(actual) === expected;
    case "length_gte":
      return typeof sizeOf(actual) === "number" && sizeOf(actual) >= expected;
    case "length_lte":
      return typeof sizeOf(actual) === "number" && sizeOf(actual) <= expected;
    case "type":
      if (expected === "array") return Array.isArray(actual);
      if (expected === "null") return actual === null;
      if (expected === "integer") return Number.isInteger(actual);
      return typeof actual === expected;
    case "has_code":
      return Array.isArray(actual) && actual.some((item) => isObj(item) && item.code === expected && (assertion.severity === undefined || item.severity === assertion.severity));
    case "not_has_code":
      return Array.isArray(actual) && !actual.some((item) => isObj(item) && item.code === expected && (assertion.severity === undefined || item.severity === assertion.severity));
    case "every":
      return Array.isArray(actual) && actual.length > 0 && actual.every((item) => evalWhere(item, assertion.where, steps));
    case "some":
      return Array.isArray(actual) && actual.some((item) => evalWhere(item, assertion.where, steps));
    default:
      throw new Error(`unknown assertion op: ${op}`);
  }
}

function evalAssertion(assertion, steps) {
  const base = assertion.step ? steps[assertion.step] : { steps };
  if (!base) return { step: assertion.step ?? null, path: assertion.path, op: assertion.op, expected: assertion.value, actual: null, ok: false, error: `unknown step ${assertion.step}` };
  const actual = getPath(base, assertion.path);
  let expected;
  let ok = false;
  let error;
  try {
    expected = resolveValue(assertion.value, steps);
    ok = applyOp(assertion.op, actual, expected, assertion, steps);
  } catch (err) {
    error = err.message;
  }
  return {
    step: assertion.step ?? null,
    path: assertion.path,
    op: assertion.op,
    expected: assertion.value,
    actual,
    ok,
    ...(error ? { error } : {}),
  };
}

function sanitizeText(text, ctx) {
  let out = String(text ?? "");
  const replacements = [
    [ctx.homeDir, "$HOME"],
    [ctx.generatedDir, "$GENERATED"],
    [ctx.fixturesDir, "$FIXTURE"],
    [ctx.serverDir, "$SERVER"],
    [ctx.repoRoot, "$REPO"],
    [os.tmpdir(), "$TMP"],
  ].filter(([from]) => typeof from === "string" && from.length > 1).sort((a, b) => b[0].length - a[0].length);
  for (const [from, to] of replacements) out = out.split(from).join(to);
  out = out.replace(/Bearer\s+[A-Za-z0-9._~+/=-]+/gi, "Bearer [redacted]");
  return out;
}

function sanitize(value, ctx) {
  if (typeof value === "string") return sanitizeText(value, ctx);
  if (Array.isArray(value)) return value.map((item) => sanitize(item, ctx));
  if (isObj(value)) {
    const out = {};
    for (const [key, item] of Object.entries(value)) out[key] = sanitize(item, ctx);
    return out;
  }
  return value;
}

async function runTask(task, ctx) {
  const started = Date.now();
  const result = {
    id: task.id,
    workflow: task.workflow,
    title: task.title,
    tool: task.tool,
    status: "pending",
    duration_ms: 0,
    steps: [],
    assertions: [],
    failures: [],
  };
  if (task.adapted) result.adapted = true;
  if (task.fixture_note) result.fixture_note = task.fixture_note;
  if (ctx.transportStub) {
    result.pending_reason = "http_transport_not_implemented_until_week5";
    result.missing_tools = [];
    result.duration_ms = Date.now() - started;
    return result;
  }
  const missing = (task.tools ?? []).filter((tool) => !ctx.availableTools.includes(tool));
  if (missing.length > 0) {
    result.pending_reason = `missing_tools: ${missing.join(", ")}`;
    result.missing_tools = missing;
    result.duration_ms = Date.now() - started;
    return result;
  }
  if (!Array.isArray(task.steps) || task.steps.length === 0) {
    result.status = "failed";
    result.failures.push("task has no steps");
    result.duration_ms = Date.now() - started;
    return result;
  }
  result.status = "running";
  const steps = {};
  for (const step of task.steps) {
    const save = step.save ?? step.tool;
    const stepStarted = Date.now();
    let input;
    try {
      input = resolveInput(step.input ?? {}, { ...ctx, steps });
    } catch (err) {
      result.failures.push(`step ${save}: ${err.message}`);
      result.steps.push({ tool: step.tool, save, error: err.message, duration_ms: Date.now() - stepStarted });
      break;
    }
    let raw;
    let callError;
    try {
      raw = await ctx.transport.request("tools/call", { name: step.tool, arguments: input }, ctx.timeoutMs);
    } catch (err) {
      callError = err.message;
    }
    const stepRecord = { tool: step.tool, save, input, duration_ms: Date.now() - stepStarted };
    if (callError) {
      stepRecord.error = callError;
      result.steps.push(stepRecord);
      result.failures.push(`step ${save}: ${callError}`);
      break;
    }
    const validation = validateEnvelope(step.tool, raw, ctx.cliVersion);
    stepRecord.envelope = raw.structuredContent ?? raw;
    stepRecord.validation = validation;
    if (!validation.envelope_ok || !validation.provenance_ok || !validation.result_ok) {
      result.failures.push(`step ${save}: ${validation.errors.join("; ")}`);
    }
    steps[save] = { ...(isObj(stepRecord.envelope) ? stepRecord.envelope : {}), duration_ms: stepRecord.duration_ms, tool: step.tool };
    result.steps.push(stepRecord);
  }
  for (const assertion of task.assertions ?? []) {
    const evaluated = evalAssertion(assertion, steps);
    result.assertions.push(evaluated);
    if (!evaluated.ok) {
      result.failures.push(`assertion ${assertion.step ?? "task"}.${assertion.path} ${assertion.op} ${JSON.stringify(assertion.value)}: actual=${JSON.stringify(evaluated.actual)}${evaluated.error ? ` (${evaluated.error})` : ""}`);
    }
  }
  result.duration_ms = Date.now() - started;
  result.status = result.failures.length === 0 ? "passed" : "failed";
  if (result.status === "failed") result.server_log_tail = ctx.transport.stderrTail();
  return result;
}

function computeWorkflows(recipes, results) {
  const byId = new Map(results.map((result) => [result.id, result]));
  return recipes.map((recipe) => {
    const taskResults = recipe.tasks.map((id) => byId.get(id)).filter(Boolean);
    const statuses = taskResults.map((result) => result.status);
    const status = statuses.includes("failed")
      ? "failed"
      : statuses.includes("pending")
        ? "pending"
        : taskResults.length === recipe.tasks.length
          ? "passed"
          : "incomplete";
    return {
      id: recipe.id,
      name: recipe.name,
      workflow: recipe.workflow,
      status,
      tasks_total: recipe.tasks.length,
      tasks_executed: taskResults.length,
      passed: statuses.filter((value) => value === "passed").length,
      failed: statuses.filter((value) => value === "failed").length,
      pending: statuses.filter((value) => value === "pending").length,
      tools: recipe.tools,
      fixtures: recipe.fixtures,
      task_statuses: Object.fromEntries(taskResults.map((result) => [result.id, result.status])),
    };
  });
}

function buildSummary(results, ctx, workflows) {
  const counts = { total: results.length, passed: 0, failed: 0, pending: 0 };
  const byWorkflow = {};
  for (const result of results) {
    counts[result.status] += 1;
    const entry = (byWorkflow[result.workflow] ??= { total: 0, passed: 0, failed: 0, pending: 0 });
    entry.total += 1;
    entry[result.status] += 1;
  }
  const runnable = counts.passed + counts.failed;
  const pct = (value, total) => (total === 0 ? "n/a" : `${Math.round((value / total) * 1000) / 10}%`);
  return {
    schema: "moon-warc.acceptance/1",
    generated_at: new Date().toISOString(),
    transport: ctx.transportName,
    server_dir: ctx.serverDir,
    server_commit: ctx.serverCommit,
    cli_version: ctx.cliVersion,
    node_version: process.version,
    protocol_version_requested: "2026-07-28",
    protocol_version_negotiated: ctx.protocolVersion,
    tools_expected: EXPECTED_TOOLS.length,
    tools_available: ctx.availableTools,
    tools_missing: EXPECTED_TOOLS.filter((tool) => !ctx.availableTools.includes(tool)),
    total: counts.total,
    passed: counts.passed,
    failed: counts.failed,
    pending: counts.pending,
    runnable,
    success_rate: `${counts.passed}/${counts.total} (${pct(counts.passed, counts.total)})`,
    runnable_success_rate: `${counts.passed}/${runnable} (${pct(counts.passed, runnable)})`,
    by_workflow: byWorkflow,
    tasks: results.map((result) => ({
      id: result.id,
      workflow: result.workflow,
      status: result.status,
      duration_ms: result.duration_ms,
      ...(result.adapted ? { adapted: true } : {}),
      ...(result.pending_reason ? { pending_reason: result.pending_reason } : {}),
      ...(result.missing_tools ? { missing_tools: result.missing_tools } : {}),
      ...(result.failures?.length ? { failures: result.failures } : {}),
    })),
    failures: results.filter((result) => result.status === "failed").map((result) => ({ id: result.id, failures: result.failures })),
    pending: results.filter((result) => result.status === "pending").map((result) => ({ id: result.id, missing_tools: result.missing_tools ?? [], reason: result.pending_reason })),
    workflows,
  };
}

function renderSummaryMd(summary) {
  const lines = [];
  lines.push("# MCP v0.9 Acceptance Summary", "");
  lines.push(`- Generated: ${summary.generated_at}`);
  lines.push(`- Transport: ${summary.transport}`);
  lines.push(`- Server commit: ${summary.server_commit ?? "unknown"}`);
  lines.push(`- CLI version: ${summary.cli_version ?? "unknown"}`);
  lines.push(`- Node: ${summary.node_version}`);
  lines.push(`- Protocol: requested ${summary.protocol_version_requested}, negotiated ${summary.protocol_version_negotiated ?? "unknown"}`);
  lines.push(`- Tools: ${summary.tools_available.length}/${summary.tools_expected} available; missing: ${summary.tools_missing.join(", ") || "none"}`);
  lines.push(`- Tasks: ${summary.passed} passed, ${summary.failed} failed, ${summary.pending.length} pending (${summary.success_rate} overall; ${summary.runnable_success_rate} of runnable)`);
  lines.push("");
  lines.push("## Workflows", "");
  lines.push("| Workflow | Status | Passed | Failed | Pending | Total |");
  lines.push("| --- | --- | --- | --- | --- | --- |");
  for (const workflow of summary.workflows) {
    lines.push(`| ${workflow.name} | ${workflow.status} | ${workflow.passed} | ${workflow.failed} | ${workflow.pending} | ${workflow.tasks_total} |`);
  }
  lines.push("");
  lines.push("## Tasks", "");
  lines.push("| ID | Workflow | Status | Duration (ms) | Note |");
  lines.push("| --- | --- | --- | --- | --- |");
  for (const task of summary.tasks) {
    const note = task.pending_reason ?? (task.failures ? task.failures.join("; ") : task.adapted ? "adapted fixture" : "");
    lines.push(`| [${task.id}](tasks/${task.id}.json) | ${task.workflow} | ${task.status} | ${task.duration_ms} | ${note.replace(/\|/g, "\\|")} |`);
  }
  lines.push("");
  if (summary.failures.length > 0) {
    lines.push("## Failures", "");
    for (const failure of summary.failures) lines.push(`- ${failure.id}: ${failure.failures.join("; ")}`);
    lines.push("");
  }
  if (summary.pending.length > 0) {
    lines.push("## Pending", "");
    for (const pending of summary.pending) lines.push(`- ${pending.id}: ${pending.reason}`);
    lines.push("");
  }
  lines.push("## Commands", "", "```bash", "cd mcp && npm ci && npm run build", "cd .. && moon build cmd/moon-warc --target native --release", "node mcp/acceptance/runner.mjs --transport stdio --server-dir <server-checkout>", "```", "");
  return lines.join("\n");
}

async function startServer(opts, ctx, bin) {
  const env = buildServerEnv(opts, ctx, bin);
  const transport = createStdioTransport({ serverDir: opts.serverDir, env, timeoutMs: opts.timeoutMs });
  const { init, tools } = await connectMcp(transport);
  ctx.protocolVersion = init?.protocolVersion ?? ctx.protocolVersion;
  ctx.availableTools = tools.map((tool) => tool.name).sort();
  return transport;
}

async function main() {
  const opts = parseArgs(process.argv.slice(2));
  if (opts.transport !== "stdio" && opts.transport !== "http") throw new Error(`unsupported transport: ${opts.transport}`);
  const allTasks = loadTasks();
  const recipes = loadRecipes();
  let selected = allTasks;
  if (opts.workflow) {
    const recipe = recipes.find((item) => item.id === opts.workflow);
    if (!recipe) throw new Error(`unknown workflow: ${opts.workflow}`);
    selected = selected.filter((task) => recipe.tasks.includes(task.id));
  }
  if (opts.only) {
    const ids = new Set(opts.only.split(",").map((item) => item.trim()).filter(Boolean));
    selected = selected.filter((task) => ids.has(task.id));
  }
  if (selected.length === 0) throw new Error("no tasks selected");
  mkdirSync(opts.out, { recursive: true });
  const generatedDir = mkdtempSync(path.join(os.tmpdir(), "moon-warc-acceptance-fixtures-"));
  const homeDir = mkdtempSync(path.join(os.tmpdir(), "moon-warc-acceptance-home-"));
  const ctx = {
    repoRoot: REPO_ROOT,
    fixturesDir: FIXTURES_DIR,
    generatedDir,
    homeDir,
    serverDir: opts.serverDir,
    transportName: opts.transport,
    timeoutMs: opts.timeoutMs,
    cliVersion: null,
    availableTools: [],
    protocolVersion: null,
    serverCommit: null,
    transport: null,
    transportStub: false,
  };
  const results = [];
  try {
    if (opts.transport === "http") {
      ctx.transport = createHttpTransport();
      ctx.transportStub = true;
      for (const task of selected) {
        const result = await runTask(task, ctx);
        results.push(result);
        writeFileSync(path.join(opts.out, `${task.id}.json`), `${JSON.stringify(sanitize(result, ctx), null, 2)}\n`);
      }
    } else {
      const bin = resolveBin(opts);
      ctx.cliVersion = probeCliVersion(bin);
      ctx.serverCommit = gitCommit(opts.serverDir);
      prepareFixtures(generatedDir, selected);
      ctx.transport = await startServer(opts, ctx, bin);
      try {
        for (const task of selected) {
          if (ctx.transport.isClosed()) {
            await ctx.transport.close();
            ctx.transport = await startServer(opts, ctx, bin);
          }
          const result = await runTask(task, ctx);
          results.push(result);
          writeFileSync(path.join(opts.out, `${task.id}.json`), `${JSON.stringify(sanitize(result, ctx), null, 2)}\n`);
          if (opts.verbose) console.error(`${task.id} ${result.status} ${result.duration_ms}ms`);
        }
      } finally {
        await ctx.transport.close();
      }
    }
    const workflows = computeWorkflows(recipes, results);
    const summary = buildSummary(results, ctx, workflows);
    const cleanSummary = sanitize(summary, ctx);
    writeFileSync(opts.summary, `${JSON.stringify(cleanSummary, null, 2)}\n`);
    writeFileSync(opts.summaryMd, renderSummaryMd(cleanSummary));
    writeFileSync(opts.workflowsOut, `${JSON.stringify(sanitize(workflows, ctx), null, 2)}\n`);
    console.log(
      JSON.stringify({
        transport: cleanSummary.transport,
        passed: cleanSummary.passed,
        failed: cleanSummary.failed,
        pending: cleanSummary.pending,
        success_rate: cleanSummary.success_rate,
        runnable_success_rate: cleanSummary.runnable_success_rate,
        failures: cleanSummary.failures.map((failure) => failure.id),
      }),
    );
    process.exitCode = cleanSummary.failed > 0 ? 1 : 0;
  } finally {
    if (!opts.keepHome) {
      rmSync(homeDir, { recursive: true, force: true });
      rmSync(generatedDir, { recursive: true, force: true });
    }
  }
}

main().catch((err) => {
  console.error(`acceptance runner error: ${err.message}`);
  process.exit(2);
});
