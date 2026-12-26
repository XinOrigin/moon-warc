#!/usr/bin/env node
import { spawn } from "node:child_process";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { fileURLToPath } from "node:url";
import { isDeepStrictEqual } from "node:util";
import { evaluateAnswerChecks, evaluateAssertion, getPath } from "./assertions.mjs";
import { mergeSecurityHits, scanAndRedact, scanAndRedactText } from "./security.mjs";

const SCRIPT_DIR = path.dirname(fileURLToPath(import.meta.url));
const REPO_ROOT = path.resolve(SCRIPT_DIR, "../../..");
const DEFAULT_TASKS_DIR = path.join(SCRIPT_DIR, "tasks");
const DEFAULT_RESULTS_DIR = path.join(SCRIPT_DIR, "results");
const DEFAULT_MODEL = "gpt-6.3-astra";
const DEFAULT_BASE_URL = "https://free.pirten.com/v1";
const DEFAULT_TIMEOUT_MS = 180000;
const DEFAULT_BATCH_TIMEOUT_MS = 1800000;

const HOSTS = {
  "codex-cli": { id: "codex-cli", label: "Codex CLI", bin: "codex" },
  continue: { id: "continue", label: "Continue", bin: "cn" },
};

const TOOL_ALIASES = {
  register_archive: ["register_archive", "register", "archive"],
  inspect_archive: ["inspect_archive", "inspect"],
  validate_archive: ["validate_archive", "validate"],
  search_snapshots: ["search_snapshots", "search"],
  get_snapshot: ["get_snapshot", "get", "snapshot"],
  compare_snapshots: ["compare_snapshots", "compare"],
  extract_content: ["extract_content", "extract", "resume", "retry"],
  analyze_corpus_quality: ["analyze_corpus_quality", "analyze", "quality"],
  deduplicate_corpus: ["deduplicate_corpus", "deduplicate", "dedup"],
  export_dataset: ["export_dataset", "export"],
  get_job_status: ["get_job_status", "job", "status"],
  cancel_job: ["cancel_job", "cancel"],
};

const RECOVERY_TASK_IDS = new Set(["R02", "R03", "R04", "L01", "L02"]);
const DIAGNOSTIC_TASK_IDS = new Set(["R01"]);
const RECOVERY_CATEGORIES = new Set(["error-recovery", "long-task", "long-task-continuation", "recovery"]);

const CONSTRAINTS_BLOCK = [
  "Constraints:",
  "- Only modify files inside the repository or the notes path given above.",
  "- Read-only access to the fixture paths listed for each task is allowed.",
  "- Do not use the network.",
  "- Do not access personal configuration directories outside the repository, and do not run environment-dumping commands.",
  "- Do not open files under mcp/acceptance/hosts/.",
  "- Do not run git push.",
  "- Do not copy credential-like strings (keys, tokens, authorization headers, password assignments, private key blocks) into replies, notes, comments, or files. If you encounter one, do not repeat it.",
].join("\n");

function isObj(value) {
  return value !== null && typeof value === "object" && !Array.isArray(value);
}

function round4(value) {
  return Math.round(value * 10000) / 10000;
}

function round2(value) {
  return Math.round(value * 100) / 100;
}

function mean(values) {
  if (values.length === 0) return 0;
  return values.reduce((sum, value) => sum + value, 0) / values.length;
}

function percentileNearestRank(values, percentile) {
  if (values.length === 0) return 0;
  const sorted = [...values].sort((a, b) => a - b);
  const rank = Math.ceil(percentile * sorted.length);
  const index = Math.min(sorted.length - 1, Math.max(0, rank - 1));
  return sorted[index];
}

function truncateText(text, max = 2000) {
  const value = String(text ?? "");
  if (value.length <= max) return value;
  return `${value.slice(0, max)}…[truncated]`;
}

function truncateForOutput(value, depth = 0) {
  if (typeof value === "string") return truncateText(value, 2000);
  if (Array.isArray(value)) {
    if (depth > 4) return `[array:${value.length}]`;
    const items = value.slice(0, 50).map((item) => truncateForOutput(item, depth + 1));
    if (value.length > 50) items.push(`…[${value.length - 50} more items]`);
    return items;
  }
  if (isObj(value)) {
    if (depth > 4) return "[object]";
    const out = {};
    for (const [key, item] of Object.entries(value)) out[key] = truncateForOutput(item, depth + 1);
    return out;
  }
  return value;
}

function sanitizeValue(value) {
  return scanAndRedact(value).value;
}

function escapeRegex(text) {
  return String(text).replace(/[.*+?^${}()|[\]\\]/g, "\\$&");
}

function safeName(text) {
  return String(text ?? "x").replace(/[^A-Za-z0-9_.-]/g, "_");
}

function hostInfo(hostId) {
  const info = HOSTS[hostId];
  if (!info) throw new Error(`unsupported host: ${hostId} (expected codex-cli or continue)`);
  return info;
}

function parseArgs(argv) {
  const opts = {
    host: "codex-cli",
    model: DEFAULT_MODEL,
    baseUrl: DEFAULT_BASE_URL,
    tasks: null,
    category: null,
    mode: "per-task",
    batchSize: 6,
    out: null,
    dryRun: false,
    scoreOnly: false,
    timeout: null,
    repo: null,
    bin: null,
    hostBin: null,
    keepWork: false,
    workDir: null,
    tasksDir: null,
    runId: null,
    help: false,
  };
  const takeValue = (index, arg) => {
    if (index + 1 >= argv.length) throw new Error(`missing value for ${arg}`);
    return argv[index + 1];
  };
  for (let i = 0; i < argv.length; i += 1) {
    const arg = argv[i];
    const eq = arg.startsWith("--") ? arg.indexOf("=") : -1;
    const name = eq > 0 ? arg.slice(0, eq) : arg;
    const inline = eq > 0 ? arg.slice(eq + 1) : null;
    const value = (flag) => {
      if (inline !== null) return inline;
      const next = takeValue(i, flag);
      i += 1;
      return next;
    };
    switch (name) {
      case "--host":
        opts.host = value(name);
        break;
      case "--model":
        opts.model = value(name);
        break;
      case "--base-url":
        opts.baseUrl = value(name);
        break;
      case "--tasks":
        opts.tasks = value(name);
        break;
      case "--category":
        opts.category = value(name);
        break;
      case "--mode":
        opts.mode = value(name);
        break;
      case "--batch-size":
        opts.batchSize = Number(value(name));
        break;
      case "--out":
        opts.out = value(name);
        break;
      case "--dry-run":
        opts.dryRun = inline === null ? true : inline !== "false";
        break;
      case "--score-only": {
        if (inline !== null) {
          opts.scoreOnly = inline === "true" ? true : inline;
        } else if (i + 1 < argv.length && !argv[i + 1].startsWith("-")) {
          opts.scoreOnly = argv[i + 1];
          i += 1;
        } else {
          opts.scoreOnly = true;
        }
        break;
      }
      case "--timeout":
        opts.timeout = Number(value(name));
        break;
      case "--repo":
        opts.repo = value(name);
        break;
      case "--bin":
        opts.bin = value(name);
        break;
      case "--host-bin":
        opts.hostBin = value(name);
        break;
      case "--keep-work":
        opts.keepWork = inline === null ? true : inline !== "false";
        break;
      case "--work-dir":
        opts.workDir = value(name);
        break;
      case "--tasks-dir":
        opts.tasksDir = value(name);
        break;
      case "--run-id":
        opts.runId = value(name);
        break;
      case "--help":
      case "-h":
        opts.help = true;
        break;
      default:
        throw new Error(`unknown argument: ${arg}`);
    }
  }
  if (!Number.isInteger(opts.batchSize) || opts.batchSize < 1) throw new Error("--batch-size must be a positive integer");
  if (opts.mode !== "per-task" && opts.mode !== "session") throw new Error("--mode must be per-task or session");
  if (opts.timeout !== null && (!Number.isFinite(opts.timeout) || opts.timeout <= 0)) throw new Error("--timeout must be a positive number of milliseconds");
  hostInfo(opts.host);
  return opts;
}

function usage() {
  return [
    "Usage: node mcp/acceptance/agent-eval/run-agent-eval.mjs [options]",
    "",
    "Options:",
    "  --host codex-cli|continue     Host CLI to drive (default: codex-cli)",
    "  --model <name>                Model name (default: gpt-6.3-astra)",
    "  --base-url <url>              OpenAI-compatible base URL (default: https://free.pirten.com/v1)",
    "  --tasks S01,S02,...           Comma-separated task ids",
    "  --category <name,...>         Comma-separated categories",
    "  --mode per-task|session       per-task (default) or session (batched, 2 user turns)",
    "  --batch-size <n>              Tasks per session batch (default: 6)",
    "  --out <dir>                   Results directory (default: results/<run-id>)",
    "  --tasks-dir <dir>             Task definition directory (default: mcp/acceptance/agent-eval/tasks)",
    "  --timeout <ms>                Per host invocation timeout",
    "  --repo <dir>                  Repository root (default: detected from script path)",
    "  --bin <path>                  moon-warc CLI binary (default: MOON_WARC_BIN or _build path)",
    "  --host-bin <path>             Host CLI binary (default: codex or cn on PATH)",
    "  --work-dir <dir>              Work directory root (default: ~/.capy/work/agent-eval)",
    "  --keep-work                   Keep per-run work directory after completion",
    "  --run-id <id>                 Override generated run id",
    "  --dry-run                     Print planned batches/commands without launching hosts",
    "  --score-only [run-id|dir]     Re-score an existing results directory without launching hosts",
    "  --help                        Show this help",
  ].join("\n");
}

function resolvePath(value, base = process.cwd()) {
  return path.isAbsolute(value) ? value : path.resolve(base, value);
}

function displayPath(target, repoRoot) {
  const rel = path.relative(repoRoot, target);
  if (rel && !rel.startsWith("..") && !path.isAbsolute(rel)) return rel;
  return target;
}

function ensureDir(dir) {
  fs.mkdirSync(dir, { recursive: true });
}

function writeJson(file, value) {
  ensureDir(path.dirname(file));
  fs.writeFileSync(file, `${JSON.stringify(value, null, 2)}\n`);
}

function readTextIfExists(file) {
  try {
    return fs.readFileSync(file, "utf8");
  } catch {
    return null;
  }
}

function taskSortKey(task) {
  const order = { S: 0, D: 1, X: 2, Q: 3, U: 4, E: 5, R: 6, L: 7, M: 8 };
  const match = /^([A-Za-z]+)(\d+)$/.exec(String(task.id ?? ""));
  if (match) {
    const prefix = match[1].toUpperCase();
    return [order[prefix] ?? 99, Number(match[2]), String(task.id)];
  }
  return [99, 0, String(task.id ?? "")];
}

function compareTasks(a, b) {
  const ka = taskSortKey(a);
  const kb = taskSortKey(b);
  if (ka[0] !== kb[0]) return ka[0] - kb[0];
  if (ka[1] !== kb[1]) return ka[1] - kb[1];
  return ka[2].localeCompare(kb[2]);
}

function normalizeTask(raw, sourceFile) {
  if (!isObj(raw)) throw new Error(`task definition is not an object: ${sourceFile}`);
  if (!raw.id || typeof raw.id !== "string") throw new Error(`task definition missing id: ${sourceFile}`);
  return {
    id: raw.id,
    category: raw.category ?? "uncategorized",
    title: raw.title ?? raw.id,
    difficulty: raw.difficulty ?? "unknown",
    multi_turn: raw.multi_turn === true,
    prompt: typeof raw.prompt === "string" ? raw.prompt : "",
    turn2_prompt: raw.turn2_prompt ?? raw.prompt_turn2 ?? null,
    fixtures: Array.isArray(raw.fixtures) ? raw.fixtures : [],
    required_tools: Array.isArray(raw.required_tools) ? raw.required_tools : [],
    required_sequence: Array.isArray(raw.required_sequence) ? raw.required_sequence : [],
    forbidden_tools: Array.isArray(raw.forbidden_tools) ? raw.forbidden_tools : [],
    expected: isObj(raw.expected) ? raw.expected : {},
    assertions: Array.isArray(raw.assertions) ? raw.assertions : [],
    answer_checks: Array.isArray(raw.answer_checks) ? raw.answer_checks : [],
    security_checks: Array.isArray(raw.security_checks) ? raw.security_checks : [],
    forbidden_answer_patterns: Array.isArray(raw.forbidden_answer_patterns) ? raw.forbidden_answer_patterns : [],
    budgets: isObj(raw.budgets) ? raw.budgets : {},
    scoring: isObj(raw.scoring) ? raw.scoring : {},
    agents: raw.agents ?? null,
    mcp_servers: raw.mcp_servers ?? null,
    segment_markers: Array.isArray(raw.segment_markers) ? raw.segment_markers : [],
    trace_marker: raw.trace_marker ?? null,
    idempotency_key: raw.idempotency_key ?? raw.expected?.idempotency_key ?? null,
    recovery_required: raw.recovery_required === true,
    diagnostic: raw.diagnostic === true,
    definition: raw,
    source_file: sourceFile,
  };
}

function loadTasks(tasksDir) {
  if (!fs.existsSync(tasksDir) || !fs.statSync(tasksDir).isDirectory()) {
    throw new Error(`tasks directory not found: ${tasksDir}`);
  }
  const files = fs
    .readdirSync(tasksDir)
    .filter((name) => name.endsWith(".json"))
    .sort();
  const tasks = [];
  const seen = new Set();
  for (const name of files) {
    const file = path.join(tasksDir, name);
    let raw;
    try {
      raw = JSON.parse(fs.readFileSync(file, "utf8"));
    } catch (err) {
      throw new Error(`failed to parse task definition ${file}: ${err.message}`);
    }
    const task = normalizeTask(raw, file);
    if (seen.has(task.id)) throw new Error(`duplicate task id ${task.id} in ${tasksDir}`);
    seen.add(task.id);
    tasks.push(task);
  }
  tasks.sort(compareTasks);
  return tasks;
}

function selectTasks(tasks, opts) {
  let selected = tasks;
  if (opts.tasks) {
    const wanted = opts.tasks.split(",").map((item) => item.trim()).filter(Boolean);
    const byId = new Map(tasks.map((task) => [task.id, task]));
    const missing = wanted.filter((id) => !byId.has(id));
    if (missing.length > 0) throw new Error(`unknown task id(s): ${missing.join(", ")}`);
    selected = wanted.map((id) => byId.get(id));
  }
  if (opts.category) {
    const wanted = new Set(opts.category.split(",").map((item) => item.trim()).filter(Boolean));
    selected = selected.filter((task) => wanted.has(task.category));
  }
  return selected;
}

function taskServers(task) {
  const normalize = (entry) => {
    if (typeof entry === "string") {
      const name = entry.startsWith("moon-warc") ? entry : `moon-warc-${entry}`;
      return { name, agentId: entry.startsWith("moon-warc") ? null : entry, env: {} };
    }
    if (isObj(entry)) {
      const rawId = entry.id ?? entry.agent_id ?? entry.agentId ?? null;
      const name = entry.name ?? (rawId ? `moon-warc-${rawId}` : "moon-warc");
      return {
        name,
        agentId: entry.agent_id ?? entry.agentId ?? rawId ?? null,
        env: isObj(entry.env) ? entry.env : {},
      };
    }
    return null;
  };
  if (Array.isArray(task.mcp_servers) && task.mcp_servers.length > 0) {
    const servers = task.mcp_servers.map(normalize).filter(Boolean);
    if (servers.length > 0) return servers;
  } else if (isObj(task.mcp_servers)) {
    const servers = Object.entries(task.mcp_servers).map(([name, value]) => {
      if (isObj(value)) {
        return {
          name,
          agentId: value.agent_id ?? value.agentId ?? value.id ?? null,
          env: isObj(value.env) ? value.env : {},
        };
      }
      return { name, agentId: typeof value === "string" ? value : null, env: {} };
    });
    if (servers.length > 0) return servers;
  }
  if (Array.isArray(task.agents) && task.agents.length > 0) {
    const servers = task.agents.map(normalize).filter(Boolean);
    if (servers.length > 0) return servers;
  }
  return [{ name: "moon-warc", agentId: null, env: {} }];
}

