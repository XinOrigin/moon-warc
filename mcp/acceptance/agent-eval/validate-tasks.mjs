#!/usr/bin/env node
import { existsSync, readFileSync, readdirSync, statSync } from "node:fs";
import path from "node:path";
import { fileURLToPath } from "node:url";

const HERE = path.dirname(fileURLToPath(import.meta.url));
const REPO_ROOT = path.resolve(HERE, "../../..");
const TASKS_DIR = path.join(HERE, "tasks");

const EXPECTED_IDS = [
  "S01", "S02", "S03", "S04", "S05",
  "D01", "D02", "D03", "D04",
  "X01", "X02", "X03", "X04",
  "Q01", "Q02", "Q03",
  "U01", "U02", "U03",
  "E01", "E02", "E03",
  "R01", "R02", "R03", "R04",
  "L01", "L02",
  "M01", "M02"
];

const CATEGORY_COUNTS = {
  "search-history": 5,
  "compare-changes": 4,
  "batch-extract": 4,
  "quality-analysis": 3,
  "deduplicate": 3,
  "export-dataset": 3,
  "error-recovery": 4,
  "long-task-resume": 2,
  "multi-agent": 2
};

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
  "cancel_job"
];
const TOOL_SET = new Set(TOOLS);

const ASSERTION_OPS = new Set([
  "eq", "ne", "gt", "gte", "lt", "lte",
  "exists", "not_exists",
  "contains", "not_contains", "matches", "in",
  "length_eq", "length_gte", "length_lte"
]);

const ANSWER_OPS = new Set([
  "contains", "contains_all", "contains_any", "not_contains",
  "regex", "numeric_eq", "numeric_gte", "numeric_lte"
]);

const DIFFICULTIES = new Set(["S", "M", "L"]);

const GENERATED_FIXTURES = new Map([
  [
    "mcp/acceptance/fixtures/split.warc",
    { generator: "writeSplitWarc", runner: "mcp/acceptance/runner.mjs" }
  ]
]);

const CREDENTIAL_PATTERNS = [
  new RegExp("(?:^|[^A-Za-z0-9])" + ["s", "k", "-"].join("") + "[A-Za-z0-9]"),
  new RegExp(["Bea", "rer "].join("")),
  new RegExp(["PIRTEN", "_API_KEY="].join("")),
  new RegExp(["-----", "BEGIN"].join("")),
  new RegExp(["pass", "word="].join(""))
];

const errors = [];
const warnings = [];
const stats = {
  tasks: 0,
  assertions: 0,
  answerChecks: 0,
  committedFixtures: 0,
  generatedFixtures: 0,
  recoveryTasks: 0
};

function fail(id, message) {
  errors.push(`${id}: ${message}`);
}

function isPlainObject(value) {
  return value !== null && typeof value === "object" && !Array.isArray(value);
}

function isNonEmptyString(value) {
  return typeof value === "string" && value.trim().length > 0;
}

function checkStringArray(id, field, value, { allowEmpty = false } = {}) {
  if (!Array.isArray(value)) {
    fail(id, `${field} must be an array`);
    return false;
  }
  if (!allowEmpty && value.length === 0) {
    fail(id, `${field} must not be empty`);
    return false;
  }
  for (const item of value) {
    if (!isNonEmptyString(item)) {
      fail(id, `${field} entries must be non-empty strings`);
      return false;
    }
  }
  return true;
}

function checkToolName(id, field, tool) {
  if (!TOOL_SET.has(tool)) {
    fail(id, `${field} has unknown tool "${tool}"`);
    return false;
  }
  return true;
}

function checkStepRefs(id, field, value, stepNames) {
  if (typeof value !== "string") return;
  const match = /^\$([A-Za-z0-9_]+)\.(.+)$/.exec(value);
  if (!match) return;
  if (!stepNames.has(match[1])) {
    fail(id, `${field} references unknown step "$${match[1]}"`);
  }
}

