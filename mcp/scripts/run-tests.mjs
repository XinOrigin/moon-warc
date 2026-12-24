#!/usr/bin/env node
import { spawnSync } from "node:child_process";
import { readdirSync } from "node:fs";
import path from "node:path";
import { fileURLToPath } from "node:url";

const root = path.resolve(path.dirname(fileURLToPath(import.meta.url)), "..");
const testsDir = path.join(root, "tests");
const testFiles = readdirSync(testsDir)
  .filter((name) => name.endsWith(".test.mjs"))
  .sort()
  .map((name) => path.join("tests", name));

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