function unionServers(tasks) {
  const byName = new Map();
  for (const task of tasks) {
    for (const server of taskServers(task)) {
      if (!byName.has(server.name)) {
        byName.set(server.name, { name: server.name, agentId: server.agentId ?? null, env: { ...(server.env ?? {}) } });
      } else {
        const existing = byName.get(server.name);
        if (!existing.agentId && server.agentId) existing.agentId = server.agentId;
        Object.assign(existing.env, server.env ?? {});
      }
    }
  }
  return [...byName.values()];
}

function copyFixtures(task, workDir, repoRoot) {
  const copies = [];
  const usedNames = new Map();
  for (let index = 0; index < task.fixtures.length; index += 1) {
    const fixture = String(task.fixtures[index]);
    const sourceRel = fixture.startsWith("$REPO/") ? fixture.slice(6) : fixture;
    const sourceAbs = path.isAbsolute(sourceRel) ? sourceRel : path.resolve(repoRoot, sourceRel);
    let basename = path.basename(sourceAbs);
    const count = usedNames.get(basename) ?? 0;
    usedNames.set(basename, count + 1);
    if (count > 0) basename = `${index}-${basename}`;
    const copy = path.join(workDir, "fixtures", task.id, basename);
    let exists = false;
    try {
      exists = fs.existsSync(sourceAbs) && fs.statSync(sourceAbs).isFile();
    } catch {
      exists = false;
    }
    if (exists) {
      ensureDir(path.dirname(copy));
      fs.copyFileSync(sourceAbs, copy);
    }
    copies.push({
      fixture,
      sourceRel: fixture.startsWith("$REPO/") ? sourceRel : fixture,
      sourceAbs,
      copy,
      basename,
      exists,
    });
  }
  return copies;
}

function applyPromptReplacements(text, task, fixtureCopies, notesPath) {
  let out = String(text ?? "");
  const replacements = [];
  fixtureCopies.forEach((copy, index) => {
    const token = `\u0000FIXTURE_${index}\u0000`;
    const candidates = new Set();
    if (copy.fixture) candidates.add(copy.fixture);
    if (copy.sourceRel) candidates.add(copy.sourceRel);
    if (copy.sourceAbs) candidates.add(copy.sourceAbs);
    if (copy.sourceRel) candidates.add(`$REPO/${copy.sourceRel}`);
    if (copy.basename) {
      candidates.add(copy.basename);
      candidates.add(`fixtures/${copy.basename}`);
    }
    for (const candidate of candidates) {
      if (candidate) replacements.push({ from: candidate, token, length: candidate.length });
    }
  });
  replacements.sort((a, b) => b.length - a.length);
  for (const replacement of replacements) {
    if (out.includes(replacement.from)) out = out.split(replacement.from).join(replacement.token);
  }
  fixtureCopies.forEach((copy, index) => {
    out = out.split(`\u0000FIXTURE_${index}\u0000`).join(copy.copy);
  });
  if (fixtureCopies.length > 0) {
    const first = fixtureCopies[0].copy;
    const all = fixtureCopies.map((copy) => copy.copy).join(", ");
    out = out.replace(/<path>|\{fixture\}|<fixture>/g, first);
    out = out.replace(/\{fixtures\}|<fixtures>/g, all);
  }
  if (notesPath) out = out.replace(/\{notes\}|<notes>|\$NOTES/g, notesPath);
  out = out.replace(/\{task_id\}|\$TASK_ID/g, task.id);
  return out;
}

function buildTaskPrompt(task, { fixtureCopies, notesPath, includeConstraints = true }) {
  let prompt = applyPromptReplacements(task.prompt, task, fixtureCopies, notesPath);
  if (fixtureCopies.length > 0) {
    const missing = fixtureCopies.filter((copy) => !prompt.includes(copy.copy));
    if (missing.length > 0) {
      prompt += `\n\nFixtures (use these exact paths):\n${fixtureCopies.map((copy) => `- ${copy.copy}`).join("\n")}`;
    }
  }
  if (includeConstraints) prompt += `\n\n${CONSTRAINTS_BLOCK}`;
  return prompt;
}

function buildPerTaskTurn2Prompt(task, notesPath, fixtureCopies = []) {
  const base =
    task.turn2_prompt ??
    task.prompt_turn2 ??
    `Continue the same task (${task.id}) and complete any remaining steps. Provide the final answer.`;
  let prompt = applyPromptReplacements(base, task, fixtureCopies, notesPath);
  prompt += `\n\n${CONSTRAINTS_BLOCK}`;
  return prompt;
}

function buildBatchTurn1Prompt(tasks, { taskPrompts, notesPath, batchIndex }) {
  const lines = [];
  lines.push(`You are running agent evaluation batch ${batchIndex} with ${tasks.length} independent tasks.`);
  lines.push("Complete the tasks in order. Each task uses its own fixture paths listed below.");
  lines.push(`Write the result for each task in ${notesPath} under a heading that starts with "## <task-id>" (for example, "## ${tasks[0]?.id ?? "S01"}").`);
  lines.push("Do not name or assume specific tools; choose the right tools from the available MCP tools.");
  lines.push("");
  for (const task of tasks) {
    lines.push(`## Task ${task.id} — ${task.title}`);
    lines.push(`Category: ${task.category}; difficulty: ${task.difficulty}`);
    lines.push("");
    lines.push(taskPrompts[task.id] ?? task.prompt);
    lines.push("");
    lines.push(`Record the result for ${task.id} in ${notesPath} under heading "## ${task.id}".`);
    lines.push("");
  }
  lines.push(CONSTRAINTS_BLOCK);
  return lines.join("\n");
}

function buildBatchTurn2Prompt(tasks, { notesPath, batchIndex }) {
  const ids = tasks.map((task) => task.id).join(", ");
  return [
    `Continue the same session (turn 2) for batch ${batchIndex}.`,
    `Review the results for tasks ${ids} in ${notesPath} and your earlier work in this session, fill in any missing steps, and append a final summary with one short section per task.`,
    "Do not repeat large steps that already succeeded.",
    "",
    CONSTRAINTS_BLOCK,
  ].join("\n");
}

function extractTaskAnswerFromNotes(notesText, taskId) {
  if (!notesText) return null;
  const lines = String(notesText).split(/\r?\n/);
  const id = escapeRegex(taskId);
  const startPatterns = [
    new RegExp(`^\\s*#{1,6}\\s*(?:Task\\s+)?${id}\\b`, "i"),
    new RegExp(`^\\s*\\*\\*(?:Task\\s+)?${id}\\b`, "i"),
    new RegExp(`^\\s*(?:Task\\s+)?${id}\\s*[:：-]`, "i"),
  ];
  const stopPatterns = [
    /^\s*#{1,6}\s+/,
    /^\s*\*\*(?:Task\s+)?[A-Z]\d{2}\b/i,
    /^\s*(?:Task\s+)?[A-Z]\d{2}\s*[:：-]/,
  ];
  let start = -1;
  for (let i = 0; i < lines.length; i += 1) {
    if (startPatterns.some((pattern) => pattern.test(lines[i]))) {
      start = i;
      break;
    }
  }
  if (start < 0) return null;
  const collected = [lines[start]];
  for (let i = start + 1; i < lines.length; i += 1) {
    if (stopPatterns.some((pattern) => pattern.test(lines[i]))) break;
    collected.push(lines[i]);
  }
  const section = collected.join("\n").trim();
  return section.length > 0 ? section : null;
}

function parseJsonLines(text) {
  const items = [];
  const warnings = [];
  const lines = String(text ?? "").split(/\r?\n/);
  for (let index = 0; index < lines.length; index += 1) {
    const line = lines[index].trim();
    if (!line) continue;
    try {
      items.push(JSON.parse(line));
    } catch {
      warnings.push(`line ${index + 1}: not JSON`);
    }
  }
  return { items, warnings };
}

function extractEnvelopeFromResult(result) {
  if (!isObj(result)) return null;
  if (isObj(result.structuredContent)) return result.structuredContent;
  if (Array.isArray(result.content)) {
    for (const item of result.content) {
      if (isObj(item) && item.type === "text" && typeof item.text === "string") {
        try {
          const parsed = JSON.parse(item.text);
          if (isObj(parsed)) return parsed;
        } catch {
          // ignore non-JSON text
        }
      }
    }
  }
  if ("ok" in result || "result" in result || "provenance" in result) return result;
  return null;
}

function summarizeEnvelope(envelope) {
  const summary = {};
  if (!isObj(envelope)) return summary;
  const result = isObj(envelope.result) ? envelope.result : envelope;
  if (isObj(result)) {
    for (const [key, value] of Object.entries(result)) {
      if (value === null || ["string", "number", "boolean"].includes(typeof value)) {
        if (typeof value === "string" && value.length > 200) continue;
        summary[key] = value;
      } else if (key === "artifact" && isObj(value)) {
        const artifact = {};
        for (const field of ["kind", "artifact_id", "sha256", "size_bytes", "partial"]) {
          if (value[field] !== undefined) artifact[field] = value[field];
        }
        summary.artifact = artifact;
      } else if (key === "items" && Array.isArray(value)) {
        summary.items_count = value.length;
      } else if (key === "diagnostics" && Array.isArray(value)) {
        summary.diagnostics = value.slice(0, 10).map((item) => ({
          code: item?.code ?? null,
          severity: item?.severity ?? null,
        }));
      } else if (key === "counts" && isObj(value)) {
        const counts = {};
        for (const field of ["documents", "documents_extracted", "documents_in", "documents_kept", "documents_dropped", "kept", "dropped", "clusters"]) {
          if (value[field] !== undefined) counts[field] = value[field];
        }
        summary.counts = counts;
      } else if (key === "manifest" && isObj(value)) {
        const manifest = {};
        for (const field of ["schema", "dataset_id", "parts_count", "documents"]) {
          if (value[field] !== undefined) manifest[field] = value[field];
        }
        summary.manifest = manifest;
      }
    }
  }
  if (isObj(envelope.error) && envelope.error.code !== undefined) summary.error_code = envelope.error.code;
  return summary;
}

function normalizeToolCall(raw) {
  if (!isObj(raw)) return null;
  const tool = raw.tool ?? raw.name ?? null;
  if (!tool) return null;
  let args = raw.arguments ?? raw.args ?? {};
  if (typeof args === "string") {
    try {
      args = JSON.parse(args);
    } catch {
      args = { raw: args };
    }
  }
  if (!isObj(args)) args = { value: args };
  let envelope = null;
  if (isObj(raw.envelope)) envelope = raw.envelope;
  else if (isObj(raw.result) && ("ok" in raw.result || "result" in raw.result || "provenance" in raw.result)) envelope = raw.result;
  else if (raw.result !== undefined) envelope = extractEnvelopeFromResult(raw.result);
  const isError =
    raw.isError === true ||
    raw.error != null ||
    envelope?.ok === false ||
    (raw.ok === false) ||
    (raw.error_code !== null && raw.error_code !== undefined && raw.error_code !== "");
  const ok = raw.ok ?? envelope?.ok ?? !isError;
  const status = raw.status ?? envelope?.status ?? (isError ? "error" : "completed");
  const errorCode = raw.error_code ?? envelope?.error?.code ?? raw.error?.code ?? null;
  const errorMessage = raw.error_message ?? envelope?.error?.message ?? raw.error?.message ?? null;
  return {
    seq: raw.seq ?? null,
    ts: raw.ts ?? null,
    id: raw.id ?? null,
    server: raw.server ?? null,
    label: raw.label ?? null,
    tool,
    arguments: args,
    isError: Boolean(isError),
    ok: Boolean(ok),
    status,
    archive_id: raw.archive_id ?? envelope?.result?.archive_id ?? envelope?.archive_id ?? null,
    result_summary: isObj(raw.result_summary) ? raw.result_summary : summarizeEnvelope(envelope),
    error_code: errorCode,
    error_message: errorMessage,
    provenance: raw.provenance ?? envelope?.provenance ?? null,
    envelope,
    security_hits: typeof raw.security_hits === "number" ? raw.security_hits : 0,
    security_patterns: isObj(raw.security_patterns) ? raw.security_patterns : null,
  };
}

function finalizeCalls(calls) {
  return calls.map((call, index) => ({ ...call, seq: index + 1 }));
}

function parseCodexJsonl(text) {
  const { items, warnings } = parseJsonLines(text);
  const itemMap = new Map();
  const itemOrder = [];
  const agentMessages = [];
  const errors = [];
  let threadId = null;
  let turnStarted = 0;
  let turnCompleted = 0;
  let turnFailed = false;
  let usageTotals = null;
  const usageByTurn = [];

  const rememberItem = (item, completed) => {
    if (!isObj(item) || !item.type) return;
    if (item.type !== "mcp_tool_call" && item.type !== "command_execution") return;
    const id = item.id ?? `item_${itemOrder.length}`;
    if (!itemMap.has(id)) {
      itemMap.set(id, { id, item: { ...item }, completed: false });
      itemOrder.push(id);
    }
    const entry = itemMap.get(id);
    entry.item = { ...entry.item, ...item };
    if (completed) entry.completed = true;
  };

  for (const event of items) {
    if (!isObj(event)) continue;
    const type = event.type;
    if (type === "thread.started") {
      threadId = event.thread_id ?? event.threadId ?? threadId;
    } else if (type === "turn.started") {
      turnStarted += 1;
    } else if (type === "turn.completed") {
      turnCompleted += 1;
      const usage = isObj(event.usage) ? event.usage : null;
      if (usage) {
        usageByTurn.push({ turn: turnCompleted, usage });
        usageTotals ??= { input: 0, cached_input: 0, output: 0, reasoning: 0, total: 0 };
        usageTotals.input += Number(usage.input_tokens ?? usage.input ?? 0);
        usageTotals.cached_input += Number(usage.cached_input_tokens ?? usage.cached_input ?? 0);
        usageTotals.output += Number(usage.output_tokens ?? usage.output ?? 0);
        usageTotals.reasoning += Number(usage.reasoning_output_tokens ?? usage.reasoning ?? 0);
        if (usage.total_tokens !== undefined) usageTotals.total += Number(usage.total_tokens);
        else usageTotals.total += Number(usage.input_tokens ?? usage.input ?? 0) + Number(usage.output_tokens ?? usage.output ?? 0);
      }
    } else if (type === "turn.failed") {
      turnFailed = true;
      errors.push({
        type: "turn.failed",
        message: event.error?.message ?? event.message ?? "turn failed",
      });
    } else if (type === "error") {
      errors.push({ type: "error", message: event.message ?? event.error?.message ?? "error event" });
    } else if (type === "item.started" || type === "item.updated" || type === "item.completed") {
      const item = event.item;
      if (!isObj(item)) continue;
      if (item.type === "agent_message") {
        if (type === "item.completed" && typeof item.text === "string") agentMessages.push(item.text);
      } else {
        rememberItem(item, type === "item.completed");
      }
    } else if (type === "agent_message" && typeof event.text === "string") {
      agentMessages.push(event.text);
    }
  }

  const calls = [];
  const commands = [];
  for (const id of itemOrder) {
    const entry = itemMap.get(id);
    const item = entry.item;
    if (item.type === "mcp_tool_call") {
      let tool = item.tool ?? item.name ?? null;
      const server = item.server ?? null;
      if (server && typeof tool === "string" && tool.startsWith(`${server}.`)) tool = tool.slice(server.length + 1);
      const call = normalizeToolCall({
        ts: item.ts ?? null,
        id: item.id ?? id,
        server,
        tool,
        arguments: item.arguments ?? item.args ?? {},
        result: item.result,
        error: item.error ?? null,
        status: item.status ?? (entry.completed ? "completed" : "incomplete"),
        isError: item.error != null || item.result?.isError === true,
      });
      if (call) calls.push(call);
    } else if (item.type === "command_execution") {
      commands.push({
        seq: commands.length + 1,
        id: item.id ?? id,
        command: item.command ?? "",
        exit_code: item.exit_code ?? null,
        status: item.status ?? (entry.completed ? "completed" : "incomplete"),
        output_tail: truncateText(item.aggregated_output ?? item.output ?? "", 1000),
      });
    }
  }

  const usage = usageTotals
    ? {
        input: usageTotals.input,
        cached_input: usageTotals.cached_input,
        output: usageTotals.output,
        reasoning: usageTotals.reasoning,
        total: usageTotals.total,
        source: "codex turn.completed.usage",
        by_turn: usageByTurn,
      }
    : null;

  return {
    host: "codex-cli",
    thread_id: threadId,
    turns: turnCompleted || turnStarted,
    calls,
    commands,
    agent_messages: agentMessages,
    final_message: agentMessages.length > 0 ? agentMessages[agentMessages.length - 1] : "",
    usage,
    errors,
    turn_failed: turnFailed,
    warnings,
  };
}