function validateFixture(id, task, fixture) {
  if (!isNonEmptyString(fixture)) {
    fail(id, "fixtures entries must be non-empty strings");
    return;
  }
  if (path.isAbsolute(fixture) || fixture.split("/").includes("..")) {
    fail(id, `fixture path must be repo-relative without "..": ${fixture}`);
    return;
  }
  const abs = path.resolve(REPO_ROOT, fixture);
  if (!abs.startsWith(REPO_ROOT + path.sep)) {
    fail(id, `fixture escapes repository root: ${fixture}`);
    return;
  }
  if (existsSync(abs) && statSync(abs).isFile()) {
    stats.committedFixtures += 1;
    return;
  }
  const generated = GENERATED_FIXTURES.get(fixture);
  if (!generated) {
    fail(id, `fixture does not exist in repository: ${fixture}`);
    return;
  }
  if (task.fixture_generated !== true) {
    fail(id, `generated fixture ${fixture} requires fixture_generated: true`);
    return;
  }
  if (task.fixture_generator !== generated.generator) {
    fail(id, `generated fixture ${fixture} requires fixture_generator: "${generated.generator}"`);
    return;
  }
  const runnerPath = path.resolve(REPO_ROOT, generated.runner);
  if (!existsSync(runnerPath)) {
    fail(id, `generated fixture ${fixture} references missing generator file ${generated.runner}`);
    return;
  }
  const runnerText = readFileSync(runnerPath, "utf8");
  if (!runnerText.includes(`function ${generated.generator}(`)) {
    fail(id, `generated fixture ${fixture} generator ${generated.generator} not found in ${generated.runner}`);
    return;
  }
  stats.generatedFixtures += 1;
}

function validateAssertion(id, task, assertion, stepNames) {
  if (!isPlainObject(assertion)) {
    fail(id, "assertion must be an object");
    return;
  }
  if (!isNonEmptyString(assertion.step)) {
    fail(id, "assertion.step must be a non-empty string");
  } else if (!stepNames.has(assertion.step)) {
    fail(id, `assertion references unknown step "${assertion.step}"`);
  }
  if (!isNonEmptyString(assertion.path)) {
    fail(id, "assertion.path must be a non-empty string");
  }
  if (!ASSERTION_OPS.has(assertion.op)) {
    fail(id, `assertion op "${assertion.op}" is outside the allowed subset`);
    return;
  }
  const needsValue = !["exists", "not_exists"].includes(assertion.op);
  if (needsValue && !Object.prototype.hasOwnProperty.call(assertion, "value")) {
    fail(id, `assertion op "${assertion.op}" requires value`);
  }
  if (assertion.op === "in" && !Array.isArray(assertion.value)) {
    fail(id, "assertion op \"in\" requires an array value");
  }
  if (assertion.op === "matches") {
    if (typeof assertion.value !== "string") {
      fail(id, "assertion op \"matches\" requires a string value");
    } else {
      try {
        new RegExp(assertion.value);
      } catch (err) {
        fail(id, `assertion regex is invalid: ${err.message}`);
      }
    }
  }
  if (needsValue) checkStepRefs(id, `assertion ${assertion.step}.${assertion.path}`, assertion.value, stepNames);
  stats.assertions += 1;
}

function validateAnswerCheck(id, task, check, names) {
  if (!isPlainObject(check)) {
    fail(id, "answer_check must be an object");
    return;
  }
  if (!isNonEmptyString(check.name)) {
    fail(id, "answer_check.name must be a non-empty string");
  } else if (names.has(check.name)) {
    fail(id, `duplicate answer_check name "${check.name}"`);
  } else {
    names.add(check.name);
  }
  if (!ANSWER_OPS.has(check.op)) {
    fail(id, `answer_check op "${check.op}" is not supported`);
    return;
  }
  if (["contains", "not_contains"].includes(check.op) && !isNonEmptyString(check.value)) {
    fail(id, `answer_check op "${check.op}" requires a non-empty string value`);
  }
  if (["contains_all", "contains_any"].includes(check.op)) {
    checkStringArray(id, `answer_check ${check.name}.values`, check.values);
  }
  if (check.op === "regex") {
    if (!isNonEmptyString(check.pattern)) {
      fail(id, `answer_check ${check.name} requires pattern`);
    } else {
      try {
        new RegExp(check.pattern, check.flags ?? "");
      } catch (err) {
        fail(id, `answer_check ${check.name} regex is invalid: ${err.message}`);
      }
    }
    if (check.flags !== undefined && typeof check.flags !== "string") {
      fail(id, `answer_check ${check.name} flags must be a string`);
    }
  }
  if (["numeric_eq", "numeric_gte", "numeric_lte"].includes(check.op) && typeof check.value !== "number") {
    fail(id, `answer_check op "${check.op}" requires a numeric value`);
  }
  stats.answerChecks += 1;
}

