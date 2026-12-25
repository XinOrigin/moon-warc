#!/usr/bin/env node
import { spawn } from "node:child_process";
import { existsSync, mkdtempSync, rmSync, writeFileSync } from "node:fs";
import os from "node:os";
import path from "node:path";
import { REPO_ROOT, SAMPLE_WACZ, SAMPLE_WARC, SERVER_ENTRY, nodeServerArgs, serverEnv } from "../tests/helpers.mjs";

const args = process.argv.slice(2);
let outFile = null;
const paths = [];
for (let i = 0; i < args.length; i += 1) {
  if (args[i] === "--out") {
    outFile = args[i + 1];
    i += 1;
  } else {
    paths.push(args[i]);
  }
}
if (paths.length === 0) {
  paths.push(SAMPLE_WACZ, SAMPLE_WARC);
}

function resolveBin() {
  for (const parts of [
    ["_build", "native", "release", "build", "cmd", "moon-warc", "moon-warc.exe"],
    ["_build", "native", "release", "build", "cmd", "moon-warc", "moon-warc"],
  ]) {
    const candidate = path.join(REPO_ROOT, ...parts);
    if (existsSync(candidate)) return candidate;
  }
  return null;
}

const tempHome = mkdtempSync(path.join(os.tmpdir(), "moon-warc-raw-host-"));
const bin = resolveBin();
const child = spawn(process.execPath, nodeServerArgs(), {
  cwd: REPO_ROOT,
  env: serverEnv({
    MOON_WARC_HOME: tempHome,
    MOON_WARC_MCP_LOG_LEVEL: "error",
    ...(bin ? { MOON_WARC_BIN: bin } : {}),
  }),
  stdio: ["pipe", "pipe", "pipe"],
});

let stdoutBuffer = "";
const stdoutLines = [];
const stderrChunks = [];
const pending = new Map();
let exitInfo = null;
const exitPromise = new Promise((resolve) => {
  child.on("close", (code, signal) => {
    exitInfo = { code, signal };
    resolve(exitInfo);
  });
});

child.stdout.on("data", (chunk) => {
  stdoutBuffer += chunk.toString("utf8");
  let index = stdoutBuffer.indexOf("\n");
  while (index >= 0) {
    const line = stdoutBuffer.slice(0, index);
    stdoutBuffer = stdoutBuffer.slice(index + 1);
    if (line.trim() !== "") {
      stdoutLines.push(line);
      let message = null;
      try {
        message = JSON.parse(line);
      } catch {
        message = null;
      }
      if (message && message.id !== undefined && pending.has(message.id)) {
        const entry = pending.get(message.id);
        pending.delete(message.id);
        entry.resolve(message);
      }
    }
    index = stdoutBuffer.indexOf("\n");
  }
});
child.stderr.on("data", (chunk) => stderrChunks.push(chunk));

let nextId = 1;
function request(method, params) {
  const id = nextId;
  nextId += 1;
  const payload = { jsonrpc: "2.0", id, method };
  if (params !== undefined) payload.params = params;
  return new Promise((resolve, reject) => {
    const timer = setTimeout(() => {
      pending.delete(id);
      reject(new Error(`timeout waiting for ${method}`));
    }, 30000);
    pending.set(id, {
      resolve: (message) => {
        clearTimeout(timer);
        resolve(message);
      },
    });
    child.stdin.write(`${JSON.stringify(payload)}\n`);
  });
}
function notify(method, params) {
  const payload = { jsonrpc: "2.0", method };
  if (params !== undefined) payload.params = params;
  child.stdin.write(`${JSON.stringify(payload)}\n`);
}

const initResponse = await request("initialize", {
  protocolVersion: "2025-11-25",
  capabilities: {},
  clientInfo: { name: "raw-jsonrpc-host", version: "0.9.0" },
});
notify("notifications/initialized");

const listResponse = await request("tools/list", {});
const calls = [];
for (const archivePath of paths) {
  const register = await request("tools/call", {
    name: "register_archive",
    arguments: { source: { kind: "path", path: archivePath } },
  });
  const archiveId = register.result?.structuredContent?.result?.archive_id ?? null;
  calls.push({
    tool: "register_archive",
    arguments: { source: { kind: "path", path: archivePath } },
    isError: register.result?.isError === true,
    archive_id: archiveId,
  });
  if (!archiveId) continue;
  for (const [tool, toolArgs] of [
    ["inspect_archive", { archive_id: archiveId }],
    ["validate_archive", { archive_id: archiveId, mode: "strict" }],
  ]) {
    const response = await request("tools/call", { name: tool, arguments: toolArgs });
    const envelope = response.result?.structuredContent ?? null;
    calls.push({
      tool,
      arguments: toolArgs,
      isError: response.result?.isError === true,
      ok: envelope?.ok === true,
      status: envelope?.status ?? null,
      result_summary:
        tool === "inspect_archive"
          ? { format: envelope?.result?.format ?? null, records: envelope?.result?.records ?? null }
          : { valid: envelope?.result?.valid ?? null, error_count: envelope?.result?.error_count ?? null },
    });
  }
}

child.stdin.end();
const exit = await exitPromise;
rmSync(tempHome, { recursive: true, force: true });

const allStdoutJsonRpc = stdoutLines.every((line) => {
  try {
    const message = JSON.parse(line);
    return message.jsonrpc === "2.0";
  } catch {
    return false;
  }
});
const workflowCompleted =
  calls.length > 0 &&
  calls.every((call) => call.isError === false && (call.tool === "register_archive" ? Boolean(call.archive_id) : call.ok === true));

const session = {
  host: "raw-jsonrpc-stdio-client (no SDK; hand-written JSON-RPC 2.0)",
  host_kind: "validator",
  counts_toward_g2: false,
  client: { name: "raw-jsonrpc-host", version: "0.9.0" },
  server: initResponse.result?.serverInfo ?? null,
  protocol_version: initResponse.result?.protocolVersion ?? null,
  tools: listResponse.result?.tools?.map((tool) => tool.name) ?? [],
  workflow: "Archive Audit (register_archive -> inspect_archive -> validate_archive)",
  workflow_completed: workflowCompleted,
  calls,
  stdout_lines: stdoutLines.length,
  stdout_all_jsonrpc: allStdoutJsonRpc,
  stderr_log_lines: Buffer.concat(stderrChunks)
    .toString("utf8")
    .split("\n")
    .filter((line) => line.trim().length > 0).length,
  server_exit: exit,
};

const json = JSON.stringify(session, null, 2);
if (outFile) writeFileSync(path.resolve(outFile), `${json}\n`);
process.stdout.write(`${json}\n`);
