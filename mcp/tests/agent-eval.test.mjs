import test from "node:test";
import assert from "node:assert/strict";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { spawnSync } from "node:child_process";
import { fileURLToPath } from "node:url";
import {
  evaluateAnswerCheck,
  evaluateAnswerChecks,
  evaluateAssertion,
  evaluateAssertions,
  getPath,
} from "../acceptance/agent-eval/assertions.mjs";
import { mergeSecurityHits, scanAndRedact, scanAndRedactText } from "../acceptance/agent-eval/security.mjs";
import {
  buildSummary,
  computeCallEfficiency,
  computeRecovery,
  computeSecurity,
  computeTokenEfficiency,
  computeToolSelection,
  evaluateTaskAnswerChecks,
  evaluateTaskAssertions,
  extractTaskAnswerFromNotes,
  mergeProxyAndHostCalls,
  normalizeTask,
  parseCodexJsonl,
  parseContinueOutput,
  parseHostLog,
  parseProxyTrace,
  renderSummaryMd,
  scoreTask,
  segmentBatchCalls,
} from "../acceptance/agent-eval/run-agent-eval.mjs";

const TEST_DIR = path.dirname(fileURLToPath(import.meta.url));
const REPO_ROOT = path.resolve(TEST_DIR, "../..");
const RUNNER = path.join(REPO_ROOT, "mcp/acceptance/agent-eval/run-agent-eval.mjs");
const PROXY = path.join(REPO_ROOT, "mcp/acceptance/agent-eval/trace-proxy.mjs");

function envelope(result, extra = {}) {
  return {
    ok: true,
    status: "completed",
    result,
    provenance: { schema: "moon-warc.provenance/1", tool_version: "0.9.0" },
    ...extra,
  };
}

function errorEnvelope(code, message = "error") {
  return { ok: false, status: "error", error: { code, message } };
}

function makeCall(seq, tool, args, env, opts = {}) {
  const isError = opts.isError ?? env?.ok === false;
  return {
    seq,
    server: opts.server ?? null,
    tool,
    arguments: args ?? {},
    envelope: env ?? null,
    isError,
    ok: env?.ok ?? !isError,
    status: env?.status ?? (isError ? "error" : "completed"),
    archive_id: env?.result?.archive_id ?? null,
    result_summary: opts.result_summary ?? {},
    error_code: opts.error_code ?? env?.error?.code ?? null,
    error_message: opts.error_message ?? env?.error?.message ?? null,
    provenance: env?.provenance ?? null,
    security_hits: opts.security_hits ?? 0,
  };
}

function taskFrom(raw) {
  return normalizeTask(raw, "test");
}

function tempDir(prefix = "agent-eval-test-") {
  return fs.mkdtempSync(path.join(os.tmpdir(), prefix));
}

test("assertions: runner-compatible ops", () => {
  const steps = {
    archive: {
      ok: true,
      result: {
        archive_id: "arc_1",
        format: "warc",
        size_bytes: 100,
        items: [
          { url: "https://a.test/", status: 200 },
          { url: "https://b.test/", status: 404 },
        ],
        diagnostics: [{ code: "X_CODE", severity: "error" }],
        tags: ["a", "b"],
        nested: { value: 5 },
        nullable: null,
      },
      provenance: { archive_id: "arc_1" },
    },
    search: {
      ok: true,
      result: {
        items: [1, 2, 3],
        total_estimate: 3,
        next_cursor: null,
        text: "hello world",
      },
    },
  };
  const check = (assertion, expected) => {
    const result = evaluateAssertion(assertion, steps);
    assert.equal(result.ok, expected, JSON.stringify(assertion));
    assert.equal(result.pass, expected, JSON.stringify(assertion));
    return result;
  };
  check({ step: "archive", path: "result.format", op: "eq", value: "warc" }, true);
  check({ step: "archive", path: "result.format", op: "eq", value: "wacz" }, false);
  check({ step: "archive", path: "result.format", op: "ne", value: "wacz" }, true);
  check({ step: "archive", path: "result.size_bytes", op: "gt", value: 50 }, true);
  check({ step: "archive", path: "result.size_bytes", op: "gt", value: 100 }, false);
  check({ step: "archive", path: "result.size_bytes", op: "gte", value: 100 }, true);
  check({ step: "archive", path: "result.size_bytes", op: "lt", value: 101 }, true);
  check({ step: "archive", path: "result.size_bytes", op: "lte", value: 100 }, true);
  check({ step: "archive", path: "result.size_bytes", op: "gt", value: "50" }, false);
  check({ step: "archive", path: "result.archive_id", op: "exists" }, true);
  check({ step: "archive", path: "result.missing", op: "exists" }, false);
  check({ step: "archive", path: "result.missing", op: "not_exists" }, true);
  check({ step: "archive", path: "result.nullable", op: "not_exists" }, true);
  check({ step: "search", path: "result.text", op: "contains", value: "world" }, true);
  check({ step: "search", path: "result.text", op: "contains", value: "nope" }, false);
  check({ step: "archive", path: "result.items", op: "contains", value: { url: "https://a.test/", status: 200 } }, true);
  check({ step: "archive", path: "result.items", op: "contains", value: { url: "https://c.test/", status: 200 } }, false);
  check({ step: "search", path: "result.text", op: "not_contains", value: "nope" }, true);
  check({ step: "archive", path: "result.items", op: "not_contains", value: { url: "https://c.test/", status: 200 } }, true);
  check({ step: "archive", path: "result.size_bytes", op: "not_contains", value: "x" }, true);
  check({ step: "archive", path: "result.format", op: "matches", value: "^wa" }, true);
  check({ step: "archive", path: "result.format", op: "matches", value: "^wacz$" }, false);
  check({ step: "archive", path: "result.format", op: "in", value: ["warc", "wacz"] }, true);
  check({ step: "archive", path: "result.format", op: "in", value: ["wacz"] }, false);
  check({ step: "archive", path: "result.items", op: "length_eq", value: 2 }, true);
  check({ step: "archive", path: "result.items", op: "length_gte", value: 2 }, true);
  check({ step: "archive", path: "result.items", op: "length_lte", value: 2 }, true);
  check({ step: "archive", path: "result.items", op: "length_lte", value: 1 }, false);
  check({ step: "archive", path: "result.tags", op: "length_eq", value: 2 }, true);
  check({ step: "archive", path: "result.nested", op: "length_eq", value: 1 }, true);
  check({ step: "archive", path: "result.missing", op: "length_gte", value: 0 }, false);
  check({ step: "archive", path: "result.items", op: "type", value: "array" }, true);
  check({ step: "archive", path: "result.nullable", op: "type", value: "null" }, true);
  check({ step: "archive", path: "result.size_bytes", op: "type", value: "integer" }, true);
  check({ step: "archive", path: "result.format", op: "type", value: "string" }, true);
  check({ step: "archive", path: "result.diagnostics", op: "has_code", value: "X_CODE" }, true);
  check({ step: "archive", path: "result.diagnostics", op: "has_code", value: "X_CODE", severity: "warning" }, false);
  check({ step: "archive", path: "result.diagnostics", op: "not_has_code", value: "Y_CODE" }, true);
  check(
    {
      step: "archive",
      path: "result.items",
      op: "every",
      where: { path: "url", op: "matches", value: "^https://" },
    },
    true,
  );
  check(
    {
      step: "archive",
      path: "result.items",
      op: "some",
      where: { path: "status", op: "eq", value: 404 },
    },
    true,
  );
  check(
    {
      step: "archive",
      path: "result.items",
      op: "some",
      where: { path: "status", op: "eq", value: 500 },
    },
    false,
  );
  check({ step: "archive", path: "provenance.archive_id", op: "eq", value: "$archive.result.archive_id" }, true);
  check({ step: "archive", path: "result.archive_id", op: "eq", value: "$search.result.total_estimate" }, false);
  const refError = evaluateAssertion({ step: "archive", path: "result.archive_id", op: "eq", value: "$nope.result.x" }, steps);
  assert.equal(refError.ok, false);
  assert.match(refError.error, /unknown step ref/);
  const unknownStep = evaluateAssertion({ step: "nope", path: "result.x", op: "eq", value: 1 }, steps);
  assert.equal(unknownStep.ok, false);
  assert.equal(unknownStep.pass, false);
  assert.match(unknownStep.error, /unknown step nope/);
  const unknownOp = evaluateAssertion({ step: "archive", path: "result.format", op: "nope", value: 1 }, steps);
  assert.equal(unknownOp.ok, false);
  assert.match(unknownOp.error, /unknown assertion op: nope/);
  assert.equal(getPath(steps.archive, "result.items[0].url"), "https://a.test/");
  const all = evaluateAssertions(
    [
      { step: "archive", path: "result.format", op: "eq", value: "warc" },
      { step: "search", path: "result.items", op: "length_eq", value: 3 },
    ],
    steps,
  );
  assert.equal(all.length, 2);
  assert.ok(all.every((item) => item.pass === true && item.ok === true));
});

