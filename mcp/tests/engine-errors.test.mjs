import assert from "node:assert/strict";
import { chmodSync, existsSync, readFileSync, writeFileSync } from "node:fs";
import path from "node:path";
import { after, before, test } from "node:test";
import { connectSdkHost, makeTempDir, SAMPLE_WACZ } from "./helpers.mjs";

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
  scripts = {
    slow: writeScript("slow.sh", 'echo $$ > "$PIDFILE"\nsleep 5\necho \'{}\''),
    noisy: writeScript("noisy.sh", "head -c 5000 /dev/zero | tr '\\0' 'x'\necho\nsleep 5\nexit 0"),
    noisyStderr: writeScript("noisy-stderr.sh", "head -c 500 /dev/zero | tr '\\0' 'e' >&2\nexit 1"),
    badjson: writeScript("badjson.sh", "echo 'not json at all'\nexit 0"),
    exit3: writeScript("exit3.sh", "echo 'boom from fake engine' >&2\nexit 3"),
    noisyWrapper: writeScript(
      "noisy-wrapper.sh",
      `echo 'Finished. moon: ran 1 task'\necho '{"file":"x","format":"warc","records":1,"types":{},"offsets":{}}'\nexit 0`,
    ),
  };
});

after(() => {
  tmp?.cleanup();
});

async function callWithEnv(env, tool = "inspect_archive", args = { path: SAMPLE_WACZ }) {
  const host = await connectSdkHost({ env });
  try {
    return await host.call(tool, args);
  } finally {
    await host.close();
  }
}

test("CLI timeout kills the process group and reports CLI_TIMEOUT", async () => {
  const pidFile = path.join(tmp.dir, "slow.pid");
  const res = await callWithEnv({
    MOON_WARC_BIN: scripts.slow,
    MOON_WARC_MCP_TIMEOUT_MS: "300",
    PIDFILE: pidFile,
  });
  assert.equal(res.isError, true);
  const sc = res.structuredContent;
  assert.equal(sc.status, "error");
  assert.equal(sc.errors[0].code, "CLI_TIMEOUT");
  assert.match(sc.errors[0].message, /timed out after 300 ms/);
  assert.equal(sc.provenance.exit_code, null);
  assert.equal(sc.provenance.signal, "SIGKILL");
  assert.equal(sc.provenance.engine_version, "0.0.0-fake");

  assert.ok(existsSync(pidFile), "slow script should have recorded its pid");
  const pid = Number(readFileSync(pidFile, "utf8").trim());
  assert.ok(Number.isInteger(pid) && pid > 0);
  let alive = true;
  for (let attempt = 0; attempt < 20; attempt += 1) {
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

test("stdout limit reports OUTPUT_TOO_LARGE", async () => {
  const res = await callWithEnv({
    MOON_WARC_BIN: scripts.noisy,
    MOON_WARC_MCP_MAX_OUTPUT_BYTES: "100",
  });
  assert.equal(res.isError, true);
  const sc = res.structuredContent;
  assert.equal(sc.status, "error");
  assert.equal(sc.errors[0].code, "OUTPUT_TOO_LARGE");
  assert.match(sc.errors[0].message, /stdout exceeded the 100 byte limit/);
  assert.equal(sc.provenance.exit_code, null);
  assert.equal(sc.provenance.signal, "SIGKILL");
});

test("stderr limit reports OUTPUT_TOO_LARGE", async () => {
  const res = await callWithEnv({
    MOON_WARC_BIN: scripts.noisyStderr,
    MOON_WARC_MCP_MAX_STDERR_BYTES: "50",
  });
  assert.equal(res.isError, true);
  const sc = res.structuredContent;
  assert.equal(sc.errors[0].code, "OUTPUT_TOO_LARGE");
  assert.match(sc.errors[0].message, /stderr exceeded the 50 byte limit/);
});

test("non-JSON stdout reports INVALID_CLI_OUTPUT", async () => {
  const res = await callWithEnv({ MOON_WARC_BIN: scripts.badjson });
  assert.equal(res.isError, true);
  const sc = res.structuredContent;
  assert.equal(sc.errors[0].code, "INVALID_CLI_OUTPUT");
  assert.match(sc.errors[0].message, /not valid JSON/);
  assert.equal(sc.provenance.exit_code, 0);
});

test("unexpected non-zero exit reports CLI_NONZERO_EXIT", async () => {
  const res = await callWithEnv({ MOON_WARC_BIN: scripts.exit3 });
  assert.equal(res.isError, true);
  const sc = res.structuredContent;
  assert.equal(sc.errors[0].code, "CLI_NONZERO_EXIT");
  assert.match(sc.errors[0].message, /boom from fake engine/);
  assert.equal(sc.provenance.exit_code, 3);
});

test("non-JSON wrapper noise before the JSON payload is tolerated with a warning", async () => {
  const res = await callWithEnv({ MOON_WARC_BIN: scripts.noisyWrapper });
  assert.equal(res.isError, false);
  const sc = res.structuredContent;
  assert.equal(sc.status, "ok");
  assert.equal(sc.data.records, 1);
  assert.equal(sc.warnings.length, 1);
  assert.equal(sc.warnings[0].code, "CLI_STDOUT_NOISE");
  assert.equal(sc.warnings[0].source, "mcp");
});

test("engine resolution failures report ENGINE_UNAVAILABLE", async () => {
  const missingBin = await callWithEnv({ MOON_WARC_BIN: path.join(tmp.dir, "does-not-exist") });
  assert.equal(missingBin.isError, true);
  assert.equal(missingBin.structuredContent.errors[0].code, "ENGINE_UNAVAILABLE");
  assert.match(missingBin.structuredContent.errors[0].message, /MOON_WARC_BIN is not an executable file/);

  const forcedBinary = await callWithEnv({
    MOON_WARC_ENGINE: "binary",
    MOON_WARC_ROOT: tmp.dir,
  });
  assert.equal(forcedBinary.isError, true);
  assert.equal(forcedBinary.structuredContent.errors[0].code, "ENGINE_UNAVAILABLE");
  assert.match(forcedBinary.structuredContent.errors[0].message, /No prebuilt moon-warc binary found/);

  const noMoon = await callWithEnv({
    MOON_WARC_ROOT: tmp.dir,
    PATH: path.join(tmp.dir, "empty-path"),
  });
  assert.equal(noMoon.isError, true);
  assert.equal(noMoon.structuredContent.errors[0].code, "ENGINE_UNAVAILABLE");
  assert.match(noMoon.structuredContent.errors[0].message, /moon executable not found/);
});
