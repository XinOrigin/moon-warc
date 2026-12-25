import assert from "node:assert/strict";
import { existsSync, readdirSync, rmSync, statSync } from "node:fs";
import path from "node:path";
import { test } from "node:test";
import { fitEnvelopeToInlineLimit } from "../dist/tools/envelope.js";
import { connectSdkHost, makeTempDir, registerArchive, SAMPLE_WARC } from "./helpers.mjs";

function removeFirstFile(dir) {
  for (const entry of readdirSync(dir)) {
    const full = path.join(dir, entry);
    const info = statSync(full);
    if (info.isDirectory()) {
      if (removeFirstFile(full)) {
        return true;
      }
    } else {
      rmSync(full, { force: true });
      return true;
    }
  }
  return false;
}

test("stdio enforces JOB_SUBMIT_RPM per agent", async () => {
  const host = await connectSdkHost({ env: { MOON_WARC_HTTP_JOB_SUBMIT_RPM: "2" } });
  try {
    const archive = await registerArchive(host, SAMPLE_WARC);
    for (let i = 0; i < 2; i += 1) {
      const res = await host.call("validate_archive", { archive_id: archive.archive_id, wait_seconds: 60 });
      assert.equal(res.isError, false, JSON.stringify(res.structuredContent));
    }
    const limited = await host.call("validate_archive", { archive_id: archive.archive_id, wait_seconds: 60 });
    assert.equal(limited.isError, true);
    assert.equal(limited.structuredContent.error.code, "E_RATE_LIMITED");
    assert.equal(limited.structuredContent.error.details.limit, "JOB_SUBMIT_RPM");
    assert.equal(limited.structuredContent.error.details.scope, "agent");
  } finally {
    await host.close();
  }
});

test("E_INTERNAL details include request_id", async () => {
  const host = await connectSdkHost();
  try {
    const archive = await registerArchive(host, SAMPLE_WARC);
    const tenant = archive.tenant_id;
    rmSync(path.join(host.home, "tenants", tenant, "blobs"), { recursive: true, force: true });
    const res = await host.call("inspect_archive", { archive_id: archive.archive_id });
    assert.equal(res.isError, true);
    assert.equal(res.structuredContent.error.code, "E_INTERNAL");
    assert.equal(res.structuredContent.error.details.request_id, res.structuredContent.error.request_id);
  } finally {
    await host.close();
  }
});

test("E_ARTIFACT_CORRUPT on missing artifact includes hash details", async () => {
  const host = await connectSdkHost();
  try {
    const archive = await registerArchive(host, SAMPLE_WARC);
    const extract = await host.call("extract_content", { archive_id: archive.archive_id, wait_seconds: 60 });
    assert.equal(extract.isError, false, JSON.stringify(extract.structuredContent));
    const artifact = extract.structuredContent.result.artifact;
    const dir = path.join(host.home, "tenants", archive.tenant_id, "artifacts", artifact.artifact_id);
    assert.ok(existsSync(dir));
    assert.equal(removeFirstFile(dir), true);
    const res = await host.call("analyze_corpus_quality", {
      corpus_artifact_id: artifact.artifact_id,
      store_report: false,
      wait_seconds: 60,
    });
    assert.equal(res.isError, true);
    assert.equal(res.structuredContent.error.code, "E_ARTIFACT_CORRUPT");
    assert.equal(res.structuredContent.error.details.expected_sha256, artifact.sha256);
    assert.equal(res.structuredContent.error.details.actual_sha256, "sha256:missing");
  } finally {
    await host.close();
  }
});

test("quality inline trimming sets truncation flags", () => {
  const examples = Array.from({ length: 8 }, (_, index) => ({
    url: `https://example.org/${index}`,
    title: `Example ${index}`,
    language: "en",
    quality_score: 0.7,
    char_count: 400,
  }));
  const domains = Array.from({ length: 8 }, (_, index) => ({ domain: `example${index}.org`, documents: 1 }));
  const warnings = Array.from({ length: 8 }, (_, index) => `warning ${index}`);
  const envelope = {
    ok: true,
    status: "completed",
    result: {
      source: { kind: "archive" },
      documents: 1,
      total_chars: 1,
      total_words: 1,
      avg_chars: 1,
      median_chars: 1,
      quality_score: { mean: 1, p50: 1, p90: 1 },
      languages: {},
      domains,
      quality_histogram: [],
      duplicates: { exact_sha256: 0, simhash_near: 0, minhash_near: 0 },
      extraction: null,
      warnings,
      warnings_truncated: false,
      domains_truncated: false,
      examples_truncated: false,
      examples,
      artifact: null,
    },
    job: null,
    provenance: {},
    warnings: [],
  };
  const size = Buffer.byteLength(JSON.stringify(envelope), "utf8");
  const trimmed = fitEnvelopeToInlineLimit(
    { config: { maxInlineBytes: Math.floor(size / 2) } },
    "analyze_corpus_quality",
    envelope,
  );
  assert.equal(trimmed.ok, true);
  assert.ok(Buffer.byteLength(JSON.stringify(trimmed), "utf8") <= Math.floor(size / 2));
  assert.equal(trimmed.result.examples_truncated, true);
  assert.ok(trimmed.result.examples.length < examples.length);
});

test("provenance source_commit falls back to the build-time git commit", async () => {
  const host = await connectSdkHost({ env: { MOON_WARC_SOURCE_COMMIT: undefined } });
  try {
    const registered = await host.call("register_archive", { source: { kind: "path", path: SAMPLE_WARC } });
    assert.equal(registered.isError, false, JSON.stringify(registered.structuredContent));
    const sourceCommit = registered.structuredContent.provenance.source_commit;
    assert.match(sourceCommit ?? "", /^[0-9a-f]{40}$/);
    const res = await host.call("inspect_archive", { archive_id: registered.structuredContent.result.archive_id });
    assert.equal(res.structuredContent.provenance.source_commit, sourceCommit);
  } finally {
    await host.close();
  }
});
