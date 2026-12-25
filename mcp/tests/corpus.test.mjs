import assert from "node:assert/strict";
import { chmodSync, existsSync, readFileSync, readdirSync, writeFileSync } from "node:fs";
import path from "node:path";
import { gunzipSync } from "node:zlib";
import { DatabaseSync } from "node:sqlite";
import { after, before, test } from "node:test";
import {
  buildWarc,
  connectSdkHost,
  makeTempDir,
  registerArchive,
  REPO_ROOT,
  sha256File,
} from "./helpers.mjs";

const CORPUS_WARC = path.join(REPO_ROOT, "mcp", "acceptance", "fixtures", "corpus.warc");

let tmp;
let host;
let archive;
let extractResult;

function openDb(home) {
  const db = new DatabaseSync(path.join(home, "metadata.sqlite3"));
  db.exec("PRAGMA busy_timeout = 5000;");
  return db;
}

function artifactDir(home, artifactId) {
  return path.join(home, "tenants", "local", "artifacts", artifactId);
}

function readArtifact(home, artifactId) {
  const dir = artifactDir(home, artifactId);
  assert.ok(existsSync(dir), `artifact dir missing: ${dir}`);
  const names = readdirSync(dir).filter((entry) => entry !== "provenance.json" && !entry.endsWith(".tmp"));
  assert.equal(names.length, 1, `expected one artifact file in ${dir}`);
  const filePath = path.join(dir, names[0]);
  const bytes = readFileSync(filePath);
  const sidecar = JSON.parse(readFileSync(path.join(dir, "provenance.json"), "utf8"));
  return { dir, filename: names[0], filePath, bytes, sidecar };
}

function assertSidecarMatchesEnvelope(home, ref, envelope, options = {}) {
  const payload = readArtifact(home, ref.artifact_id);
  assert.equal(`sha256:${sha256File(payload.filePath)}`, ref.sha256);
  assert.equal(payload.bytes.length, ref.size_bytes);
  assert.equal(payload.sidecar.schema, "moon-warc.provenance/1");
  assert.equal(payload.sidecar.tool, envelope.provenance.tool);
  const keys = [
    "schema",
    "tool",
    "contract_version",
    "tenant_id",
    "agent_id",
    "content_trust",
    "job_id",
    "source_commit",
    "request_id",
    "inputs_hash",
  ];
  if (options.expectArchive !== false) {
    keys.push("archive_id", "archive_sha256");
  }
  for (const key of keys) {
    assert.deepEqual(payload.sidecar[key], envelope.provenance[key], `sidecar ${key} mismatch`);
  }
  assert.equal(payload.sidecar.generated_at, envelope.provenance.generated_at);
  if (options.expectArchive === false) {
    assert.equal(envelope.provenance.archive_id, undefined);
    assert.equal(envelope.provenance.archive_sha256, undefined);
    assert.equal(payload.sidecar.archive_id, options.sidecarArchiveId ?? archive.archive_id);
    assert.equal(payload.sidecar.archive_sha256, options.sidecarArchiveSha256 ?? archive.sha256);
  }
  if (options.expectArchive === true) {
    assert.equal(payload.sidecar.archive_id, envelope.provenance.archive_id);
    assert.ok(payload.sidecar.archive_sha256);
  }
  return payload;
}

function parseJsonl(bytes) {
  return bytes
    .toString("utf8")
    .split(/\r?\n/)
    .filter((line) => line.trim().length > 0)
    .map((line) => JSON.parse(line));
}

before(async () => {
  tmp = makeTempDir("moon-warc-corpus-");
  host = await connectSdkHost();
  archive = await registerArchive(host, CORPUS_WARC);
  const res = await host.call("extract_content", {
    archive_id: archive.archive_id,
    dedup: "none",
    min_chars: 80,
    preview_documents: 5,
  });
  assert.equal(res.isError, false, JSON.stringify(res.structuredContent));
  extractResult = res.structuredContent;
});

after(async () => {
  await host?.close();
  tmp?.cleanup();
});

