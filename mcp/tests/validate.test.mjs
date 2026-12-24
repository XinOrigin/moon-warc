import assert from "node:assert/strict";
import { chmodSync, existsSync, readFileSync, writeFileSync } from "node:fs";
import path from "node:path";
import { DatabaseSync } from "node:sqlite";
import { after, before, test } from "node:test";
import {
  connectSdkHost,
  makeTempDir,
  registerArchive,
  SAMPLE_WACZ,
  SAMPLE_WARC,
  sha256File,
} from "./helpers.mjs";

let tmp;
let host;
let waczId;

before(async () => {
  tmp = makeTempDir("moon-warc-validate-");
  host = await connectSdkHost();
  waczId = (await registerArchive(host, SAMPLE_WACZ)).archive_id;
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

test("validate_archive store_report writes a verified validation_report artifact with provenance sidecar", async () => {
  const fresh = await connectSdkHost();
  try {
    const record = await registerArchive(fresh, SAMPLE_WACZ);
    const res = await fresh.call("validate_archive", {
      archive_id: record.archive_id,
      store_report: true,
      retention: "standard",
    });
    assert.equal(res.isError, false);
    const sc = res.structuredContent;
    assert.equal(sc.ok, true);
    const artifact = sc.result.artifact;
    assert.ok(artifact);
    assert.match(artifact.artifact_id, /^art_[0-9A-HJKMNP-TV-Z]{26}$/);
    assert.equal(artifact.kind, "validation_report");
    assert.equal(artifact.media_type, "application/json");
    assert.equal(artifact.encoding, "identity");
    assert.equal(artifact.retention_class, "standard");
    assert.equal(artifact.partial, false);
    assert.ok(artifact.expires_at);
    assert.ok(Date.parse(artifact.expires_at) > Date.now() + 29 * 86_400_000);
    assert.equal(sc.job, null);
    assert.deepEqual(sc.provenance.artifact_ids, [artifact.artifact_id]);
    assert.equal(sc.provenance.archive_id, record.archive_id);
    assert.equal(sc.provenance.archive_sha256, record.sha256);

    const dir = path.join(fresh.home, "tenants", "local", "artifacts", artifact.artifact_id);
    const reportPath = path.join(dir, "report.json");
    const sidecarPath = path.join(dir, "provenance.json");
    assert.ok(existsSync(reportPath));
    assert.ok(existsSync(sidecarPath));
    assert.equal(`sha256:${sha256File(reportPath)}`, artifact.sha256);
    assert.equal(artifact.size_bytes, readFileSync(reportPath).length);
    const reportJson = JSON.parse(readFileSync(reportPath, "utf8"));
    assert.equal(reportJson.valid, true);
    assert.equal(reportJson.archive_id, record.archive_id);
    const sidecar = JSON.parse(readFileSync(sidecarPath, "utf8"));
    assert.equal(sidecar.schema, "moon-warc.provenance/1");
    assert.equal(sidecar.archive_id, record.archive_id);
    assert.equal(sidecar.job_id, sc.provenance.job_id);
    assert.equal(sidecar.content_trust, "untrusted");

    const db = openDb(fresh.home);
    try {
      const row = db.prepare("SELECT * FROM artifacts WHERE artifact_id = ?").get(artifact.artifact_id);
      assert.equal(row.kind, "validation_report");
      assert.equal(row.sha256, artifact.sha256);
      assert.equal(row.retention_class, "standard");
      assert.equal(row.partial, 0);
      assert.deepEqual(JSON.parse(row.provenance_json), sidecar);
      const job = db.prepare("SELECT * FROM jobs WHERE job_id = ?").get(sc.provenance.job_id);
      assert.equal(job.state, "succeeded");
      assert.equal(job.tool_name, "validate_archive");
      assert.equal(job.archive_id, record.archive_id);
      assert.equal(job.attempt, 1);
      const attempt = db.prepare("SELECT * FROM job_attempts WHERE job_id = ?").get(sc.provenance.job_id);
      assert.equal(attempt.state, "succeeded");
      assert.equal(attempt.attempt, 1);
    } finally {
      db.close();
    }
  } finally {
    await fresh.close();
  }
});

test("validate_archive idempotency replays results and rejects conflicting requests", async () => {
  const fresh = await connectSdkHost();
  try {
    const record = await registerArchive(fresh, SAMPLE_WACZ);
    const key = "validate-idem-key-0001";
    const first = await fresh.call("validate_archive", {
      archive_id: record.archive_id,
      idempotency_key: key,
    });
    assert.equal(first.isError, false);
    assert.equal(first.structuredContent.provenance.idempotency_replayed, undefined);
    const jobId = first.structuredContent.provenance.job_id;

    const replay = await fresh.call("validate_archive", {
      archive_id: record.archive_id,
      idempotency_key: key,
    });
    assert.equal(replay.isError, false);
    assert.equal(replay.structuredContent.provenance.job_id, jobId);
    assert.equal(replay.structuredContent.provenance.idempotency_replayed, true);
    assert.deepEqual(replay.structuredContent.result, first.structuredContent.result);

    const conflict = await fresh.call("validate_archive", {
      archive_id: record.archive_id,
      mode: "compat",
      idempotency_key: key,
    });
    assert.equal(conflict.isError, true);
    assert.equal(conflict.structuredContent.error.code, "E_IDEMPOTENCY_CONFLICT");
    assert.equal(conflict.structuredContent.error.details.existing_job_id, jobId);

    const resumeWithoutKey = await fresh.call("validate_archive", {
      archive_id: record.archive_id,
      resume: true,
    });
    assert.equal(resumeWithoutKey.isError, true);
    assert.equal(resumeWithoutKey.structuredContent.error.code, "E_INVALID_ARGUMENT");

    const db = openDb(fresh.home);
    try {
      const jobs = db.prepare("SELECT COUNT(*) AS count FROM jobs WHERE tool_name = 'validate_archive'").get();
      assert.equal(jobs.count, 1);
    } finally {
      db.close();
    }
  } finally {
    await fresh.close();
  }
});

test("validate_archive caps diagnostics and reports truncation while keeping full counts", async () => {
  const fresh = await connectSdkHost();
  try {
    const truncated = path.join(tmp.dir, "trunc-prefix.warc");
    writeFileSync(truncated, readFileSync(SAMPLE_WARC).subarray(0, 900));
    const record = await registerArchive(fresh, truncated);
    const res = await fresh.call("validate_archive", {
      archive_id: record.archive_id,
      mode: "compat",
      max_diagnostics: 1,
    });
    assert.equal(res.isError, false);
    assert.equal(res.structuredContent.ok, true);
    assert.equal(res.structuredContent.result.diagnostics.length, 1);
    assert.equal(res.structuredContent.result.diagnostics_truncated, true);
    assert.equal(res.structuredContent.result.warning_count, 2);
  } finally {
    await fresh.close();
  }
});

test("validate_archive handles large diagnostic reports within MAX_INLINE_BYTES", async () => {
  const script = path.join(tmp.dir, "many-diagnostics.sh");
  const diagnostics = [];
  for (let i = 0; i < 1000; i += 1) {
    diagnostics.push({
      severity: "warning",
      code: `W${i}`,
      record_index: i,
      offset: i * 10,
      message: `diagnostic ${i} ${"x".repeat(480)}`,
    });
  }
  const report = {
    file: "x",
    format: "warc",
    mode: "strict",
    valid: true,
    record_count: 1000,
    error_count: 0,
    warning_count: 1000,
    diagnostics,
  };
  writeFileSync(
    script,
    `#!/bin/sh\nif [ "$1" = "--version" ]; then echo 'moon-warc 0.0.0-many'; exit 0; fi\ncat <<'JSON'\n${JSON.stringify(report)}\nJSON\nexit 0\n`,
  );
  chmodSync(script, 0o755);
  const fresh = await connectSdkHost({ env: { MOON_WARC_BIN: script } });
  try {
    const record = await registerArchive(fresh, SAMPLE_WACZ);
    const res = await fresh.call("validate_archive", {
      archive_id: record.archive_id,
      max_diagnostics: 1000,
    });
    assert.equal(res.isError, false);
    const sc = res.structuredContent;
    const serialized = Buffer.byteLength(JSON.stringify(sc), "utf8");
    assert.ok(serialized <= 262144, `serialized ${serialized} exceeds MAX_INLINE_BYTES`);
    assert.equal(sc.result.diagnostics_truncated, true);
    assert.equal(sc.result.warning_count, 1000);
    assert.ok(sc.result.diagnostics.length > 0 && sc.result.diagnostics.length < 1000);
  } finally {
    await fresh.close();
  }
});

test("validate_archive marks the job failed on adapter errors and does not consume the idempotency key", async () => {
  const script = path.join(tmp.dir, "fail-validate.sh");
  writeFileSync(
    script,
    `#!/bin/sh\nif [ "$1" = "--version" ]; then echo 'moon-warc 0.0.0-fail'; exit 0; fi\necho 'boom from validate' >&2\nexit 3\n`,
  );
  chmodSync(script, 0o755);
  const fresh = await connectSdkHost({ env: { MOON_WARC_BIN: script } });
  try {
    const record = await registerArchive(fresh, SAMPLE_WACZ);
    const key = "validate-fail-key-0001";
    const res = await fresh.call("validate_archive", {
      archive_id: record.archive_id,
      idempotency_key: key,
    });
    assert.equal(res.isError, true);
    assert.equal(res.structuredContent.error.code, "E_ADAPTER_ERROR");
    assert.equal(res.structuredContent.error.details.exit_code, 3);

    const db = openDb(fresh.home);
    try {
      const job = db.prepare("SELECT * FROM jobs WHERE tool_name = 'validate_archive' ORDER BY created_at DESC").get();
      assert.equal(job.state, "failed");
      assert.equal(JSON.parse(job.error_json).code, "E_ADAPTER_ERROR");
      const idem = db.prepare("SELECT * FROM idempotency_keys WHERE idempotency_key = ?").get(key);
      assert.equal(idem, undefined);
    } finally {
      db.close();
    }
  } finally {
    await fresh.close();
  }
});

test("validate_archive reports E_NOT_FOUND for unknown archives and validates WARC samples", async () => {
  const missing = await host.call("validate_archive", { archive_id: `arc_${"0".repeat(26)}` });
  assert.equal(missing.isError, true);
  assert.equal(missing.structuredContent.error.code, "E_NOT_FOUND");

  const record = await registerArchive(host, SAMPLE_WARC);
  const res = await host.call("validate_archive", { archive_id: record.archive_id, include_wacz: false });
  assert.equal(res.isError, false);
  assert.equal(res.structuredContent.ok, true);
  assert.equal(res.structuredContent.result.wacz_verified, null);
  assert.equal(res.structuredContent.result.wacz_version, null);
  assert.equal(res.structuredContent.result.record_count, 4);
});

test("validate_archive returns an accepted envelope with a JobHandle when an idempotent job is still running", async () => {
  const fresh = await connectSdkHost();
  try {
    const record = await registerArchive(fresh, SAMPLE_WACZ);
    const key = "validate-accepted-key-0001";
    const first = await fresh.call("validate_archive", {
      archive_id: record.archive_id,
      idempotency_key: key,
    });
    assert.equal(first.isError, false);
    const jobId = first.structuredContent.provenance.job_id;

    const db = openDb(fresh.home);
    try {
      db.prepare("UPDATE jobs SET state = 'running', result_json = NULL, progress_json = ? WHERE job_id = ?").run(
        JSON.stringify({ phase: "running", done: 0, total: null, unit: "records", pct: null }),
        jobId,
      );
      db.prepare("UPDATE idempotency_keys SET response_json = NULL WHERE idempotency_key = ?").run(key);
    } finally {
      db.close();
    }

    const accepted = await fresh.call("validate_archive", {
      archive_id: record.archive_id,
      idempotency_key: key,
    });
    assert.equal(accepted.isError, false);
    const sc = accepted.structuredContent;
    assert.equal(sc.ok, true);
    assert.equal(sc.status, "accepted");
    assert.equal(sc.result, null);
    assert.deepEqual(Object.keys(sc).sort(), ["job", "ok", "provenance", "result", "status", "warnings"]);
    assert.equal(sc.job.job_id, jobId);
    assert.equal(sc.job.state, "running");
    assert.deepEqual(sc.job.progress, { phase: "running", done: 0, total: null, unit: "records", pct: null });
    assert.equal(sc.job.poll_after_ms, 1000);
    assert.equal(sc.job.poll_tool, "get_job_status");
    assert.deepEqual(Object.keys(sc.job).sort(), ["job_id", "poll_after_ms", "poll_tool", "progress", "state"]);
    assert.equal(sc.provenance.job_id, jobId);
    assert.equal(sc.provenance.archive_id, record.archive_id);
    assert.equal(sc.provenance.archive_sha256, record.sha256);
    assert.equal(sc.provenance.content_trust, "untrusted");
    assert.equal(accepted.content[0].text, JSON.stringify(sc));
  } finally {
    await fresh.close();
  }
});
