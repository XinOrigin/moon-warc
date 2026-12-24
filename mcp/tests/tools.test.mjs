import assert from "node:assert/strict";
import { existsSync, mkdirSync, readFileSync, writeFileSync } from "node:fs";
import os from "node:os";
import path from "node:path";
import { after, before, test } from "node:test";
import {
  connectSdkHost,
  makeTempDir,
  REPO_ROOT,
  SAMPLE_WACZ,
  SAMPLE_WARC,
  SAMPLE_WARC_GZ,
  sha256File,
} from "./helpers.mjs";

let host;
let tmp;

before(async () => {
  tmp = makeTempDir();
  host = await connectSdkHost();
  writeFileSync(path.join(tmp.dir, "plain.txt"), "not an archive\n");
  writeFileSync(path.join(tmp.dir, "fake.warc"), "not an archive\n");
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
    ["inspect_archive", "validate_archive"],
  );

  const inspect = tools.find((tool) => tool.name === "inspect_archive");
  assert.ok(inspect);
  assert.equal(inspect.inputSchema.type, "object");
  assert.equal(inspect.inputSchema.additionalProperties, false);
  assert.deepEqual(inspect.inputSchema.required, ["path"]);
  assert.deepEqual(Object.keys(inspect.inputSchema.properties), ["path"]);
  assert.equal(inspect.inputSchema.properties.path.type, "string");
  assert.equal(inspect.inputSchema.properties.path.minLength, 1);
  assert.equal(inspect.annotations.readOnlyHint, true);
  assert.equal(inspect.annotations.destructiveHint, false);
  assert.ok(inspect.outputSchema);

  const validate = tools.find((tool) => tool.name === "validate_archive");
  assert.ok(validate);
  assert.equal(validate.inputSchema.additionalProperties, false);
  assert.deepEqual(validate.inputSchema.required, ["path"]);
  assert.deepEqual(Object.keys(validate.inputSchema.properties).sort(), ["mode", "path"]);
  assert.deepEqual(validate.inputSchema.properties.mode.enum, ["strict", "compat"]);
  assert.equal(validate.annotations.readOnlyHint, true);
  assert.ok(validate.outputSchema);
});

test("inspect_archive on the real WACZ sample returns summary and provenance", async () => {
  const res = await host.call("inspect_archive", { path: SAMPLE_WACZ });
  assert.equal(res.isError, false);
  const sc = res.structuredContent;
  assert.equal(sc.status, "ok");
  assert.equal(sc.tool, "inspect_archive");
  assert.equal(sc.data.format, "wacz");
  assert.equal(sc.data.records, 5);
  assert.equal(sc.data.wacz.wacz_version, "1.1.1");
  assert.equal(sc.data.wacz.entry_count, 5);
  assert.equal(sc.data.wacz.range_verified_records, 4);
  assert.equal(sc.warnings.length, 0);
  assert.equal(sc.errors.length, 0);

  const expectedSha = sha256File(SAMPLE_WACZ);
  assert.equal(sc.artifacts.length, 1);
  assert.equal(sc.artifacts[0].kind, "archive");
  assert.equal(sc.artifacts[0].path, SAMPLE_WACZ);
  assert.equal(sc.artifacts[0].format, "wacz");
  assert.equal(sc.artifacts[0].size_bytes, 56115);
  assert.equal(sc.artifacts[0].sha256, expectedSha);
  assert.equal(sc.artifacts[0].archive_id, `sha256:${expectedSha}`);

  const prov = sc.provenance;
  assert.equal(prov.engine, "moon-warc");
  assert.equal(prov.engine_version, "0.8.7");
  assert.equal(prov.engine_mode, "binary");
  assert.equal(prov.exit_code, 0);
  assert.equal(prov.signal, null);
  assert.equal(prov.archive_id, `sha256:${expectedSha}`);
  assert.equal(prov.archive_sha256, expectedSha);
  assert.equal(prov.archive_path, SAMPLE_WACZ);
  assert.equal(prov.archive_size_bytes, 56115);
  assert.equal(prov.client_name, "moon-warc-test-host");
  assert.equal(prov.client_version, "0.1.0");
  assert.ok(prov.protocol_version);
  assert.ok(prov.request_id);
  assert.ok(prov.command.includes("inspect"));
  assert.ok(prov.command.includes("--json"));
  assert.ok(prov.command.includes(SAMPLE_WACZ));
  assert.ok(prov.duration_ms >= 0);
  assert.ok(prov.cli_duration_ms >= 0);

  const textPayload = JSON.parse(res.content[0].text);
  assert.deepEqual(textPayload, sc);
});