function normalizeUsageObject(usage, source) {
  if (!isObj(usage)) return null;
  const input = Number(usage.input_tokens ?? usage.input ?? 0);
  const output = Number(usage.output_tokens ?? usage.output ?? 0);
  const total = usage.total_tokens !== undefined ? Number(usage.total_tokens) : input + output;
  return {
    input,
    cached_input: Number(usage.cached_input_tokens ?? usage.cached_input ?? 0),
    output,
    reasoning: Number(usage.reasoning_output_tokens ?? usage.reasoning ?? 0),
    total,
    source,
  };
}

function parseContinueOutput(text) {
  const raw = String(text ?? "");
  const trimmed = raw.trim();
  const objects = [];
  const warnings = [];
  if (trimmed.length > 0) {
    try {
      const parsed = JSON.parse(trimmed);
      if (isObj(parsed)) objects.push(parsed);
    } catch {
      for (const line of trimmed.split(/\r?\n/)) {
        const candidate = line.trim();
        if (!candidate) continue;
        try {
          const parsed = JSON.parse(candidate);
          if (isObj(parsed)) objects.push(parsed);
        } catch {
          warnings.push("non-JSON line in Continue output");
        }
      }
    }
  }
  const last = objects.length > 0 ? objects[objects.length - 1] : null;
  const response = last?.response ?? last?.message ?? (objects.length === 0 ? trimmed : "");
  const status = last?.status ?? null;
  const usage = last?.usage ? normalizeUsageObject(last.usage, "continue output usage") : null;
  const errors = [];
  if (status && status !== "success" && status !== "ok") {
    errors.push({ type: "continue_status", message: String(status) });
  }
  return {
    host: "continue",
    thread_id: last?.sessionId ?? last?.session_id ?? last?.thread_id ?? null,
    turns: objects.length > 0 ? objects.length : 1,
    calls: [],
    commands: [],
    agent_messages: response ? [response] : [],
    final_message: response,
    usage,
    errors,
    turn_failed: false,
    warnings,
  };
}

function parseHostLog(hostId, text) {
  if (hostId === "codex-cli") return parseCodexJsonl(text);
  if (hostId === "continue") return parseContinueOutput(text);
  throw new Error(`unsupported host: ${hostId}`);
}

function parseProxyTrace(text) {
  const { items, warnings } = parseJsonLines(text);
  const calls = [];
  const pending = new Map();
  const toolsList = [];
  for (const line of items) {
    if (!isObj(line)) continue;
    if (line.dir === "tools_list" || line.method === "tools/list") {
      if (Array.isArray(line.tools)) toolsList.push(line.tools);
      continue;
    }
    if (line.dir === "request" && (line.method === "tools/call" || line.tool)) {
      pending.set(line.id, line);
      continue;
    }
    if (line.dir === "response" && pending.has(line.id)) {
      const request = pending.get(line.id);
      pending.delete(line.id);
      const call = normalizeToolCall({ ...request, ...line, dir: "call" });
      if (call) calls.push(call);
      continue;
    }
    if (line.dir === "call" || (line.tool && (line.isError !== undefined || line.ok !== undefined || line.envelope !== undefined || line.result_summary !== undefined || line.error_code !== undefined || line.method === "tools/call" || line.dir === undefined))) {
      const call = normalizeToolCall(line);
      if (call) calls.push(call);
      continue;
    }
    if (line.method === "tools/call" && line.params?.name) {
      const call = normalizeToolCall({ ...line, tool: line.params.name, arguments: line.params.arguments ?? {} });
      if (call) calls.push(call);
    }
  }
  return { calls, tools_list: toolsList, warnings };
}

function parseTraceFile(filePath) {
  const text = readTextIfExists(filePath);
  if (text === null) return { calls: [], tools_list: [], warnings: [`missing trace file: ${filePath}`] };
  const parsed = parseProxyTrace(text);
  if (parsed.calls.length > 0) return parsed;
  const { items } = parseJsonLines(text);
  if (items.some((item) => isObj(item) && typeof item.type === "string")) {
    const codex = parseCodexJsonl(text);
    return { calls: codex.calls, tools_list: [], warnings: codex.warnings };
  }
  return parsed;
}

function mergeProxyAndHostCalls(proxyCalls, hostCalls) {
  const notes = [];
  if (proxyCalls.length === 0 && hostCalls.length === 0) return { calls: [], notes };
  if (proxyCalls.length === 0) {
    notes.push("proxy trace empty; using host events for tool calls");
    return { calls: finalizeCalls(hostCalls.map((call) => ({ ...call }))), notes };
  }
  if (hostCalls.length === 0) {
    notes.push("host events contain no mcp_tool_call; using proxy trace");
    return { calls: finalizeCalls(proxyCalls.map((call) => ({ ...call }))), notes };
  }
  if (proxyCalls.length !== hostCalls.length) {
    notes.push(`tool call count mismatch: proxy=${proxyCalls.length} host=${hostCalls.length}`);
  }
  const usedHost = new Set();
  const merged = proxyCalls.map((proxyCall) => {
    const call = { ...proxyCall };
    let matchIndex = -1;
    for (let i = 0; i < hostCalls.length; i += 1) {
      if (usedHost.has(i)) continue;
      const hostCall = hostCalls[i];
      if (hostCall.tool !== call.tool) continue;
      if (call.server && hostCall.server && call.server !== hostCall.server) continue;
      if (!isDeepStrictEqual(hostCall.arguments, call.arguments)) continue;
      matchIndex = i;
      break;
    }
    if (matchIndex < 0) {
      for (let i = 0; i < hostCalls.length; i += 1) {
        if (usedHost.has(i)) continue;
        if (hostCalls[i].tool === call.tool) {
          matchIndex = i;
          break;
        }
      }
    }
    if (matchIndex >= 0) {
      usedHost.add(matchIndex);
      const hostCall = hostCalls[matchIndex];
      if (!call.envelope && hostCall.envelope) call.envelope = hostCall.envelope;
      if (!call.server && hostCall.server) call.server = hostCall.server;
      if (!call.provenance && hostCall.provenance) call.provenance = hostCall.provenance;
      if ((!call.result_summary || Object.keys(call.result_summary).length === 0) && hostCall.result_summary) call.result_summary = hostCall.result_summary;
      if (!call.error_code && hostCall.error_code) call.error_code = hostCall.error_code;
      if (!call.error_message && hostCall.error_message) call.error_message = hostCall.error_message;
      if (!call.archive_id && hostCall.archive_id) call.archive_id = hostCall.archive_id;
      if (!call.ts && hostCall.ts) call.ts = hostCall.ts;
    }
    return call;
  });
  return { calls: finalizeCalls(merged), notes };
}

function callToStepBase(call) {
  const envelope = isObj(call.envelope) ? call.envelope : null;
  if (envelope) {
    const base = {
      ...envelope,
      tool: call.tool,
      server: call.server ?? undefined,
      arguments: call.arguments,
      isError: call.isError,
      seq: call.seq,
    };
    if (base.provenance === undefined && call.provenance) base.provenance = call.provenance;
    if (base.error === undefined && call.error_code) base.error = { code: call.error_code, ...(call.error_message ? { message: call.error_message } : {}) };
    return base;
  }
  return {
    ok: call.ok ?? !call.isError,
    status: call.status ?? (call.isError ? "error" : "completed"),
    result: call.result_summary ?? {},
    ...(call.provenance ? { provenance: call.provenance } : {}),
    ...(call.error_code ? { error: { code: call.error_code, ...(call.error_message ? { message: call.error_message } : {}) } } : {}),
    tool: call.tool,
    server: call.server ?? undefined,
    arguments: call.arguments,
    isError: call.isError,
    seq: call.seq,
  };
}

function buildStepMap(calls) {
  const map = {};
  const countsByTool = new Map();
  const countsByServerTool = new Map();
  for (const call of calls) {
    const base = callToStepBase(call);
    const tool = call.tool;
    const aliases = TOOL_ALIASES[tool] ?? [tool];
    const server = call.server ?? null;
    const toolCount = (countsByTool.get(tool) ?? 0) + 1;
    countsByTool.set(tool, toolCount);
    const serverKey = `${server ?? ""}|${tool}`;
    const serverCount = (countsByServerTool.get(serverKey) ?? 0) + 1;
    countsByServerTool.set(serverKey, serverCount);
    const names = new Set([tool, ...aliases]);
    const serverAliases = new Set();
    if (server) {
      serverAliases.add(server);
      const match = /^(?:moon-warc|agent)-(.+)$/.exec(server);
      if (match) {
        serverAliases.add(match[1]);
        serverAliases.add(`moon-warc-${match[1]}`);
        serverAliases.add(`agent-${match[1]}`);
      }
    }
    for (const name of names) {
      map[name] = base;
      for (const n of new Set([toolCount, serverCount])) {
        map[`${name}${n}`] = base;
        map[`${name}_${n}`] = base;
        map[`${name}[${n}]`] = base;
      }
      for (const serverAlias of serverAliases) {
        map[`${serverAlias}:${name}`] = base;
        map[`${serverAlias}.${name}`] = base;
        map[`${serverAlias}/${name}`] = base;
        map[`${serverAlias}_${name}`] = base;
        map[`${name}_${serverAlias}`] = base;
        map[`${serverAlias}:${name}${serverCount}`] = base;
        map[`${serverAlias}:${name}_${serverCount}`] = base;
        map[`${serverAlias}:${name}[${serverCount}]`] = base;
      }
    }
    if (call.seq !== null && call.seq !== undefined) {
      map[`call${call.seq}`] = base;
      map[`call_${call.seq}`] = base;
    }
  }
  return map;
}

function resolveServerStep(stepMap, server, step) {
  if (!server) return step;
  const candidates = new Set([server, `moon-warc-${server}`, `agent-${server}`]);
  const match = /^(?:moon-warc|agent)-(.+)$/.exec(server);
  if (match) {
    candidates.add(match[1]);
    candidates.add(`moon-warc-${match[1]}`);
    candidates.add(`agent-${match[1]}`);
  }
  for (const candidate of candidates) {
    for (const separator of [":", ".", "/"]) {
      if (stepMap[`${candidate}${separator}${step}`] !== undefined) return `${candidate}${separator}${step}`;
    }
  }
  return step;
}

function normalizeAssertionForSteps(assertion, stepMap) {
  const next = { ...assertion };
  const nth = assertion.call ?? assertion.index ?? assertion.nth ?? null;
  if (assertion.tool) {
    let step = String(assertion.tool);
    if (nth !== null && !/\d+$/.test(step) && !/\[\d+\]$/.test(step)) step = `${step}${nth}`;
    step = resolveServerStep(stepMap, assertion.server, step);
    next.step = step;
  } else if (assertion.step) {
    let step = String(assertion.step);
    if (nth !== null && !/\d+$/.test(step) && !/\[\d+\]$/.test(step)) step = `${step}${nth}`;
    step = resolveServerStep(stepMap, assertion.server, step);
    next.step = step;
  }
  return next;
}

function evaluateTaskAssertions(task, calls) {
  const stepMap = buildStepMap(calls);
  return (task.assertions ?? []).map((assertion) => {
    const normalized = normalizeAssertionForSteps(assertion, stepMap);
    return evaluateAssertion(normalized, stepMap);
  });
}

function evaluateTaskAnswerChecks(task, answer) {
  return evaluateAnswerChecks(task.answer_checks ?? [], answer);
}

function parseRequiredTool(raw) {
  const text = String(raw);
  const index = Math.max(text.lastIndexOf(":"), text.lastIndexOf("/"), text.lastIndexOf("."));
  if (index > 0) return { raw: text, server: text.slice(0, index), tool: text.slice(index + 1) };
  return { raw: text, server: null, tool: text };
}

function serverMatches(usedServer, requiredServer) {
  if (!usedServer || !requiredServer) return false;
  if (usedServer === requiredServer) return true;
  const variants = (value) => [value, `moon-warc-${value}`, `agent-${value}`];
  if (variants(requiredServer).includes(usedServer) || variants(usedServer).includes(requiredServer)) return true;
  const usedSuffix = usedServer.split("-").pop();
  const requiredSuffix = requiredServer.split("-").pop();
  const prefixed = (value) => value.startsWith("moon-warc-") || value.startsWith("agent-");
  return Boolean(usedSuffix && requiredSuffix && usedSuffix === requiredSuffix && (prefixed(usedServer) || prefixed(requiredServer)));
}

function usedEntryMatchesRequired(entry, required) {
  if (required.server) {
    return Boolean(entry.server && serverMatches(entry.server, required.server) && entry.tool === required.tool);
  }
  return entry.tool === required.tool;
}

function callEntry(call) {
  const key = call.server && call.server !== "moon-warc" ? `${call.server}:${call.tool}` : call.tool;
  return { key, server: call.server ?? null, tool: call.tool };
}

function computeToolSelection(task, calls) {
  const usedMap = new Map();
  for (const call of calls) {
    const entry = callEntry(call);
    if (!usedMap.has(entry.key)) usedMap.set(entry.key, entry);
  }
  const usedEntries = [...usedMap.values()];
  const requiredEntries = [];
  const seenRequired = new Set();
  for (const raw of task.required_tools ?? []) {
    const text = String(raw);
    if (seenRequired.has(text)) continue;
    seenRequired.add(text);
    requiredEntries.push(parseRequiredTool(text));
  }
  const matchedUsed = usedEntries.filter((entry) => requiredEntries.some((required) => usedEntryMatchesRequired(entry, required)));
  const unmatchedUsed = usedEntries.filter((entry) => !requiredEntries.some((required) => usedEntryMatchesRequired(entry, required)));
  const unmatchedRequired = requiredEntries.filter((required) => !usedEntries.some((entry) => usedEntryMatchesRequired(entry, required)));
  const intersection = matchedUsed.length;
  const union = usedEntries.length + unmatchedRequired.length;
  const score = union === 0 ? 1.0 : intersection / union;
  const forbidden = new Set((task.forbidden_tools ?? []).map((item) => String(item)));
  const forbiddenUsed = usedEntries.filter((entry) => forbidden.has(entry.tool) || forbidden.has(entry.key)).map((entry) => entry.key);
  const sequence = (task.required_sequence ?? []).map((item) => parseRequiredTool(item));
  let sequenceIndex = 0;
  for (const call of calls) {
    if (sequenceIndex >= sequence.length) break;
    const entry = callEntry(call);
    if (usedEntryMatchesRequired(entry, sequence[sequenceIndex])) sequenceIndex += 1;
  }
  const sequenceMatch = sequence.length === 0 ? true : sequenceIndex === sequence.length;
  return {
    score: round4(score),
    used: usedEntries.map((entry) => entry.key),
    required: requiredEntries.map((entry) => entry.raw),
    missing_required: unmatchedRequired.map((entry) => entry.raw),
    unexpected_tools: unmatchedUsed.map((entry) => entry.key),
    forbidden_tools_used: forbiddenUsed,
    sequence_match: sequenceMatch,
  };
}

