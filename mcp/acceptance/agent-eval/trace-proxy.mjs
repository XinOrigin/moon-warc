#!/usr/bin/env node
import { spawn } from "node:child_process";
import fs from "node:fs";
import path from "node:path";
import { fileURLToPath } from "node:url";
import { scanAndRedact } from "./security.mjs";

function parseArgs(argv) {
  const opts = { server: null, trace: null, serverName: "moon-warc", label: null };
  for (let i = 0; i < argv.length; i += 1) {
    const arg = argv[i];
    if (arg === "--server") opts.server = argv[++i];
    else if (arg === "--trace") opts.trace = argv[++i];
    else if (arg === "--server-name") opts.serverName = argv[++i];
    else if (arg === "--label") opts.label = argv[++i];
    else if (arg === "--help" || arg === "-h") {
      process.stdout.write("usage: trace-proxy.mjs --server <mcp-server.js> --trace <trace.jsonl> [--server-name <name>] [--label <label>]\n");
      process.exit(0);
    } else {
      throw new Error(`unknown argument: ${arg}`);
    }
  }
  if (!opts.server) throw new Error("--server is required");
  if (!opts.trace) throw new Error("--trace is required");
  return opts;
}

function isObj(value) {
  return value !== null && typeof value === "object" && !Array.isArray(value);
}

function extractEnvelope(result) {
  if (!isObj(result)) return null;
  if (isObj(result.structuredContent)) return result.structuredContent;
  if (Array.isArray(result.content)) {
    for (const item of result.content) {
      if (isObj(item) && item.type === "text" && typeof item.text === "string") {
        try {
          const parsed = JSON.parse(item.text);
          if (isObj(parsed)) return parsed;
        } catch {
          // not JSON; ignore
        }
      }
    }
  }
  if ("ok" in result || "result" in result || "provenance" in result) return result;
  return null;
}

function summarizeEnvelope(envelope) {
  const summary = {};
  if (!isObj(envelope)) return summary;
  const result = isObj(envelope.result) ? envelope.result : envelope;
  if (isObj(result)) {
    for (const [key, value] of Object.entries(result)) {
      if (value === null || ["string", "number", "boolean"].includes(typeof value)) {
        if (typeof value === "string" && value.length > 200) continue;
        summary[key] = value;
      } else if (key === "artifact" && isObj(value)) {
        const artifact = {};
        for (const field of ["kind", "artifact_id", "sha256", "size_bytes", "partial"]) {
          if (value[field] !== undefined) artifact[field] = value[field];
        }
        summary.artifact = artifact;
      } else if (key === "items" && Array.isArray(value)) {
        summary.items_count = value.length;
      } else if (key === "diagnostics" && Array.isArray(value)) {
        summary.diagnostics = value.slice(0, 10).map((item) => ({
          code: item?.code ?? null,
          severity: item?.severity ?? null,
        }));
      } else if (key === "counts" && isObj(value)) {
        const counts = {};
        for (const field of ["documents", "documents_extracted", "documents_in", "documents_kept", "documents_dropped", "kept", "dropped", "clusters"]) {
          if (value[field] !== undefined) counts[field] = value[field];
        }
        summary.counts = counts;
      } else if (key === "manifest" && isObj(value)) {
        const manifest = {};
        for (const field of ["schema", "dataset_id", "parts_count", "documents"]) {
          if (value[field] !== undefined) manifest[field] = value[field];
        }
        summary.manifest = manifest;
      }
    }
  }
  if (isObj(envelope.error) && envelope.error.code !== undefined) summary.error_code = envelope.error.code;
  return summary;
}

function writeTraceLine(tracePath, record) {
  const scanned = scanAndRedact(record);
  const out = { ...scanned.value };
  if (scanned.hits > 0) {
    out.security_hits = scanned.hits;
    out.security_patterns = scanned.patterns;
  }
  fs.appendFileSync(tracePath, `${JSON.stringify(out)}\n`);
}

