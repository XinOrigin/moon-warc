#!/usr/bin/env node
import { chmodSync, mkdirSync, readFileSync, writeFileSync } from "node:fs";
import path from "node:path";
import { connectSdkHost, makeTempDir, SAMPLE_WACZ, SAMPLE_WARC } from "../tests/helpers.mjs";

const args = process.argv.slice(2);
let outFile = null;
for (let i = 0; i < args.length; i += 1) {
  if (args[i] === "--out") {
    outFile = args[i + 1];
    i += 1;
  }
}

const EXPECTED_TOOLS = [
  "analyze_corpus_quality",
  "cancel_job",
  "compare_snapshots",
  "deduplicate_corpus",
  "export_dataset",
  "extract_content",
  "get_job_status",
  "get_snapshot",
  "inspect_archive",
  "register_archive",
  "search_snapshots",
  "validate_archive",
];

const tmp = makeTempDir("moon-warc-mcp-matrix-");
const plain = path.join(tmp.dir, "plain.txt");
const corruptWarc = path.join(tmp.dir, "corrupt.warc");
const truncPrefix = path.join(tmp.dir, "trunc-prefix.warc");
const subdir = path.join(tmp.dir, "subdir");
const missing = path.join(tmp.dir, "missing.warc");
writeFileSync(plain, "not an archive\n");
writeFileSync(
  corruptWarc,
  "WARC/1.0\r\nWARC-Type: warcinfo\r\nContent-Length: 100\r\n\r\nshort",
);
writeFileSync(truncPrefix, readFileSync(SAMPLE_WARC).subarray(0, 900));
mkdirSync(subdir);

function writeScript(name, body) {
  const file = path.join(tmp.dir, name);
  writeFileSync(file, `#!/bin/sh\nif [ "$1" = "--version" ]; then echo 'moon-warc 0.0.0-fake'; exit 0; fi\n${body}\n`);
  chmodSync(file, 0o755);
  return file;
}
const scripts = {
  slow: writeScript("slow.sh", "sleep 5\necho '{}'"),
  noisy: writeScript("noisy.sh", "head -c 5000 /dev/zero | tr '\\0' 'x'\necho\nexit 0"),
  badjson: writeScript("badjson.sh", "echo 'not json at all'\nexit 0"),
  exit3: writeScript("exit3.sh", "echo 'boom from fake engine' >&2\nexit 3"),
  usage2: writeScript("usage2.sh", "echo 'error: --strict and --compat are mutually exclusive' >&2\nexit 2"),
};

const unknownArchiveId = `arc_${"0".repeat(26)}`;
const unknownArtifactId = `art_${"0".repeat(26)}`;
const unknownJobId = `job_${"0".repeat(26)}`;
const unknownSnapshotId = `snap_${"0".repeat(26)}`;

async function registerPath(host, filePath) {
  const response = await host.call("register_archive", {
    source: { kind: "path", path: filePath },
  });
  if (response.isError) {
    throw new Error(`register_archive failed for ${filePath}: ${response.content?.[0]?.text ?? JSON.stringify(response)}`);
  }
  return response.structuredContent.result.archive_id;
}

