#!/usr/bin/env node
import { mkdtempSync, rmSync, writeFileSync } from "node:fs";
import os from "node:os";
import path from "node:path";
import { Client } from "@modelcontextprotocol/sdk/client/index.js";
import { StdioClientTransport } from "@modelcontextprotocol/sdk/client/stdio.js";
import { REPO_ROOT, SAMPLE_WACZ, nodeServerArgs, serverEnv } from "../tests/helpers.mjs";

const args = process.argv.slice(2);
let outFile = null;
let archivePath = SAMPLE_WACZ;
for (let i = 0; i < args.length; i += 1) {
  if (args[i] === "--out") {
    outFile = args[i + 1];
    i += 1;
  } else if (!args[i].startsWith("--")) {
    archivePath = path.resolve(args[i]);
  }
}

function renderProvenance(prov) {
  return [
    `- Schema: \`${prov.schema}\`; tool: \`${prov.tool}\`; tool version: \`${prov.tool_version}\``,
    `- Contract: \`${prov.contract_version}\`; engine version: \`${prov.engine_version}\`; moon-warc CLI: \`${prov.moon_warc_version}\`; adapter: \`${prov.adapter}\``,
    `- Request ID: \`${prov.request_id}\`; tenant: \`${prov.tenant_id}\`; agent: \`${prov.agent_id}\``,
    `- Archive ID: \`${prov.archive_id ?? "n/a"}\`; archive SHA-256: \`${prov.archive_sha256 ?? "n/a"}\``,
    `- Job ID: \`${prov.job_id ?? "n/a"}\`; snapshot IDs: ${(prov.snapshot_ids ?? []).map((id) => `\`${id}\``).join(", ") || "none"}; artifact IDs: ${(prov.artifact_ids ?? []).map((id) => `\`${id}\``).join(", ") || "none"}`,
    `- Inputs hash: \`${prov.inputs_hash}\`; generated at: ${prov.generated_at}; content trust: \`${prov.content_trust}\`; idempotency replayed: ${prov.idempotency_replayed === true}`,
  ].join("\n");
}

function renderDiagnostics(diagnostics) {
  if (!Array.isArray(diagnostics) || diagnostics.length === 0) {
    return "- Diagnostics: none";
  }
  const rows = diagnostics.map(
    (diag) =>
      `| ${diag.severity} | ${diag.code} | ${diag.record_index} | ${diag.offset} | ${String(diag.message).replace(/\|/g, "\\|")} |`,
  );
  return [
    "- Diagnostics:",
    "",
    "| Severity | Code | Record | Offset | Message |",
    "|----------|------|--------|--------|---------|",
    ...rows,
  ].join("\n");
}

const tempHome = process.env.MOON_WARC_HOME ? null : mkdtempSync(path.join(os.tmpdir(), "moon-warc-demo-home-"));
const transport = new StdioClientTransport({
  command: process.execPath,
  args: nodeServerArgs(),
  cwd: REPO_ROOT,
  env: serverEnv({
    MOON_WARC_MCP_LOG_LEVEL: "error",
    ...(tempHome ? { MOON_WARC_HOME: tempHome } : {}),
  }),
  stderr: "pipe",
});
const client = new Client({ name: "moon-warc-demo-agent", version: "0.9.0" });
await client.connect(transport);

const tools = await client.listTools();
const registerResponse = await client.callTool({
  name: "register_archive",
  arguments: { source: { kind: "path", path: archivePath }, title: "demo archive" },
});
const register = registerResponse.structuredContent;
const archiveId = register?.result?.archive_id;
const inspectResponse = await client.callTool({ name: "inspect_archive", arguments: { archive_id: archiveId } });
const inspect = inspectResponse.structuredContent;
const validateResponse = await client.callTool({ name: "validate_archive", arguments: { archive_id: archiveId } });
const validate = validateResponse.structuredContent;
const searchResponse = await client.callTool({ name: "search_snapshots", arguments: { archive_id: archiveId, limit: 5 } });
const search = searchResponse.structuredContent;
const firstSnapshot = search?.result?.items?.[0] ?? null;
let getResponse = null;
let get = null;
let compareResponse = null;
let compare = null;
if (firstSnapshot) {
  getResponse = await client.callTool({
    name: "get_snapshot",
    arguments: { archive_id: archiveId, snapshot_id: firstSnapshot.snapshot_id, max_body_bytes: 4096 },
  });
  get = getResponse.structuredContent;
  compareResponse = await client.callTool({
    name: "compare_snapshots",
    arguments: {
      left: { archive_id: archiveId, snapshot_id: firstSnapshot.snapshot_id },
      right: { archive_id: archiveId, snapshot_id: firstSnapshot.snapshot_id },
    },
  });
  compare = compareResponse.structuredContent;
}
await client.close();
if (tempHome) {
  rmSync(tempHome, { recursive: true, force: true });
}

