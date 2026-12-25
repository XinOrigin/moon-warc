import assert from "node:assert/strict";
import { spawnSync } from "node:child_process";
import { chmodSync, existsSync, mkdirSync, readFileSync, renameSync, statSync, symlinkSync, writeFileSync } from "node:fs";
import path from "node:path";
import { DatabaseSync } from "node:sqlite";
import { after, before, test } from "node:test";
import {
  connectSdkHost,
  makeTempDir,
  registerArchive,
  REPO_ROOT,
  SAMPLE_WACZ,
  SAMPLE_WARC,
  sha256File,
} from "./helpers.mjs";

let tmp;
let host;

before(async () => {
  tmp = makeTempDir("moon-warc-register-");
  host = await connectSdkHost();
});

after(async () => {
  await host?.close();
  tmp?.cleanup();
});

function openDb(home) {
  const db = new DatabaseSync(path.join(home, "metadata.sqlite3"));
  db.exec("PRAGMA busy_timeout = 5000;");
  return db;
}

test("register_archive stores a content-addressed blob, metadata, and audit event", async () => {
  const fresh = await connectSdkHost();
  try {
    const res = await fresh.call("register_archive", {
      source: { kind: "path", path: SAMPLE_WACZ },
      title: "sample\u0007 title",
      visibility: "tenant",
      metadata: { source: "unit-test", note: "hello" },
    });
    assert.equal(res.isError, false);
    const sc = res.structuredContent;
    assert.equal(sc.ok, true);
    const record = sc.result;
    const expectedSha = sha256File(SAMPLE_WACZ);
    assert.match(record.archive_id, /^arc_[0-9A-HJKMNP-TV-Z]{26}$/);
    assert.equal(record.sha256, `sha256:${expectedSha}`);
    assert.equal(record.size_bytes, 56113);
    assert.equal(record.format, "wacz");
    assert.equal(record.visibility, "tenant");
    assert.equal(record.title, "sample title");
    assert.deepEqual(record.metadata, { source: "unit-test", note: "hello" });
    assert.equal(record.deduplicated, false);
    assert.equal(record.tenant_id, "local");
    assert.equal(record.owner_agent_id, "local");
    assert.deepEqual(record.source, { kind: "path", path: SAMPLE_WACZ });

    assert.equal(sc.status, "completed");
    assert.equal(sc.job, null);
    assert.deepEqual(sc.warnings, []);
    assert.equal(sc.provenance.content_trust, "mixed");
    assert.equal(sc.provenance.archive_id, record.archive_id);
    assert.equal(sc.provenance.archive_sha256, record.sha256);
    assert.equal(sc.provenance.idempotency_replayed, undefined);

    const hex = expectedSha;
    const blobPath = path.join(
      fresh.home,
      "tenants",
      "local",
      "blobs",
      "sha256",
      hex.slice(0, 2),
      hex.slice(2, 4),
      hex,
    );
    assert.ok(existsSync(blobPath));
    assert.equal(statSync(blobPath).mode & 0o777, 0o600);
    assert.equal(sha256File(blobPath), expectedSha);

    const db = openDb(fresh.home);
    try {
      const archiveRow = db.prepare("SELECT * FROM archives WHERE archive_id = ?").get(record.archive_id);
      assert.equal(archiveRow.visibility, "tenant");
      assert.equal(archiveRow.format, "wacz");
      assert.equal(archiveRow.title, "sample title");
      const blobRow = db.prepare("SELECT * FROM blobs WHERE sha256 = ?").get(record.sha256);
      assert.equal(blobRow.refcount, 1);
      const audit = db.prepare("SELECT * FROM audit_events WHERE action = 'register_archive' ORDER BY created_at DESC").get();
      assert.equal(audit.outcome, "success");
      assert.equal(audit.target_id, record.archive_id);
      assert.equal(audit.tool_name, "register_archive");
    } finally {
      db.close();
    }
  } finally {
    await fresh.close();
  }
});