function validateRecovery(id, task) {
  const isRecoveryTask = id.startsWith("R") || id.startsWith("L");
  if (!isRecoveryTask) {
    if (task.recovery !== undefined) {
      warnings.push(`${id}: recovery is present on a non-R/L task`);
    }
    return;
  }
  stats.recoveryTasks += 1;
  if (!isPlainObject(task.recovery)) {
    fail(id, "R/L task requires a recovery object");
    return;
  }
  if (typeof task.recovery.required !== "boolean") {
    fail(id, "recovery.required must be a boolean");
  }
  if (id === "R01") {
    if (task.recovery.kind !== "diagnostic") fail(id, "R01 recovery.kind must be \"diagnostic\"");
    if (task.recovery.expected_valid !== false) fail(id, "R01 recovery.expected_valid must be false");
    if (!isNonEmptyString(task.recovery.expected_code)) fail(id, "R01 recovery.expected_code must be a string");
    if (task.recovery.diagnostic_correct !== true) fail(id, "R01 recovery.diagnostic_correct must be true");
    return;
  }
  if (task.recovery.required !== true) fail(id, "R02-R04/L01-L02 recovery.required must be true");
  if (task.recovery.recovered !== true) fail(id, "R02-R04/L01-L02 recovery.recovered must be true");
  if (["R02", "R03"].includes(id)) {
    if (!Array.isArray(task.recovery.expected_errors) || task.recovery.expected_errors.length === 0) {
      fail(id, "recovery.expected_errors must be a non-empty array");
    } else {
      for (const item of task.recovery.expected_errors) {
        if (!isPlainObject(item) || !isNonEmptyString(item.step) || !isNonEmptyString(item.code)) {
          fail(id, "recovery.expected_errors entries require step and code");
        }
      }
    }
  }
  if (id === "R04") {
    if (!Array.isArray(task.recovery.expected_degraded) || task.recovery.expected_degraded.length === 0) {
      fail(id, "R04 recovery.expected_degraded must be a non-empty array");
    }
  }
  if (["L01", "L02"].includes(id)) {
    if (!Array.isArray(task.recovery.expected_transitions) || task.recovery.expected_transitions.length === 0) {
      fail(id, "L01/L02 recovery.expected_transitions must be a non-empty array");
    }
  }
}

