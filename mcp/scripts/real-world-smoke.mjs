#!/usr/bin/env node
// Real-world smoke: exercises all 12 MCP tools over stdio and Streamable HTTP on
// the repository's real fixtures, cross-checks results against the moon-warc CLI,
// and emits a JSON report (rows, timings, CLI checks, mismatches).
//
// Usage:
//   node mcp/scripts/real-world-smoke.mjs [--out /tmp/real-world-smoke.json] [--bin <moon-warc>]
//
// Prerequisites: `moon build cmd/moon-warc --target native --release` and
// `cd mcp && npm ci && npm run build`.

import { createHash } from "node:crypto";
import { existsSync, mkdirSync, mkdtempSync, readFileSync, rmSync, statSync, writeFileSync } from "node:fs";
import os from "node:os";
import path from "node:path";
import { isDeepStrictEqual } from "node:util";
import { gunzipSync } from "node:zlib";
import {
  connectSdkHost,
  REPO_ROOT,
  runProcess,
  startHttpServerProcess,
  startHttpsFixtureServer,
} from "../tests/helpers.mjs";

const FIXTURES = [
  { rel: "docs/sample-cli.warc", format: "warc" },
  { rel: "docs/sample-cli.warc.gz", format: "warc.gz" },
  { rel: "docs/sample-timemachine.wacz", format: "wacz" },
  { rel: "fixtures/interop/warcio/example.warc", format: "warc" },
  { rel: "fixtures/interop/warcio/example.warc.gz", format: "warc.gz" },
  { rel: "fixtures/interop/commoncrawl/cc-main-2025-38-excerpt.warc.gz", format: "warc.gz" },
  { rel: "fixtures/interop/internetarchive/ia-blackbook-excerpt.warc.gz", format: "warc.gz" },
  { rel: "fixtures/interop/py-wacz/valid_example_2.wacz", format: "wacz" },
  { rel: "fixtures/interop/py-wacz/generated-example.wacz", format: "wacz" },
  { rel: "fixtures/interop/replayweb/example.wacz", format: "wacz" },
  { rel: "fixtures/interop/replayweb/iframetest.wacz", format: "wacz" },
  { rel: "fixtures/interop/warcio/example-iana.org-chunked.warc", format: "warc" },
  { rel: "fixtures/interop/warcio/example-digest.warc", format: "warc" },
  { rel: "fixtures/interop/warcio/example-trunc.warc", format: "warc" },
  { rel: "fixtures/interop/warcio/example-bad-non-chunked.warc.gz", format: "warc.gz" },
  { rel: "fixtures/interop/warcio/example-wrong-chunks.warc.gz", format: "warc.gz" },
  { rel: "fixtures/interop/warcio/example-space-in-target-uri.warc.gz", format: "warc.gz" },
  { rel: "fixtures/interop/warcio/example-wget-bad-target-uri.warc.gz", format: "warc.gz" },
  { rel: "fixtures/interop/warcio/post-test.warc.gz", format: "warc.gz" },
  { rel: "fixtures/interop/warcio/example-resource.warc.gz", format: "warc.gz" },
  { rel: "fixtures/interop/py-wacz/example-resource.warc.gz", format: "warc.gz" },
  { rel: "fixtures/interop/py-wacz/invalid_example_1.wacz", format: "wacz" },
  { rel: "fixtures/interop/warcio/example-bad.warc.gz.bad", format: "warc.gz" },
];

const TOOLS = [
  "register_archive",
  "inspect_archive",
  "validate_archive",
  "search_snapshots",
  "get_snapshot",
  "compare_snapshots",
  "extract_content",
  "analyze_corpus_quality",
  "deduplicate_corpus",
  "export_dataset",
  "get_job_status",
  "cancel_job",
];

function parseArgs(argv) {
  const opts = { out: null, bin: null };
  for (let i = 0; i < argv.length; i += 1) {
    if (argv[i] === "--out") opts.out = path.resolve(argv[++i]);
    else if (argv[i] === "--bin") opts.bin = path.resolve(argv[++i]);
    else throw new Error(`unknown argument: ${argv[i]}`);
  }
  return opts;
}

function resolveCliBin(explicit) {
  const candidates = [
    explicit,
    path.join(REPO_ROOT, "_build", "native", "release", "build", "cmd", "moon-warc", "moon-warc.exe"),
    path.join(REPO_ROOT, "_build", "native", "release", "build", "cmd", "moon-warc", "moon-warc"),
    path.join(REPO_ROOT, "_build", "native", "debug", "build", "cmd", "moon-warc", "moon-warc.exe"),
    path.join(REPO_ROOT, "_build", "native", "debug", "build", "cmd", "moon-warc", "moon-warc"),
  ].filter(Boolean);
  for (const candidate of candidates) {
    if (existsSync(candidate)) return candidate;
  }
  throw new Error(`moon-warc CLI not found; run: moon build cmd/moon-warc --target native --release`);
}

const opts = parseArgs(process.argv.slice(2));
const CLI_BIN = resolveCliBin(opts.bin);
const TMP = mkdtempSync(path.join(os.tmpdir(), "moon-warc-real-smoke-"));
const startedAt = new Date().toISOString();

const round = (n) => Math.round(n * 100) / 100;
const sha256 = (buf) => `sha256:${createHash("sha256").update(buf).digest("hex")}`;
const slug = (rel) => rel.replace(/[^A-Za-z0-9]+/g, "_").replace(/^_+|_+$/g, "");
const parseJson = (text) => {
  try {
    return JSON.parse(text);
  } catch {
    return null;
  }
};
const pad17 = (ts) => (typeof ts === "string" ? ts.padEnd(17, "0") : ts);
const postDropSum = (dropped) =>
  (dropped?.too_short ?? 0) +
  (dropped?.low_quality ?? 0) +
  (dropped?.language ?? 0) +
  (dropped?.exact_dup ?? 0) +
  (dropped?.near_dup ?? 0) +
  (dropped?.unsupported_encoding ?? 0);
const readIfExists = (p) => (existsSync(p) ? readFileSync(p) : null);
const lines = (buf) => (buf ? buf.toString("utf8").split("\n").filter((l) => l.length > 0) : []);
const jsonl = (buf) => lines(buf).map((l) => JSON.parse(l));

async function cli(args) {
  const t0 = performance.now();
  const r = await runProcess(CLI_BIN, args, { cwd: REPO_ROOT });
  return { ...r, ms: round(performance.now() - t0), json: parseJson(r.stdout.trim()) };
}

const cliCache = new Map();
const cliVariantCache = new Map();

async function cliBaseline(fixture) {
  if (cliCache.has(fixture.rel)) return cliCache.get(fixture.rel);
  const abs = path.join(REPO_ROOT, fixture.rel);
  const dir = path.join(TMP, "cli", slug(fixture.rel));
  mkdirSync(dir, { recursive: true });
  const inspect = await cli(["inspect", "--json", "--", abs]);
  const validateStrict = await cli(["validate", "--strict", "--json", "--", abs]);
  const validateCompat = await cli(["validate", "--compat", "--json", "--", abs]);
  const corpusPath = path.join(dir, "corpus.jsonl");
  const extract = await cli([
    "extract", "--json", "--dedup", "none", "--min-chars", "80", "--max-chars", "500000",
    "--max-docs", "1000", "--max-body-bytes", "2097152", "--artifact-format", "jsonl",
    "-o", corpusPath, "--", abs,
  ]);
  const corpusBytes = readIfExists(corpusPath);
  let quality = null;
  let dedup = null;
  let dedupReport = null;
  let dedupCorpusBytes = null;
  if (extract.code === 0 && corpusBytes !== null) {
    quality = await cli([
      "quality", "--json", "--preview-examples", "5", "--max-documents", "100000", "--", corpusPath,
    ]);
    const dedupOut = path.join(dir, "dedup.jsonl");
    const reportPath = path.join(dir, "dedup-report.json");
    dedup = await cli([
      "dedup", "--json", "--method", "hybrid", "--simhash-max-hamming", "3", "--minhash-threshold", "0.8",
      "--keep", "first", "--preview-clusters", "20", "--max-documents", "100000",
      "-o", dedupOut, "--report", reportPath, "--", corpusPath,
    ]);
    dedupCorpusBytes = readIfExists(dedupOut);
    dedupReport = parseJson(readIfExists(reportPath)?.toString("utf8") ?? "");
  }
  const baseline = {
    abs,
    inspect,
    validateStrict,
    validateCompat,
    extract,
    corpusPath,
    corpusBytes,
    quality,
    dedup,
    dedupReport,
    dedupCorpusBytes,
  };
  cliCache.set(fixture.rel, baseline);
  return baseline;
}

async function cliExtractVariant(fixture, key, options = {}) {
  const cacheKey = `${fixture.rel}::${key}`;
  if (cliVariantCache.has(cacheKey)) return cliVariantCache.get(cacheKey);
  const abs = path.join(REPO_ROOT, fixture.rel);
  const dir = path.join(TMP, "cli", slug(fixture.rel));
  mkdirSync(dir, { recursive: true });
  const format = options.artifactFormat ?? "jsonl";
  const outPath = path.join(dir, `${key}.${format}`);
  const args = [
    "extract", "--json", "--dedup", options.dedup ?? "none",
    "--min-chars", String(options.minChars ?? 80),
    "--max-chars", String(options.maxChars ?? 500000),
    "--max-docs", String(options.maxDocs ?? 1000),
    "--max-body-bytes", String(options.maxBodyBytes ?? 2097152),
    "--artifact-format", format,
    "-o", outPath,
  ];
  if (options.urlPrefix !== undefined) args.push("--url-prefix", options.urlPrefix);
  if (options.from !== undefined) args.push("--from", options.from);
  if (options.to !== undefined) args.push("--to", options.to);
  if (options.mime !== undefined) args.push("--mime", options.mime);
  if (options.statusMin !== undefined) args.push("--status-min", String(options.statusMin));
  if (options.statusMax !== undefined) args.push("--status-max", String(options.statusMax));
  if (options.allowedLanguages?.length) args.push("--allowed-languages", options.allowedLanguages.join(","));
  args.push("--", abs);
  const run = await cli(args);
  const raw = readIfExists(outPath);
  const result = { run, outPath, raw, bytes: raw ? (format === "jsonl.gz" ? gunzipSync(raw) : raw) : null };
  cliVariantCache.set(cacheKey, result);
  return result;
}

async function cliQuality(corpusPath, previewExamples = 5, maxDocuments = 100000) {
  return await cli([
    "quality", "--json", "--preview-examples", String(previewExamples),
    "--max-documents", String(maxDocuments), "--", corpusPath,
  ]);
}

async function cliDedup(corpusPath, key, options = {}) {
  const dir = path.dirname(corpusPath);
  const outPath = path.join(dir, `${key}.dedup.jsonl`);
  const reportPath = path.join(dir, `${key}.dedup-report.json`);
  const run = await cli([
    "dedup", "--json", "--method", options.method ?? "hybrid",
    "--simhash-max-hamming", String(options.simhashMaxHamming ?? 3),
    "--minhash-threshold", String(options.minhashThreshold ?? 0.8),
    "--keep", options.keep ?? "first",
    "--preview-clusters", String(options.previewClusters ?? 20),
    "--max-documents", String(options.maxDocuments ?? 100000),
    "-o", outPath, "--report", reportPath, "--", corpusPath,
  ]);
  return {
    run,
    outPath,
    reportPath,
    corpusBytes: readIfExists(outPath),
    report: parseJson(readIfExists(reportPath)?.toString("utf8") ?? ""),
  };
}

async function cliExport(corpusPath, key, options = {}) {
  const dir = path.dirname(corpusPath);
  mkdirSync(dir, { recursive: true });
  const format = options.format ?? "jsonl.gz";
  const ext = format === "jsonl.gz" ? "jsonl.gz" : "jsonl";
  const outPath = options.splitBytes
    ? path.join(dir, `${key}-parts`)
    : path.join(dir, `${key}`, `part-00001.${ext}`);
  mkdirSync(options.splitBytes ? outPath : path.dirname(outPath), { recursive: true });
  const manifestPath = path.join(dir, `${key}.manifest.json`);
  const args = [
    "export", "--json", "--format", format, "-o", outPath, "--manifest", manifestPath,
    "--name", options.name ?? "dataset",
    "--max-documents", String(options.maxDocuments ?? 100000),
    "--max-bytes", String(options.maxBytes ?? 536870912),
  ];
  if (options.fields?.length) args.push("--fields", options.fields.join(","));
  args.push(options.includeProvenance === false ? "--no-provenance" : "--include-provenance");
  if (options.splitBytes) args.push("--split-bytes", String(options.splitBytes));
  if (options.archiveId) args.push("--archive-id", options.archiveId);
  if (options.archiveSha256) args.push("--archive-sha256", options.archiveSha256);
  if (options.corpusArtifactId) args.push("--corpus-artifact-id", options.corpusArtifactId);
  args.push("--", corpusPath);
  const run = await cli(args);
  const json = run.json;
  const parts = [];
  if (json?.dataset?.parts) {
    for (const part of json.dataset.parts) {
      const p = part.path ?? path.join(outPath, part.filename);
      const raw = readIfExists(p);
      parts.push({ filename: part.filename, raw, bytes: raw ? (format === "jsonl.gz" ? gunzipSync(raw) : raw) : null });
    }
  }
  const manifestRaw = readIfExists(manifestPath);
  return { run, json, outPath, manifestPath, parts, manifestRaw, manifest: parseJson(manifestRaw?.toString("utf8") ?? "") };
}

