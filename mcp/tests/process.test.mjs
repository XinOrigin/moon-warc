import assert from "node:assert/strict";
import { spawn } from "node:child_process";
import { test } from "node:test";
import {
  makeTempDir,
  nodeServerArgs,
  REPO_ROOT,
  SAMPLE_WACZ,
  SERVER_ENTRY,
  serverEnv,
} from "./helpers.mjs";

function createRawHost(env = { MOON_WARC_MCP_LOG_LEVEL: "info" }) {
  const tempHome = makeTempDir("moon-warc-raw-home-");
  const child = spawn(process.execPath, nodeServerArgs(), {
    cwd: REPO_ROOT,
    env: serverEnv({ ...env, MOON_WARC_HOME: tempHome.dir }),
    stdio: ["pipe", "pipe", "pipe"],
  });
  let stdoutBuffer = "";
  const stdoutLines = [];
  const stderrChunks = [];
  const pending = new Map();
  let exited = null;
  const exitPromise = new Promise((resolve) => {
    child.on("close", (code, signal) => {
      exited = { code, signal };
      resolve(exited);
    });
  });
  child.stdout.on("data", (chunk) => {
    stdoutBuffer += chunk.toString("utf8");
    let index = stdoutBuffer.indexOf("\n");
    while (index >= 0) {
      const line = stdoutBuffer.slice(0, index);
      stdoutBuffer = stdoutBuffer.slice(index + 1);
      if (line.trim() !== "") {
        stdoutLines.push(line);
        let message;
        try {
          message = JSON.parse(line);
        } catch {
          message = null;
        }
        if (message && message.id !== undefined && pending.has(message.id)) {
          const entry = pending.get(message.id);
          pending.delete(message.id);
          entry.resolve(message);
        }
      }
      index = stdoutBuffer.indexOf("\n");
    }
  });
  child.stderr.on("data", (chunk) => stderrChunks.push(chunk));
  let nextId = 1;
  return {
    child,
    stdoutLines,
    stderr: () => Buffer.concat(stderrChunks).toString("utf8"),
    exitPromise,
    get exited() {
      return exited;
    },
    cleanup() {
      tempHome.cleanup();
    },
    request(method, params) {
      const id = nextId;
      nextId += 1;
      const payload = { jsonrpc: "2.0", id, method };
      if (params !== undefined) {
        payload.params = params;
      }
      return new Promise((resolve, reject) => {
        const timer = setTimeout(() => {
          pending.delete(id);
          reject(new Error(`timeout waiting for ${method}`));
        }, 15000);
        pending.set(id, {
          resolve: (message) => {
            clearTimeout(timer);
            resolve(message);
          },
        });
        child.stdin.write(`${JSON.stringify(payload)}\n`);
      });
    },
    notify(method, params) {
      const payload = { jsonrpc: "2.0", method };
      if (params !== undefined) {
        payload.params = params;
      }
      child.stdin.write(`${JSON.stringify(payload)}\n`);
    },
    closeStdin() {
      child.stdin.end();
    },
    async waitExit(timeoutMs = 5000) {
      const timeout = new Promise((_, reject) => {
        setTimeout(() => reject(new Error("timeout waiting for server exit")), timeoutMs);
      });
      return Promise.race([exitPromise, timeout]);
    },
  };
}

async function initialize(host, protocolVersion = "2025-06-18") {
  const response = await host.request("initialize", {
    protocolVersion,
    capabilities: {},
    clientInfo: { name: "raw-jsonrpc-host", version: "0.1.0" },
  });
  assert.equal(response.jsonrpc, "2.0");
  assert.ok(response.result, `initialize failed: ${JSON.stringify(response)}`);
  assert.equal(response.result.serverInfo.name, "moon-warc-mcp");
  assert.equal(response.result.serverInfo.version, "0.9.0");
  assert.ok(response.result.capabilities.tools);
  host.notify("notifications/initialized");
  return response.result;
}

