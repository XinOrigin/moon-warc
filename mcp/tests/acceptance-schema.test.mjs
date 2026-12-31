import assert from "node:assert/strict";
import { readFileSync, readdirSync } from "node:fs";
import path from "node:path";
import { test } from "node:test";
import {
  TOOL_NAMES,
  dataSchemas,
  errorBodySchema,
  jobHandleSchema,
  makeResultSchema,
  provenanceSchema,
  warningSchema,
} from "../dist/result.js";
import { MCP_DIR } from "./helpers.mjs";

const TASKS_DIR = path.join(MCP_DIR, "acceptance", "tasks");
const SUITE_DIR = path.join(MCP_DIR, "acceptance", "suite");

const SUCCESS_KEYS = ["job", "ok", "provenance", "result", "status", "warnings"];
const ERROR_KEYS = ["error", "ok", "provenance"];

function loadJsonFiles(dir) {
  return readdirSync(dir)
    .filter((name) => name.endsWith(".json"))
    .sort()
    .map((name) => ({
      name,
      data: JSON.parse(readFileSync(path.join(dir, name), "utf8")),
    }));
}

const taskFiles = loadJsonFiles(TASKS_DIR);
const suiteFiles = loadJsonFiles(SUITE_DIR);
const recordedSteps = taskFiles.flatMap(({ name, data }) =>
  (data.steps ?? []).map((step, index) => ({ file: name, index, step })),
);

function issueStrings(error) {
  return error.issues.map((issue) => `${issue.path.join(".")}: ${issue.message}`);
}

function validateRecordedEnvelope(tool, envelope) {
  const issues = [];
  const keys = Object.keys(envelope).sort();
  if (envelope.ok === true) {
    if (JSON.stringify(keys) !== JSON.stringify(SUCCESS_KEYS)) {
      issues.push(`unexpected success envelope keys: ${keys.join(",")}`);
    }
    const warnings = warningSchema.array().safeParse(envelope.warnings);
    if (!warnings.success) {
      issues.push(...issueStrings(warnings.error).map((issue) => `warnings.${issue}`));
    }
    if (envelope.status === "completed") {
      if (envelope.job !== null) {
        issues.push("completed envelope must have job=null");
      }
      const result = dataSchemas[tool].safeParse(envelope.result);
      if (!result.success) {
        issues.push(...issueStrings(result.error).map((issue) => `result.${issue}`));
      }
    } else if (envelope.status === "accepted") {
      if (envelope.result !== null) {
        issues.push("accepted envelope must have result=null");
      }
      const job = jobHandleSchema.safeParse(envelope.job);
      if (!job.success) {
        issues.push(...issueStrings(job.error).map((issue) => `job.${issue}`));
      }
    } else {
      issues.push(`success envelope must have status completed or accepted, got ${envelope.status}`);
    }
  } else if (envelope.ok === false) {
    if (JSON.stringify(keys) !== JSON.stringify(ERROR_KEYS)) {
      issues.push(`unexpected error envelope keys: ${keys.join(",")}`);
    }
    const error = errorBodySchema.safeParse(envelope.error);
    if (!error.success) {
      issues.push(...issueStrings(error.error).map((issue) => `error.${issue}`));
    }
  } else {
    issues.push("envelope.ok must be boolean");
  }
  const provenance = provenanceSchema.safeParse(envelope.provenance);
  if (!provenance.success) {
    issues.push(...issueStrings(provenance.error).map((issue) => `provenance.${issue}`));
  }
  return issues;
}

// Recorded stdio evidence was captured at d73316b, before b85a721 added
// body.diff_mode to ComparisonReport. docs/mcp/tools.md requires diff_mode,
// so the schema stays strict; these pre-contract samples are the only
// recorded envelopes allowed to miss a single contract field.
function isLegacyCompareDiffMode(tool, envelope, issues) {
  return (
    tool === "compare_snapshots" &&
    envelope.ok === true &&
    envelope.status === "completed" &&
    envelope.result?.body !== null &&
    typeof envelope.result?.body === "object" &&
    !("diff_mode" in envelope.result.body) &&
    issues.length === 1 &&
    issues[0] === "result.body.diff_mode: Required"
  );
}