async function cliIndex(fixture, archiveId) {
  const key = `${fixture.rel}::${archiveId}`;
  if (cliVariantCache.has(key)) return cliVariantCache.get(key);
  const abs = path.join(REPO_ROOT, fixture.rel);
  const dir = path.join(TMP, "cli", slug(fixture.rel));
  mkdirSync(dir, { recursive: true });
  const outPath = path.join(dir, `index-${archiveId}.jsonl`);
  const run = await cli(["index", "--format", "jsonl", "--archive-id", archiveId, "-o", outPath, "--", abs]);
  const raw = readIfExists(outPath);
  const records = raw ? jsonl(raw) : [];
  const result = { run, records, raw };
  cliVariantCache.set(key, result);
  return result;
}

async function cliSnapshot(fixture, args) {
  const abs = path.join(REPO_ROOT, fixture.rel);
  return await cli(["snapshot", "--json", ...args, "--", abs]);
}

function makeCaller(callFn) {
  return async (tool, args) => {
    const t0 = performance.now();
    try {
      const res = await callFn(tool, args);
      const ms = round(performance.now() - t0);
      const sc = res?.structuredContent ?? null;
      return {
        tool,
        args,
        ms,
        isError: res?.isError === true,
        sc,
        contentText: res?.content?.[0]?.text ?? null,
        raw: res,
      };
    } catch (err) {
      return {
        tool,
        args,
        ms: round(performance.now() - t0),
        isError: true,
        sc: null,
        contentText: null,
        thrown: err instanceof Error ? err.message : String(err),
      };
    }
  };
}

function artifactPath(transport, artifactId, filename) {
  return path.join(transport.home, "tenants", transport.tenant, "artifacts", artifactId, filename);
}

function readArtifact(transport, artifactId, filename) {
  const p = artifactPath(transport, artifactId, filename);
  return { path: p, raw: readIfExists(p) };
}

function normalizeExportRecord(record) {
  if (record && typeof record === "object" && record._provenance && typeof record._provenance === "object") {
    const copy = structuredClone(record);
    delete copy._provenance.exported_at;
    return copy;
  }
  return record;
}

function compareInspect(mcp, cliInspect, fixture) {
  const issues = [];
  const notes = [];
  const cliOk = cliInspect.code === 0 && cliInspect.json;
  if (!cliOk) {
    if (mcp.sc?.ok === false) {
      const msg = String(mcp.sc.error?.message ?? "");
      const cliErr = String(cliInspect.stderr || cliInspect.json?.error || "").trim();
      if (!cliErr || !msg.includes(cliErr.replace(/^error:\s*/, "").slice(0, 80))) {
        issues.push(`inspect error message does not include CLI error: ${msg}`);
      }
      notes.push(`CLI inspect exit=${cliInspect.code}; MCP error ${mcp.sc.error?.code}`);
    } else {
      issues.push(`CLI inspect failed (exit ${cliInspect.code}) but MCP inspect succeeded`);
    }
    return { issues, notes, expectedError: true };
  }
  if (mcp.sc?.ok !== true) {
    issues.push(`MCP inspect failed: ${mcp.sc?.error?.code ?? mcp.thrown ?? "unknown"}`);
    return { issues, notes };
  }
  const r = mcp.sc.result;
  const c = cliInspect.json;
  for (const field of ["format", "size_bytes", "records", "types", "offsets"]) {
    if (!isDeepStrictEqual(r[field], c[field] ?? null)) {
      issues.push(`inspect.${field} mismatch: mcp=${JSON.stringify(r[field])} cli=${JSON.stringify(c[field] ?? null)}`);
    }
  }
  if (c.wacz === null || c.wacz === undefined) {
    if (r.wacz !== null) issues.push(`inspect.wacz expected null, got ${JSON.stringify(r.wacz)}`);
  } else if (r.wacz === null) {
    issues.push("inspect.wacz expected object, got null");
  } else {
    const { lists_truncated: _cliListsTruncated, ...cliWacz } = c.wacz;
    const { lists_truncated: mcpListsTruncated, ...mcpWacz } = r.wacz;
    if (!isDeepStrictEqual(mcpWacz, cliWacz)) {
      issues.push(`inspect.wacz mismatch: mcp=${JSON.stringify(mcpWacz)} cli=${JSON.stringify(cliWacz)}`);
    }
    if (typeof mcpListsTruncated !== "boolean") issues.push("inspect.wacz.lists_truncated missing");
    else notes.push("MCP adds wacz.lists_truncated (CLI inspect omits it)");
  }
  const fileSha = sha256(readFileSync(path.join(REPO_ROOT, fixture.rel)));
  if (r.sha256 !== fileSha) issues.push(`inspect.sha256 mismatch: mcp=${r.sha256} file=${fileSha}`);
  if (r.archive_id !== mcp.sc.provenance?.archive_id) issues.push("inspect archive_id/provenance mismatch");
  return { issues, notes };
}

function compareValidate(mcp, cliRun, mode) {
  const issues = [];
  const notes = [];
  const c = cliRun.json;
  if (!c) {
    issues.push(`CLI validate ${mode} produced no JSON (exit ${cliRun.code})`);
    return { issues, notes };
  }
  if (mcp.sc?.ok !== true) {
    issues.push(`MCP validate failed: ${mcp.sc?.error?.code ?? mcp.thrown ?? "unknown"}`);
    return { issues, notes };
  }
  const r = mcp.sc.result;
  if (r.mode !== mode) issues.push(`validate.mode mismatch: ${r.mode} != ${mode}`);
  if (r.valid !== c.valid) issues.push(`validate.valid mismatch: mcp=${r.valid} cli=${c.valid}`);
  if (r.format !== c.format) issues.push(`validate.format mismatch: mcp=${r.format} cli=${c.format}`);
  if (typeof c.error === "string" && c.error.length > 0) {
    if (r.valid !== false) issues.push("CLI reported valid=false with error but MCP valid=true");
    if (r.error_count !== 1) issues.push(`validate.error_count expected 1 for parse error, got ${r.error_count}`);
    const diag = r.diagnostics?.[0];
    if (!diag || !["PARSE_ERROR", "TRUNCATED_ARCHIVE"].includes(diag.code)) {
      issues.push(`validate parse-error diagnostic code unexpected: ${diag?.code}`);
    } else if (!String(diag.message).includes(String(c.error).slice(0, 60))) {
      issues.push(`validate parse-error diagnostic message mismatch: ${diag.message}`);
    }
    notes.push(`CLI {valid:false,error} mapped to synthetic ${diag?.code} diagnostic`);
    return { issues, notes };
  }
  if (r.record_count !== (c.record_count ?? 0)) issues.push(`validate.record_count mismatch: mcp=${r.record_count} cli=${c.record_count}`);
  if (r.error_count !== c.error_count) issues.push(`validate.error_count mismatch: mcp=${r.error_count} cli=${c.error_count}`);
  if (r.warning_count !== c.warning_count) issues.push(`validate.warning_count mismatch: mcp=${r.warning_count} cli=${c.warning_count}`);
  if (!isDeepStrictEqual(r.diagnostics, c.diagnostics ?? [])) {
    issues.push(`validate.diagnostics mismatch: mcp=${JSON.stringify(r.diagnostics)} cli=${JSON.stringify(c.diagnostics ?? [])}`);
  }
  if ((r.wacz_verified ?? null) !== (c.wacz_verified ?? null)) issues.push(`validate.wacz_verified mismatch: mcp=${r.wacz_verified} cli=${c.wacz_verified}`);
  if ((r.wacz_version ?? null) !== (c.wacz_version ?? null)) issues.push(`validate.wacz_version mismatch: mcp=${r.wacz_version} cli=${c.wacz_version}`);
  return { issues, notes };
}

function compareSearch(mcp, cliIndexRun) {
  const issues = [];
  const notes = [];
  if (mcp.sc?.ok !== true) {
    issues.push(`MCP search failed: ${mcp.sc?.error?.code ?? mcp.thrown ?? "unknown"}`);
    return { issues, notes };
  }
  const items = mcp.sc.result.items;
  const cliRecords = cliIndexRun.records;
  if (items.length !== cliRecords.length) {
    issues.push(`search item count mismatch: mcp=${items.length} cli=${cliRecords.length}`);
  }
  const cliById = new Map(cliRecords.map((r) => [r.snapshot_id, r]));
  const mcpById = new Map(items.map((r) => [r.snapshot_id, r]));
  for (const id of cliById.keys()) {
    if (!mcpById.has(id)) issues.push(`search missing CLI snapshot ${id}`);
  }
  for (const item of items) {
    const c = cliById.get(item.snapshot_id);
    if (!c) {
      issues.push(`search returned snapshot not in CLI index: ${item.snapshot_id}`);
      continue;
    }
    const expected = {
      url: c.url,
      surt: c.surt,
      timestamp: pad17(c.timestamp),
      record_type: c.record_type,
      http_status: c.status,
      mime: c.mime,
      digest: c.digest,
      offset: c.offset,
      length: c.length,
      record_id: c.record_id,
    };
    for (const [field, value] of Object.entries(expected)) {
      if (!isDeepStrictEqual(item[field], value)) {
        issues.push(`search ${item.snapshot_id}.${field} mismatch: mcp=${JSON.stringify(item[field])} cli=${JSON.stringify(value)}`);
      }
    }
  }
  if (cliRecords.some((r) => r.timestamp.length !== 17)) {
    notes.push("CLI index timestamps are 14 digits; MCP pads to 17 digits (normalized)");
  }
  return { issues, notes };
}

function compareSnapshot(mcp, cliRun, selectorNote) {
  const issues = [];
  const notes = [];
  const c = cliRun.json;
  if (!c) {
    issues.push(`CLI snapshot produced no JSON (exit ${cliRun.code}): ${cliRun.stderr.trim().slice(0, 200)}`);
    return { issues, notes };
  }
  if (mcp.sc?.ok !== true) {
    issues.push(`MCP get_snapshot failed: ${mcp.sc?.error?.code ?? mcp.thrown ?? "unknown"}`);
    return { issues, notes };
  }
  const r = mcp.sc.result;
  for (const field of ["url", "surt", "record_type", "http_status", "mime", "record_id", "offset", "length", "digest"]) {
    if (!isDeepStrictEqual(r[field], c[field] ?? null)) {
      issues.push(`get_snapshot.${field} mismatch (${selectorNote}): mcp=${JSON.stringify(r[field])} cli=${JSON.stringify(c[field] ?? null)}`);
    }
  }
  if (pad17(r.timestamp) !== pad17(c.timestamp)) {
    issues.push(`get_snapshot.timestamp mismatch (${selectorNote}): mcp=${r.timestamp} cli=${c.timestamp}`);
  }
  if (!isDeepStrictEqual(r.headers ?? {}, c.headers ?? {})) {
    issues.push(`get_snapshot.headers mismatch (${selectorNote})`);
  }
  if (!isDeepStrictEqual(r.body ?? null, c.body ?? null)) {
    const rb = r.body ?? null;
    const cb = c.body ?? null;
    if (rb === null || cb === null) {
      issues.push(`get_snapshot.body mismatch (${selectorNote}): mcp=${rb === null ? "null" : "object"} cli=${cb === null ? "null" : "object"}`);
    } else {
      for (const field of ["encoding", "data", "bytes", "total_bytes", "sha256", "truncated", "decoded", "content_encoding"]) {
        if (!isDeepStrictEqual(rb[field], cb[field] ?? null)) {
          issues.push(`get_snapshot.body.${field} mismatch (${selectorNote}): mcp=${JSON.stringify(rb[field])} cli=${JSON.stringify(cb[field] ?? null)}`);
        }
      }
    }
  }
  if (c.timestamp && c.timestamp.length === 14) notes.push("CLI snapshot timestamp 14 digits; MCP pads to 17 digits");
  return { issues, notes };
}