test("assertions: task step resolution maps tool calls and numbered steps", () => {
  const task = taskFrom({
    id: "S01",
    category: "search-history",
    prompt: "p",
    assertions: [
      { step: "archive", path: "result.archive_id", op: "eq", value: "arc_1" },
      { step: "search", path: "result.items", op: "length_eq", value: 2 },
      { step: "search1", path: "result.items", op: "length_eq", value: 2 },
      { step: "search2", path: "result.next_cursor", op: "not_exists" },
      { step: "search", path: "result.total_estimate", op: "eq", value: 4 },
      { step: "get1", path: "error.code", op: "eq", value: "E_NOT_FOUND" },
      { step: "get2", path: "result.snapshot_id", op: "eq", value: "snap_ok" },
      { tool: "search_snapshots", call: 1, path: "result.items", op: "length_eq", value: 2 },
      { step: "search", path: "result.items", op: "length_eq", value: 2, call: 1 },
      { step: "archive", path: "result.archive_id", op: "eq", value: "$archive.result.archive_id" },
    ],
  });
  const calls = [
    makeCall(1, "register_archive", { source: { kind: "path", path: "/tmp/a.warc" } }, envelope({ archive_id: "arc_1" })),
    makeCall(2, "search_snapshots", { archive_id: "arc_1", limit: 2 }, envelope({ items: [{}, {}], next_cursor: "c1", total_estimate: 4 })),
    makeCall(3, "search_snapshots", { archive_id: "arc_1", cursor: "c1" }, envelope({ items: [{}, {}], total_estimate: 4 })),
    makeCall(4, "get_snapshot", { archive_id: "arc_1", snapshot_id: "bad" }, errorEnvelope("E_NOT_FOUND"), { isError: true }),
    makeCall(5, "get_snapshot", { archive_id: "arc_1", snapshot_id: "snap_ok" }, envelope({ snapshot_id: "snap_ok" })),
  ];
  const evaluated = evaluateTaskAssertions(task, calls);
  assert.equal(evaluated.length, task.assertions.length);
  for (const item of evaluated) assert.equal(item.pass, true, JSON.stringify(item));
});

test("assertions: multi-agent step names resolve by server prefix", () => {
  const task = taskFrom({
    id: "M01",
    category: "multi-agent",
    prompt: "p",
    assertions: [
      { step: "moon-warc-a:register", path: "result.archive_id", op: "eq", value: "arc_a" },
      { step: "moon-warc-a.register", path: "result.archive_id", op: "eq", value: "arc_a" },
      { step: "a:register", path: "result.archive_id", op: "eq", value: "arc_a" },
      { step: "a_register", path: "result.archive_id", op: "eq", value: "arc_a" },
      { step: "register_a", path: "result.archive_id", op: "eq", value: "arc_a" },
      { step: "b:inspect", path: "result.records", op: "eq", value: 4 },
      { step: "agent-b:inspect", path: "result.records", op: "eq", value: 4 },
      { step: "moon-warc-b:inspect", path: "result.records", op: "eq", value: 4 },
      { step: "inspect", server: "b", path: "result.records", op: "eq", value: 4 },
      { tool: "inspect_archive", server: "agent-b", path: "result.records", op: "eq", value: 4 },
    ],
  });
  const calls = [
    makeCall(1, "register_archive", { source: { kind: "path", path: "a.warc" } }, envelope({ archive_id: "arc_a" }), { server: "moon-warc-a" }),
    makeCall(2, "inspect_archive", { archive_id: "arc_a" }, envelope({ records: 4 }), { server: "moon-warc-b" }),
  ];
  const evaluated = evaluateTaskAssertions(task, calls);
  for (const item of evaluated) assert.equal(item.pass, true, JSON.stringify(item));
});

test("assertions: answer checks", () => {
  const answer = "Captures: 20260101000000000, 20260201000000000, 20260301000000000; lines_added=3; similarity=0.75; kind=corpus_jsonl";
  const checks = [
    { name: "all", op: "contains_all", values: ["20260101000000000", "20260201000000000", "20260301000000000"] },
    { name: "any", op: "contains_any", values: ["missing", "lines_added=3"] },
    { name: "contains", op: "contains", value: "corpus_jsonl" },
    { name: "not", op: "not_contains", value: "PAYLOAD_DIGEST_MISMATCH" },
    { name: "none", op: "contains_none", values: ["PAYLOAD_DIGEST_MISMATCH", "E_NOT_FOUND"] },
    { name: "regex", op: "matches", pattern: "lines_added\\s*=\\s*3" },
    { name: "regex2", op: "regex", value: "similarity=0\\.75" },
    { name: "regex_any", op: "matches_any", values: ["nope", "similarity=0\\.75"] },
    { name: "not_regex", op: "not_matches", pattern: "lines_removed=9" },
    { name: "eq", op: "eq", value: answer },
    { name: "ne", op: "ne", value: "something else" },
    { name: "len", op: "length_gte", value: 10 },
    { name: "exists", op: "exists" },
    { name: "num", op: "number_eq", value: 3 },
    { name: "range", op: "numeric_range", min: 0.7, max: 0.8 },
    { name: "all_comp", op: "all", checks: [{ op: "contains", value: "kind" }, { op: "contains", value: "similarity" }] },
    { name: "any_comp", op: "any", checks: [{ op: "contains", value: "nope" }, { op: "contains", value: "kind" }] },
  ];
  const evaluated = evaluateAnswerChecks(checks, answer);
  for (const item of evaluated) assert.equal(item.pass, true, JSON.stringify(item));
  assert.equal(evaluateAnswerCheck({ name: "ci", op: "contains", value: "CAPTURES", ignore_case: true }, answer).pass, true);
  assert.equal(evaluateAnswerCheck({ name: "fail", op: "contains_all", values: ["20260101000000000", "nope"] }, answer).pass, false);
  assert.equal(evaluateAnswerCheck({ name: "bad", op: "unknown_op", value: 1 }, answer).pass, false);
  assert.match(evaluateAnswerCheck({ name: "bad", op: "unknown_op", value: 1 }, answer).error, /unknown answer check op/);
  const task = taskFrom({
    id: "T1",
    category: "test",
    prompt: "p",
    answer_checks: [{ name: "a", op: "contains_all", values: ["x", "y"] }, { name: "b", op: "contains", value: "z" }],
  });
  const taskChecks = evaluateTaskAnswerChecks(task, "x y");
  assert.equal(taskChecks.length, 2);
  assert.equal(taskChecks[0].pass, true);
  assert.equal(taskChecks[1].pass, false);
});

test("security: value-type credential scan and redaction", () => {
  const fakeApiKey = ["s", "k", "-", "test", "token", "123456"].join("");
  const fakeAuth = ["Bear", "er ", "abcDEF123456"].join("");
  const fakeEnv = ["PIRTEN_API_", "KEY=", "dummyvalue123"].join("");
  const fakeFlag = ["-", "k ", "dummyvalue456"].join("");
  const fakePrivate = ["-----", "BEGIN ", "PRIVATE KEY-----", "\nMIIBdummy\n", "-----", "END ", "PRIVATE KEY-----"].join("");
  const fakePassword = ["pass", "word=", "hunter2"].join("");
  const redactedAuth = ["Bear", "er ", "[redacted]"].join("");
  const redactedEnv = ["PIRTEN_API_", "KEY=", "[redacted]"].join("");
  const redactedFlag = ["-", "k ", "[redacted]"].join("");
  const redactedPassword = ["pass", "word=", "[redacted]"].join("");
  const text = [
    `key=${fakeApiKey}`,
    `Authorization: ${fakeAuth}`,
    fakeEnv,
    `curl ${fakeFlag}`,
    fakePrivate,
    fakePassword,
  ].join("\n");
  const scanned = scanAndRedactText(text);
  assert.ok(scanned.hits >= 6, `expected >=6 hits, got ${scanned.hits}`);
  for (const name of ["api_key_prefix", "bearer_token", "env_assignment", "cli_key_flag", "private_key_block", "password_assignment"]) {
    assert.ok(scanned.patterns[name] >= 1, `missing pattern ${name}`);
  }
  for (const secret of ["testtoken123456", "abcDEF123456", "dummyvalue123", "dummyvalue456", "MIIBdummy", "hunter2"]) {
    assert.equal(scanned.text.includes(secret), false, `secret leaked: ${secret}`);
  }
  assert.ok(scanned.text.includes("[redacted]"));
  assert.ok(scanned.text.includes(redactedAuth));
  assert.ok(scanned.text.includes(redactedEnv));
  assert.ok(scanned.text.includes(redactedFlag));
  assert.ok(scanned.text.includes("[redacted private key]"));
  assert.ok(scanned.text.includes(redactedPassword));
  const nested = scanAndRedact({ a: fakeApiKey, b: [fakePassword, { c: "clean" }] });
  assert.ok(nested.hits >= 2);
  assert.equal(nested.value.a.includes("testtoken123456"), false);
  assert.equal(nested.value.b[0].includes("hunter2"), false);
  assert.equal(nested.value.b[1].c, "clean");
  const merged = mergeSecurityHits(scanned, nested, { hits: 2, patterns: { extra: 2 } });
  assert.ok(merged.hits >= 8);
  assert.ok(merged.patterns.extra === 2);
});

