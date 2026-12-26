#!/usr/bin/env node
import { spawn } from "node:child_process";
import { writeFileSync } from "node:fs";
import path from "node:path";
import { REPO_ROOT, SAMPLE_WACZ, SERVER_ENTRY, serverEnv } from "../tests/helpers.mjs";

const args = process.argv.slice(2);
let outFile = null;
for (let i = 0; i < args.length; i += 1) {
  if (args[i] === "--out") {
    outFile = args[i + 1];
    i += 1;
  }
}

function createHost() {
  const child = spawn(process.execPath, [SERVER_ENTRY], {
    cwd: REPO_ROOT,
    env: serverEnv({ MOON_WARC_MCP_LOG_LEVEL: "info" }),
    stdio: ["pipe", "pipe", "pipe"],
  });
  let buffer = "";
  const stdoutLines = [];
  const stderrChunks = [];
  const pending = new Map();
  let exited = null;
  const exitPromise = new Promise((resolve) => {
    child.on("close", (code, signal) => {
      exited = { code, signal };
      resolve(exited);
    });
  });
  child.stdout.on("data", (chunk) => {
    buffer += chunk.toString("utf8");
    let index = buffer.indexOf("\n");
    while (index >= 0) {
      const line = buffer.slice(0, index);
      buffer = buffer.slice(index + 1);
      if (line.trim() !== "") {
        stdoutLines.push(line);
        try {
          const message = JSON.parse(line);
          if (message.id !== undefined && pending.has(message.id)) {
            const entry = pending.get(message.id);
            pending.delete(message.id);
            entry(message);
          }
        } catch {
          // Recorded in stdoutLines; purity check will flag it.
        }
      }
      index = buffer.indexOf("\n");
    }
  });
  child.stderr.on("data", (chunk) => stderrChunks.push(chunk));
  let nextId = 1;
  const request = (method, params) =>
    new Promise((resolve, reject) => {
      const id = nextId;
      nextId += 1;
      const timer = setTimeout(() => reject(new Error(`timeout waiting for ${method}`)), 10000);
      pending.set(id, (message) => {
        clearTimeout(timer);
        resolve(message);
      });
      child.stdin.write(`${JSON.stringify({ jsonrpc: "2.0", id, method, params })}\n`);
    });
  const notify = (method, params) => {
    child.stdin.write(`${JSON.stringify({ jsonrpc: "2.0", method, params })}\n`);
  };
  return {
    child,
    stdoutLines,
    stderr: () => Buffer.concat(stderrChunks).toString("utf8"),
    exitPromise,
    get exited() {
      return exited;
    },
    request,
    notify,
    closeStdin: () => child.stdin.end(),
    waitExit: (timeoutMs = 5000) =>
      Promise.race([
        exitPromise,
        new Promise((_, reject) => setTimeout(() => reject(new Error("timeout waiting for exit")), timeoutMs)),
      ]),
  };
}

async function initialize(host) {
  const response = await host.request("initialize", {
    protocolVersion: "2025-06-18",
    capabilities: {},
    clientInfo: { name: "exit-probe-host", version: "0.1.0" },
  });
  host.notify("notifications/initialized", {});
  return response;
}

const failures = [];
const results = [];

{
  const host = createHost();
  try {
    await initialize(host);
    const list = await host.request("tools/list", {});
    const toolNames = (list.result?.tools ?? []).map((tool) => tool.name).sort();
    const register = await host.request("tools/call", {
      name: "register_archive",
      arguments: { source: { kind: "path", path: SAMPLE_WACZ } },
    });
    const archiveId = register.result?.structuredContent?.result?.archive_id ?? null;
    const call = await host.request("tools/call", {
      name: "inspect_archive",
      arguments: { archive_id: archiveId },
    });
    const aliveBeforeClose = host.exited === null;
    host.closeStdin();
    const exit = await host.waitExit();
    const stdoutAllJsonRpc = host.stdoutLines.every((line) => {
      try {
        return JSON.parse(line).jsonrpc === "2.0";
      } catch {
        return false;
      }
    });
    const row = {
      scenario: "client closes stdin after register_archive + inspect_archive",
      alive_before_close: aliveBeforeClose,
      exit_code: exit.code,
      exit_signal: exit.signal,
      stdout_lines: host.stdoutLines.length,
      stdout_all_jsonrpc: stdoutAllJsonRpc,
      stdout_contains_log_prefix: host.stdoutLines.some((line) => line.includes("[moon-warc-mcp]")),
      stderr_has_startup_log: host.stderr().includes("[moon-warc-mcp] INFO server started"),
      stderr_has_shutdown_log: host.stderr().includes('shutting down reason="stdin end" code=0'),
      tool_count: toolNames.length,
      register_ok: register.result?.structuredContent?.ok === true,
      tool_status: call.result?.structuredContent?.status ?? null,
    };
    results.push(row);
    if (row.exit_code !== 0 || row.exit_signal !== null) {
      failures.push({ scenario: row.scenario, mismatch: `exit ${row.exit_code}/${row.exit_signal}` });
    }
    if (!row.alive_before_close) failures.push({ scenario: row.scenario, mismatch: "server exited before stdin close" });
    if (!row.stdout_all_jsonrpc || row.stdout_contains_log_prefix) {
      failures.push({ scenario: row.scenario, mismatch: "stdout is not protocol-only JSON-RPC" });
    }
    if (!row.stderr_has_startup_log || !row.stderr_has_shutdown_log) {
      failures.push({ scenario: row.scenario, mismatch: "missing startup/shutdown log lines" });
    }
    if (row.tool_count !== 12) failures.push({ scenario: row.scenario, mismatch: `expected 12 tools, got ${row.tool_count}` });
    if (!row.register_ok) failures.push({ scenario: row.scenario, mismatch: "register_archive failed" });
    if (row.tool_status !== "completed") failures.push({ scenario: row.scenario, mismatch: `inspect status ${row.tool_status}` });
  } finally {
    host.child.kill("SIGKILL");
  }
}

for (const signal of ["SIGTERM", "SIGINT"]) {
  const host = createHost();
  try {
    await initialize(host);
    host.child.kill(signal);
    const exit = await host.waitExit();
    const row = {
      scenario: `client sends ${signal}`,
      exit_code: exit.code,
      exit_signal: exit.signal,
      stderr_has_shutdown_log: host.stderr().includes(`shutting down reason=${signal} code=0`),
    };
    results.push(row);
    if (row.exit_code !== 0 || row.exit_signal !== null) {
      failures.push({ scenario: row.scenario, mismatch: `exit ${row.exit_code}/${row.exit_signal}` });
    }
    if (!row.stderr_has_shutdown_log) {
      failures.push({ scenario: row.scenario, mismatch: "missing shutdown log" });
    }
  } finally {
    host.child.kill("SIGKILL");
  }
}

const output = {
  generated_at: new Date().toISOString(),
  host: "raw-jsonrpc-stdio-client",
  scenarios: results,
  failures,
  ok: failures.length === 0,
};
const json = JSON.stringify(output, null, 2);
if (outFile) {
  writeFileSync(path.resolve(outFile), `${json}\n`);
}
process.stdout.write(`${json}\n`);
if (failures.length > 0) {
  process.exitCode = 1;
}