function compareCompare(mcp, cliLeft, cliRight) {
  const issues = [];
  const notes = [];
  if (mcp.sc?.ok !== true) {
    issues.push(`MCP compare_snapshots failed: ${mcp.sc?.error?.code ?? mcp.thrown ?? "unknown"}`);
    return { issues, notes };
  }
  const r = mcp.sc.result;
  for (const [side, cliRun] of [["left", cliLeft], ["right", cliRight]]) {
    const c = cliRun?.json;
    if (!c) continue;
    const s = r[side];
    if (s.url !== c.url) issues.push(`compare.${side}.url mismatch`);
    if (s.http_status !== (c.http_status ?? null)) issues.push(`compare.${side}.http_status mismatch: mcp=${s.http_status} cli=${c.http_status}`);
    if (s.mime !== (c.mime ?? null)) issues.push(`compare.${side}.mime mismatch: mcp=${s.mime} cli=${c.mime}`);
    if (pad17(s.timestamp) !== pad17(c.timestamp)) issues.push(`compare.${side}.timestamp mismatch: mcp=${s.timestamp} cli=${c.timestamp}`);
    if (c.body) {
      if (s.body_bytes !== c.body.total_bytes) issues.push(`compare.${side}.body_bytes mismatch: mcp=${s.body_bytes} cli=${c.body.total_bytes}`);
      if (s.body_sha256 !== c.body.sha256) issues.push(`compare.${side}.body_sha256 mismatch: mcp=${s.body_sha256} cli=${c.body.sha256}`);
    }
  }
  const expectedEqual = r.left.body_sha256 === r.right.body_sha256;
  if (r.body.equal !== expectedEqual) issues.push(`compare.body.equal mismatch: mcp=${r.body.equal} expected=${expectedEqual}`);
  if (r.body.left_sha256 !== r.left.body_sha256) issues.push("compare.body.left_sha256 mismatch");
  if (r.body.right_sha256 !== r.right.body_sha256) issues.push("compare.body.right_sha256 mismatch");
  if (expectedEqual) {
    if (r.body.mode === "text") {
      if (r.body.similarity !== 1) issues.push(`compare.body.similarity expected 1, got ${r.body.similarity}`);
    } else if (r.body.similarity !== null) {
      issues.push(`compare.body.similarity expected null in metadata mode, got ${r.body.similarity}`);
    }
    if (r.body.lines_added !== 0 || r.body.lines_removed !== 0) issues.push("compare equal bodies reported line changes");
  } else if (r.body.mode === "text") {
    if (typeof r.body.similarity !== "number") issues.push("compare.body.similarity missing for text diff");
    if (!r.body.diff && !r.body.diff_truncated) issues.push("compare.body.diff missing for text diff");
  } else if (r.body.similarity !== null) {
    issues.push(`compare.body.similarity expected null in metadata mode, got ${r.body.similarity}`);
  }
  return { issues, notes };
}

function compareMeta(issues, fixture) {
  if (issues.length > 0 && issues.every((i) => i.includes(".mime mismatch"))) {
    return {
      severity: "P2",
      kind: "cli-snapshot-index-mime",
      repro: `moon-warc snapshot ${fixture} --snapshot-id <id> --archive-id <arc> --json vs moon-warc index ${fixture} --format jsonl --archive-id <arc>`,
    };
  }
  return { severity: "P1", kind: "output-mismatch", repro: `compare_snapshots on ${fixture}` };
}

function snapshotMeta(issues, fixture, selector) {
  if (issues.length === 0) return {};
  if (issues.every((i) => i.includes(".mime mismatch"))) {
    return {
      severity: "P2",
      kind: "cli-snapshot-index-mime",
      repro: `moon-warc snapshot ${fixture} --snapshot-id <id> --archive-id <arc> --json vs moon-warc index ${fixture} --format jsonl --archive-id <arc>`,
    };
  }
  if (issues.every((i) => i.includes("get_snapshot.body."))) {
    return {
      severity: "P2",
      kind: "cli-snapshot-body-encoding",
      repro: `register ${fixture}; get_snapshot with default body_encoding=auto; compare with: moon-warc snapshot ${fixture} --snapshot-id <id> --archive-id <arc> --json`,
    };
  }
  if (selector === "url") {
    return { severity: "P1", kind: "url-selector-record-mismatch", repro: `register ${fixture}; get_snapshot {archive_id, url}; compare with: moon-warc snapshot ${fixture} --url <url> --json` };
  }
  if (selector.startsWith("url+timestamp")) {
    return { severity: "P1", kind: "url-timestamp-selector-record-mismatch", repro: `register ${fixture}; get_snapshot {archive_id, url, timestamp}; compare with: moon-warc snapshot ${fixture} --url <url> --timestamp <ts> --json` };
  }
  return { severity: "P1", kind: "output-mismatch", repro: `get_snapshot on ${fixture}` };
}

function compareExtract(mcp, cliExtractRun, cliCorpusBytes, mcpArtifactRaw, options = {}) {
  const issues = [];
  const notes = [];
  const c = cliExtractRun.json;
  if (cliExtractRun.code !== 0) {
    if (mcp.sc?.ok === false) {
      const msg = String(mcp.sc.error?.message ?? "");
      const cliErr = String(c?.error ?? cliExtractRun.stderr ?? "").trim();
      if (cliErr && !msg.includes(cliErr.slice(0, 60))) issues.push(`extract error message mismatch: mcp=${msg} cli=${cliErr}`);
      notes.push(`CLI extract exit=${cliExtractRun.code}; MCP error ${mcp.sc.error?.code}`);
    } else {
      issues.push(`CLI extract failed (exit ${cliExtractRun.code}) but MCP succeeded`);
    }
    return { issues, notes, expectedError: true };
  }
  if (mcp.sc?.ok !== true) {
    issues.push(`MCP extract failed: ${mcp.sc?.error?.code ?? mcp.thrown ?? "unknown"}`);
    return { issues, notes };
  }
  const r = mcp.sc.result;
  const s = r.summary;
  if (s.records_scanned !== c.records) issues.push(`extract.records_scanned mismatch: mcp=${s.records_scanned} cli=${c.records}`);
  if (s.html_candidates !== c.html_candidates) issues.push(`extract.html_candidates mismatch: mcp=${s.html_candidates} cli=${c.html_candidates}`);
  if (s.documents_extracted !== c.kept_documents) issues.push(`extract.documents_extracted mismatch: mcp=${s.documents_extracted} cli=${c.kept_documents}`);
  if (!isDeepStrictEqual(s.dropped, c.dropped)) issues.push(`extract.dropped mismatch: mcp=${JSON.stringify(s.dropped)} cli=${JSON.stringify(c.dropped)}`);
  const expectedDropped = postDropSum(c.dropped);
  if (s.documents_dropped !== expectedDropped) {
    issues.push(`extract.documents_dropped mismatch: mcp=${s.documents_dropped} expected(post-drop)=${expectedDropped}`);
  }
  if (s.total_input_bytes !== c.total_input_bytes) issues.push(`extract.total_input_bytes mismatch: mcp=${s.total_input_bytes} cli=${c.total_input_bytes}`);
  if (s.total_output_chars !== c.total_output_chars) issues.push(`extract.total_output_chars mismatch: mcp=${s.total_output_chars} cli=${c.total_output_chars}`);
  if (!isDeepStrictEqual(s.languages, c.languages)) issues.push(`extract.languages mismatch: mcp=${JSON.stringify(s.languages)} cli=${JSON.stringify(c.languages)}`);
  const cliRecords = jsonl(cliCorpusBytes);
  const previewLimit = options.previewDocuments ?? 10;
  const expectedPreviewCount = Math.min(cliRecords.length, previewLimit);
  if (r.documents_preview.length !== expectedPreviewCount) {
    issues.push(`extract.preview count mismatch: mcp=${r.documents_preview.length} expected=${expectedPreviewCount}`);
  }
  for (let i = 0; i < r.documents_preview.length; i += 1) {
    const p = r.documents_preview[i];
    const cr = cliRecords[i];
    if (!cr) {
      issues.push(`extract.preview[${i}] has no CLI corpus record`);
      continue;
    }
    const expected = {
      record_id: cr.record_id,
      url: cr.url,
      surt: cr.surt,
      date: cr.date,
      title: cr.title ?? null,
      language: cr.language,
      text: cr.text.length > 2000 ? cr.text.slice(0, 2000) : cr.text,
      char_count: cr.char_count,
      word_count: cr.word_count,
      alpha_ratio: cr.alpha_ratio,
      duplicate_line_ratio: cr.duplicate_line_ratio,
      unique_token_ratio: cr.unique_token_ratio,
      quality_score: cr.quality_score,
      content_sha256: cr.content_sha256,
      simhash: cr.simhash,
      warc_offset: cr.warc_offset,
      warc_length: cr.warc_length,
    };
    for (const [field, value] of Object.entries(expected)) {
      if (!isDeepStrictEqual(p[field], value)) {
        issues.push(`extract.preview[${i}].${field} mismatch: mcp=${JSON.stringify(p[field])} cli=${JSON.stringify(value)}`);
      }
    }
  }
  const expectedTruncated = cliRecords.length > previewLimit || cliRecords.some((cr) => cr.text.length > 2000);
  if (r.preview_truncated !== expectedTruncated) {
    issues.push(`extract.preview_truncated mismatch: mcp=${r.preview_truncated} expected=${expectedTruncated}`);
  }
  if (mcpArtifactRaw !== null && cliCorpusBytes !== null) {
    const format = options.artifactFormat ?? "jsonl";
    const mcpBytes = format === "jsonl.gz" ? gunzipSync(mcpArtifactRaw) : mcpArtifactRaw;
    if (!mcpBytes.equals(cliCorpusBytes)) {
      issues.push(`extract artifact bytes differ from CLI extract output (${format})`);
    } else if (!mcpArtifactRaw.equals(cliCorpusBytes)) {
      notes.push(`artifact ${format} decompressed bytes identical to CLI output; compressed bytes differ`);
    }
  }
  if (r.artifact) {
    if (mcpArtifactRaw === null) {
      issues.push(`extract artifact file missing for ${r.artifact.artifact_id}`);
    } else {
      if (r.artifact.sha256 !== sha256(mcpArtifactRaw)) issues.push("extract artifact sha256 mismatch");
      if (r.artifact.size_bytes !== mcpArtifactRaw.length) issues.push("extract artifact size mismatch");
    }
  }
  return { issues, notes };
}

function compareQuality(mcp, cliQualityRun, options = {}) {
  const issues = [];
  const notes = [];
  const c = cliQualityRun.json;
  if (!c) {
    issues.push(`CLI quality produced no JSON (exit ${cliQualityRun.code})`);
    return { issues, notes };
  }
  if (mcp.sc?.ok !== true) {
    issues.push(`MCP quality failed: ${mcp.sc?.error?.code ?? mcp.thrown ?? "unknown"}`);
    return { issues, notes };
  }
  const r = mcp.sc.result;
  for (const field of ["documents", "total_chars", "total_words", "avg_chars", "median_chars"]) {
    if (r[field] !== c[field]) issues.push(`quality.${field} mismatch: mcp=${r[field]} cli=${c[field]}`);
  }
  if (!isDeepStrictEqual(r.quality_score, c.quality_score)) issues.push(`quality.quality_score mismatch: mcp=${JSON.stringify(r.quality_score)} cli=${JSON.stringify(c.quality_score)}`);
  if (!isDeepStrictEqual(r.languages, c.languages)) issues.push(`quality.languages mismatch: mcp=${JSON.stringify(r.languages)} cli=${JSON.stringify(c.languages)}`);
  if (!isDeepStrictEqual(r.domains, (c.domains ?? []).slice(0, 10))) issues.push(`quality.domains mismatch: mcp=${JSON.stringify(r.domains)} cli=${JSON.stringify((c.domains ?? []).slice(0, 10))}`);
  if (!isDeepStrictEqual(r.quality_histogram, c.quality_histogram)) issues.push("quality.quality_histogram mismatch");
  if (!isDeepStrictEqual(r.duplicates, c.duplicates)) issues.push(`quality.duplicates mismatch: mcp=${JSON.stringify(r.duplicates)} cli=${JSON.stringify(c.duplicates)}`);
  if (!isDeepStrictEqual(r.warnings, c.warnings ?? [])) issues.push(`quality.warnings mismatch: mcp=${JSON.stringify(r.warnings)} cli=${JSON.stringify(c.warnings ?? [])}`);
  const previewExamples = options.previewExamples ?? 5;
  const expectedExamples = (c.examples ?? []).slice(0, previewExamples);
  if (!isDeepStrictEqual(r.examples, expectedExamples)) issues.push(`quality.examples mismatch: mcp=${JSON.stringify(r.examples)} cli=${JSON.stringify(expectedExamples)}`);
  if (options.archiveSource) {
    const ex = r.extraction;
    if (!ex) {
      issues.push("quality.extraction missing for archive source");
    } else {
      if (ex.records_scanned !== options.cliExtract.records) issues.push(`quality.extraction.records_scanned mismatch: mcp=${ex.records_scanned} cli=${options.cliExtract.records}`);
      if (ex.html_candidates !== options.cliExtract.html_candidates) issues.push(`quality.extraction.html_candidates mismatch: mcp=${ex.html_candidates} cli=${options.cliExtract.html_candidates}`);
      if (ex.kept !== options.cliExtract.kept_documents) issues.push(`quality.extraction.kept mismatch: mcp=${ex.kept} cli=${options.cliExtract.kept_documents}`);
      if (!isDeepStrictEqual(ex.dropped, options.cliExtract.dropped)) issues.push("quality.extraction.dropped mismatch");
    }
  } else if (r.extraction !== null) {
    issues.push("quality.extraction expected null for artifact source");
  }
  const extraCliFields = Object.keys(c).filter((k) => !(k in r) && !["file", "source", "min_chars", "max_chars", "avg_words", "avg_alpha_ratio", "avg_duplicate_line_ratio", "avg_unique_token_ratio", "link_density", "encoding", "artifact"].includes(k));
  if (extraCliFields.length > 0) notes.push(`CLI quality extra fields not in MCP schema: ${extraCliFields.join(",")}`);
  return { issues, notes };
}

