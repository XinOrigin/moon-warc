import assert from "node:assert/strict";
import { existsSync, mkdirSync, readFileSync, writeFileSync } from "node:fs";
import os from "node:os";
import path from "node:path";
import { after, before, test } from "node:test";
import { ERROR_CODES } from "../dist/errors.js";
import { TOOL_ERROR_CODES } from "../dist/tools/registry.js";
import { parseToolErrorLists, parseToolNames } from "../scripts/acceptance-docs.mjs";
import {
  connectSdkHost,
  makeTempDir,
  registerArchive,
  REPO_ROOT,
  SAMPLE_WACZ,
  SAMPLE_WARC,
  SAMPLE_WARC_GZ,
  sha256File,
} from "./helpers.mjs";

let host;
let tmp;

function parseToolTable() {
  const text = readFileSync(path.join(REPO_ROOT, "docs", "mcp", "tools.md"), "utf8");
  const start = text.indexOf("## 1. Tool list and annotations");
  const end = text.indexOf("## 2. Common envelope and definitions");
  assert.ok(start >= 0 && end > start, "docs/mcp/tools.md §1 tool table not found");
  const rows = [];
  for (const line of text.slice(start, end).split(/\r?\n/)) {
    const match =
      /^\|\s*\d+\s*\|\s*`([a-z_]+)`\s*\|\s*([^|]+?)\s*\|\s*`[^`]+`\s*\|\s*[^|]+?\s*\|\s*`(true|false)`\s*\|\s*`(true|false)`\s*\|\s*`(true|false)`\s*\|\s*`(true|false)`\s*\|$/.exec(
        line,
      );
    if (!match) {
      continue;
    }
    rows.push({
      name: match[1],
      title: match[2].trim(),
      annotations: {
        readOnlyHint: match[3] === "true",
        destructiveHint: match[4] === "true",
        idempotentHint: match[5] === "true",
        openWorldHint: match[6] === "true",
      },
    });
  }
  return rows;
}

before(async () => {
  tmp = makeTempDir();
  host = await connectSdkHost();
  writeFileSync(path.join(tmp.dir, "plain.txt"), "not an archive\n");
  writeFileSync(
    path.join(tmp.dir, "trunc.warc"),
    "WARC/1.0\r\nWARC-Type: warcinfo\r\nContent-Length: 100\r\n\r\nshort",
  );
  const sample = readFileSync(SAMPLE_WARC);
  writeFileSync(path.join(tmp.dir, "trunc-prefix.warc"), sample.subarray(0, 900));
  mkdirSync(path.join(tmp.dir, "subdir"));
});

after(async () => {
  await host?.close();
  tmp?.cleanup();
});

test("tools/list exposes strict input schemas and output schemas", async () => {
  const { tools } = await host.client.listTools();
  assert.deepEqual(
    tools.map((tool) => tool.name).sort(),
    [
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
    ],
  );

  for (const tool of tools) {
    assert.ok(tool.outputSchema, tool.name);
    assert.equal(tool.inputSchema.$schema, "https://json-schema.org/draft/2020-12/schema", tool.name);
    assert.equal(tool.outputSchema.$schema, "https://json-schema.org/draft/2020-12/schema", tool.name);
    assert.equal(tool.outputSchema.oneOf.length, 2, tool.name);
    const [success, failure] = tool.outputSchema.oneOf;
    assert.deepEqual(success.required, ["ok", "status", "result", "job", "provenance", "warnings"], tool.name);
    assert.equal(success.additionalProperties, false, tool.name);
    assert.deepEqual(success.properties.ok, { const: true }, tool.name);
    assert.equal(success.allOf.length, 2, tool.name);
    assert.deepEqual(failure.required, ["ok", "error", "provenance"], tool.name);
    assert.equal(failure.additionalProperties, false, tool.name);
    assert.deepEqual(failure.properties.ok, { const: false }, tool.name);
  }

  const compareTool = tools.find((tool) => tool.name === "compare_snapshots");
  assert.ok(compareTool);
  for (const side of ["left", "right"]) {
    assert.deepEqual(compareTool.inputSchema.properties[side].oneOf, [
      { required: ["snapshot_id"] },
      { required: ["url"] },
    ]);
  }
  assert.equal(compareTool.inputSchema.properties.mode.default, "auto");
  const compareResult = compareTool.outputSchema.oneOf[0].properties.result.anyOf[0];
  assert.deepEqual(compareResult.properties.metadata_diff.properties.changed.items.required, [
    "field",
    "left",
    "right",
  ]);
  assert.equal(compareResult.properties.left.properties.timestamp.pattern, "^[0-9]{4,17}$");
  assert.equal(compareResult.properties.right.properties.timestamp.pattern, "^[0-9]{4,17}$");

  const exportTool = tools.find((tool) => tool.name === "export_dataset");
  assert.ok(exportTool);
  assert.equal(exportTool.inputSchema.properties.fields.uniqueItems, true);
  assert.deepEqual(exportTool.inputSchema.properties.split_bytes.type, ["integer", "null"]);
  assert.equal(exportTool.inputSchema.properties.format.default, "jsonl.gz");

  const snapshotTool = tools.find((tool) => tool.name === "get_snapshot");
  assert.ok(snapshotTool);
  assert.equal(snapshotTool.inputSchema.properties.max_body_bytes.default, 131072);
  assert.deepEqual(snapshotTool.inputSchema.oneOf, [
    { required: ["snapshot_id"] },
    { required: ["url"] },
  ]);
  const snapshotResult = snapshotTool.outputSchema.oneOf[0].properties.result.anyOf[0];
  assert.equal(snapshotResult.properties.offset.minimum, 0);
  assert.equal(snapshotResult.properties.length.minimum, 0);
  assert.equal(snapshotResult.properties.headers.maxProperties, 64);
  assert.equal(snapshotResult.properties.timestamp.pattern, "^[0-9]{4,17}$");

  const register = tools.find((tool) => tool.name === "register_archive");
  assert.ok(register);
  assert.equal(register.inputSchema.type, "object");
  assert.equal(register.inputSchema.additionalProperties, false);
  assert.deepEqual(register.inputSchema.required, ["source"]);
  assert.ok(Array.isArray(register.inputSchema.properties.source.oneOf));
  assert.equal(register.inputSchema.properties.visibility.default, "private");
  assert.equal(register.inputSchema.properties.metadata.maxProperties, 32);
  assert.equal(register.annotations.readOnlyHint, false);
  assert.equal(register.annotations.openWorldHint, true);
  assert.ok(register.outputSchema);

  const quality = tools.find((tool) => tool.name === "analyze_corpus_quality");
  assert.ok(quality);
  assert.deepEqual(quality.inputSchema.oneOf, [
    { required: ["archive_id"] },
    { required: ["corpus_artifact_id"] },
  ]);

  const inspect = tools.find((tool) => tool.name === "inspect_archive");
  assert.ok(inspect);
  assert.equal(inspect.inputSchema.type, "object");
  assert.equal(inspect.inputSchema.additionalProperties, false);
  assert.deepEqual(inspect.inputSchema.required, ["archive_id"]);
  assert.deepEqual(Object.keys(inspect.inputSchema.properties).sort(), ["archive_id", "include_wacz"]);
  assert.equal(inspect.inputSchema.properties.archive_id.type, "string");
  assert.equal(inspect.annotations.readOnlyHint, true);
  assert.equal(inspect.annotations.destructiveHint, false);
  assert.ok(inspect.outputSchema);

  const validate = tools.find((tool) => tool.name === "validate_archive");
  assert.ok(validate);
  assert.equal(validate.inputSchema.additionalProperties, false);
  assert.deepEqual(validate.inputSchema.required, ["archive_id"]);
  assert.deepEqual(validate.inputSchema.properties.mode.enum, ["strict", "compat"]);
  assert.equal(validate.annotations.readOnlyHint, false);
  assert.equal(validate.annotations.idempotentHint, true);
  assert.ok(validate.outputSchema);

  const search = tools.find((tool) => tool.name === "search_snapshots");
  assert.ok(search);
  assert.equal(search.inputSchema.additionalProperties, false);
  assert.deepEqual(search.inputSchema.properties.sort.enum, ["surt_time", "time_asc", "time_desc"]);
  assert.equal(search.annotations.readOnlyHint, true);
  const searchResult = search.outputSchema.oneOf[0].properties.result.anyOf[0];
  assert.equal(searchResult.properties.items.items.properties.timestamp.pattern, "^[0-9]{4,17}$");

  const get = tools.find((tool) => tool.name === "get_snapshot");
  assert.ok(get);
  assert.equal(get.inputSchema.additionalProperties, false);
  assert.deepEqual(get.inputSchema.properties.body_encoding.enum, ["auto", "utf8", "base64"]);

  const compare = tools.find((tool) => tool.name === "compare_snapshots");
  assert.ok(compare);
  assert.equal(compare.inputSchema.additionalProperties, false);
  assert.deepEqual(compare.inputSchema.required, ["left", "right"]);
});

test("tools/list names, titles, and annotations match docs/mcp/tools.md", async () => {
  const { tools } = await host.client.listTools();
  const documented = parseToolTable();
  assert.equal(documented.length, 12);
  assert.deepEqual(parseToolNames(), documented.map((row) => row.name));
  assert.deepEqual(tools.map((tool) => tool.name).sort(), documented.map((row) => row.name).sort());
  const byName = new Map(tools.map((tool) => [tool.name, tool]));
  for (const row of documented) {
    const tool = byName.get(row.name);
    assert.ok(tool, `missing tool ${row.name}`);
    assert.equal(tool.title, row.title, `${row.name} title`);
    assert.equal(tool.annotations.title, row.title, `${row.name} annotations.title`);
    for (const key of ["readOnlyHint", "destructiveHint", "idempotentHint", "openWorldHint"]) {
      assert.equal(tool.annotations[key], row.annotations[key], `${row.name} ${key}`);
    }
    assert.ok(typeof tool.description === "string" && tool.description.trim().length > 0, `${row.name} description`);
    assert.match(tool.description, /untrusted data/i, `${row.name} description must state the untrusted content rule`);
  }
});

test("declared tool error codes match docs/mcp/tools.md Errors lines", () => {
  const documented = parseToolErrorLists();
  const names = parseToolNames();
  assert.equal(names.length, 12);
  assert.deepEqual(Object.keys(TOOL_ERROR_CODES).sort(), [...names].sort());
  const taxonomy = new Set(ERROR_CODES);
  for (const name of names) {
    const declared = [...TOOL_ERROR_CODES[name]].sort();
    const expected = [...(documented[name] ?? [])].sort();
    assert.ok(expected.length > 0, `${name} has no documented Errors line`);
    for (const code of declared) {
      assert.ok(taxonomy.has(code), `${name} declares unknown error code ${code}`);
    }
    assert.deepEqual(declared, expected, `${name} declared error codes must match docs/mcp/tools.md`);
  }
});

test("inspect_archive on the real WACZ sample returns summary and provenance", async () => {
  const record = await registerArchive(host, SAMPLE_WACZ);
  const res = await host.call("inspect_archive", { archive_id: record.archive_id });
  assert.equal(res.isError, false);
  const sc = res.structuredContent;
  assert.equal(sc.ok, true);
  assert.equal(sc.result.archive_id, record.archive_id);
  assert.equal(sc.result.format, "wacz");
  assert.equal(sc.result.records, 5);
  assert.equal(sc.result.wacz.wacz_version, "1.1.1");
  assert.equal(sc.result.wacz.entry_count, 5);
  assert.equal(sc.result.wacz.range_verified_records, 4);
  assert.equal(sc.result.wacz.lists_truncated, false);
  assert.equal(sc.warnings.length, 0);
  assert.equal(sc.ok, true);
  assert.equal(sc.status, "completed");
  assert.equal(sc.job, null);

  const expectedSha = sha256File(SAMPLE_WACZ);

  const prov = sc.provenance;
  assert.equal(prov.schema, "moon-warc.provenance/1");
  assert.equal(prov.tool_version, "0.9.0");
  assert.equal(prov.contract_version, "moon-warc.mcp/1");
  assert.equal(prov.engine_version, "0.9.0");
  assert.equal(prov.moon_warc_version, "0.9.0");
  assert.equal(prov.adapter, "cli");
  assert.match(prov.request_id, /^req_[0-9A-HJKMNP-TV-Z]{26}$/);
  assert.equal(prov.tenant_id, "local");
  assert.equal(prov.agent_id, "local");
  assert.equal(prov.archive_id, record.archive_id);
  assert.equal(prov.archive_sha256, `sha256:${expectedSha}`);
  assert.match(prov.inputs_hash, /^sha256:[0-9a-f]{64}$/);
  assert.ok(prov.generated_at);
  assert.equal(prov.content_trust, "untrusted");

  const textPayload = JSON.parse(res.content[0].text);
  assert.deepEqual(textPayload, sc);
});

test("validate_archive on the real WACZ sample returns a valid verdict", async () => {
  const record = await registerArchive(host, SAMPLE_WACZ);
  const res = await host.call("validate_archive", { archive_id: record.archive_id });
  assert.equal(res.isError, false);
  const sc = res.structuredContent;
  assert.equal(sc.ok, true);
  assert.equal(sc.result.valid, true);
  assert.equal(sc.result.mode, "strict");
  assert.equal(sc.result.format, "wacz");
  assert.equal(sc.result.record_count, 5);
  assert.equal(sc.result.error_count, 0);
  assert.equal(sc.result.warning_count, 0);
  assert.equal(sc.result.wacz_verified, true);
  assert.equal(sc.result.wacz_version, "1.1.1");
  assert.deepEqual(sc.result.diagnostics, []);
  assert.equal(sc.result.artifact, null);
  assert.deepEqual(sc.warnings, []);
  assert.equal(sc.status, "completed");
  assert.equal(sc.job, null);
  assert.match(sc.provenance.job_id, /^job_[0-9A-HJKMNP-TV-Z]{26}$/);
  assert.equal(sc.provenance.archive_id, record.archive_id);
  assert.equal(sc.provenance.archive_sha256, record.sha256);
  assert.equal(sc.provenance.content_trust, "untrusted");
});

test("inspect_archive and validate_archive work on real WARC and WARC.GZ samples", async () => {
  for (const [sample, expectedFormat] of [
    [SAMPLE_WARC, "warc"],
    [SAMPLE_WARC_GZ, "warc.gz"],
  ]) {
    const record = await registerArchive(host, sample);
    assert.equal(record.format, expectedFormat);
    const inspect = await host.call("inspect_archive", { archive_id: record.archive_id });
    assert.equal(inspect.isError, false);
    assert.equal(inspect.structuredContent.ok, true);
    assert.equal(inspect.structuredContent.result.format, expectedFormat);
    assert.equal(inspect.structuredContent.result.records, 4);

    const validate = await host.call("validate_archive", { archive_id: record.archive_id });
    assert.equal(validate.isError, false);
    assert.equal(validate.structuredContent.ok, true);
    assert.equal(validate.structuredContent.result.valid, true);
    assert.equal(validate.structuredContent.result.record_count, 4);
  }
});

test("validate_archive strict vs compat on a truncated archive prefix", async () => {
  const truncated = path.join(tmp.dir, "trunc-prefix.warc");
  const record = await registerArchive(host, truncated);

  const strict = await host.call("validate_archive", { archive_id: record.archive_id });
  assert.equal(strict.isError, false);
  assert.equal(strict.structuredContent.ok, true);
  assert.equal(strict.structuredContent.result.valid, false);
  assert.equal(strict.structuredContent.result.mode, "strict");
  assert.equal(strict.structuredContent.result.error_count, 1);
  assert.equal(strict.structuredContent.result.diagnostics.length, 1);
  assert.equal(strict.structuredContent.result.diagnostics[0].code, "TRUNCATED_ARCHIVE");
  assert.equal(strict.structuredContent.result.diagnostics[0].severity, "error");
  assert.equal(strict.structuredContent.result.diagnostics[0].record_index, -1);
    assert.equal(strict.structuredContent.ok, true);

  const compat = await host.call("validate_archive", { archive_id: record.archive_id, mode: "compat" });
  assert.equal(compat.isError, false);
  assert.equal(compat.structuredContent.ok, true);
  assert.equal(compat.structuredContent.result.valid, true);
  assert.equal(compat.structuredContent.result.mode, "compat");
  assert.equal(compat.structuredContent.result.warning_count, 2);
  const codes = compat.structuredContent.result.diagnostics.map((diag) => diag.code);
  assert.ok(codes.includes("TRUNCATED_ARCHIVE"));
  assert.ok(codes.includes("UNRESOLVED_CONCURRENT_TO"));
  assert.ok(compat.structuredContent.result.diagnostics.every((diag) => diag.severity === "warning"));
});

test("corrupt WARC: inspect reports E_ARCHIVE_CORRUPT error, validate reports invalid verdict", async () => {
  const corrupt = path.join(tmp.dir, "trunc.warc");
  const record = await registerArchive(host, corrupt);

  const inspect = await host.call("inspect_archive", { archive_id: record.archive_id });
  assert.equal(inspect.isError, true);
  assert.equal(inspect.structuredContent.ok, false);
  assert.equal(inspect.structuredContent.error.code, "E_ARCHIVE_CORRUPT");
  assert.equal(inspect.structuredContent.provenance.content_trust, "untrusted");
  assert.equal(inspect.structuredContent.provenance.archive_id, record.archive_id);

  const validate = await host.call("validate_archive", { archive_id: record.archive_id });
  assert.equal(validate.isError, false);
  assert.equal(validate.structuredContent.ok, true);
  assert.equal(validate.structuredContent.result.valid, false);
  assert.equal(validate.structuredContent.result.diagnostics[0].code, "TRUNCATED_ARCHIVE");
});

test("non-archive file reports E_UNSUPPORTED_FORMAT on register_archive", async () => {
  const plain = path.join(tmp.dir, "plain.txt");
  const res = await host.call("register_archive", { source: { kind: "path", path: plain } });
  assert.equal(res.isError, true);
  assert.equal(res.structuredContent.ok, false);
  assert.equal(res.structuredContent.error.code, "E_UNSUPPORTED_FORMAT");
  assert.equal(res.structuredContent.provenance.content_trust, "trusted");
});

test("missing file reports E_PATH_NOT_FOUND without spawning the CLI", async () => {
  const missing = path.join(tmp.dir, "missing.warc");
  const res = await host.call("register_archive", { source: { kind: "path", path: missing } });
  assert.equal(res.isError, true);
  assert.equal(res.structuredContent.ok, false);
  assert.equal(res.structuredContent.error.code, "E_PATH_NOT_FOUND");
  assert.equal(res.structuredContent.provenance.archive_id, undefined);
  assert.deepEqual(Object.keys(res.structuredContent).sort(), ["error", "ok", "provenance"]);
});

test("directory path reports E_PATH_NOT_FOUND (not a regular file)", async () => {
  const res = await host.call("register_archive", {
    source: { kind: "path", path: path.join(tmp.dir, "subdir") },
  });
  assert.equal(res.isError, true);
  assert.equal(res.structuredContent.error.code, "E_PATH_NOT_FOUND");
  assert.equal(res.structuredContent.error.details.reason, "not_regular_file");
});

test("relative paths resolve against the server working directory", async () => {
  const freshHost = await connectSdkHost();
  try {
    const record = await registerArchive(freshHost, "docs/sample-cli.warc");
    assert.equal(record.source.kind, "path");
    assert.equal(record.source.path, "docs/sample-cli.warc");
    assert.match(record.archive_id, /^arc_[0-9A-HJKMNP-TV-Z]{26}$/);
    assert.equal(record.sha256, `sha256:${sha256File(SAMPLE_WARC)}`);
    const res = await freshHost.call("inspect_archive", { archive_id: record.archive_id });
    assert.equal(res.isError, false);
    assert.equal(res.structuredContent.ok, true);
    assert.equal(res.structuredContent.result.records, 4);
    assert.equal(res.structuredContent.provenance.archive_id, record.archive_id);
  } finally {
    await freshHost.close();
  }
});

test("schema validation rejects unknown keys, wrong types, and invalid mode", async () => {
  const record = await registerArchive(host, SAMPLE_WACZ);

  const unknownKey = await host.call("inspect_archive", { archive_id: record.archive_id, extra: true });
  assert.equal(unknownKey.isError, true);
  assert.match(unknownKey.content[0].text, /Input validation error/);
  assert.match(unknownKey.content[0].text, /Unrecognized key/);

  const identityFields = await host.call("inspect_archive", {
    archive_id: record.archive_id,
    tenant_id: "ignored-tenant",
    agent_id: "ignored-agent",
  });
  assert.equal(identityFields.isError, true);
  assert.ok(identityFields.structuredContent);
  assert.equal(identityFields.structuredContent.ok, false);
  assert.equal(identityFields.structuredContent.error.code, "E_INVALID_ARGUMENT");
  assert.equal(identityFields.structuredContent.error.details.field, "tenant_id");
  assert.equal(identityFields.structuredContent.provenance.tool, "inspect_archive");

  const badMode = await host.call("validate_archive", { archive_id: record.archive_id, mode: "lenient" });
  assert.equal(badMode.isError, true);
  assert.match(badMode.content[0].text, /Invalid enum value/);

  const missingId = await host.call("inspect_archive", {});
  assert.equal(missingId.isError, true);
  assert.match(missingId.content[0].text, /Input validation error/);

  const wrongType = await host.call("inspect_archive", { archive_id: 42 });
  assert.equal(wrongType.isError, true);
  assert.match(wrongType.content[0].text, /Input validation error/);

  const badId = await host.call("inspect_archive", { archive_id: "arc_123" });
  assert.equal(badId.isError, true);
  assert.match(badId.content[0].text, /Input validation error/);

  const emptyPath = await host.call("register_archive", { source: { kind: "path", path: "" } });
  assert.equal(emptyPath.isError, true);
  assert.match(emptyPath.content[0].text, /Input validation error/);

  const bothSelectors = await host.call("get_snapshot", {
    archive_id: record.archive_id,
    snapshot_id: "snap_00000000000000000000000000",
    url: "https://example.org/",
  });
  assert.equal(bothSelectors.isError, true);
  assert.match(bothSelectors.content[0].text, /Input validation error|exactly one/);
});

test("moon-run engine mode works and records the wrapper command", async (t) => {
  const moonCandidates = [
    process.env.MOON_BIN,
    path.join(os.homedir(), ".moon", "bin", "moon"),
  ].filter(Boolean);
  const moonPath = moonCandidates.find((candidate) => existsSync(candidate));
  if (!moonPath) {
    t.skip("moon executable not available");
    return;
  }
  const moonHost = await connectSdkHost({
    env: {
      MOON_WARC_ENGINE: "moon-run",
      PATH: `${path.dirname(moonPath)}:${path.dirname(process.execPath)}:${process.env.PATH ?? ""}`,
    },
  });
  try {
    const record = await registerArchive(moonHost, SAMPLE_WARC);
    const res = await moonHost.call("inspect_archive", { archive_id: record.archive_id });
    assert.equal(res.isError, false);
    assert.equal(res.structuredContent.ok, true);
    assert.equal(res.structuredContent.result.records, 4);
    const prov = res.structuredContent.provenance;
    assert.equal(prov.adapter, "cli");
    assert.equal(prov.moon_warc_version, "0.9.0");
    assert.equal(prov.archive_id, record.archive_id);
  } finally {
    await moonHost.close();
  }
});
