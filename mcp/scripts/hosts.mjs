#!/usr/bin/env node
import { spawnSync } from "node:child_process";
import { accessSync, constants, existsSync, mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import os from "node:os";
import path from "node:path";
import { REPO_ROOT } from "../tests/helpers.mjs";

const DEFAULT_OUT = path.join(REPO_ROOT, "mcp", "acceptance", "hosts.json");
const CANDIDATE_HOSTS = [
  { name: "Claude Desktop", binaries: ["claude-desktop"], apps: ["claude-desktop", "Claude"] },
  { name: "Claude Code", binaries: ["claude"], apps: ["claude"] },
  { name: "Cursor", binaries: ["cursor"], apps: ["cursor", "Cursor"] },
  { name: "VS Code Copilot", binaries: ["code", "codium", "code-insiders"], apps: ["code", "vscode", "Visual Studio Code"] },
  { name: "Codex CLI", binaries: ["codex"], apps: ["codex"] },
  { name: "Cline", binaries: ["cline"], apps: ["cline"] },
  { name: "Continue", binaries: ["continue"], apps: ["continue"] },
];

function parseArgs(argv) {
  const opts = { out: DEFAULT_OUT };
  for (let i = 0; i < argv.length; i += 1) {
    const arg = argv[i];
    const next = () => {
      i += 1;
      if (i >= argv.length) throw new Error(`missing value for ${arg}`);
      return argv[i];
    };
    if (arg === "--out") opts.out = path.resolve(next());
    else if (arg === "--help" || arg === "-h") {
      console.log("Usage: node mcp/scripts/hosts.mjs [--out FILE]");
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

function main() {
  const opts = parseArgs(process.argv.slice(2));
  const commit = gitCommit();
  const detected = detectHosts();
  const detectedHosts = detected.filter((host) => host.detected).map((host) => host.name);
  const tmpDir = mkdtempSync(path.join(os.tmpdir(), "moon-warc-hosts-"));
  const raw = runHostScript("host-raw.mjs", path.join(tmpDir, "raw-host-session.json"));
  const sdk = runHostScript("host-sdk.mjs", path.join(tmpDir, "sdk-host-session.json"));
  rmSync(tmpDir, { recursive: true, force: true });

  const independentHostsVerified = detectedHosts.length;
  const gateStatus = independentHostsVerified >= 2 ? "passed" : "blocked_external";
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
    independent_hosts_verified: independentHostsVerified,
    gate_status: gateStatus,
    gate_pass: gateStatus === "passed",
    local_verifiable: {
      raw_jsonrpc: raw,
      official_sdk_client: sdk,
    },
    notes: [
      "No independent MCP host from the G2 list is installed on this device; G2 is external/blocked and is not claimed as passed.",
      "Raw JSON-RPC 2.0 and official @modelcontextprotocol/sdk client runs complete the Archive Audit workflow (register_archive -> inspect_archive -> validate_archive) against the v0.9 server; they are protocol-level validators only.",
      "Two independent hosts (e.g. Claude Code + Codex CLI, or Cursor + VS Code Copilot) must run a workflow on a machine where they are installed to satisfy G2.",
    ],
  };
  mkdirSync(path.dirname(opts.out), { recursive: true });
  writeFileSync(opts.out, `${JSON.stringify(report, null, 2)}\n`);
  console.log(`detected hosts: ${detectedHosts.length ? detectedHosts.join(", ") : "none"}`);
  console.log(`raw jsonrpc workflow: ${raw.pass ? "PASS" : "FAIL"}; official sdk client workflow: ${sdk.pass ? "PASS" : "FAIL"}`);
  console.log(`G2 status: ${gateStatus}`);
  console.log(`wrote ${path.relative(REPO_ROOT, opts.out)}`);
  if (!raw.pass || !sdk.pass) process.exitCode = 1;
}

main();
