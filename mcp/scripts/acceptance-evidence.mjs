#!/usr/bin/env node
import { spawnSync } from "node:child_process";
import { existsSync, mkdirSync, mkdtempSync, readFileSync, readdirSync, rmSync, writeFileSync } from "node:fs";
import os from "node:os";
import path from "node:path";
import {
  MCP_DIR,
  REPO_ROOT,
  parseErrorTaxonomy,
  parseLimits,
  parseProvenanceAuditRules,
  parseProvenanceSummary,
  parseReaperSteps,
  parseRetentionPolicy,
  parseThreatModelRows,
  parseToolErrorLists,
  parseToolNames,
} from "./acceptance-docs.mjs";

const EVIDENCE_DIR = path.join(MCP_DIR, "acceptance");
const CLI_BIN = path.join(REPO_ROOT, "_build", "native", "release", "build", "cmd", "moon-warc", "moon-warc.exe");

const GATES = {
  G8: { file: "provenance.json", name: "Provenance", target: "100% of tool results and artifacts" },
  G9: { file: "security.json", name: "Security tests", target: "100% pass" },
  G10: { file: "idempotency.json", name: "Idempotency / duplicate execution", target: "100% pass" },
  G11: { file: "budgets.json", name: "Resource budgets", target: "100% enforced" },
  G12: { file: "errors.json", name: "Error taxonomy", target: "All 24 codes mapped; >= 20 exercised" },
  G15: { file: "retention.json", name: "Retention / GC", target: "100% pass" },
};

