#!/usr/bin/env node
import { spawnSync } from "node:child_process";
import { accessSync, constants, existsSync, mkdirSync, mkdtempSync, readdirSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import os from "node:os";
import path from "node:path";
import { REPO_ROOT } from "../tests/helpers.mjs";

const DEFAULT_OUT = path.join(REPO_ROOT, "mcp", "acceptance", "hosts.json");
const HOSTS_DIR = path.join(REPO_ROOT, "mcp", "acceptance", "hosts");
const CANDIDATE_HOSTS = [
  { name: "Claude Desktop", binaries: ["claude-desktop"], apps: ["claude-desktop", "Claude"] },
  { name: "Claude Code", binaries: ["claude"], apps: ["claude"], runner: "claude-code" },
  { name: "Cursor", binaries: ["cursor"], apps: ["cursor", "Cursor"] },
  { name: "VS Code Copilot", binaries: ["code", "codium", "code-insiders"], apps: ["code", "vscode", "Visual Studio Code"] },
  { name: "Codex CLI", binaries: ["codex"], apps: ["codex"], runner: "codex-cli" },
  { name: "Cline", binaries: ["cline"], apps: ["cline"], runner: "cline" },
  { name: "Continue", binaries: ["continue", "cn"], apps: ["continue"], runner: "continue" },
];
const EXPECTED_SEQUENCE = [
  "register_archive",
  "inspect_archive",
  "validate_archive",
  "register_archive",
  "inspect_archive",
  "validate_archive",
];

function parseArgs(argv) {
  const opts = { out: DEFAULT_OUT, runHosts: false };
  for (let i = 0; i < argv.length; i += 1) {
    const arg = argv[i];
    const next = () => {
      i += 1;
      if (i >= argv.length) throw new Error(`missing value for ${arg}`);
      return argv[i];
    };
    if (arg === "--out") opts.out = path.resolve(next());
    else if (arg === "--run-hosts") opts.runHosts = true;
    else if (arg === "--help" || arg === "-h") {
      console.log("Usage: node mcp/scripts/hosts.mjs [--out FILE] [--run-hosts]");
      process.exit(0);
    } else throw new Error(`unknown argument: ${arg}`);
  }
  return opts;
}

function isExecutable(filePath) {
  try {
    accessSync(filePath, constants.X_OK);
    return true;
  } catch {
    return false;
  }
}

function findOnPath(binary) {
  for (const dir of (process.env.PATH ?? "").split(path.delimiter)) {
    if (!dir) continue;
    const candidate = path.join(dir, binary);
    if (existsSync(candidate) && isExecutable(candidate)) return candidate;
  }
  return null;
}

function findDesktopApp(appNames) {
  const roots = [
    "/usr/share/applications",
    "/usr/local/share/applications",
    path.join(os.homedir(), ".local", "share", "applications"),
    "/Applications",
    path.join(os.homedir(), "Applications"),
  ];
  for (const root of roots) {
    if (!existsSync(root)) continue;
    for (const app of appNames) {
      for (const suffix of [".desktop", ".app", ""]) {
        const candidate = path.join(root, `${app}${suffix}`);
        if (existsSync(candidate)) return candidate;
      }
    }
  }
  return null;
}

function detectHosts() {
  return CANDIDATE_HOSTS.map((host) => {
    const binaryPaths = host.binaries.map((binary) => ({ binary, path: findOnPath(binary) })).filter((entry) => entry.path);
    const appPaths = host.apps.map((app) => findDesktopApp([app])).filter(Boolean);
    return {
      name: host.name,
      detected: binaryPaths.length > 0 || appPaths.length > 0,
      binaries: binaryPaths,
      apps: appPaths,
    };
  });
}

function gitCommit() {
  const result = spawnSync("git", ["-C", REPO_ROOT, "rev-parse", "--short", "HEAD"], { encoding: "utf8" });
  return result.status === 0 ? (result.stdout ?? "").trim() || null : null;
}

function runHostScript(scriptName, outPath) {
  const result = spawnSync(process.execPath, [path.join(REPO_ROOT, "mcp", "scripts", scriptName), "--out", outPath], {
    cwd: REPO_ROOT,
    encoding: "utf8",
    timeout: 120000,
  });
  if (result.status !== 0) {
    return { pass: false, exit_code: result.status, error: (result.stderr || result.stdout || "").trim().slice(-2000) };
  }
  const session = JSON.parse(readFileSync(outPath, "utf8"));
  return {
    pass: session.workflow_completed === true,
    exit_code: result.status,
    host: session.host,
    host_kind: session.host_kind,
    counts_toward_g2: session.counts_toward_g2,
    protocol_version: session.protocol_version ?? null,
    server: session.server ?? null,
    tools_count: session.tools?.length ?? 0,
    tools: session.tools ?? [],
    workflow: session.workflow,
    workflow_completed: session.workflow_completed,
    calls: session.calls,
    stdout_all_jsonrpc: session.stdout_all_jsonrpc ?? null,
    server_exit: session.server_exit ?? null,
  };
}

function validateWorkflow(calls) {
  if (!Array.isArray(calls) || calls.length !== EXPECTED_SEQUENCE.length) return false;
  for (let i = 0; i < EXPECTED_SEQUENCE.length; i += 1) {
    const call = calls[i];
    if (call.tool !== EXPECTED_SEQUENCE[i]) return false;
    if (call.isError !== false || call.ok !== true) return false;
    const tripleStart = i - (i % 3);
    if (!call.archive_id) return false;
    if (i % 3 !== 0 && call.archive_id !== calls[tripleStart].archive_id) return false;
    if (i % 3 === 1 && typeof call.result_summary?.records !== "number") return false;
    if (i % 3 === 2 && (call.result_summary?.valid !== true || call.result_summary?.error_count !== 0)) return false;
  }
  return true;
}

function runHostRunners(detected) {
  const detectedNames = new Set(detected.filter((host) => host.detected).map((host) => host.name));
  const results = [];
  for (const host of CANDIDATE_HOSTS) {
    if (!host.runner || !detectedNames.has(host.name)) continue;
    const outPath = path.join(HOSTS_DIR, `${host.runner}.json`);
    const result = spawnSync(
      process.execPath,
      [path.join(HOSTS_DIR, "run-host.mjs"), "--host", host.runner, "--out", outPath],
      { cwd: REPO_ROOT, encoding: "utf8", timeout: 180000 },
    );
    results.push({
      host: host.name,
      runner: host.runner,
      exit_code: result.status,
      output: `${result.stdout ?? ""}${result.stderr ?? ""}`.trim().slice(-1000),
    });
  }
  return results;
}

function loadHostRuns() {
  if (!existsSync(HOSTS_DIR)) return [];
  const runs = [];
  for (const name of readdirSync(HOSTS_DIR).filter((entry) => entry.endsWith(".json")).sort()) {
    const filePath = path.join(HOSTS_DIR, name);
    let transcript;
    try {
      transcript = JSON.parse(readFileSync(filePath, "utf8"));
    } catch {
      continue;
    }
    if (transcript?.schema !== "moon-warc.host-run/1") continue;
    const accepted = CANDIDATE_HOSTS.some((host) => host.name === transcript.host);
    const workflowCompleted = transcript.workflow_completed === true && validateWorkflow(transcript.calls);
    const pass =
      transcript.pass === true &&
      accepted &&
      transcript.host_kind === "independent_host" &&
      transcript.transport === "stdio" &&
      workflowCompleted &&
      transcript.tools_count === 12 &&
      transcript.counts_toward_g2 === true;
    const run = {
      host: transcript.host,
      host_id: transcript.host_id ?? null,
      version: transcript.version ?? null,
      transport: transcript.transport ?? null,
      workflow: transcript.workflow ?? null,
      workflow_completed: workflowCompleted,
      pass,
      counts_toward_g2: pass,
      credentials_required: transcript.credentials_required === true,
      model_backend: transcript.model_backend ?? null,
      tools_count: transcript.tools_count ?? 0,
      calls: transcript.calls ?? [],
      final_message: transcript.final_message ?? null,
      transcript: path.relative(REPO_ROOT, filePath).split(path.sep).join("/"),
      generated_at: transcript.generated_at ?? null,
      environment: transcript.environment ?? null,
    };
    if (!pass) {
      run.error = transcript.error ?? "workflow not completed";
      if (transcript.finish_reason) run.finish_reason = transcript.finish_reason;
      run.mock_requests = transcript.mock_requests ?? null;
      run.notes = transcript.notes ?? [];
    }
    runs.push(run);
  }
  return runs;
}

function main() {
  const opts = parseArgs(process.argv.slice(2));
  const commit = gitCommit();
  const detected = detectHosts();
  const detectedHosts = detected.filter((host) => host.detected).map((host) => host.name);
  const runnerResults = opts.runHosts ? runHostRunners(detected) : [];
  const hostRuns = loadHostRuns();
  const verifiedRuns = hostRuns.filter((run) => run.pass && run.counts_toward_g2);
  const verifiedHosts = [...new Set(verifiedRuns.map((run) => run.host))];
  const failedRuns = hostRuns.filter((run) => !run.pass);
  const independentHostsVerified = verifiedHosts.length;
  const gateStatus = independentHostsVerified >= 2 ? "passed" : "blocked_external";

  const tmpDir = mkdtempSync(path.join(os.tmpdir(), "moon-warc-hosts-"));
  const raw = runHostScript("host-raw.mjs", path.join(tmpDir, "raw-host-session.json"));
  const sdk = runHostScript("host-sdk.mjs", path.join(tmpDir, "sdk-host-session.json"));
  rmSync(tmpDir, { recursive: true, force: true });

  const notes = [];
  if (independentHostsVerified >= 2) {
    notes.push(
      `${independentHostsVerified} independent MCP hosts (${verifiedHosts.join(", ")}) completed the Archive Audit workflow over stdio against moon-warc-mcp; transcripts are in mcp/acceptance/hosts/.`,
    );
  } else {
    notes.push(
      `Only ${independentHostsVerified} independent MCP host(s) completed a workflow; G2 remains blocked_external until at least 2 hosts complete a workflow.`,
    );
  }
  notes.push(
    "Host runs used the deterministic local LLM API stub mcp/acceptance/hosts/mock-llm.mjs as the model backend because no external LLM account or API key is configured on this device; each host's own MCP client stack loaded its config, spawned the stdio server, discovered tools, and executed the tool calls. No external account was used.",
  );
  for (const run of failedRuns) {
    notes.push(`${run.host} ${run.version ?? ""} failed: ${run.error}`);
    for (const note of run.notes ?? []) {
      if (note.startsWith("Root cause isolated")) notes.push(note);
    }
  }
  notes.push(
    "Raw JSON-RPC 2.0 and official @modelcontextprotocol/sdk client runs complete the Archive Audit workflow (register_archive -> inspect_archive -> validate_archive) against the v0.9 server; they are protocol-level validators only and do not count toward G2.",
  );
  notes.push(
    "To re-run a host with a hosted model instead of the local stub, provide ANTHROPIC_API_KEY (or Claude login) for Claude Code, OPENAI_API_KEY (or codex login) for Codex CLI, and an OpenAI-compatible API key for Continue, then run node mcp/acceptance/hosts/run-host.mjs --host <claude-code|codex-cli|continue|cline>.",
  );

  const report = {
    schema: "moon-warc.hosts/1",
    gate: "G2",
    generated_at: new Date().toISOString(),
    source_commit: commit,
    requirement: {
      independent_hosts_required: 2,
      accepted_hosts: CANDIDATE_HOSTS.map((host) => host.name),
      note: "MCP Inspector, the official SDK client, and raw JSON-RPC clients are validators, not independent hosts (docs/mcp/acceptance-metrics.md §5.2).",
    },
    environment: {
      platform: os.platform(),
      release: os.release(),
      arch: os.arch(),
      hostname: os.hostname(),
      desktop_session: process.env.DISPLAY || process.env.WAYLAND_DISPLAY || null,
    },
    host_detection: detected,
    detected_hosts: detectedHosts,
    host_runs: hostRuns,
    independent_hosts_verified: independentHostsVerified,
    verified_hosts: verifiedHosts,
    gate_status: gateStatus,
    gate_pass: gateStatus === "passed",
    caveats: [
      "Host runs used a deterministic local LLM API stub (mcp/acceptance/hosts/mock-llm.mjs) as the model backend; no external LLM account or API key was used. Each host's own MCP client stack loaded its config, spawned the stdio server, discovered tools, and executed the tool calls. If the release gate requires a hosted model backend, re-run with real credentials (see notes).",
    ],
    local_verifiable: {
      raw_jsonrpc: raw,
      official_sdk_client: sdk,
    },
    notes,
  };
  if (runnerResults.length > 0) report.host_runner_results = runnerResults;
  mkdirSync(path.dirname(opts.out), { recursive: true });
  writeFileSync(opts.out, `${JSON.stringify(report, null, 2)}\n`);
  console.log(`detected hosts: ${detectedHosts.length ? detectedHosts.join(", ") : "none"}`);
  console.log(
    `host runs: ${hostRuns.length ? hostRuns.map((run) => `${run.host} ${run.version ?? ""} ${run.pass ? "PASS" : "FAIL"}`).join("; ") : "none"}`,
  );
  console.log(`raw jsonrpc workflow: ${raw.pass ? "PASS" : "FAIL"}; official sdk client workflow: ${sdk.pass ? "PASS" : "FAIL"}`);
  console.log(`G2 status: ${gateStatus} (${independentHostsVerified} independent hosts verified)`);
  console.log(`wrote ${path.relative(REPO_ROOT, opts.out)}`);
  if (!raw.pass || !sdk.pass) process.exitCode = 1;
}

main();
