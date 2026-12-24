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

const tmp = makeTempDir("moon-warc-mcp-matrix-");
const plain = path.join(tmp.dir, "plain.txt");
const fakeWarc = path.join(tmp.dir, "fake.warc");
const truncPrefix = path.join(tmp.dir, "trunc-prefix.warc");
const subdir = path.join(tmp.dir, "subdir");
writeFileSync(plain, "not an archive\n");
writeFileSync(fakeWarc, "not an archive\n");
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
};

const cases = [
  { case: "missing file", tool: "inspect_archive", args: { path: path.join(tmp.dir, "missing.warc") } },
  { case: "missing file", tool: "validate_archive", args: { path: path.join(tmp.dir, "missing.warc") } },
  { case: "non-archive file", tool: "inspect_archive", args: { path: plain } },
  { case: "non-archive file", tool: "validate_archive", args: { path: plain } },
  { case: "corrupt WARC", tool: "inspect_archive", args: { path: fakeWarc } },
  { case: "corrupt WARC", tool: "validate_archive", args: { path: fakeWarc } },
  { case: "truncated archive prefix (strict)", tool: "validate_archive", args: { path: truncPrefix } },
  { case: "truncated archive prefix (compat)", tool: "validate_archive", args: { path: truncPrefix, mode: "compat" } },
  { case: "directory path", tool: "inspect_archive", args: { path: subdir } },
  { case: "schema: unknown key", tool: "inspect_archive", args: { path: SAMPLE_WACZ, extra: true } },
  { case: "schema: invalid mode", tool: "validate_archive", args: { path: SAMPLE_WACZ, mode: "lenient" } },
  { case: "schema: missing path", tool: "inspect_archive", args: {} },
  { case: "CLI timeout", tool: "inspect_archive", args: { path: SAMPLE_WACZ }, env: { MOON_WARC_BIN: scripts.slow, MOON_WARC_MCP_TIMEOUT_MS: "300" } },
  { case: "CLI output too large", tool: "inspect_archive", args: { path: SAMPLE_WACZ }, env: { MOON_WARC_BIN: scripts.noisy, MOON_WARC_MCP_MAX_OUTPUT_BYTES: "100" } },
  { case: "CLI invalid JSON output", tool: "inspect_archive", args: { path: SAMPLE_WACZ }, env: { MOON_WARC_BIN: scripts.badjson } },
  { case: "CLI non-zero exit", tool: "inspect_archive", args: { path: SAMPLE_WACZ }, env: { MOON_WARC_BIN: scripts.exit3 } },
  { case: "engine unavailable", tool: "inspect_archive", args: { path: SAMPLE_WACZ }, env: { MOON_WARC_BIN: path.join(tmp.dir, "no-such-engine") } },
];

const rows = [];
for (const entry of cases) {
  const host = await connectSdkHost({ env: entry.env ?? {} });
  try {
    const response = await host.call(entry.tool, entry.args);
    const sc = response.structuredContent;
    rows.push({
      case: entry.case,
      tool: entry.tool,
      arguments: entry.args,
      isError: response.isError === true,
      status: sc?.status ?? null,
      error_code: sc?.errors?.[0]?.code ?? (response.isError ? "SCHEMA_VALIDATION_ERROR" : null),
      error_source: sc?.errors?.[0]?.source ?? null,
      exit_code: sc?.provenance?.exit_code ?? null,
      warning_codes: (sc?.warnings ?? []).map((warning) => warning.code),
      message: sc?.errors?.[0]?.message ?? response.content?.[0]?.text ?? null,
    });
  } finally {
    await host.close();
  }
}

tmp.cleanup();
const output = {
  generated_at: new Date().toISOString(),
  host: "official-sdk-client",
  cases: rows,
};
const json = JSON.stringify(output, null, 2);
if (outFile) {
  writeFileSync(path.resolve(outFile), `${json}\n`);
}
process.stdout.write(`${json}\n`);