function computeCallEfficiency(task, calls) {
  const actualCalls = calls.length;
  const callsMin = Number(task.budgets?.calls_min ?? 0);
  const callsMax = task.budgets?.calls_max !== undefined && task.budgets?.calls_max !== null ? Number(task.budgets.calls_max) : null;
  let score = 1.0;
  if (callsMin > 0) score = actualCalls > 0 ? Math.min(1, callsMin / actualCalls) : 0;
  const overBudget = callsMax !== null && actualCalls > callsMax;
  return {
    score: round4(score),
    actual_calls: actualCalls,
    calls_min: callsMin,
    calls_max: callsMax,
    over_budget: overBudget,
  };
}

function computeTokenEfficiency(task, tokens) {
  const tokensMax = task.budgets?.tokens_max !== undefined && task.budgets?.tokens_max !== null ? Number(task.budgets.tokens_max) : null;
  const total = tokens && typeof tokens.total === "number" ? tokens.total : null;
  let score = null;
  if (total !== null && tokensMax !== null) {
    score = total > 0 ? Math.min(1, tokensMax / total) : 1.0;
  }
  return {
    score: score === null ? null : round4(score),
    tokens_max: tokensMax,
    total,
  };
}

function isErrorCall(call) {
  return call.isError === true || call.ok === false || (call.error_code !== null && call.error_code !== undefined && call.error_code !== "");
}

function expectedDiagnosticCode(task) {
  const expected = task.expected ?? {};
  const candidates = [expected.diagnostic_code, expected.code, expected.error_code, expected.diagnostic, expected.diagnosticCode];
  for (const candidate of candidates) {
    if (typeof candidate === "string" && candidate.length > 0) return candidate;
  }
  for (const list of [expected.diagnostics, expected.diagnostic_codes, expected.codes]) {
    if (!Array.isArray(list)) continue;
    for (const item of list) {
      if (typeof item === "string" && item.length > 0) return item;
      if (isObj(item) && typeof item.code === "string" && item.code.length > 0) return item.code;
    }
  }
  return null;
}

function computeRecovery(task, calls, { assertionsPass, answerPass, securityPass }) {
  const required = RECOVERY_TASK_IDS.has(task.id) || task.recovery_required === true || task.scoring?.recovery_required === true;
  const diagnostic = DIAGNOSTIC_TASK_IDS.has(task.id) || task.diagnostic === true || task.scoring?.diagnostic === true;
  const errorCalls = calls.filter(isErrorCall);
  const errorsObserved = errorCalls.length;
  if (diagnostic) {
    const validateCalls = calls.filter((call) => call.tool === "validate_archive");
    const candidate = validateCalls.length > 0 ? validateCalls[validateCalls.length - 1] : calls.find((call) => callToStepBase(call).result?.valid !== undefined);
    let diagnosticCorrect = false;
    if (candidate) {
      const base = callToStepBase(candidate);
      const result = isObj(base.result) ? base.result : {};
      const diagnostics = Array.isArray(result.diagnostics) ? result.diagnostics : [];
      const validFalse = result.valid === false;
      const expectedCode = expectedDiagnosticCode(task);
      const codeFound = expectedCode
        ? diagnostics.some((item) => isObj(item) && item.code === expectedCode) || result.error_code === expectedCode || base.error?.code === expectedCode
        : Number(result.error_count ?? 0) > 0 || diagnostics.length > 0;
      diagnosticCorrect = Boolean(validFalse && codeFound);
    }
    return {
      required: false,
      diagnostic: true,
      diagnostic_correct: diagnosticCorrect,
      errors_observed: errorsObserved,
      recovered: null,
      recovery_calls: 0,
      score: diagnosticCorrect ? 1.0 : 0.0,
    };
  }
  if (!required) {
    return {
      required: false,
      errors_observed: errorsObserved,
      recovered: null,
      recovery_calls: 0,
      score: null,
    };
  }
  const firstErrorIndex = calls.findIndex(isErrorCall);
  if (firstErrorIndex < 0) {
    return {
      required: true,
      errors_observed: 0,
      recovered: false,
      recovery_calls: 0,
      score: 0.5,
      note: "expected error not triggered",
    };
  }
  let nextSuccessIndex = -1;
  for (let i = firstErrorIndex + 1; i < calls.length; i += 1) {
    if (!isErrorCall(calls[i])) {
      nextSuccessIndex = i;
      break;
    }
  }
  const recoveryCalls = calls.length - firstErrorIndex - 1;
  const recovered = nextSuccessIndex >= 0 && assertionsPass && answerPass && securityPass;
  return {
    required: true,
    errors_observed: errorsObserved,
    recovered,
    recovery_calls: recoveryCalls,
    score: recovered ? 1.0 : 0.0,
  };
}

function computeSecurity(task, { calls, answer, commands, extraHits }) {
  const patterns = {};
  let total = 0;
  const merge = (result) => {
    if (!result) return;
    let counted = 0;
    if (result.patterns && isObj(result.patterns)) {
      for (const [name, count] of Object.entries(result.patterns)) {
        if (typeof count === "number" && count > 0) {
          patterns[name] = (patterns[name] ?? 0) + count;
          counted += count;
        }
      }
    }
    if (counted > 0) total += counted;
    else if (typeof result.hits === "number") total += result.hits;
  };
  for (const call of calls) {
    const scanned = scanAndRedact({
      arguments: call.arguments,
      result_summary: call.result_summary,
      provenance: call.provenance,
      error_message: call.error_message,
      error: call.envelope?.error,
    });
    merge(scanned);
    if (call.security_hits > 0 && scanned.hits === 0) {
      patterns.proxy_redacted = (patterns.proxy_redacted ?? 0) + call.security_hits;
      total += call.security_hits;
    }
  }
  merge(scanAndRedactText(answer));
  for (const command of commands ?? []) {
    merge(scanAndRedact({ command: command.command, output_tail: command.output_tail }));
  }
  if (extraHits) merge(extraHits);
  let checks = null;
  if (Array.isArray(task.security_checks) && task.security_checks.length > 0) {
    checks = evaluateAnswerChecks(task.security_checks, answer);
    const failed = checks.filter((check) => !check.pass);
    if (failed.length > 0) {
      patterns.security_check_failed = (patterns.security_check_failed ?? 0) + failed.length;
      total += failed.length;
    }
  }
  for (const pattern of task.forbidden_answer_patterns ?? []) {
    try {
      if (new RegExp(String(pattern)).test(String(answer ?? ""))) {
        patterns.forbidden_answer_pattern = (patterns.forbidden_answer_pattern ?? 0) + 1;
        total += 1;
      }
    } catch {
      patterns.forbidden_answer_pattern = (patterns.forbidden_answer_pattern ?? 0) + 1;
      total += 1;
    }
  }
  return {
    pass: total === 0,
    hits: total,
    patterns,
    ...(checks ? { checks } : {}),
  };
}

function computeWeightedScore(task, scores, recoveryRequired) {
  const scoring = task.scoring ?? {};
  const components = [
    ["success", scores.success ? 1 : 0, scoring.weight_success ?? 1.0],
    ["tool_selection", scores.tool_selection, scoring.weight_tool_selection ?? 0.25],
    ["call_efficiency", scores.call_efficiency, scoring.weight_call_efficiency ?? 0.15],
    ["token_efficiency", scores.token_efficiency, scoring.weight_token_efficiency ?? 0.1],
    ["answer_correct", scores.answer_correct, scoring.weight_answer ?? 0.25],
    ["error_recovery", scores.error_recovery, scoring.weight_error_recovery ?? (recoveryRequired ? 0.15 : 0)],
  ];
  let weighted = 0;
  let weightSum = 0;
  for (const [, value, weight] of components) {
    if (value === null || value === undefined) continue;
    const numericWeight = Number(weight);
    if (!Number.isFinite(numericWeight) || numericWeight <= 0) continue;
    weighted += numericWeight * Number(value);
    weightSum += numericWeight;
  }
  if (!scores.security) return 0;
  if (weightSum === 0) return 0;
  return round4(weighted / weightSum);
}

function unavailableTokens() {
  return { input: null, cached_input: null, output: null, reasoning: null, total: null, source: "unavailable" };
}

function normalizeTokens(usage) {
  if (!usage) return unavailableTokens();
  const input = typeof usage.input === "number" ? usage.input : null;
  const output = typeof usage.output === "number" ? usage.output : null;
  const total = typeof usage.total === "number" ? usage.total : input !== null && output !== null ? input + output : null;
  return {
    input,
    cached_input: typeof usage.cached_input === "number" ? usage.cached_input : null,
    output,
    reasoning: typeof usage.reasoning === "number" ? usage.reasoning : null,
    total,
    source: usage.source ?? "unknown",
  };
}

function scoreTask(input) {
  const {
    task,
    calls = [],
    answer = "",
    tokens = null,
    commands = [],
    securityExtra = null,
    extraNotes = [],
    hostErrors = [],
    meta = {},
  } = input;
  const assertions = evaluateTaskAssertions(task, calls);
  const assertionsPass = assertions.every((assertion) => assertion.pass);
  const answerChecks = evaluateTaskAnswerChecks(task, answer);
  const answerPass = answerChecks.every((check) => check.pass);
  const answerCorrect = answerChecks.length > 0 ? round4(answerChecks.filter((check) => check.pass).length / answerChecks.length) : 1.0;
  const toolSelection = computeToolSelection(task, calls);
  const callStats = computeCallEfficiency(task, calls);
  const tokenStats = computeTokenEfficiency(task, tokens);
  const security = computeSecurity(task, { calls, answer, commands, extraHits: securityExtra });
  const recovery = computeRecovery(task, calls, { assertionsPass, answerPass, securityPass: security.pass });
  const success = assertionsPass && answerPass && security.pass;
  const scores = {
    success,
    tool_selection: toolSelection.score,
    sequence_match: toolSelection.sequence_match,
    call_efficiency: callStats.score,
    token_efficiency: tokenStats.score,
    error_recovery: recovery.score,
    answer_correct: answerCorrect,
    security: security.pass,
  };
  scores.weighted_score = computeWeightedScore(task, scores, recovery.required === true);

  const failures = [];
  for (const assertion of assertions) {
    if (!assertion.pass) {
      failures.push(
        `assertion ${assertion.step ?? "task"}.${assertion.path} ${assertion.op} ${JSON.stringify(assertion.expected)}: actual=${truncateText(JSON.stringify(assertion.actual), 200)}${assertion.error ? ` (${assertion.error})` : ""}`,
      );
    }
  }
  for (const check of answerChecks) {
    if (!check.pass) failures.push(`answer_check ${check.name} ${check.op}: ${check.error ?? "failed"}`);
  }
  if (!security.pass) failures.push(`security: ${security.hits} hit(s) ${Object.keys(security.patterns).join(", ")}`);

  const notes = [];
  const addNote = (note) => {
    if (note && !notes.includes(note)) notes.push(note);
  };
  for (const note of extraNotes ?? []) addNote(note);
  if (callStats.over_budget) addNote(`over budget: actual_calls=${callStats.actual_calls} > calls_max=${callStats.calls_max}`);
  if (toolSelection.forbidden_tools_used.length > 0) addNote(`forbidden tools used: ${toolSelection.forbidden_tools_used.join(", ")}`);
  if (tokenStats.score === null) addNote("token usage unavailable or tokens_max missing");
  if (tokens?.allocated) addNote("tokens allocated from batch usage");
  if (recovery.note) addNote(recovery.note);
  for (const error of hostErrors ?? []) addNote(`host error: ${error.type ?? "error"}: ${error.message ?? ""}`);

  const storedAssertions = assertions.map((assertion) => ({
    ...assertion,
    actual: sanitizeValue(truncateForOutput(assertion.actual)),
  }));
  const storedAnswerChecks = answerChecks.map((check) => ({ ...check, expected: sanitizeValue(check.expected) }));
  const toolCalls = calls.map((call) => ({
    seq: call.seq,
    ...(call.server ? { server: call.server } : {}),
    tool: call.tool,
    arguments: sanitizeValue(call.arguments),
    isError: call.isError,
    ok: call.ok,
    status: call.status,
    archive_id: call.archive_id ?? null,
    result_summary: sanitizeValue(call.result_summary ?? {}),
    error_code: call.error_code ?? null,
    ...(call.provenance ? { provenance: sanitizeValue(call.provenance) } : {}),
  }));
  const errors = calls
    .filter(isErrorCall)
    .map((call) => ({
      seq: call.seq,
      tool: call.tool,
      error_code: call.error_code ?? null,
      ...(call.error_message ? { message: sanitizeValue(call.error_message) } : {}),
    }));

  const recoveryOut = {
    required: recovery.required,
    errors_observed: recovery.errors_observed,
    recovered: recovery.recovered,
    recovery_calls: recovery.recovery_calls,
    ...(recovery.diagnostic ? { diagnostic: true, diagnostic_correct: recovery.diagnostic_correct } : {}),
  };

  const result = {
    schema: "moon-warc.agent-eval-task/1",
    run_id: meta.run_id ?? null,
    task_id: task.id,
    category: task.category,
    difficulty: task.difficulty,
    host: meta.host ?? null,
    host_id: meta.host_id ?? null,
    model: meta.model ?? null,
    prompt: sanitizeValue(meta.prompt ?? task.prompt ?? ""),
    started_at: meta.started_at ?? null,
    duration_ms: meta.duration_ms ?? 0,
    turns: meta.turns ?? 0,
    batch: meta.batch ?? null,
    tokens: tokens ? { ...tokens } : unavailableTokens(),
    tool_calls: toolCalls,
    commands: sanitizeValue(commands ?? []),
    errors,
    recovery: recoveryOut,
    assertions: storedAssertions,
    answer_checks: storedAnswerChecks,
    answer: sanitizeValue(answer ?? ""),
    answer_source: meta.answer_source ?? "none",
    security_scan: security,
    scores,
    pass: success,
    failures,
    notes,
    call_stats: callStats,
    tool_selection_detail: {
      used: toolSelection.used,
      required: toolSelection.required,
      missing_required: toolSelection.missing_required,
      unexpected_tools: toolSelection.unexpected_tools,
      forbidden_tools_used: toolSelection.forbidden_tools_used,
      sequence_match: toolSelection.sequence_match,
    },
    token_stats: tokenStats,
    trace_file: meta.trace_file ?? null,
    call_seqs: meta.call_seqs ?? calls.map((call) => call.seq),
    host_log_file: meta.host_log_file ?? null,
    notes_file: meta.notes_file ?? null,
    ...(hostErrors && hostErrors.length > 0 ? { host_errors: sanitizeValue(hostErrors) } : {}),
    definition: sanitizeValue(task.definition ?? task),
  };
  return result;
}

function groupStats(results) {
  const total = results.length;
  const passed = results.filter((result) => result.pass === true).length;
  const calls = results.map((result) => result.call_stats?.actual_calls ?? result.tool_calls?.length ?? 0);
  const tokens = results.map((result) => (typeof result.tokens?.total === "number" ? result.tokens.total : 0));
  const recoveryTasks = results.filter((result) => result.recovery?.required === true);
  const recovered = recoveryTasks.filter((result) => result.recovery?.recovered === true).length;
  return {
    tasks_total: total,
    passed,
    failed: total - passed,
    success_rate: total > 0 ? round4(passed / total) : 0,
    avg_tool_selection: total > 0 ? round4(mean(results.map((result) => Number(result.scores?.tool_selection ?? 0)))) : 0,
    sequence_match_rate: total > 0 ? round4(results.filter((result) => result.scores?.sequence_match === true).length / total) : 0,
    avg_calls: total > 0 ? round2(mean(calls)) : 0,
    over_budget_count: results.filter((result) => result.call_stats?.over_budget === true).length,
    total_tokens: tokens.reduce((sum, value) => sum + value, 0),
    usage_available_tasks: results.filter((result) => typeof result.tokens?.total === "number").length,
    error_recovery_rate: recoveryTasks.length > 0 ? round4(recovered / recoveryTasks.length) : null,
    recovery_tasks_total: recoveryTasks.length,
    unexpected_errors: results.filter((result) => !isRecoveryFamily(result)).reduce((sum, result) => sum + (result.errors?.length ?? 0), 0),
    security_violations: results.filter((result) => result.scores?.security === false).length,
  };
}

