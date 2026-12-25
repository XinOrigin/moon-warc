import assert from "node:assert/strict";
import { chmodSync, existsSync, readFileSync, writeFileSync } from "node:fs";
import path from "node:path";
import { after, before, test } from "node:test";
import { connectSdkHost, makeTempDir, registerArchive, SAMPLE_WACZ } from "./helpers.mjs";

let tmp;
let scripts;

function writeScript(name, body) {
  const file = path.join(tmp.dir, name);
  writeFileSync(file, `#!/bin/sh\nif [ "$1" = "--version" ]; then echo 'moon-warc 0.0.0-fake'; exit 0; fi\n${body}\n`);
  chmodSync(file, 0o755);
  return file;
}

before(() => {
  tmp = makeTempDir();
  const slowPidFile = path.join(tmp.dir, "slow.pid");
  scripts = {
    slowPidFile,
    slow: writeScript("slow.sh", `echo $$ > '${slowPidFile}'\nsleep 5\necho '{}'`),
    noisy: writeScript("noisy.sh", "head -c 5000 /dev/zero | tr '\\0' 'x'\necho\nsleep 5\nexit 0"),
    noisyStderr: writeScript("noisy-stderr.sh", "head -c 500 /dev/zero | tr '\\0' 'e' >&2\nexit 1"),
    badjson: writeScript("badjson.sh", "echo 'not json at all'\nexit 0"),
    exit3: writeScript("exit3.sh", "echo 'boom from fake engine' >&2\nexit 3"),
    noisyWrapper: writeScript(
      "noisy-wrapper.sh",
      `echo 'Finished. moon: ran 1 task'\necho '{"file":"x","format":"warc","size_bytes":1,"records":1,"types":{},"offsets":{"first":0,"last":0,"total_record_bytes":1,"total_payload_bytes":1,"min_record_length":1,"max_record_length":1}}'\nexit 0`,
    ),
  };
});

after(() => {
  tmp?.cleanup();
});

async function callInspectWithEnv(env, extraEnv = {}) {
  const host = await connectSdkHost({ env: { ...env, ...extraEnv } });
  try {
    const record = await registerArchive(host, SAMPLE_WACZ);
    return await host.call("inspect_archive", { archive_id: record.archive_id });
  } finally {
    await host.close();
  }
}

test("CLI timeout kills the process group and reports E_BUDGET_EXCEEDED", async () => {
  const pidFile = scripts.slowPidFile;
  const res = await callInspectWithEnv({
    MOON_WARC_BIN: scripts.slow,
    MOON_WARC_MCP_TIMEOUT_MS: "300",
  });
  assert.equal(res.isError, true);
  const sc = res.structuredContent;
  assert.equal(sc.ok, false);
  assert.equal(sc.error.code, "E_BUDGET_EXCEEDED");
  assert.equal(sc.error.details.budget, "sync_wall_clock");
  assert.equal(sc.error.details.limit, 300);
  assert.equal(sc.provenance.moon_warc_version, "0.0.0-fake");

  assert.ok(existsSync(pidFile), "slow script should have recorded its pid");
  const pid = Number(readFileSync(pidFile, "utf8").trim());
  assert.ok(Number.isInteger(pid) && pid > 0);
  let alive = true;
  for (let attempt = 0; attempt < 40; attempt += 1) {
    try {
      process.kill(pid, 0);
      await new Promise((resolve) => setTimeout(resolve, 50));
    } catch {
      alive = false;
      break;
    }
  }
  assert.equal(alive, false, `timed-out child process ${pid} should be dead`);
});

test("stdout limit reports E_LIMIT_EXCEEDED", async () => {
  const res = await callInspectWithEnv({
    MOON_WARC_BIN: scripts.noisy,
    MOON_WARC_MCP_MAX_OUTPUT_BYTES: "100",
  });
  assert.equal(res.isError, true);
  const sc = res.structuredContent;
  assert.equal(sc.ok, false);
  assert.equal(sc.error.code, "E_LIMIT_EXCEEDED");
  assert.equal(sc.error.details.limit, "CLI_STDOUT_BYTES");
  assert.equal(sc.error.details.max, 100);
});

test("stderr limit reports E_LIMIT_EXCEEDED", async () => {
  const res = await callInspectWithEnv({
    MOON_WARC_BIN: scripts.noisyStderr,
    MOON_WARC_MCP_MAX_STDERR_BYTES: "50",
  });
  assert.equal(res.isError, true);
  const sc = res.structuredContent;
  assert.equal(sc.error.code, "E_LIMIT_EXCEEDED");
  assert.equal(sc.error.details.limit, "CLI_STDERR_BYTES");
  assert.equal(sc.error.details.max, 50);
});

test("non-JSON stdout reports E_ADAPTER_ERROR", async () => {
  const res = await callInspectWithEnv({ MOON_WARC_BIN: scripts.badjson });
  assert.equal(res.isError, true);
  const sc = res.structuredContent;
  assert.equal(sc.error.code, "E_ADAPTER_ERROR");
  assert.match(sc.error.message, /no JSON object/);
});

test("unexpected non-zero exit reports E_ADAPTER_ERROR with sanitized stderr tail", async () => {
  const res = await callInspectWithEnv({ MOON_WARC_BIN: scripts.exit3 });
  assert.equal(res.isError, true);
  const sc = res.structuredContent;
  assert.equal(sc.error.code, "E_ADAPTER_ERROR");
  assert.match(sc.error.message, /boom from fake engine/);
  assert.equal(sc.error.details.exit_code, 3);
  assert.match(sc.error.details.stderr_tail, /boom from fake engine/);
});

test("non-JSON wrapper noise before the JSON payload is tolerated with a warning", async () => {
  const res = await callInspectWithEnv({ MOON_WARC_BIN: scripts.noisyWrapper });
  assert.equal(res.isError, false);
  const sc = res.structuredContent;
  assert.equal(sc.ok, true);
  assert.equal(sc.result.records, 1);
  assert.equal(sc.warnings.length, 1);
  assert.equal(sc.warnings[0].code, "CLI_STDOUT_NOISE");
  assert.deepEqual(sc.provenance.warnings, sc.warnings);
});

test("engine resolution failures report E_ADAPTER_ERROR", async () => {
  const missingBin = await callInspectWithEnv({ MOON_WARC_BIN: path.join(tmp.dir, "does-not-exist") });
  assert.equal(missingBin.isError, true);
  assert.equal(missingBin.structuredContent.error.code, "E_ADAPTER_ERROR");
  assert.match(missingBin.structuredContent.error.message, /MOON_WARC_BIN is not an executable file/);

  const forcedBinary = await callInspectWithEnv({
    MOON_WARC_ENGINE: "binary",
    MOON_WARC_ROOT: tmp.dir,
  });
  assert.equal(forcedBinary.isError, true);
  assert.equal(forcedBinary.structuredContent.error.code, "E_ADAPTER_ERROR");
  assert.match(forcedBinary.structuredContent.error.message, /No prebuilt moon-warc binary found/);

  const noMoon = await callInspectWithEnv({
    MOON_WARC_ROOT: tmp.dir,
    PATH: path.join(tmp.dir, "empty-path"),
  });
  assert.equal(noMoon.isError, true);
  assert.equal(noMoon.structuredContent.error.code, "E_ADAPTER_ERROR");
  assert.match(noMoon.structuredContent.error.message, /moon executable not found/);
});
