#!/usr/bin/env node
import { writeFileSync } from "node:fs";
import path from "node:path";
import { Client } from "@modelcontextprotocol/sdk/client/index.js";
import { StdioClientTransport } from "@modelcontextprotocol/sdk/client/stdio.js";
import { REPO_ROOT, SAMPLE_WACZ, SERVER_ENTRY, serverEnv } from "../tests/helpers.mjs";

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

function shellQuote(part) {
  return /^[A-Za-z0-9_./:=@+-]+$/.test(part) ? part : `'${part.replace(/'/g, "'\\''")}'`;
}

function formatCommand(argv) {
  return argv.map(shellQuote).join(" ");
}

function renderProvenance(prov) {
  const lines = [
    `- Engine: \`${prov.engine}\` version \`${prov.engine_version ?? "unknown"}\` (mode: \`${prov.engine_mode}\`)`,
    `- Archive ID: \`${prov.archive_id ?? "n/a"}\``,
    `- Archive path: \`${prov.archive_path}\``,
    `- Archive SHA-256: \`${prov.archive_sha256 ?? "n/a"}\``,
    `- Archive size: ${prov.archive_size_bytes ?? "n/a"} bytes`,
    `- CLI exit code: \`${prov.exit_code ?? "null"}\`${prov.signal ? ` (signal: ${prov.signal})` : ""}`,
    `- CLI duration: ${prov.cli_duration_ms ?? "n/a"} ms; total tool duration: ${prov.duration_ms} ms`,
    `- Started: ${prov.started_at}; finished: ${prov.finished_at}`,
    `- Client: \`${prov.client_name ?? "unknown"}\` ${prov.client_version ?? ""}; protocol: \`${prov.protocol_version ?? "unknown"}\`; request id: \`${prov.request_id ?? "n/a"}\``,
    `- Server version: \`${prov.server_version}\``,
    "",
    "Command:",
    "",
    "```bash",
    formatCommand(prov.command),
    "```",
  ];
  return lines.join("\n");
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

const transport = new StdioClientTransport({
  command: process.execPath,
  args: [SERVER_ENTRY],
  cwd: REPO_ROOT,
  env: serverEnv({ MOON_WARC_MCP_LOG_LEVEL: "error" }),
  stderr: "pipe",
});
const client = new Client({ name: "moon-warc-demo-agent", version: "0.1.0" });
await client.connect(transport);

const tools = await client.listTools();
const inspectResponse = await client.callTool({
  name: "inspect_archive",
  arguments: { path: archivePath },
});
const validateResponse = await client.callTool({
  name: "validate_archive",
  arguments: { path: archivePath },
});
const inspect = inspectResponse.structuredContent;
const validate = validateResponse.structuredContent;
await client.close();

const inspectOk = inspectResponse.isError !== true && inspect?.status === "ok";
const validateOk = validateResponse.isError !== true && validate?.status === "valid";
const verdict = inspectOk && validateOk ? "PASS" : "FAIL";

const data = inspect?.data ?? {};
const wacz = data.wacz ?? null;
const vdata = validate?.data ?? {};
const types = data.types ?? {};
const offsets = data.offsets ?? {};

const report = [];
report.push("# Moon-Warc MCP Traceable Archive Report");
report.push("");
report.push(`- Generated: ${new Date().toISOString()}`);
report.push(`- Archive: \`${archivePath}\``);
report.push(`- Archive ID: \`${inspect?.provenance?.archive_id ?? validate?.provenance?.archive_id ?? "n/a"}\``);
report.push(`- SHA-256: \`${inspect?.provenance?.archive_sha256 ?? "n/a"}\``);
report.push(`- Size: ${inspect?.provenance?.archive_size_bytes ?? "n/a"} bytes`);
report.push(`- Verdict: **${verdict}** — inspect_archive status \`${inspect?.status ?? "error"}\`, validate_archive status \`${validate?.status ?? "error"}\` (mode \`${vdata.mode ?? "n/a"}\`).`);
report.push("");
report.push("## 1. Agent ↔ MCP session");
report.push("");
report.push("- Host / client: `moon-warc-demo-agent` 0.1.0 (official `@modelcontextprotocol/sdk` client over stdio)");
report.push(`- Server: \`moon-warc-mcp\` ${inspect?.provenance?.server_version ?? ""}`);
report.push(`- Protocol version: \`${inspect?.provenance?.protocol_version ?? "unknown"}\``);
report.push(`- Tools discovered: ${tools.tools.map((tool) => `\`${tool.name}\``).join(", ")}`);
report.push("");
report.push("## 2. Tool calls (traceable)");
report.push("");
report.push("| # | Tool | MCP status | isError | CLI exit code | CLI duration (ms) | Command |");
report.push("|---|------|-----------|---------|---------------|-------------------|---------|");
for (const [index, [name, response, sc]] of [
  ["inspect_archive", inspectResponse, inspect],
  ["validate_archive", validateResponse, validate],
].entries()) {
  const prov = sc?.provenance ?? {};
  report.push(
    `| ${index + 1} | \`${name}\` | \`${sc?.status ?? "error"}\` | ${response.isError === true} | \`${prov.exit_code ?? "null"}\` | ${prov.cli_duration_ms ?? "n/a"} | \`${formatCommand(prov.command ?? [])}\` |`,
  );
}
report.push("");
report.push("### 2.1 inspect_archive provenance");
report.push("");
report.push(renderProvenance(inspect.provenance));
report.push("");
report.push("### 2.2 validate_archive provenance");
report.push("");
report.push(renderProvenance(validate.provenance));
report.push("");
report.push("## 3. Inspect summary");
report.push("");
report.push(`- Format: \`${data.format ?? "n/a"}\``);
report.push(`- Records: ${data.records ?? "n/a"}`);
report.push(`- Record types: ${Object.entries(types).map(([key, value]) => `${key}=${value}`).join(", ") || "none"}`);
report.push(
  `- Offsets: first=${offsets.first ?? "null"}, last=${offsets.last ?? "null"}, total_record_bytes=${offsets.total_record_bytes ?? "n/a"}, total_payload_bytes=${offsets.total_payload_bytes ?? "n/a"}, min_record_length=${offsets.min_record_length ?? "null"}, max_record_length=${offsets.max_record_length ?? "null"}`,
);
if (wacz) {
  report.push(`- WACZ version: \`${wacz.wacz_version}\`; title: ${wacz.title ?? "n/a"}`);
  report.push(
    `- WACZ entries: ${wacz.entry_count}; resources: ${wacz.resource_count}; pages: ${wacz.page_count}; CDXJ entries: ${wacz.cdxj_entry_count}; range-verified records: ${wacz.range_verified_records}`,
  );
  report.push(`- Archive paths: ${(wacz.archive_paths ?? []).map((entry) => `\`${entry}\``).join(", ")}`);
  report.push(`- Index paths: ${(wacz.index_paths ?? []).map((entry) => `\`${entry}\``).join(", ")}`);
  report.push(`- Datapackage digest: \`${wacz.datapackage_digest}\``);
}
report.push("");
report.push("## 4. Validate summary");
report.push("");
report.push(`- Valid: \`${vdata.valid ?? "n/a"}\`; mode: \`${vdata.mode ?? "n/a"}\``);
report.push(`- Records: ${vdata.record_count ?? "n/a"}; errors: ${vdata.error_count ?? "n/a"}; warnings: ${vdata.warning_count ?? "n/a"}`);
if (vdata.wacz_verified !== undefined) {
  report.push(`- WACZ verified: \`${vdata.wacz_verified}\` (version \`${vdata.wacz_version ?? "n/a"}\`)`);
}
if (typeof vdata.error === "string") {
  report.push(`- Error: ${vdata.error}`);
}
report.push(renderDiagnostics(vdata.diagnostics));
report.push("");
report.push("## 5. Verdict");
report.push("");
if (verdict === "PASS") {
  report.push(
    `PASS — \`inspect_archive\` summarized the archive (${data.format}, ${data.records} records) and \`validate_archive\` confirmed it is valid in \`${vdata.mode}\` mode with ${vdata.error_count} errors and ${vdata.warning_count} warnings. The archive is identified by \`${inspect.provenance.archive_id}\` and was processed by \`moon-warc\` ${inspect.provenance.engine_version} (exit code ${inspect.provenance.exit_code} / ${validate.provenance.exit_code}).`,
  );
} else {
  report.push(
    `FAIL — inspect status \`${inspect?.status ?? "error"}\`, validate status \`${validate?.status ?? "error"}\`. Errors: ${JSON.stringify([...(inspect?.errors ?? []), ...(validate?.errors ?? [])])}`,
  );
}
report.push("");
report.push("## Appendix A — Raw structured result: inspect_archive");
report.push("");
report.push("```json");
report.push(JSON.stringify(inspect, null, 2));
report.push("```");
report.push("");
report.push("## Appendix B — Raw structured result: validate_archive");
report.push("");
report.push("```json");
report.push(JSON.stringify(validate, null, 2));
report.push("```");
report.push("");

const markdown = report.join("\n");
if (outFile) {
  writeFileSync(path.resolve(outFile), markdown);
}
process.stdout.write(markdown);
process.exit(verdict === "PASS" ? 0 : 1);