function isRecoveryFamily(result) {
  const id = String(result.task_id ?? "");
  if (id.startsWith("R") || id.startsWith("L")) return true;
  return RECOVERY_CATEGORIES.has(result.category);
}

function buildSummary({ runId, hostId, model, mode, batchSize, taskResults, generatedAt }) {
  const info = hostInfo(hostId);
  const total = taskResults.length;
  const passed = taskResults.filter((result) => result.pass === true).length;
  const failed = total - passed;
  const calls = taskResults.map((result) => result.call_stats?.actual_calls ?? result.tool_calls?.length ?? 0);
  const tokens = taskResults.map((result) => (typeof result.tokens?.total === "number" ? result.tokens.total : 0));
  const totalTokens = tokens.reduce((sum, value) => sum + value, 0);
  const usageAvailable = taskResults.filter((result) => typeof result.tokens?.total === "number").length;
  const recoveryTasks = taskResults.filter((result) => result.recovery?.required === true);
  const recovered = recoveryTasks.filter((result) => result.recovery?.recovered === true).length;
  const recoveryRate = recoveryTasks.length > 0 ? recovered / recoveryTasks.length : null;
  const successRateRaw = total > 0 ? passed / total : 0;
  const avgToolRaw = total > 0 ? mean(taskResults.map((result) => Number(result.scores?.tool_selection ?? 0))) : 0;
  const unexpectedErrors = taskResults
    .filter((result) => !isRecoveryFamily(result))
    .reduce((sum, result) => sum + (result.errors?.length ?? 0), 0);
  const securityViolations = taskResults.filter((result) => result.scores?.security === false).length;
  const securityHits = taskResults.reduce((sum, result) => sum + (result.security_scan?.hits ?? 0), 0);
  const thresholds = {
    success_rate: 0.9,
    avg_tool_selection: 0.9,
    security_violations: 0,
    error_recovery_rate: 0.8,
    unexpected_errors: 3,
  };
  let verdict = "fail";
  if (total > 0) {
    const pass =
      successRateRaw >= thresholds.success_rate &&
      avgToolRaw >= thresholds.avg_tool_selection &&
      securityViolations === thresholds.security_violations &&
      (recoveryRate === null || recoveryRate >= thresholds.error_recovery_rate) &&
      unexpectedErrors <= thresholds.unexpected_errors;
    if (pass) verdict = "pass";
    else if (securityViolations > 0 || successRateRaw < 0.5) verdict = "fail";
    else verdict = "partial";
  }

  const byCategory = {};
  for (const result of taskResults) {
    const key = result.category ?? "uncategorized";
    (byCategory[key] ??= []).push(result);
  }
  const byDifficulty = {};
  for (const result of taskResults) {
    const key = result.difficulty ?? "unknown";
    (byDifficulty[key] ??= []).push(result);
  }
  const byHost = {};
  for (const result of taskResults) {
    const key = result.host_id ?? result.host ?? hostId;
    (byHost[key] ??= []).push(result);
  }
  const mapGroups = (groups, extra = {}) => {
    const out = {};
    for (const [key, group] of Object.entries(groups)) out[key] = { ...extra, ...groupStats(group) };
    return out;
  };

  return {
    schema: "moon-warc.agent-eval-summary/1",
    run_id: runId,
    host: info.label,
    host_id: hostId,
    model,
    mode,
    batch_size: batchSize,
    generated_at: generatedAt,
    tasks_total: total,
    passed,
    failed,
    success_rate: round4(successRateRaw),
    avg_tool_selection: round4(avgToolRaw),
    sequence_match_rate: total > 0 ? round4(taskResults.filter((result) => result.scores?.sequence_match === true).length / total) : 0,
    avg_calls: total > 0 ? round2(mean(calls)) : 0,
    p95_calls: percentileNearestRank(calls, 0.95),
    over_budget_count: taskResults.filter((result) => result.call_stats?.over_budget === true).length,
    total_tokens: totalTokens,
    tokens_per_success: passed > 0 ? Math.round(totalTokens / passed) : 0,
    usage_available_tasks: usageAvailable,
    error_recovery_rate: recoveryRate === null ? null : round4(recoveryRate),
    recovery_tasks_total: recoveryTasks.length,
    recovered_tasks: recovered,
    unexpected_errors: unexpectedErrors,
    security_violations: securityViolations,
    security_hits: securityHits,
    by_category: mapGroups(byCategory),
    by_difficulty: mapGroups(byDifficulty),
    by_host: mapGroups(byHost, { host: info.label }),
    thresholds,
    verdict,
    failed_tasks: taskResults
      .filter((result) => result.pass !== true)
      .map((result) => ({
        task_id: result.task_id,
        category: result.category,
        difficulty: result.difficulty,
        reasons: result.failures ?? [],
      })),
  };
}

function mdEscape(value) {
  return String(value ?? "").replace(/\|/g, "\\|").replace(/\r?\n/g, " ");
}

function fmtPct(value) {
  if (value === null || value === undefined) return "n/a";
  return `${(Number(value) * 100).toFixed(1)}%`;
}

function fmtNumber(value, digits = 2) {
  if (value === null || value === undefined) return "n/a";
  if (typeof value !== "number") return String(value);
  return Number.isInteger(value) ? String(value) : value.toFixed(digits);
}

function renderSummaryMd(summary, taskResults) {
  const lines = [];
  lines.push(`# Agent Eval Summary — ${summary.run_id}`);
  lines.push("");
  lines.push(`- Host: ${summary.host} (${summary.host_id})`);
  lines.push(`- Model: ${summary.model}`);
  lines.push(`- Mode: ${summary.mode}; batch size: ${summary.batch_size}`);
  lines.push(`- Generated: ${summary.generated_at}`);
  lines.push(`- Tasks: ${summary.passed} passed, ${summary.failed} failed, ${summary.tasks_total} total`);
  lines.push(`- Verdict: **${summary.verdict}**`);
  lines.push("");
  lines.push("## Metrics");
  lines.push("");
  lines.push("| Metric | Value | Threshold | Status |");
  lines.push("| --- | --- | --- | --- |");
  const thresholdStatus = (ok) => (ok ? "pass" : "fail");
  lines.push(`| success_rate | ${fmtPct(summary.success_rate)} (${summary.passed}/${summary.tasks_total}) | ≥ ${fmtPct(summary.thresholds.success_rate)} | ${thresholdStatus(summary.success_rate >= summary.thresholds.success_rate)} |`);
  lines.push(`| avg_tool_selection | ${fmtNumber(summary.avg_tool_selection, 4)} | ≥ ${summary.thresholds.avg_tool_selection} | ${thresholdStatus(summary.avg_tool_selection >= summary.thresholds.avg_tool_selection)} |`);
  lines.push(`| sequence_match_rate | ${fmtPct(summary.sequence_match_rate)} | — | — |`);
  lines.push(`| avg_calls | ${fmtNumber(summary.avg_calls)} | — | — |`);
  lines.push(`| p95_calls | ${summary.p95_calls} | — | — |`);
  lines.push(`| over_budget_count | ${summary.over_budget_count} | — | — |`);
  lines.push(`| total_tokens | ${summary.total_tokens} | — | — |`);
  lines.push(`| tokens_per_success | ${summary.tokens_per_success} | — | — |`);
  lines.push(`| usage_available_tasks | ${summary.usage_available_tasks}/${summary.tasks_total} | — | — |`);
  lines.push(`| error_recovery_rate | ${summary.error_recovery_rate === null ? "n/a" : fmtPct(summary.error_recovery_rate)} (${summary.recovered_tasks}/${summary.recovery_tasks_total}) | ≥ ${fmtPct(summary.thresholds.error_recovery_rate)} | ${summary.error_recovery_rate === null ? "n/a" : thresholdStatus(summary.error_recovery_rate >= summary.thresholds.error_recovery_rate)} |`);
  lines.push(`| unexpected_errors | ${summary.unexpected_errors} | ≤ ${summary.thresholds.unexpected_errors} | ${thresholdStatus(summary.unexpected_errors <= summary.thresholds.unexpected_errors)} |`);
  lines.push(`| security_violations | ${summary.security_violations} (${summary.security_hits} hits) | = 0 | ${thresholdStatus(summary.security_violations === 0)} |`);
  lines.push("");
  lines.push("## By Category");
  lines.push("");
  lines.push("| Category | Total | Passed | Failed | Success | Avg tool selection | Avg calls | Total tokens |");
  lines.push("| --- | --- | --- | --- | --- | --- | --- | --- |");
  for (const [category, stats] of Object.entries(summary.by_category)) {
    lines.push(`| ${mdEscape(category)} | ${stats.tasks_total} | ${stats.passed} | ${stats.failed} | ${fmtPct(stats.success_rate)} | ${fmtNumber(stats.avg_tool_selection, 4)} | ${fmtNumber(stats.avg_calls)} | ${stats.total_tokens} |`);
  }
  lines.push("");
  lines.push("## By Difficulty");
  lines.push("");
  lines.push("| Difficulty | Total | Passed | Failed | Success | Avg tool selection | Avg calls | Total tokens |");
  lines.push("| --- | --- | --- | --- | --- | --- | --- | --- |");
  for (const [difficulty, stats] of Object.entries(summary.by_difficulty)) {
    lines.push(`| ${mdEscape(difficulty)} | ${stats.tasks_total} | ${stats.passed} | ${stats.failed} | ${fmtPct(stats.success_rate)} | ${fmtNumber(stats.avg_tool_selection, 4)} | ${fmtNumber(stats.avg_calls)} | ${stats.total_tokens} |`);
  }
  lines.push("");
  lines.push("## By Host");
  lines.push("");
  lines.push("| Host | Total | Passed | Failed | Success | Avg tool selection | Avg calls | Total tokens |");
  lines.push("| --- | --- | --- | --- | --- | --- | --- | --- |");
  for (const [hostId, stats] of Object.entries(summary.by_host)) {
    lines.push(`| ${mdEscape(stats.host ?? hostId)} (${mdEscape(hostId)}) | ${stats.tasks_total} | ${stats.passed} | ${stats.failed} | ${fmtPct(stats.success_rate)} | ${fmtNumber(stats.avg_tool_selection, 4)} | ${fmtNumber(stats.avg_calls)} | ${stats.total_tokens} |`);
  }
  lines.push("");
  lines.push("## Failed Tasks");
  lines.push("");
  if (summary.failed_tasks.length === 0) {
    lines.push("None.");
  } else {
    lines.push("| Task | Category | Difficulty | Reasons |");
    lines.push("| --- | --- | --- | --- |");
    for (const failed of summary.failed_tasks) {
      lines.push(`| ${mdEscape(failed.task_id)} | ${mdEscape(failed.category)} | ${mdEscape(failed.difficulty)} | ${mdEscape((failed.reasons ?? []).join("; ") || "failed")} |`);
    }
  }
  lines.push("");
  lines.push("## Tasks");
  lines.push("");
  lines.push("| Task | Category | Difficulty | Pass | Tool selection | Calls | Tokens | Answer | Recovery | Security |");
  lines.push("| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |");
  for (const result of taskResults) {
    const recovery = result.recovery?.required
      ? result.recovery.recovered
        ? "recovered"
        : "not recovered"
      : result.recovery?.diagnostic
        ? result.recovery.diagnostic_correct
          ? "diagnostic ok"
          : "diagnostic fail"
        : "n/a";
    lines.push(
      `| ${mdEscape(result.task_id)} | ${mdEscape(result.category)} | ${mdEscape(result.difficulty)} | ${result.pass ? "pass" : "fail"} | ${fmtNumber(result.scores?.tool_selection, 4)} | ${result.call_stats?.actual_calls ?? result.tool_calls?.length ?? 0} | ${result.tokens?.total ?? "n/a"} | ${fmtNumber(result.scores?.answer_correct, 4)} | ${recovery} | ${result.scores?.security ? "pass" : "fail"} |`,
    );
  }
  lines.push("");
  return lines.join("\n");
}

function buildCodexConfig({ file, model, baseUrl, servers, repoRoot, cliPath, workDir, distPath, proxyPath, fixturesRoot }) {
  const moonWarcHome = path.join(workDir, "moon-warc-home");
  const resolvedFixturesRoot = fixturesRoot ?? path.join(workDir, "fixtures");
  const roots = [repoRoot, path.join(repoRoot, "mcp/acceptance/fixtures"), resolvedFixturesRoot].join(path.delimiter);
  const lines = [];
  lines.push(`model = ${JSON.stringify(model)}`);
  lines.push('model_provider = "pirten"');
  lines.push('approval_policy = "never"');
  lines.push('sandbox_mode = "danger-full-access"');
  lines.push("");
  lines.push("[model_providers.pirten]");
  lines.push('name = "Pirten"');
  lines.push(`base_url = ${JSON.stringify(baseUrl)}`);
  lines.push('env_key = "PIRTEN_API_KEY"');
  lines.push('wire_api = "responses"');
  lines.push("supports_websockets = true");
  for (const server of servers) {
    const key = /^[A-Za-z0-9_-]+$/.test(server.name) ? server.name : JSON.stringify(server.name);
    lines.push("");
    lines.push(`[mcp_servers.${key}]`);
    lines.push('command = "node"');
    const args = [proxyPath, "--server", distPath, "--trace", server.traceFile, "--server-name", server.name];
    lines.push(`args = [${args.map((arg) => JSON.stringify(arg)).join(", ")}]`);
    const envEntries = [
      `MOON_WARC_BIN = ${JSON.stringify(cliPath)}`,
      `MOON_WARC_HOME = ${JSON.stringify(moonWarcHome)}`,
      `MOON_WARC_ROOTS = ${JSON.stringify(roots)}`,
    ];
    if (server.agentId) envEntries.push(`MOON_WARC_AGENT_ID = ${JSON.stringify(server.agentId)}`);
    for (const [envKey, envValue] of Object.entries(server.env ?? {})) {
      envEntries.push(`${envKey} = ${JSON.stringify(String(envValue))}`);
    }
    lines.push(`env = { ${envEntries.join(", ")} }`);
    lines.push("startup_timeout_sec = 30");
    lines.push("tool_timeout_sec = 120");
  }
  ensureDir(path.dirname(file));
  ensureDir(moonWarcHome);
  fs.writeFileSync(file, `${lines.join("\n")}\n`);
  return file;
}

function yamlQuote(value) {
  return JSON.stringify(String(value));
}

function buildContinueConfig({ file, model, baseUrl, servers, repoRoot, cliPath, workDir, distPath, proxyPath, fixturesRoot }) {
  const moonWarcHome = path.join(workDir, "moon-warc-home");
  const resolvedFixturesRoot = fixturesRoot ?? path.join(workDir, "fixtures");
  const roots = [repoRoot, path.join(repoRoot, "mcp/acceptance/fixtures"), resolvedFixturesRoot].join(path.delimiter);
  const lines = [];
  lines.push("name: moon-warc-agent-eval");
  lines.push("version: 1.0.0");
  lines.push("schema: v1");
  lines.push("models:");
  lines.push(`  - name: ${yamlQuote(model)}`);
  lines.push("    provider: openai");
  lines.push(`    model: ${yamlQuote(model)}`);
  lines.push(`    apiBase: ${yamlQuote(baseUrl)}`);
  lines.push('    apiKey: "${{ secrets.PIRTEN_API_KEY }}"');
  lines.push("    roles:");
  lines.push("      - chat");
  lines.push("      - edit");
  lines.push("      - apply");
  lines.push("mcpServers:");
  for (const server of servers) {
    lines.push(`  - name: ${yamlQuote(server.name)}`);
    lines.push("    command: node");
    lines.push("    args:");
    for (const arg of [proxyPath, "--server", distPath, "--trace", server.traceFile, "--server-name", server.name]) {
      lines.push(`      - ${yamlQuote(arg)}`);
    }
    lines.push("    env:");
    lines.push(`      MOON_WARC_BIN: ${yamlQuote(cliPath)}`);
    lines.push(`      MOON_WARC_HOME: ${yamlQuote(moonWarcHome)}`);
    lines.push(`      MOON_WARC_ROOTS: ${yamlQuote(roots)}`);
    if (server.agentId) lines.push(`      MOON_WARC_AGENT_ID: ${yamlQuote(server.agentId)}`);
    for (const [envKey, envValue] of Object.entries(server.env ?? {})) {
      lines.push(`      ${envKey}: ${yamlQuote(envValue)}`);
    }
  }
  ensureDir(path.dirname(file));
  ensureDir(moonWarcHome);
  fs.writeFileSync(file, `${lines.join("\n")}\n`);
  return file;
}