test("extract_content writes a corpus artifact, preview, summary, and matching provenance sidecar", async () => {
  const sc = extractResult;
  assert.equal(sc.ok, true);
  assert.equal(sc.status, "completed");
  assert.equal(sc.job, null);
  const result = sc.result;
  assert.equal(result.archive_id, archive.archive_id);
  assert.equal(result.summary.records_scanned, 6);
  assert.equal(result.summary.html_candidates, 4);
  assert.equal(result.summary.documents_extracted, 4);
  assert.equal(result.summary.documents_dropped, 0);
  assert.deepEqual(result.summary.dropped, {
    non_html: 1,
    http_status: 1,
    too_short: 0,
    low_quality: 0,
    language: 0,
    exact_dup: 0,
    near_dup: 0,
    unsupported_encoding: 0,
  });
  assert.equal(result.summary.total_output_chars > 0, true);
  assert.deepEqual(result.summary.languages, { en: 4 });
  assert.equal(result.documents_preview.length, 4);
  assert.equal(result.preview_truncated, false);
  for (const doc of result.documents_preview) {
    assert.ok(doc.record_id);
    assert.ok(doc.url.startsWith("https://corpus.test/"));
    assert.ok(doc.text.length > 0 && doc.text.length <= 2000);
    assert.ok(doc.content_sha256.length > 0);
    assert.ok(doc.simhash.length > 0);
    assert.equal(typeof doc.warc_offset, "number");
    assert.equal(typeof doc.warc_length, "number");
  }
  const artifact = result.artifact;
  assert.equal(artifact.kind, "corpus_jsonl");
  assert.equal(artifact.media_type, "application/x-ndjson");
  assert.equal(artifact.encoding, "identity");
  assert.equal(artifact.partial, false);
  assert.equal(artifact.retention_class, "standard");
  assert.deepEqual(sc.provenance.artifact_ids, [artifact.artifact_id]);
  assert.equal(sc.provenance.archive_id, archive.archive_id);
  assert.equal(sc.provenance.archive_sha256, archive.sha256);
  assert.equal(sc.provenance.content_trust, "untrusted");
  assert.match(sc.provenance.job_id, /^job_[0-9A-HJKMNP-TV-Z]{26}$/);
  const payload = assertSidecarMatchesEnvelope(host.home, artifact, sc, { expectArchive: true });
  assert.equal(payload.filename, "corpus.jsonl");
  const records = parseJsonl(payload.bytes);
  assert.equal(records.length, 4);
  for (const record of records) {
    assert.equal(typeof record.record_id, "string");
    assert.equal(typeof record.url, "string");
    assert.equal(typeof record.text, "string");
    assert.equal(typeof record.content_sha256, "string");
  }
  const jobDir = path.join(host.home, "tenants", "local", "tmp", sc.provenance.job_id);
  assert.equal(existsSync(jobDir), false);

  const jobRes = await host.call("get_job_status", { job_id: sc.provenance.job_id });
  assert.equal(jobRes.isError, false);
  const job = jobRes.structuredContent;
  assert.equal(job.result.job_id, sc.provenance.job_id);
  assert.equal(job.result.tool, "extract_content");
  assert.equal(job.result.state, "succeeded");
  assert.equal(job.result.attempt, 1);
  assert.equal(job.result.artifacts.length, 1);
  assert.equal(job.result.artifacts[0].artifact_id, artifact.artifact_id);
  assert.equal(job.result.artifacts_truncated, false);
  assert.equal(job.result.error, null);
  assert.equal(job.result.result.artifact.artifact_id, artifact.artifact_id);
  assert.equal(job.result.provenance.content_trust, "mixed");
  assert.equal(job.result.provenance.job_id, sc.provenance.job_id);
  assert.equal(job.provenance.job_id, sc.provenance.job_id);
  assert.equal(job.provenance.archive_id, archive.archive_id);
  assert.deepEqual(job.provenance.artifact_ids, [artifact.artifact_id]);

  const noResult = await host.call("get_job_status", {
    job_id: sc.provenance.job_id,
    include_result: false,
    include_artifacts: false,
  });
  assert.equal(noResult.isError, false);
  assert.equal(noResult.structuredContent.result.result, null);
  assert.deepEqual(noResult.structuredContent.result.artifacts, []);
});

