import assert from "node:assert/strict";
import { chmodSync, existsSync, readFileSync, renameSync, writeFileSync } from "node:fs";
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

const REAL_BIN = path.join(
  REPO_ROOT,
  "_build",
  "native",
  "release",
  "build",
  "cmd",
  "moon-warc",
  "moon-warc.exe",
);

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

test("validate_archive marks the job failed and binds the idempotency key to the failed job", async () => {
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

    let jobId;
    const db = openDb(fresh.home);
    try {
      const job = db.prepare("SELECT * FROM jobs WHERE tool_name = 'validate_archive' ORDER BY created_at DESC").get();
      jobId = job.job_id;
      assert.equal(job.state, "failed");
      assert.equal(JSON.parse(job.error_json).code, "E_ADAPTER_ERROR");
      const idem = db.prepare("SELECT * FROM idempotency_keys WHERE idempotency_key = ?").get(key);
      assert.ok(idem);
      assert.equal(idem.job_id, jobId);
      assert.equal(idem.response_json, null);
    } finally {
      db.close();
    }

    const retry = await fresh.call("validate_archive", {
      archive_id: record.archive_id,
      idempotency_key: key,
    });
    assert.equal(retry.isError, true);
    assert.equal(retry.structuredContent.error.code, "E_ADAPTER_ERROR");
    assert.equal(retry.structuredContent.error.details.job_id, jobId);

    const resume = await fresh.call("validate_archive", {
      archive_id: record.archive_id,
      idempotency_key: key,
      resume: true,
    });
    assert.equal(resume.isError, true);
    assert.equal(resume.structuredContent.error.code, "E_JOB_NOT_RESUMABLE");

    const check = openDb(fresh.home);
    try {
      const jobs = check.prepare("SELECT COUNT(*) AS count FROM jobs WHERE tool_name = 'validate_archive'").get();
      assert.equal(jobs.count, 1);
    } finally {
      check.close();
    }
  } finally {
    await fresh.close();
  }
});

test("validate_archive async and wait_seconds=0 jobs run to completion and free concurrency slots", async () => {
  const fresh = await connectSdkHost();
  try {
    const record = await registerArchive(fresh, SAMPLE_WACZ);
    const key = "validate-async-key-0001";
    const asyncRes = await fresh.call("validate_archive", {
      archive_id: record.archive_id,
      idempotency_key: key,
      async: true,
    });
    assert.equal(asyncRes.isError, false);
    const sc = asyncRes.structuredContent;
    assert.equal(sc.ok, true);
    assert.equal(sc.status, "accepted");
    assert.equal(sc.result, null);
    assert.equal(sc.job.state, "queued");
    assert.equal(sc.job.poll_tool, "get_job_status");
    assert.equal(sc.provenance.job_id, sc.job.job_id);

    const again = await fresh.call("validate_archive", {
      archive_id: record.archive_id,
      idempotency_key: key,
      async: true,
    });
    assert.equal(again.isError, false);
    assert.equal(again.structuredContent.provenance.job_id, sc.job.job_id);

    const zero = await fresh.call("validate_archive", {
      archive_id: record.archive_id,
      idempotency_key: "validate-zero-key-0001",
      wait_seconds: 0,
    });
    assert.equal(zero.isError, false);
    assert.equal(zero.structuredContent.status, "accepted");
    assert.equal(zero.structuredContent.job.state, "queued");
    const jobIds = [sc.job.job_id, zero.structuredContent.job.job_id];

    for (const jobId of jobIds) {
      let status = null;
      for (let i = 0; i < 100; i += 1) {
        const res = await fresh.call("get_job_status", { job_id: jobId, wait_seconds: 1 });
        assert.equal(res.isError, false, JSON.stringify(res.structuredContent));
        status = res.structuredContent.result;
        if (status.state === "succeeded") {
          break;
        }
      }
      assert.equal(status.state, "succeeded");
      assert.equal(status.attempt, 1);
      assert.equal(status.result.valid, true);
      assert.equal(status.result.record_count, 5);
    }

    const sync = await fresh.call("validate_archive", { archive_id: record.archive_id });
    assert.equal(sync.isError, false, JSON.stringify(sync.structuredContent));
    assert.equal(sync.structuredContent.status, "completed");

    const db = openDb(fresh.home);
    try {
      const idem = db.prepare("SELECT * FROM idempotency_keys WHERE idempotency_key = ?").get(key);
      assert.equal(idem.job_id, sc.job.job_id);
      assert.ok(idem.response_json);
    } finally {
      db.close();
    }
  } finally {
    await fresh.close();
  }
});