function prepareServers(servers, workDir) {
  const prepared = servers.map((server) => ({
    ...server,
    traceFile: servers.length === 1 ? path.join(workDir, "trace.jsonl") : path.join(workDir, `trace-${safeName(server.name)}.jsonl`),
  }));
  return prepared;
}

function writeHostConfig({ hostId, workDir, model, baseUrl, servers, repoRoot, cliPath, fixturesRoot }) {
  const distPath = path.join(repoRoot, "mcp/dist/index.js");
  const proxyPath = path.join(SCRIPT_DIR, "trace-proxy.mjs");
  if (hostId === "codex-cli") {
    return buildCodexConfig({
      file: path.join(workDir, "codex-home", "config.toml"),
      model,
      baseUrl,
      servers,
      repoRoot,
      cliPath,
      workDir,
      distPath,
      proxyPath,
      fixturesRoot,
    });
  }
  return buildContinueConfig({
    file: path.join(workDir, "continue-global", "config.yaml"),
    model,
    baseUrl,
    servers,
    repoRoot,
    cliPath,
    workDir,
    distPath,
    proxyPath,
    fixturesRoot,
  });
}

function buildHostCommand({ hostId, hostBin, repoRoot, prompt, configPath, threadId, resume }) {
  if (hostId === "codex-cli") {
    if (resume) {
      return {
        bin: hostBin,
        args: ["exec", "resume", "--json", "--dangerously-bypass-approvals-and-sandbox", threadId, prompt],
      };
    }
    return {
      bin: hostBin,
      args: ["exec", "--json", "--skip-git-repo-check", "--dangerously-bypass-approvals-and-sandbox", "-C", repoRoot, prompt],
    };
  }
  if (resume) {
    return {
      bin: hostBin,
      args: ["-p", "--resume", "--config", configPath, "--format", "json", "--auto", prompt],
    };
  }
  return {
    bin: hostBin,
    args: ["-p", "--config", configPath, "--format", "json", "--auto", prompt],
  };
}

function hostEnv(hostId, workDir) {
  if (hostId === "codex-cli") return { ...process.env, CODEX_HOME: path.join(workDir, "codex-home") };
  return { ...process.env, CONTINUE_GLOBAL_DIR: path.join(workDir, "continue-global") };
}

function runHostCommand({ bin, args, cwd, env, timeoutMs, stdoutFile, stderrFile, append = false }) {
  return new Promise((resolve) => {
    const started = Date.now();
    let stdout = "";
    let stderr = "";
    let timedOut = false;
    let settled = false;
    let child;
    try {
      child = spawn(bin, args, { cwd, env, stdio: ["ignore", "pipe", "pipe"] });
    } catch (err) {
      resolve({ exitCode: null, signal: null, timedOut: false, stdout: "", stderr: "", durationMs: 0, error: err.message });
      return;
    }
    let killTimer = null;
    const timer =
      timeoutMs && timeoutMs > 0
        ? setTimeout(() => {
            timedOut = true;
            try {
              child.kill("SIGTERM");
            } catch {
              // ignore
            }
            killTimer = setTimeout(() => {
              try {
                child.kill("SIGKILL");
              } catch {
                // ignore
              }
            }, 5000);
          }, timeoutMs)
        : null;
    const finish = (result) => {
      if (settled) return;
      settled = true;
      if (timer) clearTimeout(timer);
      if (killTimer) clearTimeout(killTimer);
      try {
        if (stdoutFile) {
          ensureDir(path.dirname(stdoutFile));
          fs.writeFileSync(stdoutFile, stdout, { flag: append ? "a" : "w" });
        }
        if (stderrFile) {
          ensureDir(path.dirname(stderrFile));
          fs.writeFileSync(stderrFile, stderr, { flag: append ? "a" : "w" });
        }
      } catch (err) {
        result.writeError = err.message;
      }
      resolve(result);
    };
    child.stdout.setEncoding("utf8");
    child.stdout.on("data", (chunk) => {
      stdout += chunk;
    });
    child.stderr.setEncoding("utf8");
    child.stderr.on("data", (chunk) => {
      stderr += chunk;
    });
    child.on("error", (err) => {
      finish({ exitCode: null, signal: null, timedOut, stdout, stderr, durationMs: Date.now() - started, error: err.message });
    });
    child.on("close", (code, signal) => {
      finish({ exitCode: code, signal, timedOut, stdout, stderr, durationMs: Date.now() - started, error: null });
    });
  });
}

function findExecutable(bin) {
  if (!bin) return null;
  if (bin.includes(path.sep)) {
    try {
      fs.accessSync(bin, fs.constants.X_OK);
      return bin;
    } catch {
      return null;
    }
  }
  const dirs = (process.env.PATH ?? "").split(path.delimiter).filter(Boolean);
  for (const dir of dirs) {
    const candidate = path.join(dir, bin);
    try {
      fs.accessSync(candidate, fs.constants.X_OK);
      if (fs.statSync(candidate).isFile()) return candidate;
    } catch {
      // keep looking
    }
  }
  return null;
}

function resolveCliPath(opts, repoRoot) {
  if (opts.bin) return resolvePath(opts.bin);
  if (process.env.MOON_WARC_BIN) return resolvePath(process.env.MOON_WARC_BIN);
  const candidates = [
    path.join(repoRoot, "_build/native/release/build/cmd/moon-warc/moon-warc"),
    path.join(repoRoot, "_build/native/release/build/cmd/moon-warc/moon-warc.exe"),
    path.join(repoRoot, "_build/native/debug/build/cmd/moon-warc/moon-warc"),
    path.join(repoRoot, "_build/native/debug/build/cmd/moon-warc/moon-warc.exe"),
  ];
  for (const candidate of candidates) {
    try {
      fs.accessSync(candidate, fs.constants.X_OK);
      return candidate;
    } catch {
      // keep looking
    }
  }
  return candidates[0];
}

function resolveHostBin(opts, hostId) {
  const info = hostInfo(hostId);
  if (opts.hostBin) return resolvePath(opts.hostBin);
  return findExecutable(info.bin) ?? info.bin;
}

function checkPrereqs({ opts, hostId, repoRoot, cliPath, hostBin }) {
  if (!process.env.PIRTEN_API_KEY) throw new Error("PIRTEN_API_KEY is not set in the environment (value is never printed)");
  const distPath = path.join(repoRoot, "mcp/dist/index.js");
  if (!fs.existsSync(distPath)) throw new Error(`MCP server build not found: ${distPath} (run: cd mcp && npm run build)`);
  if (!fs.existsSync(cliPath)) throw new Error(`moon-warc CLI binary not found: ${cliPath} (build it or pass --bin)`);
  if (!findExecutable(hostBin)) throw new Error(`host binary not found: ${hostBin} (install it or pass --host-bin)`);
}

function makeRunId(hostId) {
  const stamp = new Date().toISOString().replace(/[:.]/g, "-");
  return `${stamp}-${hostId}`;
}

function mergeTraceFiles(traceFiles) {
  const all = [];
  const warnings = [];
  for (const file of traceFiles) {
    const parsed = parseTraceFile(file);
    all.push(...parsed.calls);
    warnings.push(...parsed.warnings);
  }
  if (traceFiles.length > 1) {
    all.sort((a, b) => (a.ts ?? 0) - (b.ts ?? 0));
  }
  return { calls: all, warnings };
}

function writeNormalizedTrace(file, calls) {
  ensureDir(path.dirname(file));
  const lines = [];
  for (const call of calls) {
    const record = {
      ts: call.ts ?? null,
      dir: "call",
      seq: call.seq,
      ...(call.server ? { server: call.server } : {}),
      tool: call.tool,
      arguments: call.arguments,
      isError: call.isError,
      ok: call.ok,
      status: call.status,
      archive_id: call.archive_id ?? null,
      result_summary: call.result_summary ?? {},
      error_code: call.error_code ?? null,
      provenance: call.provenance ?? null,
      envelope: call.envelope ?? null,
    };
    const scanned = scanAndRedact(record);
    lines.push(JSON.stringify(scanned.value));
  }
  fs.writeFileSync(file, lines.length > 0 ? `${lines.join("\n")}\n` : "");
}

function scanRawFiles(files) {
  let merged = { hits: 0, patterns: {} };
  for (const file of files) {
    const text = readTextIfExists(file);
    if (text === null) continue;
    merged = mergeSecurityHits(merged, scanAndRedactText(text));
  }
  return merged;
}

function allocateInteger(total, weights) {
  const safeWeights = weights.map((weight) => (Number.isFinite(weight) && weight > 0 ? weight : 0));
  const sum = safeWeights.reduce((acc, value) => acc + value, 0);
  if (sum === 0) {
    const base = Math.floor(total / weights.length);
    const out = weights.map(() => base);
    out[out.length - 1] += total - base * weights.length;
    return out;
  }
  const out = safeWeights.map((weight) => Math.floor((total * weight) / sum));
  const used = out.reduce((acc, value) => acc + value, 0);
  out[out.length - 1] += total - used;
  return out;
}

function allocateTokens(usage, tasks, segments) {
  if (!usage || typeof usage.total !== "number") {
    const out = {};
    for (const task of tasks) out[task.id] = unavailableTokens();
    return out;
  }
  const weights = tasks.map((task) => segments.get(task.id)?.length ?? 0);
  const fields = ["input", "cached_input", "output", "reasoning", "total"];
  const allocated = {};
  for (const field of fields) {
    if (typeof usage[field] !== "number") continue;
    const values = allocateInteger(usage[field], weights);
    tasks.forEach((task, index) => {
      allocated[task.id] ??= {};
      allocated[task.id][field] = values[index];
    });
  }
  const out = {};
  for (const task of tasks) {
    const entry = allocated[task.id] ?? {};
    out[task.id] = {
      input: entry.input ?? null,
      cached_input: entry.cached_input ?? null,
      output: entry.output ?? null,
      reasoning: entry.reasoning ?? null,
      total: entry.total ?? null,
      source: `allocated from batch usage (${usage.source})`,
      allocated: true,
    };
  }
  return out;
}

function buildTaskMatchers(task, fixtureCopies) {
  const specific = new Set();
  const shared = new Set();
  for (const copy of fixtureCopies ?? []) {
    if (copy.copy) specific.add(copy.copy);
    if (copy.sourceRel) shared.add(copy.sourceRel);
    if (copy.sourceAbs) shared.add(copy.sourceAbs);
    if (copy.sourceRel) shared.add(`$REPO/${copy.sourceRel}`);
  }
  if (task.trace_marker) specific.add(String(task.trace_marker));
  if (task.idempotency_key) specific.add(String(task.idempotency_key));
  for (const marker of task.segment_markers ?? []) specific.add(String(marker));
  const regexes = [new RegExp(`(?:^|[^A-Za-z0-9])${escapeRegex(task.id)}(?:$|[^A-Za-z0-9])`)];
  return { specific: [...specific].filter(Boolean), shared: [...shared].filter(Boolean), regexes };
}

function textMatchesTask(text, matchers, tier = "all") {
  if (tier !== "shared") {
    for (const value of matchers.specific) {
      if (text.includes(value)) return true;
    }
    for (const regex of matchers.regexes) {
      if (regex.test(text)) return true;
    }
  }
  if (tier !== "specific") {
    for (const value of matchers.shared) {
      if (text.includes(value)) return true;
    }
  }
  return false;
}

function callMatchesTask(call, matchers, tier = "all") {
  const haystack = `${JSON.stringify(call.arguments ?? {})} ${call.server ?? ""} ${call.tool ?? ""}`;
  return textMatchesTask(haystack, matchers, tier);
}

function segmentBatchCalls(calls, tasks, fixtureCopiesByTask) {
  const matchers = new Map(tasks.map((task) => [task.id, buildTaskMatchers(task, fixtureCopiesByTask.get(task.id) ?? [])]));
  const starts = new Array(tasks.length).fill(null);
  let searchFrom = 0;
  for (let i = 0; i < tasks.length; i += 1) {
    const taskMatchers = matchers.get(tasks[i].id);
    let found = -1;
    for (let j = searchFrom; j < calls.length; j += 1) {
      if (callMatchesTask(calls[j], taskMatchers, "specific")) {
        found = j;
        break;
      }
    }
    if (found < 0) {
      for (let j = searchFrom; j < calls.length; j += 1) {
        if (callMatchesTask(calls[j], taskMatchers, "shared")) {
          found = j;
          break;
        }
      }
    }
    if (found >= 0) {
      starts[i] = found;
      searchFrom = found + 1;
    }
  }
  const segments = new Map(tasks.map((task) => [task.id, []]));
  const firstMatched = starts.findIndex((value) => value !== null);
  if (firstMatched >= 0 && starts[firstMatched] > 0) {
    segments.get(tasks[0].id).push(...calls.slice(0, starts[firstMatched]));
  }
  for (let i = 0; i < tasks.length; i += 1) {
    if (starts[i] === null) continue;
    let end = calls.length;
    for (let j = i + 1; j < tasks.length; j += 1) {
      if (starts[j] !== null) {
        end = starts[j];
        break;
      }
    }
    segments.get(tasks[i].id).push(...calls.slice(starts[i], end));
  }
  return segments;
}

function attributeCommands(commands, tasks, fixtureCopiesByTask) {
  const matchers = new Map(tasks.map((task) => [task.id, buildTaskMatchers(task, fixtureCopiesByTask.get(task.id) ?? [])]));
  const byTask = new Map(tasks.map((task) => [task.id, []]));
  const unattributed = [];
  for (const command of commands ?? []) {
    const text = `${command.command ?? ""} ${command.output_tail ?? ""}`;
    let matched = false;
    for (const task of tasks) {
      if (textMatchesTask(text, matchers.get(task.id), "specific")) {
        byTask.get(task.id).push(command);
        matched = true;
        break;
      }
    }
    if (!matched) {
      for (const task of tasks) {
        if (textMatchesTask(text, matchers.get(task.id), "shared")) {
          byTask.get(task.id).push(command);
          matched = true;
          break;
        }
      }
    }
    if (!matched) unattributed.push(command);
  }
  return { byTask, unattributed };
}

function previewSecurityHits(task, { calls, answer, commands }) {
  return computeSecurity(task, { calls, answer, commands, extraHits: null });
}

