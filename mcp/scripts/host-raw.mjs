#!/usr/bin/env node
import { spawn } from "node:child_process";
import { writeFileSync } from "node:fs";
import path from "node:path";
import { REPO_ROOT, SAMPLE_WACZ, SAMPLE_WARC, SERVER_ENTRY, serverEnv } from "../tests/helpers.mjs";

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

const child = spawn(process.execPath, [SERVER_ENTRY], {
  cwd: REPO_ROOT,
  env: serverEnv({ MOON_WARC_MCP_LOG_LEVEL: "info" }),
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
  if (params !== undefined) {
    payload.params = params;
  }
  return new Promise((resolve, reject) => {
    const timer = setTimeout(() => {
      pending.delete(id);
      reject(new Error(`timeout waiting for ${method}`));
    }, 15000);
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
  if (params !== undefined) {
    payload.params = params;
  }
  child.stdin.write(`${JSON.stringify(payload)}\n`);
}

const initResponse = await request("initialize", {
  protocolVersion: "2025-06-18",
  capabilities: {},
  clientInfo: { name: "raw-jsonrpc-host", version: "0.1.0" },
});
notify("notifications/initialized");

const listResponse = await request("tools/list", {});
const calls = [];
for (const archivePath of paths) {
  for (const [tool, toolArgs] of [
    ["inspect_archive", { path: archivePath }],
    ["validate_archive", { path: archivePath }],
  ]) {
    const response = await request("tools/call", { name: tool, arguments: toolArgs });
    calls.push({
      tool,
      arguments: toolArgs,
      isError: response.result?.isError === true,
      result: response.result?.structuredContent ?? null,
    });
  }
}

child.stdin.end();
const exit = await exitPromise;

const allStdoutJsonRpc = stdoutLines.every((line) => {
  try {
    const message = JSON.parse(line);
    return message.jsonrpc === "2.0";
  } catch {
    return false;
  }
});

const session = {
  host: "raw-jsonrpc-stdio-client (no SDK; hand-written JSON-RPC 2.0)",
  client: { name: "raw-jsonrpc-host", version: "0.1.0" },
  server: initResponse.result?.serverInfo ?? null,
  protocol_version: initResponse.result?.protocolVersion ?? null,
  tools: listResponse.result?.tools?.map((tool) => tool.name) ?? [],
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
if (outFile) {
  writeFileSync(path.resolve(outFile), `${json}\n`);
}
process.stdout.write(`${json}\n`);