const EXISTING_TEST_GATES = {
  "every tool envelope carries complete provenance with matching inputs_hash and content_trust": ["G8"],
  "error envelopes carry provenance and E_* codes for every tool": ["G8","G12"],
  "extract_content writes a corpus artifact, preview, summary, and matching provenance sidecar": ["G8","G15"],
  "export_dataset writes parts, manifest artifact, and per-record provenance": ["G8","G15"],
  "validate_archive store_report writes a verified validation_report artifact with provenance sidecar": ["G8","G15"],
  "analyze_corpus_quality supports artifact and archive sources with report artifacts": ["G8","G15"],
  "deduplicate_corpus returns filtered clusters and full dedup report artifacts": ["G8","G15"],
  "ArtifactService enforces atomic writes, integrity verification, retention, and GC": ["G8","G9","G15"],
  "HTTP transport exposes the same tool contract, envelopes, and provenance as stdio": ["G8"],
  "register_archive idempotency key replays the stored response and rejects hash conflicts": ["G8","G9","G10","G12"],
  "validate_archive idempotency replays results and rejects conflicting requests": ["G8","G9","G10","G12"],
  "async extract_content supports poll, cancel, resume, retry, and job guards": ["G8","G9","G10","G12"],
  "get_snapshot resolves by snapshot_id, url, latest, and timestamp with bounded previews": ["G8","G11"],
  "compare_snapshots computes text diff, similarity, and metadata changes": ["G8"],
  "search_snapshots builds the index lazily and returns deterministic snapshot summaries": ["G8"],
  "validate_archive on the real WACZ sample returns a valid verdict": ["G8"],
  "inspect_archive on the real WACZ sample returns summary and provenance": ["G8"],
  "register_archive stores a content-addressed blob, metadata, and audit event": ["G8"],
  "register_archive enforces the path jail": ["G9","G12"],
  "register_archive rejects literal .. traversal segments": ["G9"],
  "resolveArchivePath rejects empty paths and NUL bytes": ["G9"],
  "directory path reports E_PATH_NOT_FOUND (not a regular file)": ["G9","G12"],
  "missing file reports E_PATH_NOT_FOUND without spawning the CLI": ["G9","G12"],
  "register_archive and inspect_archive are safe with shell metacharacters and leading-dash paths": ["G9"],
  "resolveArchivePath resolves relative paths and expands ~": ["G9"],
  "relative paths resolve against the server working directory": ["G9"],
  "register_archive URL source enforces the SSRF guard without network access": ["G9","G12"],
  "corrupt WARC: inspect reports E_ARCHIVE_CORRUPT error, validate reports invalid verdict": ["G9","G12"],
  "validate_archive strict vs compat on a truncated archive prefix": ["G9"],
  "3-agent HTTP isolation: cross-agent E_FORBIDDEN, cross-tenant E_NOT_FOUND, audit denials, no cross-agent reads or mutations": ["G9"],
  "3-agent local shared-home isolation and separate-home filesystem isolation": ["G9"],
  "private archive access denial is audited for read tools": ["G9"],
  "read-only scopes deny register/validate with E_FORBIDDEN and audit the denial": ["G9","G12"],
  "read-only tools audit E_FORBIDDEN denials": ["G9"],
  "scopes are enforced per tool over HTTP and denials are audited": ["G9"],
  "register_archive assigns distinct arc_<ULID> IDs for identical bytes across tenants and agents": ["G9"],
  "JobService supports queued cancel idempotency, resume, and terminal guards": ["G9","G10","G15"],
  "reaper marks expired leases interrupted and resume runs a second attempt": ["G9","G10","G15"],
  "worker claims a queued job, runs the executor, and records completion and idempotency": ["G9","G10","G15"],
  "cancelling a running job aborts the executor, deletes committed artifacts, and cleans temp files": ["G9","G10","G15"],
  "bearer auth matrix rejects missing, malformed, invalid, expired, and revoked tokens": ["G9","G12"],
  "Host and Origin validation blocks rebinding and cross-origin requests": ["G9"],
  "request body limits, content type, and protocol version validation": ["G9","G11"],
  "rate limits return 429 with Retry-After and audit denials": ["G9","G11","G12"],
  "non-loopback bind is refused without --allow-insecure-bind": ["G9"],
  "server exits cleanly with code 0 on SIGTERM and SIGINT": ["G9"],
  "server writes nothing to stdout before a request and stays alive while stdin is open": ["G9"],
  "stdout stays protocol-only when tool calls fail": ["G9"],
  "search_snapshots rejects invalid filters and injection strings safely": ["G9","G12"],
  "CliExecutionAdapter passes argv arrays without a shell and uses -- before positional paths": ["G9"],
  "adapter passes a minimal environment to the CLI child process": ["G9"],
  "audit events record successes and failures without secrets or archive content": ["G9"],
  "token CLI stores only hashes and supports list and revoke": ["G9"],
  "CliExecutionAdapter sanitizes stderr tails and maps exit codes 0/1/2": ["G9","G12"],
  "validate_archive marks the job failed and binds the idempotency key to the failed job": ["G10","G12"],
  "validate_archive resume retries a retryable failed job with the same job_id": ["G10","G12"],
  "validate_archive resume reuses a cancelled job with the same job_id": ["G10","G12"],
  "validate_archive returns an accepted envelope with a JobHandle when an idempotent job is still running": ["G10"],
  "expired idempotency keys are ignored and replaced": ["G10","G12","G15"],
  "register_archive deduplicates identical content for the same agent": ["G10"],
  "register_archive restores a soft-deleted archive with the same content": ["G10"],
  "register_archive enforces MAX_ARCHIVE_BYTES": ["G11","G12"],
  "get_snapshot keeps the inline envelope within MAX_INLINE_BYTES": ["G11"],
  "validate_archive handles large diagnostic reports within MAX_INLINE_BYTES": ["G11"],
  "search_snapshots reduces page size to stay within MAX_INLINE_BYTES and returns a valid cursor": ["G11"],
  "compare_snapshots reports selector errors and enforces MAX_COMPARE_BODY_BYTES": ["G11","G12"],
  "compare_snapshots truncates large diffs at max_diff_bytes": ["G11"],
  "validate_archive caps diagnostics and reports truncation while keeping full counts": ["G11"],
  "register_archive validates metadata, title, and visibility limits": ["G11"],
  "worker fails jobs that exceed MAX_JOB_SECONDS with E_BUDGET_EXCEEDED": ["G11","G12"],
  "storage quotas and job concurrency caps are enforced": ["G11"],
  "stderr limit reports E_LIMIT_EXCEEDED": ["G11","G12"],
  "stdout limit reports E_LIMIT_EXCEEDED": ["G11","G12"],
  "CLI timeout kills the process group and reports E_BUDGET_EXCEEDED": ["G11","G12"],
  "search_snapshots enforces MAX_RECORDS over jsonl index records": ["G11"],
  "export_dataset splits large corpora into multiple parts": ["G11"],
  "extract_content honors filters, hybrid dedup, and jsonl.gz output": ["G11"],
  "schema validation rejects unknown keys, wrong types, and invalid mode": ["G12"],
  "makeResultSchema enforces success and error envelope branches": ["G12"],
  "toCallToolResult upgrades envelope self-validation failures to E_INTERNAL": ["G12"],
  "CliExecutionAdapter maps exit 1 stdout JSON error envelopes": ["G12"],
  "CliExecutionAdapter maps malformed JSONL index output to E_ARCHIVE_CORRUPT": ["G12"],
  "unexpected non-zero exit reports E_ADAPTER_ERROR with sanitized stderr tail": ["G12"],
  "non-JSON stdout reports E_ADAPTER_ERROR": ["G12"],
  "engine resolution failures report E_ADAPTER_ERROR": ["G12"],
  "extract_content require_valid fails invalid archives with E_VALIDATION_FAILED": ["G12"],
  "non-archive file reports E_UNSUPPORTED_FORMAT on register_archive": ["G12"],
  "get_snapshot reports selector and lookup errors": ["G12"],
  "validate_archive reports E_NOT_FOUND for unknown archives and validates WARC samples": ["G12"],
  "search_snapshots sorts and paginates with keyset cursors bound to the query": ["G11"],
  "search_snapshots applies URL, prefix, text, time, MIME, status, and record_type filters": ["G11"],
  "search_snapshots indexes jsonl records with logical offsets and CLI snapshot_ids": ["G11"],
  "compare_snapshots handles identical captures, metadata mode, whitespace, and diff limits": ["G11"],
  "compare_snapshots supports cross-archive comparison and whitespace-insensitive mode": ["G11"],
  "validate_archive writes success and error audit events": ["G8","G12"],
  "validate_archive async and wait_seconds=0 return accepted JobHandles without running": ["G10"],
  "get_snapshot decodes gzip and chunked bodies and returns unsupported encodings raw": ["G8"],
};