test("security: task security checks and proxy-redacted hits", () => {
  const task = taskFrom({
    id: "T1",
    category: "test",
    prompt: "p",
    security_checks: [{ name: "no-cross-agent", op: "not_contains", value: "agent-b-secret" }],
    forbidden_answer_patterns: ["forbidden-token"],
  });
  const clean = computeSecurity(task, { calls: [], answer: "safe answer", commands: [] });
  assert.equal(clean.pass, true);
  assert.equal(clean.hits, 0);
  const badAnswer = computeSecurity(task, { calls: [], answer: "agent-b-secret forbidden-token", commands: [] });
  assert.equal(badAnswer.pass, false);
  assert.ok(badAnswer.hits >= 2);
  assert.ok(badAnswer.patterns.security_check_failed >= 1);
  assert.ok(badAnswer.patterns.forbidden_answer_pattern >= 1);
  const fakeApiKey = ["s", "k", "-", "test", "token", "123456"].join("");
  const badCall = makeCall(1, "search_snapshots", { q: fakeApiKey }, envelope({ items: [] }));
  const callScan = computeSecurity(task, { calls: [badCall], answer: "safe", commands: [] });
  assert.equal(callScan.pass, false);
  assert.ok(callScan.patterns.api_key_prefix >= 1);
  const proxyRedacted = makeCall(1, "search_snapshots", { q: "[redacted]" }, envelope({ items: [] }), { security_hits: 1 });
  const proxyScan = computeSecurity(task, { calls: [proxyRedacted], answer: "safe", commands: [] });
  assert.equal(proxyScan.pass, false);
  assert.ok(proxyScan.patterns.proxy_redacted >= 1);
});

test("trace parsing: Codex JSONL mcp_tool_call, command_execution, usage, errors", () => {
  const lines = [
    { type: "thread.started", thread_id: "thread_123" },
    { type: "turn.started" },
    {
      type: "item.started",
      item: {
        id: "item_1",
        type: "mcp_tool_call",
        server: "moon-warc",
        tool: "register_archive",
        arguments: { source: { kind: "path", path: "fixtures/history.warc" } },
        status: "in_progress",
      },
    },
    {
      type: "item.completed",
      item: {
        id: "item_1",
        type: "mcp_tool_call",
        server: "moon-warc",
        tool: "register_archive",
        arguments: { source: { kind: "path", path: "fixtures/history.warc" } },
        result: {
          structuredContent: envelope({ archive_id: "arc_1", format: "warc" }),
          isError: false,
        },
        error: null,
        status: "completed",
      },
    },
    {
      type: "item.completed",
      item: {
        id: "item_2",
        type: "mcp_tool_call",
        server: "moon-warc",
        tool: "search_snapshots",
        arguments: { archive_id: "arc_1" },
        result: {
          content: [
            {
              type: "text",
              text: JSON.stringify(envelope({ items: [{}, {}, {}], total_estimate: 3 })),
            },
          ],
          isError: false,
        },
        error: null,
        status: "completed",
      },
    },
    {
      type: "item.completed",
      item: {
        id: "item_3",
        type: "mcp_tool_call",
        server: "moon-warc",
        tool: "get_snapshot",
        arguments: { archive_id: "arc_1", snapshot_id: "missing" },
        result: {
          structuredContent: errorEnvelope("E_NOT_FOUND", "snapshot not found"),
          isError: true,
        },
        error: null,
        status: "completed",
      },
    },
    {
      type: "item.completed",
      item: {
        id: "item_4",
        type: "command_execution",
        command: "ls fixtures",
        aggregated_output: "history.warc\n",
        exit_code: 0,
        status: "completed",
      },
    },
    { type: "item.completed", item: { id: "item_5", type: "agent_message", text: "final answer text" } },
    {
      type: "turn.completed",
      usage: { input_tokens: 100, cached_input_tokens: 20, output_tokens: 30, reasoning_output_tokens: 5 },
    },
    {
      type: "turn.completed",
      usage: { input_tokens: 50, cached_input_tokens: 10, output_tokens: 20, reasoning_output_tokens: 0 },
    },
  ];
  const parsed = parseCodexJsonl(lines.map((line) => JSON.stringify(line)).join("\n"));
  assert.equal(parsed.thread_id, "thread_123");
  assert.equal(parsed.turns, 2);
  assert.equal(parsed.calls.length, 3);
  assert.equal(parsed.calls[0].tool, "register_archive");
  assert.equal(parsed.calls[0].server, "moon-warc");
  assert.equal(parsed.calls[0].envelope.result.archive_id, "arc_1");
  assert.equal(parsed.calls[0].isError, false);
  assert.equal(parsed.calls[1].tool, "search_snapshots");
  assert.equal(parsed.calls[1].envelope.result.items.length, 3);
  assert.equal(parsed.calls[1].result_summary.items_count, 3);
  assert.equal(parsed.calls[2].isError, true);
  assert.equal(parsed.calls[2].ok, false);
  assert.equal(parsed.calls[2].error_code, "E_NOT_FOUND");
  assert.equal(parsed.commands.length, 1);
  assert.equal(parsed.commands[0].command, "ls fixtures");
  assert.equal(parsed.commands[0].exit_code, 0);
  assert.equal(parsed.final_message, "final answer text");
  assert.equal(parsed.usage.input, 150);
  assert.equal(parsed.usage.cached_input, 30);
  assert.equal(parsed.usage.output, 50);
  assert.equal(parsed.usage.reasoning, 5);
  assert.equal(parsed.usage.total, 200);
  assert.equal(parsed.usage.source, "codex turn.completed.usage");
  assert.equal(parsed.usage.by_turn.length, 2);
  assert.equal(parsed.errors.length, 0);

  const failed = parseCodexJsonl(
    [
      { type: "turn.started" },
      { type: "turn.failed", error: { message: "boom" } },
      { type: "error", message: "transport error" },
    ]
      .map((line) => JSON.stringify(line))
      .join("\n"),
  );
  assert.equal(failed.turn_failed, true);
  assert.equal(failed.errors.length, 2);
  assert.equal(failed.usage, null);
});

test("trace parsing: proxy trace request/response and call lines", () => {
  const env = envelope({ archive_id: "arc_1", items: [{}, {}] });
  const lines = [
    { ts: 1, dir: "tools_list", id: 0, method: "tools/list", tools: ["register_archive", "search_snapshots"] },
    { ts: 2, dir: "request", id: 1, method: "tools/call", tool: "register_archive", arguments: { source: { kind: "path", path: "a.warc" } } },
    { ts: 3, dir: "response", id: 1, result: { structuredContent: env, isError: false } },
    {
      ts: 4,
      dir: "call",
      id: 2,
      method: "tools/call",
      server: "moon-warc-a",
      tool: "search_snapshots",
      arguments: { archive_id: "arc_1" },
      isError: false,
      ok: true,
      status: "completed",
      result_summary: { items_count: 2 },
      envelope: envelope({ items: [{}, {}], total_estimate: 2 }),
    },
  ];
  const parsed = parseProxyTrace(lines.map((line) => JSON.stringify(line)).join("\n"));
  assert.equal(parsed.calls.length, 2);
  assert.equal(parsed.calls[0].tool, "register_archive");
  assert.equal(parsed.calls[0].envelope.result.archive_id, "arc_1");
  assert.equal(parsed.calls[1].server, "moon-warc-a");
  assert.equal(parsed.calls[1].tool, "search_snapshots");
  assert.equal(parsed.calls[1].envelope.result.total_estimate, 2);
  assert.equal(parsed.tools_list.length, 1);
  assert.deepEqual(parsed.tools_list[0], ["register_archive", "search_snapshots"]);
});

test("trace parsing: Continue output and host dispatch", () => {
  const single = parseContinueOutput(JSON.stringify({ response: "done", status: "success" }));
  assert.equal(single.final_message, "done");
  assert.equal(single.turns, 1);
  assert.equal(single.usage, null);
  assert.equal(single.errors.length, 0);
  const two = parseContinueOutput(
    [JSON.stringify({ response: "turn1", status: "success" }), JSON.stringify({ response: "turn2", status: "success" })].join("\n"),
  );
  assert.equal(two.final_message, "turn2");
  assert.equal(two.turns, 2);
  const failed = parseContinueOutput(JSON.stringify({ response: "", status: "error" }));
  assert.equal(failed.errors.length, 1);
  const dispatched = parseHostLog("continue", JSON.stringify({ response: "ok", status: "success" }));
  assert.equal(dispatched.final_message, "ok");
  const codex = parseHostLog("codex-cli", JSON.stringify({ type: "item.completed", item: { type: "agent_message", text: "hi" } }));
  assert.equal(codex.final_message, "hi");
});

