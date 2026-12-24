#!/usr/bin/env node
import { spawnSync } from "node:child_process";
import { chmodSync, copyFileSync, cpSync, existsSync, mkdirSync } from "node:fs";
import path from "node:path";
import { fileURLToPath } from "node:url";
import { Client } from "@modelcontextprotocol/sdk/client/index.js";
import { StdioClientTransport } from "@modelcontextprotocol/sdk/client/stdio.js";
import { MCP_DIR, makeTempDir, REPO_ROOT, SAMPLE_WARC, serverEnv } from "../tests/helpers.mjs";

const BINARY = path.join(
  REPO_ROOT,
  "_build",
  "native",
  "release",
  "build",
  "cmd",
  "moon-warc",
  "moon-warc.exe",
);

export function permissionProbeAvailable() {
  return process.getuid?.() === 0 && existsSync("/usr/bin/setpriv") && existsSync(BINARY);
}

export async function runPermissionProbe() {
  if (!permissionProbeAvailable()) {
    throw new Error("permission probe requires root, /usr/bin/setpriv, and a built moon-warc native binary");
  }
  const tmp = makeTempDir("moon-warc-mcp-perm-");
  let client;
  try {
    chmodSync(tmp.dir, 0o755);
    const serverDir = path.join(tmp.dir, "server");
    mkdirSync(serverDir);
    cpSync(path.join(MCP_DIR, "dist"), path.join(serverDir, "dist"), { recursive: true });
    cpSync(path.join(MCP_DIR, "node_modules"), path.join(serverDir, "node_modules"), { recursive: true });
    copyFileSync(path.join(MCP_DIR, "package.json"), path.join(serverDir, "package.json"));

    const binDir = path.join(tmp.dir, "bin");
    mkdirSync(binDir);
    const binPath = path.join(binDir, "moon-warc.exe");
    copyFileSync(BINARY, binPath);
    chmodSync(binPath, 0o755);

    const dataDir = path.join(tmp.dir, "data");
    mkdirSync(dataDir);
    const readable = path.join(dataDir, "readable.warc");
    copyFileSync(SAMPLE_WARC, readable);
    const noperm = path.join(dataDir, "noperm.warc");
    copyFileSync(SAMPLE_WARC, noperm);
    const lockedDir = path.join(dataDir, "locked");
    mkdirSync(lockedDir);
    const inside = path.join(lockedDir, "inside.warc");
    copyFileSync(SAMPLE_WARC, inside);

    const chmodResult = spawnSync("chmod", ["-R", "a+rX", serverDir, binDir, dataDir], {
      encoding: "utf8",
    });
    if (chmodResult.status !== 0) {
      throw new Error(`chmod failed: ${chmodResult.stderr}`);
    }
    chmodSync(noperm, 0o000);
    chmodSync(lockedDir, 0o000);

    const transport = new StdioClientTransport({
      command: "setpriv",
      args: [
        "--reuid=65534",
        "--regid=65534",
        "--clear-groups",
        process.execPath,
        path.join(serverDir, "dist", "index.js"),
      ],
      cwd: tmp.dir,
      env: serverEnv({
        MOON_WARC_BIN: binPath,
        MOON_WARC_ROOT: tmp.dir,
        MOON_WARC_MCP_LOG_LEVEL: "error",
      }),
      stderr: "pipe",
    });
    client = new Client({ name: "permission-probe-host", version: "0.1.0" });
    await client.connect(transport);

    const rows = [];
    const call = async (tool, target, label) => {
      const response = await client.callTool({ name: tool, arguments: { path: target } });
      const sc = response.structuredContent;
      rows.push({
        case: label,
        tool,
        path: target,
        isError: response.isError === true,
        status: sc?.status ?? null,
        error_code: sc?.errors?.[0]?.code ?? null,
        error_source: sc?.errors?.[0]?.source ?? null,
        message: sc?.errors?.[0]?.message ?? null,
        engine_version: sc?.provenance?.engine_version ?? null,
      });
    };
    await call("inspect_archive", readable, "readable file (mode 644)");
    await call("inspect_archive", noperm, "file without read permission (mode 000)");
    await call("validate_archive", noperm, "file without read permission (mode 000)");
    await call("inspect_archive", inside, "file inside directory without execute permission (mode 000)");

    return {
      host: "official-sdk-client",
      server_user: "nobody (uid 65534 via setpriv --reuid=65534 --regid=65534 --clear-groups)",
      rows,
    };
  } finally {
    if (client) {
      await client.close().catch(() => {});
    }
    try {
      chmodSync(path.join(tmp.dir, "data", "locked"), 0o755);
    } catch {
      // Ignore cleanup errors.
    }
    try {
      chmodSync(path.join(tmp.dir, "data", "noperm.warc"), 0o644);
    } catch {
      // Ignore cleanup errors.
    }
    tmp.cleanup();
  }
}

if (process.argv[1] && path.resolve(process.argv[1]) === fileURLToPath(import.meta.url)) {
  const result = await runPermissionProbe();
  process.stdout.write(`${JSON.stringify(result, null, 2)}\n`);
}
