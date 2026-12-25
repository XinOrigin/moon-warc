#!/usr/bin/env node
import { spawn, spawnSync } from "node:child_process";
import { createHash, randomBytes } from "node:crypto";
import { createReadStream, existsSync, mkdirSync, mkdtempSync, readFileSync, readdirSync, rmSync, statSync, writeFileSync } from "node:fs";
import https from "node:https";
import net from "node:net";
import os from "node:os";
import path from "node:path";
import { fileURLToPath } from "node:url";
import { isDeepStrictEqual } from "node:util";
import { gzipSync, gunzipSync } from "node:zlib";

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
const EXPORT_FIELDS = [
  "record_id",
  "url",
  "surt",
  "date",
  "title",
  "language",
  "text",
  "char_count",
  "word_count",
  "alpha_ratio",
  "duplicate_line_ratio",
  "unique_token_ratio",
  "quality_score",
  "content_sha256",
  "simhash",
  "warc_offset",
  "warc_length",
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
    out: null,
    summary: null,
    summaryMd: null,
    workflowsOut: null,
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
      console.log("Usage: node mcp/acceptance/runner.mjs [--transport stdio|http] [--server-dir DIR] [--bin PATH] [--only A01,H01] [--workflow ID] [--out DIR] [--summary FILE] [--summary-md FILE] [--workflows-out FILE] [--url URL] [--token TOKEN] [--timeout MS] [--keep-home] [--verbose]");
      process.exit(0);
    } else throw new Error(`unknown argument: ${arg}`);
  }
  if (!Number.isFinite(opts.timeoutMs) || opts.timeoutMs < 1000) throw new Error("--timeout must be >= 1000 ms");
  if (opts.transport !== "stdio" && opts.transport !== "http") throw new Error(`unsupported transport: ${opts.transport}`);
  if (opts.transport === "http") {
    const httpDir = path.join(ACCEPTANCE_DIR, "http");
    if (!opts.out) opts.out = path.join(httpDir, "tasks");
    if (!opts.summary) opts.summary = path.join(httpDir, "summary.json");
    if (!opts.summaryMd) opts.summaryMd = path.join(httpDir, "summary.md");
    if (!opts.workflowsOut) opts.workflowsOut = path.join(httpDir, "workflows.json");
  } else {
    if (!opts.out) opts.out = path.join(ACCEPTANCE_DIR, "tasks");
    if (!opts.summary) opts.summary = path.join(ACCEPTANCE_DIR, "summary.json");
    if (!opts.summaryMd) opts.summaryMd = path.join(ACCEPTANCE_DIR, "stdio-summary.md");
    if (!opts.workflowsOut) opts.workflowsOut = path.join(ACCEPTANCE_DIR, "workflows.json");
  }
  return opts;
}

function isObj(value) {
  return value !== null && typeof value === "object" && !Array.isArray(value);
}

function crockfordBase32(bytes) {
  let bits = 0;
  let value = 0;
  let out = "";
  for (const byte of bytes) {
    value = (value << 8) | byte;
    bits += 8;
    while (bits >= 5) {
      out += B32[(value >>> (bits - 5)) & 31];
      bits -= 5;
    }
  }
  if (bits > 0) out += B32[(value << (5 - bits)) & 31];
  return out;
}

function snapshotIdFor(archiveId, offset, length) {
  const digest = createHash("sha256").update(`${archiveId}\0${offset}\0${length}`, "utf8").digest().subarray(0, 16);
  return `snap_${crockfordBase32(digest)}`;
}