test("extract_content honors filters, hybrid dedup, and jsonl.gz output", async () => {
  const hybrid = await host.call("extract_content", {
    archive_id: archive.archive_id,
    dedup: "hybrid",
    min_chars: 80,
    preview_documents: 10,
  });
  assert.equal(hybrid.isError, false, JSON.stringify(hybrid.structuredContent));
  const h = hybrid.structuredContent;
  assert.equal(h.result.summary.documents_extracted, 2);
  assert.equal(h.result.summary.documents_dropped, 2);
  assert.equal(h.result.summary.dropped.exact_dup, 1);
  assert.equal(h.result.summary.dropped.near_dup, 1);
  assert.equal(h.result.summary.html_candidates, 4);
  assert.equal(h.result.documents_preview.length, 2);
  assert.notEqual(h.result.artifact.artifact_id, extractResult.result.artifact.artifact_id);
  assertSidecarMatchesEnvelope(host.home, h.result.artifact, h, { expectArchive: true });

  const filtered = await host.call("extract_content", {
    archive_id: archive.archive_id,
    filter: {
      url_prefix: "https://corpus.test/",
      from: "20260101",
      to: "20260103",
      status_min: 200,
      status_max: 299,
    },
    min_chars: 80,
    dedup: "none",
    artifact_format: "jsonl.gz",
    preview_documents: 10,
  });
  assert.equal(filtered.isError, false, JSON.stringify(filtered.structuredContent));
  const f = filtered.structuredContent;
  assert.equal(f.result.summary.documents_extracted, 3);
  assert.equal(f.result.artifact.encoding, "gzip");
  assert.equal(f.result.artifact.media_type, "application/x-ndjson");
  assert.equal(f.result.artifact.kind, "corpus_jsonl");
  assert.ok(f.result.documents_preview.every((doc) => doc.url.startsWith("https://corpus.test/")));
  const payload = assertSidecarMatchesEnvelope(host.home, f.result.artifact, f, { expectArchive: true });
  assert.equal(payload.filename, "corpus.jsonl.gz");
  assert.equal(parseJsonl(gunzipSync(payload.bytes)).length, 3);

  const badFilter = await host.call("extract_content", {
    archive_id: archive.archive_id,
    filter: { status_min: 400, status_max: 299 },
  });
  assert.equal(badFilter.isError, true);
  assert.equal(badFilter.structuredContent.error.code, "E_INVALID_ARGUMENT");
});

test("analyze_corpus_quality supports artifact and archive sources with report artifacts", async () => {
  const artifactSource = await host.call("analyze_corpus_quality", {
    corpus_artifact_id: extractResult.result.artifact.artifact_id,
    preview_examples: 5,
    store_report: true,
  });
  assert.equal(artifactSource.isError, false, JSON.stringify(artifactSource.structuredContent));
  const a = artifactSource.structuredContent;
  assert.equal(a.result.source.kind, "artifact");
  assert.equal(a.result.source.corpus_artifact_id, extractResult.result.artifact.artifact_id);
  assert.equal(a.result.documents, 4);
  assert.equal(a.result.total_chars > 0, true);
  assert.equal(a.result.quality_histogram.length, 5);
  assert.equal(a.result.duplicates.exact_sha256, 1);
  assert.equal(a.result.examples.length, 4);
  assert.equal(a.result.extraction, null);
  assert.equal(a.result.artifact.kind, "corpus_quality_report");
  assert.equal(a.result.artifact.partial, false);
  assert.deepEqual(a.provenance.artifact_ids, [a.result.artifact.artifact_id]);
  assert.equal(a.provenance.archive_id, undefined);
  assert.equal(a.provenance.archive_sha256, undefined);
  const aPayload = assertSidecarMatchesEnvelope(host.home, a.result.artifact, a, { expectArchive: false });
  assert.equal(aPayload.filename, "report.json");
  const aReport = JSON.parse(aPayload.bytes.toString("utf8"));
  assert.equal(aReport.artifact, null);
  assert.equal(aReport.source.kind, "artifact");
  assert.equal(aReport.documents, 4);

  const archiveSource = await host.call("analyze_corpus_quality", {
    archive_id: archive.archive_id,
    filter: { mime: "text/html", status_min: 200, status_max: 299 },
    preview_examples: 5,
    store_report: true,
  });
  assert.equal(archiveSource.isError, false, JSON.stringify(archiveSource.structuredContent));
  const b = archiveSource.structuredContent;
  assert.equal(b.result.source.kind, "archive");
  assert.equal(b.result.source.archive_id, archive.archive_id);
  assert.equal(b.result.extraction.records_scanned, 6);
  assert.equal(b.result.extraction.html_candidates, 4);
  assert.equal(b.result.extraction.kept, 4);
  assert.equal(b.result.documents, b.result.extraction.kept);
  assert.equal(b.result.artifact.kind, "corpus_quality_report");
  assert.equal(b.provenance.archive_id, archive.archive_id);
  assert.equal(b.provenance.archive_sha256, archive.sha256);
  assert.deepEqual(b.provenance.artifact_ids, [b.result.artifact.artifact_id]);
  assertSidecarMatchesEnvelope(host.home, b.result.artifact, b, { expectArchive: true });

  const noReport = await host.call("analyze_corpus_quality", {
    corpus_artifact_id: extractResult.result.artifact.artifact_id,
    store_report: false,
  });
  assert.equal(noReport.isError, false);
  assert.equal(noReport.structuredContent.result.artifact, null);
  assert.equal(noReport.structuredContent.provenance.artifact_ids, undefined);

  const both = await host.call("analyze_corpus_quality", {
    archive_id: archive.archive_id,
    corpus_artifact_id: extractResult.result.artifact.artifact_id,
  });
  assert.equal(both.isError, true);
  assert.equal(both.structuredContent.error.code, "E_INVALID_ARGUMENT");

  const neither = await host.call("analyze_corpus_quality", {});
  assert.equal(neither.isError, true);
  assert.equal(neither.structuredContent.error.code, "E_INVALID_ARGUMENT");

  const filterWithArtifact = await host.call("analyze_corpus_quality", {
    corpus_artifact_id: extractResult.result.artifact.artifact_id,
    filter: { mime: "text/html" },
  });
  assert.equal(filterWithArtifact.isError, true);
  assert.equal(filterWithArtifact.structuredContent.error.code, "E_INVALID_ARGUMENT");
});

