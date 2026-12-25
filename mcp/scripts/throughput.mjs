#!/usr/bin/env node
import { spawnSync } from "node:child_process";
import { createHash, randomBytes } from "node:crypto";
import { existsSync, mkdirSync, mkdtempSync, readFileSync, rmSync, statSync, writeFileSync } from "node:fs";
import os from "node:os";
import path from "node:path";
import { gzipSync } from "node:zlib";
import { connectSdkHost, REPO_ROOT } from "../tests/helpers.mjs";

const DEFAULT_OUT = path.join(REPO_ROOT, "mcp", "acceptance", "throughput.json");
const CORPUS_FIXTURE = path.join(REPO_ROOT, "mcp", "acceptance", "fixtures", "corpus.warc");
const LARGE_TARGET_BYTES = 31500000;
const LARGE_INDEX_TARGET_MS = 30000;
const JOB_TARGET_PER_10S = 1;

function parseArgs(argv) {
  const opts = { jobs: 5, out: DEFAULT_OUT, bin: null, keepLarge: false };
  for (let i = 0; i < argv.length; i += 1) {
    const arg = argv[i];
    const next = () => {
      i += 1;
      if (i >= argv.length) throw new Error(`missing value for ${arg}`);
      return argv[i];
    };
    if (arg === "--jobs") opts.jobs = Number(next());
    else if (arg === "--out") opts.out = path.resolve(next());
    else if (arg === "--bin") opts.bin = path.resolve(next());
    else if (arg === "--keep-large") opts.keepLarge = true;
    else if (arg === "--help" || arg === "-h") {
      console.log("Usage: node mcp/scripts/throughput.mjs [--jobs 5] [--out FILE] [--bin PATH] [--keep-large]");
      process.exit(0);
    } else throw new Error(`unknown argument: ${arg}`);
  }
  if (!Number.isInteger(opts.jobs) || opts.jobs < 1) throw new Error("--jobs must be a positive integer");
  return opts;
}

function resolveBin(explicit) {
  if (explicit) return explicit;
  for (const parts of [
    ["_build", "native", "release", "build", "cmd", "moon-warc", "moon-warc.exe"],
    ["_build", "native", "release", "build", "cmd", "moon-warc", "moon-warc"],
  ]) {
    const candidate = path.join(REPO_ROOT, ...parts);
    if (existsSync(candidate)) return candidate;
  }
  return null;
}

function gitCommit() {
  const result = spawnSync("git", ["-C", REPO_ROOT, "rev-parse", "--short", "HEAD"], { encoding: "utf8" });
  return result.status === 0 ? (result.stdout ?? "").trim() || null : null;
}

function cliVersion(bin) {
  if (!bin) return null;
  const result = spawnSync(bin, ["--version"], { encoding: "utf8", timeout: 15000 });
  if (result.status !== 0) return null;
  const match = /moon-warc\s+(\S+)/.exec(result.stdout ?? "");
  return match ? match[1] : null;
}

