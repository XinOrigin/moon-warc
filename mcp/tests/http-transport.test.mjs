import assert from "node:assert/strict";
import { spawnSync } from "node:child_process";
import { createHash } from "node:crypto";
import path from "node:path";
import { test } from "node:test";
import { DatabaseSync } from "node:sqlite";
import { requestHash, stripControlFields } from "../dist/canonical.js";
import {
  createToken,
  findFreePort,
  listTokens,
  makeTempDir,
  nodeServerArgs,
  rawHttpRequest,
  REPO_ROOT,
  revokeToken,
  runTokenCli,
  SAMPLE_WACZ,
  SAMPLE_WARC,
  SAMPLE_WARC_GZ,
  serverEnv,
  startHttpServerProcess,
  startHttpsFixtureServer,
} from "./helpers.mjs";

function openDb(home) {
  const db = new DatabaseSync(path.join(home, "metadata.sqlite3"));
  db.exec("PRAGMA busy_timeout = 5000;");
  return db;
}

function rpcBody(method, params, id = 1) {
  return JSON.stringify({ jsonrpc: "2.0", id, method, params });
}

test("HTTP transport exposes the same tool contract, envelopes, and provenance as stdio", async () => {
  const tmp = makeTempDir("moon-warc-http-contract-");
  const fixtures = await startHttpsFixtureServer([REPO_ROOT]);
  const server = await startHttpServerProcess({
    home: tmp.dir,
    env: {
      MOON_WARC_TEST_ALLOW_ORIGIN: fixtures.origin,
      NODE_EXTRA_CA_CERTS: fixtures.certPath,
      MOON_WARC_TENANT_ID: "acme",
      MOON_WARC_AGENT_ID: "agent-a",
      MOON_WARC_SCOPES: "read,write,run,cancel",
    },
  });
  try {
    const init = await server.initialize();
    assert.equal(init.protocolVersion, "2025-11-25");
    assert.equal(init.serverInfo.name, "moon-warc-mcp");
    assert.equal(init.serverInfo.version, "0.9.0");

    const tools = await server.listTools();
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
      assert.equal(tool.inputSchema.additionalProperties, false, tool.name);
      assert.ok(Array.isArray(tool.outputSchema.oneOf), tool.name);
    }

    const registerArgs = { source: { kind: "url", url: fixtures.urlFor(SAMPLE_WARC_GZ) } };
    const register = await server.callTool("register_archive", registerArgs);
    assert.equal(register.isError, false);
    const registerSc = register.structuredContent;
    assert.deepEqual(Object.keys(registerSc).sort(), ["job", "ok", "provenance", "result", "status", "warnings"]);
    assert.equal(register.content[0].text, JSON.stringify(registerSc));
    assert.equal(registerSc.ok, true);
    assert.equal(registerSc.status, "completed");
    assert.equal(registerSc.job, null);
    assert.equal(registerSc.result.format, "warc.gz");
    assert.equal(registerSc.result.source.kind, "url");
    assert.equal(registerSc.provenance.tenant_id, "acme");
    assert.equal(registerSc.provenance.agent_id, "agent-a");
    assert.equal(registerSc.provenance.content_trust, "mixed");
    assert.equal(registerSc.provenance.inputs_hash, requestHash(stripControlFields(registerArgs)));
    assert.match(registerSc.provenance.request_id, /^req_[0-9A-HJKMNP-TV-Z]{26}$/);
    const archiveId = registerSc.result.archive_id;

    const inspectArgs = { archive_id: archiveId };
    const inspect = await server.callTool("inspect_archive", inspectArgs);
    assert.equal(inspect.isError, false);
    assert.equal(inspect.structuredContent.result.records, 4);
    assert.equal(inspect.structuredContent.provenance.tenant_id, "acme");
    assert.equal(inspect.structuredContent.provenance.agent_id, "agent-a");
    assert.equal(inspect.structuredContent.provenance.content_trust, "untrusted");
    assert.equal(inspect.structuredContent.provenance.inputs_hash, requestHash(stripControlFields(inspectArgs)));

    const validate = await server.callTool("validate_archive", { archive_id: archiveId, mode: "strict" });
    assert.equal(validate.isError, false);
    assert.equal(validate.structuredContent.result.valid, true);
    assert.equal(validate.structuredContent.provenance.tenant_id, "acme");

    const search = await server.callTool("search_snapshots", { archive_id: archiveId });
    assert.equal(search.isError, false);
    assert.equal(search.structuredContent.result.items.length, 4);
    const snapshotId = search.structuredContent.result.items[0].snapshot_id;

    const get = await server.callTool("get_snapshot", { archive_id: archiveId, snapshot_id: snapshotId });
    assert.equal(get.isError, false);
    assert.equal(get.structuredContent.result.snapshot_id, snapshotId);
    assert.deepEqual(get.structuredContent.provenance.snapshot_ids, [snapshotId]);

    const compare = await server.callTool("compare_snapshots", {
      left: { archive_id: archiveId, snapshot_id: snapshotId },
      right: { archive_id: archiveId, snapshot_id: snapshotId },
    });
    assert.equal(compare.isError, false);
    assert.equal(compare.structuredContent.result.body.equal, true);

    const missing = await server.callTool("inspect_archive", { archive_id: `arc_${"0".repeat(26)}` });
    assert.equal(missing.isError, true);
    assert.deepEqual(Object.keys(missing.structuredContent).sort(), ["error", "ok", "provenance"]);
    assert.equal(missing.structuredContent.error.code, "E_NOT_FOUND");
    assert.equal(missing.structuredContent.provenance.tenant_id, "acme");
    assert.equal(missing.structuredContent.provenance.agent_id, "agent-a");

    const pathSource = await server.callTool("register_archive", {
      source: { kind: "path", path: SAMPLE_WARC },
    });
    assert.equal(pathSource.isError, true);
    assert.equal(pathSource.structuredContent.error.code, "E_FORBIDDEN");
    assert.equal(pathSource.structuredContent.error.details.reason, "http_path_source_forbidden");

    const statelessList = await server.postRpc(
      { jsonrpc: "2.0", id: 9001, method: "tools/list", params: {} },
      { protocolVersion: null },
    );
    assert.equal(statelessList.status, 200);
    assert.equal(statelessList.json.result.tools.length, 12);
    assert.equal(statelessList.headers.get("mcp-session-id"), null);

    const foreignSession = await server.postRpc(
      { jsonrpc: "2.0", id: 9002, method: "tools/list", params: {} },
      { headers: { "Mcp-Session-Id": "foreign-session-id" } },
    );
    assert.equal(foreignSession.status, 200);
    assert.equal(foreignSession.headers.get("mcp-session-id"), null);

    const foreignSessionNoAuth = await server.postRpc(
      { jsonrpc: "2.0", id: 9003, method: "tools/list", params: {} },
      { token: null, headers: { "Mcp-Session-Id": "foreign-session-id" } },
    );
    assert.equal(foreignSessionNoAuth.status, 401);
  } finally {
    await server.close();
    await fixtures.close();
    tmp.cleanup();
  }
});