test("analyze_corpus_quality archive source honors max_documents above 100000", async () => {
  const wrapperTmp = makeTempDir("moon-warc-quality-limit-");
  try {
    const argsLog = path.join(wrapperTmp.dir, "argv.log");
    const script = path.join(wrapperTmp.dir, "argv-cli.sh");
    const realBin = path.join(
      REPO_ROOT,
      "_build",
      "native",
      "release",
      "build",
      "cmd",
      "moon-warc",
      "moon-warc.exe",
    );
    writeFileSync(
      script,
      `#!/bin/sh\nif [ "$1" = "--version" ]; then echo 'moon-warc 0.9.0-argv'; exit 0; fi\nprintf '%s\\n' "$@" >> '${argsLog}'\nprintf '\\n' >> '${argsLog}'\nexec '${realBin}' "$@"\n`,
    );
    chmodSync(script, 0o755);
    const fresh = await connectSdkHost({ env: { MOON_WARC_BIN: script } });
    try {
      const record = await registerArchive(fresh, CORPUS_WARC);
      const res = await fresh.call("analyze_corpus_quality", {
        archive_id: record.archive_id,
        max_documents: 200000,
        store_report: false,
      });
      assert.equal(res.isError, false, JSON.stringify(res.structuredContent));
      const args = readFileSync(argsLog, "utf8").split("\n");
      const idx = args.indexOf("--max-docs");
      assert.ok(idx >= 0);
      assert.equal(args[idx + 1], "200000");
      const qIdx = args.indexOf("--max-documents");
      assert.ok(qIdx >= 0);
      assert.equal(args[qIdx + 1], "200000");
    } finally {
      await fresh.close();
    }
  } finally {
    wrapperTmp.cleanup();
  }
});

