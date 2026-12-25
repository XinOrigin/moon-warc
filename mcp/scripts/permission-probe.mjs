#!/usr/bin/env node
import { spawnSync } from "node:child_process";
import { chmodSync, copyFileSync, cpSync, existsSync, mkdirSync } from "node:fs";
import path from "node:path";
import { fileURLToPath } from "node:url";
import { Client } from "@modelcontextprotocol/sdk/client/index.js";
import { StdioClientTransport } from "@modelcontextprotocol/sdk/client/stdio.js";
import {
  MCP_DIR,
  makeTempDir,
  nodeServerArgs,
  REPO_ROOT,
  SAMPLE_WARC,
  serverEnv,
} from "../tests/helpers.mjs";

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

    const homeDir = path.join(tmp.dir, "home");
    mkdirSync(homeDir);

    const chmodResult = spawnSync("chmod", ["-R", "a+rX", serverDir, binDir, dataDir], {
      encoding: "utf8",
    });
    if (chmodResult.status !== 0) {
      throw new Error(`chmod failed: ${chmodResult.stderr}`);
    }
    chmodSync(homeDir, 0o777);
    chmodSync(noperm, 0o000);
    chmodSync(lockedDir, 0o000);

    const serverEntry = path.join(serverDir, "dist", "index.js");
    const transport = new StdioClientTransport({
      command: "setpriv",
      args: [
        "--reuid=65534",
        "--regid=65534",
        "--clear-groups",
        process.execPath,
        ...nodeServerArgs(serverEntry),
      ],
      cwd: tmp.dir,
      env: serverEnv({
        MOON_WARC_BIN: binPath,
        MOON_WARC_ROOT: tmp.dir,
        MOON_WARC_HOME: homeDir,
        MOON_WARC_ROOTS: dataDir,
        MOON_WARC_MCP_LOG_LEVEL: "error",
      }),
      stderr: "pipe",
    });
    client = new Client({ name: "permission-probe-host", version: "0.1.0" });
    await client.connect(transport);

    const rows = [];
    const call = async (tool, args, label) => {
      const response = await client.callTool({ name: tool, arguments: args });
      const sc = response.structuredContent;
      rows.push({
        case: label,
        tool,
        isError: response.isError === true,
        ok: sc?.ok ?? null,
        status: sc?.status ?? null,
        error_code: sc?.error?.code ?? null,
        error_source: sc?.error ? (sc?.provenance?.content_trust === "untrusted" ? "cli" : "mcp") : null,
        message: sc?.error?.message ?? null,
        engine_version: sc?.provenance?.engine_version ?? null,
      });
      return sc;
    };

    const readableRecord = await call(
      "register_archive",
      { source: { kind: "path", path: readable } },
      "register readable file (mode 644)",
    );
    const archiveId = readableRecord?.result?.archive_id;
    const archiveSha = readableRecord?.result?.sha256;
    await call("inspect_archive", { archive_id: archiveId }, "inspect readable archive");
    await call("validate_archive", { archive_id: archiveId }, "validate readable archive");

    await call(
      "register_archive",
      { source: { kind: "path", path: noperm } },
      "register file without read permission (mode 000)",
    );
    await call(
      "register_archive",
      { source: { kind: "path", path: inside } },
      "register file inside directory without execute permission (mode 000)",
    );

    if (archiveId && archiveSha) {
      const hex = archiveSha.slice("sha256:".length);
      const blobPath = path.join(homeDir, "tenants", "local", "blobs", "sha256", hex.slice(0, 2), hex.slice(2, 4), hex);
      chmodSync(blobPath, 0o000);
      await call("inspect_archive", { archive_id: archiveId }, "inspect archive with unreadable blob (mode 000)");
      await call("validate_archive", { archive_id: archiveId }, "validate archive with unreadable blob (mode 000)");
      chmodSync(blobPath, 0o600);
    }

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