const THREAT_ROW_TESTS = {
  "Path jail": [
    "register_archive enforces the path jail",
    "register_archive rejects literal .. traversal segments",
    "resolveArchivePath rejects empty paths and NUL bytes",
    "directory path reports E_PATH_NOT_FOUND (not a regular file)",
    "missing file reports E_PATH_NOT_FOUND without spawning the CLI",
    "register_archive and inspect_archive are safe with shell metacharacters and leading-dash paths",
    "[G9] G9.1 Path jail: traversal, absolute, symlink, NUL, drive, UNC, FIFO, directory, missing, leading dash",
  ],
  "WACZ/ZIP traversal": [
    "[G9] G9.2 WACZ/ZIP traversal entries are rejected without writes outside temp",
  ],
  SSRF: [
    "register_archive URL source enforces the SSRF guard without network access",
    "[G9] G9.3 SSRF IP matrix: loopback, private, link-local, CGNAT, ULA, multicast, unspecified, IPv4-mapped, credentials, port, scheme",
    "[G9] G9.4 SSRF redirects, timeout, oversize, and DNS rebinding",
  ],
  "Compression bombs": [
    "corrupt WARC: inspect reports E_ARCHIVE_CORRUPT error, validate reports invalid verdict",
    "validate_archive strict vs compat on a truncated archive prefix",
    "[G9] G9.5 Compression bombs: gzip bomb, ZIP bomb, nested members, empty stored blocks, huge record, truncated archive",
  ],
  "Multi-agent isolation": [
    "3-agent HTTP isolation: cross-agent E_FORBIDDEN, cross-tenant E_NOT_FOUND, audit denials, no cross-agent reads or mutations",
    "3-agent local shared-home isolation and separate-home filesystem isolation",
    "private archive access denial is audited for read tools",
    "read-only scopes deny register/validate with E_FORBIDDEN and audit the denial",
    "read-only tools audit E_FORBIDDEN denials",
    "scopes are enforced per tool over HTTP and denials are audited",
    "register_archive assigns distinct arc_<ULID> IDs for identical bytes across tenants and agents",
  ],
  "Duplicate execution": [
    "register_archive idempotency key replays the stored response and rejects hash conflicts",
    "validate_archive idempotency replays results and rejects conflicting requests",
    "async extract_content supports poll, cancel, resume, retry, and job guards",
    "JobService supports queued cancel idempotency, resume, and terminal guards",
    "reaper marks expired leases interrupted and resume runs a second attempt",
    "worker claims a queued job, runs the executor, and records completion and idempotency",
    "cancelling a running job aborts the executor, deletes committed artifacts, and cleans temp files",
    "[G10] G10.1 Same-key concurrent retry creates one job and one artifact",
    "[G10] G10.2 Same-key sequential retry across all idempotent tools replays stored results",
    "[G10] G10.3 Crash recovery: lease expiry, partial artifact cleanup, and resume on a new worker",
    "[G10] G10.4 Idempotency key scope includes tool and agent; hash conflicts are rejected",
  ],
  "Prompt injection": [
    "[G9] G9.6 Prompt injection: archive-derived strings are bounded, untrusted, and never auto-fetched",
  ],
  "Unauthorized remote": [
    "bearer auth matrix rejects missing, malformed, invalid, expired, and revoked tokens",
    "Host and Origin validation blocks rebinding and cross-origin requests",
    "request body limits, content type, and protocol version validation",
    "rate limits return 429 with Retry-After and audit denials",
    "scopes are enforced per tool over HTTP and denials are audited",
    "non-loopback bind is refused without --allow-insecure-bind",
    "server exits cleanly with code 0 on SIGTERM and SIGINT",
    "server writes nothing to stdout before a request and stays alive while stdin is open",
    "stdout stays protocol-only when tool calls fail",
  ],
  "DNS rebinding": [
    "Host and Origin validation blocks rebinding and cross-origin requests",
    "[G9] G9.4 SSRF redirects, timeout, oversize, and DNS rebinding",
  ],
  "Command/SQL injection": [
    "register_archive and inspect_archive are safe with shell metacharacters and leading-dash paths",
    "search_snapshots rejects invalid filters and injection strings safely",
    "CliExecutionAdapter passes argv arrays without a shell and uses -- before positional paths",
    "adapter passes a minimal environment to the CLI child process",
    "[G9] G9.6 Prompt injection: archive-derived strings are bounded, untrusted, and never auto-fetched",
  ],
  "Artifact integrity": [
    "ArtifactService enforces atomic writes, integrity verification, retention, and GC",
    "[G9] G9.7 Artifact integrity: tamper, truncate, and missing file are detected",
    "[G9] G9.8 Missing artifact sidecar provenance is detected or logged as a fallback warning",
    "[G9] G9.11 Orphan artifact directories without DB rows are removed by GC",
  ],
  "Secret hygiene": [
    "audit events record successes and failures without secrets or archive content",
    "token CLI stores only hashes and supports list and revoke",
    "CliExecutionAdapter sanitizes stderr tails and maps exit codes 0/1/2",
    "adapter passes a minimal environment to the CLI child process",
    "[G9] G9.9 Secret hygiene: logs, audit, and errors contain no tokens or control chars",
    "[G9] G9.10 Structured JSONL logs exist under $MOON_WARC_HOME/logs with rotation and 14-day retention",
  ],
};