test("register_archive deduplicates identical content for the same agent", async () => {
  const fresh = await connectSdkHost();
  try {
    const first = await registerArchive(fresh, SAMPLE_WARC);
    const second = await registerArchive(fresh, SAMPLE_WARC, { title: "different title" });
    assert.equal(second.archive_id, first.archive_id);
    assert.equal(second.deduplicated, true);
    assert.equal(second.title, first.title);
    const db = openDb(fresh.home);
    try {
      const archives = db.prepare("SELECT COUNT(*) AS count FROM archives").get();
      assert.equal(archives.count, 1);
      const blobs = db.prepare("SELECT COUNT(*) AS count FROM blobs").get();
      assert.equal(blobs.count, 1);
    } finally {
      db.close();
    }
  } finally {
    await fresh.close();
  }
});

test("register_archive idempotency key replays the stored response and rejects hash conflicts", async () => {
  const fresh = await connectSdkHost();
  try {
    const key = "register-idem-key-0001";
    const first = await fresh.call("register_archive", {
      source: { kind: "path", path: SAMPLE_WACZ },
      idempotency_key: key,
    });
    assert.equal(first.isError, false);
    const firstRecord = first.structuredContent.result;
    assert.equal(first.structuredContent.provenance.idempotency_replayed, undefined);

    const replay = await fresh.call("register_archive", {
      source: { kind: "path", path: SAMPLE_WACZ },
      idempotency_key: key,
    });
    assert.equal(replay.isError, false);
    assert.equal(replay.structuredContent.result.archive_id, firstRecord.archive_id);
    assert.equal(replay.structuredContent.result.created_at, firstRecord.created_at);
    assert.equal(replay.structuredContent.provenance.idempotency_replayed, true);

    const conflict = await fresh.call("register_archive", {
      source: { kind: "path", path: SAMPLE_WARC },
      idempotency_key: key,
    });
    assert.equal(conflict.isError, true);
    assert.equal(conflict.structuredContent.error.code, "E_IDEMPOTENCY_CONFLICT");
    assert.match(conflict.structuredContent.error.details.existing_request_hash, /^sha256:[0-9a-f]{64}$/);

    const db = openDb(fresh.home);
    try {
      const row = db.prepare("SELECT * FROM idempotency_keys WHERE idempotency_key = ?").get(key);
      assert.equal(row.tool_name, "register_archive");
      assert.match(row.request_hash, /^sha256:[0-9a-f]{64}$/);
      assert.ok(row.expires_at > row.created_at);
    } finally {
      db.close();
    }
  } finally {
    await fresh.close();
  }
});

test("register_archive enforces the path jail", async () => {
  const rootDir = path.join(tmp.dir, "jail-root");
  const outsideDir = path.join(tmp.dir, "jail-outside");
  mkdirSync(rootDir, { recursive: true });
  mkdirSync(outsideDir, { recursive: true });
  const inside = path.join(rootDir, "inside.warc");
  writeFileSync(inside, readFileSync(SAMPLE_WARC));
  const outside = path.join(outsideDir, "outside.warc");
  writeFileSync(outside, readFileSync(SAMPLE_WARC));
  const link = path.join(rootDir, "escape.warc");
  symlinkSync(outside, link);

  const jailed = await connectSdkHost({ env: { MOON_WARC_ROOTS: rootDir } });
  try {
    const ok = await jailed.call("register_archive", { source: { kind: "path", path: inside } });
    assert.equal(ok.isError, false);

    const outsideRes = await jailed.call("register_archive", { source: { kind: "path", path: outside } });
    assert.equal(outsideRes.isError, true);
    assert.equal(outsideRes.structuredContent.error.code, "E_PATH_OUTSIDE_ROOT");
    assert.equal(outsideRes.structuredContent.error.details.root_count, 1);

    const symlinkRes = await jailed.call("register_archive", { source: { kind: "path", path: link } });
    assert.equal(symlinkRes.isError, true);
    assert.equal(symlinkRes.structuredContent.error.code, "E_PATH_OUTSIDE_ROOT");

    const traversal = await jailed.call("register_archive", {
      source: { kind: "path", path: `${rootDir}/../jail-outside/outside.warc` },
    });
    assert.equal(traversal.isError, true);
    assert.equal(traversal.structuredContent.error.code, "E_PATH_OUTSIDE_ROOT");

    const nul = await jailed.call("register_archive", {
      source: { kind: "path", path: `${inside}\u0000.warc` },
    });
    assert.equal(nul.isError, true);
    assert.equal(nul.structuredContent.error.code, "E_INVALID_ARGUMENT");

    const drive = await jailed.call("register_archive", {
      source: { kind: "path", path: "C:\\Windows\\win.ini" },
    });
    assert.equal(drive.isError, true);
    assert.equal(drive.structuredContent.error.code, "E_PATH_OUTSIDE_ROOT");

    const unc = await jailed.call("register_archive", {
      source: { kind: "path", path: "\\\\server\\share\\x.warc" },
    });
    assert.equal(unc.isError, true);
    assert.equal(unc.structuredContent.error.code, "E_PATH_OUTSIDE_ROOT");

    const fifo = path.join(rootDir, "pipe.warc");
    const mkfifo = spawnSync("mkfifo", [fifo]);
    if (mkfifo.status === 0) {
      const fifoRes = await jailed.call("register_archive", { source: { kind: "path", path: fifo } });
      assert.equal(fifoRes.isError, true);
      assert.equal(fifoRes.structuredContent.error.code, "E_PATH_NOT_FOUND");
      assert.equal(fifoRes.structuredContent.error.details.reason, "not_regular_file");
    }
  } finally {
    await jailed.close();
  }
});