function validateTask(file, task) {
  const id = file.replace(/\.json$/, "");
  if (!isPlainObject(task)) {
    fail(id, "task JSON must be an object");
    return;
  }
  if (task.id !== id) fail(id, `id "${task.id}" does not match filename`);
  if (!isNonEmptyString(task.title)) fail(id, "title must be a non-empty string");
  if (!isNonEmptyString(task.category)) {
    fail(id, "category must be a non-empty string");
  } else if (!(task.category in CATEGORY_COUNTS)) {
    fail(id, `unknown category "${task.category}"`);
  }
  if (!DIFFICULTIES.has(task.difficulty)) fail(id, `difficulty must be S, M, or L`);
  if (typeof task.multi_turn !== "boolean") fail(id, "multi_turn must be a boolean");

  if (!isNonEmptyString(task.prompt)) {
    fail(id, "prompt must be a non-empty string");
  } else {
    if (task.prompt.length < 20) fail(id, "prompt is too short");
    for (const tool of TOOLS) {
      if (task.prompt.includes(tool)) fail(id, `prompt must not name tool "${tool}"`);
    }
    if (task.prompt.includes("mcp__")) fail(id, "prompt must not contain MCP tool prefixes");
  }

  if (!Array.isArray(task.fixtures) || task.fixtures.length === 0) {
    fail(id, "fixtures must be a non-empty array");
  } else {
    for (const fixture of task.fixtures) validateFixture(id, task, fixture);
    if (isNonEmptyString(task.prompt)) {
      for (const fixture of task.fixtures) {
        if (typeof fixture !== "string") continue;
        const base = path.basename(fixture);
        if (!task.prompt.includes(base)) {
          warnings.push(`${id}: prompt does not mention fixture basename "${base}"`);
        }
      }
    }
  }

  if (!Array.isArray(task.required_tools) || task.required_tools.length === 0) {
    fail(id, "required_tools must be a non-empty array");
  } else {
    for (const tool of task.required_tools) checkToolName(id, "required_tools", tool);
  }
  const requiredSet = new Set(Array.isArray(task.required_tools) ? task.required_tools : []);

  if (task.optional_tools !== undefined) {
    if (!Array.isArray(task.optional_tools)) {
      fail(id, "optional_tools must be an array");
    } else {
      for (const tool of task.optional_tools) {
        checkToolName(id, "optional_tools", tool);
        if (requiredSet.has(tool)) fail(id, `optional_tools overlaps required_tools: ${tool}`);
      }
    }
  }

  if (task.forbidden_tools !== undefined) {
    if (!Array.isArray(task.forbidden_tools)) {
      fail(id, "forbidden_tools must be an array");
    } else {
      for (const tool of task.forbidden_tools) {
        checkToolName(id, "forbidden_tools", tool);
        if (requiredSet.has(tool)) fail(id, `forbidden_tools overlaps required_tools: ${tool}`);
      }
    }
  }

  if (task.required_sequence !== undefined) {
    if (!Array.isArray(task.required_sequence) || task.required_sequence.length === 0) {
      fail(id, "required_sequence must be a non-empty array when present");
    } else {
      for (const entry of task.required_sequence) {
        if (!isNonEmptyString(entry)) {
          fail(id, "required_sequence entries must be non-empty strings");
          continue;
        }
        if (entry.includes(":")) {
          if (task.category !== "multi-agent") {
            fail(id, `required_sequence uses agent prefix on non-multi-agent task: ${entry}`);
          }
          const [agent, tool] = entry.split(":");
          if (!isNonEmptyString(agent) || !TOOL_SET.has(tool)) {
            fail(id, `invalid agent-prefixed sequence entry: ${entry}`);
          }
          if (isPlainObject(task.agents) && !(agent in task.agents)) {
            fail(id, `sequence agent "${agent}" is not declared in agents`);
          }
          if (!requiredSet.has(tool)) {
            fail(id, `sequence tool "${tool}" is not in required_tools`);
          }
        } else {
          checkToolName(id, "required_sequence", entry);
          if (!requiredSet.has(entry)) {
            fail(id, `sequence tool "${entry}" is not in required_tools`);
          }
        }
      }
      if (isPlainObject(task.budgets) && typeof task.budgets.calls_min === "number") {
        if (task.budgets.calls_min < task.required_sequence.length) {
          fail(id, `budgets.calls_min (${task.budgets.calls_min}) is below required_sequence length (${task.required_sequence.length})`);
        }
      }
    }
  }

  if (task.required_tool_instances !== undefined) {
    if (!Array.isArray(task.required_tool_instances) || task.required_tool_instances.length === 0) {
      fail(id, "required_tool_instances must be a non-empty array when present");
    } else {
      for (const entry of task.required_tool_instances) {
        if (!isNonEmptyString(entry) || !entry.includes(":")) {
          fail(id, `invalid required_tool_instances entry: ${entry}`);
          continue;
        }
        const [agent, tool] = entry.split(":");
        if (!isNonEmptyString(agent) || !TOOL_SET.has(tool)) {
          fail(id, `invalid required_tool_instances entry: ${entry}`);
        }
        if (isPlainObject(task.agents) && !(agent in task.agents)) {
          fail(id, `required_tool_instances agent "${agent}" is not declared in agents`);
        }
      }
    }
  }

  if (task.agents !== undefined) {
    if (!isPlainObject(task.agents)) {
      fail(id, "agents must be an object");
    } else {
      for (const [agent, config] of Object.entries(task.agents)) {
        if (!isNonEmptyString(agent)) fail(id, "agents keys must be non-empty strings");
        if (!isPlainObject(config)) {
          fail(id, `agents.${agent} must be an object`);
          continue;
        }
        if (config.required_tools !== undefined) {
          if (!Array.isArray(config.required_tools)) {
            fail(id, `agents.${agent}.required_tools must be an array`);
          } else {
            for (const tool of config.required_tools) checkToolName(id, `agents.${agent}.required_tools`, tool);
          }
        }
      }
    }
  }

  if (task.multi_turn === true) {
    if (!isPlainObject(task.prompts) || !isNonEmptyString(task.prompts.turn1) || !isNonEmptyString(task.prompts.turn2)) {
      fail(id, "multi_turn task requires prompts.turn1 and prompts.turn2");
    }
  } else if (task.prompts !== undefined) {
    warnings.push(`${id}: prompts is present on a single-turn task`);
  }

  if (!isPlainObject(task.expected) || Object.keys(task.expected).length === 0) {
    fail(id, "expected must be a non-empty object");
  }

  const stepNames = new Set();
  if (!Array.isArray(task.steps) || task.steps.length === 0) {
    fail(id, "steps must be a non-empty array");
  } else {
    for (const step of task.steps) {
      if (!isPlainObject(step)) {
        fail(id, "steps entries must be objects");
        continue;
      }
      if (!isNonEmptyString(step.name)) {
        fail(id, "step.name must be a non-empty string");
      } else if (stepNames.has(step.name)) {
        fail(id, `duplicate step name "${step.name}"`);
      } else {
        stepNames.add(step.name);
      }
      if (!isNonEmptyString(step.tool)) {
        fail(id, `step ${step.name} requires tool`);
      } else {
        checkToolName(id, `step ${step.name}.tool`, step.tool);
        if (!requiredSet.has(step.tool)) {
          fail(id, `step ${step.name} tool "${step.tool}" is not in required_tools`);
        }
      }
      if (step.occurrence !== undefined && (!Number.isInteger(step.occurrence) || step.occurrence < 1)) {
        fail(id, `step ${step.name}.occurrence must be a positive integer`);
      }
      if (step.fixture !== undefined) {
        if (!isNonEmptyString(step.fixture)) {
          fail(id, `step ${step.name}.fixture must be a string`);
        } else if (Array.isArray(task.fixtures) && !task.fixtures.some((f) => path.basename(f) === step.fixture)) {
          fail(id, `step ${step.name}.fixture "${step.fixture}" is not in fixtures`);
        }
      }
      if (step.agent !== undefined) {
        if (!isNonEmptyString(step.agent)) {
          fail(id, `step ${step.name}.agent must be a string`);
        } else if (isPlainObject(task.agents) && !(step.agent in task.agents)) {
          fail(id, `step ${step.name}.agent "${step.agent}" is not declared in agents`);
        }
      }
      if (step.turn !== undefined && ![1, 2].includes(step.turn)) {
        fail(id, `step ${step.name}.turn must be 1 or 2`);
      }
    }
    if (task.multi_turn === true) {
      const turns = new Set(task.steps.map((s) => s.turn));
      if (!turns.has(1) || !turns.has(2)) {
        fail(id, "multi_turn task steps must cover turn 1 and turn 2");
      }
    }
  }

  if (!Array.isArray(task.assertions) || task.assertions.length === 0) {
    fail(id, "assertions must be a non-empty array");
  } else {
    for (const assertion of task.assertions) validateAssertion(id, task, assertion, stepNames);
  }

  if (!Array.isArray(task.answer_checks) || task.answer_checks.length === 0) {
    fail(id, "answer_checks must be a non-empty array");
  } else {
    const names = new Set();
    for (const check of task.answer_checks) validateAnswerCheck(id, task, check, names);
  }

  if (!isPlainObject(task.budgets)) {
    fail(id, "budgets must be an object");
  } else {
    const { calls_min, calls_max, tokens_max, timeout_ms } = task.budgets;
    if (!Number.isInteger(calls_min) || calls_min < 1) fail(id, "budgets.calls_min must be a positive integer");
    if (!Number.isInteger(calls_max) || calls_max < 1) fail(id, "budgets.calls_max must be a positive integer");
    if (Number.isInteger(calls_min) && Number.isInteger(calls_max) && calls_max < calls_min) {
      fail(id, "budgets.calls_max must be >= calls_min");
    }
    if (typeof tokens_max !== "number" || tokens_max <= 0) fail(id, "budgets.tokens_max must be positive");
    if (timeout_ms !== undefined && (typeof timeout_ms !== "number" || timeout_ms <= 0)) {
      fail(id, "budgets.timeout_ms must be positive when present");
    }
  }

  if (!isPlainObject(task.scoring)) {
    fail(id, "scoring must be an object");
  } else {
    const requiredWeights = [
      "weight_success",
      "weight_tool_selection",
      "weight_call_efficiency",
      "weight_token_efficiency",
      "weight_answer"
    ];
    for (const key of requiredWeights) {
      if (typeof task.scoring[key] !== "number" || task.scoring[key] < 0) {
        fail(id, `scoring.${key} must be a non-negative number`);
      }
    }
    if (task.scoring.weight_success === 0) fail(id, "scoring.weight_success must be > 0");
  }

  validateRecovery(id, task);
}