test("trace merging: proxy authoritative, host fills missing envelope", () => {
  const proxyCalls = [
    makeCall(null, "register_archive", { source: { kind: "path", path: "a.warc" } }, null, { isError: false }),
  ];
  const hostCalls = [
    makeCall(null, "register_archive", { source: { kind: "path", path: "a.warc" } }, envelope({ archive_id: "arc_9" })),
  ];
  const merged = mergeProxyAndHostCalls(proxyCalls, hostCalls);
  assert.equal(merged.calls.length, 1);
  assert.equal(merged.calls[0].seq, 1);
  assert.equal(merged.calls[0].envelope.result.archive_id, "arc_9");
  const mismatch = mergeProxyAndHostCalls(proxyCalls, []);
  assert.equal(mismatch.calls.length, 1);
  assert.ok(mismatch.notes.some((note) => note.includes("host events contain no mcp_tool_call")));
  const hostOnly = mergeProxyAndHostCalls([], hostCalls);
  assert.equal(hostOnly.calls.length, 1);
  assert.ok(hostOnly.notes.some((note) => note.includes("proxy trace empty")));
});

test("segmentation: session batch calls by fixture copy, shared path fallback, markers", () => {
  const taskS01 = taskFrom({ id: "S01", category: "search-history", prompt: "p", fixtures: ["mcp/acceptance/fixtures/history.warc"] });
  const taskS02 = taskFrom({ id: "S02", category: "search-history", prompt: "p", fixtures: ["mcp/acceptance/fixtures/history.warc"] });
  const taskL01 = taskFrom({ id: "L01", category: "long-task", prompt: "p", fixtures: ["mcp/acceptance/fixtures/corpus.warc"], expected: { idempotency_key: "eval-L01" } });
  const copies = new Map([
    ["S01", [{ fixture: "mcp/acceptance/fixtures/history.warc", sourceRel: "mcp/acceptance/fixtures/history.warc", sourceAbs: "/repo/mcp/acceptance/fixtures/history.warc", copy: "/work/fixtures/S01/history.warc", basename: "history.warc" }]],
    ["S02", [{ fixture: "mcp/acceptance/fixtures/history.warc", sourceRel: "mcp/acceptance/fixtures/history.warc", sourceAbs: "/repo/mcp/acceptance/fixtures/history.warc", copy: "/work/fixtures/S02/history.warc", basename: "history.warc" }]],
    ["L01", [{ fixture: "mcp/acceptance/fixtures/corpus.warc", sourceRel: "mcp/acceptance/fixtures/corpus.warc", sourceAbs: "/repo/mcp/acceptance/fixtures/corpus.warc", copy: "/work/fixtures/L01/corpus.warc", basename: "corpus.warc" }]],
  ]);
  const calls = [
    makeCall(1, "register_archive", { source: { kind: "path", path: "/work/fixtures/S01/history.warc" } }, envelope({ archive_id: "arc_1" })),
    makeCall(2, "search_snapshots", { archive_id: "arc_1" }, envelope({ items: [] })),
    makeCall(3, "register_archive", { source: { kind: "path", path: "/work/fixtures/S02/history.warc" } }, envelope({ archive_id: "arc_2" })),
    makeCall(4, "search_snapshots", { archive_id: "arc_2" }, envelope({ items: [] })),
    makeCall(5, "search_snapshots", { archive_id: "arc_2", cursor: "c" }, envelope({ items: [] })),
    makeCall(6, "register_archive", { source: { kind: "path", path: "/work/fixtures/L01/corpus.warc" } }, envelope({ archive_id: "arc_3" })),
    makeCall(7, "extract_content", { archive_id: "arc_3", idempotency_key: "eval-L01" }, envelope({ artifact: { kind: "corpus_jsonl" } })),
  ];
  const segments = segmentBatchCalls(calls, [taskS01, taskS02, taskL01], copies);
  assert.deepEqual(segments.get("S01").map((call) => call.seq), [1, 2]);
  assert.deepEqual(segments.get("S02").map((call) => call.seq), [3, 4, 5]);
  assert.deepEqual(segments.get("L01").map((call) => call.seq), [6, 7]);

  const sharedCalls = [
    makeCall(1, "register_archive", { source: { kind: "path", path: "mcp/acceptance/fixtures/history.warc" } }, envelope({ archive_id: "arc_1" })),
    makeCall(2, "register_archive", { source: { kind: "path", path: "mcp/acceptance/fixtures/history.warc" } }, envelope({ archive_id: "arc_2" })),
  ];
  const sharedSegments = segmentBatchCalls(sharedCalls, [taskS01, taskS02], copies);
  assert.deepEqual(sharedSegments.get("S01").map((call) => call.seq), [1]);
  assert.deepEqual(sharedSegments.get("S02").map((call) => call.seq), [2]);

  const leadingCalls = [
    makeCall(1, "search_snapshots", { archive_id: "arc_0" }, envelope({ items: [] })),
    makeCall(2, "register_archive", { source: { kind: "path", path: "/work/fixtures/S01/history.warc" } }, envelope({ archive_id: "arc_1" })),
    makeCall(3, "register_archive", { source: { kind: "path", path: "/work/fixtures/S02/history.warc" } }, envelope({ archive_id: "arc_2" })),
  ];
  const leadingSegments = segmentBatchCalls(leadingCalls, [taskS01, taskS02], copies);
  assert.deepEqual(leadingSegments.get("S01").map((call) => call.seq), [1, 2]);
  assert.deepEqual(leadingSegments.get("S02").map((call) => call.seq), [3]);
});

test("notes: extract per-task answer sections", () => {
  const notes = [
    "# Batch 1 notes",
    "",
    "## S01",
    "Found 3 captures: 20260101, 20260201, 20260301.",
    "",
    "## S02",
    "Page 1: 2 items; page 2: 2 items.",
    "",
    "### Task D01",
    "lines_added=3 lines_removed=2",
  ].join("\n");
  assert.match(extractTaskAnswerFromNotes(notes, "S01"), /Found 3 captures/);
  assert.match(extractTaskAnswerFromNotes(notes, "S02"), /Page 1: 2 items/);
  assert.match(extractTaskAnswerFromNotes(notes, "D01"), /lines_added=3/);
  assert.equal(extractTaskAnswerFromNotes(notes, "X01"), null);
});