test("get_job_status honors include_result and include_artifacts with wait_seconds > 0", async () => {
  const fresh = await connectSdkHost();
  try {
    const record = await registerArchive(fresh, SAMPLE_WACZ);
    const accepted = await fresh.call("validate_archive", {
      archive_id: record.archive_id,
      async: true,
      store_report: true,
      retention: "standard",
    });
    assert.equal(accepted.isError, false, JSON.stringify(accepted.structuredContent));
    const jobId = accepted.structuredContent.job.job_id;
    let done = null;
    for (let i = 0; i < 100; i += 1) {
      const res = await fresh.call("get_job_status", {
        job_id: jobId,
        wait_seconds: 1,
        include_result: false,
        include_artifacts: false,
      });
      assert.equal(res.isError, false, JSON.stringify(res.structuredContent));
      done = res.structuredContent.result;
      assert.equal(done.result, null);
      assert.deepEqual(done.artifacts, []);
      if (done.state === "succeeded") {
        break;
      }
    }
    assert.equal(done.state, "succeeded");

    const full = await fresh.call("get_job_status", {
      job_id: jobId,
      wait_seconds: 1,
      include_result: true,
      include_artifacts: true,
    });
    assert.equal(full.isError, false, JSON.stringify(full.structuredContent));
    assert.equal(full.structuredContent.result.result.valid, true);
    assert.equal(full.structuredContent.result.artifacts.length, 1);
  } finally {
    await fresh.close();
  }
});

test(
  "validate_archive concurrent retries with the same idempotency key create one job",
  { skip: !existsSync(REAL_BIN) && "native CLI not built; run moon build cmd/moon-warc --target native --release" },
  async () => {
    const slowTmp = makeTempDir("moon-warc-validate-concurrent-");
    try {
      const script = path.join(slowTmp.dir, "slow-validate.sh");
      writeFileSync(
        script,
        `#!/bin/sh\nif [ "$1" = "--version" ]; then echo 'moon-warc 0.9.0-slow'; exit 0; fi\nif [ "$1" = "validate" ]; then sleep 2; fi\nexec '${REAL_BIN}' "$@"\n`,
      );
      chmodSync(script, 0o755);
      const fresh = await connectSdkHost({ env: { MOON_WARC_BIN: script } });
      try {
        const record = await registerArchive(fresh, SAMPLE_WACZ);
        const key = "validate-concurrent-key-0001";
        const [a, b] = await Promise.all([
          fresh.call("validate_archive", { archive_id: record.archive_id, idempotency_key: key }),
          fresh.call("validate_archive", { archive_id: record.archive_id, idempotency_key: key }),
        ]);
        const results = [a, b];
        for (const res of results) {
          assert.equal(res.isError, false);
        }
        assert.deepEqual(results.map((res) => res.structuredContent.status).sort(), ["accepted", "completed"]);
        const jobIds = new Set(results.map((res) => res.structuredContent.provenance.job_id));
        assert.equal(jobIds.size, 1);
        const db = openDb(fresh.home);
        try {
          const jobs = db.prepare("SELECT * FROM jobs WHERE tool_name = 'validate_archive'").all();
          assert.equal(jobs.length, 1);
          assert.equal(jobs[0].state, "succeeded");
          const attempts = db.prepare("SELECT COUNT(*) AS count FROM job_attempts WHERE job_id = ?").get(jobs[0].job_id);
          assert.equal(attempts.count, 1);
          const idem = db.prepare("SELECT * FROM idempotency_keys WHERE idempotency_key = ?").get(key);
          assert.equal(idem.job_id, jobs[0].job_id);
          assert.ok(idem.response_json);
        } finally {
          db.close();
        }
      } finally {
        await fresh.close();
      }
    } finally {
      slowTmp.cleanup();
    }
  },
);