function main() {
  if (!existsSync(TASKS_DIR) || !statSync(TASKS_DIR).isDirectory()) {
    console.error(`tasks directory not found: ${TASKS_DIR}`);
    process.exit(1);
  }
  const files = readdirSync(TASKS_DIR).filter((name) => name.endsWith(".json")).sort();
  const seenIds = new Set();
  const categoryCounts = {};
  const difficultyCounts = {};

  for (const file of files) {
    const id = file.replace(/\.json$/, "");
    if (seenIds.has(id)) fail(id, "duplicate task id");
    seenIds.add(id);
    const fullPath = path.join(TASKS_DIR, file);
    const text = readFileSync(fullPath, "utf8");
    for (const pattern of CREDENTIAL_PATTERNS) {
      if (pattern.test(text)) fail(id, "credential-like literal detected in task JSON");
    }
    let task;
    try {
      task = JSON.parse(text);
    } catch (err) {
      fail(id, `invalid JSON: ${err.message}`);
      continue;
    }
    stats.tasks += 1;
    validateTask(file, task);
    if (isPlainObject(task)) {
      if (isNonEmptyString(task.category)) categoryCounts[task.category] = (categoryCounts[task.category] ?? 0) + 1;
      if (isNonEmptyString(task.difficulty)) difficultyCounts[task.difficulty] = (difficultyCounts[task.difficulty] ?? 0) + 1;
    }
  }

  const expectedSet = new Set(EXPECTED_IDS);
  for (const id of EXPECTED_IDS) {
    if (!seenIds.has(id)) errors.push(`missing task ${id}`);
  }
  for (const id of seenIds) {
    if (!expectedSet.has(id)) errors.push(`unexpected task ${id}`);
  }
  if (files.length !== EXPECTED_IDS.length) {
    errors.push(`expected ${EXPECTED_IDS.length} task files, found ${files.length}`);
  }
  for (const [category, expected] of Object.entries(CATEGORY_COUNTS)) {
    const actual = categoryCounts[category] ?? 0;
    if (actual !== expected) errors.push(`category ${category}: expected ${expected} tasks, found ${actual}`);
  }
  for (const category of Object.keys(categoryCounts)) {
    if (!(category in CATEGORY_COUNTS)) errors.push(`unexpected category ${category}`);
  }

  console.log("Agent eval task validation");
  console.log(`- tasks parsed: ${stats.tasks}/${EXPECTED_IDS.length}`);
  console.log(`- unique ids: ${seenIds.size}`);
  console.log(`- categories: ${JSON.stringify(categoryCounts)}`);
  console.log(`- difficulties: ${JSON.stringify(difficultyCounts)}`);
  console.log(`- assertions: ${stats.assertions} (ops subset ok)`);
  console.log(`- answer_checks: ${stats.answerChecks} (ops ok)`);
  console.log(`- recovery tasks: ${stats.recoveryTasks}`);
  console.log(`- fixtures: ${stats.committedFixtures} committed paths exist, ${stats.generatedFixtures} generated (split.warc via writeSplitWarc in mcp/acceptance/runner.mjs)`);
  if (warnings.length > 0) {
    console.log(`- warnings (${warnings.length}):`);
    for (const warning of warnings) console.log(`  - ${warning}`);
  }
  if (errors.length > 0) {
    console.log(`- errors (${errors.length}):`);
    for (const error of errors) console.log(`  - ${error}`);
    console.log("FAIL");
    process.exit(1);
  }
  console.log("PASS");
}

main();