test("validate_archive on the real WACZ sample returns a valid verdict", async () => {
  const res = await host.call("validate_archive", { path: SAMPLE_WACZ });
  assert.equal(res.isError, false);
  const sc = res.structuredContent;
  assert.equal(sc.status, "valid");
  assert.equal(sc.tool, "validate_archive");
  assert.equal(sc.data.valid, true);
  assert.equal(sc.data.mode, "strict");
  assert.equal(sc.data.format, "wacz");
  assert.equal(sc.data.record_count, 5);
  assert.equal(sc.data.error_count, 0);
  assert.equal(sc.data.warning_count, 0);
  assert.equal(sc.data.wacz_verified, true);
  assert.equal(sc.data.wacz_version, "1.1.1");
  assert.deepEqual(sc.data.diagnostics, []);
  assert.deepEqual(sc.warnings, []);
  assert.deepEqual(sc.errors, []);
  assert.equal(sc.provenance.exit_code, 0);
  assert.ok(sc.provenance.command.includes("validate"));
  assert.ok(sc.provenance.command.includes("--strict"));
  assert.ok(sc.provenance.command.includes("--json"));
  assert.equal(sc.provenance.archive_id, `sha256:${sha256File(SAMPLE_WACZ)}`);
});

test("inspect_archive and validate_archive work on real WARC and WARC.GZ samples", async () => {
  for (const [sample, expectedFormat] of [
    [SAMPLE_WARC, "warc"],
    [SAMPLE_WARC_GZ, "warc.gz"],
  ]) {
    const inspect = await host.call("inspect_archive", { path: sample });
    assert.equal(inspect.isError, false);
    assert.equal(inspect.structuredContent.status, "ok");
    assert.equal(inspect.structuredContent.data.format, expectedFormat);
    assert.equal(inspect.structuredContent.data.records, 4);
    assert.equal(inspect.structuredContent.provenance.exit_code, 0);

    const validate = await host.call("validate_archive", { path: sample });
    assert.equal(validate.isError, false);
    assert.equal(validate.structuredContent.status, "valid");
    assert.equal(validate.structuredContent.data.valid, true);
    assert.equal(validate.structuredContent.data.record_count, 4);
    assert.equal(validate.structuredContent.provenance.exit_code, 0);
  }
});

test("validate_archive strict vs compat on a truncated archive prefix", async () => {
  const truncated = path.join(tmp.dir, "trunc-prefix.warc");

  const strict = await host.call("validate_archive", { path: truncated });
  assert.equal(strict.isError, false);
  assert.equal(strict.structuredContent.status, "invalid");
  assert.equal(strict.structuredContent.data.valid, false);
  assert.equal(strict.structuredContent.data.mode, "strict");
  assert.equal(strict.structuredContent.errors.length, 1);
  assert.equal(strict.structuredContent.errors[0].code, "CORRUPT_ARCHIVE");
  assert.equal(strict.structuredContent.provenance.exit_code, 1);
  assert.ok(strict.structuredContent.provenance.command.includes("--strict"));

  const compat = await host.call("validate_archive", { path: truncated, mode: "compat" });
  assert.equal(compat.isError, false);
  assert.equal(compat.structuredContent.status, "valid");
  assert.equal(compat.structuredContent.data.valid, true);
  assert.equal(compat.structuredContent.data.mode, "compat");
  assert.equal(compat.structuredContent.provenance.exit_code, 0);
  assert.ok(compat.structuredContent.provenance.command.includes("--compat"));
  const warningCodes = compat.structuredContent.warnings.map((warning) => warning.code);
  assert.ok(warningCodes.includes("TRUNCATED_ARCHIVE"));
  assert.ok(warningCodes.includes("UNRESOLVED_CONCURRENT_TO"));
  assert.ok(compat.structuredContent.warnings.every((warning) => warning.source === "cli"));
});

test("corrupt WARC: inspect reports CORRUPT_ARCHIVE error, validate reports invalid verdict", async () => {
  const fake = path.join(tmp.dir, "fake.warc");

  const inspect = await host.call("inspect_archive", { path: fake });
  assert.equal(inspect.isError, true);
  assert.equal(inspect.structuredContent.status, "error");
  assert.equal(inspect.structuredContent.errors[0].code, "CORRUPT_ARCHIVE");
  assert.equal(inspect.structuredContent.errors[0].source, "cli");
  assert.equal(inspect.structuredContent.provenance.exit_code, 1);
  assert.equal(
    inspect.structuredContent.provenance.archive_id,
    `sha256:${sha256File(fake)}`,
  );

  const validate = await host.call("validate_archive", { path: fake });
  assert.equal(validate.isError, false);
  assert.equal(validate.structuredContent.status, "invalid");
  assert.equal(validate.structuredContent.data.valid, false);
  assert.equal(validate.structuredContent.errors[0].code, "CORRUPT_ARCHIVE");
  assert.equal(validate.structuredContent.provenance.exit_code, 1);
});

