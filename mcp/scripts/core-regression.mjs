#!/usr/bin/env node
import { spawnSync } from "node:child_process";
import { mkdirSync, writeFileSync } from "node:fs";
import os from "node:os";
import path from "node:path";
import { REPO_ROOT } from "../tests/helpers.mjs";

const DEFAULT_OUT = path.join(REPO_ROOT, "mcp", "acceptance", "core-regression.json");

function parseArgs(argv) {
  const opts = { out: DEFAULT_OUT, interopPython: process.env.INTEROP_PYTHON || "python3" };
  for (let i = 0; i < argv.length; i += 1) {
    const arg = argv[i];
    const next = () => {
      i += 1;
      if (i >= argv.length) throw new Error(`missing value for ${arg}`);
      return argv[i];
    };
    if (arg === "--out") opts.out = path.resolve(next());
    else if (arg === "--interop-python") opts.interopPython = next();
    else if (arg === "--help" || arg === "-h") {
      console.log("Usage: node mcp/scripts/core-regression.mjs [--out FILE] [--interop-python PATH]");
      process.exit(0);
    } else throw new Error(`unknown argument: ${arg}`);
  }
  return opts;
}

function run(command, args, options = {}) {
  const start = performance.now();
  const result = spawnSync(command, args, {
    cwd: REPO_ROOT,
    encoding: "utf8",
    timeout: options.timeout ?? 600000,
    env: { ...process.env, ...(options.env ?? {}) },
    maxBuffer: 64 * 1024 * 1024,
  });
  const durationMs = Number((performance.now() - start).toFixed(1));
  const stdout = result.stdout ?? "";
  const stderr = result.stderr ?? "";
  return {
    command: [command, ...args].join(" "),
    exit_code: result.status,
    signal: result.signal ?? null,
    duration_ms: durationMs,
    stdout,
    stderr,
    pass: result.status === 0,
  };
}

function tail(text, lines = 20) {
  return text.trimEnd().split("\n").slice(-lines).join("\n");
}

function summarizeRun(runResult, extra = {}) {
  const entry = {
    command: runResult.command,
    exit_code: runResult.exit_code,
    duration_ms: runResult.duration_ms,
    pass: runResult.pass,
    ...extra,
  };
  if (!runResult.pass) entry.output_tail = tail(`${runResult.stdout}\n${runResult.stderr}`);
  return entry;
}

function parseMoonTest(stdout) {
  const targets = {};
  for (const match of stdout.matchAll(/Total tests: (\d+), passed: (\d+), failed: (\d+)\. \[([^\]]+)\]/g)) {
    targets[match[4]] = { total: Number(match[1]), passed: Number(match[2]), failed: Number(match[3]) };
  }
  return targets;
}

function parseBench(stdout) {
  const total = /Total tests: (\d+), passed: (\d+), failed: (\d+)\./.exec(stdout);
  const gate = /bench gate passed: (\d+)\/(\d+) benchmarks within ([0-9.]+)x baseline/.exec(stdout);
  const rows = [];
  for (const match of stdout.matchAll(/^(bench: .+?)\s+([0-9.]+)([µnm]?s)\s+([0-9.]+)([µnm]?s)\s+([0-9.]+)x\s+([0-9.]+)([µnm]?s)\s+(\w+)$/gm)) {
    rows.push({
      benchmark: match[1].trim(),
      actual: `${match[2]}${match[3]}`,
      baseline: `${match[4]}${match[5]}`,
      ratio: Number(match[6]),
      limit: `${match[7]}${match[8]}`,
      status: match[9],
    });
  }
  return {
    total: total ? { tests: Number(total[1]), passed: Number(total[2]), failed: Number(total[3]) } : null,
    gate: gate ? { passed: Number(gate[1]), total: Number(gate[2]), max_regression_factor: Number(gate[3]) } : null,
    rows,
  };
}

function parseDocs(stdout) {
  const notes = stdout.split("\n").filter((line) => line.startsWith("[ok] ")).map((line) => line.slice(5));
  return { notes };
}

function parsePackage(stdout) {
  const match = /package gate passed: (\d+) files, no non-package leakage/.exec(stdout);
  return match ? { files: Number(match[1]), leaked: 0 } : null;
}

function gitCommit() {
  const result = spawnSync("git", ["-C", REPO_ROOT, "rev-parse", "--short", "HEAD"], { encoding: "utf8" });
  return result.status === 0 ? (result.stdout ?? "").trim() || null : null;
}