test("bearer auth matrix rejects missing, malformed, invalid, expired, and revoked tokens", async () => {
  const tmp = makeTempDir("moon-warc-http-auth-");
  const expired = createToken(tmp.dir, {
    tenantId: "acme",
    agentId: "agent-expired",
    expiresAt: new Date(Date.now() - 60_000).toISOString(),
  });
  const revoked = createToken(tmp.dir, { tenantId: "acme", agentId: "agent-revoked" });
  revokeToken(tmp.dir, revoked.token_id);
  const valid = createToken(tmp.dir, { tenantId: "acme", agentId: "agent-valid" });
  const server = await startHttpServerProcess({ home: tmp.dir, token: valid.token });
  try {
    const body = rpcBody("tools/list", {});
    const baseHeaders = { "Content-Type": "application/json", Accept: "application/json, text/event-stream" };

    const missing = await rawHttpRequest({ port: server.port, method: "POST", headers: baseHeaders, body });
    assert.equal(missing.status, 401);
    assert.match(String(missing.headers["www-authenticate"]), /^Bearer /);
    assert.equal(JSON.parse(missing.body).code, "E_UNAUTHENTICATED");

    const malformed = await rawHttpRequest({
      port: server.port,
      method: "POST",
      headers: { ...baseHeaders, Authorization: "Basic abc123" },
      body,
    });
    assert.equal(malformed.status, 401);
    assert.equal(JSON.parse(malformed.body).reason, "malformed_token");

    const invalid = await rawHttpRequest({
      port: server.port,
      method: "POST",
      headers: { ...baseHeaders, Authorization: "Bearer mwc_not-a-real-token" },
      body,
    });
    assert.equal(invalid.status, 401);
    assert.equal(JSON.parse(invalid.body).reason, "invalid_token");

    const expiredRes = await rawHttpRequest({
      port: server.port,
      method: "POST",
      headers: { ...baseHeaders, Authorization: `Bearer ${expired.token}` },
      body,
    });
    assert.equal(expiredRes.status, 401);
    assert.equal(JSON.parse(expiredRes.body).reason, "expired_token");

    const revokedRes = await rawHttpRequest({
      port: server.port,
      method: "POST",
      headers: { ...baseHeaders, Authorization: `Bearer ${revoked.token}` },
      body,
    });
    assert.equal(revokedRes.status, 401);
    assert.equal(JSON.parse(revokedRes.body).reason, "revoked_token");

    const ok = await rawHttpRequest({
      port: server.port,
      method: "POST",
      headers: { ...baseHeaders, Authorization: `Bearer ${valid.token}` },
      body,
    });
    assert.equal(ok.status, 200);
    assert.equal(JSON.parse(ok.body).result.tools.length, 12);

    const db = openDb(tmp.dir);
    try {
      const rows = db
        .prepare("SELECT action, outcome, error_code, detail_json FROM audit_events WHERE action = 'authenticate' ORDER BY rowid")
        .all();
      assert.equal(rows.length, 5);
      for (const row of rows) {
        assert.equal(row.outcome, "denied");
        assert.equal(row.error_code, "E_UNAUTHENTICATED");
        assert.ok(!String(row.detail_json).includes("mwc_"));
      }
      const tokenRows = db.prepare("SELECT token_hash FROM tokens").all();
      for (const row of tokenRows) {
        assert.match(row.token_hash, /^sha256:[0-9a-f]{64}$/);
      }
    } finally {
      db.close();
    }
    for (const raw of [expired.token, revoked.token, valid.token]) {
      assert.ok(!server.stderr().includes(raw), "raw tokens must never be logged");
    }
  } finally {
    await server.close();
    tmp.cleanup();
  }
});