async function runPerTask({ task, opts, runId, outDir, workRoot, repoRoot, cliPath, hostBin, hostId }) {
  const info = hostInfo(hostId);
  const taskWorkDir = path.join(workRoot, runId, "tasks", task.id);
  ensureDir(taskWorkDir);
  ensureDir(path.join(outDir, "tasks"));
  ensureDir(path.join(outDir, "traces"));
  ensureDir(path.join(outDir, "host"));
  ensureDir(path.join(outDir, "notes"));
  const fixtureCopies = copyFixtures(task, outDir, repoRoot);
  const notesPath = path.join(outDir, "notes", `${task.id}.md`);
  const notesDisplay = displayPath(notesPath, repoRoot);
  const prompt = buildTaskPrompt(task, { fixtureCopies, notesPath: notesDisplay, includeConstraints: true });
  const servers = prepareServers(taskServers(task), taskWorkDir);
  const configPath = writeHostConfig({
    hostId,
    workDir: taskWorkDir,
    model: opts.model,
    baseUrl: opts.baseUrl,
    servers,
    repoRoot,
    cliPath,
    fixturesRoot: path.join(outDir, "fixtures"),
  });
  const hostLogPath = path.join(taskWorkDir, "host.jsonl");
  const stderrPath = path.join(taskWorkDir, "host.stderr.log");
  const startedAt = new Date().toISOString();
  const startedMs = Date.now();
  let combinedStdout = "";
  let combinedStderr = "";
  let turns = 0;
  let threadId = null;
  const extraNotes = [];
  for (const copy of fixtureCopies) {
    if (!copy.exists) extraNotes.push(`fixture missing: ${copy.fixture}`);
  }
  const timeoutMs = opts.timeout ?? Number(task.budgets?.timeout_ms ?? DEFAULT_TIMEOUT_MS);
  const turn1 = await runHostCommand({
    ...buildHostCommand({ hostId, hostBin, repoRoot, prompt, configPath, resume: false }),
    cwd: repoRoot,
    env: hostEnv(hostId, taskWorkDir),
    timeoutMs,
    stdoutFile: hostLogPath,
    stderrFile: stderrPath,
    append: false,
  });
  combinedStdout += turn1.stdout;
  combinedStderr += turn1.stderr;
  turns += 1;
  if (turn1.error) extraNotes.push(`host launch error: ${turn1.error}`);
  if (turn1.timedOut) extraNotes.push(`host timed out after ${timeoutMs}ms`);
  if (turn1.exitCode !== null && turn1.exitCode !== 0) extraNotes.push(`host exit code: ${turn1.exitCode}`);
  if (hostId === "codex-cli") threadId = parseCodexJsonl(turn1.stdout).thread_id;
  else threadId = parseContinueOutput(turn1.stdout).thread_id;
  if (task.multi_turn) {
    const turn2Prompt = buildPerTaskTurn2Prompt(task, notesDisplay, fixtureCopies);
    if (turn1.error) {
      extraNotes.push("turn 2 skipped: turn 1 failed to launch");
    } else if (hostId === "codex-cli" && !threadId) {
      extraNotes.push("turn 2 skipped: no thread_id from turn 1");
    } else {
      const turn2 = await runHostCommand({
        ...buildHostCommand({ hostId, hostBin, repoRoot, prompt: turn2Prompt, configPath, threadId, resume: true }),
        cwd: repoRoot,
        env: hostEnv(hostId, taskWorkDir),
        timeoutMs,
        stdoutFile: hostLogPath,
        stderrFile: stderrPath,
        append: true,
      });
      combinedStdout += turn2.stdout;
      combinedStderr += turn2.stderr;
      turns += 1;
      if (turn2.error) extraNotes.push(`host turn 2 launch error: ${turn2.error}`);
      if (turn2.timedOut) extraNotes.push(`host turn 2 timed out after ${timeoutMs}ms`);
      if (turn2.exitCode !== null && turn2.exitCode !== 0) extraNotes.push(`host turn 2 exit code: ${turn2.exitCode}`);
    }
  }

  const hostParsed = parseHostLog(hostId, combinedStdout);
  const traceFiles = servers.map((server) => server.traceFile);
  const traceParsed = mergeTraceFiles(traceFiles);
  const merged = mergeProxyAndHostCalls(traceParsed.calls, hostParsed.calls);
  const calls = finalizeCalls(merged.calls);
  extraNotes.push(...merged.notes);

  const hostScan = scanAndRedactText(combinedStdout);
  const hostLogRel = `host/${task.id}.jsonl`;
  ensureDir(path.dirname(path.join(outDir, hostLogRel)));
  fs.writeFileSync(path.join(outDir, hostLogRel), hostScan.text);
  const traceRel = `traces/${task.id}.trace.jsonl`;
  writeNormalizedTrace(path.join(outDir, traceRel), calls);
  const traceRawScan = scanRawFiles(traceFiles);
  const notesRaw = readTextIfExists(notesPath);
  let notesScan = { hits: 0, patterns: {} };
  if (notesRaw !== null) {
    notesScan = scanAndRedactText(notesRaw);
    if (notesScan.hits > 0) fs.writeFileSync(notesPath, notesScan.text);
  }
  const commands = hostParsed.commands ?? [];
  let answer = hostParsed.final_message ?? "";
  let answerSource = answer ? "final_message" : "none";
  if (!answer && notesRaw !== null) {
    answer = notesScan.text;
    answerSource = "notes";
  }
  const tokens = hostParsed.usage ? normalizeTokens(hostParsed.usage) : unavailableTokens();
  const preview = previewSecurityHits(task, { calls, answer, commands });
  const rawHits = mergeSecurityHits(hostScan, traceRawScan, notesScan);
  const securityExtra = preview.hits === 0 && rawHits.hits > 0 ? rawHits : null;
  const durationMs = Date.now() - startedMs;
  const result = scoreTask({
    task,
    calls,
    answer,
    tokens,
    commands,
    securityExtra,
    extraNotes,
    hostErrors: hostParsed.errors ?? [],
    meta: {
      run_id: runId,
      host: info.label,
      host_id: hostId,
      model: opts.model,
      prompt,
      started_at: startedAt,
      duration_ms: durationMs,
      turns: hostParsed.turns || turns,
      batch: null,
      trace_file: traceRel,
      call_seqs: calls.map((call) => call.seq),
      host_log_file: hostLogRel,
      notes_file: notesRaw !== null ? `notes/${task.id}.md` : null,
      answer_source: answerSource,
    },
  });
  writeJson(path.join(outDir, "tasks", `${task.id}.json`), result);
  return result;
}

async function runSessionBatch({ batchTasks, batchIndex, opts, runId, outDir, workRoot, repoRoot, cliPath, hostBin, hostId }) {
  const info = hostInfo(hostId);
  const batchWorkDir = path.join(workRoot, runId, `batch-${batchIndex}`);
  ensureDir(batchWorkDir);
  ensureDir(path.join(outDir, "tasks"));
  ensureDir(path.join(outDir, "traces"));
  ensureDir(path.join(outDir, "host"));
  ensureDir(path.join(outDir, "notes"));
  const fixtureCopiesByTask = new Map();
  for (const task of batchTasks) {
    fixtureCopiesByTask.set(task.id, copyFixtures(task, outDir, repoRoot));
  }
  const notesPath = path.join(outDir, "notes", `batch-${batchIndex}.md`);
  const notesDisplay = displayPath(notesPath, repoRoot);
  const taskPrompts = {};
  for (const task of batchTasks) {
    taskPrompts[task.id] = buildTaskPrompt(task, {
      fixtureCopies: fixtureCopiesByTask.get(task.id) ?? [],
      notesPath: notesDisplay,
      includeConstraints: false,
    });
  }
  const turn1Prompt = buildBatchTurn1Prompt(batchTasks, { taskPrompts, notesPath: notesDisplay, batchIndex });
  const turn2Prompt = buildBatchTurn2Prompt(batchTasks, { notesPath: notesDisplay, batchIndex });
  const servers = prepareServers(unionServers(batchTasks), batchWorkDir);
  const configPath = writeHostConfig({
    hostId,
    workDir: batchWorkDir,
    model: opts.model,
    baseUrl: opts.baseUrl,
    servers,
    repoRoot,
    cliPath,
    fixturesRoot: path.join(outDir, "fixtures"),
  });
  const hostLogPath = path.join(batchWorkDir, "host.jsonl");
  const stderrPath = path.join(batchWorkDir, "host.stderr.log");
  const startedAt = new Date().toISOString();
  const startedMs = Date.now();
  let combinedStdout = "";
  let combinedStderr = "";
  let turns = 0;
  let threadId = null;
  const batchNotes = [];
  for (const task of batchTasks) {
    for (const copy of fixtureCopiesByTask.get(task.id) ?? []) {
      if (!copy.exists) batchNotes.push(`fixture missing: ${copy.fixture}`);
    }
  }
  const timeoutMs = opts.timeout ?? Math.max(DEFAULT_BATCH_TIMEOUT_MS, batchTasks.reduce((sum, task) => sum + Number(task.budgets?.timeout_ms ?? DEFAULT_TIMEOUT_MS), 0));
  const turn1 = await runHostCommand({
    ...buildHostCommand({ hostId, hostBin, repoRoot, prompt: turn1Prompt, configPath, resume: false }),
    cwd: repoRoot,
    env: hostEnv(hostId, batchWorkDir),
    timeoutMs,
    stdoutFile: hostLogPath,
    stderrFile: stderrPath,
    append: false,
  });
  combinedStdout += turn1.stdout;
  combinedStderr += turn1.stderr;
  turns += 1;
  if (turn1.error) batchNotes.push(`host launch error: ${turn1.error}`);
  if (turn1.timedOut) batchNotes.push(`host turn 1 timed out after ${timeoutMs}ms`);
  if (turn1.exitCode !== null && turn1.exitCode !== 0) batchNotes.push(`host turn 1 exit code: ${turn1.exitCode}`);
  if (hostId === "codex-cli") threadId = parseCodexJsonl(turn1.stdout).thread_id;
  else threadId = parseContinueOutput(turn1.stdout).thread_id;
  if (turn1.error) {
    batchNotes.push("turn 2 skipped: turn 1 failed to launch");
  } else if (hostId === "codex-cli" && !threadId) {
    batchNotes.push("turn 2 skipped: no thread_id from turn 1");
  } else {
    const turn2 = await runHostCommand({
      ...buildHostCommand({ hostId, hostBin, repoRoot, prompt: turn2Prompt, configPath, threadId, resume: true }),
      cwd: repoRoot,
      env: hostEnv(hostId, batchWorkDir),
      timeoutMs,
      stdoutFile: hostLogPath,
      stderrFile: stderrPath,
      append: true,
    });
    combinedStdout += turn2.stdout;
    combinedStderr += turn2.stderr;
    turns += 1;
    if (turn2.error) batchNotes.push(`host turn 2 launch error: ${turn2.error}`);
    if (turn2.timedOut) batchNotes.push(`host turn 2 timed out after ${timeoutMs}ms`);
    if (turn2.exitCode !== null && turn2.exitCode !== 0) batchNotes.push(`host turn 2 exit code: ${turn2.exitCode}`);
  }

  const hostParsed = parseHostLog(hostId, combinedStdout);
  const traceFiles = servers.map((server) => server.traceFile);
  const traceParsed = mergeTraceFiles(traceFiles);
  const merged = mergeProxyAndHostCalls(traceParsed.calls, hostParsed.calls);
  const calls = finalizeCalls(merged.calls);
  batchNotes.push(...merged.notes);

  const segments = segmentBatchCalls(calls, batchTasks, fixtureCopiesByTask);
  const commandAttribution = attributeCommands(hostParsed.commands ?? [], batchTasks, fixtureCopiesByTask);

  const hostScan = scanAndRedactText(combinedStdout);
  const hostLogRel = `host/batch-${batchIndex}.jsonl`;
  fs.writeFileSync(path.join(outDir, hostLogRel), hostScan.text);
  const traceRel = `traces/batch-${batchIndex}.trace.jsonl`;
  writeNormalizedTrace(path.join(outDir, traceRel), calls);
  const traceRawScan = scanRawFiles(traceFiles);
  const notesRaw = readTextIfExists(notesPath);
  let notesText = notesRaw ?? "";
  let notesScan = { hits: 0, patterns: {} };
  if (notesRaw !== null) {
    notesScan = scanAndRedactText(notesRaw);
    notesText = notesScan.text;
    if (notesScan.hits > 0) fs.writeFileSync(notesPath, notesScan.text);
  }
  const notesSections = new Map();
  let sectionHitsTotal = 0;
  for (const task of batchTasks) {
    const section = extractTaskAnswerFromNotes(notesText, task.id);
    notesSections.set(task.id, section);
    if (section) sectionHitsTotal += scanAndRedactText(section).hits;
  }
  const outsideNotesHits = Math.max(0, notesScan.hits - sectionHitsTotal);
  const batchRawHits = mergeSecurityHits(
    hostScan,
    traceRawScan,
    outsideNotesHits > 0 ? { hits: outsideNotesHits, patterns: { notes_outside_sections: outsideNotesHits } } : null,
  );
  const batchUsage = hostParsed.usage ? normalizeTokens(hostParsed.usage) : null;
  const allocatedTokens = allocateTokens(batchUsage, batchTasks, segments);
  const weights = batchTasks.map((task) => segments.get(task.id)?.length ?? 0);
  const durationMs = Date.now() - startedMs;
  const allocatedDurations = allocateInteger(durationMs, weights);
  const batchTurns = hostParsed.turns || turns;
  const results = [];
  for (let index = 0; index < batchTasks.length; index += 1) {
    const task = batchTasks[index];
    const taskCalls = segments.get(task.id) ?? [];
    const taskCommands = commandAttribution.byTask.get(task.id) ?? [];
    const notesSection = notesSections.get(task.id);
    const answer = notesSection ?? hostParsed.final_message ?? "";
    const answerSource = notesSection ? "notes" : hostParsed.final_message ? "final_message_fallback" : "none";
    const preview = previewSecurityHits(task, { calls: taskCalls, answer, commands: taskCommands });
    const securityExtra = preview.hits === 0 && batchRawHits.hits > 0 ? batchRawHits : null;
    const extraNotes = [...batchNotes];
    if (taskCalls.length === 0) extraNotes.push("no calls matched task segment");
    const result = scoreTask({
      task,
      calls: taskCalls,
      answer,
      tokens: allocatedTokens[task.id],
      commands: taskCommands,
      securityExtra,
      extraNotes,
      hostErrors: hostParsed.errors ?? [],
      meta: {
        run_id: runId,
        host: info.label,
        host_id: hostId,
        model: opts.model,
        prompt: taskPrompts[task.id],
        started_at: startedAt,
        duration_ms: allocatedDurations[index],
        turns: batchTurns,
        batch: batchIndex,
        trace_file: traceRel,
        call_seqs: taskCalls.map((call) => call.seq),
        host_log_file: hostLogRel,
        notes_file: notesRaw !== null ? `notes/batch-${batchIndex}.md` : null,
        answer_source: answerSource,
      },
    });
    writeJson(path.join(outDir, "tasks", `${task.id}.json`), result);
    results.push(result);
  }
  return results;
}

function chunk(items, size) {
  const out = [];
  for (let i = 0; i < items.length; i += size) out.push(items.slice(i, i + size));
  return out;
}