function toolVersion(command, args) {
  const result = spawnSync(command, args, { cwd: REPO_ROOT, encoding: "utf8", timeout: 30000 });
  return result.status === 0 ? (result.stdout ?? "").trim() : null;
}

async function main() {
  const opts = parseArgs(process.argv.slice(2));
  const commit = gitCommit();
  const moonVersion = toolVersion("moon", ["version", "--all"]);
  const nodeVersion = process.version;
  const pythonVersion = toolVersion(opts.interopPython, ["--version"]);

  const check = run("moon", ["check", "--warn-list", "@a", "--target", "all"]);
  const test = run("moon", ["test", "--warn-list", "@a", "--target", "all"]);
  const fmt = run("moon", ["fmt", "--check"]);
  const info = run("moon", ["info"]);
  const mbtiDiff = run("git", ["diff", "--exit-code", "--", "*.mbti"]);
  const mbtiUntracked = run("git", ["ls-files", "--others", "--exclude-standard", "--", "*.mbti"]);
  const interop = run(opts.interopPython, ["scripts/verify_interop.py"], { timeout: 600000 });
  const docs = run("python3", ["tools/gates/check_docs.py"]);
  const bench = run("python3", ["tools/gates/check_bench.py"], { timeout: 600000 });
  const notice = run("python3", ["tools/gates/check_notice.py"]);
  const pkg = run("python3", ["tools/gates/check_package.py"]);

  const interopSummary = /SUMMARY: fixtures (\d+)\/(\d+) passed, reverse (\d+)\/(\d+) passed/.exec(interop.stdout);
  const interopResult = /RESULT: (\w+)/.exec(interop.stdout);
  const mbtiClean = mbtiDiff.pass && mbtiUntracked.pass && (mbtiUntracked.stdout ?? "").trim() === "";
  const testTargets = parseMoonTest(test.stdout);
  const benchSummary = parseBench(bench.stdout);
  const docsSummary = parseDocs(docs.stdout);
  const packageSummary = parsePackage(pkg.stdout);

  const results = {
    moon_check: summarizeRun(check, { targets: "all", warn_list: "@a" }),
    moon_test: summarizeRun(test, { targets: testTargets }),
    moon_fmt_check: summarizeRun(fmt),
    mbti_diff: {
      command: "moon info && git diff --exit-code -- '*.mbti' && test -z \"$(git ls-files --others --exclude-standard -- '*.mbti')\"",
      moon_info_exit_code: info.exit_code,
      diff_exit_code: mbtiDiff.exit_code,
      untracked_exit_code: mbtiUntracked.exit_code,
      untracked_files: (mbtiUntracked.stdout ?? "").trim().split("\n").filter(Boolean),
      pass: info.pass && mbtiClean,
    },
    verify_interop: summarizeRun(interop, {
      python: opts.interopPython,
      fixtures: interopSummary ? { passed: Number(interopSummary[1]), total: Number(interopSummary[2]) } : null,
      reverse: interopSummary ? { passed: Number(interopSummary[3]), total: Number(interopSummary[4]) } : null,
      result: interopResult ? interopResult[1] : null,
    }),
    check_docs: summarizeRun(docs, { notes: docsSummary.notes }),
    check_bench: summarizeRun(bench, { summary: benchSummary }),
    check_notice: summarizeRun(notice, { summary: tail(notice.stdout, 1) }),
    check_package: summarizeRun(pkg, { summary: packageSummary }),
  };

  const allPass = Object.values(results).every((entry) => entry.pass === true);
  const report = {
    schema: "moon-warc.core-regression/1",
    gate: "G13",
    generated_at: new Date().toISOString(),
    source_commit: commit,
    toolchain: {
      moon: moonVersion,
      node: nodeVersion,
      python: pythonVersion,
      platform: `${os.platform()} ${os.release()} ${os.arch()}`,
    },
    results,
    summary: {
      gates_run: Object.keys(results).length,
      gates_passed: Object.values(results).filter((entry) => entry.pass === true).length,
      all_pass: allPass,
    },
  };
  mkdirSync(path.dirname(opts.out), { recursive: true });
  writeFileSync(opts.out, `${JSON.stringify(report, null, 2)}\n`);
  for (const [name, entry] of Object.entries(results)) {
    console.log(`${name}: ${entry.pass ? "PASS" : "FAIL"}`);
  }
  console.log(`wrote ${path.relative(REPO_ROOT, opts.out)}`);
  if (!allPass) process.exitCode = 1;
}

await main();