test("scopes are enforced per tool over HTTP and denials are audited", async () => {
  const tmp = makeTempDir("moon-warc-http-scopes-");
  const fixtures = await startHttpsFixtureServer([REPO_ROOT]);
  const writer = createToken(tmp.dir, { tenantId: "acme", agentId: "agent-writer" });
  const reader = createToken(tmp.dir, { tenantId: "acme", agentId: "agent-reader", scopes: "read" });
  const server = await startHttpServerProcess({
    home: tmp.dir,
    token: writer.token,
    env: {
      MOON_WARC_TEST_ALLOW_ORIGIN: fixtures.origin,
      NODE_EXTRA_CA_CERTS: fixtures.certPath,
    },
  });
  try {
    await server.initialize();
    const registered = await server.callTool("register_archive", {
      source: { kind: "url", url: fixtures.urlFor(SAMPLE_WACZ) },
      visibility: "tenant",
    });
    assert.equal(registered.isError, false);
    const archiveId = registered.structuredContent.result.archive_id;

    const inspect = await server.callTool("inspect_archive", { archive_id: archiveId }, { token: reader.token });
    assert.equal(inspect.isError, false);
    assert.equal(inspect.structuredContent.provenance.agent_id, "agent-reader");

    const registerDenied = await server.callTool(
      "register_archive",
      { source: { kind: "url", url: fixtures.urlFor(SAMPLE_WARC) } },
      { token: reader.token },
    );
    assert.equal(registerDenied.isError, true);
    assert.equal(registerDenied.structuredContent.error.code, "E_FORBIDDEN");
    assert.equal(registerDenied.structuredContent.error.details.required_scope, "write");

    const validateDenied = await server.callTool("validate_archive", { archive_id: archiveId }, { token: reader.token });
    assert.equal(validateDenied.isError, true);
    assert.equal(validateDenied.structuredContent.error.code, "E_FORBIDDEN");
    assert.equal(validateDenied.structuredContent.error.details.required_scope, "run");

    const db = openDb(tmp.dir);
    try {
      const rows = db
        .prepare("SELECT tool_name, outcome, error_code, agent_id FROM audit_events WHERE agent_id = 'agent-reader' AND error_code = 'E_FORBIDDEN' ORDER BY tool_name")
        .all();
      assert.deepEqual(
        rows.map((row) => [row.tool_name, row.error_code]),
        [
          ["register_archive", "E_FORBIDDEN"],
          ["validate_archive", "E_FORBIDDEN"],
        ],
      );
    } finally {
      db.close();
    }
  } finally {
    await server.close();
    await fixtures.close();
    tmp.cleanup();
  }
});

