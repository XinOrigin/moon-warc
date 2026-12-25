#!/usr/bin/env node
import { existsSync, writeFileSync } from "node:fs";
import path from "node:path";
import { connectSdkHost, REPO_ROOT, SAMPLE_WACZ, SAMPLE_WARC } from "../tests/helpers.mjs";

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

function resolveBin() {
  for (const parts of [
    ["_build", "native", "release", "build", "cmd", "moon-warc", "moon-warc.exe"],
    ["_build", "native", "release", "build", "cmd", "moon-warc", "moon-warc"],
  ]) {
    const candidate = path.join(REPO_ROOT, ...parts);
    if (existsSync(candidate)) return candidate;
  }
  return null;
}

const bin = resolveBin();
const host = await connectSdkHost({
  clientInfo: { name: "moon-warc-sdk-host", version: "0.9.0" },
  env: { ...(bin ? { MOON_WARC_BIN: bin } : {}) },
});
const toolsResult = await host.client.listTools();
const calls = [];
for (const archivePath of paths) {
  const register = await host.call("register_archive", { source: { kind: "path", path: archivePath } });
  const archiveId = register.structuredContent?.result?.archive_id ?? null;
  calls.push({
    tool: "register_archive",
    arguments: { source: { kind: "path", path: archivePath } },
    isError: register.isError === true,
    archive_id: archiveId,
  });
  if (!archiveId) continue;
  for (const [tool, toolArgs] of [
    ["inspect_archive", { archive_id: archiveId }],
    ["validate_archive", { archive_id: archiveId, mode: "strict" }],
  ]) {
    const response = await host.call(tool, toolArgs);
    const envelope = response.structuredContent ?? null;
    calls.push({
      tool,
      arguments: toolArgs,
      isError: response.isError === true,
      ok: envelope?.ok === true,
      status: envelope?.status ?? null,
      result_summary:
        tool === "inspect_archive"
          ? { format: envelope?.result?.format ?? null, records: envelope?.result?.records ?? null }
          : { valid: envelope?.result?.valid ?? null, error_count: envelope?.result?.error_count ?? null },
    });
  }
}
const serverInfo = host.client.getServerVersion() ?? null;
const stderrLogLines = host
  .stderr()
  .split("\n")
  .filter((line) => line.trim().length > 0).length;
await host.close();

const workflowCompleted =
  calls.length > 0 &&
  calls.every((call) => call.isError === false && (call.tool === "register_archive" ? Boolean(call.archive_id) : call.ok === true));

const session = {
  host: "official-sdk-client (@modelcontextprotocol/sdk 1.32.3)",
  host_kind: "validator",
  counts_toward_g2: false,
  client: { name: "moon-warc-sdk-host", version: "0.9.0" },
  server: serverInfo,
  tools: toolsResult.tools.map((tool) => tool.name),
  workflow: "Archive Audit (register_archive -> inspect_archive -> validate_archive)",
  workflow_completed: workflowCompleted,
  calls,
  stderr_log_lines: stderrLogLines,
};

const json = JSON.stringify(session, null, 2);
if (outFile) writeFileSync(path.resolve(outFile), `${json}\n`);
process.stdout.write(`${json}\n`);
