#!/usr/bin/env node
import { spawnSync } from "node:child_process";
import { randomBytes } from "node:crypto";
import { existsSync, mkdirSync, writeFileSync } from "node:fs";
import os from "node:os";
import path from "node:path";
import { connectSdkHost, REPO_ROOT } from "../tests/helpers.mjs";

const DEFAULT_OUT = path.join(REPO_ROOT, "mcp", "acceptance", "latency.json");
const FIXTURES = {
  small: path.join(REPO_ROOT, "docs", "sample-cli.warc.gz"),
  history: path.join(REPO_ROOT, "mcp", "acceptance", "fixtures", "history.warc"),
  corpus: path.join(REPO_ROOT, "mcp", "acceptance", "fixtures", "corpus.warc"),
};
const THRESHOLDS_MS = {
  inspect_archive: 2000,
  validate_archive: 3000,
  search_snapshots: 2000,
  get_snapshot: 1000,
  compare_snapshots: 2000,
  job_submit_accepted: 500,
};

function parseArgs(argv) {
  const opts = { runs: 20, out: DEFAULT_OUT, bin: null };
  for (let i = 0; i < argv.length; i += 1) {
    const arg = argv[i];
    const next = () => {
      i += 1;
      if (i >= argv.length) throw new Error(`missing value for ${arg}`);
      return argv[i];
    };
    if (arg === "--runs") opts.runs = Number(next());
    else if (arg === "--out") opts.out = path.resolve(next());
    else if (arg === "--bin") opts.bin = path.resolve(next());
    else if (arg === "--help" || arg === "-h") {
      console.log("Usage: node mcp/scripts/latency.mjs [--runs 20] [--out FILE] [--bin PATH]");
      process.exit(0);
    } else throw new Error(`unknown argument: ${arg}`);
  }
  if (!Number.isInteger(opts.runs) || opts.runs < 1) throw new Error("--runs must be a positive integer");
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

function percentile(sorted, p) {
  const rank = Math.ceil((p / 100) * sorted.length);
  return sorted[Math.min(sorted.length - 1, Math.max(0, rank - 1))];
}

function summarize(samples, thresholdMs) {
  const sorted = [...samples].sort((a, b) => a - b);
  const sum = samples.reduce((acc, value) => acc + value, 0);
  const p95 = percentile(sorted, 95);
  return {
    runs: samples.length,
    threshold_ms: thresholdMs,
    p50_ms: Number(percentile(sorted, 50).toFixed(3)),
    p95_ms: Number(p95.toFixed(3)),
    mean_ms: Number((sum / samples.length).toFixed(3)),
    min_ms: Number(sorted[0].toFixed(3)),
    max_ms: Number(sorted[sorted.length - 1].toFixed(3)),
    samples_ms: samples.map((value) => Number(value.toFixed(3))),
    pass: p95 <= thresholdMs,
  };
}

function requireCompleted(response, label) {
  const envelope = response.structuredContent;
  if (response.isError === true || !envelope || envelope.ok !== true) {
    throw new Error(`${label} failed: ${response.content?.[0]?.text ?? JSON.stringify(response)}`);
  }
  return envelope;
}

async function timedCall(host, name, args, label) {
  const start = performance.now();
  const response = await host.call(name, args);
  const elapsed = performance.now() - start;
  requireCompleted(response, label);
  return { elapsed, envelope: response.structuredContent };
}

async function waitForJob(host, jobId) {
  const deadline = Date.now() + 30000;
  while (Date.now() < deadline) {
    const response = await host.call("get_job_status", { job_id: jobId, wait_seconds: 5 });
    const envelope = requireCompleted(response, "get_job_status");
    const state = envelope.result?.state;
    if (state === "succeeded" || state === "failed" || state === "cancelled") return state;
  }
  throw new Error(`job ${jobId} did not reach a terminal state`);
}

async function main() {
  const opts = parseArgs(process.argv.slice(2));
  const bin = resolveBin(opts.bin);
  const commit = gitCommit();
  const loadStart = os.loadavg();
  const host = await connectSdkHost({
    clientInfo: { name: "moon-warc-latency-harness", version: "0.9.0" },
    env: {
      ...(bin ? { MOON_WARC_BIN: bin } : {}),
      ...(commit ? { MOON_WARC_SOURCE_COMMIT: commit } : {}),
    },
  });
  try {
    const tools = (await host.client.listTools()).tools.map((tool) => tool.name);
    const serverInfo = host.client.getServerVersion() ?? null;
    const registered = {};
    for (const [key, filePath] of Object.entries(FIXTURES)) {
      const response = await host.call("register_archive", { source: { kind: "path", path: filePath } });
      registered[key] = requireCompleted(response, `register_archive(${key})`).result;
    }
    const smallId = registered.small.archive_id;
    const historyId = registered.history.archive_id;
    const corpusId = registered.corpus.archive_id;

    const warmSearch = requireCompleted(
      await host.call("search_snapshots", { archive_id: historyId, url: "https://history.test/page" }),
      "search_snapshots warmup",
    );
    const historyItems = warmSearch.result.items;
    if (!Array.isArray(historyItems) || historyItems.length < 2) {
      throw new Error("history.warc search did not return two snapshots for https://history.test/page");
    }
    const leftSnapshot = historyItems[0].snapshot_id;
    const rightSnapshot = historyItems[1].snapshot_id;

    const results = {};
    const samples = { inspect_archive: [], validate_archive: [], search_snapshots: [], get_snapshot: [], compare_snapshots: [], job_submit_accepted: [] };

    for (let i = 0; i < opts.runs; i += 1) {
      const inspect = await timedCall(host, "inspect_archive", { archive_id: smallId }, "inspect_archive");
      samples.inspect_archive.push(inspect.elapsed);
    }
    results.inspect_archive = {
      fixture: "docs/sample-cli.warc.gz",
      ...summarize(samples.inspect_archive, THRESHOLDS_MS.inspect_archive),
    };

    for (let i = 0; i < opts.runs; i += 1) {
      const validate = await timedCall(host, "validate_archive", { archive_id: smallId, mode: "strict" }, "validate_archive");
      samples.validate_archive.push(validate.elapsed);
    }
    results.validate_archive = {
      fixture: "docs/sample-cli.warc.gz",
      mode: "strict",
      ...summarize(samples.validate_archive, THRESHOLDS_MS.validate_archive),
    };

    for (let i = 0; i < opts.runs; i += 1) {
      const search = await timedCall(host, "search_snapshots", { archive_id: historyId, url: "https://history.test/page" }, "search_snapshots");
      samples.search_snapshots.push(search.elapsed);
    }
    results.search_snapshots = {
      fixture: "mcp/acceptance/fixtures/history.warc",
      query: "url=https://history.test/page (index prebuilt by warmup call)",
      ...summarize(samples.search_snapshots, THRESHOLDS_MS.search_snapshots),
    };

    for (let i = 0; i < opts.runs; i += 1) {
      const get = await timedCall(host, "get_snapshot", { archive_id: historyId, snapshot_id: leftSnapshot, max_body_bytes: 262144 }, "get_snapshot");
      samples.get_snapshot.push(get.elapsed);
    }
    results.get_snapshot = {
      fixture: "mcp/acceptance/fixtures/history.warc",
      max_body_bytes: 262144,
      ...summarize(samples.get_snapshot, THRESHOLDS_MS.get_snapshot),
    };

    for (let i = 0; i < opts.runs; i += 1) {
      const compare = await timedCall(
        host,
        "compare_snapshots",
        { left: { archive_id: historyId, snapshot_id: leftSnapshot }, right: { archive_id: historyId, snapshot_id: rightSnapshot }, mode: "text", max_diff_bytes: 4096 },
        "compare_snapshots",
      );
      samples.compare_snapshots.push(compare.elapsed);
    }
    results.compare_snapshots = {
      fixture: "mcp/acceptance/fixtures/history.warc",
      mode: "text",
      max_diff_bytes: 4096,
      ...summarize(samples.compare_snapshots, THRESHOLDS_MS.compare_snapshots),
    };

    const runTag = randomBytes(4).toString("hex");
    for (let i = 0; i < opts.runs; i += 1) {
      const key = `latency-extract-${String(i + 1).padStart(4, "0")}-${runTag}`;
      const submit = await timedCall(host, "extract_content", { archive_id: corpusId, async: true, idempotency_key: key }, "extract_content(async)");
      if (submit.envelope.status !== "accepted" || !submit.envelope.job?.job_id) {
        throw new Error(`extract_content(async) did not return accepted: ${JSON.stringify(submit.envelope)}`);
      }
      samples.job_submit_accepted.push(submit.elapsed);
      const state = await waitForJob(host, submit.envelope.job.job_id);
      if (state !== "succeeded") throw new Error(`latency job ${i + 1} ended in state ${state}`);
    }
    results.job_submit_accepted = {
      fixture: "mcp/acceptance/fixtures/corpus.warc",
      tool: "extract_content",
      async: true,
      ...summarize(samples.job_submit_accepted, THRESHOLDS_MS.job_submit_accepted),
    };

    const loadEnd = os.loadavg();
    const passed = Object.values(results).filter((entry) => entry.pass).length;
    const report = {
      schema: "moon-warc.latency/1",
      gate: "G16",
      generated_at: new Date().toISOString(),
      source_commit: commit,
      cli_version: cliVersion(bin),
      node_version: process.version,
      server_info: serverInfo,
      tools_available: tools,
      runs_per_tool: opts.runs,
      p95_method: "nearest-rank: sorted[ceil(0.95 * n) - 1]",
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
      tools: results,
      summary: {
        tools_measured: Object.keys(results).length,
        passed,
        failed: Object.keys(results).length - passed,
        all_pass: passed === Object.keys(results).length,
      },
    };
    mkdirSync(path.dirname(opts.out), { recursive: true });
    writeFileSync(opts.out, `${JSON.stringify(report, null, 2)}\n`);
    for (const [name, entry] of Object.entries(results)) {
      console.log(`${name}: p95=${entry.p95_ms}ms threshold=${entry.threshold_ms}ms ${entry.pass ? "PASS" : "FAIL"}`);
    }
    console.log(`wrote ${path.relative(REPO_ROOT, opts.out)}`);
    if (!report.summary.all_pass) process.exitCode = 1;
  } finally {
    await host.close();
  }
}

await main();
