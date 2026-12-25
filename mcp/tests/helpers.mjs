import { Client } from "@modelcontextprotocol/sdk/client/index.js";
import { StdioClientTransport } from "@modelcontextprotocol/sdk/client/stdio.js";
import { spawn, spawnSync } from "node:child_process";
import { createHash, randomBytes } from "node:crypto";
import { createReadStream, mkdtempSync, readFileSync, rmSync, statSync, writeFileSync } from "node:fs";
import http from "node:http";
import https from "node:https";
import net from "node:net";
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


export function runTokenCli(home, args) {
  const result = spawnSync(process.execPath, [...nodeServerArgs(), "token", ...args], {
    cwd: REPO_ROOT,
    env: serverEnv({ MOON_WARC_HOME: home }),
    encoding: "utf8",
    timeout: 15000,
  });
  if (result.status !== 0) {
    throw new Error(`token CLI failed (${result.status}): ${result.stderr || result.stdout}`);
  }
  return JSON.parse(result.stdout);
}

export function createToken(home, { tenantId = "local", agentId = "local", scopes = "read,write,run,cancel", expiresAt, ttlSeconds } = {}) {
  const args = ["create", "--tenant-id", tenantId, "--agent-id", agentId, "--scopes", scopes];
  if (expiresAt !== undefined) args.push("--expires-at", expiresAt);
  if (ttlSeconds !== undefined) args.push("--ttl-seconds", String(ttlSeconds));
  return runTokenCli(home, args);
}

export function revokeToken(home, tokenId) {
  return runTokenCli(home, ["revoke", "--token-id", tokenId]);
}

export function listTokens(home, tenantId) {
  const args = ["list"];
  if (tenantId !== undefined) args.push("--tenant-id", tenantId);
  return runTokenCli(home, args);
}

export async function findFreePort() {
  return await new Promise((resolve, reject) => {
    const probe = net.createServer();
    probe.once("error", reject);
    probe.listen(0, "127.0.0.1", () => {
      const port = probe.address().port;
      probe.close(() => resolve(port));
    });
  });
}

function isInsideRoot(filePath, root) {
  const relative = path.relative(root, filePath);
  return relative === "" || (!relative.startsWith("..") && !path.isAbsolute(relative));
}

export async function startHttpsFixtureServer(roots) {
  const tmpDir = mkdtempSync(path.join(os.tmpdir(), "moon-warc-test-tls-"));
  const keyPath = path.join(tmpDir, "key.pem");
  const certPath = path.join(tmpDir, "cert.pem");
  const generated = spawnSync(
    "openssl",
    [
      "req",
      "-x509",
      "-newkey",
      "rsa:2048",
      "-nodes",
      "-keyout",
      keyPath,
      "-out",
      certPath,
      "-days",
      "2",
      "-subj",
      "/CN=127.0.0.1",
      "-addext",
      "subjectAltName=IP:127.0.0.1,DNS:localhost",
      "-addext",
      "basicConstraints=critical,CA:TRUE",
    ],
    { encoding: "utf8" },
  );
  if (generated.status !== 0) {
    rmSync(tmpDir, { recursive: true, force: true });
    throw new Error(`openssl failed: ${generated.stderr || generated.stdout}`);
  }
  const resolvedRoots = roots.map((root) => path.resolve(root));
  const server = https.createServer(
    { key: readFileSync(keyPath), cert: readFileSync(certPath) },
    (req, res) => {
      try {
        const url = new URL(req.url ?? "/", "https://127.0.0.1");
        if (req.method !== "GET" || !url.pathname.startsWith("/f/")) {
          res.writeHead(404);
          res.end();
          return;
        }
        const match = /^\/f\/(\d+)\/(.+)$/.exec(url.pathname);
        if (!match) {
          res.writeHead(404);
          res.end();
          return;
        }
        const root = resolvedRoots[Number(match[1])];
        if (!root) {
          res.writeHead(404);
          res.end();
          return;
        }
        const resolved = path.resolve(root, decodeURIComponent(match[2]));
        if (!isInsideRoot(resolved, root)) {
          res.writeHead(403);
          res.end();
          return;
        }
        const info = statSync(resolved);
        if (!info.isFile()) {
          res.writeHead(404);
          res.end();
          return;
        }
        res.writeHead(200, { "Content-Type": "application/octet-stream", "Content-Length": info.size });
        createReadStream(resolved).pipe(res);
      } catch {
        res.writeHead(404);
        res.end();
      }
    },
  );
  await new Promise((resolve, reject) => {
    server.once("error", reject);
    server.listen(0, "127.0.0.1", resolve);
  });
  const port = server.address().port;
  const origin = `https://127.0.0.1:${port}`;
  return {
    port,
    origin,
    certPath,
    tmpDir,
    urlFor(absPath) {
      const resolved = path.resolve(absPath);
      const index = resolvedRoots.findIndex((root) => isInsideRoot(resolved, root));
      if (index < 0) {
        throw new Error(`fixture path is outside the served roots: ${resolved}`);
      }
      const relative = path.relative(resolvedRoots[index], resolved).split(path.sep).map(encodeURIComponent).join("/");
      return `${origin}/f/${index}/${relative}`;
    },
    async close() {
      await new Promise((resolve) => server.close(resolve));
      rmSync(tmpDir, { recursive: true, force: true });
    },
  };
}