test("deduplicate_corpus returns filtered clusters and full dedup report artifacts", async () => {
  const first = await host.call("deduplicate_corpus", {
    corpus_artifact_id: extractResult.result.artifact.artifact_id,
    method: "hybrid",
    keep: "first",
    preview_clusters: 20,
  });
  assert.equal(first.isError, false, JSON.stringify(first.structuredContent));
  const f = first.structuredContent;
  assert.equal(f.result.input_artifact_id, extractResult.result.artifact.artifact_id);
  assert.equal(f.result.method, "hybrid");
  assert.equal(f.result.documents_in, 4);
  assert.equal(f.result.documents_kept, 2);
  assert.equal(f.result.documents_dropped, 2);
  assert.equal(f.result.dropped.exact, 1);
  assert.equal(f.result.dropped.simhash + f.result.dropped.minhash, 1);
  assert.equal(f.result.clusters.length, 1);
  assert.equal(f.result.clusters[0].size, 3);
  assert.equal(f.result.clusters[0].kept_document.url, "https://corpus.test/a");
  assert.equal(f.result.clusters[0].duplicates.length, 2);
  assert.equal(f.result.clusters_truncated, false);
  assert.equal(f.result.artifacts.deduplicated_corpus.kind, "corpus_jsonl");
  assert.equal(f.result.artifacts.dedup_report.kind, "dedup_report");
  assert.deepEqual(f.provenance.artifact_ids, [
    f.result.artifacts.deduplicated_corpus.artifact_id,
    f.result.artifacts.dedup_report.artifact_id,
  ]);
  assert.equal(f.provenance.archive_id, undefined);
  assert.equal(f.provenance.archive_sha256, undefined);
  const corpusPayload = assertSidecarMatchesEnvelope(host.home, f.result.artifacts.deduplicated_corpus, f, {
    expectArchive: false,
  });
  assert.equal(parseJsonl(corpusPayload.bytes).length, 2);
  const reportPayload = assertSidecarMatchesEnvelope(host.home, f.result.artifacts.dedup_report, f, {
    expectArchive: false,
  });
  const report = JSON.parse(reportPayload.bytes.toString("utf8"));
  assert.equal(report.schema, "moon-warc.dedup/1");
  assert.equal(report.input_artifact_id, extractResult.result.artifact.artifact_id);
  assert.equal(report.output_artifact_id, f.result.artifacts.deduplicated_corpus.artifact_id);
  assert.equal(report.clusters.length, 2);
  assert.equal(report.mapping.length, 4);
  assert.equal(report.provenance.job_id, f.provenance.job_id);
  assert.equal(report.clusters_truncated, false);

  const quality = await host.call("deduplicate_corpus", {
    corpus_artifact_id: extractResult.result.artifact.artifact_id,
    method: "hybrid",
    keep: "highest_quality",
  });
  assert.equal(quality.isError, false, JSON.stringify(quality.structuredContent));
  const q = quality.structuredContent;
  assert.equal(q.result.documents_kept, 2);
  assert.equal(q.result.clusters.length, 1);
  assert.notEqual(
    q.result.clusters[0].kept_document.record_id,
    f.result.clusters[0].kept_document.record_id,
  );
  assert.equal(q.result.clusters[0].kept_document.url, "https://corpus.test/c");

  const noPreview = await host.call("deduplicate_corpus", {
    corpus_artifact_id: extractResult.result.artifact.artifact_id,
    preview_clusters: 0,
  });
  assert.equal(noPreview.isError, false);
  assert.deepEqual(noPreview.structuredContent.result.clusters, []);
  assert.equal(noPreview.structuredContent.result.clusters_truncated, true);

  const missing = await host.call("deduplicate_corpus", {
    corpus_artifact_id: "art_00000000000000000000000000",
  });
  assert.equal(missing.isError, true);
  assert.equal(missing.structuredContent.error.code, "E_NOT_FOUND");
});