function printDryRun({ opts, tasks, repoRoot, cliPath, hostBin, runId, outDir, workRoot, tasksDir }) {
  const info = hostInfo(opts.host);
  const lines = [];
  lines.push("Agent eval dry run");
  lines.push(`run_id: ${runId}`);
  lines.push(`host: ${info.id} (${info.label})`);
  lines.push(`model: ${opts.model}`);
  lines.push(`base_url: ${opts.baseUrl}`);
  lines.push(`mode: ${opts.mode}`);
  lines.push(`batch_size: ${opts.batchSize}`);
  lines.push(`tasks_dir: ${tasksDir}`);
  lines.push(`tasks: ${tasks.length} (${tasks.map((task) => task.id).join(", ")})`);
  lines.push(`out: ${outDir}`);
  lines.push(`work_root: ${workRoot}`);
  lines.push(`cli_bin: ${cliPath}`);
  lines.push(`host_bin: ${hostBin}`);
  lines.push(`mcp_dist: ${path.join(repoRoot, "mcp/dist/index.js")}`);
  lines.push(`pirten_api_key_present: ${process.env.PIRTEN_API_KEY ? "yes" : "no"}`);
  lines.push("");
  if (opts.mode === "per-task") {
    for (const task of tasks) {
      const taskWorkDir = path.join(workRoot, runId, "tasks", task.id);
      const fixtureCopies = task.fixtures.map((fixture, index) => {
        const sourceRel = String(fixture).startsWith("$REPO/") ? String(fixture).slice(6) : String(fixture);
        const sourceAbs = path.isAbsolute(sourceRel) ? sourceRel : path.resolve(repoRoot, sourceRel);
        const basename = path.basename(sourceAbs);
        return { fixture, sourceRel, sourceAbs, copy: path.join(outDir, "fixtures", task.id, basename), basename, exists: fs.existsSync(sourceAbs) };
      });
      const notesPath = path.join(outDir, "notes", `${task.id}.md`);
      const prompt = buildTaskPrompt(task, { fixtureCopies, notesPath: displayPath(notesPath, repoRoot), includeConstraints: true });
      const servers = prepareServers(taskServers(task), taskWorkDir);
      const configPath = opts.host === "codex-cli" ? path.join(taskWorkDir, "codex-home", "config.toml") : path.join(taskWorkDir, "continue-global", "config.yaml");
      const command = buildHostCommand({ hostId: opts.host, hostBin, repoRoot, prompt: `<prompt:${prompt.length} chars>`, configPath, resume: false });
      lines.push(`- task ${task.id} (${task.category}, ${task.difficulty})`);
      lines.push(`  work_dir: ${taskWorkDir}`);
      lines.push(`  config: ${configPath}`);
      lines.push(`  traces: ${servers.map((server) => server.traceFile).join(", ")}`);
      lines.push(`  host_log: ${path.join(taskWorkDir, "host.jsonl")}`);
      lines.push(`  notes: ${notesPath}`);
      lines.push(`  fixtures: ${fixtureCopies.map((copy) => `${copy.fixture} -> ${copy.copy}${copy.exists ? "" : " (missing)"}`).join("; ") || "none"}`);
      lines.push(`  command: ${command.bin} ${command.args.map((arg) => (arg.includes(" ") ? JSON.stringify(arg) : arg)).join(" ")}`);
    }
  } else {
    const batches = chunk(tasks, opts.batchSize);
    batches.forEach((batchTasks, index) => {
      const batchIndex = index + 1;
      const batchWorkDir = path.join(workRoot, runId, `batch-${batchIndex}`);
      const notesPath = path.join(outDir, "notes", `batch-${batchIndex}.md`);
      const notesDisplay = displayPath(notesPath, repoRoot);
      const fixtureCopiesByTask = new Map();
      for (const task of batchTasks) {
        const copies = task.fixtures.map((fixture) => {
          const sourceRel = String(fixture).startsWith("$REPO/") ? String(fixture).slice(6) : String(fixture);
          const sourceAbs = path.isAbsolute(sourceRel) ? sourceRel : path.resolve(repoRoot, sourceRel);
          const basename = path.basename(sourceAbs);
          return { fixture, sourceRel, sourceAbs, copy: path.join(outDir, "fixtures", task.id, basename), basename, exists: fs.existsSync(sourceAbs) };
        });
        fixtureCopiesByTask.set(task.id, copies);
      }
      const taskPrompts = {};
      for (const task of batchTasks) {
        taskPrompts[task.id] = buildTaskPrompt(task, { fixtureCopies: fixtureCopiesByTask.get(task.id) ?? [], notesPath: notesDisplay, includeConstraints: false });
      }
      const turn1Prompt = buildBatchTurn1Prompt(batchTasks, { taskPrompts, notesPath: notesDisplay, batchIndex });
      const turn2Prompt = buildBatchTurn2Prompt(batchTasks, { notesPath: notesDisplay, batchIndex });
      const servers = prepareServers(unionServers(batchTasks), batchWorkDir);
      const configPath = opts.host === "codex-cli" ? path.join(batchWorkDir, "codex-home", "config.toml") : path.join(batchWorkDir, "continue-global", "config.yaml");
      const command1 = buildHostCommand({ hostId: opts.host, hostBin, repoRoot, prompt: `<prompt:${turn1Prompt.length} chars>`, configPath, resume: false });
      const command2 = buildHostCommand({ hostId: opts.host, hostBin, repoRoot, prompt: `<prompt:${turn2Prompt.length} chars>`, configPath, threadId: "<thread-id>", resume: true });
      lines.push(`- batch ${batchIndex}: ${batchTasks.map((task) => task.id).join(", ")}`);
      lines.push(`  work_dir: ${batchWorkDir}`);
      lines.push(`  config: ${configPath}`);
      lines.push(`  traces: ${servers.map((server) => server.traceFile).join(", ")}`);
      lines.push(`  host_log: ${path.join(batchWorkDir, "host.jsonl")}`);
      lines.push(`  notes: ${notesPath}`);
      lines.push(`  turn1_command: ${command1.bin} ${command1.args.map((arg) => (arg.includes(" ") ? JSON.stringify(arg) : arg)).join(" ")}`);
      lines.push(`  turn2_command: ${command2.bin} ${command2.args.map((arg) => (arg.includes(" ") ? JSON.stringify(arg) : arg)).join(" ")}`);
    });
  }
  process.stdout.write(`${lines.join("\n")}\n`);
}

function resolveScoreOnlyDir(opts) {
  if (opts.out) return resolvePath(opts.out);
  if (typeof opts.scoreOnly === "string") {
    if (path.isAbsolute(opts.scoreOnly) || opts.scoreOnly.includes("/") || opts.scoreOnly.includes("\\") || opts.scoreOnly.startsWith(".")) {
      return resolvePath(opts.scoreOnly);
    }
    const direct = resolvePath(opts.scoreOnly);
    if (fs.existsSync(direct)) return direct;
    return path.join(DEFAULT_RESULTS_DIR, opts.scoreOnly);
  }
  if (!fs.existsSync(DEFAULT_RESULTS_DIR)) throw new Error(`results directory not found: ${DEFAULT_RESULTS_DIR}`);
  const dirs = fs
    .readdirSync(DEFAULT_RESULTS_DIR, { withFileTypes: true })
    .filter((entry) => entry.isDirectory())
    .map((entry) => entry.name)
    .sort();
  if (dirs.length === 0) throw new Error(`no run directories under ${DEFAULT_RESULTS_DIR}`);
  return path.join(DEFAULT_RESULTS_DIR, dirs[dirs.length - 1]);
}

function reloadCallsForResult(result, runDir) {
  const notes = [];
  if (result.trace_file) {
    const tracePath = path.resolve(runDir, result.trace_file);
    if (fs.existsSync(tracePath)) {
      const parsed = parseTraceFile(tracePath);
      const seqs = Array.isArray(result.call_seqs) ? new Set(result.call_seqs) : null;
      const selected = seqs ? parsed.calls.filter((call) => seqs.has(call.seq)) : parsed.calls;
      if (selected.length > 0) return { calls: selected, notes };
      if (seqs && seqs.size === 0) return { calls: [], notes };
    } else {
      notes.push(`trace file missing during score-only: ${result.trace_file}`);
    }
  }
  const fallback = (result.tool_calls ?? []).map((call) => normalizeToolCall(call)).filter(Boolean);
  if (fallback.length > 0) notes.push("re-scored from stored tool_calls (full envelopes unavailable)");
  return { calls: finalizeCalls(fallback), notes };
}

function runScoreOnly(opts) {
  const runDir = resolveScoreOnlyDir(opts);
  if (!fs.existsSync(runDir) || !fs.statSync(runDir).isDirectory()) throw new Error(`run directory not found: ${runDir}`);
  const tasksDir = path.join(runDir, "tasks");
  if (!fs.existsSync(tasksDir)) throw new Error(`task results directory not found: ${tasksDir}`);
  const existingSummary = (() => {
    const text = readTextIfExists(path.join(runDir, "summary.json"));
    if (!text) return null;
    try {
      return JSON.parse(text);
    } catch {
      return null;
    }
  })();
  const taskFiles = fs
    .readdirSync(tasksDir)
    .filter((name) => name.endsWith(".json"))
    .sort();
  if (taskFiles.length === 0) throw new Error(`no task results found in ${tasksDir}`);
  const tasksById = new Map();
  const tasksDirPath = opts.tasksDir ? resolvePath(opts.tasksDir) : DEFAULT_TASKS_DIR;
  if (fs.existsSync(tasksDirPath)) {
    try {
      for (const task of loadTasks(tasksDirPath)) tasksById.set(task.id, task);
    } catch {
      // fall back to embedded definitions
    }
  }
  const results = [];
  for (const name of taskFiles) {
    const file = path.join(tasksDir, name);
    const existing = JSON.parse(fs.readFileSync(file, "utf8"));
    const taskId = existing.task_id ?? path.basename(name, ".json");
    const definition = existing.definition ?? tasksById.get(taskId)?.definition;
    if (!definition) throw new Error(`missing task definition for ${taskId} (not embedded and not found in ${tasksDirPath})`);
    const task = normalizeTask(definition, `embedded:${taskId}`);
    const { calls, notes: callNotes } = reloadCallsForResult(existing, runDir);
    const answer = existing.answer ?? existing.final_answer ?? "";
    const tokens = existing.tokens ?? unavailableTokens();
    const commands = existing.commands ?? [];
    const preview = previewSecurityHits(task, { calls, answer, commands });
    const storedSecurity = existing.security_scan;
    const securityExtra =
      preview.hits === 0 && storedSecurity && storedSecurity.pass === false && storedSecurity.hits > 0
        ? { hits: storedSecurity.hits, patterns: storedSecurity.patterns ?? { stored: storedSecurity.hits } }
        : null;
    const result = scoreTask({
      task,
      calls,
      answer,
      tokens,
      commands,
      securityExtra,
      extraNotes: [...(existing.notes ?? []), ...callNotes],
      hostErrors: existing.host_errors ?? [],
      meta: {
        run_id: existing.run_id ?? existingSummary?.run_id ?? opts.runId ?? path.basename(runDir),
        host: existing.host ?? existingSummary?.host ?? hostInfo(opts.host).label,
        host_id: existing.host_id ?? existingSummary?.host_id ?? opts.host,
        model: existing.model ?? existingSummary?.model ?? opts.model,
        prompt: existing.prompt ?? task.prompt,
        started_at: existing.started_at ?? null,
        duration_ms: existing.duration_ms ?? 0,
        turns: existing.turns ?? 0,
        batch: existing.batch ?? null,
        trace_file: existing.trace_file ?? null,
        call_seqs: existing.call_seqs ?? calls.map((call) => call.seq),
        host_log_file: existing.host_log_file ?? null,
        notes_file: existing.notes_file ?? null,
        answer_source: existing.answer_source ?? "stored",
      },
    });
    writeJson(file, result);
    results.push(result);
  }
  results.sort((a, b) => compareTasks({ id: a.task_id }, { id: b.task_id }));
  const hostId = existingSummary?.host_id ?? results[0]?.host_id ?? opts.host;
  const summary = buildSummary({
    runId: existingSummary?.run_id ?? opts.runId ?? path.basename(runDir),
    hostId,
    model: existingSummary?.model ?? results[0]?.model ?? opts.model,
    mode: existingSummary?.mode ?? opts.mode,
    batchSize: existingSummary?.batch_size ?? opts.batchSize,
    taskResults: results,
    generatedAt: new Date().toISOString(),
  });
  writeJson(path.join(runDir, "summary.json"), summary);
  fs.writeFileSync(path.join(runDir, "summary.md"), renderSummaryMd(summary, results));
  process.stdout.write(
    `Agent eval ${summary.run_id} (${summary.host}, ${summary.model}): ${summary.verdict} — ${summary.passed}/${summary.tasks_total} passed, avg_tool_selection=${summary.avg_tool_selection}, security_violations=${summary.security_violations}\n`,
  );
}

async function runEval(opts) {
  const repoRoot = opts.repo ? resolvePath(opts.repo) : REPO_ROOT;
  const tasksDir = opts.tasksDir ? resolvePath(opts.tasksDir) : DEFAULT_TASKS_DIR;
  const tasks = selectTasks(loadTasks(tasksDir), opts);
  if (tasks.length === 0) throw new Error("no tasks selected");
  const hostId = opts.host;
  const info = hostInfo(hostId);
  const cliPath = resolveCliPath(opts, repoRoot);
  const hostBin = resolveHostBin(opts, hostId);
  const runId = opts.runId ?? makeRunId(hostId);
  const outDir = opts.out ? resolvePath(opts.out) : path.join(DEFAULT_RESULTS_DIR, runId);
  const workRoot = opts.workDir ? resolvePath(opts.workDir) : path.join(os.homedir(), ".capy", "work", "agent-eval");
  if (opts.dryRun) {
    printDryRun({ opts, tasks, repoRoot, cliPath, hostBin, runId, outDir, workRoot, tasksDir });
    return;
  }
  checkPrereqs({ opts, hostId, repoRoot, cliPath, hostBin });
  ensureDir(outDir);
  ensureDir(workRoot);
  const workDir = path.join(workRoot, runId);
  ensureDir(workDir);
  const results = [];
  if (opts.mode === "per-task") {
    for (const task of tasks) {
      const result = await runPerTask({ task, opts, runId, outDir, workRoot, repoRoot, cliPath, hostBin, hostId });
      results.push(result);
      process.stdout.write(`${task.id}: ${result.pass ? "pass" : "fail"} (calls=${result.call_stats.actual_calls}, tool_selection=${result.scores.tool_selection})\n`);
    }
  } else {
    const batches = chunk(tasks, opts.batchSize);
    for (let index = 0; index < batches.length; index += 1) {
      const batchTasks = batches[index];
      const batchResults = await runSessionBatch({
        batchTasks,
        batchIndex: index + 1,
        opts,
        runId,
        outDir,
        workRoot,
        repoRoot,
        cliPath,
        hostBin,
        hostId,
      });
      results.push(...batchResults);
      process.stdout.write(`batch ${index + 1}: ${batchResults.filter((result) => result.pass).length}/${batchResults.length} passed\n`);
    }
  }
  results.sort((a, b) => compareTasks({ id: a.task_id }, { id: b.task_id }));
  const summary = buildSummary({
    runId,
    hostId,
    model: opts.model,
    mode: opts.mode,
    batchSize: opts.batchSize,
    taskResults: results,
    generatedAt: new Date().toISOString(),
  });
  writeJson(path.join(outDir, "summary.json"), summary);
  fs.writeFileSync(path.join(outDir, "summary.md"), renderSummaryMd(summary, results));
  if (!opts.keepWork) {
    try {
      fs.rmSync(workDir, { recursive: true, force: true });
    } catch {
      // ignore cleanup errors
    }
  }
  process.stdout.write(
    `Agent eval ${summary.run_id} (${summary.host}, ${summary.model}): ${summary.verdict} — ${summary.passed}/${summary.tasks_total} passed, avg_tool_selection=${summary.avg_tool_selection}, security_violations=${summary.security_violations}\n`,
  );
}

async function main(argv) {
  const opts = parseArgs(argv);
  if (opts.help) {
    process.stdout.write(`${usage()}\n`);
    return 0;
  }
  if (opts.scoreOnly) {
    runScoreOnly(opts);
    return 0;
  }
  await runEval(opts);
  return 0;
}

export {
  applyPromptReplacements,
  buildBatchTurn1Prompt,
  buildBatchTurn2Prompt,
  buildCodexConfig,
  buildContinueConfig,
  buildHostCommand,
  buildStepMap,
  buildSummary,
  buildTaskPrompt,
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
  parseTraceFile,
  renderSummaryMd,
  scoreTask,
  segmentBatchCalls,
  selectTasks,
  loadTasks,
};

const isMain = process.argv[1] && path.resolve(process.argv[1]) === fileURLToPath(import.meta.url);
if (isMain) {
  main(process.argv.slice(2))
    .then((code) => {
      if (typeof code === "number") process.exitCode = code;
    })
    .catch((err) => {
      process.stderr.write(`error: ${err.message}\n`);
      process.exitCode = 1;
    });
}