test("Host and Origin validation blocks rebinding and cross-origin requests", async () => {
  const tmp = makeTempDir("moon-warc-http-host-");
  const server = await startHttpServerProcess({ home: tmp.dir });
  try {
    const body = rpcBody("tools/list", {});
    const auth = `Bearer ${server.token}`;
    const baseHeaders = {
      "Content-Type": "application/json",
      Accept: "application/json, text/event-stream",
      Authorization: auth,
    };

    const badHost = await rawHttpRequest({
      port: server.port,
      method: "POST",
      headers: { ...baseHeaders, Host: "evil.example" },
      body,
    });
    assert.equal(badHost.status, 421);

    const goodHost = await rawHttpRequest({
      port: server.port,
      method: "POST",
      headers: { ...baseHeaders, Host: `127.0.0.1:${server.port}` },
      body,
    });
    assert.equal(goodHost.status, 200);

    const badOrigin = await rawHttpRequest({
      port: server.port,
      method: "POST",
      headers: { ...baseHeaders, Origin: "https://evil.example" },
      body,
    });
    assert.equal(badOrigin.status, 403);
    assert.equal(badOrigin.headers["access-control-allow-origin"], undefined);

    const goodOrigin = await rawHttpRequest({
      port: server.port,
      method: "POST",
      headers: { ...baseHeaders, Origin: `http://127.0.0.1:${server.port}` },
      body,
    });
    assert.equal(goodOrigin.status, 200);
    assert.equal(goodOrigin.headers["access-control-allow-origin"], `http://127.0.0.1:${server.port}`);
    assert.equal(goodOrigin.headers["vary"], "Origin");

    const preflight = await rawHttpRequest({
      port: server.port,
      method: "OPTIONS",
      headers: { Origin: `http://127.0.0.1:${server.port}`, "Access-Control-Request-Method": "POST" },
    });
    assert.equal(preflight.status, 204);
    assert.equal(preflight.headers["access-control-allow-origin"], `http://127.0.0.1:${server.port}`);

    const badPreflight = await rawHttpRequest({
      port: server.port,
      method: "OPTIONS",
      headers: { Origin: "https://evil.example", "Access-Control-Request-Method": "POST" },
    });
    assert.equal(badPreflight.status, 403);

    const xfhIgnored = await rawHttpRequest({
      port: server.port,
      method: "POST",
      headers: { ...baseHeaders, Host: `127.0.0.1:${server.port}`, "X-Forwarded-Host": "evil.example" },
      body,
    });
    assert.equal(xfhIgnored.status, 200);

    const xfhNotTrusted = await rawHttpRequest({
      port: server.port,
      method: "POST",
      headers: { ...baseHeaders, Host: "evil.example", "X-Forwarded-Host": `127.0.0.1:${server.port}` },
      body,
    });
    assert.equal(xfhNotTrusted.status, 421);

    const unknownPath = await rawHttpRequest({ port: server.port, method: "GET", path: "/other" });
    assert.equal(unknownPath.status, 404);

    const getMcp = await rawHttpRequest({
      port: server.port,
      method: "GET",
      headers: { Authorization: auth, Accept: "text/event-stream" },
    });
    assert.equal(getMcp.status, 405);
    assert.equal(getMcp.headers.allow, "POST, DELETE");

    const putMcp = await rawHttpRequest({
      port: server.port,
      method: "PUT",
      headers: { ...baseHeaders },
      body,
    });
    assert.equal(putMcp.status, 405);
  } finally {
    await server.close();
    tmp.cleanup();
  }
});