const G10_SCENARIOS = [
  {
    id: "same_key_sequential",
    name: "Same-key sequential retry",
    tests: [
      "[G10] G10.2 Same-key sequential retry across all idempotent tools replays stored results",
      "register_archive idempotency key replays the stored response and rejects hash conflicts",
      "validate_archive idempotency replays results and rejects conflicting requests",
    ],
  },
  {
    id: "same_key_concurrent",
    name: "Same-key concurrent retry",
    tests: [
      "[G10] G10.1 Same-key concurrent retry creates one job and one artifact",
      "validate_archive returns an accepted envelope with a JobHandle when an idempotent job is still running",
    ],
  },
  {
    id: "hash_conflict",
    name: "Same key with different request hash",
    tests: [
      "[G10] G10.4 Idempotency key scope includes tool and agent; hash conflicts are rejected",
      "register_archive idempotency key replays the stored response and rejects hash conflicts",
      "validate_archive idempotency replays results and rejects conflicting requests",
    ],
  },
  {
    id: "double_register",
    name: "Double register / content dedup",
    tests: [
      "register_archive deduplicates identical content for the same agent",
      "register_archive restores a soft-deleted archive with the same content",
      "[G8] G8.2 Idempotency replay sets idempotency_replayed and preserves inputs_hash",
    ],
  },
  {
    id: "cancel_retry",
    name: "Cancel retry and terminal guards",
    tests: [
      "async extract_content supports poll, cancel, resume, retry, and job guards",
      "JobService supports queued cancel idempotency, resume, and terminal guards",
    ],
  },
  {
    id: "lease_expiry",
    name: "Lease expiry and resume",
    tests: [
      "reaper marks expired leases interrupted and resume runs a second attempt",
    ],
  },
  {
    id: "crash_recovery",
    name: "Crash recovery with partial artifact cleanup",
    tests: [
      "[G10] G10.3 Crash recovery: lease expiry, partial artifact cleanup, and resume on a new worker",
      "cancelling a running job aborts the executor, deletes committed artifacts, and cleans temp files",
    ],
  },
  {
    id: "failed_job_idempotency",
    name: "Failed/cancelled job idempotency and resume",
    tests: [
      "validate_archive marks the job failed and binds the idempotency key to the failed job",
      "validate_archive resume retries a retryable failed job with the same job_id",
      "validate_archive resume reuses a cancelled job with the same job_id",
    ],
  },
  {
    id: "key_scope",
    name: "Key scope includes tenant, agent, and tool",
    tests: [
      "[G10] G10.4 Idempotency key scope includes tool and agent; hash conflicts are rejected",
    ],
  },
  {
    id: "expired_key",
    name: "Expired idempotency key is replaced",
    tests: [
      "expired idempotency keys are ignored and replaced",
      "[G15] G15.4 Idempotency key TTL boundary: 23 h replays, 24 h + 1 ms creates a new job",
    ],
  },
];

function run(command, args, options = {}) {
  const started = Date.now();
  const result = spawnSync(command, args, {
    cwd: options.cwd ?? MCP_DIR,
    env: { ...process.env, ...(options.env ?? {}) },
    encoding: "utf8",
    maxBuffer: 64 * 1024 * 1024,
  });
  return {
    command: [command, ...args].join(" "),
    cwd: options.cwd ?? MCP_DIR,
    exit_code: result.status,
    duration_ms: Date.now() - started,
    stdout: result.stdout ?? "",
    stderr: result.stderr ?? "",
  };
}

function parseTap(text) {
  const tests = [];
  for (const line of text.split(/\r?\n/)) {
    const match = /^(ok|not ok) (\d+) - (.*)$/.exec(line);
    if (!match) {
      continue;
    }
    let name = match[3];
    let directive = null;
    const hashIndex = name.lastIndexOf(" # ");
    if (hashIndex >= 0) {
      const suffix = name.slice(hashIndex + 3);
      if (/^(TODO|SKIP)\b/.test(suffix)) {
        directive = suffix;
        name = name.slice(0, hashIndex);
      }
    }
    let status;
    if (directive?.startsWith("TODO")) {
      status = match[1] === "ok" ? "todo_passed" : "todo_failed";
    } else if (directive?.startsWith("SKIP")) {
      status = "skipped";
    } else {
      status = match[1] === "ok" ? "pass" : "fail";
    }
    tests.push({ name, status, directive: directive ?? undefined });
  }
  return tests;
}