test("export_dataset writes parts, manifest artifact, and per-record provenance", async () => {
  const res = await host.call("export_dataset", {
    corpus_artifact_id: extractResult.result.artifact.artifact_id,
    format: "jsonl.gz",
    fields: ["record_id", "url", "title", "text", "quality_score"],
    include_provenance: true,
    name: "test-corpus",
  });
  assert.equal(res.isError, false, JSON.stringify(res.structuredContent));
  const sc = res.structuredContent;
  const dataset = sc.result.dataset;
  assert.equal(dataset.name, "test-corpus");
  assert.equal(dataset.format, "jsonl.gz");
  assert.equal(dataset.documents, 4);
  assert.equal(dataset.parts.length, 1);
  const part = dataset.parts[0];
  assert.equal(part.part, 1);
  assert.equal(part.filename, "part-00001.jsonl.gz");
  assert.equal(part.documents, 4);
  assert.match(part.sha256, /^sha256:[0-9a-f]{64}$/);
  assert.equal(dataset.manifest.schema, "moon-warc.dataset/1");
  assert.equal(dataset.manifest.name, "test-corpus");
  assert.equal(dataset.manifest.format, "jsonl.gz");
  assert.equal(dataset.manifest.documents, 4);
  assert.equal(dataset.manifest.bytes, dataset.bytes);
  assert.equal(dataset.manifest.source.corpus_artifact_id, extractResult.result.artifact.artifact_id);
  assert.equal(dataset.manifest.source.archive_id, archive.archive_id);
  assert.equal(dataset.manifest.source.archive_sha256, archive.sha256);
  assert.deepEqual(dataset.manifest.fields, ["record_id", "url", "title", "text", "quality_score"]);
  assert.equal(dataset.manifest.include_provenance, true);
  assert.equal(dataset.manifest.provenance.schema, "moon-warc.provenance/1");
  assert.equal(dataset.manifest.provenance.archive_id, archive.archive_id);
  assert.equal(dataset.manifest.provenance.archive_sha256, archive.sha256);
  assert.equal(dataset.manifest.provenance.content_trust, "untrusted");
  assert.equal(dataset.manifest.parts.length, 1);
  assert.deepEqual(dataset.manifest.parts[0], {
    part: part.part,
    filename: part.filename,
    documents: part.documents,
    size_bytes: part.size_bytes,
    sha256: part.sha256,
  });
  assert.deepEqual(sc.provenance.artifact_ids, [part.artifact_id, dataset.manifest_artifact_id]);
  assert.equal(sc.provenance.archive_id, undefined);
  assert.equal(sc.provenance.archive_sha256, undefined);

  const partPayload = assertSidecarMatchesEnvelope(host.home, part, sc, { expectArchive: false });
  assert.equal(partPayload.filename, "part-00001.jsonl.gz");
  const records = parseJsonl(gunzipSync(partPayload.bytes));
  assert.equal(records.length, 4);
  for (const record of records) {
    assert.deepEqual(Object.keys(record).sort(), ["_provenance", "quality_score", "record_id", "text", "title", "url"]);
    const prov = record._provenance;
    assert.equal(prov.archive_id, archive.archive_id);
    assert.equal(prov.archive_sha256, archive.sha256);
    assert.equal(prov.corpus_artifact_id, extractResult.result.artifact.artifact_id);
    assert.equal(prov.record_id, record.record_id);
    assert.equal(prov.url, record.url);
    assert.equal(typeof prov.exported_at, "string");
    assert.equal(typeof prov.tool_version, "string");
    assert.equal(typeof prov.warc_offset, "number");
    assert.equal(typeof prov.warc_length, "number");
  }

  const manifestDir = artifactDir(host.home, dataset.manifest_artifact_id);
  const manifestFile = path.join(manifestDir, "manifest.json");
  assert.ok(existsSync(manifestFile));
  assert.deepEqual(JSON.parse(readFileSync(manifestFile, "utf8")), dataset.manifest);
  const manifestSidecar = JSON.parse(readFileSync(path.join(manifestDir, "provenance.json"), "utf8"));
  assert.equal(manifestSidecar.tool, "export_dataset");
  assert.equal(manifestSidecar.job_id, sc.provenance.job_id);
  assert.equal(manifestSidecar.archive_id, archive.archive_id);
  assert.equal(manifestSidecar.archive_sha256, archive.sha256);

  const split = await host.call("export_dataset", {
    corpus_artifact_id: extractResult.result.artifact.artifact_id,
    format: "jsonl",
    split_bytes: 1048576,
    name: "split-test",
  });
  assert.equal(split.isError, false, JSON.stringify(split.structuredContent));
  assert.equal(split.structuredContent.result.dataset.parts.length, 1);
  assert.equal(split.structuredContent.result.dataset.parts[0].size_bytes <= 1048576, true);
  assert.equal(split.structuredContent.result.dataset.manifest.parts.length, 1);

  const badField = await host.call("export_dataset", {
    corpus_artifact_id: extractResult.result.artifact.artifact_id,
    fields: ["bogus"],
  });
  assert.equal(badField.isError, true);
  assert.match(badField.content[0].text, /Input validation error/);

  const badName = await host.call("export_dataset", {
    corpus_artifact_id: extractResult.result.artifact.artifact_id,
    name: "bad name",
  });
  assert.equal(badName.isError, true);
  assert.match(badName.content[0].text, /Input validation error/);

  const splitTooBig = await host.call("export_dataset", {
    corpus_artifact_id: extractResult.result.artifact.artifact_id,
    split_bytes: 2 * 1048576,
    max_bytes: 1048576,
  });
  assert.equal(splitTooBig.isError, true);
  assert.equal(splitTooBig.structuredContent.error.code, "E_INVALID_ARGUMENT");
});