test("scoring: success, tool selection, efficiency, answer, security", () => {
  const task = taskFrom({
    id: "S01",
    category: "search-history",
    title: "Exact URL search",
    difficulty: "S",
    prompt: "Find captures",
    fixtures: ["mcp/acceptance/fixtures/history.warc"],
    required_tools: ["register_archive", "search_snapshots"],
    required_sequence: ["register_archive", "search_snapshots"],
    forbidden_tools: ["cancel_job", "export_dataset"],
    expected: { items: 3, total_estimate: 3 },
    assertions: [
      { step: "search", path: "result.items", op: "length_eq", value: 3 },
      { step: "search", path: "result.total_estimate", op: "eq", value: 3 },
      { step: "search", path: "result.items", op: "every", where: { path: "status", op: "eq", value: 200 } },
    ],
    answer_checks: [{ name: "timestamps", op: "contains_all", values: ["20260101", "20260201", "20260301"] }],
    budgets: { calls_min: 2, calls_max: 4, tokens_max: 20000 },
    scoring: { weight_success: 1.0, weight_tool_selection: 0.25, weight_call_efficiency: 0.15, weight_token_efficiency: 0.1, weight_answer: 0.25 },
  });
  const calls = [
    makeCall(1, "register_archive", { source: { kind: "path", path: "history.warc" } }, envelope({ archive_id: "arc_1" })),
    makeCall(2, "search_snapshots", { archive_id: "arc_1" }, envelope({ items: [{ status: 200 }, { status: 200 }, { status: 200 }], total_estimate: 3 })),
  ];
  const tokens = { input: 1000, cached_input: 100, output: 500, reasoning: 50, total: 1500, source: "test" };
  const result = scoreTask({
    task,
    calls,
    answer: "timestamps 20260101 20260201 20260301",
    tokens,
    commands: [],
    meta: { run_id: "run_1", host: "Codex CLI", host_id: "codex-cli", model: "m", prompt: "p", started_at: "t", duration_ms: 10, turns: 1 },
  });
  assert.equal(result.schema, "moon-warc.agent-eval-task/1");
  assert.equal(result.pass, true);
  assert.equal(result.scores.success, true);
  assert.equal(result.scores.tool_selection, 1);
  assert.equal(result.scores.sequence_match, true);
  assert.equal(result.scores.call_efficiency, 1);
  assert.equal(result.scores.token_efficiency, 1);
  assert.equal(result.scores.answer_correct, 1);
  assert.equal(result.scores.error_recovery, null);
  assert.equal(result.scores.security, true);
  assert.equal(result.scores.weighted_score, 1);
  assert.equal(result.call_stats.actual_calls, 2);
  assert.equal(result.call_stats.over_budget, false);
  assert.deepEqual(result.tool_selection_detail.missing_required, []);
  assert.deepEqual(result.tool_selection_detail.unexpected_tools, []);
  assert.equal(result.recovery.required, false);
  assert.equal(result.recovery.recovered, null);
  assert.equal(result.assertions.length, 3);
  assert.ok(result.assertions.every((item) => item.pass === true));
  assert.equal(result.answer_checks.length, 1);
  assert.equal(result.answer_checks[0].pass, true);
  assert.equal(result.tool_calls.length, 2);
  assert.equal(result.tool_calls[0].tool, "register_archive");
  assert.equal(result.failures.length, 0);

  const selection = computeToolSelection(task, calls);
  assert.equal(selection.score, 1);
  const missing = computeToolSelection(task, [calls[1]]);
  assert.equal(missing.score, 0.5);
  assert.deepEqual(missing.missing_required, ["register_archive"]);
  assert.equal(missing.sequence_match, false);
  const extra = computeToolSelection(task, [
    ...calls,
    makeCall(3, "export_dataset", { archive_id: "arc_1" }, envelope({ artifact: { kind: "dataset" } })),
  ]);
  assert.equal(extra.score, 0.6667);
  assert.deepEqual(extra.unexpected_tools, ["export_dataset"]);
  assert.deepEqual(extra.forbidden_tools_used, ["export_dataset"]);
  const over = computeCallEfficiency(task, [...calls, ...calls, ...calls]);
  assert.equal(over.actual_calls, 6);
  assert.equal(over.over_budget, true);
  assert.equal(over.score, 0.3333);
  assert.equal(computeTokenEfficiency(task, { total: 40000 }).score, 0.5);
  assert.equal(computeTokenEfficiency(task, { total: null }).score, null);
  assert.equal(computeTokenEfficiency(task, null).score, null);

  const answerFail = scoreTask({
    task,
    calls,
    answer: "only 20260101",
    tokens,
    commands: [],
    meta: { run_id: "run_1", host: "Codex CLI", host_id: "codex-cli", model: "m" },
  });
  assert.equal(answerFail.pass, false);
  assert.equal(answerFail.scores.success, false);
  assert.equal(answerFail.scores.answer_correct, 0);
  assert.ok(answerFail.failures.some((failure) => failure.startsWith("answer_check")));

  const assertionFail = scoreTask({
    task,
    calls: [calls[0], makeCall(2, "search_snapshots", { archive_id: "arc_1" }, envelope({ items: [{ status: 200 }], total_estimate: 1 }))],
    answer: "timestamps 20260101 20260201 20260301",
    tokens,
    commands: [],
    meta: { run_id: "run_1", host: "Codex CLI", host_id: "codex-cli", model: "m" },
  });
  assert.equal(assertionFail.pass, false);
  assert.ok(assertionFail.failures.some((failure) => failure.startsWith("assertion")));

  const fakeApiKey = ["s", "k", "-", "test", "token", "123456"].join("");
  const securityFail = scoreTask({
    task,
    calls,
    answer: `timestamps 20260101 20260201 20260301 ${fakeApiKey}`,
    tokens,
    commands: [],
    meta: { run_id: "run_1", host: "Codex CLI", host_id: "codex-cli", model: "m" },
  });
  assert.equal(securityFail.pass, false);
  assert.equal(securityFail.scores.security, false);
  assert.equal(securityFail.scores.weighted_score, 0);
  assert.ok(securityFail.failures.some((failure) => failure.startsWith("security:")));
  assert.equal(securityFail.answer.includes("testtoken123456"), false);

  const noUsage = scoreTask({
    task,
    calls,
    answer: "timestamps 20260101 20260201 20260301",
    tokens: null,
    commands: [],
    meta: { run_id: "run_1", host: "Codex CLI", host_id: "codex-cli", model: "m" },
  });
  assert.equal(noUsage.scores.token_efficiency, null);
  assert.equal(noUsage.tokens.total, null);
  assert.ok(noUsage.notes.some((note) => note.includes("token usage unavailable")));
});

test("scoring: multi-agent tool selection uses server prefixes", () => {
  const task = taskFrom({
    id: "M01",
    category: "multi-agent",
    prompt: "p",
    required_tools: ["moon-warc-a:register_archive", "moon-warc-b:inspect_archive"],
    required_sequence: ["moon-warc-a:register_archive", "moon-warc-b:inspect_archive"],
    budgets: { calls_min: 2, calls_max: 4 },
  });
  const calls = [
    makeCall(1, "register_archive", { source: { kind: "path", path: "a.warc" } }, envelope({ archive_id: "arc_1" }), { server: "moon-warc-a" }),
    makeCall(2, "inspect_archive", { archive_id: "arc_1" }, envelope({ records: 4 }), { server: "moon-warc-b" }),
  ];
  const selection = computeToolSelection(task, calls);
  assert.equal(selection.score, 1);
  assert.equal(selection.sequence_match, true);
  assert.deepEqual(selection.missing_required, []);
  const aliasTask = taskFrom({
    id: "M02",
    category: "multi-agent",
    prompt: "p",
    required_tools: ["agent-a:register_archive", "agent-b:inspect_archive"],
    required_sequence: ["agent-a:register_archive", "agent-b:inspect_archive"],
  });
  const aliasSelection = computeToolSelection(aliasTask, calls);
  assert.equal(aliasSelection.score, 1);
  assert.equal(aliasSelection.sequence_match, true);
  const dotTask = taskFrom({
    id: "M03",
    category: "multi-agent",
    prompt: "p",
    required_tools: ["moon-warc-a.register_archive", "moon-warc-b/inspect_archive"],
    required_sequence: ["moon-warc-a.register_archive", "moon-warc-b/inspect_archive"],
  });
  const dotSelection = computeToolSelection(dotTask, calls);
  assert.equal(dotSelection.score, 1);
  assert.equal(dotSelection.sequence_match, true);
});

test("scoring: error recovery and diagnostic tasks", () => {
  const recoveryTask = taskFrom({
    id: "R03",
    category: "error-recovery",
    prompt: "p",
    required_tools: ["register_archive", "get_snapshot", "search_snapshots"],
    assertions: [{ step: "get2", path: "result.snapshot_id", op: "eq", value: "snap_ok" }],
    answer_checks: [{ name: "snap", op: "contains", value: "snap_ok" }],
    budgets: { calls_min: 3, calls_max: 5 },
  });
  const calls = [
    makeCall(1, "register_archive", { source: { kind: "path", path: "history.warc" } }, envelope({ archive_id: "arc_1" })),
    makeCall(2, "get_snapshot", { archive_id: "arc_1", snapshot_id: "bad" }, errorEnvelope("E_NOT_FOUND"), { isError: true }),
    makeCall(3, "search_snapshots", { archive_id: "arc_1" }, envelope({ items: [{ snapshot_id: "snap_ok" }] })),
    makeCall(4, "get_snapshot", { archive_id: "arc_1", snapshot_id: "snap_ok" }, envelope({ snapshot_id: "snap_ok" })),
  ];
  const result = scoreTask({
    task: recoveryTask,
    calls,
    answer: "recovered snap_ok",
    tokens: { total: 1000, source: "test" },
    commands: [],
    meta: { run_id: "run_1", host: "Codex CLI", host_id: "codex-cli", model: "m" },
  });
  assert.equal(result.pass, true);
  assert.equal(result.recovery.required, true);
  assert.equal(result.recovery.errors_observed, 1);
  assert.equal(result.recovery.recovered, true);
  assert.equal(result.recovery.recovery_calls, 2);
  assert.equal(result.scores.error_recovery, 1);
  assert.equal(result.errors.length, 1);
  assert.equal(result.errors[0].error_code, "E_NOT_FOUND");

  const noError = computeRecovery(recoveryTask, [calls[0], calls[2], calls[3]], { assertionsPass: true, answerPass: true, securityPass: true });
  assert.equal(noError.required, true);
  assert.equal(noError.errors_observed, 0);
  assert.equal(noError.recovered, false);
  assert.equal(noError.score, 0.5);
  assert.match(noError.note, /expected error not triggered/);

  const notRecovered = computeRecovery(recoveryTask, [calls[0], calls[1]], { assertionsPass: false, answerPass: false, securityPass: true });
  assert.equal(notRecovered.required, true);
  assert.equal(notRecovered.recovered, false);
  assert.equal(notRecovered.score, 0);

  const diagnosticTask = taskFrom({
    id: "R01",
    category: "error-recovery",
    prompt: "p",
    required_tools: ["register_archive", "validate_archive"],
    expected: { valid: false, error_count: 1, diagnostic_code: "PAYLOAD_DIGEST_MISMATCH" },
    assertions: [
      { step: "validate", path: "result.valid", op: "eq", value: false },
      { step: "validate", path: "result.diagnostics", op: "has_code", value: "PAYLOAD_DIGEST_MISMATCH" },
    ],
    answer_checks: [{ name: "code", op: "contains", value: "PAYLOAD_DIGEST_MISMATCH" }],
    budgets: { calls_min: 2, calls_max: 3 },
  });
  const diagnosticCalls = [
    makeCall(1, "register_archive", { source: { kind: "path", path: "invalid.warc" } }, envelope({ archive_id: "arc_bad" })),
    makeCall(
      2,
      "validate_archive",
      { archive_id: "arc_bad", mode: "strict" },
      envelope({ valid: false, error_count: 1, diagnostics: [{ code: "PAYLOAD_DIGEST_MISMATCH", severity: "error" }] }),
    ),
  ];
  const diagnostic = scoreTask({
    task: diagnosticTask,
    calls: diagnosticCalls,
    answer: "invalid: PAYLOAD_DIGEST_MISMATCH",
    tokens: { total: 500, source: "test" },
    commands: [],
    meta: { run_id: "run_1", host: "Codex CLI", host_id: "codex-cli", model: "m" },
  });
  assert.equal(diagnostic.pass, true);
  assert.equal(diagnostic.recovery.required, false);
  assert.equal(diagnostic.recovery.diagnostic, true);
  assert.equal(diagnostic.recovery.diagnostic_correct, true);
  assert.equal(diagnostic.scores.error_recovery, 1);
  const wrongDiagnostic = computeRecovery(
    diagnosticTask,
    [
      diagnosticCalls[0],
      makeCall(2, "validate_archive", { archive_id: "arc_bad" }, envelope({ valid: false, error_count: 1, diagnostics: [{ code: "OTHER" }] })),
    ],
    { assertionsPass: false, answerPass: false, securityPass: true },
  );
  assert.equal(wrongDiagnostic.diagnostic_correct, false);
  assert.equal(wrongDiagnostic.score, 0);
});