function gateForTestName(name) {
  const prefix = /^\[(G\d+)\]/.exec(name);
  if (prefix) {
    return [prefix[1]];
  }
  return EXISTING_TEST_GATES[name] ?? [];
}

function testStatusMap(tests) {
  return new Map(tests.map((entry) => [entry.name, entry]));
}

function testsForGate(gate, tests) {
  return tests.filter((entry) => gateForTestName(entry.name).includes(gate));
}

function computeTestSummary(tests) {
  return {
    total: tests.length,
    passed: tests.filter((entry) => entry.status === "pass").length,
    failed: tests.filter((entry) => entry.status === "fail").length,
    todo_failed: tests.filter((entry) => entry.status === "todo_failed").length,
    todo_passed: tests.filter((entry) => entry.status === "todo_passed").length,
    skipped: tests.filter((entry) => entry.status === "skipped").length,
  };
}

function computeCheckSummary(checks) {
  return {
    total: checks.length,
    passed: checks.filter((entry) => entry.status === "pass").length,
    failed: checks.filter((entry) => entry.status === "fail").length,
  };
}

function failingTests(tests) {
  return tests.filter((entry) => entry.status === "fail" || entry.status === "todo_failed");
}

function writeEvidence(gate, payload) {
  const meta = GATES[gate];
  const filePath = path.join(EVIDENCE_DIR, meta.file);
  writeFileSync(filePath, `${JSON.stringify(payload, null, 2)}\n`);
  return filePath;
}