test("request body limits, content type, and protocol version validation", async () => {
  const tmp = makeTempDir("moon-warc-http-body-");
  const server = await startHttpServerProcess({
    home: tmp.dir,
    env: { MOON_WARC_HTTP_MAX_BODY_BYTES: "1024" },
  });
  try {
    const auth = `Bearer ${server.token}`;
    const tooLarge = await rawHttpRequest({
      port: server.port,
      method: "POST",
      headers: {
        "Content-Type": "application/json",
        Accept: "application/json, text/event-stream",
        Authorization: auth,
      },
      body: JSON.stringify({ jsonrpc: "2.0", id: 1, method: "tools/list", params: { pad: "x".repeat(2048) } }),
    });
    assert.equal(tooLarge.status, 413);
    assert.equal(JSON.parse(tooLarge.body).code, "E_LIMIT_EXCEEDED");

    const wrongType = await rawHttpRequest({
      port: server.port,
      method: "POST",
      headers: { "Content-Type": "text/plain", Accept: "application/json, text/event-stream", Authorization: auth },
      body: rpcBody("tools/list", {}),
    });
    assert.equal(wrongType.status, 415);

    const badJson = await rawHttpRequest({
      port: server.port,
      method: "POST",
      headers: { "Content-Type": "application/json", Accept: "application/json, text/event-stream", Authorization: auth },
      body: "{not json",
    });
    assert.equal(badJson.status, 400);
    assert.equal(JSON.parse(badJson.body).error.code, -32700);

    const badVersion = await rawHttpRequest({
      port: server.port,
      method: "POST",
      headers: {
        "Content-Type": "application/json",
        Accept: "application/json, text/event-stream",
        Authorization: auth,
        "MCP-Protocol-Version": "1999-01-01",
      },
      body: rpcBody("tools/list", {}),
    });
    assert.equal(badVersion.status, 400);
    assert.match(badVersion.body, /Unsupported protocol version/);
  } finally {
    await server.close();
    tmp.cleanup();
  }
});