function clusterIdFor(recordId) {
  const digest = createHash("sha256").update(recordId, "utf8").digest().subarray(0, 16);
  return `clu_${crockfordBase32(digest)}`;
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

function writeSplitWarc(filePath) {
  let seed = 987654321;
  const next = () => {
    seed ^= seed << 13;
    seed ^= seed >>> 17;
    seed ^= seed << 5;
    return seed >>> 0;
  };
  const word = (n) => {
    let out = "";
    for (let i = 0; i < 3; i += 1) {
      out += String.fromCharCode(97 + (n % 26));
      n = Math.floor(n / 26);
    }
    return out;
  };
  const words = Array.from({ length: 128 }, (_, i) => word(i));
  const chunks = [];
  for (let i = 1; i <= 50; i += 1) {
    const parts = [];
    for (let j = 0; j < 6000; j += 1) parts.push(words[next() % words.length]);
    const body = `<!doctype html><html><head><title>Split ${i}</title></head><body><article><h1>Split ${i}</h1><p>${parts.join(" ")}</p></article></body></html>`;
    chunks.push(
      warcRecord({
        type: "response",
        url: `https://split.test/page/${i}`,
        date: `2026-02-${String((i % 28) + 1).padStart(2, "0")}T00:00:00Z`,
        body,
        contentType: "text/html; charset=utf-8",
        recordId: `<urn:uuid:00000000-0000-4000-8000-${String(0x1000 + i).padStart(12, "0")}>`,
      }),
    );
  }
  writeFileSync(filePath, Buffer.concat(chunks));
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
  if (text.includes("$FIXTURE/split.warc")) writeSplitWarc(path.join(generatedDir, "split.warc"));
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
    MOON_WARC_HTTP_JOB_SUBMIT_RPM: "120",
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

function parseSseForId(text, id) {
  const events = text.split(/\r?\n\r?\n/);
  for (const event of events) {
    const dataLines = [];
    for (const line of event.split(/\r?\n/)) {
      if (line.startsWith("data:")) {
        dataLines.push(line.slice(5).trimStart());
      }
    }
    if (dataLines.length === 0) continue;
    let message;
    try {
      message = JSON.parse(dataLines.join("\n"));
    } catch {
      continue;
    }
    const messages = Array.isArray(message) ? message : [message];
    const match = messages.find((item) => item && item.id === id);
    if (match) return match;
  }
  throw new Error(`SSE response did not contain a message for id ${id}`);
}

function createHttpTransport({ url, token, timeoutMs }) {
  const endpoint = url.endsWith("/mcp") ? url : `${url.replace(/\/+$/, "")}/mcp`;
  let nextId = 0;
  let protocolVersion = null;
  let closed = false;
  const baseHeaders = () => {
    const headers = {
      "Content-Type": "application/json",
      Accept: "application/json, text/event-stream",
      Authorization: `Bearer ${token}`,
    };
    if (protocolVersion) headers["MCP-Protocol-Version"] = protocolVersion;
    return headers;
  };
  const request = async (method, params, ms = timeoutMs) => {
    const id = ++nextId;
    const controller = new AbortController();
    const timer = setTimeout(() => controller.abort(), ms);
    try {
      const response = await fetch(endpoint, {
        method: "POST",
        headers: baseHeaders(),
        body: JSON.stringify({ jsonrpc: "2.0", id, method, params }),
        signal: controller.signal,
      });
      const text = await response.text();
      if (!response.ok) {
        throw new Error(`HTTP ${response.status} for ${method}: ${text.slice(0, 500)}`);
      }
      const contentType = response.headers.get("content-type") ?? "";
      const message = contentType.includes("text/event-stream") ? parseSseForId(text, id) : JSON.parse(text);
      if (message.error) {
        throw new Error(`JSON-RPC error ${message.error.code}: ${message.error.message}`);
      }
      if (method === "initialize" && typeof message.result?.protocolVersion === "string") {
        protocolVersion = message.result.protocolVersion;
      }
      return message.result;
    } finally {
      clearTimeout(timer);
    }
  };
  const notify = async (method, params) => {
    const response = await fetch(endpoint, {
      method: "POST",
      headers: baseHeaders(),
      body: JSON.stringify({ jsonrpc: "2.0", method, params }),
    });
    const text = await response.text();
    if (!response.ok && response.status !== 202) {
      throw new Error(`HTTP ${response.status} for notification ${method}: ${text.slice(0, 500)}`);
    }
  };
  return {
    request,
    notify,
    stderrTail: () => "",
    close: async () => {
      closed = true;
    },
    isClosed: () => closed,
  };
}

function isInsideRoot(filePath, root) {
  const relative = path.relative(root, filePath);
  return relative === "" || (!relative.startsWith("..") && !path.isAbsolute(relative));
}

function generateTestCert(dir) {
  const keyPath = path.join(dir, "key.pem");
  const certPath = path.join(dir, "cert.pem");
  const result = spawnSync(
    "openssl",
    [
      "req",
      "-x509",
      "-newkey",
      "rsa:2048",
      "-nodes",
      "-keyout",
      keyPath,
      "-out",
      certPath,
      "-days",
      "2",
      "-subj",
      "/CN=127.0.0.1",
      "-addext",
      "subjectAltName=IP:127.0.0.1,DNS:localhost",
      "-addext",
      "basicConstraints=critical,CA:TRUE",
    ],
    { encoding: "utf8" },
  );
  if (result.status !== 0) {
    throw new Error(`openssl failed to generate the test certificate: ${(result.stderr || result.stdout || "").trim()}`);
  }
  return { keyPath, certPath };
}

async function startHttpsFixtureServer(roots) {
  const tmpDir = mkdtempSync(path.join(os.tmpdir(), "moon-warc-fixture-tls-"));
  const { keyPath, certPath } = generateTestCert(tmpDir);
  const resolvedRoots = roots.map((root) => path.resolve(root));
  const server = https.createServer(
    { key: readFileSync(keyPath), cert: readFileSync(certPath) },
    (req, res) => {
      try {
        const url = new URL(req.url ?? "/", "https://127.0.0.1");
        if (req.method !== "GET" || !url.pathname.startsWith("/f/")) {
          res.writeHead(404);
          res.end();
          return;
        }
        const match = /^\/f\/(\d+)\/(.+)$/.exec(url.pathname);
        if (!match) {
          res.writeHead(404);
          res.end();
          return;
        }
        const root = resolvedRoots[Number(match[1])];
        if (!root) {
          res.writeHead(404);
          res.end();
          return;
        }
        const resolved = path.resolve(root, decodeURIComponent(match[2]));
        if (!isInsideRoot(resolved, root)) {
          res.writeHead(403);
          res.end();
          return;
        }
        const info = statSync(resolved);
        if (!info.isFile()) {
          res.writeHead(404);
          res.end();
          return;
        }
        res.writeHead(200, { "Content-Type": "application/octet-stream", "Content-Length": info.size });
        createReadStream(resolved).pipe(res);
      } catch {
        res.writeHead(404);
        res.end();
      }
    },
  );
  await new Promise((resolve, reject) => {
    server.once("error", reject);
    server.listen(0, "127.0.0.1", resolve);
  });
  const port = server.address().port;
  const origin = `https://127.0.0.1:${port}`;
  return {
    port,
    origin,
    certPath,
    tmpDir,
    urlFor(absPath) {
      const resolved = path.resolve(absPath);
      const index = resolvedRoots.findIndex((root) => isInsideRoot(resolved, root));
      if (index < 0) {
        throw new Error(`fixture path is outside the served roots: ${resolved}`);
      }
      const relative = path.relative(resolvedRoots[index], resolved).split(path.sep).map(encodeURIComponent).join("/");
      return `${origin}/f/${index}/${relative}`;
    },
    async close() {
      await new Promise((resolve) => server.close(resolve));
      rmSync(tmpDir, { recursive: true, force: true });
    },
  };
}

async function findFreePort() {
  return await new Promise((resolve, reject) => {
    const probe = net.createServer();
    probe.once("error", reject);
    probe.listen(0, "127.0.0.1", () => {
      const port = probe.address().port;
      probe.close(() => resolve(port));
    });
  });
}

async function waitForPort(port, timeoutMs, describeFailure) {
  const deadline = Date.now() + timeoutMs;
  while (Date.now() < deadline) {
    const connected = await new Promise((resolve) => {
      const socket = net.connect({ host: "127.0.0.1", port }, () => {
        socket.end();
        resolve(true);
      });
      socket.once("error", () => resolve(false));
      socket.setTimeout(500, () => {
        socket.destroy();
        resolve(false);
      });
    });
    if (connected) return;
    await new Promise((resolve) => setTimeout(resolve, 50));
  }
  throw new Error(`HTTP server did not start listening on port ${port}${describeFailure ? `: ${describeFailure()}` : ""}`);
}

async function connectMcp(transport) {
  const init = await transport.request("initialize", {
    protocolVersion: "2026-07-28",
    capabilities: {},
    clientInfo: { name: "moon-warc-acceptance", version: "0.1.0" },
  });
  await transport.notify("notifications/initialized", {});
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

function finishChecks(checks, errors, label) {
  if (errors.length === 0) return checks;
  const record = checks[0] ?? { label, ok: false, errors: [] };
  record.errors = [...record.errors, ...errors];
  record.ok = false;
  if (checks.length === 0) checks.push(record);
  return checks;
}

function sumDropped(dropped) {
  if (!isObj(dropped)) return 0;
  return ["too_short", "low_quality", "language", "exact_dup", "near_dup", "unsupported_encoding"].reduce(
    (sum, key) => sum + (Number.isInteger(dropped[key]) ? dropped[key] : 0),
    0,
  );
}

function parseJsonl(text) {
  const items = [];
  for (const line of text.split(/\r?\n/)) {
    if (!line.trim()) continue;
    try {
      items.push(JSON.parse(line));
    } catch {
      return { items, error: "invalid JSONL line" };
    }
  }
  return { items };
}

function artifactDirFor(ctx, tenantId, artifactId) {
  return path.join(ctx.homeDir, "tenants", String(tenantId), "artifacts", String(artifactId));
}

function readArtifactPayload(ctx, tenantId, artifactId) {
  const dir = artifactDirFor(ctx, tenantId, artifactId);
  if (!existsSync(dir)) return { error: "artifact directory missing" };
  const files = readdirSync(dir).filter((name) => name !== "provenance.json" && !name.endsWith(".tmp"));
  if (files.length !== 1) return { error: `expected 1 artifact file, found ${files.length}` };
  const filename = files[0];
  const filePath = path.join(dir, filename);
  const bytes = readFileSync(filePath);
  return { dir, filename, filePath, bytes };
}

function validateProvenanceObject(p, label, errors, expectedTool) {
  checkObj(p, label, errors);
  if (!isObj(p)) return;
  check(p.schema === "moon-warc.provenance/1", `${label}.schema invalid`, errors);
  if (expectedTool) check(p.tool === expectedTool, `${label}.tool mismatch`, errors);
  else checkStr(p.tool, `${label}.tool`, errors, { min: 1 });
  checkStr(p.tool_version, `${label}.tool_version`, errors, { min: 1 });
  check(p.contract_version === "moon-warc.mcp/1", `${label}.contract_version invalid`, errors);
  checkStr(p.engine_version, `${label}.engine_version`, errors, { min: 1 });
  checkStr(p.moon_warc_version, `${label}.moon_warc_version`, errors, { min: 1 });
  checkEnum(p.adapter, ["cli", "native"], `${label}.adapter`, errors);
  checkRegex(p.request_id, RE.req, `${label}.request_id`, errors);
  checkStr(p.tenant_id, `${label}.tenant_id`, errors, { min: 1 });
  checkStr(p.agent_id, `${label}.agent_id`, errors, { min: 1 });
  checkRegex(p.inputs_hash, RE.sha, `${label}.inputs_hash`, errors);
  check(typeof p.generated_at === "string" && !Number.isNaN(Date.parse(p.generated_at)), `${label}.generated_at invalid`, errors);
  checkEnum(p.content_trust, ["trusted", "mixed", "untrusted"], `${label}.content_trust`, errors);
  if (p.archive_id !== undefined) checkRegex(p.archive_id, RE.arc, `${label}.archive_id`, errors);
  if (p.archive_sha256 !== undefined) checkRegex(p.archive_sha256, RE.sha, `${label}.archive_sha256`, errors);
  if (p.job_id !== undefined) checkRegex(p.job_id, RE.job, `${label}.job_id`, errors);
  if (p.artifact_ids !== undefined) check(Array.isArray(p.artifact_ids) && p.artifact_ids.every((id) => RE.art.test(id)), `${label}.artifact_ids invalid`, errors);
}

function validateSidecarProvenance(sidecar, tool, envelope, label, errors) {
  validateProvenanceObject(sidecar, label, errors, tool);
  if (!isObj(sidecar)) return;
  const p = envelope?.provenance;
  if (!isObj(p)) return;
  const replayed = p.idempotency_replayed === true;
  for (const key of ["schema", "tool", "contract_version", "tenant_id", "agent_id", "content_trust", "archive_id", "archive_sha256", "job_id", "source_commit", "request_id", "inputs_hash"]) {
    if (replayed && key === "request_id") continue;
    if ((key === "archive_id" || key === "archive_sha256") && p[key] === undefined && sidecar[key] !== undefined) continue;
    if (p[key] !== undefined || sidecar[key] !== undefined) check(isDeepStrictEqual(sidecar[key], p[key]), `${label}.${key} mismatch`, errors);
  }
  if (!replayed && (sidecar.generated_at !== undefined || p.generated_at !== undefined)) {
    const sidecarTime = Date.parse(sidecar.generated_at);
    const envelopeTime = Date.parse(p.generated_at);
    check(Number.isFinite(sidecarTime) && Number.isFinite(envelopeTime) && Math.abs(sidecarTime - envelopeTime) <= 5000, `${label}.generated_at mismatch`, errors);
  }
}

function verifyArtifactFile(ctx, tool, envelope, artifactId, expected, label, options = {}) {
  const errors = [];
  const record = {
    label,
    artifact_id: artifactId,
    kind: expected?.kind ?? null,
    filename: null,
    size_bytes: expected?.size_bytes ?? null,
    sha256: expected?.sha256 ?? null,
    file_sha256: null,
    sidecar: false,
    ok: false,
    errors,
  };
  checkRegex(artifactId, RE.art, `${label}.artifact_id`, errors);
  const tenantId = envelope?.provenance?.tenant_id;
  checkStr(tenantId, `${label}.tenant_id`, errors, { min: 1 });
  if (errors.length > 0) return record;
  const payload = readArtifactPayload(ctx, tenantId, artifactId);
  if (payload.error) {
    errors.push(`${label}: ${payload.error}`);
    return record;
  }
  record.filename = payload.filename;
  record.file_sha256 = `sha256:${createHash("sha256").update(payload.bytes).digest("hex")}`;
  if (expected?.sha256 !== undefined) check(record.file_sha256 === expected.sha256, `${label}: file sha256 ${record.file_sha256} != ${expected.sha256}`, errors);
  if (expected?.size_bytes !== undefined) check(payload.bytes.length === expected.size_bytes, `${label}: file size ${payload.bytes.length} != ${expected.size_bytes}`, errors);
  if (expected?.filename !== undefined) check(payload.filename === expected.filename, `${label}: filename ${payload.filename} != ${expected.filename}`, errors);
  if (expected?.partial !== undefined) check(expected.partial === false, `${label}.partial must be false`, errors);
  const sidecarPath = path.join(payload.dir, "provenance.json");
  if (!existsSync(sidecarPath)) errors.push(`${label}: sidecar provenance.json missing`);
  else {
    record.sidecar = true;
    let sidecar;
    try {
      sidecar = JSON.parse(readFileSync(sidecarPath, "utf8"));
    } catch {
      errors.push(`${label}: sidecar provenance.json invalid JSON`);
    }
    if (sidecar !== undefined) {
      record.sidecar_provenance = sidecar;
      if (options.compareProvenance === false) validateProvenanceObject(sidecar, `${label}.sidecar`, errors, options.expectedTool ?? null);
      else validateSidecarProvenance(sidecar, tool, envelope, `${label}.sidecar`, errors);
    }
  }
  record.payload = payload;
  record.ok = errors.length === 0;
  return record;
}

function verifyArtifactRef(ctx, tool, envelope, ref, label, options = {}) {
  const errors = [];
  checkObj(ref, label, errors);
  if (!isObj(ref)) return { label, ok: false, errors };
  checkRegex(ref.artifact_id, RE.art, `${label}.artifact_id`, errors);
  checkEnum(ref.kind, ARTIFACT_KINDS, `${label}.kind`, errors);
  checkRegex(ref.sha256, RE.sha, `${label}.sha256`, errors);
  checkInt(ref.size_bytes, `${label}.size_bytes`, errors);
  checkBool(ref.partial, `${label}.partial`, errors);
  if (errors.length > 0) return { label, artifact_id: ref.artifact_id ?? null, kind: ref.kind ?? null, ok: false, errors };
  return verifyArtifactFile(ctx, tool, envelope, ref.artifact_id, { kind: ref.kind, sha256: ref.sha256, size_bytes: ref.size_bytes, partial: ref.partial }, label, options);
}

function verifyManifestArtifact(ctx, tool, envelope, manifestArtifactId, expectedManifest, label) {
  const record = verifyArtifactFile(ctx, tool, envelope, manifestArtifactId, {}, label);
  const errors = [...record.errors];
  if (record.payload) {
    let parsed;
    try {
      parsed = JSON.parse(record.payload.bytes.toString("utf8"));
    } catch {
      errors.push(`${label}: manifest artifact is not valid JSON`);
    }
    if (parsed !== undefined) check(isDeepStrictEqual(parsed, expectedManifest), `${label}: manifest artifact content differs from inline manifest`, errors);
  }
  record.errors = errors;
  record.ok = errors.length === 0;
  return record;
}

function verifyValidateArtifacts(envelope, input, ctx) {
  const result = envelope.result;
  const checks = [];
  const errors = [];
  if (input.store_report === true && !isObj(result.artifact)) errors.push("store_report true but result.artifact is null");
  if (isObj(result.artifact)) checks.push(verifyArtifactRef(ctx, "validate_archive", envelope, result.artifact, "result.artifact"));
  return finishChecks(checks, errors, "result.artifact");
}

function verifyExtractArtifacts(envelope, input, ctx) {
  const result = envelope.result;
  const ref = result.artifact;
  if (!isObj(ref)) return [{ label: "result.artifact", ok: false, errors: ["result.artifact missing"] }];
  const record = verifyArtifactRef(ctx, "extract_content", envelope, ref, "result.artifact");
  const errors = [];
  check(result.archive_id === input.archive_id, "result.archive_id mismatch", errors);
  const summary = result.summary;
  if (isObj(summary) && isObj(summary.dropped)) {
    const dropped = summary.dropped;
    const droppedSum = sumDropped(dropped);
    check(summary.documents_dropped === droppedSum, `summary.documents_dropped ${summary.documents_dropped} != dropped sum ${droppedSum}`, errors);
    check(summary.html_candidates === summary.documents_extracted + summary.documents_dropped, "summary.html_candidates != documents_extracted + documents_dropped", errors);
  } else errors.push("result.summary.dropped missing");
  if (record.payload) {
    let text;
    try {
      const raw = ref.encoding === "gzip" || record.filename.endsWith(".gz") ? gunzipSync(record.payload.bytes) : record.payload.bytes;
      text = raw.toString("utf8");
    } catch (err) {
      errors.push(`result.artifact: decompress failed: ${err.message}`);
    }
    if (text !== undefined) {
      const parsed = parseJsonl(text);
      if (parsed.error) errors.push(`result.artifact: ${parsed.error}`);
      else {
        check(parsed.items.length === summary?.documents_extracted, `result.artifact: ${parsed.items.length} records != documents_extracted ${summary?.documents_extracted}`, errors);
        check(parsed.items.every((item) => isObj(item) && typeof item.record_id === "string" && typeof item.url === "string" && typeof item.text === "string" && typeof item.content_sha256 === "string"), "result.artifact: record missing required fields", errors);
      }
    }
  }
  const artifactIds = envelope.provenance?.artifact_ids;
  check(Array.isArray(artifactIds) && artifactIds.includes(ref.artifact_id), "provenance.artifact_ids missing result.artifact", errors);
  return finishChecks([record], errors, "result.artifact");
}

function verifyQualityArtifacts(envelope, input, ctx) {
  const result = envelope.result;
  const checks = [];
  const errors = [];
  if (input.store_report !== false && !isObj(result.artifact)) errors.push("store_report enabled but result.artifact is null");
  if (isObj(result.artifact)) {
    checks.push(verifyArtifactRef(ctx, "analyze_corpus_quality", envelope, result.artifact, "result.artifact"));
    const artifactIds = envelope.provenance?.artifact_ids;
    check(Array.isArray(artifactIds) && artifactIds.includes(result.artifact.artifact_id), "provenance.artifact_ids missing result.artifact", errors);
  }
  return finishChecks(checks, errors, "result.artifact");
}

function verifyDedupArtifacts(envelope, input, ctx) {
  const result = envelope.result;
  const checks = [];
  const errors = [];
  const refs = [];
  if (isObj(result.artifacts)) {
    if (isObj(result.artifacts.deduplicated_corpus)) refs.push(["result.artifacts.deduplicated_corpus", result.artifacts.deduplicated_corpus]);
    if (isObj(result.artifacts.dedup_report)) refs.push(["result.artifacts.dedup_report", result.artifacts.dedup_report]);
  }
  if (refs.length !== 2) errors.push("result.artifacts must contain deduplicated_corpus and dedup_report");
  const artifactRecords = {};
  for (const [label, ref] of refs) {
    const record = verifyArtifactRef(ctx, "deduplicate_corpus", envelope, ref, label);
    checks.push(record);
    artifactRecords[label] = record;
  }
  const artifactIds = envelope.provenance?.artifact_ids;
  for (const [, ref] of refs) check(Array.isArray(artifactIds) && artifactIds.includes(ref.artifact_id), `provenance.artifact_ids missing ${ref.artifact_id}`, errors);
  check(result.input_artifact_id === input.corpus_artifact_id, `result.input_artifact_id ${result.input_artifact_id} != ${input.corpus_artifact_id}`, errors);
  check(result.method === (input.method ?? "hybrid"), `result.method ${result.method} != ${input.method ?? "hybrid"}`, errors);
  checkBool(result.clusters_truncated, "result.clusters_truncated", errors);
  const dropped = result.dropped;
  if (isObj(dropped)) {
    for (const key of ["exact", "simhash", "minhash"]) checkInt(dropped[key], `result.dropped.${key}`, errors);
    check(result.documents_dropped === dropped.exact + dropped.simhash + dropped.minhash, "result.documents_dropped != dropped sum", errors);
  } else errors.push("result.dropped missing");
  check(result.documents_in === result.documents_kept + result.documents_dropped, "result.documents_in != kept + dropped", errors);
  const inputMap = new Map();
  if (input.corpus_artifact_id) {
    const payload = readArtifactPayload(ctx, envelope.provenance?.tenant_id, input.corpus_artifact_id);
    if (payload.error) errors.push(`input corpus artifact: ${payload.error}`);
    else {
      try {
        const raw = payload.filename.endsWith(".gz") ? gunzipSync(payload.bytes) : payload.bytes;
        const parsed = parseJsonl(raw.toString("utf8"));
        if (parsed.error) errors.push(`input corpus artifact: ${parsed.error}`);
        else {
          parsed.items.forEach((item, index) => {
            if (isObj(item) && typeof item.record_id === "string") inputMap.set(item.record_id, { ...item, index });
          });
          check(inputMap.size === result.documents_in, `input corpus records ${inputMap.size} != documents_in ${result.documents_in}`, errors);
        }
      } catch (err) {
        errors.push(`input corpus artifact: ${err.message}`);
      }
    }
  }
  const keep = input.keep ?? "first";
  const clusters = Array.isArray(result.clusters) ? result.clusters : [];
  if (!Array.isArray(result.clusters)) errors.push("result.clusters missing");
  const keptIds = new Set();
  const droppedCounts = { exact: 0, simhash: 0, minhash: 0 };
  for (const [index, cluster] of clusters.entries()) {
    const label = `result.clusters[${index}]`;
    if (!isObj(cluster) || !isObj(cluster.kept_document) || !Array.isArray(cluster.duplicates)) {
      errors.push(`${label} invalid`);
      continue;
    }
    const kept = cluster.kept_document;
    const members = [kept, ...cluster.duplicates];
    const memberIds = members.map((item) => item?.record_id);
    check(memberIds.every((id) => typeof id === "string" && inputMap.has(id)), `${label} references unknown record_id`, errors);
    check(cluster.size === members.length, `${label}.size ${cluster.size} != ${members.length}`, errors);
    check(cluster.cluster_id === clusterIdFor(kept.record_id), `${label}.cluster_id not deterministic`, errors);
    keptIds.add(kept.record_id);
    const known = memberIds.map((id) => inputMap.get(id)).filter(Boolean).sort((a, b) => a.index - b.index);
    if (known.length === members.length && known.length > 0) {
      let expected = known[0];
      if (keep === "longest") {
        for (const item of known) if (item.char_count > expected.char_count) expected = item;
      } else if (keep === "highest_quality") {
        for (const item of known) if (item.quality_score > expected.quality_score) expected = item;
      }
      check(expected.record_id === kept.record_id, `${label}.kept_document ${kept.record_id} != ${keep} survivor ${expected.record_id}`, errors);
    }
    for (const dup of cluster.duplicates) {
      if (!isObj(dup)) {
        errors.push(`${label}.duplicates invalid`);
        continue;
      }
      checkEnum(dup.reason, ["exact", "simhash", "minhash"], `${label}.duplicates.reason`, errors);
      if (dup.reason === "exact") check(dup.content_sha256 === kept.content_sha256, `${label} exact duplicate content_sha256 mismatch`, errors);
      if (dup.reason === "simhash") check(Number.isInteger(dup.distance) && dup.distance <= (input.simhash_max_hamming ?? 3), `${label} simhash distance invalid`, errors);
      if (dup.reason === "minhash") check(typeof dup.similarity === "number" && dup.similarity >= (input.minhash_threshold ?? 0.8), `${label} minhash similarity invalid`, errors);
      if (droppedCounts[dup.reason] !== undefined) droppedCounts[dup.reason] += 1;
    }
  }
  if (result.clusters_truncated === false) {
    check(droppedCounts.exact === dropped?.exact && droppedCounts.simhash === dropped?.simhash && droppedCounts.minhash === dropped?.minhash, "cluster duplicate counts != dropped counts", errors);
  }
  const dedupCorpus = artifactRecords["result.artifacts.deduplicated_corpus"];
  if (dedupCorpus?.payload) {
    try {
      const raw = dedupCorpus.filename.endsWith(".gz") ? gunzipSync(dedupCorpus.payload.bytes) : dedupCorpus.payload.bytes;
      const parsed = parseJsonl(raw.toString("utf8"));
      if (parsed.error) errors.push(`deduplicated_corpus: ${parsed.error}`);
      else {
        check(parsed.items.length === result.documents_kept, `deduplicated_corpus records ${parsed.items.length} != documents_kept ${result.documents_kept}`, errors);
        if (result.clusters_truncated === false) {
          const ids = new Set(parsed.items.map((item) => item?.record_id));
          check([...keptIds].every((id) => ids.has(id)), "deduplicated_corpus missing cluster kept documents", errors);
        }
      }
    } catch (err) {
      errors.push(`deduplicated_corpus: ${err.message}`);
    }
  }
  return finishChecks(checks, errors, "result.artifacts");
}

function verifyExportRecord(item, fields, includeProvenance, manifest, recordLabel, errors) {
  if (!isObj(item)) {
    errors.push(`${recordLabel} not an object`);
    return;
  }
  for (const field of fields) check(Object.prototype.hasOwnProperty.call(item, field), `${recordLabel} missing field ${field}`, errors);
  const extraKeys = Object.keys(item).filter((key) => key !== "_provenance" && !fields.includes(key));
  check(extraKeys.length === 0, `${recordLabel} has unselected fields ${extraKeys.join(",")}`, errors);
  if (!includeProvenance) {
    check(!Object.prototype.hasOwnProperty.call(item, "_provenance"), `${recordLabel} has _provenance but include_provenance is false`, errors);
    return;
  }
  const prov = item._provenance;
  if (!isObj(prov)) {
    errors.push(`${recordLabel} missing _provenance`);
    return;
  }
  for (const key of ["archive_id", "archive_sha256", "corpus_artifact_id", "record_id", "url", "date", "warc_offset", "warc_length", "exported_at", "tool_version"]) {
    check(Object.prototype.hasOwnProperty.call(prov, key), `${recordLabel}._provenance missing ${key}`, errors);
  }
  if (isObj(manifest?.source)) {
    check(prov.archive_id === manifest.source.archive_id, `${recordLabel}._provenance.archive_id mismatch`, errors);
    check(prov.archive_sha256 === manifest.source.archive_sha256, `${recordLabel}._provenance.archive_sha256 mismatch`, errors);
    check(prov.corpus_artifact_id === manifest.source.corpus_artifact_id, `${recordLabel}._provenance.corpus_artifact_id mismatch`, errors);
  }
  if (Object.prototype.hasOwnProperty.call(item, "record_id")) check(prov.record_id === item.record_id, `${recordLabel}._provenance.record_id mismatch`, errors);
  if (Object.prototype.hasOwnProperty.call(item, "url")) check(prov.url === item.url, `${recordLabel}._provenance.url mismatch`, errors);
  check(typeof prov.exported_at === "string" && !Number.isNaN(Date.parse(prov.exported_at)), `${recordLabel}._provenance.exported_at invalid`, errors);
  checkStr(prov.tool_version, `${recordLabel}._provenance.tool_version`, errors, { min: 1 });
  checkInt(prov.warc_offset, `${recordLabel}._provenance.warc_offset`, errors);
  checkInt(prov.warc_length, `${recordLabel}._provenance.warc_length`, errors);
}

function verifyExportArtifacts(envelope, input, ctx) {
  const result = envelope.result;
  const dataset = result.dataset;
  if (!isObj(dataset)) return [{ label: "result.dataset", ok: false, errors: ["result.dataset missing"] }];
  const checks = [];
  const errors = [];
  const parts = Array.isArray(dataset.parts) ? dataset.parts : [];
  if (!Array.isArray(dataset.parts)) errors.push("result.dataset.parts missing");
  check(parts.length >= 1 && parts.length <= 64, `result.dataset.parts length ${parts.length} invalid`, errors);
  const manifest = dataset.manifest;
  if (!isObj(manifest)) errors.push("result.dataset.manifest missing");
  const requestedFields = Array.isArray(input.fields) ? input.fields : EXPORT_FIELDS;
  const fields = Array.isArray(manifest?.fields) ? manifest.fields : requestedFields;
  const requestedIncludeProvenance = input.include_provenance ?? true;
  const includeProvenance = manifest?.include_provenance ?? requestedIncludeProvenance;
  const requestedFormat = input.format ?? "jsonl.gz";
  const format = dataset.format ?? requestedFormat;
  const splitBytes = input.split_bytes ?? null;
  let totalDocuments = 0;
  let totalBytes = 0;
  const partIds = [];
  for (const [index, part] of parts.entries()) {
    const label = `result.dataset.parts[${index}]`;
    if (!isObj(part)) {
      errors.push(`${label} invalid`);
      continue;
    }
    partIds.push(part.artifact_id);
    checkInt(part.part, `${label}.part`, errors, { min: 1 });
    checkStr(part.filename, `${label}.filename`, errors, { min: 1 });
    checkInt(part.documents, `${label}.documents`, errors);
    checkInt(part.size_bytes, `${label}.size_bytes`, errors);
    checkRegex(part.sha256, RE.sha, `${label}.sha256`, errors);
    if (splitBytes !== null) check(part.size_bytes <= splitBytes, `${label}.size_bytes ${part.size_bytes} > split_bytes ${splitBytes}`, errors);
    const partRecord = verifyArtifactFile(ctx, "export_dataset", envelope, part.artifact_id, { filename: part.filename, sha256: part.sha256, size_bytes: part.size_bytes }, label);
    checks.push(partRecord);
    totalDocuments += Number.isInteger(part.documents) ? part.documents : 0;
    totalBytes += Number.isInteger(part.size_bytes) ? part.size_bytes : 0;
    if (partRecord.payload) {
      let text;
      try {
        const raw = format === "jsonl.gz" || partRecord.filename.endsWith(".gz") ? gunzipSync(partRecord.payload.bytes) : partRecord.payload.bytes;
        text = raw.toString("utf8");
      } catch (err) {
        errors.push(`${label}: decompress failed: ${err.message}`);
      }
      if (text !== undefined) {
        const parsed = parseJsonl(text);
        if (parsed.error) errors.push(`${label}: ${parsed.error}`);
        else {
          check(parsed.items.length === part.documents, `${label}: ${parsed.items.length} records != part.documents ${part.documents}`, errors);
          for (const [recordIndex, item] of parsed.items.entries()) verifyExportRecord(item, fields, includeProvenance, manifest, `${label}.records[${recordIndex}]`, errors);
        }
      }
    }
  }
  check(totalDocuments === dataset.documents, `sum part documents ${totalDocuments} != dataset.documents ${dataset.documents}`, errors);
  check(totalBytes === dataset.bytes, `sum part bytes ${totalBytes} != dataset.bytes ${dataset.bytes}`, errors);
  check(dataset.format === requestedFormat, "dataset.format mismatch", errors);
  check(dataset.name === (input.name ?? "dataset"), "dataset.name mismatch", errors);
  if (isObj(manifest)) {
    check(manifest.schema === "moon-warc.dataset/1", "manifest.schema invalid", errors);
    check(manifest.name === dataset.name, "manifest.name mismatch", errors);
    check(manifest.format === dataset.format, "manifest.format mismatch", errors);
    check(manifest.documents === dataset.documents, "manifest.documents mismatch", errors);
    check(manifest.bytes === dataset.bytes, "manifest.bytes mismatch", errors);
    check(manifest.include_provenance === requestedIncludeProvenance, "manifest.include_provenance mismatch", errors);
    check(isDeepStrictEqual(manifest.fields, requestedFields), "manifest.fields mismatch", errors);
    if (isObj(manifest.source)) {
      check(manifest.source.corpus_artifact_id === input.corpus_artifact_id, "manifest.source.corpus_artifact_id mismatch", errors);
      if (envelope.provenance?.archive_id !== undefined) check(manifest.source.archive_id === envelope.provenance.archive_id, "manifest.source.archive_id mismatch", errors);
      if (envelope.provenance?.archive_sha256 !== undefined) check(manifest.source.archive_sha256 === envelope.provenance.archive_sha256, "manifest.source.archive_sha256 mismatch", errors);
    } else errors.push("manifest.source missing");
    if (Array.isArray(manifest.parts)) {
      check(manifest.parts.length === parts.length, "manifest.parts length != dataset.parts length", errors);
      for (const [index, part] of parts.entries()) {
        const mpart = manifest.parts[index];
        if (!isObj(mpart)) {
          errors.push(`manifest.parts[${index}] invalid`);
          continue;
        }
        check(mpart.part === part.part && mpart.filename === part.filename && mpart.documents === part.documents && mpart.size_bytes === part.size_bytes && mpart.sha256 === part.sha256, `manifest.parts[${index}] mismatch`, errors);
      }
    } else errors.push("manifest.parts missing");
    validateProvenanceObject(manifest.provenance, "manifest.provenance", errors, "export_dataset");
    if (isObj(manifest.provenance)) {
      check(manifest.provenance.content_trust === "untrusted", "manifest.provenance.content_trust invalid", errors);
      if (manifest.provenance.archive_id !== undefined) check(manifest.provenance.archive_id === manifest.source?.archive_id, "manifest.provenance.archive_id mismatch", errors);
      if (manifest.provenance.archive_sha256 !== undefined) check(manifest.provenance.archive_sha256 === manifest.source?.archive_sha256, "manifest.provenance.archive_sha256 mismatch", errors);
    }
  }
  const manifestId = dataset.manifest_artifact_id;
  if (typeof manifestId === "string") {
    const manifestRecord = verifyManifestArtifact(ctx, "export_dataset", envelope, manifestId, manifest, "result.dataset.manifest_artifact");
    checks.push(manifestRecord);
    const artifactIds = envelope.provenance?.artifact_ids;
    check(Array.isArray(artifactIds) && artifactIds.includes(manifestId), "provenance.artifact_ids missing manifest artifact", errors);
    for (const id of partIds) check(Array.isArray(artifactIds) && artifactIds.includes(id), `provenance.artifact_ids missing part ${id}`, errors);
  } else errors.push("result.dataset.manifest_artifact_id missing");
  return finishChecks(checks, errors, "result.dataset");
}

function verifyJobArtifacts(envelope, input, ctx) {
  const result = envelope.result;
  const checks = [];
  const errors = [];
  if (!Array.isArray(result.artifacts)) errors.push("result.artifacts missing");
  else {
    const producer = typeof result.tool === "string" ? result.tool : null;
    for (const [index, ref] of result.artifacts.entries()) {
      const record = verifyArtifactRef(ctx, producer, envelope, ref, `result.artifacts[${index}]`, { compareProvenance: false, expectedTool: producer });
      checks.push(record);
      const artifactIds = envelope.provenance?.artifact_ids;
      check(Array.isArray(artifactIds) && artifactIds.includes(ref.artifact_id), `provenance.artifact_ids missing ${ref.artifact_id}`, errors);
      if (isObj(record.sidecar_provenance)) {
        if (producer) check(record.sidecar_provenance.tool === producer, `result.artifacts[${index}].sidecar.tool mismatch`, errors);
        if (result.job_id) check(record.sidecar_provenance.job_id === result.job_id, `result.artifacts[${index}].sidecar.job_id mismatch`, errors);
      }
    }
  }
  if (result.artifacts_truncated !== undefined) checkBool(result.artifacts_truncated, "result.artifacts_truncated", errors);
  return finishChecks(checks, errors, "result.artifacts");
}

function verifyStepArtifacts(tool, envelope, input, ctx) {
  if (!isObj(envelope) || envelope.ok !== true || envelope.status !== "completed") return [];
  const result = envelope.result;
  if (!isObj(result)) return [];
  if (tool === "validate_archive") return verifyValidateArtifacts(envelope, input, ctx);
  if (tool === "extract_content") return verifyExtractArtifacts(envelope, input, ctx);
  if (tool === "analyze_corpus_quality") return verifyQualityArtifacts(envelope, input, ctx);
  if (tool === "deduplicate_corpus") return verifyDedupArtifacts(envelope, input, ctx);
  if (tool === "export_dataset") return verifyExportArtifacts(envelope, input, ctx);
  if (tool === "get_job_status") return verifyJobArtifacts(envelope, input, ctx);
  return [];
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
    case "sum_gte": {
      if (!isObj(actual) || !Array.isArray(assertion.keys)) return false;
      const values = assertion.keys.map((key) => actual[key]);
      return values.every((value) => typeof value === "number") && values.reduce((sum, value) => sum + value, 0) >= expected;
    }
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
      if (
        ctx.transportName === "http" &&
        step.tool === "register_archive" &&
        isObj(input.source) &&
        input.source.kind === "path"
      ) {
        const url = ctx.fixtureServer.urlFor(input.source.path);
        input = { ...input, source: { kind: "url", url } };
        result.adapted = true;
        if (ctx.adaptations && !ctx.adaptations.some((note) => note.includes("path sources adapted"))) {
          ctx.adaptations.push(
            `register_archive path sources adapted to HTTPS fixture server (${ctx.fixtureServer.origin}) via MOON_WARC_TEST_ALLOW_ORIGIN and NODE_EXTRA_CA_CERTS`,
          );
        }
      }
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
    let artifactChecks = [];
    try {
      artifactChecks = verifyStepArtifacts(step.tool, stepRecord.envelope, input, ctx);
    } catch (err) {
      artifactChecks = [{ label: "artifact_checks", ok: false, errors: [err.message] }];
    }
    if (artifactChecks.length > 0) {
      stepRecord.artifact_checks = artifactChecks;
      for (const item of artifactChecks) {
        if (!item.ok) result.failures.push(`step ${save}: ${item.label}: ${item.errors.join("; ")}`);
      }
    }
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
    ...(ctx.adaptations && ctx.adaptations.length > 0 ? { adaptations: ctx.adaptations } : {}),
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
  if (summary.adaptations && summary.adaptations.length > 0) {
    lines.push(`- Adaptations: ${summary.adaptations.join("; ")}`);
  }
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
  lines.push("## Commands", "", "```bash", "cd mcp && npm ci && npm run build", "cd .. && moon build cmd/moon-warc --target native --release");
  if (summary.transport === "http") {
    lines.push("node mcp/acceptance/runner.mjs --transport http --server-dir <server-checkout>");
  } else {
    lines.push("node mcp/acceptance/runner.mjs --transport stdio --server-dir <server-checkout>");
  }
  lines.push("```", "");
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

async function startHttpServerProcess(opts, ctx, bin) {
  if (opts.url) {
    const token = opts.token ?? process.env.MOON_WARC_HTTP_TOKEN;
    if (!token) throw new Error("--token (or MOON_WARC_HTTP_TOKEN) is required with --url");
    const transport = createHttpTransport({ url: opts.url, token, timeoutMs: opts.timeoutMs });
    const { init, tools } = await connectMcp(transport);
    ctx.protocolVersion = init?.protocolVersion ?? ctx.protocolVersion;
    ctx.availableTools = tools.map((tool) => tool.name).sort();
    return transport;
  }
  const entry = path.join(opts.serverDir, "mcp", "dist", "index.js");
  if (!existsSync(entry)) throw new Error(`MCP server not built: ${entry} (run cd mcp && npm ci && npm run build)`);
  const port = await findFreePort();
  const token = `mwc_${randomBytes(32).toString("base64url")}`;
  const env = buildServerEnv(opts, ctx, bin);
  env.MOON_WARC_HTTP_TOKEN = token;
  env.MOON_WARC_TENANT_ID = "acceptance";
  env.MOON_WARC_AGENT_ID = "acceptance";
  env.MOON_WARC_SCOPES = "read,write,run,cancel";
  env.MOON_WARC_HTTP_RATE_LIMIT_RPM = "600";
  env.MOON_WARC_HTTP_JOB_SUBMIT_RPM = "120";
  env.MOON_WARC_TEST_ALLOW_ORIGIN = ctx.fixtureServer.origin;
  env.NODE_EXTRA_CA_CERTS = ctx.fixtureServer.certPath;
  const args = [
    ...(needsSqliteFlag() ? ["--experimental-sqlite"] : []),
    entry,
    "--transport",
    "http",
    "--host",
    "127.0.0.1",
    "--port",
    String(port),
  ];
  const child = spawn(process.execPath, args, { cwd: opts.serverDir, env, stdio: ["ignore", "pipe", "pipe"] });
  const stderrChunks = [];
  child.stderr.setEncoding("utf8");
  child.stderr.on("data", (chunk) => {
    stderrChunks.push(chunk);
    while (stderrChunks.join("").length > 65536) stderrChunks.shift();
  });
  let closed = false;
  let exitInfo = null;
  child.on("error", () => {
    closed = true;
  });
  child.on("exit", (code, signal) => {
    closed = true;
    exitInfo = { code, signal };
  });
  const stderrTail = () => stderrChunks.join("").slice(-4000);
  try {
    await waitForPort(port, 15000, () =>
      closed ? `server exited (${JSON.stringify(exitInfo)}): ${stderrTail()}` : stderrTail(),
    );
  } catch (err) {
    try {
      child.kill("SIGKILL");
    } catch {
      // Ignore kill errors.
    }
    throw err;
  }
  const transport = createHttpTransport({ url: `http://127.0.0.1:${port}/mcp`, token, timeoutMs: opts.timeoutMs });
  const baseClose = transport.close;
  transport.stderrTail = stderrTail;
  transport.isClosed = () => closed;
  transport.close = async () => {
    await baseClose();
    if (closed) return;
    child.kill("SIGTERM");
    await new Promise((resolve) => {
      const timer = setTimeout(() => {
        try {
          child.kill("SIGKILL");
        } catch {
          // Ignore kill errors.
        }
        resolve();
      }, 2000);
      child.once("close", () => {
        clearTimeout(timer);
        resolve();
      });
    });
  };
  const { init, tools } = await connectMcp(transport);
  ctx.protocolVersion = init?.protocolVersion ?? ctx.protocolVersion;
  ctx.availableTools = tools.map((tool) => tool.name).sort();
  return transport;
}

async function main() {
  const opts = parseArgs(process.argv.slice(2));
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
    fixtureServer: null,
    adaptations: [],
  };
  const results = [];
  try {
    const bin = resolveBin(opts);
    ctx.cliVersion = probeCliVersion(bin);
    ctx.serverCommit = gitCommit(opts.serverDir);
    prepareFixtures(generatedDir, selected);
    if (opts.transport === "http") {
      ctx.fixtureServer = await startHttpsFixtureServer([REPO_ROOT, FIXTURES_DIR, generatedDir]);
    }
    const start = () =>
      opts.transport === "http" ? startHttpServerProcess(opts, ctx, bin) : startServer(opts, ctx, bin);
    ctx.transport = await start();
    try {
      for (const task of selected) {
        if (ctx.transport.isClosed()) {
          await ctx.transport.close();
          ctx.transport = await start();
        }
        const result = await runTask(task, ctx);
        results.push(result);
        writeFileSync(path.join(opts.out, `${task.id}.json`), `${JSON.stringify(sanitize(result, ctx), null, 2)}\n`);
        if (opts.verbose) console.error(`${task.id} ${result.status} ${result.duration_ms}ms`);
      }
    } finally {
      await ctx.transport.close();
      if (ctx.fixtureServer) await ctx.fixtureServer.close();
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
