#!/usr/bin/env node
import { writeFileSync } from "node:fs";
import path from "node:path";
import { Client } from "@modelcontextprotocol/sdk/client/index.js";
import { StdioClientTransport } from "@modelcontextprotocol/sdk/client/stdio.js";
import { REPO_ROOT, SAMPLE_WACZ, SAMPLE_WARC, SERVER_ENTRY, serverEnv } from "../tests/helpers.mjs";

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

const transport = new StdioClientTransport({
  command: process.execPath,
  args: [SERVER_ENTRY],
  cwd: REPO_ROOT,
  env: serverEnv({ MOON_WARC_MCP_LOG_LEVEL: "error" }),
  stderr: "pipe",
});
const stderrChunks = [];
transport.stderr?.on("data", (chunk) => stderrChunks.push(chunk));

const client = new Client({ name: "moon-warc-sdk-host", version: "0.1.0" });
await client.connect(transport);

const toolsResult = await client.listTools();
const calls = [];
for (const archivePath of paths) {
  for (const [tool, toolArgs] of [
    ["inspect_archive", { path: archivePath }],
    ["validate_archive", { path: archivePath }],
  ]) {
    const response = await client.callTool({ name: tool, arguments: toolArgs });
    calls.push({
      tool,
      arguments: toolArgs,
      isError: response.isError === true,
      result: response.structuredContent ?? null,
    });
  }
}

const session = {
  host: "official-sdk-client (@modelcontextprotocol/sdk 1.32.3)",
  client: { name: "moon-warc-sdk-host", version: "0.1.0" },
  server: client.getServerVersion() ?? null,
  tools: toolsResult.tools.map((tool) => tool.name),
  calls,
  stderr_log_lines: Buffer.concat(stderrChunks)
    .toString("utf8")
    .split("\n")
    .filter((line) => line.trim().length > 0).length,
};

await client.close();

const json = JSON.stringify(session, null, 2);
if (outFile) {
  writeFileSync(path.resolve(outFile), `${json}\n`);
}
process.stdout.write(`${json}\n`);
