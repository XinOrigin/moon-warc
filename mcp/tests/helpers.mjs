import { Client } from "@modelcontextprotocol/sdk/client/index.js";
import { StdioClientTransport } from "@modelcontextprotocol/sdk/client/stdio.js";
import { spawn } from "node:child_process";
import { createHash } from "node:crypto";
import { mkdtempSync, readFileSync, rmSync } from "node:fs";
import os from "node:os";
import path from "node:path";
import { fileURLToPath } from "node:url";

export const MCP_DIR = path.resolve(path.dirname(fileURLToPath(import.meta.url)), "..");
export const REPO_ROOT = path.resolve(MCP_DIR, "..");
export const SERVER_ENTRY = path.join(MCP_DIR, "dist", "index.js");
export const SAMPLE_WACZ = path.join(REPO_ROOT, "docs", "sample-timemachine.wacz");
export const SAMPLE_WARC = path.join(REPO_ROOT, "docs", "sample-cli.warc");
export const SAMPLE_WARC_GZ = path.join(REPO_ROOT, "docs", "sample-cli.warc.gz");

export function serverEnv(overrides = {}) {
  const env = { ...process.env, MOON_WARC_MCP_LOG_LEVEL: "error", ...overrides };
  for (const [key, value] of Object.entries(env)) {
    if (value === undefined) {
      delete env[key];
    }
  }
  return env;
}

export async function connectSdkHost(options = {}) {
  const {
    env = {},
    cwd = REPO_ROOT,
    clientInfo = { name: "moon-warc-test-host", version: "0.1.0" },
    command = process.execPath,
    args = [SERVER_ENTRY],
  } = options;
  const stderrChunks = [];
  const transport = new StdioClientTransport({
    command,
    args,
    cwd,
    env: serverEnv(env),
    stderr: "pipe",
  });
  transport.stderr?.on("data", (chunk) => stderrChunks.push(chunk));
  const client = new Client(clientInfo);
  await client.connect(transport);
  return {
    client,
    transport,
    stderr: () => Buffer.concat(stderrChunks).toString("utf8"),
    async call(name, args) {
      return client.callTool({ name, arguments: args });
    },
    async close() {
      await client.close();
    },
  };
}

export function sha256File(filePath) {
  const hash = createHash("sha256");
  hash.update(readFileSync(filePath));
  return hash.digest("hex");
}

export function makeTempDir(prefix = "moon-warc-mcp-test-") {
  const dir = mkdtempSync(path.join(os.tmpdir(), prefix));
  return {
    dir,
    cleanup() {
      rmSync(dir, { recursive: true, force: true });
    },
  };
}

export function runProcess(command, args, options = {}) {
  return new Promise((resolve) => {
    const child = spawn(command, args, {
      cwd: options.cwd,
      env: options.env ?? process.env,
      stdio: ["pipe", "pipe", "pipe"],
    });
    const stdout = [];
    const stderr = [];
    child.stdout.on("data", (chunk) => stdout.push(chunk));
    child.stderr.on("data", (chunk) => stderr.push(chunk));
    child.on("close", (code, signal) => {
      resolve({
        code,
        signal,
        stdout: Buffer.concat(stdout).toString("utf8"),
        stderr: Buffer.concat(stderr).toString("utf8"),
      });
    });
    if (options.stdin !== undefined) {
      child.stdin.write(options.stdin);
    }
    child.stdin.end();
  });
}