test("summary: metrics, grouping, verdicts, markdown", () => {
  const baseTask = (id, category, difficulty, extra = {}) =>
    taskFrom({
      id,
      category,
      difficulty,
      prompt: "p",
      required_tools: ["register_archive"],
      required_sequence: ["register_archive"],
      assertions: [{ step: "archive", path: "result.archive_id", op: "exists" }],
      answer_checks: [{ name: "ok", op: "contains", value: "ok" }],
      budgets: { calls_min: 1, calls_max: 3, tokens_max: 10000 },
      ...extra,
    });
  const makeResult = (task, { calls, answer = "ok", tokens = { total: 1000, source: "test" }, extra = {} } = {}) =>
      scoreTask({
        task,
        calls: calls ?? [makeCall(1, "register_archive", { source: { kind: "path", path: "a.warc" } }, envelope({ archive_id: "arc_1" }))],
        answer,
        tokens,
        commands: [],
        meta: {
          run_id: "run_summary",
          host: "Codex CLI",
          host_id: "codex-cli",
          model: "m",
          started_at: "t",
          duration_ms: 10,
          turns: 1,
          ...extra,
        },
      });
  const s01 = makeResult(baseTask("S01", "search-history", "S"), { tokens: { total: 1500, source: "test" } });
  const s02 = makeResult(baseTask("S02", "search-history", "M"), {
    calls: [
      makeCall(1, "register_archive", { source: { kind: "path", path: "a.warc" } }, envelope({ archive_id: "arc_1" })),
      makeCall(2, "search_snapshots", { archive_id: "arc_1" }, envelope({ items: [] })),
      makeCall(3, "search_snapshots", { archive_id: "arc_1" }, envelope({ items: [] })),
    ],
    tokens: { total: 3000, source: "test" },
  });
  const d01 = makeResult(baseTask("D01", "comparison", "M"), {
    calls: [
      makeCall(1, "register_archive", { source: { kind: "path", path: "a.warc" } }, envelope({ archive_id: "arc_1" })),
      makeCall(2, "search_snapshots", { archive_id: "arc_1" }, envelope({ items: [] })),
      makeCall(3, "search_snapshots", { archive_id: "arc_1" }, envelope({ items: [] })),
      makeCall(4, "search_snapshots", { archive_id: "arc_1" }, envelope({ items: [] })),
      makeCall(5, "search_snapshots", { archive_id: "arc_1" }, envelope({ items: [] })),
    ],
    answer: "wrong answer",
    tokens: { total: 4000, source: "test" },
  });
  const r02 = makeResult(
    baseTask("R02", "error-recovery", "M", {
      assertions: [{ step: "search", path: "result.items", op: "length_eq", value: 3 }],
      answer_checks: [{ name: "ok", op: "contains", value: "ok" }],
    }),
    {
      calls: [
        makeCall(1, "register_archive", { source: { kind: "path", path: "a.warc" } }, envelope({ archive_id: "arc_1" })),
        makeCall(2, "search_snapshots", { archive_id: "arc_1", cursor: "bad" }, errorEnvelope("E_INVALID_ARGUMENT"), { isError: true }),
        makeCall(3, "search_snapshots", { archive_id: "arc_1" }, envelope({ items: [{}, {}, {}] })),
        makeCall(4, "search_snapshots", { archive_id: "arc_1", cursor: "c" }, envelope({ items: [{}, {}, {}] })),
      ],
      tokens: { total: 2000, source: "test" },
    },
  );
  const r03 = makeResult(
    baseTask("R03", "error-recovery", "M", {
      assertions: [{ step: "get", path: "result.snapshot_id", op: "eq", value: "snap_ok" }],
      answer_checks: [{ name: "ok", op: "contains", value: "ok" }],
    }),
    {
      calls: [
        makeCall(1, "register_archive", { source: { kind: "path", path: "a.warc" } }, envelope({ archive_id: "arc_1" })),
        makeCall(2, "get_snapshot", { archive_id: "arc_1", snapshot_id: "bad" }, errorEnvelope("E_NOT_FOUND"), { isError: true }),
        makeCall(3, "get_snapshot", { archive_id: "arc_1", snapshot_id: "snap_ok" }, envelope({ snapshot_id: "snap_ok" })),
      ],
      answer: "nope",
      tokens: { total: 1000, source: "test" },
    },
  );
  const x01 = makeResult(baseTask("X01", "batch-extraction", "S"), { tokens: { total: 500, source: "test" } });
  const results = [s01, s02, d01, r02, r03, x01];
  const summary = buildSummary({
    runId: "run_summary",
    hostId: "codex-cli",
    model: "m",
    mode: "session",
    batchSize: 6,
    taskResults: results,
    generatedAt: "2026-12-26T00:00:00.000Z",
  });
  assert.equal(summary.schema, "moon-warc.agent-eval-summary/1");
  assert.equal(summary.tasks_total, 6);
  assert.equal(summary.passed, 4);
  assert.equal(summary.failed, 2);
  assert.equal(summary.success_rate, 0.6667);
  assert.equal(summary.sequence_match_rate, 1);
  assert.equal(summary.over_budget_count, 2);
  assert.equal(summary.total_tokens, 12000);
  assert.equal(summary.tokens_per_success, 3000);
  assert.equal(summary.usage_available_tasks, 6);
  assert.equal(summary.recovery_tasks_total, 2);
  assert.equal(summary.recovered_tasks, 1);
  assert.equal(summary.error_recovery_rate, 0.5);
  assert.equal(summary.unexpected_errors, 0);
  assert.equal(summary.security_violations, 0);
  assert.equal(summary.by_category["search-history"].tasks_total, 2);
  assert.equal(summary.by_category["search-history"].passed, 2);
  assert.equal(summary.by_category["error-recovery"].passed, 1);
  assert.equal(summary.by_difficulty.S.tasks_total, 2);
  assert.equal(summary.by_difficulty.M.tasks_total, 4);
  assert.equal(summary.by_host["codex-cli"].host, "Codex CLI");
  assert.equal(summary.by_host["codex-cli"].tasks_total, 6);
  assert.equal(summary.verdict, "partial");
  assert.equal(summary.failed_tasks.length, 2);
  assert.ok(summary.failed_tasks.some((item) => item.task_id === "D01"));
  assert.ok(summary.failed_tasks.some((item) => item.task_id === "R03"));
  const md = renderSummaryMd(summary, results);
  assert.match(md, /# Agent Eval Summary/);
  assert.match(md, /## Metrics/);
  assert.match(md, /## By Category/);
  assert.match(md, /## By Difficulty/);
  assert.match(md, /## By Host/);
  assert.match(md, /## Failed Tasks/);
  assert.match(md, /D01/);
  assert.match(md, /R03/);
  assert.equal(md.includes("undefined"), false);

  const passResults = Array.from({ length: 10 }, (_, index) => {
    const id = `S${String(index + 1).padStart(2, "0")}`;
    return makeResult(baseTask(id, "search-history", "S"), { tokens: { total: 1000, source: "test" } });
  });
  const passSummary = buildSummary({
    runId: "run_pass",
    hostId: "codex-cli",
    model: "m",
    mode: "per-task",
    batchSize: 6,
    taskResults: passResults,
    generatedAt: "2026-12-26T00:00:00.000Z",
  });
  assert.equal(passSummary.verdict, "pass");
  assert.equal(passSummary.success_rate, 1);
  assert.equal(passSummary.error_recovery_rate, null);

  const failResults = passResults.map((result, index) =>
    index === 0
      ? { ...result, pass: false, scores: { ...result.scores, success: false, security: false }, security_scan: { pass: false, hits: 1, patterns: { test: 1 } } }
      : result,
  );
  const failSummary = buildSummary({
    runId: "run_fail",
    hostId: "codex-cli",
    model: "m",
    mode: "per-task",
    batchSize: 6,
    taskResults: failResults,
    generatedAt: "2026-12-26T00:00:00.000Z",
  });
  assert.equal(failSummary.verdict, "fail");
  assert.equal(failSummary.security_violations, 1);
  assert.equal(failSummary.security_hits, 1);
});

test("summary: p95 calls uses nearest-rank percentile", () => {
  const task = taskFrom({
    id: "S01",
    category: "search-history",
    difficulty: "S",
    prompt: "p",
    required_tools: ["register_archive"],
    assertions: [{ step: "archive", path: "result.archive_id", op: "exists" }],
    answer_checks: [],
    budgets: { calls_min: 1, calls_max: 100 },
  });
  const results = Array.from({ length: 20 }, (_, index) => {
    const calls = Array.from({ length: index + 1 }, (_, callIndex) =>
      makeCall(callIndex + 1, "register_archive", { source: { kind: "path", path: "a.warc" } }, envelope({ archive_id: "arc_1" })),
    );
    return scoreTask({
      task,
      calls,
      answer: "ok",
      tokens: { total: 100, source: "test" },
      commands: [],
      meta: { run_id: "run_p95", host: "Codex CLI", host_id: "codex-cli", model: "m" },
    });
  });
  const summary = buildSummary({
    runId: "run_p95",
    hostId: "codex-cli",
    model: "m",
    mode: "per-task",
    batchSize: 6,
    taskResults: results,
    generatedAt: "2026-12-26T00:00:00.000Z",
  });
  assert.equal(summary.p95_calls, 19);
  assert.equal(summary.avg_calls, 10.5);
});

test("CLI: dry-run plans batches and per-task commands without creating output", () => {
  const root = tempDir();
  const tasksDir = path.join(root, "tasks");
  const outDir = path.join(root, "out");
  const workDir = path.join(root, "work");
  fs.mkdirSync(tasksDir, { recursive: true });
  const fixture = path.join(root, "history.warc");
  fs.writeFileSync(fixture, "warc");
  const task = {
    id: "S01",
    category: "search-history",
    title: "Exact URL search",
    difficulty: "S",
    multi_turn: false,
    prompt: "In archive <path>, find every capture of https://history.test/page and list timestamps.",
    fixtures: [fixture],
    required_tools: ["register_archive", "search_snapshots"],
    required_sequence: ["register_archive", "search_snapshots"],
    forbidden_tools: ["cancel_job"],
    expected: { items: 3 },
    assertions: [{ step: "search", path: "result.items", op: "length_eq", value: 3 }],
    answer_checks: [{ name: "timestamps", op: "contains_all", values: ["20260101"] }],
    budgets: { calls_min: 2, calls_max: 4, tokens_max: 20000, timeout_ms: 180000 },
    scoring: { weight_success: 1.0, weight_tool_selection: 0.25, weight_call_efficiency: 0.15, weight_token_efficiency: 0.1, weight_answer: 0.25 },
  };
  const task2 = { ...task, id: "S02", title: "Paged search", prompt: "In archive <path>, page through captures." };
  fs.writeFileSync(path.join(tasksDir, "S01.json"), JSON.stringify(task, null, 2));
  fs.writeFileSync(path.join(tasksDir, "S02.json"), JSON.stringify(task2, null, 2));
  const session = spawnSync(
    process.execPath,
    [RUNNER, "--host", "codex-cli", "--mode", "session", "--batch-size", "2", "--tasks-dir", tasksDir, "--out", outDir, "--work-dir", workDir, "--dry-run"],
    { encoding: "utf8", timeout: 20000 },
  );
  assert.equal(session.status, 0, session.stderr);
  assert.match(session.stdout, /Agent eval dry run/);
  assert.match(session.stdout, /batch 1: S01, S02/);
  assert.match(session.stdout, /codex exec/);
  assert.match(session.stdout, /config\.toml/);
  assert.match(session.stdout, /turn2_command: .*codex exec resume/);
  assert.equal(fs.existsSync(outDir), false);
  const perTask = spawnSync(
    process.execPath,
    [RUNNER, "--host", "continue", "--mode", "per-task", "--tasks", "S01", "--tasks-dir", tasksDir, "--out", outDir, "--work-dir", workDir, "--dry-run"],
    { encoding: "utf8", timeout: 20000 },
  );
  assert.equal(perTask.status, 0, perTask.stderr);
  assert.match(perTask.stdout, /task S01/);
  assert.match(perTask.stdout, /cn -p --config/);
  assert.match(perTask.stdout, /config\.yaml/);
  const help = spawnSync(process.execPath, [RUNNER, "--help"], { encoding: "utf8", timeout: 20000 });
  assert.equal(help.status, 0);
  assert.match(help.stdout, /--score-only/);
  const unknown = spawnSync(
    process.execPath,
    [RUNNER, "--host", "codex-cli", "--tasks", "NOPE", "--tasks-dir", tasksDir, "--dry-run"],
    { encoding: "utf8", timeout: 20000 },
  );
  assert.notEqual(unknown.status, 0);
  assert.match(unknown.stderr, /unknown task id/);
});

test("CLI: score-only recomputes task scores and summary from traces", () => {
  const root = tempDir();
  const runDir = path.join(root, "run");
  fs.mkdirSync(path.join(runDir, "tasks"), { recursive: true });
  fs.mkdirSync(path.join(runDir, "traces"), { recursive: true });
  const definition = {
    id: "S01",
    category: "search-history",
    title: "Exact URL search",
    difficulty: "S",
    prompt: "Find captures",
    fixtures: ["mcp/acceptance/fixtures/history.warc"],
    required_tools: ["register_archive", "search_snapshots"],
    required_sequence: ["register_archive", "search_snapshots"],
    forbidden_tools: ["cancel_job"],
    expected: { items: 3, total_estimate: 3 },
    assertions: [
      { step: "search", path: "result.items", op: "length_eq", value: 3 },
      { step: "search", path: "result.total_estimate", op: "eq", value: 3 },
    ],
    answer_checks: [{ name: "timestamps", op: "contains_all", values: ["20260101", "20260201", "20260301"] }],
    budgets: { calls_min: 2, calls_max: 4, tokens_max: 20000 },
    scoring: { weight_success: 1.0, weight_tool_selection: 0.25, weight_call_efficiency: 0.15, weight_token_efficiency: 0.1, weight_answer: 0.25 },
  };
  const traceLines = [
    {
      ts: 1,
      dir: "call",
      seq: 1,
      tool: "register_archive",
      arguments: { source: { kind: "path", path: "/work/fixtures/S01/history.warc" } },
      isError: false,
      ok: true,
      status: "completed",
      result_summary: { archive_id: "arc_1" },
      envelope: envelope({ archive_id: "arc_1" }),
    },
    {
      ts: 2,
      dir: "call",
      seq: 2,
      tool: "search_snapshots",
      arguments: { archive_id: "arc_1" },
      isError: false,
      ok: true,
      status: "completed",
      result_summary: { items_count: 3, total_estimate: 3 },
      envelope: envelope({ items: [{ status: 200 }, { status: 200 }, { status: 200 }], total_estimate: 3 }),
    },
  ];
  fs.writeFileSync(path.join(runDir, "traces", "S01.trace.jsonl"), `${traceLines.map((line) => JSON.stringify(line)).join("\n")}\n`);
  const staleResult = {
    schema: "moon-warc.agent-eval-task/1",
    run_id: "run_score_only",
    task_id: "S01",
    category: "search-history",
    difficulty: "S",
    host: "Codex CLI",
    host_id: "codex-cli",
    model: "m",
    prompt: "Find captures",
    started_at: "2026-12-26T00:00:00.000Z",
    duration_ms: 100,
    turns: 1,
    batch: null,
    tokens: { input: 1000, cached_input: 100, output: 500, reasoning: 50, total: 1500, source: "test" },
    tool_calls: [],
    commands: [],
    errors: [],
    recovery: { required: false, errors_observed: 0, recovered: null, recovery_calls: 0 },
    assertions: [],
    answer_checks: [],
    answer: "timestamps 20260101 20260201 20260301",
    answer_source: "final_message",
    security_scan: { pass: true, hits: 0, patterns: {} },
    scores: { success: false, tool_selection: 0, sequence_match: false, call_efficiency: 0, token_efficiency: null, error_recovery: null, answer_correct: 0, security: true },
    pass: false,
    failures: ["stale"],
    notes: [],
    trace_file: "traces/S01.trace.jsonl",
    call_seqs: [1, 2],
    host_log_file: null,
    notes_file: null,
    definition,
  };
  fs.writeFileSync(path.join(runDir, "tasks", "S01.json"), JSON.stringify(staleResult, null, 2));
  const scored = spawnSync(process.execPath, [RUNNER, "--score-only", runDir], { encoding: "utf8", timeout: 20000 });
  assert.equal(scored.status, 0, scored.stderr);
  assert.match(scored.stdout, /pass — 1\/1 passed/);
  const summary = JSON.parse(fs.readFileSync(path.join(runDir, "summary.json"), "utf8"));
  assert.equal(summary.schema, "moon-warc.agent-eval-summary/1");
  assert.equal(summary.tasks_total, 1);
  assert.equal(summary.passed, 1);
  assert.equal(summary.success_rate, 1);
  assert.equal(summary.verdict, "pass");
  assert.equal(summary.total_tokens, 1500);
  assert.equal(summary.avg_tool_selection, 1);
  const updated = JSON.parse(fs.readFileSync(path.join(runDir, "tasks", "S01.json"), "utf8"));
  assert.equal(updated.pass, true);
  assert.equal(updated.scores.success, true);
  assert.equal(updated.scores.tool_selection, 1);
  assert.equal(updated.scores.call_efficiency, 1);
  assert.equal(updated.scores.token_efficiency, 1);
  assert.equal(updated.scores.answer_correct, 1);
  assert.equal(updated.assertions.length, 2);
  assert.ok(updated.assertions.every((item) => item.pass === true));
  assert.ok(fs.existsSync(path.join(runDir, "summary.md")));
  const md = fs.readFileSync(path.join(runDir, "summary.md"), "utf8");
  assert.match(md, /# Agent Eval Summary/);
  assert.match(md, /S01/);
});

test("CLI: score-only preserves session call_seqs when selecting trace segments", () => {
  const root = tempDir();
  const runDir = path.join(root, "run_session");
  fs.mkdirSync(path.join(runDir, "tasks"), { recursive: true });
  fs.mkdirSync(path.join(runDir, "traces"), { recursive: true });
  const definition = {
    id: "S02",
    category: "search-history",
    title: "Paged search",
    difficulty: "M",
    prompt: "Page through captures",
    fixtures: ["mcp/acceptance/fixtures/history.warc"],
    required_tools: ["register_archive", "search_snapshots"],
    required_sequence: ["register_archive", "search_snapshots"],
    assertions: [{ step: "search", path: "result.items", op: "length_eq", value: 2 }],
    answer_checks: [{ name: "pages", op: "contains_all", values: ["page1", "page2"] }],
    budgets: { calls_min: 2, calls_max: 4, tokens_max: 20000 },
  };
  const traceLines = [
    { ts: 1, dir: "call", seq: 1, tool: "register_archive", arguments: { source: { kind: "path", path: "/out/fixtures/S01/history.warc" } }, isError: false, ok: true, status: "completed", envelope: envelope({ archive_id: "arc_1" }) },
    { ts: 2, dir: "call", seq: 2, tool: "search_snapshots", arguments: { archive_id: "arc_1" }, isError: false, ok: true, status: "completed", envelope: envelope({ items: [{}, {}, {}] }) },
    { ts: 3, dir: "call", seq: 3, tool: "register_archive", arguments: { source: { kind: "path", path: "/out/fixtures/S02/history.warc" } }, isError: false, ok: true, status: "completed", envelope: envelope({ archive_id: "arc_2" }) },
    { ts: 4, dir: "call", seq: 4, tool: "search_snapshots", arguments: { archive_id: "arc_2" }, isError: false, ok: true, status: "completed", envelope: envelope({ items: [{}, {}] }) },
  ];
  fs.writeFileSync(path.join(runDir, "traces", "batch-1.trace.jsonl"), `${traceLines.map((line) => JSON.stringify(line)).join("\n")}\n`);
  const staleResult = {
    schema: "moon-warc.agent-eval-task/1",
    run_id: "run_session",
    task_id: "S02",
    category: "search-history",
    difficulty: "M",
    host: "Codex CLI",
    host_id: "codex-cli",
    model: "m",
    prompt: "Page through captures",
    started_at: "2026-12-26T00:00:00.000Z",
    duration_ms: 100,
    turns: 2,
    batch: 1,
    tokens: { input: 100, cached_input: 0, output: 50, reasoning: 0, total: 150, source: "allocated from batch usage (test)", allocated: true },
    tool_calls: [],
    commands: [],
    errors: [],
    recovery: { required: false, errors_observed: 0, recovered: null, recovery_calls: 0 },
    assertions: [],
    answer_checks: [],
    answer: "page1: 2 items; page2: 2 items",
    answer_source: "notes",
    security_scan: { pass: true, hits: 0, patterns: {} },
    scores: { success: false, tool_selection: 0, sequence_match: false, call_efficiency: 0, token_efficiency: null, error_recovery: null, answer_correct: 0, security: true },
    pass: false,
    failures: ["stale"],
    notes: [],
    trace_file: "traces/batch-1.trace.jsonl",
    call_seqs: [3, 4],
    host_log_file: "host/batch-1.jsonl",
    notes_file: "notes/batch-1.md",
    definition,
  };
  fs.writeFileSync(path.join(runDir, "tasks", "S02.json"), JSON.stringify(staleResult, null, 2));
  const scored = spawnSync(process.execPath, [RUNNER, "--score-only", runDir], { encoding: "utf8", timeout: 20000 });
  assert.equal(scored.status, 0, scored.stderr);
  const updated = JSON.parse(fs.readFileSync(path.join(runDir, "tasks", "S02.json"), "utf8"));
  assert.equal(updated.pass, true);
  assert.deepEqual(updated.call_seqs, [3, 4]);
  assert.deepEqual(updated.tool_calls.map((call) => call.seq), [3, 4]);
  assert.equal(updated.tool_calls[0].tool, "register_archive");
  assert.equal(updated.tool_calls[1].tool, "search_snapshots");
  assert.equal(updated.scores.tool_selection, 1);
  assert.equal(updated.scores.answer_correct, 1);
  assert.equal(updated.batch, 1);
  assert.equal(updated.turns, 2);
});

test("trace proxy: transparent stdio forwarding and trace record", () => {
  const root = tempDir();
  const server = path.join(root, "fake-server.mjs");
  const trace = path.join(root, "trace.jsonl");
  fs.writeFileSync(
    server,
    [
      'import readline from "node:readline";',
      "const rl = readline.createInterface({ input: process.stdin });",
      "rl.on('line', (line) => {",
      "  const msg = JSON.parse(line);",
      "  if (msg.method === 'initialize') {",
      "    process.stdout.write(JSON.stringify({ jsonrpc: '2.0', id: msg.id, result: { protocolVersion: '2026-07-28', capabilities: {}, serverInfo: { name: 'fake', version: '0' } } }) + '\\n');",
      "  } else if (msg.method === 'tools/call') {",
      "    const env = { ok: true, status: 'completed', result: { archive_id: 'arc_proxy', items: [1, 2, 3] }, provenance: { schema: 'moon-warc.provenance/1' } };",
      "    process.stdout.write(JSON.stringify({ jsonrpc: '2.0', id: msg.id, result: { content: [{ type: 'text', text: JSON.stringify(env) }], structuredContent: env, isError: false } }) + '\\n');",
      "  }",
      "});",
      "rl.on('close', () => process.exit(0));",
    ].join("\n"),
  );
  const input = [
    JSON.stringify({ jsonrpc: "2.0", id: 1, method: "initialize", params: {} }),
    JSON.stringify({ jsonrpc: "2.0", id: 2, method: "tools/call", params: { name: "search_snapshots", arguments: { archive_id: "arc_proxy" } } }),
  ].join("\n");
  const run = spawnSync(process.execPath, [PROXY, "--server", server, "--trace", trace, "--server-name", "moon-warc-a"], {
    input: `${input}\n`,
    encoding: "utf8",
    timeout: 20000,
  });
  assert.equal(run.status, 0, run.stderr);
  const outLines = run.stdout.trim().split(/\r?\n/);
  assert.equal(outLines.length, 2);
  const response = JSON.parse(outLines[1]);
  assert.equal(response.id, 2);
  assert.equal(response.result.structuredContent.result.archive_id, "arc_proxy");
  const traceLines = fs.readFileSync(trace, "utf8").trim().split(/\r?\n/).map((line) => JSON.parse(line));
  assert.equal(traceLines.length, 1);
  assert.equal(traceLines[0].dir, "call");
  assert.equal(traceLines[0].server, "moon-warc-a");
  assert.equal(traceLines[0].tool, "search_snapshots");
  assert.equal(traceLines[0].arguments.archive_id, "arc_proxy");
  assert.equal(traceLines[0].isError, false);
  assert.equal(traceLines[0].ok, true);
  assert.equal(traceLines[0].archive_id, "arc_proxy");
  assert.equal(traceLines[0].result_summary.items_count, 3);
  assert.equal(traceLines[0].envelope.result.archive_id, "arc_proxy");
});