function compareDedup(mcp, cliDedupRun, cliReport, cliCorpusBytes, mcpCorpusRaw, mcpReportRaw, options = {}) {
  const issues = [];
  const notes = [];
  const c = cliDedupRun.json;
  if (!c) {
    issues.push(`CLI dedup produced no JSON (exit ${cliDedupRun.code})`);
    return { issues, notes };
  }
  if (mcp.sc?.ok !== true) {
    issues.push(`MCP dedup failed: ${mcp.sc?.error?.code ?? mcp.thrown ?? "unknown"}`);
    return { issues, notes };
  }
  const r = mcp.sc.result;
  for (const field of ["documents_in", "documents_kept", "documents_dropped"]) {
    if (r[field] !== c[field]) issues.push(`dedup.${field} mismatch: mcp=${r[field]} cli=${c[field]}`);
  }
  if (!isDeepStrictEqual(r.dropped, c.dropped)) issues.push(`dedup.dropped mismatch: mcp=${JSON.stringify(r.dropped)} cli=${JSON.stringify(c.dropped)}`);
  const previewClusters = options.previewClusters ?? 20;
  const cliDuplicateClusters = (cliReport?.clusters ?? c.clusters ?? []).filter(
    (cl) => Array.isArray(cl.duplicates) && cl.duplicates.length > 0 && cl.size >= 2,
  );
  const expectedClusters = cliDuplicateClusters.slice(0, previewClusters);
  if (!isDeepStrictEqual(r.clusters, expectedClusters)) {
    issues.push(`dedup.clusters mismatch: mcp=${JSON.stringify(r.clusters)} expected=${JSON.stringify(expectedClusters)}`);
  }
  const expectedTruncated = cliDuplicateClusters.length > previewClusters || cliReport?.clusters_truncated === true || c.clusters_truncated === true;
  if (r.clusters_truncated !== expectedTruncated) {
    issues.push(`dedup.clusters_truncated mismatch: mcp=${r.clusters_truncated} expected=${expectedTruncated}`);
  }
  const singletonCount = (cliReport?.clusters ?? c.clusters ?? []).filter((cl) => cl.size < 2).length;
  if (singletonCount > 0) notes.push(`CLI report has ${singletonCount} singleton cluster(s); MCP preview filters to duplicate clusters (size>=2) per contract`);
  if (cliCorpusBytes !== null && mcpCorpusRaw !== null && !mcpCorpusRaw.equals(cliCorpusBytes)) {
    issues.push("dedup corpus artifact bytes differ from CLI dedup output");
  }
  if (mcpReportRaw !== null) {
    const report = parseJson(mcpReportRaw.toString("utf8"));
    if (!report) {
      issues.push("dedup report artifact is not valid JSON");
    } else {
      for (const field of ["schema", "method", "simhash_max_hamming", "minhash_threshold", "keep", "documents_in", "documents_kept", "documents_dropped", "dropped", "clusters", "clusters_truncated", "mapping"]) {
        if (!isDeepStrictEqual(report[field], cliReport?.[field] ?? c[field])) {
          issues.push(`dedup report artifact.${field} mismatch vs CLI report`);
        }
      }
      if (report.input_artifact_id !== r.input_artifact_id) issues.push("dedup report input_artifact_id mismatch");
      if (report.output_artifact_id !== r.artifacts?.deduplicated_corpus?.artifact_id) issues.push("dedup report output_artifact_id mismatch");
    }
  }
  return { issues, notes };
}

function compareExport(mcp, cliExportRun, mcpPartRaw, mcpManifestRaw, options = {}) {
  const issues = [];
  const notes = [];
  const c = cliExportRun.json;
  if (!c) {
    issues.push(`CLI export produced no JSON (exit ${cliExportRun.code})`);
    return { issues, notes };
  }
  if (mcp.sc?.ok !== true) {
    issues.push(`MCP export failed: ${mcp.sc?.error?.code ?? mcp.thrown ?? "unknown"}`);
    return { issues, notes };
  }
  const r = mcp.sc.result.dataset;
  const cd = c.dataset;
  if (r.name !== cd.name) issues.push(`export.name mismatch: mcp=${r.name} cli=${cd.name}`);
  if (r.format !== cd.format) issues.push(`export.format mismatch: mcp=${r.format} cli=${cd.format}`);
  if (r.documents !== cd.documents) issues.push(`export.documents mismatch: mcp=${r.documents} cli=${cd.documents}`);
  if (r.parts.length !== cd.parts.length) issues.push(`export.parts count mismatch: mcp=${r.parts.length} cli=${cd.parts.length}`);
  for (let i = 0; i < Math.min(r.parts.length, cd.parts.length); i += 1) {
    const mp = r.parts[i];
    const cp = cd.parts[i];
    if (mp.part !== cp.part) issues.push(`export.parts[${i}].part mismatch`);
    if (mp.filename !== cp.filename) issues.push(`export.parts[${i}].filename mismatch: mcp=${mp.filename} cli=${cp.filename}`);
    if (mp.documents !== cp.documents) issues.push(`export.parts[${i}].documents mismatch: mcp=${mp.documents} cli=${cp.documents}`);
  }
  const includeProvenance = options.includeProvenance !== false;
  if (mcpPartRaw !== null && cliExportRun.parts[0]?.raw) {
    const cliRaw = cliExportRun.parts[0].raw;
    if (!includeProvenance) {
      if (!mcpPartRaw.equals(cliRaw)) issues.push("export part bytes differ from CLI export (include_provenance=false)");
      if (r.parts[0].sha256 !== cd.parts[0].sha256) issues.push("export part sha256 mismatch (include_provenance=false)");
      if (r.parts[0].size_bytes !== cd.parts[0].size_bytes) issues.push("export part size mismatch (include_provenance=false)");
    } else {
      const format = r.format;
      const mcpBytes = format === "jsonl.gz" ? gunzipSync(mcpPartRaw) : mcpPartRaw;
      const cliBytes = format === "jsonl.gz" ? gunzipSync(cliRaw) : cliRaw;
      const mcpRecords = jsonl(mcpBytes).map(normalizeExportRecord);
      const cliRecords = jsonl(cliBytes).map(normalizeExportRecord);
      if (!isDeepStrictEqual(mcpRecords, cliRecords)) {
        issues.push("export part records differ from CLI export (after normalizing _provenance.exported_at)");
      } else if (!mcpPartRaw.equals(cliRaw)) {
        notes.push("export part bytes differ only in _provenance.exported_at timestamp (gzip size/sha256 vary)");
      }
    }
  }
  const m = r.manifest;
  const cm = cd.manifest;
  for (const field of ["schema", "name", "format", "documents", "fields", "include_provenance", "license_note"]) {
    if (!isDeepStrictEqual(m[field], cm[field])) issues.push(`export.manifest.${field} mismatch: mcp=${JSON.stringify(m[field])} cli=${JSON.stringify(cm[field])}`);
  }
  if (!isDeepStrictEqual(m.source, cm.source)) issues.push(`export.manifest.source mismatch: mcp=${JSON.stringify(m.source)} cli=${JSON.stringify(cm.source)}`);
  if (m.parts.length !== cm.parts.length) issues.push("export.manifest.parts count mismatch");
  for (let i = 0; i < Math.min(m.parts.length, cm.parts.length); i += 1) {
    for (const field of ["part", "filename", "documents"]) {
      if (m.parts[i][field] !== cm.parts[i][field]) issues.push(`export.manifest.parts[${i}].${field} mismatch`);
    }
  }
  if (mcpManifestRaw !== null) {
    const manifestArtifact = parseJson(mcpManifestRaw.toString("utf8"));
    if (!isDeepStrictEqual(manifestArtifact, m)) issues.push("export manifest artifact JSON differs from envelope manifest");
  }
  if (includeProvenance) {
    notes.push("manifest created_at/provenance/bytes/sha256 differ from CLI run (timestamp + MCP provenance)");
  }
  return { issues, notes };
}

function compareJobStatus(mcp, expectedTool, expectedArtifacts = null) {
  const issues = [];
  const notes = [];
  if (mcp.sc?.ok !== true) {
    issues.push(`MCP get_job_status failed: ${mcp.sc?.error?.code ?? mcp.thrown ?? "unknown"}`);
    return { issues, notes };
  }
  const r = mcp.sc.result;
  if (r.tool !== expectedTool) issues.push(`job.tool mismatch: mcp=${r.tool} expected=${expectedTool}`);
  if (r.state !== "succeeded") issues.push(`job.state mismatch: mcp=${r.state} expected=succeeded`);
  if (r.error !== null) issues.push(`job.error expected null, got ${JSON.stringify(r.error)}`);
  if (expectedArtifacts !== null && r.artifacts.length !== expectedArtifacts) {
    issues.push(`job.artifacts count mismatch: mcp=${r.artifacts.length} expected=${expectedArtifacts}`);
  }
  return { issues, notes };
}