export function rawHttpRequest({ port, method = "GET", path: requestPath = "/mcp", headers = {}, body }) {
  return new Promise((resolve, reject) => {
    const request = http.request(
      { host: "127.0.0.1", port, method, path: requestPath, headers },
      (response) => {
        const chunks = [];
        response.on("data", (chunk) => chunks.push(chunk));
        response.on("end", () => {
          resolve({
            status: response.statusCode,
            headers: response.headers,
            body: Buffer.concat(chunks).toString("utf8"),
          });
        });
      },
    );
    request.on("error", reject);
    if (body !== undefined) {
      request.write(body);
    }
    request.end();
  });
}

function parseSseForId(text, id) {
  for (const event of text.split(/\r?\n\r?\n/)) {
    const dataLines = [];
    for (const line of event.split(/\r?\n/)) {
      if (line.startsWith("data:")) dataLines.push(line.slice(5).trimStart());
    }
    if (dataLines.length === 0) continue;
    let message;
    try {
      message = JSON.parse(dataLines.join("\n"));
    } catch {
      continue;
    }
    const messages = Array.isArray(message) ? message : [message];
    const match = messages.find((item) => item && item.id === id);
    if (match) return match;
  }
  throw new Error(`SSE response did not contain a message for id ${id}`);
}

export async function startHttpServerProcess({ env = {}, home, token, port, waitMs = 15000 } = {}) {
  const tempHome = home ? null : makeTempDir("moon-warc-http-home-");
  const homeDir = home ?? tempHome.dir;
  const actualPort = port ?? (await findFreePort());
  const actualToken = token ?? `mwc_${randomBytes(32).toString("base64url")}`;
  const child = spawn(
    process.execPath,
    [...nodeServerArgs(), "--transport", "http", "--host", "127.0.0.1", "--port", String(actualPort)],
    {
      cwd: REPO_ROOT,
      env: serverEnv({
        ...env,
        MOON_WARC_HOME: homeDir,
        MOON_WARC_HTTP_TOKEN: actualToken,
      }),
      stdio: ["ignore", "pipe", "pipe"],
    },
  );
  const stderrChunks = [];
  child.stderr.on("data", (chunk) => stderrChunks.push(chunk));
  let closed = false;
  let exitInfo = null;
  child.on("exit", (code, signal) => {
    closed = true;
    exitInfo = { code, signal };
  });
  const stderr = () => Buffer.concat(stderrChunks).toString("utf8");
  const deadline = Date.now() + waitMs;
  let ready = false;
  while (Date.now() < deadline) {
    if (closed) {
      throw new Error(`HTTP server exited early (${JSON.stringify(exitInfo)}): ${stderr()}`);
    }
    ready = await new Promise((resolve) => {
      const socket = net.connect({ host: "127.0.0.1", port: actualPort }, () => {
        socket.end();
        resolve(true);
      });
      socket.once("error", () => resolve(false));
      socket.setTimeout(500, () => {
        socket.destroy();
        resolve(false);
      });
    });
    if (ready) break;
    await new Promise((resolve) => setTimeout(resolve, 50));
  }
  if (!ready) {
    child.kill("SIGKILL");
    throw new Error(`HTTP server did not start listening on port ${actualPort}: ${stderr()}`);
  }
  const endpoint = `http://127.0.0.1:${actualPort}/mcp`;
  let nextId = 0;
  let protocolVersion = null;

  const postRpc = async (payload, options = {}) => {
    const headers = {
      "Content-Type": "application/json",
      Accept: "application/json, text/event-stream",
      ...(options.token === null ? {} : { Authorization: `Bearer ${options.token ?? actualToken}` }),
      ...(protocolVersion !== null && options.protocolVersion !== null ? { "MCP-Protocol-Version": options.protocolVersion ?? protocolVersion } : {}),
      ...(options.headers ?? {}),
    };
    const response = await fetch(endpoint, {
      method: "POST",
      headers,
      body: JSON.stringify(payload),
      signal: options.signal,
    });
    const text = await response.text();
    let json = null;
    if (text.length > 0) {
      const contentType = response.headers.get("content-type") ?? "";
      try {
        json = contentType.includes("text/event-stream") ? parseSseForId(text, payload.id) : JSON.parse(text);
      } catch {
        json = null;
      }
    }
    return { status: response.status, headers: response.headers, text, json };
  };

  const request = async (method, params, options = {}) => {
    const id = ++nextId;
    const response = await postRpc({ jsonrpc: "2.0", id, method, params }, options);
    if (response.status !== 200) {
      throw new Error(`HTTP ${response.status} for ${method}: ${response.text.slice(0, 400)}`);
    }
    if (response.json?.error) {
      throw new Error(`JSON-RPC error ${response.json.error.code}: ${response.json.error.message}`);
    }
    if (method === "initialize" && typeof response.json?.result?.protocolVersion === "string") {
      protocolVersion = response.json.result.protocolVersion;
    }
    return response.json?.result;
  };

  const notify = async (method, params, options = {}) => {
    const response = await postRpc({ jsonrpc: "2.0", method, params }, options);
    if (response.status !== 202 && response.status !== 200) {
      throw new Error(`HTTP ${response.status} for notification ${method}: ${response.text.slice(0, 400)}`);
    }
    return response;
  };

  return {
    url: endpoint,
    port: actualPort,
    token: actualToken,
    home: homeDir,
    stderr,
    isClosed: () => closed,
    postRpc,
    request,
    notify,
    async initialize(options = {}) {
      const result = await request(
        "initialize",
        {
          protocolVersion: "2026-07-28",
          capabilities: {},
          clientInfo: { name: "moon-warc-http-test", version: "0.1.0" },
        },
        options,
      );
      await notify("notifications/initialized", {}, options);
      return result;
    },
    async listTools(options = {}) {
      const result = await request("tools/list", {}, options);
      return result?.tools ?? [];
    },
    async callTool(name, args, options = {}) {
      const result = await request("tools/call", { name, arguments: args }, options);
      return result;
    },
    async close() {
      if (!closed) {
        child.kill("SIGTERM");
        await new Promise((resolve) => {
          const timer = setTimeout(() => {
            try {
              child.kill("SIGKILL");
            } catch {
              // Ignore kill errors.
            }
            resolve();
          }, 2000);
          child.once("close", () => {
            clearTimeout(timer);
            resolve();
          });
        });
      }
      tempHome?.cleanup();
    },
  };
}