test("non-archive file reports NOT_AN_ARCHIVE for both tools", async () => {
  const plain = path.join(tmp.dir, "plain.txt");
  for (const tool of ["inspect_archive", "validate_archive"]) {
    const res = await host.call(tool, { path: plain });
    assert.equal(res.isError, true);
    assert.equal(res.structuredContent.status, "error");
    assert.equal(res.structuredContent.errors[0].code, "NOT_AN_ARCHIVE");
    assert.equal(res.structuredContent.errors[0].source, "cli");
    assert.equal(res.structuredContent.provenance.exit_code, 1);
  }
});

test("missing file reports FILE_NOT_FOUND without spawning the CLI", async () => {
  const missing = path.join(tmp.dir, "missing.warc");
  for (const tool of ["inspect_archive", "validate_archive"]) {
    const res = await host.call(tool, { path: missing });
    assert.equal(res.isError, true);
    assert.equal(res.structuredContent.status, "error");
    assert.equal(res.structuredContent.errors[0].code, "FILE_NOT_FOUND");
    assert.equal(res.structuredContent.errors[0].source, "mcp");
    assert.equal(res.structuredContent.provenance.exit_code, null);
    assert.deepEqual(res.structuredContent.provenance.command, []);
    assert.equal(res.structuredContent.provenance.archive_id, null);
    assert.equal(res.structuredContent.artifacts[0].archive_id, null);
  }
});

test("directory path reports IS_DIRECTORY", async () => {
  const res = await host.call("inspect_archive", { path: path.join(tmp.dir, "subdir") });
  assert.equal(res.isError, true);
  assert.equal(res.structuredContent.errors[0].code, "IS_DIRECTORY");
  assert.equal(res.structuredContent.provenance.exit_code, null);
});

test("relative paths resolve against the server working directory", async () => {
  const res = await host.call("inspect_archive", { path: "docs/sample-cli.warc" });
  assert.equal(res.isError, false);
  assert.equal(res.structuredContent.status, "ok");
  assert.equal(res.structuredContent.provenance.archive_path, SAMPLE_WARC);
  assert.equal(res.structuredContent.artifacts[0].path, SAMPLE_WARC);
  assert.equal(res.structuredContent.provenance.cwd, REPO_ROOT);
});

test("schema validation rejects unknown keys, wrong types, and invalid mode", async () => {
  const unknownKey = await host.call("inspect_archive", { path: SAMPLE_WACZ, extra: true });
  assert.equal(unknownKey.isError, true);
  assert.match(unknownKey.content[0].text, /Input validation error/);
  assert.match(unknownKey.content[0].text, /Unrecognized key/);

  const badMode = await host.call("validate_archive", { path: SAMPLE_WACZ, mode: "lenient" });
  assert.equal(badMode.isError, true);
  assert.match(badMode.content[0].text, /Invalid enum value/);

  const missingPath = await host.call("inspect_archive", {});
  assert.equal(missingPath.isError, true);
  assert.match(missingPath.content[0].text, /Input validation error/);

  const wrongType = await host.call("inspect_archive", { path: 42 });
  assert.equal(wrongType.isError, true);
  assert.match(wrongType.content[0].text, /Input validation error/);

  const emptyPath = await host.call("inspect_archive", { path: "" });
  assert.equal(emptyPath.isError, true);
  assert.match(emptyPath.content[0].text, /Input validation error/);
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
    const res = await moonHost.call("inspect_archive", { path: SAMPLE_WARC });
    assert.equal(res.isError, false);
    assert.equal(res.structuredContent.status, "ok");
    assert.equal(res.structuredContent.data.records, 4);
    const prov = res.structuredContent.provenance;
    assert.equal(prov.engine_mode, "moon-run");
    assert.equal(prov.engine_version, "0.8.7");
    assert.equal(prov.exit_code, 0);
    assert.equal(prov.command[0], moonPath);
    assert.deepEqual(prov.command.slice(1, 6), ["run", "cmd/moon-warc", "--target", "native", "--"]);
    assert.ok(prov.command.includes("inspect"));
    assert.equal(prov.cwd, REPO_ROOT);
  } finally {
    await moonHost.close();
  }
});