test("independent raw JSON-RPC host completes initialize, tools/list, register, inspect, validate, and errors", async () => {
  const host = createRawHost();
  try {
    const init = await initialize(host);
    assert.equal(init.protocolVersion, "2025-06-18");

    const list = await host.request("tools/list", {});
    const names = list.result.tools.map((tool) => tool.name).sort();
    assert.deepEqual(names, [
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
    ]);

    const register = await host.request("tools/call", {
      name: "register_archive",
      arguments: { source: { kind: "path", path: SAMPLE_WACZ } },
    });
    assert.equal(register.result.isError, false);
    const archiveId = register.result.structuredContent.result.archive_id;
    assert.match(archiveId, /^arc_[0-9A-HJKMNP-TV-Z]{26}$/);

    const inspect = await host.request("tools/call", {
      name: "inspect_archive",
      arguments: { archive_id: archiveId },
    });
    assert.equal(inspect.result.isError, false);
    const inspectSc = inspect.result.structuredContent;
    assert.equal(inspectSc.ok, true);
    assert.equal(inspectSc.result.format, "wacz");
    assert.equal(inspectSc.result.records, 5);
    assert.equal(inspectSc.provenance.moon_warc_version, "0.9.0");
    assert.equal(inspectSc.provenance.tenant_id, "local");
    assert.equal(inspectSc.provenance.agent_id, "local");
    assert.equal(inspectSc.provenance.archive_id, archiveId);
    assert.equal(inspect.result.content[0].type, "text");
    assert.deepEqual(JSON.parse(inspect.result.content[0].text), inspectSc);

    const validate = await host.request("tools/call", {
      name: "validate_archive",
      arguments: { archive_id: archiveId },
    });
    assert.equal(validate.result.isError, false);
    assert.equal(validate.result.structuredContent.ok, true);
    assert.equal(validate.result.structuredContent.result.valid, true);

    const missing = await host.request("tools/call", {
      name: "inspect_archive",
      arguments: { archive_id: `arc_${"0".repeat(26)}` },
    });
    assert.equal(missing.result.isError, true);
    assert.equal(missing.result.structuredContent.ok, false);
    assert.equal(missing.result.structuredContent.error.code, "E_NOT_FOUND");

    const badArgs = await host.request("tools/call", {
      name: "inspect_archive",
      arguments: { archive_id: archiveId, unexpected: "value" },
    });
    assert.equal(badArgs.result.isError, true);
    assert.match(badArgs.result.content[0].text, /Input validation error/);

    for (const line of host.stdoutLines) {
      const message = JSON.parse(line);
      assert.equal(message.jsonrpc, "2.0");
      assert.ok(!line.includes("[moon-warc-mcp]"), "log lines must never appear on stdout");
    }

    host.closeStdin();
    const exit = await host.waitExit();
    assert.equal(exit.code, 0);
    assert.equal(exit.signal, null);
    assert.match(host.stderr(), /\[moon-warc-mcp\] INFO server started/);
    assert.match(host.stderr(), /\[moon-warc-mcp\] INFO shutting down reason="stdin end" code=0/);
  } finally {
    host.child.kill("SIGKILL");
    host.cleanup();
  }
});

test("raw JSON-RPC tools/call rejects top-level identity fields with the error envelope", async () => {
  const host = createRawHost();
  try {
    await initialize(host);
    const res = await host.request("tools/call", {
      name: "inspect_archive",
      arguments: { archive_id: `arc_${"0".repeat(26)}` },
      tenant_id: "ignored-tenant",
    });
    assert.equal(res.result.isError, true);
    const sc = res.result.structuredContent;
    assert.equal(sc.ok, false);
    assert.equal(sc.error.code, "E_INVALID_ARGUMENT");
    assert.equal(sc.error.details.field, "tenant_id");
    assert.equal(sc.provenance.tool, "inspect_archive");
  } finally {
    host.child.kill("SIGKILL");
    host.cleanup();
  }
});

test("server writes nothing to stdout before a request and stays alive while stdin is open", async () => {
  const host = createRawHost();
  try {
    const deadline = Date.now() + 5000;
    while (!/\[moon-warc-mcp\] INFO server started/.test(host.stderr()) && Date.now() < deadline) {
      await new Promise((resolve) => setTimeout(resolve, 25));
    }
    assert.equal(host.exited, null);
    assert.equal(host.stdoutLines.length, 0);
    assert.match(host.stderr(), /\[moon-warc-mcp\] INFO server started/);
    await initialize(host);
    assert.equal(host.exited, null);
    host.closeStdin();
    const exit = await host.waitExit();
    assert.equal(exit.code, 0);
  } finally {
    host.child.kill("SIGKILL");
    host.cleanup();
  }
});

test("server exits cleanly with code 0 on SIGTERM and SIGINT", async () => {
  for (const signal of ["SIGTERM", "SIGINT"]) {
    const host = createRawHost();
    try {
      await initialize(host);
      host.child.kill(signal);
      const exit = await host.waitExit();
      assert.equal(exit.code, 0, `expected exit code 0 for ${signal}`);
      assert.equal(exit.signal, null);
      assert.match(host.stderr(), new RegExp(`shutting down reason=${signal} code=0`));
    } finally {
      host.child.kill("SIGKILL");
      host.cleanup();
    }
  }
});

test("stdout stays protocol-only when tool calls fail", async () => {
  const host = createRawHost();
  try {
    await initialize(host);
    const directory = await host.request("tools/call", {
      name: "register_archive",
      arguments: { source: { kind: "path", path: REPO_ROOT } },
    });
    assert.equal(directory.result.isError, true);
    assert.equal(directory.result.structuredContent.error.code, "E_PATH_NOT_FOUND");

    const missing = await host.request("tools/call", {
      name: "validate_archive",
      arguments: { archive_id: `arc_${"1".repeat(26)}` },
    });
    assert.equal(missing.result.isError, true);
    assert.equal(missing.result.structuredContent.error.code, "E_NOT_FOUND");

    for (const line of host.stdoutLines) {
      const message = JSON.parse(line);
      assert.equal(message.jsonrpc, "2.0");
      assert.ok(!line.includes("[moon-warc-mcp]"));
    }
    host.closeStdin();
    const exit = await host.waitExit();
    assert.equal(exit.code, 0);
  } finally {
    host.child.kill("SIGKILL");
    host.cleanup();
  }
});