async function runTransportSuite(transport, state) {
  const call = makeCaller(transport.call);
  let phase = "primary";
  const record = (tool, fixture, result, ms, notes = "") => {
    state.rows.push({ tool, fixture, transport: transport.name, result, timing_ms: ms, notes, primary: phase === "primary" });
  };
  const addMismatch = (severity, tool, fixture, kind, detail, repro) => {
    state.mismatches.push({ severity, tool, fixture, transport: transport.name, kind, detail, repro });
  };
  const finish = (tool, fixture, callResult, check, extraNotes = "", meta = {}) => {
    const notes = [...(check.notes ?? []), ...(extraNotes ? [extraNotes] : [])].filter(Boolean).join("; ");
    if (check.expectedError) {
      if (check.issues.length === 0) {
        record(tool, fixture, "expected-error", callResult.ms, notes);
      } else {
        record(tool, fixture, "mismatch", callResult.ms, [...check.issues, notes].filter(Boolean).join("; "));
        addMismatch("P2", tool, fixture, "error-mapping", check.issues.join("; "), `${tool} on ${fixture}`);
      }
      return;
    }
    if (check.issues.length > 0) {
      record(tool, fixture, "mismatch", callResult.ms, [...check.issues, notes].filter(Boolean).join("; "));
      addMismatch(meta.severity ?? "P1", tool, fixture, meta.kind ?? "output-mismatch", check.issues.join("; "), meta.repro ?? `${tool} on ${fixture}`);
    } else {
      record(tool, fixture, "pass", callResult.ms, notes);
    }
  };

  const archiveIds = new Map();
  const corpusArtifacts = new Map();
  const extractResults = new Map();
  const jobIds = [];

  for (let index = 0; index < FIXTURES.length; index += 1) {
    const fixture = FIXTURES[index];
    const abs = path.join(REPO_ROOT, fixture.rel);
    const base = await cliBaseline(fixture);
    if (transport.name === "http" && index > 0 && index % 10 === 0) {
      await transport.restart();
    }

    // 1. register_archive
    const register = await call("register_archive", {
      source: transport.registerSource(abs),
      title: fixture.rel,
    });
    let archiveId = null;
    if (register.sc?.ok === true) {
      archiveId = register.sc.result.archive_id;
      archiveIds.set(fixture.rel, archiveId);
      const issues = [];
      const notes = [];
      const expectedFormat = base.inspect.code === 0 ? base.inspect.json.format : fixture.format;
      if (register.sc.result.format !== expectedFormat) issues.push(`register.format mismatch: mcp=${register.sc.result.format} expected=${expectedFormat}`);
      if (register.sc.result.size_bytes !== statSync(abs).size) issues.push("register.size_bytes mismatch");
      if (register.sc.result.sha256 !== sha256(readFileSync(abs))) issues.push("register.sha256 mismatch");
      if (register.sc.result.deduplicated !== false) issues.push("register.deduplicated expected false on first registration");
      if (transport.name === "http") {
        if (register.sc.result.source.kind !== "url") issues.push("register.source.kind expected url over HTTP");
        if (!register.sc.result.source.final_url) issues.push("register.source.final_url missing over HTTP");
        if (register.sc.result.source.fetched_bytes !== statSync(abs).size) issues.push("register.source.fetched_bytes mismatch");
        if (!register.sc.result.source.content_type) issues.push("register.source.content_type missing over HTTP");
      } else if (register.sc.result.source.kind !== "path") {
        issues.push("register.source.kind expected path over stdio");
      }
      if (issues.length > 0) {
        record("register_archive", fixture.rel, "mismatch", register.ms, issues.join("; "));
        addMismatch("P1", "register_archive", fixture.rel, "output-mismatch", issues.join("; "), `register_archive ${fixture.rel}`);
      } else {
        record("register_archive", fixture.rel, "pass", register.ms, notes.join("; "));
      }
    } else {
      record("register_archive", fixture.rel, "error", register.ms, register.sc?.error?.code ?? register.thrown ?? "unknown");
      addMismatch("P1", "register_archive", fixture.rel, "unexpected-error", JSON.stringify(register.sc?.error ?? register.thrown), `register_archive ${fixture.rel}`);
      continue;
    }

    // 2. inspect_archive
    const inspect = await call("inspect_archive", { archive_id: archiveId });
    finish("inspect_archive", fixture.rel, inspect, compareInspect(inspect, base.inspect, fixture));

    // 3. validate_archive strict + compat
    const validateStrict = await call("validate_archive", { archive_id: archiveId, mode: "strict" });
    finish("validate_archive", fixture.rel, validateStrict, compareValidate(validateStrict, base.validateStrict, "strict"), "mode=strict");
    if (validateStrict.sc?.ok && validateStrict.sc.provenance?.job_id) jobIds.push({ job_id: validateStrict.sc.provenance.job_id, tool: "validate_archive", fixture: fixture.rel, artifacts: 0 });
    const validateCompat = await call("validate_archive", { archive_id: archiveId, mode: "compat" });
    finish("validate_archive", fixture.rel, validateCompat, compareValidate(validateCompat, base.validateCompat, "compat"), "mode=compat");

    // 4. search_snapshots
    const search = await call("search_snapshots", { archive_id: archiveId, limit: 500 });
    let snapshots = [];
    if (base.inspect.code === 0) {
      const cliIdx = await cliIndex(fixture, archiveId);
      if (cliIdx.run.code === 0) {
        finish("search_snapshots", fixture.rel, search, compareSearch(search, cliIdx));
        if (search.sc?.ok) snapshots = search.sc.result.items;
      } else if (search.sc?.ok === false) {
        finish("search_snapshots", fixture.rel, search, { issues: [], notes: [`CLI index exit=${cliIdx.run.code}; MCP error ${search.sc.error?.code}`], expectedError: true });
      } else {
        finish("search_snapshots", fixture.rel, search, { issues: [`CLI index failed (exit ${cliIdx.run.code}) but MCP search succeeded`], notes: [] });
      }
    } else if (search.sc?.ok === false) {
      finish("search_snapshots", fixture.rel, search, { issues: [], notes: [`CLI inspect failed; MCP error ${search.sc.error?.code}`], expectedError: true });
    } else {
      finish("search_snapshots", fixture.rel, search, { issues: ["CLI inspect failed but MCP search succeeded"], notes: [] });
    }

    // 5. get_snapshot + compare_snapshots
    if (snapshots.length > 0) {
      const preferred =
        snapshots.find((s) => s.record_type === "response" && s.http_status === 200) ??
        snapshots.find((s) => s.record_type === "response") ??
        snapshots.find((s) => s.record_type === "revisit") ??
        snapshots.find((s) => s.record_type === "resource") ??
        snapshots[0];
      const getById = await call("get_snapshot", { archive_id: archiveId, snapshot_id: preferred.snapshot_id, max_body_bytes: 131072 });
      const cliById = await cliSnapshot(fixture, ["--snapshot-id", preferred.snapshot_id, "--archive-id", archiveId, "--max-body-bytes", "131072"]);
      const byIdCheck = compareSnapshot(getById, cliById, "snapshot_id");
      finish("get_snapshot", fixture.rel, getById, byIdCheck, "selector=snapshot_id", snapshotMeta(byIdCheck.issues, fixture.rel, "snapshot_id"));

      const urlSnapshots = snapshots.filter((s) => (s.record_type === "response" || s.record_type === "revisit") && s.url);
      if (urlSnapshots.length > 0) {
        const target = urlSnapshots[urlSnapshots.length - 1];
        const getByUrl = await call("get_snapshot", { archive_id: archiveId, url: target.url, max_body_bytes: 131072 });
        const cliByUrl = await cliSnapshot(fixture, ["--url", target.url, "--max-body-bytes", "131072"]);
        const check = compareSnapshot(getByUrl, cliByUrl, "url");
        finish("get_snapshot", fixture.rel, getByUrl, check, "selector=url", snapshotMeta(check.issues, fixture.rel, "url"));

        const targetSnapshots = urlSnapshots.filter((s) => s.url === target.url);
        const timestamps = [...new Set(targetSnapshots.map((s) => s.timestamp))];
        for (const ts of timestamps.slice(0, 2)) {
          const getByTs = await call("get_snapshot", { archive_id: archiveId, url: target.url, timestamp: ts, max_body_bytes: 131072 });
          const cliByTs = await cliSnapshot(fixture, ["--url", target.url, "--timestamp", ts, "--max-body-bytes", "131072"]);
          const checkTs = compareSnapshot(getByTs, cliByTs, `url+timestamp=${ts}`);
          finish("get_snapshot", fixture.rel, getByTs, checkTs, `selector=url+timestamp=${ts}`, snapshotMeta(checkTs.issues, fixture.rel, `url+timestamp=${ts}`));
        }
      }

      // compare same snapshot
      const same = await call("compare_snapshots", {
        left: { archive_id: archiveId, snapshot_id: preferred.snapshot_id },
        right: { archive_id: archiveId, snapshot_id: preferred.snapshot_id },
      });
      const sameCli = await cliSnapshot(fixture, ["--snapshot-id", preferred.snapshot_id, "--archive-id", archiveId, "--max-body-bytes", "131072"]);
      const sameCheck = compareCompare(same, sameCli, sameCli);
      finish("compare_snapshots", fixture.rel, same, sameCheck, "same snapshot", compareMeta(sameCheck.issues, fixture.rel));

      // compare two snapshots
      const pair = snapshots.filter((s) => s.record_type === "response" || s.record_type === "revisit");
      if (pair.length >= 2) {
        const left = pair[0];
        const right = pair[1];
        const cmp = await call("compare_snapshots", {
          left: { archive_id: archiveId, snapshot_id: left.snapshot_id },
          right: { archive_id: archiveId, snapshot_id: right.snapshot_id },
        });
        const cliLeft = await cliSnapshot(fixture, ["--snapshot-id", left.snapshot_id, "--archive-id", archiveId, "--max-body-bytes", "131072"]);
        const cliRight = await cliSnapshot(fixture, ["--snapshot-id", right.snapshot_id, "--archive-id", archiveId, "--max-body-bytes", "131072"]);
        const pairCheck = compareCompare(cmp, cliLeft, cliRight);
        finish("compare_snapshots", fixture.rel, cmp, pairCheck, "pair", compareMeta(pairCheck.issues, fixture.rel));
      }
    } else {
      record("get_snapshot", fixture.rel, "skipped", 0, "no snapshots (search failed or empty index)");
      record("compare_snapshots", fixture.rel, "skipped", 0, "no snapshots (search failed or empty index)");
    }

    // 6. extract_content
    const extract = await call("extract_content", {
      archive_id: archiveId,
      dedup: "none",
      min_chars: 80,
      max_chars: 500000,
      max_documents: 1000,
      max_body_bytes: 2097152,
      preview_documents: 10,
      artifact_format: "jsonl",
    });
    if (base.extract.code === 0) {
      let artifactRaw = null;
      if (extract.sc?.ok === true && extract.sc.result.artifact) {
        const art = extract.sc.result.artifact;
        artifactRaw = readArtifact(transport, art.artifact_id, "corpus.jsonl").raw;
        corpusArtifacts.set(fixture.rel, { artifact_id: art.artifact_id, archive_id: archiveId, archive_sha256: extract.sc.provenance?.archive_sha256, result: extract.sc.result });
        extractResults.set(fixture.rel, extract.sc.result);
      }
      finish("extract_content", fixture.rel, extract, compareExtract(extract, base.extract, base.corpusBytes, artifactRaw, { previewDocuments: 10, artifactFormat: "jsonl" }));
      if (extract.sc?.ok && extract.sc.provenance?.job_id) {
        jobIds.push({ job_id: extract.sc.provenance.job_id, tool: "extract_content", fixture: fixture.rel, artifacts: 1 });
      }
    } else if (extract.sc?.ok === false) {
      finish("extract_content", fixture.rel, extract, compareExtract(extract, base.extract, null, null, {}));
    } else {
      finish("extract_content", fixture.rel, extract, { issues: [`CLI extract failed (exit ${base.extract.code}) but MCP succeeded`], notes: [] });
    }

    // 7. analyze_corpus_quality
    const corpus = corpusArtifacts.get(fixture.rel);
    if (corpus) {
      const quality = await call("analyze_corpus_quality", { corpus_artifact_id: corpus.artifact_id, preview_examples: 5, store_report: true });
      const cliQ = base.quality ?? (await cliQuality(base.corpusPath, 5, 100000));
      const check = compareQuality(quality, cliQ, { previewExamples: 5 });
      if (quality.sc?.ok && quality.sc.result.artifact) {
        const reportRaw = readArtifact(transport, quality.sc.result.artifact.artifact_id, "report.json").raw;
        const report = parseJson(reportRaw?.toString("utf8") ?? "");
        if (!report) {
          check.issues.push("quality report artifact is not valid JSON");
        } else {
          const expected = { ...quality.sc.result, artifact: null };
          if (!isDeepStrictEqual(report, expected)) check.issues.push("quality report artifact JSON differs from envelope result (with artifact=null)");
        }
      }
      finish("analyze_corpus_quality", fixture.rel, quality, check, "source=artifact");
      if (quality.sc?.ok && quality.sc.provenance?.job_id) {
        jobIds.push({ job_id: quality.sc.provenance.job_id, tool: "analyze_corpus_quality", fixture: fixture.rel, artifacts: quality.sc.result.artifact ? 1 : 0 });
      }

      // 8. deduplicate_corpus
      const dedup = await call("deduplicate_corpus", { corpus_artifact_id: corpus.artifact_id, method: "hybrid", keep: "first", preview_clusters: 20 });
      const cliD = base.dedup ?? (await cliDedup(base.corpusPath, "default", {}));
      let mcpDedupCorpus = null;
      let mcpDedupReport = null;
      if (dedup.sc?.ok) {
        mcpDedupCorpus = readArtifact(transport, dedup.sc.result.artifacts.deduplicated_corpus.artifact_id, "corpus.jsonl").raw;
        mcpDedupReport = readArtifact(transport, dedup.sc.result.artifacts.dedup_report.artifact_id, "report.json").raw;
      }
      finish("deduplicate_corpus", fixture.rel, dedup, compareDedup(dedup, cliD, base.dedupReport, base.dedupCorpusBytes, mcpDedupCorpus, mcpDedupReport, { previewClusters: 20 }), "method=hybrid");
      if (dedup.sc?.ok && dedup.sc.provenance?.job_id) {
        jobIds.push({ job_id: dedup.sc.provenance.job_id, tool: "deduplicate_corpus", fixture: fixture.rel, artifacts: 2 });
      }

      // 9. export_dataset
      const exportName = `smoke-${slug(fixture.rel)}`.slice(0, 64);
      const exp = await call("export_dataset", { corpus_artifact_id: corpus.artifact_id, format: "jsonl.gz", include_provenance: true, name: exportName });
      const cliE = await cliExport(base.corpusPath, `export-${slug(fixture.rel)}`, {
        format: "jsonl.gz",
        includeProvenance: true,
        name: exportName,
        archiveId: archiveId,
        archiveSha256: corpus.archive_sha256,
        corpusArtifactId: corpus.artifact_id,
      });
      let mcpPartRaw = null;
      let mcpManifestRaw = null;
      if (exp.sc?.ok) {
        mcpPartRaw = readArtifact(transport, exp.sc.result.dataset.parts[0].artifact_id, exp.sc.result.dataset.parts[0].filename).raw;
        mcpManifestRaw = readArtifact(transport, exp.sc.result.dataset.manifest_artifact_id, "manifest.json").raw;
      }
      finish("export_dataset", fixture.rel, exp, compareExport(exp, cliE, mcpPartRaw, mcpManifestRaw, { includeProvenance: true }), "format=jsonl.gz");
      if (exp.sc?.ok && exp.sc.provenance?.job_id) {
        jobIds.push({ job_id: exp.sc.provenance.job_id, tool: "export_dataset", fixture: fixture.rel, artifacts: 2 });
      }
    } else {
      record("analyze_corpus_quality", fixture.rel, "skipped", 0, "no corpus artifact (extract failed)");
      record("deduplicate_corpus", fixture.rel, "skipped", 0, "no corpus artifact (extract failed)");
      record("export_dataset", fixture.rel, "skipped", 0, "no corpus artifact (extract failed)");
    }
  }

  // get_job_status for every job-capable call
  for (const job of jobIds) {
    const status = await call("get_job_status", { job_id: job.job_id, include_result: false });
    finish("get_job_status", job.fixture, status, compareJobStatus(status, job.tool, job.artifacts), `job for ${job.tool}`);
  }

  // ---- Variant cases (real fixtures) ----
  phase = "variants";
  const tm = archiveIds.get("docs/sample-timemachine.wacz");
  const ia = archiveIds.get("fixtures/interop/internetarchive/ia-blackbook-excerpt.warc.gz");
  const rw = archiveIds.get("fixtures/interop/replayweb/example.wacz");
  const cliWarc = archiveIds.get("docs/sample-cli.warc");
  const cliGz = archiveIds.get("docs/sample-cli.warc.gz");
  const chunked = archiveIds.get("fixtures/interop/warcio/example-iana.org-chunked.warc");
  const postTest = archiveIds.get("fixtures/interop/warcio/post-test.warc.gz");
  const warcioExample = archiveIds.get("fixtures/interop/warcio/example.warc");
  const tmCorpus = corpusArtifacts.get("docs/sample-timemachine.wacz");
  const postCorpus = corpusArtifacts.get("fixtures/interop/warcio/post-test.warc.gz");
  const tmBase = await cliBaseline(FIXTURES.find((f) => f.rel === "docs/sample-timemachine.wacz"));
  const iaBase = await cliBaseline(FIXTURES.find((f) => f.rel === "fixtures/interop/internetarchive/ia-blackbook-excerpt.warc.gz"));
  const rwBase = await cliBaseline(FIXTURES.find((f) => f.rel === "fixtures/interop/replayweb/example.wacz"));
  const postBase = await cliBaseline(FIXTURES.find((f) => f.rel === "fixtures/interop/warcio/post-test.warc.gz"));

  // register idempotency (repeat same source)
  {
    const fixture = FIXTURES[0];
    const repeat = await call("register_archive", { source: transport.registerSource(path.join(REPO_ROOT, fixture.rel)), title: fixture.rel });
    const issues = [];
    if (repeat.sc?.ok !== true) issues.push(`repeat register failed: ${repeat.sc?.error?.code ?? repeat.thrown}`);
    else {
      if (repeat.sc.result.archive_id !== archiveIds.get(fixture.rel)) issues.push("repeat register returned a different archive_id");
      if (repeat.sc.result.deduplicated !== true) issues.push("repeat register deduplicated expected true");
    }
    if (issues.length > 0) {
      record("register_archive", fixture.rel, "mismatch", repeat.ms, issues.join("; "));
      addMismatch("P2", "register_archive", fixture.rel, "idempotency", issues.join("; "), `register_archive ${fixture.rel} twice`);
    } else {
      record("register_archive", fixture.rel, "pass", repeat.ms, "repeat register deduplicated=true");
    }
  }

  // extract variants
  if (ia) {
    const fixture = "fixtures/interop/internetarchive/ia-blackbook-excerpt.warc.gz";
    const cliVar = await cliExtractVariant(FIXTURES.find((f) => f.rel === fixture), "jsonl_gz", { artifactFormat: "jsonl.gz" });
    const ext = await call("extract_content", { archive_id: ia, preview_documents: 5, artifact_format: "jsonl.gz" });
    const raw = ext.sc?.ok ? readArtifact(transport, ext.sc.result.artifact.artifact_id, "corpus.jsonl.gz").raw : null;
    finish("extract_content", fixture, ext, compareExtract(ext, cliVar.run, cliVar.bytes, raw, { previewDocuments: 5, artifactFormat: "jsonl.gz" }), "artifact_format=jsonl.gz");
  }
  if (tm) {
    const fixture = "docs/sample-timemachine.wacz";
    const ext0 = await call("extract_content", { archive_id: tm, preview_documents: 0 });
    const cli0 = await cliExtractVariant(FIXTURES.find((f) => f.rel === fixture), "preview0", {});
    const raw0 = ext0.sc?.ok ? readArtifact(transport, ext0.sc.result.artifact.artifact_id, "corpus.jsonl").raw : null;
    finish("extract_content", fixture, ext0, compareExtract(ext0, cli0.run, cli0.bytes, raw0, { previewDocuments: 0 }), "preview_documents=0");

    const variants = [
      { key: "lang_zh", args: { allowed_languages: ["zh"] }, cli: { allowedLanguages: ["zh"] }, note: "allowed_languages=zh" },
      { key: "min_chars_490", args: { min_chars: 490 }, cli: { minChars: 490 }, note: "min_chars=490" },
      { key: "max_docs_1", args: { max_documents: 1 }, cli: { maxDocs: 1 }, note: "max_documents=1" },
      { key: "url_prefix_zh", args: { filter: { url_prefix: "https://moonbit-archive.org/zh/" } }, cli: { urlPrefix: "https://moonbit-archive.org/zh/" }, note: "filter.url_prefix=zh" },
      { key: "from_to_dec", args: { filter: { from: "20261201", to: "20261231" } }, cli: { from: "20261201", to: "20261231" }, note: "filter.from/to=202612" },
    ];
    for (const v of variants) {
      const cliVar = await cliExtractVariant(FIXTURES.find((f) => f.rel === fixture), v.key, v.cli);
      const ext = await call("extract_content", { archive_id: tm, preview_documents: 5, ...v.args });
      const raw = ext.sc?.ok ? readArtifact(transport, ext.sc.result.artifact.artifact_id, "corpus.jsonl").raw : null;
      finish("extract_content", fixture, ext, compareExtract(ext, cliVar.run, cliVar.bytes, raw, { previewDocuments: 5 }), v.note);
    }
  }
  if (rw) {
    const fixture = "fixtures/interop/replayweb/example.wacz";
    const cliVar = await cliExtractVariant(FIXTURES.find((f) => f.rel === fixture), "mime_html", { mime: "text/html" });
    const ext = await call("extract_content", { archive_id: rw, filter: { mime: "text/html" }, preview_documents: 5 });
    const raw = ext.sc?.ok ? readArtifact(transport, ext.sc.result.artifact.artifact_id, "corpus.jsonl").raw : null;
    finish("extract_content", fixture, ext, compareExtract(ext, cliVar.run, cliVar.bytes, raw, { previewDocuments: 5 }), "filter.mime=text/html");
  }
  if (chunked) {
    const fixture = "fixtures/interop/warcio/example-iana.org-chunked.warc";
    const ext = await call("extract_content", { archive_id: chunked, require_valid: true });
    const ok = ext.sc?.ok === false && ext.sc.error?.code === "E_VALIDATION_FAILED";
    if (ok) {
      record("extract_content", fixture, "expected-error", ext.ms, "require_valid=true -> E_VALIDATION_FAILED");
    } else {
      record("extract_content", fixture, "mismatch", ext.ms, `require_valid=true expected E_VALIDATION_FAILED, got ${ext.sc?.error?.code ?? "success"}`);
      addMismatch("P2", "extract_content", fixture, "validation-gate", "require_valid=true did not return E_VALIDATION_FAILED", "extract_content require_valid=true on chunked fixture");
    }
  }

  // quality variants
  if (tm && tmCorpus) {
    const fixture = "docs/sample-timemachine.wacz";
    const cliVar = await cliExtractVariant(FIXTURES.find((f) => f.rel === fixture), "quality_archive", {});
    const cliQ = await cliQuality(cliVar.outPath, 2, 100000);
    const q = await call("analyze_corpus_quality", { archive_id: tm, preview_examples: 2, store_report: false });
    finish("analyze_corpus_quality", fixture, q, compareQuality(q, cliQ, { previewExamples: 2, archiveSource: true, cliExtract: cliVar.run.json }), "source=archive");
    const bad = await call("analyze_corpus_quality", { corpus_artifact_id: tmCorpus.artifact_id, filter: { mime: "text/html" } });
    const badOk = bad.sc?.ok === false && bad.sc.error?.code === "E_INVALID_ARGUMENT";
    if (badOk) record("analyze_corpus_quality", fixture, "expected-error", bad.ms, "filter with artifact source -> E_INVALID_ARGUMENT");
    else {
      record("analyze_corpus_quality", fixture, "mismatch", bad.ms, "filter with artifact source expected E_INVALID_ARGUMENT");
      addMismatch("P2", "analyze_corpus_quality", fixture, "argument-validation", "filter with artifact source not rejected", "analyze_corpus_quality corpus_artifact_id + filter");
    }
  }

  // dedup variants
  if (tm && tmCorpus) {
    const fixture = "docs/sample-timemachine.wacz";
    const variants = [
      { method: "exact", keep: "first", note: "method=exact" },
      { method: "simhash", keep: "longest", note: "method=simhash keep=longest" },
      { method: "minhash", keep: "highest_quality", note: "method=minhash keep=highest_quality" },
      { method: "hybrid", keep: "longest", note: "method=hybrid keep=longest" },
    ];
    for (const v of variants) {
      const cliD = await cliDedup(tmBase.corpusPath, `dedup-${v.method}-${v.keep}`, { method: v.method, keep: v.keep, previewClusters: 20 });
      const d = await call("deduplicate_corpus", { corpus_artifact_id: tmCorpus.artifact_id, method: v.method, keep: v.keep, preview_clusters: 20 });
      let mcpCorpus = null;
      let mcpReport = null;
      if (d.sc?.ok) {
        mcpCorpus = readArtifact(transport, d.sc.result.artifacts.deduplicated_corpus.artifact_id, "corpus.jsonl").raw;
        mcpReport = readArtifact(transport, d.sc.result.artifacts.dedup_report.artifact_id, "report.json").raw;
      }
      finish("deduplicate_corpus", fixture, d, compareDedup(d, cliD.run, cliD.report, cliD.corpusBytes, mcpCorpus, mcpReport, { previewClusters: 20 }), v.note);
    }
  }

  // export variants
  if (tm && tmCorpus) {
    const fixture = "docs/sample-timemachine.wacz";
    const jsonlName = "smoke-jsonl";
    const cliJsonl = await cliExport(tmBase.corpusPath, "export-jsonl", {
      format: "jsonl", fields: ["url", "title", "text"], includeProvenance: false, name: jsonlName,
      archiveId: tm, archiveSha256: tmCorpus.archive_sha256, corpusArtifactId: tmCorpus.artifact_id,
    });
    const expJsonl = await call("export_dataset", { corpus_artifact_id: tmCorpus.artifact_id, format: "jsonl", fields: ["url", "title", "text"], include_provenance: false, name: jsonlName });
    let partRaw = null;
    let manifestRaw = null;
    if (expJsonl.sc?.ok) {
      partRaw = readArtifact(transport, expJsonl.sc.result.dataset.parts[0].artifact_id, expJsonl.sc.result.dataset.parts[0].filename).raw;
      manifestRaw = readArtifact(transport, expJsonl.sc.result.dataset.manifest_artifact_id, "manifest.json").raw;
    }
    finish("export_dataset", fixture, expJsonl, compareExport(expJsonl, cliJsonl, partRaw, manifestRaw, { includeProvenance: false }), "format=jsonl fields=url,title,text no-provenance");

    const splitName = "smoke-split";
    const cliSplit = await cliExport(tmBase.corpusPath, "export-split", {
      format: "jsonl.gz", includeProvenance: true, splitBytes: 1048576, name: splitName,
      archiveId: tm, archiveSha256: tmCorpus.archive_sha256, corpusArtifactId: tmCorpus.artifact_id,
    });
    const expSplit = await call("export_dataset", { corpus_artifact_id: tmCorpus.artifact_id, format: "jsonl.gz", include_provenance: true, split_bytes: 1048576, name: splitName });
    let splitPartRaw = null;
    let splitManifestRaw = null;
    if (expSplit.sc?.ok) {
      splitPartRaw = readArtifact(transport, expSplit.sc.result.dataset.parts[0].artifact_id, expSplit.sc.result.dataset.parts[0].filename).raw;
      splitManifestRaw = readArtifact(transport, expSplit.sc.result.dataset.manifest_artifact_id, "manifest.json").raw;
    }
    finish("export_dataset", fixture, expSplit, compareExport(expSplit, cliSplit, splitPartRaw, splitManifestRaw, { includeProvenance: true }), "split_bytes=1048576");

    const max1 = await call("export_dataset", { corpus_artifact_id: tmCorpus.artifact_id, format: "jsonl.gz", max_documents: 1, name: "smoke-max1" });
    if (max1.sc?.ok === false && max1.sc.error?.code === "E_LIMIT_EXCEEDED") {
      record("export_dataset", fixture, "expected-error", max1.ms, `max_documents=1 -> E_LIMIT_EXCEEDED (details.limit=${max1.sc.error.details?.limit})`);
    } else {
      record("export_dataset", fixture, "mismatch", max1.ms, `max_documents=1 expected E_LIMIT_EXCEEDED, got ${max1.sc?.error?.code ?? "success"}`);
      addMismatch("P2", "export_dataset", fixture, "limit", "max_documents=1 did not return E_LIMIT_EXCEEDED", "export_dataset max_documents=1 on 3-doc corpus");
    }

    const invalidField = await call("export_dataset", { corpus_artifact_id: tmCorpus.artifact_id, fields: ["url", "bogus"] });
    if (invalidField.isError && invalidField.sc === null) {
      record("export_dataset", fixture, "schema-error", invalidField.ms, `schema validation rejected unknown field without error envelope/provenance (known D1): ${String(invalidField.contentText ?? "").slice(0, 120)}`);
      addMismatch("P1", "export_dataset", fixture, "schema-error-envelope", "unknown field rejected by SDK schema validation with no structuredContent/provenance (known D1)", `export_dataset fields:["url","bogus"]`);
    } else if (invalidField.sc?.ok === false && invalidField.sc.error?.code === "E_INVALID_ARGUMENT") {
      record("export_dataset", fixture, "expected-error", invalidField.ms, "unknown field -> E_INVALID_ARGUMENT");
    } else {
      record("export_dataset", fixture, "mismatch", invalidField.ms, "unknown field expected E_INVALID_ARGUMENT or schema error");
    }
  }
  if (postTest && postCorpus) {
    const fixture = "fixtures/interop/warcio/post-test.warc.gz";
    const cliEmpty = await cliExport(postBase.corpusPath, "export-empty", {
      format: "jsonl.gz", includeProvenance: true, name: "smoke-empty",
      archiveId: postTest, archiveSha256: postCorpus.archive_sha256, corpusArtifactId: postCorpus.artifact_id,
    });
    const expEmpty = await call("export_dataset", { corpus_artifact_id: postCorpus.artifact_id, format: "jsonl.gz", include_provenance: true, name: "smoke-empty" });
    let partRaw = null;
    let manifestRaw = null;
    if (expEmpty.sc?.ok) {
      partRaw = readArtifact(transport, expEmpty.sc.result.dataset.parts[0].artifact_id, expEmpty.sc.result.dataset.parts[0].filename).raw;
      manifestRaw = readArtifact(transport, expEmpty.sc.result.dataset.manifest_artifact_id, "manifest.json").raw;
    }
    finish("export_dataset", fixture, expEmpty, compareExport(expEmpty, cliEmpty, partRaw, manifestRaw, { includeProvenance: true }), "empty corpus");
  }

  // compare variants
  if (rw) {
    const fixture = "fixtures/interop/replayweb/example.wacz";
    const search = await call("search_snapshots", { archive_id: rw, mime: "image/png" });
    const pngs = search.sc?.ok ? search.sc.result.items : [];
    if (pngs.length >= 2) {
      const auto = await call("compare_snapshots", { left: { archive_id: rw, snapshot_id: pngs[0].snapshot_id }, right: { archive_id: rw, snapshot_id: pngs[1].snapshot_id } });
      const okAuto = auto.sc?.ok === true && auto.sc.result.body.mode === "metadata" && auto.sc.result.body.diff === null;
      if (okAuto) record("compare_snapshots", fixture, "pass", auto.ms, "binary auto -> metadata mode");
      else {
        record("compare_snapshots", fixture, "mismatch", auto.ms, `binary auto expected metadata mode, got ${JSON.stringify(auto.sc?.result?.body)}`);
        addMismatch("P2", "compare_snapshots", fixture, "binary-mode", "binary auto compare did not fall back to metadata mode", "compare two PNG snapshots in replayweb/example.wacz");
      }
      const text = await call("compare_snapshots", { left: { archive_id: rw, snapshot_id: pngs[0].snapshot_id }, right: { archive_id: rw, snapshot_id: pngs[1].snapshot_id }, mode: "text" });
      if (text.sc?.ok === false && text.sc.error?.code === "E_INVALID_ARGUMENT") record("compare_snapshots", fixture, "expected-error", text.ms, "binary mode=text -> E_INVALID_ARGUMENT");
      else {
        record("compare_snapshots", fixture, "mismatch", text.ms, "binary mode=text expected E_INVALID_ARGUMENT");
        addMismatch("P2", "compare_snapshots", fixture, "binary-mode", "binary mode=text not rejected", "compare PNGs with mode=text");
      }
    }
  }
  if (cliWarc && cliGz) {
    const fixture = "docs/sample-cli.warc";
    const cmp = await call("compare_snapshots", {
      left: { archive_id: cliWarc, url: "https://example.org/moonbit/warc.html" },
      right: { archive_id: cliGz, url: "https://example.org/moonbit/warc.html" },
    });
    const cliL = await cliSnapshot(FIXTURES[0], ["--url", "https://example.org/moonbit/warc.html", "--max-body-bytes", "131072"]);
    const cliR = await cliSnapshot(FIXTURES[1], ["--url", "https://example.org/moonbit/warc.html", "--max-body-bytes", "131072"]);
    finish("compare_snapshots", fixture, cmp, compareCompare(cmp, cliL, cliR), "cross-archive sample-cli.warc vs .gz", { severity: "P1", kind: "url-selector-record-mismatch", repro: "compare_snapshots with url selectors across sample-cli.warc and sample-cli.warc.gz" });
  }
  if (cliWarc && warcioExample) {
    const fixture = "docs/sample-cli.warc";
    const cmp = await call("compare_snapshots", {
      left: { archive_id: cliWarc, url: "https://example.org/moonbit/warc.html" },
      right: { archive_id: warcioExample, url: "http://example.com/" },
    });
    const cliL = await cliSnapshot(FIXTURES[0], ["--url", "https://example.org/moonbit/warc.html", "--max-body-bytes", "131072"]);
    const cliR = await cliSnapshot(FIXTURES[3], ["--url", "http://example.com/", "--max-body-bytes", "131072"]);
    finish("compare_snapshots", fixture, cmp, compareCompare(cmp, cliL, cliR), "cross-archive different content", { severity: "P1", kind: "url-selector-record-mismatch", repro: "compare_snapshots with url selectors across sample-cli.warc and warcio/example.warc" });
  }

  // get_snapshot variants
  if (cliGz) {
    const fixture = "docs/sample-cli.warc.gz";
    const search = await call("search_snapshots", { archive_id: cliGz, record_type: "response", status: 200 });
    const snap = search.sc?.result?.items?.[0];
    if (snap) {
      const trunc = await call("get_snapshot", { archive_id: cliGz, snapshot_id: snap.snapshot_id, max_body_bytes: 256 });
      const cliTrunc = await cliSnapshot(FIXTURES[1], ["--snapshot-id", snap.snapshot_id, "--archive-id", cliGz, "--max-body-bytes", "256"]);
      finish("get_snapshot", fixture, trunc, compareSnapshot(trunc, cliTrunc, "max_body_bytes=256"), "max_body_bytes=256");
      const noBody = await call("get_snapshot", { archive_id: cliGz, snapshot_id: snap.snapshot_id, include_body: false });
      const cliNoBody = await cliSnapshot(FIXTURES[1], ["--snapshot-id", snap.snapshot_id, "--archive-id", cliGz, "--no-body"]);
      finish("get_snapshot", fixture, noBody, compareSnapshot(noBody, cliNoBody, "include_body=false"), "include_body=false");
    }
  }
  if (tm) {
    const fixture = "docs/sample-timemachine.wacz";
    const search = await call("search_snapshots", { archive_id: tm, record_type: "response" });
    const snap = search.sc?.result?.items?.[0];
    if (snap) {
      const b64 = await call("get_snapshot", { archive_id: tm, snapshot_id: snap.snapshot_id, max_body_bytes: 64, body_encoding: "base64" });
      const cliB64 = await cliSnapshot(FIXTURES[2], ["--snapshot-id", snap.snapshot_id, "--archive-id", tm, "--max-body-bytes", "64", "--body-encoding", "base64"]);
      finish("get_snapshot", fixture, b64, compareSnapshot(b64, cliB64, "body_encoding=base64"), "body_encoding=base64");
    }
  }
  if (warcioExample) {
    const fixture = "fixtures/interop/warcio/example.warc";
    const search = await call("search_snapshots", { archive_id: warcioExample, record_type: "revisit" });
    const snap = search.sc?.result?.items?.[0];
    if (snap) {
      const rev = await call("get_snapshot", { archive_id: warcioExample, snapshot_id: snap.snapshot_id, max_body_bytes: 131072 });
      const cliRev = await cliSnapshot(FIXTURES[3], ["--snapshot-id", snap.snapshot_id, "--archive-id", warcioExample, "--max-body-bytes", "131072"]);
      finish("get_snapshot", fixture, rev, compareSnapshot(rev, cliRev, "revisit"), "revisit resolution");
    }
  }

  if (rw) {
    const fixture = "fixtures/interop/replayweb/example.wacz";
    const search = await call("search_snapshots", { archive_id: rw, url: "https://webrecorder.net/assets/wr-logo.svg", record_type: "response" });
    const snap = search.sc?.result?.items?.[0];
    if (snap) {
      const svg = await call("get_snapshot", { archive_id: rw, snapshot_id: snap.snapshot_id, max_body_bytes: 131072 });
      const cliSvg = await cliSnapshot(FIXTURES.find((f) => f.rel === fixture), ["--snapshot-id", snap.snapshot_id, "--archive-id", rw, "--max-body-bytes", "131072"]);
      const check = compareSnapshot(svg, cliSvg, "svg-auto");
      finish("get_snapshot", fixture, svg, check, "body_encoding=auto svg", snapshotMeta(check.issues, fixture, "snapshot_id"));
    }
  }

  // search variants on replayweb/example.wacz
  if (rw) {
    const fixture = "fixtures/interop/replayweb/example.wacz";
    const cliIdx = await cliIndex(FIXTURES.find((f) => f.rel === fixture), rw);
    const all = cliIdx.records.map((r) => ({ ...r, timestamp: pad17(r.timestamp) }));
    let cursor = null;
    const paged = [];
    let pages = 0;
    let paginationOk = true;
    const paginationStart = performance.now();
    for (let i = 0; i < 20; i += 1) {
      const page = await call("search_snapshots", { archive_id: rw, limit: 5, ...(cursor ? { cursor } : {}) });
      if (page.sc?.ok !== true) {
        paginationOk = false;
        break;
      }
      pages += 1;
      paged.push(...page.sc.result.items);
      if (!page.sc.result.has_more) break;
      cursor = page.sc.result.next_cursor;
    }
    const paginationMs = round(performance.now() - paginationStart);
    const unique = new Set(paged.map((x) => x.snapshot_id)).size;
    if (paginationOk && paged.length === all.length && unique === all.length && pages === Math.ceil(all.length / 5)) {
      record("search_snapshots", fixture, "pass", paginationMs, `pagination limit=5: ${pages} pages, ${paged.length} unique items`);
    } else {
      record("search_snapshots", fixture, "mismatch", paginationMs, `pagination mismatch: pages=${pages} items=${paged.length} unique=${unique} cli=${all.length}`);
      addMismatch("P1", "search_snapshots", fixture, "pagination", `pagination returned ${paged.length}/${unique} vs CLI ${all.length}`, "search_snapshots limit=5 cursor loop on replayweb/example.wacz");
    }
    const filters = [
      { args: { mime: "text/html" }, pred: (r) => r.mime === "text/html", note: "mime=text/html" },
      { args: { record_type: "response" }, pred: (r) => r.record_type === "response", note: "record_type=response" },
      { args: { url_prefix: "https://webrecorder.net/" }, pred: (r) => r.url.startsWith("https://webrecorder.net/"), note: "url_prefix" },
      { args: { surt_prefix: "net,webrecorder)/assets/" }, pred: (r) => r.surt.startsWith("net,webrecorder)/assets/"), note: "surt_prefix" },
      { args: { text: "favicon" }, pred: (r) => r.url.toLowerCase().includes("favicon"), note: "text=favicon" },
      { args: { status: 200 }, pred: (r) => r.status === 200, note: "status=200" },
      { args: { sort: "time_desc" }, pred: () => true, note: "sort=time_desc" },
      { args: { sort: "time_asc" }, pred: () => true, note: "sort=time_asc" },
    ];
    for (const f of filters) {
      const res = await call("search_snapshots", { archive_id: rw, limit: 500, ...f.args });
      const expected = all.filter(f.pred);
      const issues = [];
      if (res.sc?.ok !== true) issues.push(`search failed: ${res.sc?.error?.code ?? res.thrown}`);
      else {
        const got = res.sc.result.items;
        if (got.length !== expected.length) issues.push(`count mismatch: mcp=${got.length} expected=${expected.length}`);
        const expectedIds = new Set(expected.map((r) => r.snapshot_id));
        for (const item of got) if (!expectedIds.has(item.snapshot_id)) issues.push(`unexpected snapshot ${item.snapshot_id}`);
        if (f.args.sort === "time_asc") {
          for (let i = 1; i < got.length; i += 1) if (got[i - 1].timestamp > got[i].timestamp) issues.push("time_asc order violated");
        }
        if (f.args.sort === "time_desc") {
          for (let i = 1; i < got.length; i += 1) if (got[i - 1].timestamp < got[i].timestamp) issues.push("time_desc order violated");
        }
      }
      if (issues.length > 0) {
        record("search_snapshots", fixture, "mismatch", res.ms, `${f.note}: ${issues.join("; ")}`);
        addMismatch("P1", "search_snapshots", fixture, "filter", `${f.note}: ${issues.join("; ")}`, `search_snapshots ${JSON.stringify(f.args)} on ${fixture}`);
      } else {
        record("search_snapshots", fixture, "pass", res.ms, f.note);
      }
    }
    const p1 = await call("search_snapshots", { archive_id: rw, limit: 2 });
    if (p1.sc?.ok && p1.sc.result.next_cursor) {
      const mismatch = await call("search_snapshots", { archive_id: rw, limit: 2, cursor: p1.sc.result.next_cursor, mime: "text/html" });
      if (mismatch.sc?.ok === false && mismatch.sc.error?.code === "E_INVALID_ARGUMENT") {
        record("search_snapshots", fixture, "expected-error", mismatch.ms, "cursor reused with different filter -> E_INVALID_ARGUMENT");
      } else {
        record("search_snapshots", fixture, "mismatch", mismatch.ms, "cursor reuse with different filter expected E_INVALID_ARGUMENT");
        addMismatch("P2", "search_snapshots", fixture, "cursor-binding", "cursor reuse with different filter not rejected", "search_snapshots cursor + changed mime");
      }
    }
  }

  // async job + get_job_status + cancel_job
  if (tm) {
    const fixture = "docs/sample-timemachine.wacz";
    const asyncRes = await call("extract_content", { archive_id: tm, async: true, idempotency_key: `smoke-async-${transport.name}-0001` });
    if (asyncRes.sc?.ok === true && asyncRes.sc.status === "accepted" && asyncRes.sc.job?.job_id) {
      record("extract_content", fixture, "pass", asyncRes.ms, "async accepted");
      const jobId = asyncRes.sc.job.job_id;
      let poll = null;
      for (let i = 0; i < 20; i += 1) {
        poll = await call("get_job_status", { job_id: jobId, wait_seconds: 1, include_result: true });
        if (poll.sc?.ok !== true || ["succeeded", "failed", "cancelled"].includes(poll.sc.result.state)) break;
      }
      const syncExtract = extractResults.get(fixture);
      const issues = [];
      if (poll.sc?.ok !== true) issues.push(`poll failed: ${poll.sc?.error?.code ?? poll.thrown}`);
      else {
        if (poll.sc.result.state !== "succeeded") issues.push(`state=${poll.sc.result.state}`);
        if (poll.sc.result.tool !== "extract_content") issues.push(`tool=${poll.sc.result.tool}`);
        if (syncExtract && poll.sc.result.result) {
          const a = poll.sc.result.result;
          const b = syncExtract;
          if (!isDeepStrictEqual(a.summary, b.summary)) issues.push("async result summary differs from sync result");
          if (!isDeepStrictEqual(a.documents_preview, b.documents_preview)) issues.push("async result preview differs from sync result");
        }
      }
      if (issues.length > 0) {
        record("get_job_status", fixture, "mismatch", poll.ms, `async poll: ${issues.join("; ")}`);
        addMismatch("P1", "get_job_status", fixture, "async-result", issues.join("; "), "extract_content async:true then get_job_status wait_seconds=1");
      } else {
        record("get_job_status", fixture, "pass", poll.ms, "async poll succeeded; result matches sync extract");
      }
    } else {
      record("extract_content", fixture, "mismatch", asyncRes.ms, `async expected accepted, got ${asyncRes.sc?.status ?? asyncRes.sc?.error?.code ?? asyncRes.thrown}`);
      addMismatch("P1", "extract_content", fixture, "async", "async:true did not return accepted envelope", "extract_content async:true");
    }
  }
  if (rw) {
    const fixture = "fixtures/interop/replayweb/example.wacz";
    const asyncRes = await call("extract_content", { archive_id: rw, async: true, idempotency_key: `smoke-cancel-${transport.name}-0001` });
    if (asyncRes.sc?.ok === true && asyncRes.sc.job?.job_id) {
      const jobId = asyncRes.sc.job.job_id;
      const cancel = await call("cancel_job", { job_id: jobId, reason: "real-world smoke cancel", grace_seconds: 5 });
      if (cancel.sc?.ok === true && ["cancelled", "cancelling"].includes(cancel.sc.result.state)) {
        record("cancel_job", fixture, "pass", cancel.ms, `cancel state=${cancel.sc.result.state} already_terminal=${cancel.sc.result.already_terminal}`);
        const cancel2 = await call("cancel_job", { job_id: jobId, reason: "idempotent cancel", grace_seconds: 5 });
        if (cancel2.sc?.ok === true && cancel2.sc.result.state === "cancelled" && cancel2.sc.result.already_terminal === true) {
          record("cancel_job", fixture, "pass", cancel2.ms, "idempotent second cancel already_terminal=true");
        } else {
          record("cancel_job", fixture, "mismatch", cancel2.ms, `second cancel expected cancelled/already_terminal=true, got ${JSON.stringify(cancel2.sc?.result ?? cancel2.sc?.error)}`);
          addMismatch("P2", "cancel_job", fixture, "idempotency", "second cancel did not return already_terminal=true", "cancel_job twice on same job");
        }
      } else {
        record("cancel_job", fixture, "mismatch", cancel.ms, `cancel expected cancelled/cancelling, got ${JSON.stringify(cancel.sc?.result ?? cancel.sc?.error)}`);
        addMismatch("P1", "cancel_job", fixture, "cancel", "cancel_job did not cancel async job", "extract_content async:true then cancel_job");
      }
    } else {
      record("cancel_job", fixture, "mismatch", asyncRes.ms, "could not create async job for cancel test");
    }
    // cancel a succeeded job -> E_JOB_NOT_CANCELLABLE
    const syncExtract = extractResults.get(fixture);
    const succeededJob = jobIds.find((j) => j.fixture === fixture && j.tool === "extract_content");
    if (succeededJob) {
      const late = await call("cancel_job", { job_id: succeededJob.job_id, reason: "too late" });
      if (late.sc?.ok === false && late.sc.error?.code === "E_JOB_NOT_CANCELLABLE") {
        record("cancel_job", fixture, "expected-error", late.ms, "cancel succeeded job -> E_JOB_NOT_CANCELLABLE");
      } else {
        record("cancel_job", fixture, "mismatch", late.ms, `cancel succeeded job expected E_JOB_NOT_CANCELLABLE, got ${JSON.stringify(late.sc?.result ?? late.sc?.error)}`);
        addMismatch("P2", "cancel_job", fixture, "terminal", "cancel succeeded job did not return E_JOB_NOT_CANCELLABLE", "cancel_job on succeeded job");
      }
    }
    const unknown = await call("cancel_job", { job_id: `job_${"0".repeat(26)}`, reason: "unknown" });
    if (unknown.sc?.ok === false && unknown.sc.error?.code === "E_NOT_FOUND") {
      record("cancel_job", fixture, "expected-error", unknown.ms, "cancel unknown job -> E_NOT_FOUND");
    } else {
      record("cancel_job", fixture, "mismatch", unknown.ms, `cancel unknown job expected E_NOT_FOUND, got ${JSON.stringify(unknown.sc?.result ?? unknown.sc?.error)}`);
      addMismatch("P2", "cancel_job", fixture, "not-found", "cancel unknown job did not return E_NOT_FOUND", "cancel_job unknown id");
    }
  }

  // HTTP-specific checks
  if (transport.name === "http") {
    const pathReg = await call("register_archive", { source: { kind: "path", path: path.join(REPO_ROOT, "docs/sample-cli.warc") } });
    if (pathReg.sc?.ok === false && pathReg.sc.error?.code === "E_FORBIDDEN") {
      record("register_archive", "docs/sample-cli.warc", "expected-error", pathReg.ms, "HTTP path source -> E_FORBIDDEN (http_path_source_forbidden)");
    } else {
      record("register_archive", "docs/sample-cli.warc", "mismatch", pathReg.ms, "HTTP path source expected E_FORBIDDEN");
      addMismatch("P1", "register_archive", "docs/sample-cli.warc", "http-path", "HTTP path source not rejected", "register_archive path source over HTTP");
    }
    const authStart = performance.now();
    const noAuth = await transport.postRpc({ jsonrpc: "2.0", id: 9999, method: "tools/list", params: {} }, { token: null });
    const authMs = round(performance.now() - authStart);
    if (noAuth.status === 401 && noAuth.text.includes("E_UNAUTHENTICATED")) {
      record("http_auth", "n/a", "pass", authMs, `missing bearer token -> HTTP 401 E_UNAUTHENTICATED`);
    } else {
      record("http_auth", "n/a", "mismatch", authMs, `missing bearer token expected 401 E_UNAUTHENTICATED, got ${noAuth.status}`);
      addMismatch("P1", "http_auth", "n/a", "auth", "missing bearer token not rejected with 401", "POST /mcp without Authorization");
    }
  }
}

