import assert from "node:assert/strict";
import path from "node:path";
import { test } from "node:test";
import { DatabaseSync } from "node:sqlite";
import {
  connectSdkHost,
  createToken,
  makeTempDir,
  registerArchive,
  REPO_ROOT,
  SAMPLE_WACZ,
  SAMPLE_WARC,
  SAMPLE_WARC_GZ,
  startHttpServerProcess,
  startHttpsFixtureServer,
} from "./helpers.mjs";

const FIXTURES_DIR = path.join(REPO_ROOT, "mcp", "acceptance", "fixtures");
const HISTORY_WARC = path.join(FIXTURES_DIR, "history.warc");

function openDb(home) {
  const db = new DatabaseSync(path.join(home, "metadata.sqlite3"));
  db.exec("PRAGMA busy_timeout = 5000;");
  return db;
}

test("3-agent HTTP isolation: cross-agent E_FORBIDDEN, cross-tenant E_NOT_FOUND, audit denials, no cross-agent reads or mutations", async () => {
  const tmp = makeTempDir("moon-warc-http-isolation-");
  const fixtures = await startHttpsFixtureServer([REPO_ROOT, FIXTURES_DIR]);
  const tokenA = createToken(tmp.dir, { tenantId: "acme", agentId: "agent-a" });
  const tokenB = createToken(tmp.dir, { tenantId: "acme", agentId: "agent-b" });
  const tokenC = createToken(tmp.dir, { tenantId: "acme", agentId: "agent-c" });
  const tokenX = createToken(tmp.dir, { tenantId: "beta", agentId: "agent-x" });
  const tokenReadOnly = createToken(tmp.dir, { tenantId: "acme", agentId: "agent-readonly", scopes: "read" });
  const server = await startHttpServerProcess({
    home: tmp.dir,
    env: {
      MOON_WARC_TEST_ALLOW_ORIGIN: fixtures.origin,
      NODE_EXTRA_CA_CERTS: fixtures.certPath,
    },
  });
  try {
    await server.initialize({ token: tokenA.token });
    const tools = await server.listTools({ token: tokenA.token });
    const toolNames = tools.map((tool) => tool.name).sort();
    assert.ok(toolNames.includes("register_archive"));
    assert.ok(toolNames.includes("cancel_job"));
    assert.ok(toolNames.includes("get_job_status"));

    const register = async (token, filePath, extra = {}) => {
      const res = await server.callTool(
        "register_archive",
        { source: { kind: "url", url: fixtures.urlFor(filePath) }, ...extra },
        { token },
      );
      assert.equal(res.isError, false, JSON.stringify(res.structuredContent));
      return res.structuredContent.result;
    };
    const archiveA = await register(tokenA.token, SAMPLE_WACZ, { title: "A private" });
    const archiveATenant = await register(tokenA.token, SAMPLE_WARC_GZ, { visibility: "tenant", title: "A tenant" });
    const archiveB = await register(tokenB.token, SAMPLE_WARC, { title: "B private" });
    const archiveC = await register(tokenC.token, HISTORY_WARC, { title: "C private" });

    const validateOwn = async (token, archiveId) => {
      const res = await server.callTool(
        "validate_archive",
        { archive_id: archiveId, store_report: true, retention: "standard" },
        { token },
      );
      assert.equal(res.isError, false, JSON.stringify(res.structuredContent));
      assert.equal(res.structuredContent.ok, true);
      assert.equal(res.structuredContent.result.valid, true);
      return {
        jobId: res.structuredContent.provenance.job_id,
        artifactId: res.structuredContent.result.artifact.artifact_id,
      };
    };
    const ownA = await validateOwn(tokenA.token, archiveA.archive_id);
    const ownB = await validateOwn(tokenB.token, archiveB.archive_id);
    const ownC = await validateOwn(tokenC.token, archiveC.archive_id);
    assert.match(ownA.jobId, /^job_[0-9A-HJKMNP-TV-Z]{26}$/);
    assert.match(ownA.artifactId, /^art_[0-9A-HJKMNP-TV-Z]{26}$/);

    const privateCalls = [
      ["inspect_archive", { archive_id: archiveA.archive_id }],
      ["search_snapshots", { archive_id: archiveA.archive_id }],
      ["get_snapshot", { archive_id: archiveA.archive_id, url: "https://example.test/" }],
      [
        "compare_snapshots",
        {
          left: { archive_id: archiveA.archive_id, url: "https://example.test/" },
          right: { archive_id: archiveA.archive_id, url: "https://example.test/" },
        },
      ],
      ["validate_archive", { archive_id: archiveA.archive_id }],
    ];

    for (const [tool, args] of privateCalls) {
      const res = await server.callTool(tool, args, { token: tokenB.token });
      assert.equal(res.isError, true, tool);
      assert.equal(res.structuredContent.error.code, "E_FORBIDDEN", tool);
      assert.equal(res.structuredContent.error.details.reason, "private_archive", tool);
      assert.equal(res.structuredContent.provenance.tenant_id, "acme", tool);
      assert.equal(res.structuredContent.provenance.agent_id, "agent-b", tool);
      const serialized = JSON.stringify(res.structuredContent);
      assert.ok(!serialized.includes("agent-a"), `${tool} error must not leak owner identity`);
      assert.ok(!serialized.includes("A private"), `${tool} error must not leak archive metadata`);
      assert.ok(!serialized.includes(tmp.dir), `${tool} error must not leak server paths`);
    }

    for (const [tool, args] of privateCalls) {
      const res = await server.callTool(tool, args, { token: tokenX.token });
      assert.equal(res.isError, true, tool);
      assert.equal(res.structuredContent.error.code, "E_NOT_FOUND", tool);
      assert.equal(res.structuredContent.provenance.tenant_id, "beta", tool);
      assert.equal(res.structuredContent.provenance.agent_id, "agent-x", tool);
      const serialized = JSON.stringify(res.structuredContent);
      assert.ok(!serialized.includes("agent-a"), `${tool} cross-tenant error must not leak owner`);
      assert.ok(!serialized.includes("acme"), `${tool} cross-tenant error must not leak tenant`);
    }

    const tenantRead = await server.callTool(
      "inspect_archive",
      { archive_id: archiveATenant.archive_id },
      { token: tokenB.token },
    );
    assert.equal(tenantRead.isError, false);
    assert.equal(tenantRead.structuredContent.result.archive_id, archiveATenant.archive_id);
    assert.equal(tenantRead.structuredContent.provenance.agent_id, "agent-b");
    assert.equal(tenantRead.structuredContent.provenance.tenant_id, "acme");

    const readOnlyInspect = await server.callTool(
      "inspect_archive",
      { archive_id: archiveATenant.archive_id },
      { token: tokenReadOnly.token },
    );
    assert.equal(readOnlyInspect.isError, false);
    const readOnlyRegister = await server.callTool(
      "register_archive",
      { source: { kind: "url", url: fixtures.urlFor(SAMPLE_WARC) } },
      { token: tokenReadOnly.token },
    );
    assert.equal(readOnlyRegister.isError, true);
    assert.equal(readOnlyRegister.structuredContent.error.code, "E_FORBIDDEN");
    assert.equal(readOnlyRegister.structuredContent.error.details.required_scope, "write");
    const readOnlyValidate = await server.callTool(
      "validate_archive",
      { archive_id: archiveATenant.archive_id },
      { token: tokenReadOnly.token },
    );
    assert.equal(readOnlyValidate.isError, true);
    assert.equal(readOnlyValidate.structuredContent.error.code, "E_FORBIDDEN");
    assert.equal(readOnlyValidate.structuredContent.error.details.required_scope, "run");

    const identityInjection = await server.callTool(
      "inspect_archive",
      { archive_id: archiveATenant.archive_id, tenant_id: "beta", agent_id: "agent-x" },
      { token: tokenB.token },
    );
    assert.equal(identityInjection.isError, true);
    assert.match(identityInjection.content[0].text, /Input validation error/);

    const duplicateContent = await register(tokenB.token, SAMPLE_WACZ, { title: "B copy" });
    assert.notEqual(duplicateContent.archive_id, archiveA.archive_id);
    assert.equal(duplicateContent.deduplicated, false);
    assert.equal(duplicateContent.owner_agent_id, "agent-b");

    const db = openDb(tmp.dir);
    try {
      const archives = db
        .prepare("SELECT archive_id, tenant_id, owner_agent_id, visibility, title FROM archives ORDER BY created_at, archive_id")
        .all();
      const byId = new Map(archives.map((row) => [row.archive_id, row]));
      assert.equal(byId.get(archiveA.archive_id).owner_agent_id, "agent-a");
      assert.equal(byId.get(archiveA.archive_id).title, "A private");
      assert.equal(byId.get(archiveA.archive_id).visibility, "private");
      assert.equal(byId.get(archiveATenant.archive_id).visibility, "tenant");
      assert.equal(byId.get(archiveB.archive_id).owner_agent_id, "agent-b");
      assert.equal(byId.get(archiveC.archive_id).owner_agent_id, "agent-c");
      assert.equal(byId.get(duplicateContent.archive_id).owner_agent_id, "agent-b");

      const crossJobs = db
        .prepare("SELECT COUNT(*) AS count FROM jobs WHERE archive_id = ? AND agent_id != 'agent-a'")
        .get(archiveA.archive_id);
      assert.equal(crossJobs.count, 0);
      const ownJob = db.prepare("SELECT agent_id, tenant_id FROM jobs WHERE job_id = ?").get(ownA.jobId);
      assert.equal(ownJob.agent_id, "agent-a");
      assert.equal(ownJob.tenant_id, "acme");
      const jobB = db.prepare("SELECT agent_id FROM jobs WHERE job_id = ?").get(ownB.jobId);
      assert.equal(jobB.agent_id, "agent-b");
      const jobC = db.prepare("SELECT agent_id FROM jobs WHERE job_id = ?").get(ownC.jobId);
      assert.equal(jobC.agent_id, "agent-c");

      const artifacts = db.prepare("SELECT artifact_id, tenant_id, agent_id, archive_id FROM artifacts").all();
      const artifactById = new Map(artifacts.map((row) => [row.artifact_id, row]));
      assert.equal(artifactById.get(ownA.artifactId).agent_id, "agent-a");
      assert.equal(artifactById.get(ownA.artifactId).archive_id, archiveA.archive_id);
      assert.equal(artifactById.get(ownB.artifactId).agent_id, "agent-b");
      assert.equal(artifactById.get(ownC.artifactId).agent_id, "agent-c");
      for (const row of artifacts) {
        if (row.agent_id === "agent-b") {
          assert.notEqual(row.archive_id, archiveA.archive_id);
        }
      }

      const snapshotsA = db.prepare("SELECT COUNT(*) AS count FROM snapshots WHERE archive_id = ?").get(archiveA.archive_id);
      assert.equal(snapshotsA.count, 0, "denied search must not index another agent's archive");

      const deniedB = db
        .prepare(
          "SELECT tool_name, error_code, target_id, outcome FROM audit_events WHERE tenant_id = 'acme' AND agent_id = 'agent-b' AND error_code = 'E_FORBIDDEN' ORDER BY tool_name",
        )
        .all();
      const deniedBTools = deniedB.map((row) => row.tool_name);
      for (const tool of ["inspect_archive", "search_snapshots", "get_snapshot", "compare_snapshots", "validate_archive"]) {
        assert.ok(deniedBTools.includes(tool), `missing denied audit row for ${tool}`);
      }
      for (const row of deniedB) {
        assert.equal(row.error_code, "E_FORBIDDEN");
        assert.equal(row.target_id, archiveA.archive_id);
        assert.ok(row.outcome === "denied" || row.outcome === "error");
      }

      const deniedX = db
        .prepare(
          "SELECT tool_name, error_code, target_id, outcome FROM audit_events WHERE tenant_id = 'beta' AND agent_id = 'agent-x' AND error_code = 'E_NOT_FOUND' ORDER BY tool_name",
        )
        .all();
      const deniedXTools = deniedX.map((row) => row.tool_name);
      for (const tool of ["inspect_archive", "search_snapshots", "get_snapshot", "compare_snapshots", "validate_archive"]) {
        assert.ok(deniedXTools.includes(tool), `missing cross-tenant audit row for ${tool}`);
      }
      for (const row of deniedX) {
        assert.equal(row.target_id, archiveA.archive_id);
      }

      const auditText = JSON.stringify(db.prepare("SELECT * FROM audit_events").all());
      for (const token of [tokenA.token, tokenB.token, tokenC.token, tokenX.token, tokenReadOnly.token]) {
        assert.ok(!auditText.includes(token), "audit events must never contain raw tokens");
      }
    } finally {
      db.close();
    }
  } finally {
    await server.close();
    await fixtures.close();
    tmp.cleanup();
  }
});