function warcRecord({ type, url, date, body, contentType, recordId }) {
  const bodyBuf = Buffer.isBuffer(body) ? body : Buffer.from(body ?? "", "utf8");
  const lines = ["WARC/1.1", `WARC-Type: ${type}`, `WARC-Record-ID: ${recordId}`, `WARC-Date: ${date}`];
  if (url) lines.push(`WARC-Target-URI: ${url}`);
  let payload;
  if (type === "response") {
    const httpLines = [`HTTP/1.1 200 OK`, `Content-Type: ${contentType ?? "text/html; charset=utf-8"}`];
    payload = Buffer.concat([Buffer.from(`${httpLines.join("\r\n")}\r\n\r\n`, "latin1"), bodyBuf]);
    lines.push("Content-Type: application/http; msgtype=response");
  } else {
    payload = bodyBuf;
    lines.push(`Content-Type: ${contentType ?? "application/warc-fields"}`);
  }
  lines.push(`Content-Length: ${payload.length}`);
  return Buffer.concat([Buffer.from(`${lines.join("\r\n")}\r\n\r\n`, "latin1"), payload, Buffer.from("\r\n\r\n", "latin1")]);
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
  const info = Buffer.from("software: moon-warc-throughput-harness\r\nformat: WARC File Format 1.1\r\n", "latin1");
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

function requireCompleted(response, label) {
  const envelope = response.structuredContent;
  if (response.isError === true || !envelope || envelope.ok !== true) {
    throw new Error(`${label} failed: ${response.content?.[0]?.text ?? JSON.stringify(response)}`);
  }
  return envelope;
}

async function waitForJob(host, jobId) {
  const deadline = Date.now() + 60000;
  while (Date.now() < deadline) {
    const response = await host.call("get_job_status", { job_id: jobId, wait_seconds: 5 });
    const envelope = requireCompleted(response, "get_job_status");
    const state = envelope.result?.state;
    if (state === "succeeded" || state === "failed" || state === "cancelled") return envelope.result;
  }
  throw new Error(`job ${jobId} did not reach a terminal state`);
}

async function main() {
  const opts = parseArgs(process.argv.slice(2));
  const bin = resolveBin(opts.bin);
  const commit = gitCommit();
  const loadStart = os.loadavg();
  const generatedDir = mkdtempSync(path.join(os.tmpdir(), "moon-warc-throughput-"));
  const largePath = path.join(generatedDir, "large.warc.gz");
  const host = await connectSdkHost({
    clientInfo: { name: "moon-warc-throughput-harness", version: "0.9.0" },
    env: {
      ...(bin ? { MOON_WARC_BIN: bin } : {}),
      ...(commit ? { MOON_WARC_SOURCE_COMMIT: commit } : {}),
    },
  });
  try {
    const registerCorpus = requireCompleted(
      await host.call("register_archive", { source: { kind: "path", path: CORPUS_FIXTURE } }),
      "register_archive(corpus)",
    );
    const corpusId = registerCorpus.result.archive_id;
    const runTag = randomBytes(4).toString("hex");
    const jobDurations = [];
    const jobStates = [];
    const batchStart = performance.now();
    for (let i = 0; i < opts.jobs; i += 1) {
      const key = `throughput-extract-${String(i + 1).padStart(4, "0")}-${runTag}`;
      const jobStart = performance.now();
      const submit = requireCompleted(
        await host.call("extract_content", { archive_id: corpusId, async: true, idempotency_key: key }),
        "extract_content(async)",
      );
      if (submit.status !== "accepted" || !submit.job?.job_id) {
        throw new Error(`extract_content(async) did not return accepted: ${JSON.stringify(submit)}`);
      }
      const final = await waitForJob(host, submit.job.job_id);
      jobStates.push(final.state);
      jobDurations.push(Number((performance.now() - jobStart).toFixed(3)));
      if (final.state !== "succeeded") throw new Error(`throughput job ${i + 1} ended in state ${final.state}`);
    }
    const batchElapsedMs = performance.now() - batchStart;
    const jobsPer10s = (opts.jobs / batchElapsedMs) * 10000;

    const largeStart = performance.now();
    writeLargeWarcGz(largePath);
    const largeGenMs = performance.now() - largeStart;
    const largeSize = statSync(largePath).size;
    const largeSha = createHash("sha256").update(readFileSync(largePath)).digest("hex");
    const registerLarge = requireCompleted(
      await host.call("register_archive", { source: { kind: "path", path: largePath } }),
      "register_archive(large)",
    );
    const largeId = registerLarge.result.archive_id;
    const searchStart = performance.now();
    const search = requireCompleted(
      await host.call("search_snapshots", { archive_id: largeId, limit: 10 }),
      "search_snapshots(large)",
    );
    const mcpColdSearchMs = performance.now() - searchStart;

    const indexOut = path.join(generatedDir, "large.index.jsonl");
    const cliStart = performance.now();
    const cli = spawnSync(bin ?? "moon-warc", ["index", largePath, "--format", "jsonl", "--archive-id", largeId, "-o", indexOut], {
      encoding: "utf8",
      timeout: 120000,
    });
    const cliIndexMs = performance.now() - cliStart;
    if (cli.status !== 0) throw new Error(`CLI index failed: ${cli.stderr || cli.stdout}`);
    const indexLines = readFileSync(indexOut, "utf8").trim().split("\n").filter(Boolean).length;

    const loadEnd = os.loadavg();
    const jobsPass = jobsPer10s >= JOB_TARGET_PER_10S;
    const indexPass = mcpColdSearchMs <= LARGE_INDEX_TARGET_MS && cliIndexMs <= LARGE_INDEX_TARGET_MS;
    const report = {
      schema: "moon-warc.throughput/1",
      gate: "G17",
      generated_at: new Date().toISOString(),
      source_commit: commit,
      cli_version: cliVersion(bin),
      node_version: process.version,
      environment: {
        platform: os.platform(),
        release: os.release(),
        arch: os.arch(),
        cpu_model: os.cpus()[0]?.model ?? null,
        cpu_count: os.cpus().length,
        total_memory_bytes: os.totalmem(),
        loadavg_start: loadStart.map((value) => Number(value.toFixed(2))),
        loadavg_end: loadEnd.map((value) => Number(value.toFixed(2))),
      },
      jobs: {
        fixture: "mcp/acceptance/fixtures/corpus.warc",
        tool: "extract_content",
        async: true,
        jobs_submitted: opts.jobs,
        jobs_completed: jobStates.filter((state) => state === "succeeded").length,
        job_states: jobStates,
        elapsed_ms: Number(batchElapsedMs.toFixed(3)),
        per_job_ms: jobDurations,
        jobs_per_10s: Number(jobsPer10s.toFixed(3)),
        target_jobs_per_10s: JOB_TARGET_PER_10S,
        pass: jobsPass,
      },
      large_index: {
        fixture: "generated large.warc.gz (34 MB synthetic WARC.GZ; 31.5 MB Common Crawl excerpt absent)",
        fixture_generated_ms: Number(largeGenMs.toFixed(3)),
        size_bytes: largeSize,
        sha256: `sha256:${largeSha}`,
        target_min_bytes: LARGE_TARGET_BYTES,
        records: search.result.total_estimate ?? null,
        mcp_search_snapshots_cold_ms: Number(mcpColdSearchMs.toFixed(3)),
        cli_index_jsonl_ms: Number(cliIndexMs.toFixed(3)),
        cli_index_records: indexLines,
        target_ms: LARGE_INDEX_TARGET_MS,
        pass: indexPass,
      },
      summary: {
        jobs_pass: jobsPass,
        large_index_pass: indexPass,
        all_pass: jobsPass && indexPass,
      },
    };
    mkdirSync(path.dirname(opts.out), { recursive: true });
    writeFileSync(opts.out, `${JSON.stringify(report, null, 2)}\n`);
    console.log(`jobs: ${report.jobs.jobs_completed}/${opts.jobs} in ${report.jobs.elapsed_ms}ms = ${report.jobs.jobs_per_10s} jobs/10s ${jobsPass ? "PASS" : "FAIL"}`);
    console.log(`large index: MCP cold search=${report.large_index.mcp_search_snapshots_cold_ms}ms CLI index=${report.large_index.cli_index_jsonl_ms}ms target=${LARGE_INDEX_TARGET_MS}ms ${indexPass ? "PASS" : "FAIL"}`);
    console.log(`wrote ${path.relative(REPO_ROOT, opts.out)}`);
    if (!report.summary.all_pass) process.exitCode = 1;
  } finally {
    await host.close();
    if (!opts.keepLarge) rmSync(generatedDir, { recursive: true, force: true });
    else console.log(`kept generated fixtures in ${generatedDir}`);
  }
}

await main();