test("register_archive enforces MAX_ARCHIVE_BYTES", async () => {
  const limited = await connectSdkHost({ env: { MOON_WARC_MCP_MAX_ARCHIVE_BYTES: "100" } });
  try {
    const res = await limited.call("register_archive", { source: { kind: "path", path: SAMPLE_WACZ } });
    assert.equal(res.isError, true);
    assert.equal(res.structuredContent.error.code, "E_LIMIT_EXCEEDED");
    assert.equal(res.structuredContent.error.details.limit, "MAX_ARCHIVE_BYTES");
    assert.equal(res.structuredContent.error.details.max, 100);
    assert.equal(res.structuredContent.error.details.actual, 56113);
  } finally {
    await limited.close();
  }
});

test("register_archive URL source enforces the SSRF guard without network access", async () => {
  const cases = [
    ["http://example.com/archive.wacz", "scheme"],
    ["file:///etc/passwd", "scheme"],
    ["https://user:pass@example.com/archive.wacz", "credentials"],
    ["https://example.com:8443/archive.wacz", "port"],
    ["https://127.0.0.1/archive.wacz", "loopback"],
    ["https://[::1]/archive.wacz", "loopback"],
    ["https://10.0.0.1/archive.wacz", "private_ip"],
    ["https://192.168.1.10/archive.wacz", "private_ip"],
    ["https://169.254.169.254/latest/meta-data/", "link_local"],
    ["https://localhost/archive.wacz", "loopback"],
  ];
  for (const [url, reason] of cases) {
    const res = await host.call("register_archive", { source: { kind: "url", url } });
    assert.equal(res.isError, true, `expected error for ${url}`);
    assert.equal(res.structuredContent.error.code, "E_NETWORK_BLOCKED", `url ${url}`);
    assert.equal(res.structuredContent.error.details.reason, reason, `url ${url}`);
  }
});

test("register_archive validates metadata, title, and visibility limits", async () => {
  const tooManyKeys = {};
  for (let i = 0; i < 33; i += 1) {
    tooManyKeys[`k${i}`] = "v";
  }
  const cases = [
    { source: { kind: "path", path: SAMPLE_WACZ }, title: "x".repeat(257) },
    { source: { kind: "path", path: SAMPLE_WACZ }, metadata: tooManyKeys },
    { source: { kind: "path", path: SAMPLE_WACZ }, metadata: { ["k".repeat(65)]: "v" } },
    { source: { kind: "path", path: SAMPLE_WACZ }, metadata: { k: "v".repeat(513) } },
    { source: { kind: "path", path: SAMPLE_WACZ }, visibility: "public" },
    { source: { kind: "path", path: SAMPLE_WACZ }, extra: true },
  ];
  for (const args of cases) {
    const res = await host.call("register_archive", args);
    assert.equal(res.isError, true);
    assert.match(res.content[0].text, /Input validation error/);
  }
});