test("3-agent local shared-home isolation and separate-home filesystem isolation", async () => {
  const shared = makeTempDir("moon-warc-local-isolation-");
  const separate = makeTempDir("moon-warc-local-separate-");
  try {
    const hostA = await connectSdkHost({
      env: { MOON_WARC_HOME: shared.dir, MOON_WARC_TENANT_ID: "acme", MOON_WARC_AGENT_ID: "agent-a" },
    });
    const hostB = await connectSdkHost({
      env: { MOON_WARC_HOME: shared.dir, MOON_WARC_TENANT_ID: "acme", MOON_WARC_AGENT_ID: "agent-b" },
    });
    const hostC = await connectSdkHost({
      env: { MOON_WARC_HOME: shared.dir, MOON_WARC_TENANT_ID: "acme", MOON_WARC_AGENT_ID: "agent-c" },
    });
    const hostX = await connectSdkHost({
      env: { MOON_WARC_HOME: shared.dir, MOON_WARC_TENANT_ID: "beta", MOON_WARC_AGENT_ID: "agent-x" },
    });
    const hostSeparate = await connectSdkHost({
      env: { MOON_WARC_HOME: separate.dir, MOON_WARC_TENANT_ID: "acme", MOON_WARC_AGENT_ID: "agent-b" },
    });
    try {
      const archiveA = await registerArchive(hostA, SAMPLE_WACZ, { title: "A private" });
      const archiveATenant = await registerArchive(hostA, SAMPLE_WARC_GZ, { visibility: "tenant" });
      const archiveB = await registerArchive(hostB, SAMPLE_WARC);
      const archiveC = await registerArchive(hostC, HISTORY_WARC);

      const denied = await hostB.call("inspect_archive", { archive_id: archiveA.archive_id });
      assert.equal(denied.isError, true);
      assert.equal(denied.structuredContent.error.code, "E_FORBIDDEN");
      assert.equal(denied.structuredContent.error.details.reason, "private_archive");

      const crossTenant = await hostX.call("inspect_archive", { archive_id: archiveA.archive_id });
      assert.equal(crossTenant.isError, true);
      assert.equal(crossTenant.structuredContent.error.code, "E_NOT_FOUND");

      const tenantRead = await hostB.call("inspect_archive", { archive_id: archiveATenant.archive_id });
      assert.equal(tenantRead.isError, false);
      assert.equal(tenantRead.structuredContent.provenance.agent_id, "agent-b");

      const separateRead = await hostSeparate.call("inspect_archive", { archive_id: archiveA.archive_id });
      assert.equal(separateRead.isError, true);
      assert.equal(separateRead.structuredContent.error.code, "E_NOT_FOUND");

      const db = openDb(shared.dir);
      try {
        const rows = db
          .prepare("SELECT tenant_id, agent_id, tool_name, outcome, error_code FROM audit_events WHERE outcome = 'denied' ORDER BY rowid")
          .all();
        assert.ok(
          rows.some(
            (row) =>
              row.tenant_id === "acme" &&
              row.agent_id === "agent-b" &&
              row.tool_name === "inspect_archive" &&
              row.error_code === "E_FORBIDDEN",
          ),
        );
        assert.ok(
          rows.some(
            (row) =>
              row.tenant_id === "beta" &&
              row.agent_id === "agent-x" &&
              row.tool_name === "inspect_archive" &&
              row.error_code === "E_NOT_FOUND",
          ),
        );
        const owners = db
          .prepare("SELECT archive_id, owner_agent_id FROM archives")
          .all();
        const byId = new Map(owners.map((row) => [row.archive_id, row.owner_agent_id]));
        assert.equal(byId.get(archiveA.archive_id), "agent-a");
        assert.equal(byId.get(archiveB.archive_id), "agent-b");
        assert.equal(byId.get(archiveC.archive_id), "agent-c");
      } finally {
        db.close();
      }

      const separateDb = openDb(separate.dir);
      try {
        const count = separateDb.prepare("SELECT COUNT(*) AS count FROM archives").get();
        assert.equal(count.count, 0, "separate home must not contain another home's archives");
      } finally {
        separateDb.close();
      }
    } finally {
      await Promise.all([hostA.close(), hostB.close(), hostC.close(), hostX.close(), hostSeparate.close()]);
    }
  } finally {
    shared.cleanup();
    separate.cleanup();
  }
});