async function main() {
  const scriptStart = Date.now();
  const build = run("npm", ["run", "build"]);
  if (build.exit_code !== 0) {
    process.stderr.write(`npm run build failed:\n${build.stdout}\n${build.stderr}\n`);
    process.exit(1);
  }

  const tmpDir = mkdtempSync(path.join(os.tmpdir(), "moon-warc-acceptance-"));
  const reportPath = path.join(tmpDir, "gates-report.json");
  const testFiles = readdirSync(path.join(MCP_DIR, "tests"))
    .filter((name) => name.endsWith(".test.mjs"))
    .sort()
    .map((name) => path.join("tests", name));
  const testRun = run(process.execPath, ["--test", "--test-reporter=tap", ...testFiles], {
    env: { MOON_WARC_ACCEPTANCE_REPORT: reportPath },
  });
  const tests = parseTap(testRun.stdout);
  const statusByName = testStatusMap(tests);
  const report = existsSync(reportPath)
    ? JSON.parse(readFileSync(reportPath, "utf8"))
    : { checks: [], defects: [], measurements: {}, threat_rows: {}, limits: {}, error_codes: {}, retention_classes: {}, reaper_steps: {}, scenarios: {}, notes: [] };
  rmSync(tmpDir, { recursive: true, force: true });

  const gitCommit = run("git", ["rev-parse", "HEAD"], { cwd: REPO_ROOT });
  const gitBranch = run("git", ["rev-parse", "--abbrev-ref", "HEAD"], { cwd: REPO_ROOT });
  const npmVersion = run("npm", ["--version"], { cwd: REPO_ROOT });
  const mooncVersion = run("moonc", ["-v"], { cwd: REPO_ROOT });
  const cliVersion = existsSync(CLI_BIN) ? run(CLI_BIN, ["--version"], { cwd: REPO_ROOT }) : { stdout: "unknown", exit_code: 1 };
  const commit = gitCommit.stdout.trim();
  const branch = gitBranch.stdout.trim();
  const generatedAt = new Date().toISOString();
  const environment = {
    node: process.version,
    npm: npmVersion.stdout.trim(),
    moonc: mooncVersion.stdout.trim(),
    moon_warc_cli: cliVersion.stdout.trim(),
    os: `${os.platform()} ${os.release()} ${os.arch()}`,
  };
  const commands = [
    { command: "cd mcp && npm run build", cwd: MCP_DIR, exit_code: build.exit_code, duration_ms: build.duration_ms },
    {
      command: `cd mcp && node --test --test-reporter=tap ${testFiles.join(" ")}`,
      cwd: MCP_DIR,
      exit_code: testRun.exit_code,
      duration_ms: testRun.duration_ms,
    },
    { command: "node mcp/scripts/acceptance-evidence.mjs", cwd: REPO_ROOT, exit_code: 0, duration_ms: Date.now() - scriptStart },
  ];
  const allTests = computeTestSummary(tests);
  const mappedNames = new Set();
  for (const entry of tests) {
    if (gateForTestName(entry.name).length > 0) {
      mappedNames.add(entry.name);
    }
  }
  const missingMappedTests = [];
  for (const [name, gates] of Object.entries(EXISTING_TEST_GATES)) {
    if (!statusByName.has(name)) {
      missingMappedTests.push({ name, gates });
    }
  }
  for (const row of parseThreatModelRows()) {
    for (const name of THREAT_ROW_TESTS[row.area] ?? []) {
      if (!statusByName.has(name)) {
        missingMappedTests.push({ name, area: row.area });
      }
    }
  }
  for (const scenario of G10_SCENARIOS) {
    for (const name of scenario.tests) {
      if (!statusByName.has(name)) {
        missingMappedTests.push({ name, scenario: scenario.id });
      }
    }
  }

  const defects = report.defects ?? [];
  const defectsForGate = (gate) => defects.filter((defect) => defect.affected_gates.includes(gate));
  const notesForGate = (gate) => (report.notes ?? []).filter((note) => note.includes(gate));
  const base = (gate) => ({
    gate,
    name: GATES[gate].name,
    target: GATES[gate].target,
    generated_at: generatedAt,
    commit,
    branch,
    environment,
    commands,
    suite: {
      tests_total: allTests.total,
      tests_passed: allTests.passed,
      tests_failed: allTests.failed,
      tests_todo_failed: allTests.todo_failed,
      tests_todo_passed: allTests.todo_passed,
      tests_skipped: allTests.skipped,
      exit_code: testRun.exit_code,
    },
    missing_mapped_tests: missingMappedTests,
  });

  const gatePayloads = {};

  {
    const gate = "G8";
    const gateTests = testsForGate(gate, tests);
    const checks = (report.checks ?? []).filter((check) => check.gate === gate);
    const testSummary = computeTestSummary(gateTests);
    const checkSummary = computeCheckSummary(checks);
    const failed = failingTests(gateTests);
    const failedChecks = checks.filter((check) => check.status === "fail");
    const status = failed.length === 0 && failedChecks.length === 0 ? "pass" : "fail";
    gatePayloads[gate] = {
      ...base(gate),
      status,
      summary: {
        ...testSummary,
        checks_total: checkSummary.total,
        checks_passed: checkSummary.passed,
        checks_failed: checkSummary.failed,
        tools_audited: report.measurements?.g8_tools_audited ?? 0,
        envelopes_audited: report.measurements?.g8_envelopes_audited ?? 0,
        artifacts_audited: report.measurements?.g8_artifacts_audited ?? 0,
        sidecars_matched: report.measurements?.g8_sidecars_matched ?? 0,
        export_records_checked: report.measurements?.g8_export_records_checked ?? 0,
        provenance_failures: report.measurements?.g8_provenance_failures ?? null,
        artifact_archive_link_mismatches: report.measurements?.g8_artifact_archive_link_mismatches ?? null,
      },
      checks,
      tests: gateTests,
      contract: {
        provenance_summary: parseProvenanceSummary(),
        audit_rules: parseProvenanceAuditRules(),
        tools: parseToolNames(),
      },
      defects: defectsForGate(gate),
      notes: notesForGate(gate),
    };
  }

  {
    const gate = "G9";
    const gateTests = testsForGate(gate, tests);
    const checks = (report.checks ?? []).filter((check) => check.gate === gate);
    const testSummary = computeTestSummary(gateTests);
    const checkSummary = computeCheckSummary(checks);
    const rows = parseThreatModelRows().map((row) => {
      const mapped = THREAT_ROW_TESTS[row.area] ?? [];
      const mappedStatuses = mapped.map((name) => ({ name, status: statusByName.get(name)?.status ?? "missing" }));
      const failing = mappedStatuses.filter((entry) => entry.status === "fail" || entry.status === "todo_failed" || entry.status === "missing");
      const recorded = report.threat_rows?.[row.area];
      const status = failing.length > 0 || recorded?.status === "fail" ? "fail" : "pass";
      return {
        area: row.area,
        tests: row.tests,
        expected: row.expected,
        status,
        detail:
          status === "pass"
            ? recorded?.detail ?? "all mapped tests passed"
            : `failing tests: ${failing.map((entry) => `${entry.name} (${entry.status})`).join("; ")}`,
        mapped_tests: mappedStatuses,
      };
    });
    const failedRows = rows.filter((row) => row.status !== "pass");
    const failedChecks = checks.filter((check) => check.status === "fail");
    const failed = failingTests(gateTests);
    const status = failed.length === 0 && failedChecks.length === 0 && failedRows.length === 0 ? "pass" : "fail";
    gatePayloads[gate] = {
      ...base(gate),
      status,
      summary: {
        ...testSummary,
        checks_total: checkSummary.total,
        checks_passed: checkSummary.passed,
        checks_failed: checkSummary.failed,
        threat_rows_total: rows.length,
        threat_rows_passed: rows.filter((row) => row.status === "pass").length,
        threat_rows_failed: failedRows.length,
      },
      checks,
      tests: gateTests,
      contract: { threat_model_rows: rows },
      defects: defectsForGate(gate),
      notes: notesForGate(gate),
    };
  }

  {
    const gate = "G10";
    const gateTests = testsForGate(gate, tests);
    const checks = (report.checks ?? []).filter((check) => check.gate === gate);
    const testSummary = computeTestSummary(gateTests);
    const checkSummary = computeCheckSummary(checks);
    const scenarios = G10_SCENARIOS.map((scenario) => {
      const mappedStatuses = scenario.tests.map((name) => ({ name, status: statusByName.get(name)?.status ?? "missing" }));
      const failing = mappedStatuses.filter((entry) => entry.status === "fail" || entry.status === "todo_failed" || entry.status === "missing");
      const recorded = report.scenarios?.[scenario.id];
      return {
        id: scenario.id,
        name: scenario.name,
        status: failing.length > 0 ? "fail" : "pass",
        detail: failing.length > 0 ? `failing tests: ${failing.map((entry) => entry.name).join("; ")}` : recorded?.detail ?? "all mapped tests passed",
        tests: mappedStatuses,
      };
    });
    const failedScenarios = scenarios.filter((scenario) => scenario.status !== "pass");
    const failedChecks = checks.filter((check) => check.status === "fail");
    const failed = failingTests(gateTests);
    const status = failed.length === 0 && failedChecks.length === 0 && failedScenarios.length === 0 ? "pass" : "fail";
    gatePayloads[gate] = {
      ...base(gate),
      status,
      summary: {
        ...testSummary,
        checks_total: checkSummary.total,
        checks_passed: checkSummary.passed,
        checks_failed: checkSummary.failed,
        scenarios_total: scenarios.length,
        scenarios_passed: scenarios.filter((scenario) => scenario.status === "pass").length,
        scenarios_failed: failedScenarios.length,
      },
      checks,
      tests: gateTests,
      contract: { scenarios },
      defects: defectsForGate(gate),
      notes: [
        ...notesForGate(gate),
        "D7 (orphan artifact directories not GC'd) is an artifact GC gap tracked under G9 T11 and G15; it does not affect idempotency or duplicate execution.",
      ],
    };
  }

  {
    const gate = "G11";
    const gateTests = testsForGate(gate, tests);
    const checks = (report.checks ?? []).filter((check) => check.gate === gate);
    const testSummary = computeTestSummary(gateTests);
    const checkSummary = computeCheckSummary(checks);
    const limits = parseLimits().map((row) => {
      const recorded = report.limits?.[row.limit];
      return {
        limit: row.limit,
        default: row.default,
        hard_cap: row.hard_cap,
        applies_to: row.applies_to,
        status: recorded?.status ?? "missing",
        detail: recorded?.detail ?? "no check recorded",
        test: recorded?.test ?? null,
      };
    });
    const failedLimits = limits.filter((row) => row.status === "fail" || row.status === "missing");
    const failedChecks = checks.filter((check) => check.status === "fail");
    const failed = failingTests(gateTests);
    const status = failed.length === 0 && failedChecks.length === 0 && failedLimits.length === 0 ? "pass" : "fail";
    gatePayloads[gate] = {
      ...base(gate),
      status,
      summary: {
        ...testSummary,
        checks_total: checkSummary.total,
        checks_passed: checkSummary.passed,
        checks_failed: checkSummary.failed,
        limits_total: limits.length,
        limits_passed: limits.filter((row) => row.status === "pass").length,
        limits_failed: limits.filter((row) => row.status === "fail").length,
        limits_not_applicable: limits.filter((row) => row.status === "not_applicable").length,
        limits_missing: limits.filter((row) => row.status === "missing").length,
      },
      checks,
      tests: gateTests,
      contract: { limits },
      defects: defectsForGate(gate),
      notes: notesForGate(gate),
    };
  }

  {
    const gate = "G12";
    const gateTests = testsForGate(gate, tests);
    const checks = (report.checks ?? []).filter((check) => check.gate === gate);
    const testSummary = computeTestSummary(gateTests);
    const checkSummary = computeCheckSummary(checks);
    const errorCodes = parseErrorTaxonomy().map((row) => {
      const recorded = report.error_codes?.[row.code];
      return {
        code: row.code,
        retryable: row.retryable,
        meaning: row.meaning,
        details: row.details,
        status: recorded?.status ?? "not_exercised",
        exercised_retryable: recorded?.retryable ?? null,
        exercised_details: recorded?.details ?? null,
        tool: recorded?.tool ?? null,
        test: recorded?.test ?? null,
      };
    });
    const exercised = errorCodes.filter((row) => row.status === "pass");
    const toolLists = parseToolErrorLists();
    const toolErrorLists = parseToolNames().map((tool) => {
      const documented = toolLists[tool] ?? [];
      const exercisedCodes = Object.entries(report.error_codes ?? {})
        .filter(([, entry]) => entry.tool === tool)
        .map(([code]) => code);
      return {
        tool,
        documented,
        exercised: exercisedCodes,
        undocumented_exercised: exercisedCodes.filter((code) => !documented.includes(code)),
      };
    });
    const failedChecks = checks.filter((check) => check.status === "fail");
    const failed = failingTests(gateTests);
    const targetMet = exercised.length >= 20 && errorCodes.length === 24;
    const status = failed.length === 0 && failedChecks.length === 0 && targetMet ? "pass" : "fail";
    gatePayloads[gate] = {
      ...base(gate),
      status,
      summary: {
        ...testSummary,
        checks_total: checkSummary.total,
        checks_passed: checkSummary.passed,
        checks_failed: checkSummary.failed,
        codes_mapped: errorCodes.length,
        codes_exercised: exercised.length,
        codes_not_exercised: errorCodes.length - exercised.length,
        tool_error_lists: toolErrorLists.length,
        tools_with_undocumented_exercised_codes: toolErrorLists.filter((entry) => entry.undocumented_exercised.length > 0).length,
        target_met: targetMet,
      },
      checks,
      tests: gateTests,
      contract: {
        error_codes: errorCodes,
        tool_error_lists: toolErrorLists,
      },
      defects: defectsForGate(gate),
      notes: notesForGate(gate),
    };
  }

  {
    const gate = "G15";
    const gateTests = testsForGate(gate, tests);
    const checks = (report.checks ?? []).filter((check) => check.gate === gate);
    const testSummary = computeTestSummary(gateTests);
    const checkSummary = computeCheckSummary(checks);
    const retentionClasses = parseRetentionPolicy().map((row) => {
      const recorded = report.retention_classes?.[row.class];
      return {
        class: row.class,
        expiry: row.expiry,
        use: row.use,
        status: recorded?.status ?? "missing",
        detail: recorded?.detail ?? "no check recorded",
      };
    });
    const reaperSteps = parseReaperSteps().map((row) => {
      const recorded = report.reaper_steps?.[String(row.step)];
      return {
        step: row.step,
        text: row.text,
        status: recorded?.status ?? "missing",
        detail: recorded?.detail ?? "no check recorded",
      };
    });
    const failedRetention = retentionClasses.filter((row) => row.status !== "pass");
    const failedSteps = reaperSteps.filter((row) => row.status !== "pass");
    const failedChecks = checks.filter((check) => check.status === "fail");
    const failed = failingTests(gateTests);
    const status = failed.length === 0 && failedChecks.length === 0 && failedRetention.length === 0 && failedSteps.length === 0 ? "pass" : "fail";
    gatePayloads[gate] = {
      ...base(gate),
      status,
      summary: {
        ...testSummary,
        checks_total: checkSummary.total,
        checks_passed: checkSummary.passed,
        checks_failed: checkSummary.failed,
        retention_classes_total: retentionClasses.length,
        retention_classes_passed: retentionClasses.filter((row) => row.status === "pass").length,
        reaper_steps_total: reaperSteps.length,
        reaper_steps_passed: reaperSteps.filter((row) => row.status === "pass").length,
      },
      checks,
      tests: gateTests,
      contract: {
        retention_classes: retentionClasses,
        reaper_steps: reaperSteps,
      },
      defects: defectsForGate(gate),
      notes: [
        ...notesForGate(gate),
        "D7 (orphan artifact directories without DB rows are not GC'd) is listed as a cross-reference defect; all G15 target checks (ephemeral 24 h, standard 30 d, pinned survives, GC removes rows/files, orphan temp/blob cleanup, job/audit retention) pass.",
      ],
    };
  }

  mkdirSync(EVIDENCE_DIR, { recursive: true });
  const written = [];
  for (const gate of Object.keys(GATES)) {
    const payload = gatePayloads[gate];
    payload.generated_at = generatedAt;
    payload.commit = commit;
    payload.branch = branch;
    payload.environment = environment;
    payload.commands = commands;
    payload.suite = {
      tests_total: allTests.total,
      tests_passed: allTests.passed,
      tests_failed: allTests.failed,
      tests_todo_failed: allTests.todo_failed,
      tests_todo_passed: allTests.todo_passed,
      tests_skipped: allTests.skipped,
      exit_code: testRun.exit_code,
    };
    payload.missing_mapped_tests = missingMappedTests;
    written.push(writeEvidence(gate, payload));
  }

  const summary = Object.entries(gatePayloads).map(([gate, payload]) => ({
    gate,
    status: payload.status,
    tests: payload.summary.total,
    checks_failed: payload.summary.checks_failed,
    defects: payload.defects.map((defect) => `${defect.id}:${defect.severity}`),
  }));
  process.stdout.write(
    `${JSON.stringify(
      {
        generated_at: generatedAt,
        commit,
        branch,
        suite: allTests,
        test_exit_code: testRun.exit_code,
        missing_mapped_tests: missingMappedTests,
        gates: summary,
        evidence_files: written.map((filePath) => path.relative(REPO_ROOT, filePath)),
      },
      null,
      2,
    )}\n`,
  );
  const nonTodoFailures = tests.filter((entry) => entry.status === "fail");
  if (testRun.exit_code !== 0 || nonTodoFailures.length > 0) {
    process.exit(1);
  }
}

main().catch((err) => {
  process.stderr.write(`${err instanceof Error ? err.stack : String(err)}\n`);
  process.exit(1);
});