test("register_archive and inspect_archive are safe with shell metacharacters and leading-dash paths", async () => {
  const dir = path.join(tmp.dir, "weird");
  mkdirSync(dir, { recursive: true });
  const marker = path.join(REPO_ROOT, "pwned-marker");
  const weirdName = "evil; touch pwned-marker; $(echo hi).warc";
  const weirdPath = path.join(dir, weirdName);
  writeFileSync(weirdPath, readFileSync(SAMPLE_WARC));
  const dashPath = path.join(dir, "-leading-dash.warc");
  writeFileSync(dashPath, readFileSync(SAMPLE_WACZ));

  const fresh = await connectSdkHost();
  try {
    for (const [filePath, expectedRecords] of [
      [weirdPath, 4],
      [dashPath, 5],
    ]) {
      const record = await registerArchive(fresh, filePath);
      assert.equal(record.source.path, filePath);
      const inspect = await fresh.call("inspect_archive", { archive_id: record.archive_id });
      assert.equal(inspect.isError, false, JSON.stringify(inspect.structuredContent?.error));
      assert.equal(inspect.structuredContent.result.records, expectedRecords);
    }
    assert.equal(existsSync(marker), false, "shell metacharacters must not be interpreted");
  } finally {
    await fresh.close();
    if (existsSync(marker)) {
      const { rmSync } = await import("node:fs");
      rmSync(marker, { force: true });
    }
  }
});

test("adapter passes a minimal environment to the CLI child process", async () => {
  const envDump = path.join(tmp.dir, "env-dump.txt");
  const script = path.join(tmp.dir, "env-cli.sh");
  writeFileSync(
    script,
    `#!/bin/sh\nif [ "$1" = "--version" ]; then echo 'moon-warc 0.0.0-env'; exit 0; fi\nenv > '${envDump}'\necho '{"file":"x","format":"warc","size_bytes":1,"records":1,"types":{},"offsets":{"first":0,"last":0,"total_record_bytes":1,"total_payload_bytes":1,"min_record_length":1,"max_record_length":1}}'\nexit 0\n`,
  );
  chmodSync(script, 0o755);
  const fresh = await connectSdkHost({
    env: {
      MOON_WARC_BIN: script,
      MOON_WARC_HTTP_TOKEN: "mwc_SUPERSECRETTOKENVALUE1234567890",
      SECRET_TOKEN: "super-secret-value",
      AWS_SECRET_ACCESS_KEY: "nope",
    },
  });
  try {
    const record = await registerArchive(fresh, SAMPLE_WARC);
    const inspect = await fresh.call("inspect_archive", { archive_id: record.archive_id });
    assert.equal(inspect.isError, false);
    const dumped = readFileSync(envDump, "utf8");
    assert.ok(!dumped.includes("super-secret-value"));
    assert.ok(!dumped.includes("AWS_SECRET_ACCESS_KEY"));
    assert.ok(!dumped.includes("MOON_WARC_HTTP_TOKEN"));
    assert.ok(!dumped.includes("MOON_WARC_HOME"));
    assert.ok(!dumped.includes("MOON_WARC_ROOTS"));
    assert.ok(!dumped.includes("MOON_WARC_BIN"));
    assert.ok(!dumped.includes("mwc_SUPERSECRETTOKENVALUE1234567890"));
    assert.ok(dumped.includes("PATH="));
    assert.ok(dumped.includes("LANG=C.UTF-8"));
  } finally {
    await fresh.close();
  }
});

test("tools/list emits a Cline-compatible metadata propertyNames schema", async () => {
  const fresh = await connectSdkHost();
  try {
    const listed = await fresh.client.listTools();
    const register = listed.tools.find((tool) => tool.name === "register_archive");
    assert.ok(register);
    const metadata = register.inputSchema.properties.metadata;
    assert.ok(metadata);
    assert.deepEqual(metadata.propertyNames, { type: "string", maxLength: 64 });
    assert.deepEqual(metadata.additionalProperties, { type: "string", maxLength: 512 });
    const bad = await fresh.call("register_archive", {
      source: { kind: "path", path: SAMPLE_WARC },
      metadata: { ["k".repeat(65)]: "v" },
    });
    assert.equal(bad.isError, true);
    assert.equal(bad.structuredContent.error.code, "E_INVALID_ARGUMENT");
  } finally {
    await fresh.close();
  }
});