test("validate_archive resume reuses a cancelled job with the same job_id", async () => {
  const slowTmp = makeTempDir("moon-warc-validate-resume-");
  try {
    const script = path.join(slowTmp.dir, "slow-validate.sh");
    writeFileSync(
      script,
      `#!/bin/sh\nif [ "$1" = "--version" ]; then echo 'moon-warc 0.9.0-slow'; exit 0; fi\nif [ "$1" = "validate" ]; then sleep 2; fi\nexec '${REAL_BIN}' "$@"\n`,
    );
    chmodSync(script, 0o755);
    const fresh = await connectSdkHost({ env: { MOON_WARC_BIN: script } });
    try {
      const record = await registerArchive(fresh, SAMPLE_WACZ);
      const key = "validate-resume-cancel-0001";
      const accepted = await fresh.call("validate_archive", {
        archive_id: record.archive_id,
        idempotency_key: key,
        async: true,
      });
      assert.equal(accepted.isError, false);
      const jobId = accepted.structuredContent.job.job_id;
      const cancelled = await fresh.call("cancel_job", {
        job_id: jobId,
        reason: "test cancel",
        grace_seconds: 0,
      });
      assert.equal(cancelled.isError, false, JSON.stringify(cancelled.structuredContent));
      let state = cancelled.structuredContent.result.state;
      for (let i = 0; i < 100 && state !== "cancelled"; i += 1) {
        await new Promise((resolve) => setTimeout(resolve, 50));
        const polled = await fresh.call("get_job_status", { job_id: jobId });
        state = polled.structuredContent.result.state;
      }
      assert.equal(state, "cancelled");

      const noResume = await fresh.call("validate_archive", {
        archive_id: record.archive_id,
        idempotency_key: key,
      });
      assert.equal(noResume.isError, true);
      assert.equal(noResume.structuredContent.error.code, "E_JOB_NOT_RESUMABLE");

      const resumed = await fresh.call("validate_archive", {
        archive_id: record.archive_id,
        idempotency_key: key,
        resume: true,
      });
      assert.equal(resumed.isError, false, JSON.stringify(resumed.structuredContent));
      assert.equal(resumed.structuredContent.status, "completed");
      assert.equal(resumed.structuredContent.provenance.job_id, jobId);

      const check = openDb(fresh.home);
      try {
        const job = check.prepare("SELECT * FROM jobs WHERE job_id = ?").get(jobId);
        assert.equal(job.state, "succeeded");
        assert.ok(job.attempt >= 1);
        const jobs = check.prepare("SELECT COUNT(*) AS count FROM jobs WHERE tool_name = 'validate_archive'").get();
        assert.equal(jobs.count, 1);
        const idem = check.prepare("SELECT * FROM idempotency_keys WHERE idempotency_key = ?").get(key);
        assert.equal(idem.job_id, jobId);
        assert.ok(idem.response_json);
      } finally {
        check.close();
      }
    } finally {
      await fresh.close();
    }
  } finally {
    slowTmp.cleanup();
  }
});

test("validate_archive resume retries a retryable failed job with the same job_id", async () => {
  const fresh = await connectSdkHost();
  try {
    const record = await registerArchive(fresh, SAMPLE_WACZ);
    const key = "validate-resume-failed-0001";
    const hex = record.sha256.slice("sha256:".length);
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
    const failed = await fresh.call("validate_archive", {
      archive_id: record.archive_id,
      idempotency_key: key,
    });
    assert.equal(failed.isError, true);
    assert.equal(failed.structuredContent.error.code, "E_INTERNAL");
    const jobId = failed.structuredContent.error.details.job_id;
    assert.ok(jobId);
    renameSync(backup, blobPath);

    const retry = await fresh.call("validate_archive", {
      archive_id: record.archive_id,
      idempotency_key: key,
    });
    assert.equal(retry.isError, true);
    assert.equal(retry.structuredContent.error.code, "E_INTERNAL");
    assert.equal(retry.structuredContent.error.details.job_id, jobId);

    const resumed = await fresh.call("validate_archive", {
      archive_id: record.archive_id,
      idempotency_key: key,
      resume: true,
    });
    assert.equal(resumed.isError, false);
    assert.equal(resumed.structuredContent.status, "completed");
    assert.equal(resumed.structuredContent.provenance.job_id, jobId);

    const db = openDb(fresh.home);
    try {
      const job = db.prepare("SELECT * FROM jobs WHERE job_id = ?").get(jobId);
      assert.equal(job.state, "succeeded");
      assert.equal(job.attempt, 2);
      const jobs = db.prepare("SELECT COUNT(*) AS count FROM jobs WHERE tool_name = 'validate_archive'").get();
      assert.equal(jobs.count, 1);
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