test("export_dataset splits large corpora into multiple parts", async () => {
  const words = [];
  for (let i = 0; i < 2500; i += 1) {
    let n = i;
    let word = "";
    for (let j = 0; j < 3; j += 1) {
      word += String.fromCharCode(97 + (n % 26));
      n = Math.floor(n / 26);
    }
    words.push(word);
  }
  const records = [];
  for (let i = 0; i < 60; i += 1) {
    const text = [...words, ...words].join(" ");
    records.push({
      type: "response",
      url: `https://split.test/doc/${i}`,
      date: `2026-02-${String((i % 28) + 1).padStart(2, "0")}T00:00:00Z`,
      body: `<!doctype html><html><head><title>Split ${i}</title></head><body><article><p>${text}</p></article></body></html>`,
      contentType: "text/html; charset=utf-8",
    });
  }
  const warcPath = path.join(tmp.dir, "split.warc");
  writeFileSync(warcPath, buildWarc(records));
  const splitArchive = await registerArchive(host, warcPath);
  const extracted = await host.call("extract_content", {
    archive_id: splitArchive.archive_id,
    dedup: "none",
    min_chars: 80,
    max_documents: 1000,
    preview_documents: 0,
  });
  assert.equal(extracted.isError, false, JSON.stringify(extracted.structuredContent));
  assert.equal(extracted.structuredContent.result.summary.documents_extracted, 60);
  const exported = await host.call("export_dataset", {
    corpus_artifact_id: extracted.structuredContent.result.artifact.artifact_id,
    format: "jsonl",
    split_bytes: 1048576,
    name: "split-large",
  });
  assert.equal(exported.isError, false, JSON.stringify(exported.structuredContent));
  const dataset = exported.structuredContent.result.dataset;
  assert.ok(dataset.parts.length >= 2, `expected >=2 parts, got ${dataset.parts.length}`);
  assert.ok(dataset.parts.length <= 64);
  assert.equal(dataset.documents, 60);
  assert.equal(dataset.manifest.parts.length, dataset.parts.length);
  let total = 0;
  for (const part of dataset.parts) {
    assert.ok(part.size_bytes <= 1048576);
    assert.match(part.filename, /^part-\d{5}\.jsonl$/);
    total += part.documents;
    const payload = readArtifact(host.home, part.artifact_id);
    assert.equal(parseJsonl(payload.bytes).length, part.documents);
  }
  assert.equal(total, 60);
});

