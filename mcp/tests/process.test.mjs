import assert from "node:assert/strict";
import { spawn } from "node:child_process";
import { test } from "node:test";
import { REPO_ROOT, SAMPLE_WACZ, SERVER_ENTRY, serverEnv } from "./helpers.mjs";

function createRawHost(env = { MOON_WARC_MCP_LOG_LEVEL: "info" }) {
  const child = spawn(process.execPath, [SERVER_ENTRY], {
    cwd: REPO_ROOT,
    env: serverEnv(env),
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
  assert.equal(response.result.serverInfo.version, "0.1.0");
  assert.ok(response.result.capabilities.tools);
  host.notify("notifications/initialized");
  return response.result;
}

test("independent raw JSON-RPC host completes initialize, tools/list, inspect, validate, and errors", async () => {
  const host = createRawHost();
  try {
    const init = await initialize(host);
    assert.equal(init.protocolVersion, "2025-06-18");

    const list = await host.request("tools/list", {});
    const names = list.result.tools.map((tool) => tool.name).sort();
    assert.deepEqual(names, ["inspect_archive", "validate_archive"]);

    const inspect = await host.request("tools/call", {
      name: "inspect_archive",
      arguments: { path: SAMPLE_WACZ },
    });
    assert.equal(inspect.result.isError, false);
    const inspectSc = inspect.result.structuredContent;
    assert.equal(inspectSc.status, "ok");
    assert.equal(inspectSc.data.format, "wacz");
    assert.equal(inspectSc.data.records, 5);
    assert.equal(inspectSc.provenance.engine_version, "0.8.8");
    assert.equal(inspectSc.provenance.client_name, "raw-jsonrpc-host");
    assert.equal(inspectSc.provenance.client_version, "0.1.0");
    assert.equal(inspectSc.provenance.protocol_version, "2025-06-18");
    assert.ok(inspectSc.provenance.archive_id.startsWith("sha256:"));
    assert.equal(inspect.result.content[0].type, "text");
    assert.deepEqual(JSON.parse(inspect.result.content[0].text), inspectSc);

    const validate = await host.request("tools/call", {
      name: "validate_archive",
      arguments: { path: SAMPLE_WACZ },
    });
    assert.equal(validate.result.isError, false);
    assert.equal(validate.result.structuredContent.status, "valid");
    assert.equal(validate.result.structuredContent.data.valid, true);
    assert.equal(validate.result.structuredContent.provenance.client_name, "raw-jsonrpc-host");

    const missing = await host.request("tools/call", {
      name: "inspect_archive",
      arguments: { path: "/nonexistent/moon-warc-missing.wacz" },
    });
    assert.equal(missing.result.isError, true);
    assert.equal(missing.result.structuredContent.status, "error");
    assert.equal(missing.result.structuredContent.errors[0].code, "FILE_NOT_FOUND");

    const badArgs = await host.request("tools/call", {
      name: "inspect_archive",
      arguments: { path: SAMPLE_WACZ, unexpected: "value" },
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
  }
});

test("server writes nothing to stdout before a request and stays alive while stdin is open", async () => {
  const host = createRawHost();
  try {
    await new Promise((resolve) => setTimeout(resolve, 300));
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
    }
  }
});

test("stdout stays protocol-only when tool calls fail", async () => {
  const host = createRawHost();
  try {
    await initialize(host);
    const directory = await host.request("tools/call", {
      name: "inspect_archive",
      arguments: { path: REPO_ROOT },
    });
    assert.equal(directory.result.isError, true);
    assert.equal(directory.result.structuredContent.errors[0].code, "IS_DIRECTORY");

    const missing = await host.request("tools/call", {
      name: "validate_archive",
      arguments: { path: "/nonexistent/another-missing.warc" },
    });
    assert.equal(missing.result.isError, true);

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
  }
});