const calls = [
  ["register_archive", registerResponse, register],
  ["inspect_archive", inspectResponse, inspect],
  ["validate_archive", validateResponse, validate],
  ["search_snapshots", searchResponse, search],
  ...(getResponse ? [["get_snapshot", getResponse, get]] : []),
  ...(compareResponse ? [["compare_snapshots", compareResponse, compare]] : []),
];
const allOk = calls.every(([, response, sc]) => response.isError !== true && sc?.ok === true);
const verdict = allOk && validate?.result?.valid === true ? "PASS" : "FAIL";

const data = inspect?.result ?? {};
const wacz = data.wacz ?? null;
const vdata = validate?.result ?? {};
const types = data.types ?? {};
const offsets = data.offsets ?? {};

const report = [];
report.push("# Moon-Warc MCP v0.9 Demo Report");
report.push("");
report.push(`- Generated: ${new Date().toISOString()}`);
report.push(`- Archive: \`${archivePath}\``);
report.push(`- Archive ID: \`${archiveId ?? "n/a"}\``);
report.push(`- Verdict: **${verdict}** — ${calls.map(([name, , sc]) => `${name}=\`${sc?.ok ? sc.status : "error"}\``).join(", ")}`);
report.push("");
report.push("## 1. Agent ↔ MCP session");
report.push("");
report.push("- Host / client: `moon-warc-demo-agent` 0.9.0 (official `@modelcontextprotocol/sdk` client over stdio)");
report.push(`- Tools discovered: ${tools.tools.map((tool) => `\`${tool.name}\``).join(", ")}`);
report.push("");
report.push("## 2. Tool calls (traceable)");
report.push("");
report.push("| # | Tool | Status | isError | Content trust | Inputs hash |");
report.push("|---|------|--------|---------|---------------|-------------|");
for (const [index, [name, response, sc]] of calls.entries()) {
  const prov = sc?.provenance ?? {};
  report.push(
    `| ${index + 1} | \`${name}\` | \`${sc?.ok ? sc.status : "error"}\` | ${response.isError === true} | \`${prov.content_trust ?? "n/a"}\` | \`${prov.inputs_hash ?? "n/a"}\` |`,
  );
}
report.push("");
report.push("## 3. Provenance");
report.push("");
for (const [name, , sc] of calls) {
  report.push(`### ${name}`);
  report.push("");
  report.push(renderProvenance(sc.provenance));
  report.push("");
}
report.push("## 4. Inspect summary");
report.push("");
report.push(`- Format: \`${data.format ?? "n/a"}\`; records: ${data.records ?? "n/a"}; size: ${data.size_bytes ?? "n/a"} bytes`);
report.push(`- Record types: ${Object.entries(types).map(([key, value]) => `${key}=${value}`).join(", ") || "none"}`);
report.push(
  `- Offsets: first=${offsets.first ?? "null"}, last=${offsets.last ?? "null"}, total_record_bytes=${offsets.total_record_bytes ?? "n/a"}, total_payload_bytes=${offsets.total_payload_bytes ?? "n/a"}`,
);
if (wacz) {
  report.push(`- WACZ version: \`${wacz.wacz_version}\`; title: ${wacz.title ?? "n/a"}`);
  report.push(
    `- WACZ entries: ${wacz.entry_count}; resources: ${wacz.resource_count}; pages: ${wacz.page_count}; CDXJ entries: ${wacz.cdxj_entry_count}; range-verified records: ${wacz.range_verified_records}`,
  );
}
report.push("");
report.push("## 5. Validate summary");
report.push("");
report.push(`- Valid: \`${vdata.valid ?? "n/a"}\`; mode: \`${vdata.mode ?? "n/a"}\`; records: ${vdata.record_count ?? "n/a"}; errors: ${vdata.error_count ?? "n/a"}; warnings: ${vdata.warning_count ?? "n/a"}`);
report.push(renderDiagnostics(vdata.diagnostics));
report.push("");
report.push("## 6. Search / replay summary");
report.push("");
report.push(`- Snapshots matched: ${search?.result?.items?.length ?? 0} (total ${search?.result?.total_estimate ?? "n/a"})`);
if (firstSnapshot) {
  report.push(`- First snapshot: \`${firstSnapshot.snapshot_id}\` — ${firstSnapshot.url} (${firstSnapshot.timestamp}, status ${firstSnapshot.http_status ?? "n/a"}, ${firstSnapshot.mime ?? "n/a"})`);
}
if (get?.result) {
  report.push(`- get_snapshot body: ${get.result.body ? `${get.result.body.bytes} bytes (${get.result.body.encoding}, truncated=${get.result.body.truncated}, decoded=${get.result.body.decoded})` : "none"}`);
}
if (compare?.result) {
  report.push(`- compare_snapshots: equal=${compare.result.body.equal}, mode=${compare.result.body.mode}, similarity=${compare.result.body.similarity ?? "n/a"}`);
}
report.push("");
report.push("## Appendix — Raw structured results");
report.push("");
for (const [name, , sc] of calls) {
  report.push(`### ${name}`);
  report.push("");
  report.push("```json");
  report.push(JSON.stringify(sc, null, 2));
  report.push("```");
  report.push("");
}

const markdown = report.join("\n");
if (outFile) {
  writeFileSync(path.resolve(outFile), markdown);
}
process.stdout.write(markdown);
process.exit(verdict === "PASS" ? 0 : 1);