test("async extract_content supports poll, cancel, resume, retry, and job guards", async () => {
  const key = "corpus-async-cancel-0001";
  const accepted = await host.call("extract_content", {
    archive_id: archive.archive_id,
    async: true,
    idempotency_key: key,
  });
  assert.equal(accepted.isError, false, JSON.stringify(accepted.structuredContent));
  const a = accepted.structuredContent;
  assert.equal(a.status, "accepted");
  assert.equal(a.result, null);
  assert.match(a.job.job_id, /^job_[0-9A-HJKMNP-TV-Z]{26}$/);
  assert.equal(a.job.poll_tool, "get_job_status");
  assert.equal(a.provenance.job_id, a.job.job_id);
  assert.equal(a.provenance.archive_id, archive.archive_id);

  const poll = await host.call("get_job_status", { job_id: a.job.job_id, wait_seconds: 0 });
  assert.equal(poll.isError, false);
  assert.ok(["queued", "running", "cancelling", "interrupted", "succeeded", "failed", "cancelled"].includes(poll.structuredContent.result.state));

  const cancel = await host.call("cancel_job", {
    job_id: a.job.job_id,
    reason: "test cancel",
    grace_seconds: 5,
  });
  assert.equal(cancel.isError, false, JSON.stringify(cancel.structuredContent));
  const c = cancel.structuredContent;
  assert.equal(c.result.state, "cancelled");
  assert.equal(c.result.resumable, true);
  assert.deepEqual(c.result.artifacts, []);
  assert.equal(c.result.already_terminal, false);
  assert.equal(c.result.provenance.job_id, a.job.job_id);
  assert.equal(c.provenance.job_id, a.job.job_id);
  assert.equal(c.provenance.content_trust, "mixed");

  const cancelAgain = await host.call("cancel_job", { job_id: a.job.job_id });
  assert.equal(cancelAgain.isError, false);
  assert.equal(cancelAgain.structuredContent.result.state, "cancelled");
  assert.equal(cancelAgain.structuredContent.result.already_terminal, true);

  const resumed = await host.call("extract_content", {
    archive_id: archive.archive_id,
    resume: true,
    idempotency_key: key,
  });
  assert.equal(resumed.isError, false, JSON.stringify(resumed.structuredContent));
  const r = resumed.structuredContent;
  assert.equal(r.status, "completed");
  assert.equal(r.result.artifact.kind, "corpus_jsonl");
  assert.equal(r.provenance.job_id, a.job.job_id);
  assert.deepEqual(r.provenance.artifact_ids, [r.result.artifact.artifact_id]);
  assertSidecarMatchesEnvelope(host.home, r.result.artifact, r, { expectArchive: true });

  const status = await host.call("get_job_status", { job_id: a.job.job_id });
  assert.equal(status.isError, false);
  assert.equal(status.structuredContent.result.state, "succeeded");
  assert.ok(status.structuredContent.result.attempt >= 2);
  assert.equal(status.structuredContent.result.artifacts.length, 1);
  assert.equal(status.structuredContent.result.artifacts[0].artifact_id, r.result.artifact.artifact_id);
  assert.equal(status.structuredContent.result.result.artifact.artifact_id, r.result.artifact.artifact_id);

  const retry = await host.call("extract_content", {
    archive_id: archive.archive_id,
    idempotency_key: key,
  });
  assert.equal(retry.isError, false, JSON.stringify(retry.structuredContent));
  assert.equal(retry.structuredContent.result.artifact.artifact_id, r.result.artifact.artifact_id);
  assert.equal(retry.structuredContent.provenance.job_id, a.job.job_id);
  assert.equal(retry.structuredContent.provenance.idempotency_replayed, true);

  const conflict = await host.call("extract_content", {
    archive_id: archive.archive_id,
    idempotency_key: key,
    min_chars: 120,
  });
  assert.equal(conflict.isError, true);
  assert.equal(conflict.structuredContent.error.code, "E_IDEMPOTENCY_CONFLICT");

  const cancelSucceeded = await host.call("cancel_job", { job_id: a.job.job_id });
  assert.equal(cancelSucceeded.isError, true);
  assert.equal(cancelSucceeded.structuredContent.error.code, "E_JOB_NOT_CANCELLABLE");
  assert.equal(cancelSucceeded.structuredContent.error.details.state, "succeeded");

  const resumeWithoutKey = await host.call("extract_content", {
    archive_id: archive.archive_id,
    resume: true,
  });
  assert.equal(resumeWithoutKey.isError, true);
  assert.equal(resumeWithoutKey.structuredContent.error.code, "E_INVALID_ARGUMENT");

  const unknown = await host.call("get_job_status", { job_id: "job_00000000000000000000000000" });
  assert.equal(unknown.isError, true);
  assert.equal(unknown.structuredContent.error.code, "E_NOT_FOUND");

  const db = openDb(host.home);
  try {
    const job = db.prepare("SELECT * FROM jobs WHERE job_id = ?").get(a.job.job_id);
    assert.equal(job.state, "succeeded");
    assert.ok(job.attempt >= 2);
    const attempts = db.prepare("SELECT * FROM job_attempts WHERE job_id = ? ORDER BY attempt").all(a.job.job_id);
    assert.ok(attempts.length >= 2);
    assert.equal(attempts[0].state, "cancelled");
    assert.equal(attempts[attempts.length - 1].state, "succeeded");
  } finally {
    db.close();
  }
});

test("extract_content require_valid fails invalid archives with E_VALIDATION_FAILED", async () => {
  const sample = readFileSync(path.join(REPO_ROOT, "docs", "sample-cli.warc"));
  const truncated = path.join(tmp.dir, "truncated.warc");
  writeFileSync(truncated, sample.subarray(0, 900));
  const badArchive = await registerArchive(host, truncated);
  const res = await host.call("extract_content", {
    archive_id: badArchive.archive_id,
    require_valid: true,
  });
  assert.equal(res.isError, true);
  const error = res.structuredContent.error;
  assert.equal(error.code, "E_VALIDATION_FAILED");
  assert.ok(Array.isArray(error.details.top_codes));
  assert.ok(error.details.top_codes.length >= 1);
  assert.match(error.details.job_id, /^job_[0-9A-HJKMNP-TV-Z]{26}$/);
  assert.equal(res.structuredContent.provenance.content_trust, "untrusted");
});