const cases = [
  {
    case: "register: missing file",
    tool: "register_archive",
    args: { source: { kind: "path", path: missing } },
    expect: { isError: true, error_code: "E_PATH_NOT_FOUND", error_source: "mcp" },
  },
  {
    case: "register: non-archive file",
    tool: "register_archive",
    args: { source: { kind: "path", path: plain } },
    expect: { isError: true, error_code: "E_UNSUPPORTED_FORMAT", error_source: "mcp" },
  },
  {
    case: "register: directory path",
    tool: "register_archive",
    args: { source: { kind: "path", path: subdir } },
    expect: { isError: true, error_code: "E_PATH_NOT_FOUND", error_source: "mcp" },
  },
  {
    case: "register: format_hint mismatch",
    tool: "register_archive",
    args: { source: { kind: "path", path: SAMPLE_WACZ }, format_hint: "warc" },
    expect: { isError: true, error_code: "E_UNSUPPORTED_FORMAT", error_source: "mcp" },
  },
  {
    case: "register: schema unknown key",
    tool: "register_archive",
    args: { source: { kind: "path", path: SAMPLE_WACZ }, extra: true },
    expect: { isError: true, error_code: "E_INVALID_ARGUMENT", error_source: "mcp" },
  },
  {
    case: "register: schema missing source",
    tool: "register_archive",
    args: {},
    expect: { isError: true, error_code: "E_INVALID_ARGUMENT", error_source: "mcp" },
  },
  {
    case: "register: schema empty path",
    tool: "register_archive",
    args: { source: { kind: "path", path: "" } },
    expect: { isError: true, error_code: "E_INVALID_ARGUMENT", error_source: "mcp" },
  },
  {
    case: "register: schema identity field",
    tool: "register_archive",
    args: { source: { kind: "path", path: SAMPLE_WACZ }, tenant_id: "ignored" },
    expect: { isError: true, error_code: "E_INVALID_ARGUMENT", error_source: "mcp" },
  },
  {
    case: "inspect: corrupt WARC",
    tool: "inspect_archive",
    args: async (host) => ({ archive_id: await registerPath(host, corruptWarc) }),
    expect: { isError: true, error_code: "E_ARCHIVE_CORRUPT", error_source: "cli" },
  },
  {
    case: "validate: corrupt WARC",
    tool: "validate_archive",
    args: async (host) => ({ archive_id: await registerPath(host, corruptWarc) }),
    expect: { isError: false, valid: false, diagnostic: "TRUNCATED_ARCHIVE" },
  },
  {
    case: "validate: truncated prefix (strict)",
    tool: "validate_archive",
    args: async (host) => ({ archive_id: await registerPath(host, truncPrefix), mode: "strict" }),
    expect: { isError: false, valid: false, diagnostic: "TRUNCATED_ARCHIVE" },
  },
  {
    case: "validate: truncated prefix (compat)",
    tool: "validate_archive",
    args: async (host) => ({ archive_id: await registerPath(host, truncPrefix), mode: "compat" }),
    expect: { isError: false, valid: true, diagnostic: "TRUNCATED_ARCHIVE" },
  },
  {
    case: "inspect: schema unknown key",
    tool: "inspect_archive",
    args: async (host) => ({ archive_id: await registerPath(host, SAMPLE_WACZ), extra: true }),
    expect: { isError: true, error_code: "E_INVALID_ARGUMENT", error_source: "mcp" },
  },
  {
    case: "inspect: schema missing archive_id",
    tool: "inspect_archive",
    args: {},
    expect: { isError: true, error_code: "E_INVALID_ARGUMENT", error_source: "mcp" },
  },
  {
    case: "validate: schema invalid mode",
    tool: "validate_archive",
    args: async (host) => ({ archive_id: await registerPath(host, SAMPLE_WACZ), mode: "lenient" }),
    expect: { isError: true, error_code: "E_INVALID_ARGUMENT", error_source: "mcp" },
  },
  {
    case: "inspect: unknown archive",
    tool: "inspect_archive",
    args: { archive_id: unknownArchiveId },
    expect: { isError: true, error_code: "E_NOT_FOUND", error_source: "mcp" },
  },
  {
    case: "validate: unknown archive",
    tool: "validate_archive",
    args: { archive_id: unknownArchiveId },
    expect: { isError: true, error_code: "E_NOT_FOUND", error_source: "mcp" },
  },
  {
    case: "search: unknown archive",
    tool: "search_snapshots",
    args: { archive_id: unknownArchiveId },
    expect: { isError: true, error_code: "E_NOT_FOUND", error_source: "mcp" },
  },
  {
    case: "search: schema invalid timestamp filter",
    tool: "search_snapshots",
    args: async (host) => ({ archive_id: await registerPath(host, SAMPLE_WACZ), from: "2026-01-01" }),
    expect: { isError: true, error_code: "E_INVALID_ARGUMENT", error_source: "mcp" },
  },
  {
    case: "search: malformed cursor",
    tool: "search_snapshots",
    args: async (host) => ({ archive_id: await registerPath(host, SAMPLE_WACZ), cursor: "not-a-cursor" }),
    expect: { isError: true, error_code: "E_INVALID_ARGUMENT", error_source: "mcp" },
  },
  {
    case: "get_snapshot: both selectors",
    tool: "get_snapshot",
    args: async (host) => ({
      archive_id: await registerPath(host, SAMPLE_WACZ),
      snapshot_id: unknownSnapshotId,
      url: "https://example.org/",
    }),
    expect: { isError: true, error_code: "E_INVALID_ARGUMENT", error_source: "mcp" },
  },
  {
    case: "get_snapshot: unknown archive",
    tool: "get_snapshot",
    args: { archive_id: unknownArchiveId, url: "https://example.org/" },
    expect: { isError: true, error_code: "E_NOT_FOUND", error_source: "mcp" },
  },
  {
    case: "get_snapshot: unknown snapshot_id",
    tool: "get_snapshot",
    args: async (host) => ({
      archive_id: await registerPath(host, SAMPLE_WACZ),
      snapshot_id: unknownSnapshotId,
    }),
    expect: { isError: true, error_code: "E_NOT_FOUND", error_source: "mcp" },
  },
  {
    case: "compare: unknown archive",
    tool: "compare_snapshots",
    args: {
      left: { archive_id: unknownArchiveId, url: "https://example.org/" },
      right: { archive_id: unknownArchiveId, url: "https://example.org/" },
    },
    expect: { isError: true, error_code: "E_NOT_FOUND", error_source: "mcp" },
  },
  {
    case: "compare: schema missing right",
    tool: "compare_snapshots",
    args: { left: { archive_id: unknownArchiveId, url: "https://example.org/" } },
    expect: { isError: true, error_code: "E_INVALID_ARGUMENT", error_source: "mcp" },
  },
  {
    case: "extract: unknown archive",
    tool: "extract_content",
    args: { archive_id: unknownArchiveId },
    expect: { isError: true, error_code: "E_NOT_FOUND", error_source: "mcp" },
  },
  {
    case: "quality: unknown archive",
    tool: "analyze_corpus_quality",
    args: { archive_id: unknownArchiveId },
    expect: { isError: true, error_code: "E_NOT_FOUND", error_source: "mcp" },
  },
  {
    case: "dedup: unknown artifact",
    tool: "deduplicate_corpus",
    args: { corpus_artifact_id: unknownArtifactId },
    expect: { isError: true, error_code: "E_NOT_FOUND", error_source: "mcp" },
  },
  {
    case: "export: unknown artifact",
    tool: "export_dataset",
    args: { corpus_artifact_id: unknownArtifactId },
    expect: { isError: true, error_code: "E_NOT_FOUND", error_source: "mcp" },
  },
  {
    case: "job status: unknown job",
    tool: "get_job_status",
    args: { job_id: unknownJobId },
    expect: { isError: true, error_code: "E_NOT_FOUND", error_source: "mcp" },
  },
  {
    case: "cancel: unknown job",
    tool: "cancel_job",
    args: { job_id: unknownJobId },
    expect: { isError: true, error_code: "E_NOT_FOUND", error_source: "mcp" },
  },
  {
    case: "CLI timeout",
    tool: "inspect_archive",
    args: async (host) => ({ archive_id: await registerPath(host, SAMPLE_WACZ) }),
    env: { MOON_WARC_BIN: scripts.slow, MOON_WARC_MCP_TIMEOUT_MS: "300" },
    expect: { isError: true, error_code: "E_BUDGET_EXCEEDED", error_source: "mcp" },
  },
  {
    case: "CLI output too large",
    tool: "inspect_archive",
    args: async (host) => ({ archive_id: await registerPath(host, SAMPLE_WACZ) }),
    env: { MOON_WARC_BIN: scripts.noisy, MOON_WARC_MCP_MAX_OUTPUT_BYTES: "100" },
    expect: { isError: true, error_code: "E_LIMIT_EXCEEDED", error_source: "mcp" },
  },
  {
    case: "CLI invalid JSON output",
    tool: "inspect_archive",
    args: async (host) => ({ archive_id: await registerPath(host, SAMPLE_WACZ) }),
    env: { MOON_WARC_BIN: scripts.badjson },
    expect: { isError: true, error_code: "E_ADAPTER_ERROR", error_source: "cli" },
  },
  {
    case: "CLI non-zero exit",
    tool: "inspect_archive",
    args: async (host) => ({ archive_id: await registerPath(host, SAMPLE_WACZ) }),
    env: { MOON_WARC_BIN: scripts.exit3 },
    expect: { isError: true, error_code: "E_ADAPTER_ERROR", error_source: "cli" },
  },
  {
    case: "CLI usage error exit 2",
    tool: "inspect_archive",
    args: async (host) => ({ archive_id: await registerPath(host, SAMPLE_WACZ) }),
    env: { MOON_WARC_BIN: scripts.usage2 },
    expect: { isError: true, error_code: "E_INVALID_ARGUMENT", error_source: "cli" },
  },
  {
    case: "engine unavailable",
    tool: "inspect_archive",
    args: async (host) => ({ archive_id: await registerPath(host, SAMPLE_WACZ) }),
    env: { MOON_WARC_BIN: path.join(tmp.dir, "no-such-engine") },
    expect: { isError: true, error_code: "E_ADAPTER_ERROR", error_source: "mcp" },
  },
];