async function main() {
  const state = { rows: [], mismatches: [], cli: {}, meta: {} };
  state.meta = {
    started_at: startedAt,
    finished_at: null,
    node: process.version,
    platform: process.platform,
    cli_bin: path.relative(REPO_ROOT, CLI_BIN),
    cli_version: (await cli(["--version"])).stdout.trim(),
    repo_commit: (await runProcess("git", ["rev-parse", "HEAD"], { cwd: REPO_ROOT })).stdout.trim(),
    fixtures: FIXTURES.map((f) => f.rel),
    tools: TOOLS,
  };

  // CLI baseline timings (recorded once per fixture)
  for (const fixture of FIXTURES) {
    const base = await cliBaseline(fixture);
    state.cli[fixture.rel] = {
      inspect: { exit: base.inspect.code, ms: base.inspect.ms, records: base.inspect.json?.records ?? null, error: base.inspect.code !== 0 },
      validate_strict: { exit: base.validateStrict.code, ms: base.validateStrict.ms, valid: base.validateStrict.json?.valid ?? null },
      validate_compat: { exit: base.validateCompat.code, ms: base.validateCompat.ms, valid: base.validateCompat.json?.valid ?? null },
      extract: { exit: base.extract.code, ms: base.extract.ms, kept: base.extract.json?.kept_documents ?? null, error: base.extract.code !== 0 },
      quality: base.quality ? { exit: base.quality.code, ms: base.quality.ms, documents: base.quality.json?.documents ?? null } : null,
      dedup: base.dedup ? { exit: base.dedup.code, ms: base.dedup.ms, kept: base.dedup.json?.documents_kept ?? null } : null,
    };
  }

  // stdio
  const stdioHost = await connectSdkHost({ env: { MOON_WARC_MCP_LOG_LEVEL: "error" } });
  const stdioTransport = {
    name: "stdio",
    home: stdioHost.home,
    tenant: "local",
    agent: "local",
    registerSource: (abs) => ({ kind: "path", path: abs }),
    call: (tool, args) => stdioHost.call(tool, args),
    restart: async () => {},
    close: () => stdioHost.close(),
  };
  try {
    await runTransportSuite(stdioTransport, state);
  } finally {
    await stdioTransport.close();
  }

  // HTTP
  const fixturesServer = await startHttpsFixtureServer([REPO_ROOT]);
  const httpHome = mkdtempSync(path.join(os.tmpdir(), "moon-warc-real-smoke-http-home-"));
  let httpServer = null;
  const startHttp = async () => {
    httpServer = await startHttpServerProcess({
      home: httpHome,
      env: {
        MOON_WARC_TEST_ALLOW_ORIGIN: fixturesServer.origin,
        NODE_EXTRA_CA_CERTS: fixturesServer.certPath,
        MOON_WARC_TENANT_ID: "smoke",
        MOON_WARC_AGENT_ID: "smoke-agent",
        MOON_WARC_SCOPES: "read,write,run,cancel",
        MOON_WARC_HTTP_RATE_LIMIT_RPM: "600",
        MOON_WARC_HTTP_JOB_SUBMIT_RPM: "120",
      },
    });
    await httpServer.initialize();
  };
  await startHttp();
  const httpTransport = {
    name: "http",
    home: httpHome,
    tenant: "smoke",
    agent: "smoke-agent",
    registerSource: (abs) => ({ kind: "url", url: fixturesServer.urlFor(abs) }),
    call: (tool, args) => httpServer.callTool(tool, args),
    postRpc: (payload, options) => httpServer.postRpc(payload, options),
    restart: async () => {
      await httpServer.close();
      await startHttp();
    },
    close: async () => {
      await httpServer.close();
      await fixturesServer.close();
      rmSync(httpHome, { recursive: true, force: true });
    },
  };
  try {
    await runTransportSuite(httpTransport, state);
  } finally {
    await httpTransport.close();
  }

  state.meta.finished_at = new Date().toISOString();
  state.summary = summarize(state);
  rmSync(TMP, { recursive: true, force: true });
  const output = JSON.stringify(state, null, 2);
  if (opts.out) {
    writeFileSync(opts.out, `${output}\n`);
    console.log(JSON.stringify({ out: opts.out, ...state.summary }));
  } else {
    console.log(output);
  }
}