test("recorded acceptance envelopes validate against result schemas", () => {
  assert.ok(taskFiles.length > 0, "expected recorded acceptance task files");
  assert.ok(recordedSteps.length > 0, "expected recorded acceptance steps");
  const legacy = [];
  for (const { file, index, step } of recordedSteps) {
    assert.ok(TOOL_NAMES.includes(step.tool), `${file} step ${index}: unknown tool ${step.tool}`);
    assert.ok(
      step.envelope !== null && typeof step.envelope === "object",
      `${file} step ${index}: missing envelope`,
    );
    const issues = validateRecordedEnvelope(step.tool, step.envelope);
    if (isLegacyCompareDiffMode(step.tool, step.envelope, issues)) {
      legacy.push({ file, index, step });
      continue;
    }
    assert.deepEqual(issues, [], `${file} step ${index} (${step.tool}) failed schema validation`);
  }
  for (const { file, index, step } of legacy) {
    const body = step.envelope.result.body;
    const patched = {
      ...step.envelope.result,
      body: { ...body, diff_mode: body.mode === "metadata" ? null : "myers" },
    };
    const parsed = dataSchemas.compare_snapshots.safeParse(patched);
    assert.ok(
      parsed.success,
      `${file} step ${index}: adding diff_mode must satisfy compare_snapshots schema`,
    );
  }
});

test("recorded error envelopes validate against errorBodySchema", () => {
  const errorSteps = recordedSteps.filter(({ step }) => step.envelope?.ok === false);
  assert.ok(errorSteps.length > 0, "expected recorded error envelopes");
  for (const { file, index, step } of errorSteps) {
    const parsed = errorBodySchema.safeParse(step.envelope.error);
    if (!parsed.success) {
      assert.fail(`${file} step ${index}: ${issueStrings(parsed.error).join("; ")}`);
    }
  }
});

test("recorded accepted envelopes carry a valid job handle", () => {
  const acceptedSteps = recordedSteps.filter(
    ({ step }) => step.envelope?.ok === true && step.envelope.status === "accepted",
  );
  assert.ok(acceptedSteps.length > 0, "expected recorded accepted envelopes");
  for (const { file, index, step } of acceptedSteps) {
    assert.equal(step.envelope.result, null, `${file} step ${index}: accepted result must be null`);
    const parsed = jobHandleSchema.safeParse(step.envelope.job);
    if (!parsed.success) {
      assert.fail(`${file} step ${index}: ${issueStrings(parsed.error).join("; ")}`);
    }
  }
});

test("makeResultSchema accepts recorded envelopes", () => {
  for (const { file, index, step } of recordedSteps) {
    const parsed = makeResultSchema(step.tool, dataSchemas[step.tool]).safeParse(step.envelope);
    if (parsed.success) {
      continue;
    }
    const issues = issueStrings(parsed.error);
    assert.ok(
      isLegacyCompareDiffMode(step.tool, step.envelope, issues),
      `${file} step ${index} (${step.tool}): ${issues.join("; ")}`,
    );
  }
});

test("compare_snapshots schema requires diff_mode per contract", () => {
  const sample = recordedSteps.find(
    ({ step }) =>
      step.tool === "compare_snapshots" &&
      step.envelope?.ok === true &&
      step.envelope.status === "completed",
  );
  assert.ok(sample, "expected a recorded compare_snapshots result");
  const result = sample.step.envelope.result;
  const withDiffMode = (diffMode) => ({ ...result, body: { ...result.body, diff_mode: diffMode } });
  for (const diffMode of ["myers", "linear", null]) {
    const parsed = dataSchemas.compare_snapshots.safeParse(withDiffMode(diffMode));
    assert.ok(parsed.success, `diff_mode=${String(diffMode)} must validate`);
  }
  const { diff_mode: _omitted, ...bodyWithoutDiffMode } = result.body;
  const missing = dataSchemas.compare_snapshots.safeParse({ ...result, body: bodyWithoutDiffMode });
  assert.equal(missing.success, false);
  assert.deepEqual(
    missing.error.issues.map((issue) => issue.path.join(".")),
    ["body.diff_mode"],
  );
  const invalid = dataSchemas.compare_snapshots.safeParse(withDiffMode("patience"));
  assert.equal(invalid.success, false);
});

test("every tool has a result schema and recorded or suite coverage", () => {
  const taskTools = new Set(recordedSteps.map(({ step }) => step.tool));
  const suiteTools = new Set();
  for (const { data } of suiteFiles) {
    for (const tool of data.tools ?? []) {
      suiteTools.add(tool);
    }
    for (const step of data.steps ?? []) {
      suiteTools.add(step.tool);
    }
  }
  assert.deepEqual(Object.keys(dataSchemas).sort(), [...TOOL_NAMES].sort());
  for (const tool of TOOL_NAMES) {
    assert.ok(dataSchemas[tool], `missing dataSchemas entry for ${tool}`);
    assert.equal(typeof dataSchemas[tool].safeParse, "function", `invalid schema for ${tool}`);
    assert.ok(
      taskTools.has(tool) || suiteTools.has(tool),
      `no recorded task or suite coverage for ${tool}`,
    );
  }
  assert.deepEqual([...taskTools].sort(), [...TOOL_NAMES].sort());
  assert.deepEqual([...suiteTools].sort(), [...TOOL_NAMES].sort());
});