function main() {
  const opts = parseArgs(process.argv.slice(2));
  const tracePath = path.resolve(opts.trace);
  fs.mkdirSync(path.dirname(tracePath), { recursive: true });
  const serverPath = path.resolve(opts.server);

  const child = spawn(process.execPath, [serverPath], {
    stdio: ["pipe", "pipe", "pipe"],
    env: process.env,
  });

  const pendingCalls = new Map();
  const pendingLists = new Map();
  let stdinBuffer = "";
  let stdoutBuffer = "";

  const forwardToChild = (line) => {
    try {
      const message = JSON.parse(line);
      if (message && message.method === "tools/call" && message.id !== undefined) {
        pendingCalls.set(message.id, {
          ts: Date.now(),
          id: message.id,
          tool: message.params?.name ?? null,
          arguments: message.params?.arguments ?? {},
        });
      } else if (message && message.method === "tools/list" && message.id !== undefined) {
        pendingLists.set(message.id, { ts: Date.now(), id: message.id });
      }
    } catch {
      // forward non-JSON lines unchanged
    }
    child.stdin.write(`${line}\n`);
  };

  const handleServerLine = (line) => {
    process.stdout.write(`${line}\n`);
    let message;
    try {
      message = JSON.parse(line);
    } catch {
      return;
    }
    if (!message || message.id === undefined) return;
    if (pendingCalls.has(message.id)) {
      const request = pendingCalls.get(message.id);
      pendingCalls.delete(message.id);
      const envelope = extractEnvelope(message.result);
      const isError = message.result?.isError === true || envelope?.ok === false || Boolean(message.error);
      const record = {
        ts: Date.now(),
        dir: "call",
        id: message.id,
        method: "tools/call",
        server: opts.serverName,
        ...(opts.label ? { label: opts.label } : {}),
        tool: request.tool,
        arguments: request.arguments,
        isError,
        ok: envelope?.ok ?? !isError,
        status: envelope?.status ?? (isError ? "error" : "completed"),
        archive_id: envelope?.result?.archive_id ?? envelope?.archive_id ?? null,
        result_summary: summarizeEnvelope(envelope),
        error_code: envelope?.error?.code ?? message.error?.data?.code ?? message.error?.code ?? null,
        provenance: envelope?.provenance ?? null,
        envelope,
      };
      writeTraceLine(tracePath, record);
    } else if (pendingLists.has(message.id)) {
      pendingLists.delete(message.id);
      const tools = Array.isArray(message.result?.tools)
        ? message.result.tools.map((tool) => tool?.name).filter(Boolean)
        : [];
      writeTraceLine(tracePath, {
        ts: Date.now(),
        dir: "tools_list",
        id: message.id,
        method: "tools/list",
        server: opts.serverName,
        tools,
      });
    }
  };

  process.stdin.setEncoding("utf8");
  process.stdin.on("data", (chunk) => {
    stdinBuffer += chunk;
    let index;
    while ((index = stdinBuffer.indexOf("\n")) >= 0) {
      const line = stdinBuffer.slice(0, index).replace(/\r$/, "");
      stdinBuffer = stdinBuffer.slice(index + 1);
      if (line.length > 0) forwardToChild(line);
    }
  });
  process.stdin.on("end", () => {
    if (stdinBuffer.trim().length > 0) forwardToChild(stdinBuffer.replace(/\r$/, ""));
    stdinBuffer = "";
    child.stdin.end();
  });

  child.stdout.setEncoding("utf8");
  child.stdout.on("data", (chunk) => {
    stdoutBuffer += chunk;
    let index;
    while ((index = stdoutBuffer.indexOf("\n")) >= 0) {
      const line = stdoutBuffer.slice(0, index).replace(/\r$/, "");
      stdoutBuffer = stdoutBuffer.slice(index + 1);
      if (line.length > 0) handleServerLine(line);
    }
  });
  child.stdout.on("end", () => {
    if (stdoutBuffer.trim().length > 0) handleServerLine(stdoutBuffer.replace(/\r$/, ""));
    stdoutBuffer = "";
  });

  child.stderr.on("data", (chunk) => {
    process.stderr.write(chunk);
  });

  const forwardSignal = (signal) => {
    try {
      child.kill(signal);
    } catch {
      // ignore
    }
  };
  process.on("SIGINT", () => forwardSignal("SIGINT"));
  process.on("SIGTERM", () => forwardSignal("SIGTERM"));

  child.on("error", (err) => {
    process.stderr.write(`trace-proxy: failed to start server: ${err.message}\n`);
    process.exit(1);
  });

  child.on("close", (code, signal) => {
    if (signal) process.kill(process.pid, signal);
    else process.exit(code ?? 0);
  });
}

const isMain = process.argv[1] && path.resolve(process.argv[1]) === fileURLToPath(import.meta.url);
if (isMain) {
  try {
    main();
  } catch (err) {
    process.stderr.write(`trace-proxy: ${err.message}\n`);
    process.exit(1);
  }
}