function summarize(state) {
  const byToolTransport = {};
  for (const tool of TOOLS) {
    for (const transport of ["stdio", "http"]) {
      const rows = state.rows.filter((r) => r.tool === tool && r.transport === transport);
      const timings = rows.filter((r) => r.result !== "skipped" && r.timing_ms > 0).map((r) => r.timing_ms).sort((a, b) => a - b);
      const pct = (p) => (timings.length === 0 ? null : timings[Math.min(timings.length - 1, Math.floor((timings.length - 1) * p))]);
      byToolTransport[`${tool}:${transport}`] = {
        cases: rows.length,
        pass: rows.filter((r) => r.result === "pass").length,
        expected_error: rows.filter((r) => r.result === "expected-error").length,
        mismatch: rows.filter((r) => r.result === "mismatch").length,
        error: rows.filter((r) => r.result === "error").length,
        schema_error: rows.filter((r) => r.result === "schema-error").length,
        skipped: rows.filter((r) => r.result === "skipped").length,
        p50_ms: pct(0.5),
        p95_ms: pct(0.95),
        max_ms: timings.length ? timings[timings.length - 1] : null,
      };
    }
  }
  return {
    rows: state.rows.length,
    pass: state.rows.filter((r) => r.result === "pass").length,
    expected_error: state.rows.filter((r) => r.result === "expected-error").length,
    mismatch: state.rows.filter((r) => r.result === "mismatch").length,
    error: state.rows.filter((r) => r.result === "error").length,
    schema_error: state.rows.filter((r) => r.result === "schema-error").length,
    skipped: state.rows.filter((r) => r.result === "skipped").length,
    mismatches: state.mismatches.length,
    by_tool_transport: byToolTransport,
  };
}

main().catch((err) => {
  console.error(err);
  process.exitCode = 1;
});