const failures = [];
const rows = [];

{
  const host = await connectSdkHost();
  try {
    const listed = await host.client.listTools();
    const names = listed.tools.map((tool) => tool.name).sort();
    if (JSON.stringify(names) !== JSON.stringify(EXPECTED_TOOLS)) {
      failures.push({
        case: "tools/list contract",
        tool: "tools/list",
        mismatches: [`expected ${EXPECTED_TOOLS.length} tools, got ${names.length}: ${names.join(",")}`],
      });
    }
  } finally {
    await host.close();
  }
}

for (const entry of cases) {
  const host = await connectSdkHost({ env: entry.env ?? {} });
  try {
    const resolvedArgs = typeof entry.args === "function" ? await entry.args(host) : entry.args;
    const response = await host.call(entry.tool, resolvedArgs);
    const sc = response.structuredContent;
    const row = {
      case: entry.case,
      tool: entry.tool,
      arguments: resolvedArgs,
      isError: response.isError === true,
      ok: sc?.ok ?? null,
      status: sc?.status ?? null,
      error_code: sc?.error?.code ?? null,
      error_source: sc?.error ? (sc?.provenance?.content_trust === "untrusted" ? "cli" : "mcp") : null,
      error_details: sc?.error?.details ?? null,
      result_valid: sc?.result?.valid ?? null,
      diagnostics: sc?.result?.diagnostics?.map((diagnostic) => diagnostic.code) ?? null,
      warning_codes: (sc?.warnings ?? []).map((warning) => warning.code),
      message: sc?.error?.message ?? response.content?.[0]?.text ?? null,
    };
    rows.push(row);
    const mismatches = [];
    if (entry.expect.isError !== undefined && row.isError !== entry.expect.isError) {
      mismatches.push(`isError expected ${entry.expect.isError}, got ${row.isError}`);
    }
    if (entry.expect.error_code !== undefined && row.error_code !== entry.expect.error_code) {
      mismatches.push(`error_code expected ${entry.expect.error_code}, got ${row.error_code}`);
    }
    if (entry.expect.error_source !== undefined && row.error_source !== entry.expect.error_source) {
      mismatches.push(`error_source expected ${entry.expect.error_source}, got ${row.error_source}`);
    }
    if (entry.expect.valid !== undefined && row.result_valid !== entry.expect.valid) {
      mismatches.push(`result.valid expected ${entry.expect.valid}, got ${row.result_valid}`);
    }
    if (entry.expect.diagnostic !== undefined && !(row.diagnostics ?? []).includes(entry.expect.diagnostic)) {
      mismatches.push(`diagnostic ${entry.expect.diagnostic} missing from ${JSON.stringify(row.diagnostics)}`);
    }
    if (mismatches.length > 0) {
      failures.push({ case: entry.case, tool: entry.tool, mismatches });
    }
  } catch (err) {
    failures.push({
      case: entry.case,
      tool: entry.tool,
      error: err instanceof Error ? err.message : String(err),
    });
  } finally {
    await host.close();
  }
}

tmp.cleanup();
const output = {
  generated_at: new Date().toISOString(),
  host: "official-sdk-client",
  tool_count: EXPECTED_TOOLS.length,
  cases: rows,
  failures,
  ok: failures.length === 0,
};
const json = JSON.stringify(output, null, 2);
if (outFile) {
  writeFileSync(path.resolve(outFile), `${json}\n`);
}
process.stdout.write(`${json}\n`);
if (failures.length > 0) {
  process.exitCode = 1;
}