test("register_archive assigns distinct arc_<ULID> IDs for identical bytes across tenants and agents", async () => {
  const sharedHome = makeTempDir("moon-warc-shared-home-");
  const hostA = await connectSdkHost({
    env: {
      MOON_WARC_HOME: sharedHome.dir,
      MOON_WARC_TENANT_ID: "tenant-a",
      MOON_WARC_AGENT_ID: "agent-a",
    },
  });
  const hostB = await connectSdkHost({
    env: {
      MOON_WARC_HOME: sharedHome.dir,
      MOON_WARC_TENANT_ID: "tenant-b",
      MOON_WARC_AGENT_ID: "agent-b",
    },
  });
  const hostA2 = await connectSdkHost({
    env: {
      MOON_WARC_HOME: sharedHome.dir,
      MOON_WARC_TENANT_ID: "tenant-a",
      MOON_WARC_AGENT_ID: "agent-b",
    },
  });
  try {
    const a = await registerArchive(hostA, SAMPLE_WACZ);
    const b = await registerArchive(hostB, SAMPLE_WACZ);
    const a2 = await registerArchive(hostA2, SAMPLE_WACZ);
    for (const record of [a, b, a2]) {
      assert.match(record.archive_id, /^arc_[0-9A-HJKMNP-TV-Z]{26}$/);
      assert.equal(record.sha256, `sha256:${sha256File(SAMPLE_WACZ)}`);
    }
    assert.notEqual(a.archive_id, b.archive_id);
    assert.notEqual(a.archive_id, a2.archive_id);
    assert.notEqual(b.archive_id, a2.archive_id);

    const db = openDb(sharedHome.dir);
    try {
      const archives = db.prepare("SELECT archive_id, tenant_id, owner_agent_id, sha256 FROM archives ORDER BY tenant_id, owner_agent_id").all();
      assert.equal(archives.length, 3);
      assert.deepEqual(
        archives.map((row) => [row.tenant_id, row.owner_agent_id]),
        [
          ["tenant-a", "agent-a"],
          ["tenant-a", "agent-b"],
          ["tenant-b", "agent-b"],
        ],
      );
      const blobs = db.prepare("SELECT tenant_id, refcount FROM blobs ORDER BY tenant_id").all();
      assert.deepEqual(
        blobs.map((row) => [row.tenant_id, row.refcount]),
        [
          ["tenant-a", 2],
          ["tenant-b", 1],
        ],
      );
    } finally {
      db.close();
    }
  } finally {
    await hostA.close();
    await hostB.close();
    await hostA2.close();
    sharedHome.cleanup();
  }
});

test("register_archive restores a soft-deleted archive with the same content", async () => {
  const fresh = await connectSdkHost();
  try {
    const first = await registerArchive(fresh, SAMPLE_WACZ);
    const hex = first.sha256.slice("sha256:".length);
    const blobPath = path.join(
      fresh.home,
      "tenants",
      "local",
      "blobs",
      "sha256",
      hex.slice(0, 2),
      hex.slice(2, 4),
      hex,
    );
    const backup = `${blobPath}.bak`;
    renameSync(blobPath, backup);
    const db = openDb(fresh.home);
    try {
      db.prepare("UPDATE archives SET deleted_at = ? WHERE archive_id = ?").run(
        new Date().toISOString(),
        first.archive_id,
      );
    } finally {
      db.close();
    }
    const res = await fresh.call("register_archive", {
      source: { kind: "path", path: SAMPLE_WACZ },
    });
    assert.equal(res.isError, false);
    const second = res.structuredContent.result;
    assert.equal(second.archive_id, first.archive_id);
    assert.equal(second.deduplicated, false);
    assert.ok(existsSync(blobPath));
    const inspect = await fresh.call("inspect_archive", { archive_id: second.archive_id });
    assert.equal(inspect.isError, false);
    const check = openDb(fresh.home);
    try {
      const row = check.prepare("SELECT deleted_at FROM archives WHERE archive_id = ?").get(first.archive_id);
      assert.equal(row.deleted_at, null);
      const archives = check.prepare("SELECT COUNT(*) AS count FROM archives").get();
      assert.equal(archives.count, 1);
      const blobs = check.prepare("SELECT refcount FROM blobs WHERE sha256 = ?").get(first.sha256);
      assert.equal(blobs.refcount, 1);
    } finally {
      check.close();
    }
  } finally {
    await fresh.close();
  }
});
