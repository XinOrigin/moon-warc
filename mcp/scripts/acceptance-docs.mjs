import { readFileSync } from "node:fs";
import path from "node:path";
import { fileURLToPath } from "node:url";

export const MCP_DIR = path.resolve(path.dirname(fileURLToPath(import.meta.url)), "..");
export const REPO_ROOT = path.resolve(MCP_DIR, "..");
export const DOCS_DIR = path.join(REPO_ROOT, "docs", "mcp");

function readDoc(name) {
  return readFileSync(path.join(DOCS_DIR, name), "utf8");
}

function section(text, startPattern, endPattern) {
  const start = text.search(startPattern);
  if (start < 0) {
    throw new Error(`section start not found: ${startPattern}`);
  }
  const rest = text.slice(start);
  const end = endPattern ? rest.slice(1).search(endPattern) : -1;
  return end < 0 ? rest : rest.slice(0, end + 1);
}

function stripTicks(value) {
  return value.replace(/`/g, "").replace(/\*\*/g, "").trim();
}

export function parseErrorTaxonomy() {
  const text = section(readDoc("application-api.md"), /^## 3\. Error taxonomy/m, /^Transport mapping:/m);
  const rows = [];
  for (const line of text.split(/\r?\n/)) {
    const match = /^\|\s*`(E_[A-Z_]+)`\s*\|\s*([^|]+)\|\s*([^|]+)\|\s*([^|]+)\|/.exec(line);
    if (!match) {
      continue;
    }
    const retryableRaw = stripTicks(match[2]);
    rows.push({
      code: match[1],
      retryable: retryableRaw,
      retryable_default: retryableRaw === "yes" || retryableRaw.startsWith("5xx yes"),
      retryable_conditional: retryableRaw.includes("5xx"),
      meaning: stripTicks(match[3]),
      details: stripTicks(match[4]),
    });
  }
  return rows;
}

export function parseLimits() {
  const text = section(readDoc("application-api.md"), /^## 4\. Resource budgets and limits/m, /^Enforcement rules:/m);
  const rows = [];
  for (const line of text.split(/\r?\n/)) {
    const match = /^\|\s*`([A-Z0-9_]+)`\s*\|\s*([^|]+)\|\s*([^|]+)\|\s*([^|]+)\|/.exec(line);
    if (!match) {
      continue;
    }
    rows.push({
      limit: match[1],
      default: stripTicks(match[2]),
      hard_cap: stripTicks(match[3]),
      applies_to: stripTicks(match[4]),
    });
  }
  return rows;
}

export function parseToolNames() {
  const text = readDoc("tools.md");
  const names = [];
  for (const match of text.matchAll(/^## \d+\. Tool \d+ — `([a-z_]+)`/gm)) {
    names.push(match[1]);
  }
  return names;
}

export function parseToolErrorLists() {
  const text = readDoc("tools.md");
  const headings = [...text.matchAll(/^## \d+\. Tool \d+ — `([a-z_]+)`/gm)];
  const result = {};
  for (let i = 0; i < headings.length; i += 1) {
    const name = headings[i][1];
    const start = headings[i].index;
    const end = i + 1 < headings.length ? headings[i + 1].index : text.length;
    const body = text.slice(start, end);
    const line = body.split(/\r?\n/).find((entry) => entry.startsWith("**Errors.**"));
    if (!line) {
      result[name] = [];
      continue;
    }
    const codes = [];
    for (const match of line.matchAll(/`(E_[A-Z_]+)`/g)) {
      if (!codes.includes(match[1])) {
        codes.push(match[1]);
      }
    }
    result[name] = codes;
  }
  return result;
}

export function parseProvenanceSummary() {
  const text = section(readDoc("tools.md"), /^### 15\.3 Provenance summary/m, /^### 15\.4/m);
  const result = {};
  for (const line of text.split(/\r?\n/)) {
    const match = /^\|\s*`([a-z_]+)`\s*\|\s*`([a-z]+)`\s*\|/.exec(line);
    if (match) {
      result[match[1]] = match[2];
    }
  }
  return result;
}

export function parseThreatModelRows() {
  const text = section(readDoc("threat-model.md"), /^## 5\. Security verification plan/m, /^## 6\./m);
  const rows = [];
  for (const line of text.split(/\r?\n/)) {
    if (!line.startsWith("|")) {
      continue;
    }
    const cells = line.split("|").slice(1, -1).map((cell) => cell.trim());
    if (cells.length < 3 || cells[0] === "Area" || /^-+$/.test(cells[0])) {
      continue;
    }
    rows.push({ area: cells[0], tests: cells[1], expected: cells[2] });
  }
  return rows;
}

export function parseRetentionPolicy() {
  const text = section(readDoc("job-artifact-model.md"), /^### 4\.5 Retention policy/m, /^Rules:/m);
  const rows = [];
  for (const line of text.split(/\r?\n/)) {
    const match = /^\|\s*`([a-z]+)`\s*\|\s*([^|]+)\|\s*([^|]+)\|/.exec(line);
    if (match) {
      rows.push({ class: match[1], expiry: stripTicks(match[2]), use: stripTicks(match[3]) });
    }
  }
  return rows;
}

export function parseReaperSteps() {
  const text = section(readDoc("job-artifact-model.md"), /^## 6\. Crash recovery and garbage collection/m, /^## 7\./m);
  const steps = [];
  for (const line of text.split(/\r?\n/)) {
    const match = /^(\d+)\.\s+(.*)$/.exec(line);
    if (match) {
      steps.push({ step: Number(match[1]), text: stripTicks(match[2]) });
    }
  }
  return steps;
}

export function parseProvenanceAuditRules() {
  const text = section(readDoc("acceptance-metrics.md"), /^## 8\. Provenance audit/m, /^## 9\./m);
  const rules = [];
  for (const line of text.split(/\r?\n/)) {
    const match = /^(\d+)\.\s+(.*)$/.exec(line);
    if (match) {
      rules.push({ rule: Number(match[1]), text: stripTicks(match[2]) });
    }
  }
  return rules;
}
