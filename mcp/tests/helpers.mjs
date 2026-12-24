import { Client } from "@modelcontextprotocol/sdk/client/index.js";
import { StdioClientTransport } from "@modelcontextprotocol/sdk/client/stdio.js";
import { spawn, spawnSync } from "node:child_process";
import { createHash } from "node:crypto";
import { mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import os from "node:os";
import path from "node:path";
import { fileURLToPath } from "node:url";

export const MCP_DIR = path.resolve(path.dirname(fileURLToPath(import.meta.url)), "..");
export const REPO_ROOT = path.resolve(MCP_DIR, "..");
export const SERVER_ENTRY = path.join(MCP_DIR, "dist", "index.js");
export const SAMPLE_WACZ = path.join(REPO_ROOT, "docs", "sample-timemachine.wacz");
export const SAMPLE_WARC = path.join(REPO_ROOT, "docs", "sample-cli.warc");
export const SAMPLE_WARC_GZ = path.join(REPO_ROOT, "docs", "sample-cli.warc.gz");

const SQLITE_FLAG = "--experimental-sqlite";
let sqliteFlagNeeded;

export function needsSqliteFlag() {
  if (sqliteFlagNeeded === undefined) {
    const probe = spawnSync(process.execPath, ["-e", "require('node:sqlite')"], { stdio: "ignore" });
    sqliteFlagNeeded = probe.status !== 0;
  }
  return sqliteFlagNeeded;
}

export function nodeServerArgs(entry = SERVER_ENTRY) {
  return needsSqliteFlag() ? [SQLITE_FLAG, entry] : [entry];
}

export function serverEnv(overrides = {}) {
  const env = {
    ...process.env,
    MOON_WARC_MCP_LOG_LEVEL: "error",
    MOON_WARC_ROOTS: `${REPO_ROOT}${path.delimiter}${os.tmpdir()}`,
    ...overrides,
  };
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
    args = nodeServerArgs(),
  } = options;
  let tempHome = null;
  let home = env.MOON_WARC_HOME;
  if (!home) {
    tempHome = makeTempDir("moon-warc-home-");
    home = tempHome.dir;
  }
  const stderrChunks = [];
  const transport = new StdioClientTransport({
    command,
    args,
    cwd,
    env: serverEnv({ ...env, MOON_WARC_HOME: home }),
    stderr: "pipe",
  });
  transport.stderr?.on("data", (chunk) => stderrChunks.push(chunk));
  const client = new Client(clientInfo);
  await client.connect(transport);
  return {
    client,
    transport,
    home,
    stderr: () => Buffer.concat(stderrChunks).toString("utf8"),
    async call(name, args) {
      return client.callTool({ name, arguments: args });
    },
    async close() {
      await client.close();
      tempHome?.cleanup();
    },
  };
}

export async function registerArchive(host, filePath, extra = {}) {
  const res = await host.call("register_archive", {
    source: { kind: "path", path: filePath },
    ...extra,
  });
  if (res.isError) {
    throw new Error(`register_archive failed: ${res.content?.[0]?.text ?? JSON.stringify(res)}`);
  }
  return res.structuredContent.result;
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

export function buildWarc(records) {
  const chunks = [];
  let index = 0;
  for (const record of records) {
    index += 1;
    const type = record.type ?? "response";
    const id = record.id ?? `<urn:uuid:00000000-0000-4000-8000-${String(index).padStart(12, "0")}>`;
    const date = record.date ?? "2026-01-01T00:00:00Z";
    const headers = [
      "WARC/1.1",
      `WARC-Type: ${type}`,
      `WARC-Record-ID: ${id}`,
      `WARC-Date: ${date}`,
    ];
    if (record.url) {
      headers.push(`WARC-Target-URI: ${record.url}`);
    }
    let payload;
    if (type === "response") {
      const status = record.status ?? 200;
      const httpHeaders = {
        "Content-Type": record.contentType ?? "text/html; charset=utf-8",
        ...(record.headers ?? {}),
      };
      const body = Buffer.isBuffer(record.body) ? record.body : Buffer.from(record.body ?? "", "utf8");
      const headerLines = [`HTTP/1.1 ${status} OK`];
      for (const [key, value] of Object.entries(httpHeaders)) {
        headerLines.push(`${key}: ${value}`);
      }
      payload = Buffer.concat([
        Buffer.from(`${headerLines.join("\r\n")}\r\n\r\n`, "latin1"),
        body,
      ]);
      headers.push("Content-Type: application/http; msgtype=response");
    } else if (type === "resource") {
      payload = Buffer.isBuffer(record.body) ? record.body : Buffer.from(record.body ?? "", "utf8");
      headers.push(`Content-Type: ${record.contentType ?? "application/octet-stream"}`);
    } else {
      payload = Buffer.isBuffer(record.body) ? record.body : Buffer.from(record.body ?? "", "utf8");
      headers.push(`Content-Type: ${record.contentType ?? "application/warc-fields"}`);
    }
    headers.push(`Content-Length: ${payload.length}`);
    chunks.push(Buffer.from(`${headers.join("\r\n")}\r\n\r\n`, "utf8"), payload, Buffer.from("\r\n\r\n", "latin1"));
  }
  return Buffer.concat(chunks);
}

export function writeWarc(filePath, records) {
  writeFileSync(filePath, buildWarc(records));
  return filePath;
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