test("rate limits return 429 with Retry-After and audit denials", async () => {
  const tmp = makeTempDir("moon-warc-http-rate-");
  const server = await startHttpServerProcess({
    home: tmp.dir,
    env: { MOON_WARC_HTTP_RATE_LIMIT_RPM: "3", MOON_WARC_HTTP_JOB_SUBMIT_RPM: "2" },
  });
  try {
    const auth = `Bearer ${server.token}`;
    const headers = {
      "Content-Type": "application/json",
      Accept: "application/json, text/event-stream",
      Authorization: auth,
    };
    for (let i = 0; i < 3; i += 1) {
      const ok = await rawHttpRequest({ port: server.port, method: "POST", headers, body: rpcBody("tools/list", {}, i + 1) });
      assert.equal(ok.status, 200, `request ${i + 1}`);
    }
    const limited = await rawHttpRequest({ port: server.port, method: "POST", headers, body: rpcBody("tools/list", {}, 4) });
    assert.equal(limited.status, 429);
    assert.ok(Number(limited.headers["retry-after"]) >= 1);
    const limitedBody = JSON.parse(limited.body);
    assert.equal(limitedBody.error.data.code, "E_RATE_LIMITED");
    assert.equal(limitedBody.error.data.details.scope, "token");

    const db = openDb(tmp.dir);
    try {
      const row = db
        .prepare("SELECT action, outcome, error_code FROM audit_events WHERE action = 'rate_limit' ORDER BY rowid DESC LIMIT 1")
        .get();
      assert.equal(row.outcome, "denied");
      assert.equal(row.error_code, "E_RATE_LIMITED");
    } finally {
      db.close();
    }
  } finally {
    await server.close();
    tmp.cleanup();
  }

  const tmp2 = makeTempDir("moon-warc-http-job-rate-");
  const server2 = await startHttpServerProcess({
    home: tmp2.dir,
    env: { MOON_WARC_HTTP_RATE_LIMIT_RPM: "100", MOON_WARC_HTTP_JOB_SUBMIT_RPM: "2" },
  });
  try {
    await server2.initialize();
    const missingId = `arc_${"0".repeat(26)}`;
    for (let i = 0; i < 2; i += 1) {
      const res = await server2.callTool("validate_archive", { archive_id: missingId });
      assert.equal(res.isError, true);
      assert.equal(res.structuredContent.error.code, "E_NOT_FOUND");
    }
    const limited = await server2.postRpc({
      jsonrpc: "2.0",
      id: 77,
      method: "tools/call",
      params: { name: "validate_archive", arguments: { archive_id: missingId } },
    });
    assert.equal(limited.status, 429);
    assert.equal(limited.json.error.data.code, "E_RATE_LIMITED");
    assert.equal(limited.json.error.data.details.scope, "agent");
  } finally {
    await server2.close();
    tmp2.cleanup();
  }
});

test("storage quotas and job concurrency caps are enforced", async () => {
  const fixtures = await startHttpsFixtureServer([REPO_ROOT]);

  const tmpAgent = makeTempDir("moon-warc-http-agent-quota-");
  const agentServer = await startHttpServerProcess({
    home: tmpAgent.dir,
    env: {
      MOON_WARC_TEST_ALLOW_ORIGIN: fixtures.origin,
      NODE_EXTRA_CA_CERTS: fixtures.certPath,
      MOON_WARC_AGENT_QUOTA_BYTES: "1000",
    },
  });
  try {
    await agentServer.initialize();
    const res = await agentServer.callTool("register_archive", {
      source: { kind: "url", url: fixtures.urlFor(SAMPLE_WARC) },
    });
    assert.equal(res.isError, true);
    assert.equal(res.structuredContent.error.code, "E_LIMIT_EXCEEDED");
    assert.equal(res.structuredContent.error.details.limit, "AGENT_QUOTA_BYTES");
    assert.equal(res.structuredContent.error.details.quota, "agent");
  } finally {
    await agentServer.close();
    tmpAgent.cleanup();
  }

  const tmpTenant = makeTempDir("moon-warc-http-tenant-quota-");
  const tenantServer = await startHttpServerProcess({
    home: tmpTenant.dir,
    env: {
      MOON_WARC_TEST_ALLOW_ORIGIN: fixtures.origin,
      NODE_EXTRA_CA_CERTS: fixtures.certPath,
      MOON_WARC_TENANT_QUOTA_BYTES: "1000",
    },
  });
  try {
    await tenantServer.initialize();
    const res = await tenantServer.callTool("register_archive", {
      source: { kind: "url", url: fixtures.urlFor(SAMPLE_WARC) },
    });
    assert.equal(res.isError, true);
    assert.equal(res.structuredContent.error.code, "E_LIMIT_EXCEEDED");
    assert.equal(res.structuredContent.error.details.limit, "TENANT_QUOTA_BYTES");
    assert.equal(res.structuredContent.error.details.quota, "tenant");
  } finally {
    await tenantServer.close();
    tmpTenant.cleanup();
  }

  const tmpJobs = makeTempDir("moon-warc-http-job-cap-");
  const jobServer = await startHttpServerProcess({
    home: tmpJobs.dir,
    env: {
      MOON_WARC_TEST_ALLOW_ORIGIN: fixtures.origin,
      NODE_EXTRA_CA_CERTS: fixtures.certPath,
    },
  });
  try {
    await jobServer.initialize();
    const registered = await jobServer.callTool("register_archive", {
      source: { kind: "url", url: fixtures.urlFor(SAMPLE_WARC) },
    });
    assert.equal(registered.isError, false);
    const archiveId = registered.structuredContent.result.archive_id;
    for (const key of ["job-cap-key-0001", "job-cap-key-0002"]) {
      const accepted = await jobServer.callTool("validate_archive", {
        archive_id: archiveId,
        idempotency_key: key,
        async: true,
      });
      assert.equal(accepted.isError, false);
      assert.equal(accepted.structuredContent.status, "accepted");
    }
    const capped = await jobServer.callTool("validate_archive", {
      archive_id: archiveId,
      idempotency_key: "job-cap-key-0003",
      async: true,
    });
    assert.equal(capped.isError, true);
    assert.equal(capped.structuredContent.error.code, "E_RATE_LIMITED");
    assert.equal(capped.structuredContent.error.details.scope, "agent");
    assert.equal(capped.structuredContent.error.details.limit, "MAX_CONCURRENT_JOBS_PER_AGENT");
  } finally {
    await jobServer.close();
    await fixtures.close();
    tmpJobs.cleanup();
  }
});

