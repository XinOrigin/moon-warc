#!/usr/bin/env node
import { spawnSync } from "node:child_process";
import { accessSync, constants, readdirSync, statSync } from "node:fs";
import path from "node:path";
import { fileURLToPath } from "node:url";

const root = path.resolve(path.dirname(fileURLToPath(import.meta.url)), "..");
const repoRoot = path.resolve(root, "..");
const testsDir = path.join(root, "tests");
const testFiles = readdirSync(testsDir)
  .filter((name) => name.endsWith(".test.mjs"))
  .sort()
  .map((name) => path.join("tests", name));

function isExecutable(file) {
  try {
    const info = statSync(file);
    if (!info.isFile()) {
      return false;
    }
    accessSync(file, constants.X_OK);
    return true;
  } catch {
    return false;
  }
}

function cliAvailable() {
  if (process.env.MOON_WARC_BIN && isExecutable(process.env.MOON_WARC_BIN)) {
    return true;
  }
  const candidates = [
    ["_build", "native", "release", "build", "cmd", "moon-warc", "moon-warc.exe"],
    ["_build", "native", "release", "build", "cmd", "moon-warc", "moon-warc"],
    ["_build", "native", "debug", "build", "cmd", "moon-warc", "moon-warc.exe"],
    ["_build", "native", "debug", "build", "cmd", "moon-warc", "moon-warc"],
  ];
  if (candidates.some((parts) => isExecutable(path.join(repoRoot, ...parts)))) {
    return true;
  }
  const dirs = (process.env.PATH ?? "").split(path.delimiter).filter(Boolean);
  const names = process.platform === "win32" ? ["moon.exe", "moon.cmd", "moon"] : ["moon"];
  return dirs.some((dir) => names.some((name) => isExecutable(path.join(dir, name))));
}

if (!cliAvailable()) {
  console.error(
    "Native moon-warc CLI not found. Build it first:\n" +
      "  moon build cmd/moon-warc --target native --release\n" +
      "or set MOON_WARC_BIN to a prebuilt binary (or install `moon` on PATH for moon-run mode).",
  );
  process.exit(1);
}

async function sqliteAvailable() {
  try {
    await import("node:sqlite");
    return true;
  } catch {
    return false;
  }
}

const args = ["--test", ...testFiles];
if (!(await sqliteAvailable())) {
  if (process.allowedNodeEnvironmentFlags.has("--experimental-sqlite")) {
    args.unshift("--experimental-sqlite");
  } else {
    console.error(
      `moon-warc MCP requires Node.js >= 22.13 (node:sqlite). Current: ${process.version}.`,
    );
    process.exit(1);
  }
}

const result = spawnSync(process.execPath, args, {
  cwd: root,
  stdio: "inherit",
  env: process.env,
});
process.exit(result.status ?? 1);