test("token CLI stores only hashes and supports list and revoke", () => {
  const tmp = makeTempDir("moon-warc-token-cli-");
  try {
    const issued = createToken(tmp.dir, { tenantId: "acme", agentId: "agent-cli" });
    assert.match(issued.token, /^mwc_[A-Za-z0-9_-]{40,}$/);
    assert.match(issued.token_id, /^tok_[0-9A-HJKMNP-TV-Z]{26}$/);
    assert.deepEqual(issued.scopes, ["read", "write", "run", "cancel"]);

    const listed = listTokens(tmp.dir, "acme");
    assert.equal(listed.length, 1);
    assert.equal(listed[0].token_id, issued.token_id);
    assert.equal(listed[0].token, undefined);
    assert.equal(listed[0].token_hash, undefined);

    const db = openDb(tmp.dir);
    try {
      const row = db.prepare("SELECT * FROM tokens WHERE token_id = ?").get(issued.token_id);
      const expectedHash = `sha256:${createHash("sha256").update(issued.token).digest("hex")}`;
      assert.equal(row.token_hash, expectedHash);
      assert.ok(!JSON.stringify(row).includes(issued.token));
    } finally {
      db.close();
    }

    const revoked = revokeToken(tmp.dir, issued.token_id);
    assert.equal(revoked.token_id, issued.token_id);
    assert.ok(revoked.revoked_at);
    const again = revokeToken(tmp.dir, issued.token_id);
    assert.equal(again.revoked_at, revoked.revoked_at);
    const after = listTokens(tmp.dir, "acme");
    assert.equal(after[0].revoked_at, revoked.revoked_at);

    assert.throws(
      () => runTokenCli(tmp.dir, ["revoke", "--token-id", `tok_${"0".repeat(26)}`]),
      /token not found/,
    );
  } finally {
    tmp.cleanup();
  }
});

test("non-loopback bind is refused without --allow-insecure-bind", async () => {
  const tmp = makeTempDir("moon-warc-http-bind-");
  try {
    const port = await findFreePort();
    const result = spawnSync(
      process.execPath,
      [...nodeServerArgs(), "--transport", "http", "--host", "0.0.0.0", "--port", String(port)],
      {
        cwd: REPO_ROOT,
        env: serverEnv({ MOON_WARC_HOME: tmp.dir, MOON_WARC_MCP_LOG_LEVEL: "error" }),
        encoding: "utf8",
        timeout: 15000,
      },
    );
    assert.equal(result.status, 1);
    assert.match(result.stderr, /Refusing to bind non-loopback address/);
  } finally {
    tmp.cleanup();
  }
});
