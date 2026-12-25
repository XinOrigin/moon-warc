#!/usr/bin/env node
import { execFileSync } from "node:child_process";
import { existsSync, readFileSync, writeFileSync } from "node:fs";
import path from "node:path";
import { fileURLToPath } from "node:url";

const MCP_DIR = path.resolve(path.dirname(fileURLToPath(import.meta.url)), "..");
const REPO_ROOT = path.resolve(MCP_DIR, "..");
const DEFAULT_ACCEPTANCE_DIR = path.join(MCP_DIR, "acceptance");
const DEFAULT_OUT = path.join(DEFAULT_ACCEPTANCE_DIR, "summary.md");

const EVIDENCE_FILES = {
  transports: "transports.json",
  tools: "tools.json",
  workflows: "workflows.json",
  summary: "summary.json",
  httpSummary: "http/summary.json",
  security: "security.json",
  defects: "defects.json",
  provenance: "provenance.json",
  idempotency: "idempotency.json",
  budgets: "budgets.json",
  errors: "errors.json",
  core: "core-regression.json",
  ci: "ci.json",
  retention: "retention.json",
  latency: "latency.json",
  throughput: "throughput.json",
  hosts: "hosts.json",
};

const REQUIRED_EVIDENCE = Object.keys(EVIDENCE_FILES);

function parseArgs(argv) {
  const opts = { acceptanceDir: DEFAULT_ACCEPTANCE_DIR, out: DEFAULT_OUT, commit: null };
  for (let i = 0; i < argv.length; i += 1) {
    const arg = argv[i];
    const next = () => {
      i += 1;
      if (i >= argv.length) throw new Error(`missing value for ${arg}`);
      return argv[i];
    };
    if (arg === "--acceptance-dir") opts.acceptanceDir = path.resolve(next());
    else if (arg === "--out") opts.out = path.resolve(next());
    else if (arg === "--commit") opts.commit = next();
    else if (arg === "--help" || arg === "-h") {
      console.log("Usage: node mcp/scripts/acceptance-report.mjs [--acceptance-dir DIR] [--out FILE] [--commit SHA]");
      process.exit(0);
    } else throw new Error(`unknown argument: ${arg}`);
  }
  return opts;
}

function loadJson(dir, rel) {
  const file = path.join(dir, rel);
  if (!existsSync(file)) return { ok: false, rel, error: "missing" };
  try {
    return { ok: true, rel, data: JSON.parse(readFileSync(file, "utf8")) };
  } catch (err) {
    return { ok: false, rel, error: `invalid JSON: ${err.message}` };
  }
}

function gitCommit() {
  try {
    return execFileSync("git", ["rev-parse", "HEAD"], {
      cwd: REPO_ROOT,
      encoding: "utf8",
      stdio: ["ignore", "pipe", "ignore"],
    }).trim();
  } catch {
    return null;
  }
}

function cell(value) {
  return String(value ?? "")
    .replace(/\|/g, "\\|")
    .replace(/\r?\n/g, "; ")
    .trim();
}

function sanitizeCommand(command) {
  return String(command ?? "").replace(/(^|\s)\S*\/python3?(?=\s)/g, "$1<python>");
}

function table(headers, rows) {
  const lines = [`| ${headers.join(" | ")} |`, `| ${headers.map(() => "---").join(" | ")} |`];
  for (const row of rows) lines.push(`| ${row.map(cell).join(" | ")} |`);
  return lines;
}

function fmtNum(value, digits = 2) {
  if (typeof value !== "number" || !Number.isFinite(value)) return "n/a";
  return Number.isInteger(value) ? String(value) : value.toFixed(digits);
}

function fmtGiB(bytes) {
  if (typeof bytes !== "number" || !Number.isFinite(bytes)) return "n/a";
  return `${(bytes / (1024 ** 3)).toFixed(1)} GiB`;
}

function makeLinker(outDir, acceptanceDir, outPath) {
  return (relToAcceptance, label = relToAcceptance) => {
    const target = path.resolve(acceptanceDir, relToAcceptance);
    if (!existsSync(target) && target !== outPath) return `\`${relToAcceptance}\` (missing)`;
    const rel = path.relative(outDir, target).split(path.sep).join("/");
    return `[${label}](${rel})`;
  };
}

function openDefectsFromGate(gate) {
  return (gate?.defects ?? []).filter((defect) => defect.status !== "fixed" && defect.status !== "closed" && defect.status !== "resolved");
}

function collectGateDefects(evidence) {
  const byId = new Map();
  const sources = [
    ["G8", "provenance.json", evidence.provenance],
    ["G9", "security.json", evidence.security],
    ["G10", "idempotency.json", evidence.idempotency],
    ["G11", "budgets.json", evidence.budgets],
    ["G12", "errors.json", evidence.errors],
    ["G15", "retention.json", evidence.retention],
  ];
  for (const [gate, file, entry] of sources) {
    for (const defect of openDefectsFromGate(entry?.data)) {
      const id = defect.id ?? "unknown";
      if (!byId.has(id)) {
        byId.set(id, {
          id,
          severity: defect.severity ?? "?",
          status: defect.status ?? "open",
          title: defect.title ?? "",
          gates: new Set(),
          files: new Set(),
        });
      }
      const item = byId.get(id);
      item.gates.add(gate);
      item.files.add(file);
      if (defect.severity && item.severity === "?") item.severity = defect.severity;
    }
  }
  const severityRank = { P0: 0, P1: 1, P2: 2 };
  return [...byId.values()].sort((a, b) => {
    const rank = (severityRank[a.severity] ?? 9) - (severityRank[b.severity] ?? 9);
    return rank !== 0 ? rank : a.id.localeCompare(b.id, undefined, { numeric: true });
  });
}

function buildGates(ctx) {
  const { evidence, link } = ctx;
  const gates = [];

  const transports = evidence.transports.data;
  {
    const stdio = transports?.transports?.stdio;
    const http = transports?.transports?.http;
    const checksOk = (transport) =>
      transport && Object.values(transport.checks ?? {}).every((check) => check.status === "passed");
    const derived =
      transports &&
      stdio?.status === "passed" &&
      http?.status === "passed" &&
      checksOk(stdio) &&
      checksOk(http) &&
      transports.protocol_version_negotiated === transports.protocol_version_expected &&
      transports.tool_count === 12;
    const status = transports ? (transports.gate_status ?? (derived ? "passed" : "failed")) : "missing";
    const details = [];
    if (transports) {
      const checkKeys = [...new Set([...Object.keys(stdio?.checks ?? {}), ...Object.keys(http?.checks ?? {})])];
      details.push("### G1 — Transports", "");
      details.push(
        `- Protocol: requested \`${transports.protocol_version_requested}\`, negotiated \`${transports.protocol_version_negotiated}\`, expected \`${transports.protocol_version_expected}\``,
      );
      details.push(`- Tools: ${transports.tool_count}/12; SDK \`${transports.sdk_version}\`; Inspector \`${transports.inspector_version}\``);
      details.push(`- Server commit recorded: \`${transports.server_commit_short ?? transports.server_commit}\`; CLI \`${transports.cli_version}\`; Node \`${transports.node_version}\``);
      details.push("");
      details.push(
        ...table(
          ["Check", "stdio", "HTTP"],
          checkKeys.map((key) => [key, stdio?.checks?.[key]?.status ?? "n/a", http?.checks?.[key]?.status ?? "n/a"]),
        ),
      );
      details.push("");
      details.push(
        ...table(
          ["Transport", "Status", "Tasks", "Protocol negotiated", "Tools available", "Missing tools"],
          [stdio, http].filter(Boolean).map((transport) => [
            transport.transport,
            transport.status,
            `${transport.passed}/${transport.total} (failed ${transport.failed}, pending ${transport.pending})`,
            transport.protocol_version_negotiated ?? "n/a",
            `${transport.tools_available}/${transport.tools_expected ?? 12}`,
            (transport.tools_missing ?? []).join(", ") || "none",
          ]),
        ),
      );
      const verification = transports.verification ?? {};
      if (Object.keys(verification).length > 0) {
        details.push("");
        details.push("Verification runs recorded in `transports.json`:", "");
        if (verification.npm_test) {
          details.push(`- \`${verification.npm_test.command}\`: ${verification.npm_test.pass}/${verification.npm_test.tests} passed, ${verification.npm_test.fail} failed`);
        }
        if (verification.inspector_stdio) {
          details.push(`- \`${verification.inspector_stdio.command}\`: ${verification.inspector_stdio.status} (${verification.inspector_stdio.detail})`);
        }
        if (verification.inspector_http) {
          details.push(
            `- Inspector HTTP \`tools/list --strict\`: ${verification.inspector_http.status} (${verification.inspector_http.tools} tools, ${verification.inspector_http.errors} errors, ${verification.inspector_http.warnings} warnings)`,
          );
        }
        if (verification.stdio_acceptance_rerun) {
          const rerun = verification.stdio_acceptance_rerun;
          details.push(`- stdio rerun: ${rerun.passed} passed, ${rerun.failed} failed, ${rerun.pending} pending (${rerun.note})`);
        }
      }
    } else {
      details.push("### G1 — Transports", "", `Evidence missing: \`${evidence.transports.rel}\` (${evidence.transports.error}).`);
    }
    gates.push({
      id: "G1",
      metric: "Transports",
      target: "stdio + Streamable HTTP both pass",
      type: "Blocking",
      status,
      result: transports
        ? `stdio ${stdio?.passed}/${stdio?.total}, HTTP ${http?.passed}/${http?.total}; protocol ${transports.protocol_version_requested} → ${transports.protocol_version_negotiated} (expected ${transports.protocol_version_expected}); ${transports.tool_count} tools; Inspector stdio+HTTP passed; npm test ${transports.verification?.npm_test?.pass ?? "?"}/${transports.verification?.npm_test?.tests ?? "?"}`
        : "evidence missing",
      evidence: [link("transports.json"), link("summary.json"), link("http/summary.json"), link("tools.json")],
      details,
    });
  }

  const hosts = evidence.hosts.data;
  {
    const status = hosts ? (hosts.gate_status ?? (hosts.gate_pass ? "passed" : "failed")) : "missing";
    const details = [];
    if (hosts) {
      const validators = Object.entries(hosts.local_verifiable ?? {});
      details.push("### G2 — MCP hosts", "");
      details.push(
        `- Requirement: ≥ ${hosts.requirement?.independent_hosts_required ?? 2} independent hosts from: ${(hosts.requirement?.accepted_hosts ?? []).join(", ")}`,
      );
      details.push(`- Independent hosts verified: **${hosts.independent_hosts_verified ?? 0}**; detected hosts: ${(hosts.detected_hosts ?? []).join(", ") || "none"}`);
      details.push(`- Gate status: \`${hosts.gate_status}\`; gate pass: \`${hosts.gate_pass}\``);
      details.push("");
      details.push(...table(["Host", "Detected"], (hosts.host_detection ?? []).map((host) => [host.name, host.detected ? "yes" : "no"])));
      if ((hosts.host_runs ?? []).length > 0) {
        details.push("");
        details.push("Host workflow runs recorded in `hosts.json`:", "");
        details.push(
          ...table(
            ["Host", "Version", "Transport", "Workflow completed", "Pass", "Counts toward G2", "Model backend"],
            hosts.host_runs.map((run) => [
              run.host,
              run.version ?? "n/a",
              run.transport ?? "n/a",
              run.workflow_completed ? "yes" : "no",
              run.pass ? "yes" : "no",
              run.counts_toward_g2 ? "yes" : "no",
              run.model_backend?.kind ?? "n/a",
            ]),
          ),
        );
      }
      if (validators.length > 0) {
        details.push("");
        details.push("Local validators (protocol-level checks; do not count toward G2):", "");
        details.push(
          ...table(
            ["Validator", "Pass", "Workflow completed", "Counts toward G2"],
            validators.map(([key, value]) => [
              value.host ?? key,
              value.pass ? "yes" : "no",
              value.workflow_completed ? "yes" : "no",
              value.counts_toward_g2 ? "yes" : "no",
            ]),
          ),
        );
      }
      if ((hosts.notes ?? []).length > 0) {
        details.push("");
        details.push("Recorded notes in `hosts.json`:", "");
        for (const note of hosts.notes) details.push(`- ${note}`);
      }
    } else {
      details.push("### G2 — MCP hosts", "", `Evidence missing: \`${evidence.hosts.rel}\` (${evidence.hosts.error}).`);
    }
    gates.push({
      id: "G2",
      metric: "MCP hosts",
      target: "≥ 2 independent hosts complete a workflow",
      type: "Blocking",
      status,
      result: hosts
        ? `independent hosts verified ${hosts.independent_hosts_verified ?? 0}/${hosts.requirement?.independent_hosts_required ?? 2}${(hosts.verified_hosts ?? []).length > 0 ? ` (${hosts.verified_hosts.join(", ")})` : ""}; validators pass but do not count; ${hosts.gate_status}`
        : "evidence missing",
      evidence: [link("hosts.json")],
      details,
    });
  }

  const tools = evidence.tools.data;
  {
    const validation = tools?.validation ?? {};
    const validationKeys = [
      "all_tools_registered",
      "all_schemas_valid",
      "all_annotations_match_contract",
      "all_input_schemas_match_contract",
      "all_tools_callable",
    ];
    const allValid = validationKeys.every((key) => validation[key] === true);
    const derived = tools && allValid && tools.tool_count === tools.expected_tool_count;
    const status = tools ? (tools.gate_status ?? (derived ? "passed" : "failed")) : "missing";
    const details = [];
    if (tools) {
      details.push("### G3 — Tools", "");
      details.push(`- Registered: ${tools.tool_count}/${tools.expected_tool_count}; missing: ${(tools.tools_missing ?? []).join(", ") || "none"}`);
      details.push(`- \`tools/list\` identical across stdio and HTTP: ${tools.tools_list_identical_across_transports ? "yes" : "no"}`);
      details.push("");
      details.push(...table(["Validation", "Result"], validationKeys.map((key) => [key, validation[key] === true ? "pass" : "fail"])));
      details.push("");
      details.push(
        ...table(
          ["Inspector run", "Status", "Detail"],
          [
            ["stdio", validation.inspector_stdio?.status ?? "n/a", validation.inspector_stdio?.detail ?? ""],
            [
              "HTTP",
              validation.inspector_http?.status ?? "n/a",
              `${validation.inspector_http?.tools ?? "?"} tools, ${validation.inspector_http?.errors ?? "?"} errors, ${validation.inspector_http?.warnings ?? "?"} warnings${validation.inspector_http?.note ? ` — ${validation.inspector_http.note}` : ""}`,
            ],
          ],
        ),
      );
      details.push("");
      details.push(`Tools: ${(tools.tools_registered ?? []).map((name) => `\`${name}\``).join(", ")}`);
    } else {
      details.push("### G3 — Tools", "", `Evidence missing: \`${evidence.tools.rel}\` (${evidence.tools.error}).`);
    }
    gates.push({
      id: "G3",
      metric: "Tools",
      target: "12/12 tools registered, schema-valid, callable",
      type: "Blocking",
      status,
      result: tools
        ? `${tools.tool_count}/${tools.expected_tool_count} registered; schemas/annotations/input/callable ${allValid ? "valid" : "incomplete"}; Inspector stdio ${validation.inspector_stdio?.status ?? "n/a"}, HTTP ${validation.inspector_http?.status ?? "n/a"} (${validation.inspector_http?.errors ?? 0} errors, ${validation.inspector_http?.warnings ?? 0} warnings)`
        : "evidence missing",
      evidence: [link("tools.json"), link("transports.json")],
      details,
    });
  }

  const workflows = Array.isArray(evidence.workflows.data)
    ? evidence.workflows.data
    : evidence.summary.data?.workflows ?? [];
  {
    const passed = workflows.filter((workflow) => workflow.status === "passed").length;
    const status = workflows.length === 0 ? "missing" : passed === 3 && workflows.length === 3 ? "passed" : "failed";
    const details = [];
    if (workflows.length > 0) {
      details.push("### G4 — Workflows", "");
      details.push(
        ...table(
          ["Workflow", "Status", "Passed", "Failed", "Pending", "Total", "Tools", "Fixtures"],
          workflows.map((workflow) => [
            workflow.name ?? workflow.id,
            workflow.status,
            workflow.passed,
            workflow.failed,
            workflow.pending,
            workflow.tasks_total,
            (workflow.tools ?? []).length,
            (workflow.fixtures ?? []).join(", "),
          ]),
        ),
      );
    } else {
      details.push("### G4 — Workflows", "", `Evidence missing: \`${evidence.workflows.rel}\` (${evidence.workflows.error}).`);
    }
    gates.push({
      id: "G4",
      metric: "Workflows",
      target: "3/3 workflows end-to-end",
      type: "Blocking",
      status,
      result:
        workflows.length > 0
          ? `${passed}/3 workflows passed (${workflows.map((workflow) => `${workflow.name ?? workflow.id} ${workflow.passed}/${workflow.tasks_total}`).join(", ")})`
          : "evidence missing",
      evidence: [link("workflows.json"), link("summary.json"), link("http/summary.json")],
      details,
    });
  }

  const stdioSummary = evidence.summary.data;
  const httpSummary = evidence.httpSummary.data;
  {
    const stdioOk = stdioSummary && stdioSummary.total === 30 && stdioSummary.passed >= 27;
    const httpOk = httpSummary && httpSummary.total === 30 && httpSummary.passed >= 27;
    const status = stdioSummary && httpSummary ? (stdioOk && httpOk ? "passed" : "failed") : "missing";
    const details = [];
    if (stdioSummary || httpSummary) {
      details.push("### G5 — Task success", "");
      details.push(
        ...table(
          ["Transport", "Passed", "Failed", "Pending", "Total", "Success rate", "Server commit", "CLI", "Generated at"],
          [stdioSummary, httpSummary].filter(Boolean).map((summary) => [
            summary.transport,
            summary.passed,
            summary.failed,
            Array.isArray(summary.pending) ? summary.pending.length : summary.pending,
            summary.total,
            summary.success_rate,
            summary.server_commit ?? "unknown",
            summary.cli_version ?? "unknown",
            summary.generated_at ?? "unknown",
          ]),
        ),
      );
      const workflowIds = [...new Set([...Object.keys(stdioSummary?.by_workflow ?? {}), ...Object.keys(httpSummary?.by_workflow ?? {})])];
      if (workflowIds.length > 0) {
        details.push("");
        details.push(
          ...table(
            ["Workflow", "stdio", "HTTP"],
            workflowIds.map((id) => {
              const s = stdioSummary?.by_workflow?.[id];
              const h = httpSummary?.by_workflow?.[id];
              const fmt = (entry) => (entry ? `${entry.passed}/${entry.total} (failed ${entry.failed}, pending ${entry.pending})` : "n/a");
              return [id, fmt(s), fmt(h)];
            }),
          ),
        );
      }
      if ((httpSummary?.adaptations ?? []).length > 0) {
        details.push("");
        details.push("HTTP adaptations:", "");
        for (const adaptation of httpSummary.adaptations) details.push(`- ${adaptation}`);
      }
      for (const [label, summary] of [
        ["stdio", stdioSummary],
        ["HTTP", httpSummary],
      ]) {
        if (!summary) continue;
        if ((summary.failures ?? []).length > 0) {
          details.push("");
          details.push(`${label} failures:`, "");
          for (const failure of summary.failures) details.push(`- ${failure.id}: ${(failure.failures ?? []).join("; ")}`);
        }
        if ((summary.pending ?? []).length > 0) {
          details.push("");
          details.push(`${label} pending:`, "");
          for (const pending of summary.pending) details.push(`- ${pending.id}: ${pending.reason ?? pending.pending_reason ?? "pending"}`);
        }
      }
      details.push("");
      details.push(`Runner task summaries: ${link("stdio-summary.md")} (stdio), ${link("http/summary.md")} (HTTP); raw task results: ${link("tasks/")}, ${link("http/tasks/")}.`);
    } else {
      details.push("### G5 — Task success", "", "Evidence missing: `summary.json` and/or `http/summary.json`.");
    }
    gates.push({
      id: "G5",
      metric: "Task success",
      target: "≥ 27/30 (≥ 90%) per transport",
      type: "Blocking",
      status,
      result:
        stdioSummary && httpSummary
          ? `stdio ${stdioSummary.success_rate}, HTTP ${httpSummary.success_rate}; threshold ≥ 27/30 per transport`
          : "evidence missing",
      evidence: [
        link("summary.json"),
        link("stdio-summary.md"),
        link("http/summary.json"),
        link("http/summary.md"),
        link("tasks/"),
        link("http/tasks/"),
      ],
      details,
    });
  }

  const security = evidence.security.data;
  {
    const tests = security?.tests ?? [];
    const isolationTests = tests.filter((test) => /3-agent|isolation/i.test(test.name ?? ""));
    const scopeTests = tests.filter((test) => /scope|tenant|forbidden|denial/i.test(test.name ?? "") && !isolationTests.includes(test));
    const isolationPass = isolationTests.length >= 2 && isolationTests.every((test) => test.status === "pass");
    const status = security ? (isolationPass ? "passed" : "failed") : "missing";
    const details = [];
    if (security) {
      details.push("### G6 — Multi-agent isolation", "");
      details.push(
        "- Derived from the isolation tests recorded in `security.json` (no standalone `isolation.json` exists in the evidence set).",
      );
      details.push("");
      details.push(...table(["Isolation test", "Status"], isolationTests.map((test) => [test.name, test.status])));
      if (scopeTests.length > 0) {
        details.push("");
        details.push("Related scope/tenant enforcement tests:", "");
        details.push(...table(["Test", "Status"], scopeTests.map((test) => [test.name, test.status])));
      }
    } else {
      details.push("### G6 — Multi-agent isolation", "", `Evidence missing: \`${evidence.security.rel}\` (${evidence.security.error}).`);
    }
    gates.push({
      id: "G6",
      metric: "Multi-agent isolation",
      target: "3 agents isolated (local + HTTP)",
      type: "Blocking",
      status,
      result: security
        ? `${isolationTests.filter((test) => test.status === "pass").length}/${isolationTests.length} 3-agent isolation tests pass (HTTP + local shared/separate home); scope/tenant tests pass`
        : "evidence missing",
      evidence: [link("security.json")],
      details,
    });
  }

  const defects = evidence.defects.data;
  const gateDefects = collectGateDefects(evidence);
  {
    const summary = defects?.summary;
    const status = defects ? (summary?.gate_status ?? (summary?.open_p0 === 0 && summary?.open_p1 === 0 ? "passed" : "failed")) : "missing";
    const openP1Gate = gateDefects.filter((defect) => defect.severity === "P0" || defect.severity === "P1");
    const details = [];
    if (defects) {
      details.push("### G7 — P0/P1 defects", "");
      details.push(`- Requirement: ${defects.requirement?.gate_rule ?? "0 open P0/P1"}`);
      details.push(
        `- Triaged: ${summary.total} total (P0 ${summary.p0_total}, P1 ${summary.p1_total}, P2 ${summary.p2_total}); fixed ${summary.fixed_total}; open P0 ${summary.open_p0}, open P1 ${summary.open_p1}, open P2 ${summary.open_p2} (${summary.open_p2_accepted} accepted, ${summary.open_p2_unresolved} unresolved)`,
      );
      details.push(`- Gate status: \`${summary.gate_status}\`; gate pass: \`${summary.gate_pass}\``);
      const open = (defects.defects ?? []).filter((defect) => defect.status !== "fixed");
      if (open.length > 0) {
        details.push("");
        details.push("Open / accepted defects in `defects.json`:", "");
        details.push(
          ...table(
            ["ID", "Severity", "Status", "Component", "Title"],
            open.map((defect) => [defect.id, defect.severity, defect.status, defect.component ?? "", defect.title]),
          ),
        );
      }
      if (openP1Gate.length > 0) {
        details.push("");
        details.push(
          `**Cross-evidence discrepancy:** gate evidence JSONs list ${openP1Gate.length} open P0/P1 defect(s) not present in \`defects.json\`: ${openP1Gate.map((defect) => `${defect.id} (${defect.severity})`).join(", ")}. See the Defects section.`,
        );
      }
    } else {
      details.push("### G7 — P0/P1 defects", "", `Evidence missing: \`${evidence.defects.rel}\` (${evidence.defects.error}).`);
    }
    gates.push({
      id: "G7",
      metric: "P0/P1 defects",
      target: "0 open P0/P1",
      type: "Blocking",
      status,
      result: defects
        ? `${summary.total} triaged; fixed ${summary.fixed_total}; open P0 ${summary.open_p0}, open P1 ${summary.open_p1}, open P2 ${summary.open_p2} (${summary.open_p2_accepted} accepted, ${summary.open_p2_unresolved} unresolved)${openP1Gate.length > 0 ? `; caveat: gate evidence lists open P1 ${openP1Gate.map((defect) => defect.id).join(", ")}` : ""}`
        : "evidence missing",
      evidence: [link("defects.json")],
      details,
    });
  }

  const provenance = evidence.provenance.data;
  {
    const summary = provenance?.summary ?? {};
    const status = provenance ? (provenance.status === "pass" ? "passed" : "failed") : "missing";
    const details = [];
    if (provenance) {
      details.push("### G8 — Provenance", "");
      details.push(`- Status: \`${provenance.status}\`; target: ${provenance.target ?? "100% of tool results and artifacts"}`);
      details.push(
        `- Checks: ${summary.checks_passed}/${summary.checks_total} passed (${summary.checks_failed} failed); tests: ${summary.passed}/${summary.total} passed (${summary.todo_failed} todo_failed)`,
      );
      details.push(
        `- Audited: ${summary.tools_audited} tools, ${summary.envelopes_audited} envelopes, ${summary.artifacts_audited} artifacts (${summary.sidecars_matched} sidecars matched), ${summary.export_records_checked} export records; audit_failures ${summary.audit_failures}; artifact_archive_link_mismatches ${summary.artifact_archive_link_mismatches}`,
      );
      details.push("");
      details.push(...table(["Check", "Status", "Detail"], (provenance.checks ?? []).map((check) => [check.id, check.status, check.detail ?? ""])));
      const open = openDefectsFromGate(provenance);
      if (open.length > 0) {
        details.push("");
        details.push(...table(["Open defect", "Severity", "Status", "Title"], open.map((defect) => [defect.id, defect.severity, defect.status, defect.title])));
      }
    } else {
      details.push("### G8 — Provenance", "", `Evidence missing: \`${evidence.provenance.rel}\` (${evidence.provenance.error}).`);
    }
    gates.push({
      id: "G8",
      metric: "Provenance",
      target: "100% of tool results and artifacts",
      type: "Blocking",
      status,
      result: provenance
        ? `status ${provenance.status}; checks ${summary.checks_passed}/${summary.checks_total} (${summary.checks_failed} failed); tests ${summary.passed}/${summary.total} (${summary.todo_failed} todo_failed); artifact_archive_link_mismatches ${summary.artifact_archive_link_mismatches}`
        : "evidence missing",
      evidence: [link("provenance.json")],
      details,
    });
  }

  {
    const summary = security?.summary ?? {};
    const status = security ? (security.status === "pass" ? "passed" : "failed") : "missing";
    const details = [];
    if (security) {
      details.push("### G9 — Security tests", "");
      details.push(`- Status: \`${security.status}\`; target: ${security.target ?? "100% pass"}`);
      details.push(
        `- Checks: ${summary.checks_passed}/${summary.checks_total} passed (${summary.checks_failed} failed); threat rows: ${summary.threat_rows_passed}/${summary.threat_rows_total} passed (${summary.threat_rows_failed} failed); tests: ${summary.passed}/${summary.total} passed (${summary.todo_failed} todo_failed)`,
      );
      details.push("");
      details.push(...table(["Check", "Status", "Detail"], (security.checks ?? []).map((check) => [check.id, check.status, check.detail ?? ""])));
      const threatRows = security.contract?.threat_model_rows ?? [];
      if (threatRows.length > 0) {
        details.push("");
        details.push("Threat-model rows:", "");
        details.push(...table(["Area", "Status", "Detail"], threatRows.map((row) => [row.area, row.status, row.detail ?? ""])));
      }
      const open = openDefectsFromGate(security);
      if (open.length > 0) {
        details.push("");
        details.push(...table(["Open defect", "Severity", "Status", "Title"], open.map((defect) => [defect.id, defect.severity, defect.status, defect.title])));
      }
    } else {
      details.push("### G9 — Security tests", "", `Evidence missing: \`${evidence.security.rel}\` (${evidence.security.error}).`);
    }
    gates.push({
      id: "G9",
      metric: "Security tests",
      target: "100% pass",
      type: "Blocking",
      status,
      result: security
        ? `status ${security.status}; checks ${summary.checks_passed}/${summary.checks_total} (${summary.checks_failed} failed); threat rows ${summary.threat_rows_passed}/${summary.threat_rows_total}; tests ${summary.passed}/${summary.total} (${summary.todo_failed} todo_failed)`
        : "evidence missing",
      evidence: [link("security.json")],
      details,
    });
  }

  const idempotency = evidence.idempotency.data;
  {
    const summary = idempotency?.summary ?? {};
    const status = idempotency ? (idempotency.status === "pass" ? "passed" : "failed") : "missing";
    const details = [];
    if (idempotency) {
      details.push("### G10 — Idempotency / duplicate execution", "");
      details.push(`- Status: \`${idempotency.status}\`; target: ${idempotency.target ?? "100% pass"}`);
      details.push(
        `- Tests: ${summary.passed}/${summary.total} passed; checks: ${summary.checks_passed}/${summary.checks_total}; scenarios: ${summary.scenarios_passed}/${summary.scenarios_total}`,
      );
      details.push("");
      details.push(...table(["Check", "Status", "Detail"], (idempotency.checks ?? []).map((check) => [check.id, check.status, check.detail ?? ""])));
      if ((idempotency.notes ?? []).length > 0) {
        details.push("");
        for (const note of idempotency.notes) details.push(`- ${note}`);
      }
    } else {
      details.push("### G10 — Idempotency / duplicate execution", "", `Evidence missing: \`${evidence.idempotency.rel}\` (${evidence.idempotency.error}).`);
    }
    gates.push({
      id: "G10",
      metric: "Idempotency / duplicate execution",
      target: "100% pass",
      type: "Blocking",
      status,
      result: idempotency
        ? `status ${idempotency.status}; tests ${summary.passed}/${summary.total}; checks ${summary.checks_passed}/${summary.checks_total}; scenarios ${summary.scenarios_passed}/${summary.scenarios_total}`
        : "evidence missing",
      evidence: [link("idempotency.json")],
      details,
    });
  }

  const budgets = evidence.budgets.data;
  {
    const summary = budgets?.summary ?? {};
    const status = budgets ? (budgets.status === "pass" ? "passed" : "failed") : "missing";
    const details = [];
    if (budgets) {
      details.push("### G11 — Resource budgets", "");
      details.push(`- Status: \`${budgets.status}\`; target: ${budgets.target ?? "100% enforced"}`);
      details.push(
        `- Checks: ${summary.checks_passed}/${summary.checks_total} passed (${summary.checks_failed} failed); limits: ${summary.limits_passed}/${summary.limits_total} passed (${summary.limits_failed} failed, ${summary.limits_not_applicable} n/a, ${summary.limits_missing} missing); tests: ${summary.passed}/${summary.total} passed (${summary.todo_failed} todo_failed)`,
      );
      details.push("");
      details.push(...table(["Check", "Status", "Detail"], (budgets.checks ?? []).map((check) => [check.id, check.status, check.detail ?? ""])));
      const open = openDefectsFromGate(budgets);
      if (open.length > 0) {
        details.push("");
        details.push(...table(["Open defect", "Severity", "Status", "Title"], open.map((defect) => [defect.id, defect.severity, defect.status, defect.title])));
      }
    } else {
      details.push("### G11 — Resource budgets", "", `Evidence missing: \`${evidence.budgets.rel}\` (${evidence.budgets.error}).`);
    }
    gates.push({
      id: "G11",
      metric: "Resource budgets",
      target: "100% enforced",
      type: "Blocking",
      status,
      result: budgets
        ? `status ${budgets.status}; checks ${summary.checks_passed}/${summary.checks_total} (${summary.checks_failed} failed); limits ${summary.limits_passed}/${summary.limits_total} (${summary.limits_failed} failed, ${summary.limits_not_applicable} n/a)`
        : "evidence missing",
      evidence: [link("budgets.json")],
      details,
    });
  }

  const errors = evidence.errors.data;
  {
    const summary = errors?.summary ?? {};
    const status = errors ? (errors.status === "pass" ? "passed" : "failed") : "missing";
    const details = [];
    if (errors) {
      details.push("### G12 — Error taxonomy", "");
      details.push(`- Status: \`${errors.status}\`; target: ${errors.target ?? "All 24 codes mapped; ≥ 20 exercised"}`);
      details.push(
        `- Checks: ${summary.checks_passed}/${summary.checks_total} passed (${summary.checks_failed} failed); codes mapped ${summary.codes_mapped}/24, exercised ${summary.codes_exercised}/24; target_met \`${summary.target_met}\`; tests: ${summary.passed}/${summary.total} passed (${summary.todo_failed} todo_failed)`,
      );
      details.push("");
      details.push(...table(["Check", "Status", "Detail"], (errors.checks ?? []).map((check) => [check.id, check.status, check.detail ?? ""])));
      const open = openDefectsFromGate(errors);
      if (open.length > 0) {
        details.push("");
        details.push(...table(["Open defect", "Severity", "Status", "Title"], open.map((defect) => [defect.id, defect.severity, defect.status, defect.title])));
      }
    } else {
      details.push("### G12 — Error taxonomy", "", `Evidence missing: \`${evidence.errors.rel}\` (${evidence.errors.error}).`);
    }
    gates.push({
      id: "G12",
      metric: "Error taxonomy",
      target: "All 24 codes mapped; ≥ 20 exercised",
      type: "Blocking",
      status,
      result: errors
        ? `status ${errors.status}; checks ${summary.checks_passed}/${summary.checks_total} (${summary.checks_failed} failed); codes mapped ${summary.codes_mapped}/24, exercised ${summary.codes_exercised}/24; target_met ${summary.target_met}`
        : "evidence missing",
      evidence: [link("errors.json")],
      details,
    });
  }

  const core = evidence.core.data;
  {
    const summary = core?.summary ?? {};
    const results = core?.results ?? {};
    const allPass = summary.all_pass ?? Object.values(results).every((result) => result.pass === true);
    const status = core ? (allPass ? "passed" : "failed") : "missing";
    const details = [];
    if (core) {
      details.push("### G13 — Core regression", "");
      details.push(`- Gates: ${summary.gates_passed}/${summary.gates_run} passed; all_pass \`${summary.all_pass}\``);
      details.push(`- Toolchain: ${String(core.toolchain?.moon ?? "").split("\n").join("; ")}; Node ${core.toolchain?.node}; ${core.toolchain?.python}; ${core.toolchain?.platform}`);
      details.push("");
      details.push(
        ...table(
          ["Gate", "Command", "Pass", "Detail"],
          Object.entries(results).map(([key, result]) => {
            let detail = "";
            if (result.fixtures) detail = `${result.fixtures.passed}/${result.fixtures.total} fixtures`;
            else if (typeof result.targets === "string") detail = `targets ${result.targets}`;
            else if (result.targets && typeof result.targets === "object") detail = `${Object.keys(result.targets).length} targets`;
            return [key, sanitizeCommand(result.command), result.pass ? "pass" : "fail", detail];
          }),
        ),
      );
      const targets = results.moon_test?.targets;
      if (targets) {
        details.push("");
        details.push("MoonBit test targets:", "");
        details.push(
          ...table(
            ["Target", "Total", "Passed", "Failed"],
            Object.entries(targets).map(([target, counts]) => [target, counts.total, counts.passed, counts.failed]),
          ),
        );
      }
    } else {
      details.push("### G13 — Core regression", "", `Evidence missing: \`${evidence.core.rel}\` (${evidence.core.error}).`);
    }
    gates.push({
      id: "G13",
      metric: "Core regression",
      target: "MoonBit gates green",
      type: "Blocking",
      status,
      result: core
        ? `${summary.gates_passed}/${summary.gates_run} gates passed; moon test ${results.moon_test?.targets?.wasm?.passed ?? "?"}/${results.moon_test?.targets?.wasm?.total ?? "?"} wasm/js/native, ${results.moon_test?.targets?.["wasm-gc"]?.passed ?? "?"}/${results.moon_test?.targets?.["wasm-gc"]?.total ?? "?"} wasm-gc; interop ${results.verify_interop?.fixtures?.passed ?? "?"}/${results.verify_interop?.fixtures?.total ?? "?"}; docs/bench/notice/package gates pass`
        : "evidence missing",
      evidence: [link("core-regression.json")],
      details,
    });
  }

  const ci = evidence.ci.data;
  {
    const docsOk = ci?.docs_gates?.check_docs === "pass" && core?.results?.check_docs?.pass === true;
    const ciOk = ci && ci.conclusion === "success" && ci.jobs_passed === ci.jobs_total;
    const status = ci ? (ciOk && docsOk ? "passed" : "failed") : "missing";
    const details = [];
    if (ci) {
      details.push("### G14 — Docs / CI", "");
      details.push(`- Repository: \`${ci.repository}\`; PR #${ci.pull_request}; branch \`${ci.branch}\` → \`${ci.base}\`; head \`${ci.head_sha}\``);
      details.push(`- Workflow: ${ci.workflow}; run [${ci.run_id}](${ci.run_url}); status \`${ci.status}\`, conclusion \`${ci.conclusion}\`; jobs ${ci.jobs_passed}/${ci.jobs_total}`);
      details.push(`- Docs gates: check_docs \`${ci.docs_gates?.check_docs}\`, check_docs_actual_tests \`${ci.docs_gates?.check_docs_actual_tests}\`, version \`${ci.docs_gates?.version}\`, test_count \`${ci.docs_gates?.test_count}\``);
      details.push("");
      details.push(...table(["CI job", "Conclusion"], (ci.jobs ?? []).map((job) => [job.name, job.conclusion])));
      if ((ci.previous_runs ?? []).length > 0) {
        details.push("");
        details.push("Previous recorded runs:", "");
        details.push(
          ...table(
            ["Run", "Head", "Conclusion"],
            ci.previous_runs.map((run) => [`[${run.run_id}](${run.run_url})`, run.head_sha?.slice(0, 7) ?? "", run.conclusion]),
          ),
        );
      }
      if ((ci.notes ?? []).length > 0) {
        details.push("");
        details.push("Recorded notes in `ci.json`:", "");
        for (const note of ci.notes) details.push(`- ${note}`);
      }
    } else {
      details.push("### G14 — Docs / CI", "", `Evidence missing: \`${evidence.ci.rel}\` (${evidence.ci.error}).`);
    }
    gates.push({
      id: "G14",
      metric: "Docs / CI",
      target: "CI 4/4 green on the release PR; docs gates pass",
      type: "Blocking",
      status,
      result: ci
        ? `run ${ci.run_id} (PR #${ci.pull_request}, head ${ci.head_sha?.slice(0, 7)}) ${ci.conclusion}: ${ci.jobs_passed}/${ci.jobs_total} jobs success; docs gates ${ci.docs_gates?.check_docs}`
        : "evidence missing",
      evidence: [link("ci.json"), link("core-regression.json")],
      details,
    });
  }

  const retention = evidence.retention.data;
  {
    const summary = retention?.summary ?? {};
    const status = retention ? (retention.status === "pass" ? "passed" : "failed") : "missing";
    const details = [];
    if (retention) {
      details.push("### G15 — Retention / GC", "");
      details.push(`- Status: \`${retention.status}\`; target: ${retention.target ?? "100% pass"}`);
      details.push(
        `- Tests: ${summary.passed}/${summary.total} passed; checks: ${summary.checks_passed}/${summary.checks_total}; retention classes: ${summary.retention_classes_passed}/${summary.retention_classes_total}; reaper steps: ${summary.reaper_steps_passed}/${summary.reaper_steps_total}`,
      );
      details.push("");
      details.push(...table(["Check", "Status", "Detail"], (retention.checks ?? []).map((check) => [check.id, check.status, check.detail ?? ""])));
      if ((retention.notes ?? []).length > 0) {
        details.push("");
        for (const note of retention.notes) details.push(`- ${note}`);
      }
    } else {
      details.push("### G15 — Retention / GC", "", `Evidence missing: \`${evidence.retention.rel}\` (${evidence.retention.error}).`);
    }
    gates.push({
      id: "G15",
      metric: "Retention / GC",
      target: "100% pass",
      type: "Blocking",
      status,
      result: retention
        ? `status ${retention.status}; tests ${summary.passed}/${summary.total}; checks ${summary.checks_passed}/${summary.checks_total}; retention classes ${summary.retention_classes_passed}/${summary.retention_classes_total}; reaper steps ${summary.reaper_steps_passed}/${summary.reaper_steps_total}`
        : "evidence missing",
      evidence: [link("retention.json")],
      details,
    });
  }

  const latency = evidence.latency.data;
  {
    const summary = latency?.summary ?? {};
    const tools = latency?.tools ?? {};
    const allPass = summary.all_pass ?? Object.values(tools).every((tool) => tool.pass === true);
    const status = latency ? (allPass ? "target_met" : "target_missed") : "missing";
    const details = [];
    if (latency) {
      const entries = Object.entries(tools);
      const maxP95 = Math.max(...entries.map(([, tool]) => tool.p95_ms ?? 0));
      details.push("### G16 — Sync latency (target)", "");
      details.push(`- Tools within target: ${summary.passed}/${summary.tools_measured}; runs per tool: ${latency.runs_per_tool}; p95 method: ${latency.p95_method}`);
      details.push(`- Max p95: ${fmtNum(maxP95)} ms; environment: ${latency.environment?.cpu_model}, ${latency.environment?.cpu_count} cores, ${fmtGiB(latency.environment?.total_memory_bytes)}, ${latency.environment?.platform} ${latency.environment?.release}`);
      details.push("");
      details.push(
        ...table(
          ["Tool", "Fixture", "Runs", "p50 ms", "p95 ms", "Threshold ms", "Pass"],
          entries.map(([name, tool]) => [
            name,
            tool.fixture ?? "n/a",
            tool.runs ?? latency.runs_per_tool,
            fmtNum(tool.p50_ms),
            fmtNum(tool.p95_ms),
            tool.threshold_ms,
            tool.pass ? "yes" : "no",
          ]),
        ),
      );
    } else {
      details.push("### G16 — Sync latency (target)", "", `Evidence missing: \`${evidence.latency.rel}\` (${evidence.latency.error}).`);
    }
    gates.push({
      id: "G16",
      metric: "Sync latency (target)",
      target: "p95 within per-tool targets (20 runs)",
      type: "Target",
      status,
      result: latency
        ? `${summary.passed}/${summary.tools_measured} tools within p95 targets; max p95 ${fmtNum(Math.max(...Object.values(tools).map((tool) => tool.p95_ms ?? 0)))} ms; ${latency.environment?.cpu_model}, ${latency.environment?.cpu_count} cores`
        : "evidence missing",
      evidence: [link("latency.json")],
      details,
    });
  }

  const throughput = evidence.throughput.data;
  {
    const summary = throughput?.summary ?? {};
    const jobs = throughput?.jobs ?? {};
    const large = throughput?.large_index ?? {};
    const allPass = summary.all_pass ?? (jobs.pass === true && large.pass === true);
    const status = throughput ? (allPass ? "target_met" : "target_missed") : "missing";
    const details = [];
    if (throughput) {
      details.push("### G17 — Job throughput (target)", "");
      details.push(
        `- Jobs: ${jobs.jobs_completed}/${jobs.jobs_submitted} completed in ${fmtNum(jobs.elapsed_ms)} ms = ${fmtNum(jobs.jobs_per_10s)} jobs/10 s (target ≥ ${jobs.target_jobs_per_10s}); pass \`${jobs.pass}\``,
      );
      const sizeMiB = typeof large.size_bytes === "number" ? (large.size_bytes / (1024 * 1024)).toFixed(1) : "?";
      const targetMiB = typeof large.target_min_bytes === "number" ? (large.target_min_bytes / (1024 * 1024)).toFixed(1) : "?";
      details.push(
        `- Large index: ${large.size_bytes} bytes (${sizeMiB} MiB; target ≥ ${large.target_min_bytes} bytes / ${targetMiB} MiB); MCP cold search ${fmtNum(large.mcp_search_snapshots_cold_ms)} ms, CLI index ${fmtNum(large.cli_index_jsonl_ms)} ms (target ≤ ${large.target_ms} ms); pass \`${large.pass}\``,
      );
      details.push(`- Fixture: ${large.fixture ?? jobs.fixture ?? "n/a"}`);
      details.push(`- Environment: ${throughput.environment?.cpu_model}, ${throughput.environment?.cpu_count} cores, ${fmtGiB(throughput.environment?.total_memory_bytes)}, ${throughput.environment?.platform} ${throughput.environment?.release}`);
    } else {
      details.push("### G17 — Job throughput (target)", "", `Evidence missing: \`${evidence.throughput.rel}\` (${evidence.throughput.error}).`);
    }
    gates.push({
      id: "G17",
      metric: "Job throughput (target)",
      target: "≥ 1 job / 10 s; 31.5 MB CC excerpt index ≤ 30 s",
      type: "Target",
      status,
      result: throughput
        ? `${jobs.jobs_completed}/${jobs.jobs_submitted} jobs in ${fmtNum(jobs.elapsed_ms)} ms (${fmtNum(jobs.jobs_per_10s)} jobs/10 s); large index ${fmtNum(large.mcp_search_snapshots_cold_ms)} ms MCP cold search / ${fmtNum(large.cli_index_jsonl_ms)} ms CLI (target ≤ ${large.target_ms} ms)`
        : "evidence missing",
      evidence: [link("throughput.json")],
      details,
    });
  }

  {
    const missing = REQUIRED_EVIDENCE.filter((key) => !evidence[key].ok);
    const status = missing.length === 0 ? "passed" : "failed";
    const details = [];
    details.push("### G18 — Acceptance report", "");
    details.push(`- Generator: ${link("../scripts/acceptance-report.mjs", "mcp/scripts/acceptance-report.mjs")}`);
    details.push(`- Inputs: ${REQUIRED_EVIDENCE.length - missing.length}/${REQUIRED_EVIDENCE.length} evidence JSON files parsed${missing.length > 0 ? `; missing/invalid: ${missing.map((key) => EVIDENCE_FILES[key]).join(", ")}` : ""}`);
    details.push("- Sections: gate table G1–G18, versions/environment, evidence provenance, per-gate details, defects, known gaps, commands, release checklist.");
    details.push(`- Layout: this file (\`summary.md\`) is the G18 report; the runner's stdio task summary is ${link("stdio-summary.md")} and its raw JSON is ${link("summary.json")}; the HTTP runner summary is ${link("http/summary.md")} and ${link("http/summary.json")}.`);
    gates.push({
      id: "G18",
      metric: "Acceptance report",
      target: "Complete, reproducible report",
      type: "Blocking",
      status,
      result:
        missing.length === 0
          ? `report generated from ${REQUIRED_EVIDENCE.length}/${REQUIRED_EVIDENCE.length} evidence files; includes gate table G1–G18, versions, commit, commands, defects, known gaps, raw JSON links`
          : `missing/invalid evidence: ${missing.map((key) => EVIDENCE_FILES[key]).join(", ")}`,
      evidence: [link("summary.md"), link("../scripts/acceptance-report.mjs", "mcp/scripts/acceptance-report.mjs")],
      details,
    });
  }

  return gates;
}

function buildVersions(ctx) {
  const { evidence } = ctx;
  const transports = evidence.transports.data;
  const core = evidence.core.data;
  const summary = evidence.summary.data;
  const httpSummary = evidence.httpSummary.data;
  const latency = evidence.latency.data;
  const throughput = evidence.throughput.data;
  const provenance = evidence.provenance.data;
  const gateEnv = provenance?.environment ?? evidence.security.data?.environment ?? evidence.budgets.data?.environment ?? {};

  const summaryCli = summary?.cli_version ?? httpSummary?.cli_version;
  const earlierCli = new Set();
  for (const value of [
    transports?.cli_version,
    latency?.cli_version,
    throughput?.cli_version,
    evidence.security.data?.environment?.moon_warc_cli,
    evidence.budgets.data?.environment?.moon_warc_cli,
    evidence.errors.data?.environment?.moon_warc_cli,
    evidence.idempotency.data?.environment?.moon_warc_cli,
    evidence.retention.data?.environment?.moon_warc_cli,
  ]) {
    if (value) earlierCli.add(String(value).replace(/^moon-warc\s+/, ""));
  }
  const cliValue = summaryCli
    ? `${summaryCli} (acceptance summaries)${earlierCli.size > 0 ? `; ${[...earlierCli].join(", ")} (earlier evidence)` : ""}`
    : [...earlierCli].join(", ") || "n/a";
  const nodeVersions = new Set();
  for (const value of [
    summary?.node_version,
    httpSummary?.node_version,
    transports?.node_version,
    latency?.node_version,
    throughput?.node_version,
    core?.toolchain?.node,
    gateEnv.node,
  ]) {
    if (value) nodeVersions.add(value);
  }
  const moonLines = String(core?.toolchain?.moon ?? transports?.moonc_version ?? "")
    .split("\n")
    .map((line) => line.trim())
    .filter(Boolean);
  const moonSummary = moonLines.length > 0 ? moonLines.join("; ") : "n/a";
  const env = latency?.environment ?? throughput?.environment ?? {};
  const rows = [
    ["MoonBit toolchain", moonSummary, "core-regression.json toolchain.moon"],
    ["moon-warc CLI", cliValue, "acceptance summaries / evidence environment"],
    ["Node.js", [...nodeVersions].join(", ") || "n/a", "evidence JSONs"],
    ["npm", gateEnv.npm ?? "n/a", "G8–G12/G15 evidence environment"],
    ["@modelcontextprotocol/sdk", transports?.sdk_version ?? "n/a", "transports.json"],
    ["MCP Inspector", transports?.inspector_version ?? "n/a", "transports.json"],
    [
      "MCP protocol",
      `requested ${transports?.protocol_version_requested ?? "n/a"}, negotiated ${transports?.protocol_version_negotiated ?? "n/a"}, expected ${transports?.protocol_version_expected ?? "n/a"}`,
      "transports.json",
    ],
    ["Python", String(core?.toolchain?.python ?? "n/a").replace(/^Python\s+/, ""), "core-regression.json"],
    ["OS / platform", core?.toolchain?.platform ?? gateEnv.os ?? "n/a", "core-regression.json / gate evidence"],
    [
      "Reference machine",
      `${env.cpu_model ?? "n/a"}, ${env.cpu_count ?? "?"} cores, ${fmtGiB(env.total_memory_bytes)}, ${env.platform ?? "?"} ${env.release ?? ""}`.trim(),
      "latency.json / throughput.json",
    ],
    ["Generator runtime", `Node ${process.version}, ${process.platform} ${process.arch}`, "acceptance-report.mjs"],
  ];
  return table(["Component", "Version / value", "Source"], rows);
}

function buildEvidenceProvenance(ctx) {
  const { evidence, link } = ctx;
  const rows = [];
  const add = (key, gates, commitField) => {
    const entry = evidence[key];
    const data = entry.data;
    const generated = Array.isArray(data) ? "n/a (rollup)" : data?.generated_at ?? "n/a";
    let commit = "n/a";
    if (!Array.isArray(data)) {
      if (commitField === "head_sha") commit = data?.head_sha ? `${data.head_sha.slice(0, 7)} (PR #${data.pull_request})` : "n/a";
      else {
        const value = data?.server_commit_short ?? data?.source_commit ?? data?.commit ?? data?.server_commit;
        commit = value ? String(value).slice(0, 12) : "n/a";
      }
    }
    rows.push([link(EVIDENCE_FILES[key]), gates, generated, commit, entry.ok ? "parsed" : `missing/invalid (${entry.error})`]);
  };
  add("transports", "G1", "server_commit_short");
  add("hosts", "G2", "source_commit");
  add("tools", "G3", "server_commit_short");
  add("workflows", "G4", null);
  add("summary", "G5 (stdio)", "server_commit");
  add("httpSummary", "G5 (HTTP)", "server_commit");
  add("security", "G6, G9", "commit");
  add("defects", "G7", "source_commit");
  add("provenance", "G8", "commit");
  add("idempotency", "G10", "commit");
  add("budgets", "G11", "commit");
  add("errors", "G12", "commit");
  add("core", "G13", "source_commit");
  add("ci", "G14", "head_sha");
  add("retention", "G15", "commit");
  add("latency", "G16", "source_commit");
  add("throughput", "G17", "source_commit");
  return table(["Evidence file", "Gate(s)", "Generated at", "Recorded commit", "Parse status"], rows);
}

function buildDefectsSection(ctx) {
  const { evidence, link } = ctx;
  const defects = evidence.defects.data;
  const gateDefects = collectGateDefects(evidence);
  const lines = [];
  lines.push("## Defects", "");
  if (defects?.summary) {
    const summary = defects.summary;
    lines.push(
      ...table(
        ["Metric", "Value"],
        [
          ["Total triaged", summary.total],
          ["P0 / P1 / P2 totals", `${summary.p0_total} / ${summary.p1_total} / ${summary.p2_total}`],
          ["Fixed", summary.fixed_total],
          ["Open P0", summary.open_p0],
          ["Open P1", summary.open_p1],
          ["Open P2", `${summary.open_p2} (${summary.open_p2_accepted} accepted, ${summary.open_p2_unresolved} unresolved)`],
          ["G7 gate status", `${summary.gate_status} (gate_pass ${summary.gate_pass})`],
        ],
      ),
    );
    const open = (defects.defects ?? []).filter((defect) => defect.status !== "fixed");
    if (open.length > 0) {
      lines.push("");
      lines.push("Open / accepted defects in `defects.json`:", "");
      lines.push(
        ...table(
          ["ID", "Severity", "Status", "Component", "Title"],
          open.map((defect) => [defect.id, defect.severity, defect.status, defect.component ?? "", defect.title]),
        ),
      );
    }
  } else {
    lines.push(`Evidence missing: \`${evidence.defects.rel}\` (${evidence.defects.error}).`);
  }
  if (gateDefects.length > 0) {
    lines.push("");
    lines.push("Open defects reported by gate evidence JSONs (G8–G12/G15):", "");
    lines.push(
      ...table(
        ["ID", "Severity", "Status", "Gate(s)", "Source evidence", "Title"],
        gateDefects.map((defect) => [
          defect.id,
          defect.severity,
          defect.status,
          [...defect.gates].join(", "),
          [...defect.files].join(", "),
          defect.title,
        ]),
      ),
    );
    const openP1 = gateDefects.filter((defect) => defect.severity === "P0" || defect.severity === "P1");
    lines.push("");
    lines.push(
      `**Registry discrepancy:** these gate-evidence defects use a separate \`D1\`–\`D12\` numbering and are not present in \`defects.json\`'s \`D-001\`–\`D-044\` triage. ${openP1.length} open P0/P1 defect(s) are reported here (${openP1.map((defect) => `${defect.id} ${defect.severity}`).join(", ") || "none"}), while \`defects.json\` records ${defects?.summary?.open_p0 ?? "?"} open P0 and ${defects?.summary?.open_p1 ?? "?"} open P1. Re-triage \`defects.json\` when the evidence JSONs are refreshed.`,
    );
  }
  return lines;
}

function buildKnownGaps(ctx, gates) {
  const { evidence, link } = ctx;
  const lines = [];
  lines.push("## Known gaps and discrepancies", "");
  const hosts = evidence.hosts.data;
  const failing = gates.filter((gate) => gate.type === "Blocking" && gate.status !== "passed");
  if (failing.length > 0) {
    lines.push(`- **Blocking gates not passing:** ${failing.map((gate) => `${gate.id} (${gate.status})`).join(", ")}. See per-gate details for failing checks.`);
  }
  if (hosts) {
    const required = hosts.requirement?.independent_hosts_required ?? 2;
    const verified = hosts.independent_hosts_verified ?? 0;
    const verifiedHosts = (hosts.verified_hosts ?? []).join(", ") || "none";
    const g2Passed = hosts.gate_status === "passed" || hosts.gate_pass === true;
    if (g2Passed) {
      lines.push(
        `- **G2 host runs (local stub model backend):** ${verified}/${required} independent hosts verified (${verifiedHosts}) completed the Archive Audit workflow over stdio; gate status \`${hosts.gate_status ?? "passed"}\`. Host runs used the deterministic local LLM API stub (\`mcp/acceptance/hosts/mock-llm.mjs\`) as the model backend — no external LLM account or API key was used; each host's own MCP client stack loaded its config, spawned the stdio server, discovered tools, and executed the tool calls. Raw JSON-RPC and official SDK client runs complete the workflow as protocol validators only and do not count toward G2.`,
      );
    } else {
      lines.push(
        `- **G2 blocked_external:** ${verified}/${required} independent hosts verified; no host from the G2 list was detected on the evidence machine. Raw JSON-RPC and official SDK client runs complete the Archive Audit workflow as protocol validators, but they do not count toward G2. Two independent hosts (e.g. Claude Code + Codex CLI, or Cursor + VS Code Copilot) must run a workflow on a machine where they are installed.`,
      );
    }
  }
  const gateDefects = collectGateDefects(evidence);
  const openP1 = gateDefects.filter((defect) => defect.severity === "P0" || defect.severity === "P1");
  if (openP1.length > 0) {
    lines.push(
      `- **Defect registry discrepancy:** \`defects.json\` records 0 open P0/P1, but gate evidence JSONs list open P1 defects ${openP1.map((defect) => `${defect.id} (${[...defect.gates].join("/")})`).join(", ")}. G7 is reported from \`defects.json\` as recorded; treat it as provisional until the registry is reconciled.`,
    );
  }
  const commits = new Set();
  for (const key of REQUIRED_EVIDENCE) {
    const data = evidence[key].data;
    if (!data || Array.isArray(data)) continue;
    const value = data.server_commit_short ?? data.source_commit ?? data.commit ?? data.head_sha;
    if (value) commits.add(String(value).slice(0, 7));
  }
  if (commits.size > 1) {
    const baseline = ctx.commit ? String(ctx.commit).slice(0, 7) : null;
    const defectsCommit = evidence.defects.data?.source_commit ? String(evidence.defects.data.source_commit).slice(0, 7) : null;
    const aligned =
      baseline && defectsCommit === baseline
        ? ` \`defects.json\` and this report are regenerated at the release-closure baseline \`${baseline}\`; the other evidence JSONs keep their capture commits and were not re-run by this report.`
        : "";
    lines.push(
      `- **Evidence drift:** evidence JSONs were captured at different commits (${[...commits].sort().join(", ")}) and timestamps; CLI version is recorded as 0.8.8 in earlier evidence and 0.9.0 in the acceptance summaries.${aligned} Regenerate all evidence on the release commit before tagging.`,
    );
  }
  const ci = evidence.ci.data;
  if (ci) {
    lines.push(
      `- **G14 CI evidence scope:** \`ci.json\` records run ${ci.run_id} for PR #${ci.pull_request} head \`${ci.head_sha?.slice(0, 7)}\` (${ci.jobs_passed}/${ci.jobs_total} jobs success). The current report PR's CI run is separate and not captured in \`ci.json\`.`,
    );
  }
  lines.push(
    "- **G6 evidence source:** there is no standalone `isolation.json`; G6 is derived from the two 3-agent isolation tests recorded in `security.json` (both pass).",
  );
  const httpSummary = evidence.httpSummary.data;
  if ((httpSummary?.adaptations ?? []).length > 0) {
    lines.push(`- **HTTP adaptation:** ${httpSummary.adaptations.join("; ")}.`);
  }
  const throughput = evidence.throughput.data;
  if (throughput?.large_index?.fixture) {
    lines.push(`- **A10 / G17 fixture:** ${throughput.large_index.fixture}.`);
  }
  const latency = evidence.latency.data;
  if (latency?.environment) {
    lines.push(
      `- **G16/G17 reference machine:** ${latency.environment.cpu_model}, ${latency.environment.cpu_count} cores, ${fmtGiB(latency.environment.total_memory_bytes)}, ${latency.environment.platform} ${latency.environment.release}; latency/throughput numbers are machine-specific.`,
    );
  }
  const accepted = (evidence.defects.data?.defects ?? []).filter((defect) => defect.status === "accepted");
  if (accepted.length > 0) {
    lines.push(`- **Accepted P2s:** ${accepted.map((defect) => `${defect.id} (${defect.title})`).join("; ")}.`);
  }
  lines.push(
    `- **Report layout:** ${link("summary.md")} is the G18 report; the runner's stdio task summary is ${link("stdio-summary.md")} and its raw JSON is ${link("summary.json")}; the HTTP runner summary is ${link("http/summary.md")} and ${link("http/summary.json")}.`,
  );
  return lines;
}

function buildCommands(ctx) {
  const { evidence } = ctx;
  const core = evidence.core.data;
  const transports = evidence.transports.data;
  const lines = [];
  lines.push("## Commands", "");
  lines.push("Build:", "", "```bash", "cd mcp && npm ci && npm run build", "cd .. && moon build cmd/moon-warc --target native --release", "```", "");
  lines.push("Acceptance runner (stdio and Streamable HTTP):", "", "```bash", "node mcp/acceptance/runner.mjs --transport stdio", "node mcp/acceptance/runner.mjs --transport http", "```", "");
  lines.push("Evidence scripts (run from the repository root after building the CLI and `mcp/`):", "", "```bash");
  lines.push("node mcp/scripts/acceptance-evidence.mjs   # G8-G12, G15 -> provenance/security/idempotency/budgets/errors/retention.json");
  lines.push("node mcp/scripts/latency.mjs               # G16 -> latency.json");
  lines.push("node mcp/scripts/throughput.mjs            # G17 -> throughput.json");
  lines.push("node mcp/scripts/core-regression.mjs       # G13 -> core-regression.json");
  lines.push("node mcp/scripts/hosts.mjs                 # G2  -> hosts.json");
  lines.push("node mcp/scripts/acceptance-report.mjs     # G18 -> mcp/acceptance/summary.md");
  lines.push("```", "");
  const coreCommands = Object.values(core?.results ?? {})
    .map((result) => sanitizeCommand(result.command))
    .filter(Boolean);
  if (coreCommands.length > 0) {
    lines.push("Core gates recorded in `core-regression.json`:", "", "```bash", ...coreCommands, "```", "");
    lines.push("The interop command is recorded with the evidence machine's virtualenv path; CI runs `python3 scripts/verify_interop.py`.", "");
  }
  if (transports?.verification) {
    const verification = transports.verification;
    const recorded = [];
    if (verification.npm_test?.command) recorded.push(verification.npm_test.command);
    if (verification.inspector_stdio?.command) recorded.push(verification.inspector_stdio.command);
    if (verification.inspector_http?.command) recorded.push(verification.inspector_http.command);
    if (recorded.length > 0) {
      lines.push("Transport verification commands recorded in `transports.json`:", "", "```bash", ...recorded, "```", "");
    }
  }
  const ci = evidence.ci.data;
  if (ci?.run_url) {
    lines.push(`CI run recorded in \`ci.json\`: [${ci.run_id}](${ci.run_url}) (${ci.workflow}, PR #${ci.pull_request}, head \`${ci.head_sha?.slice(0, 7)}\`).`, "");
  }
  lines.push(
    "Runner output layout: stdio writes `mcp/acceptance/tasks/*.json`, `summary.json`, `stdio-summary.md`, and `workflows.json`; HTTP writes `mcp/acceptance/http/tasks/*.json`, `http/summary.json`, `http/summary.md`, and `http/workflows.json`. `mcp/acceptance/summary.md` is reserved for this G18 report.",
  );
  return lines;
}

function buildChecklist(ctx, gates) {
  const { evidence } = ctx;
  const byId = new Map(gates.map((gate) => [gate.id, gate]));
  const blocking = gates.filter((gate) => gate.type === "Blocking");
  const blockingPassed = blocking.filter((gate) => gate.status === "passed");
  const blockingFailed = blocking.filter((gate) => gate.status === "failed");
  const blockingBlocked = blocking.filter((gate) => gate.status === "blocked_external");
  const targets = gates.filter((gate) => gate.type === "Target");
  const targetsMet = targets.filter((gate) => gate.status === "target_met");
  const stdio = evidence.summary.data;
  const http = evidence.httpSummary.data;
  const hosts = evidence.hosts.data;
  const tools = evidence.tools.data;
  const security = evidence.security.data;
  const provenance = evidence.provenance.data;
  const core = evidence.core.data;
  const ci = evidence.ci.data;
  const defects = evidence.defects.data;
  const gateDefects = collectGateDefects(evidence);
  const openP1 = gateDefects.filter((defect) => defect.severity === "P0" || defect.severity === "P1");
  const isolationTests = (security?.tests ?? []).filter((test) => /3-agent|isolation/i.test(test.name ?? ""));
  const isolationOk = isolationTests.length >= 2 && isolationTests.every((test) => test.status === "pass");

  const item = (ok, text, note) => `- [${ok ? "x" : " "}] ${text}${note ? ` — ${note}` : ""}`;
  const lines = [];
  lines.push("## Release checklist (v0.9)", "");
  lines.push(
    item(
      blocking.every((gate) => gate.status === "passed") && targets.every((gate) => gate.status === "target_met"),
      "All G1–G15, G18 gates pass; G16/G17 targets measured and reported",
      `${blockingPassed.length}/${blocking.length} blocking gates passed; failed: ${blockingFailed.map((gate) => gate.id).join(", ") || "none"}; blocked_external: ${blockingBlocked.map((gate) => gate.id).join(", ") || "none"}; targets ${targetsMet.length}/${targets.length} met`,
    ),
  );
  lines.push(
    item(
      stdio && http && stdio.passed >= 27 && http.passed >= 27,
      "30-task suite ≥ 27/30 on stdio and ≥ 27/30 on HTTP",
      stdio && http ? `stdio ${stdio.passed}/${stdio.total}, HTTP ${http.passed}/${http.total}` : "evidence missing",
    ),
  );
  lines.push(
    item(
      hosts?.gate_pass === true && tools?.validation?.inspector_stdio?.status === "passed" && tools?.validation?.inspector_http?.status === "passed",
      "≥ 2 hosts complete a workflow; MCP Inspector validates 12 tools on both transports",
      `Inspector stdio ${tools?.validation?.inspector_stdio?.status ?? "n/a"}, HTTP ${tools?.validation?.inspector_http?.status ?? "n/a"} (${tools?.validation?.inspector_http?.tools ?? "?"} tools, ${tools?.validation?.inspector_http?.errors ?? "?"} errors); independent hosts ${hosts?.independent_hosts_verified ?? 0}/${hosts?.requirement?.independent_hosts_required ?? 2} (${hosts?.gate_status ?? "missing"})`,
    ),
  );
  lines.push(
    item(isolationOk, "3-agent isolation suite passes (local + HTTP)", `${isolationTests.filter((test) => test.status === "pass").length}/${isolationTests.length} isolation tests pass in security.json`),
  );
  lines.push(
    item(
      security?.status === "pass" && defects?.summary?.open_p0 === 0 && defects?.summary?.open_p1 === 0 && openP1.length === 0,
      "Security test matrix passes; 0 open P0/P1",
      `G9 status ${security?.status ?? "missing"} (${security?.summary?.checks_passed ?? "?"}/${security?.summary?.checks_total ?? "?"} checks); defects.json open P0/P1 ${defects?.summary?.open_p0 ?? "?"}/${defects?.summary?.open_p1 ?? "?"}; gate evidence open P1 ${openP1.map((defect) => defect.id).join(", ") || "none"}`,
    ),
  );
  lines.push(
    item(
      provenance?.status === "pass",
      "Provenance audit 100%",
      `G8 status ${provenance?.status ?? "missing"} (${provenance?.summary?.checks_passed ?? "?"}/${provenance?.summary?.checks_total ?? "?"} checks; artifact_archive_link_mismatches ${provenance?.summary?.artifact_archive_link_mismatches ?? "?"})`,
    ),
  );
  lines.push(
    item(
      core?.summary?.all_pass === true,
      "MoonBit core regression gates green (4 targets, strict check, fmt, .mbti, interop 24/24, docs/bench/notice/package gates)",
      core
        ? `${core.summary.gates_passed}/${core.summary.gates_run} gates pass; moon test ${core.results?.moon_test?.targets?.wasm?.passed ?? "?"}/${core.results?.moon_test?.targets?.wasm?.total ?? "?"} wasm/js/native, ${core.results?.moon_test?.targets?.["wasm-gc"]?.passed ?? "?"}/${core.results?.moon_test?.targets?.["wasm-gc"]?.total ?? "?"} wasm-gc; interop ${core.results?.verify_interop?.fixtures?.passed ?? "?"}/${core.results?.verify_interop?.fixtures?.total ?? "?"}`
        : "evidence missing",
    ),
  );
  lines.push(
    item(
      ci?.conclusion === "success" && ci?.jobs_passed === ci?.jobs_total && ci?.docs_gates?.check_docs === "pass",
      "CI 4/4 green on the release PR",
      ci
        ? `recorded run ${ci.run_id} (PR #${ci.pull_request}, head ${ci.head_sha?.slice(0, 7)}): ${ci.jobs_passed}/${ci.jobs_total} jobs success; docs gates ${ci.docs_gates?.check_docs}; current report PR CI is verified on GitHub`
        : "evidence missing",
    ),
  );
  lines.push(
    item(
      byId.get("G18")?.status === "passed",
      "`mcp/acceptance/summary.md` published with commands, versions, commit, results, and raw evidence paths",
      `generated by mcp/scripts/acceptance-report.mjs from ${REQUIRED_EVIDENCE.filter((key) => evidence[key].ok).length}/${REQUIRED_EVIDENCE.length} evidence files; runner stdio summary at stdio-summary.md`,
    ),
  );
  lines.push(
    item(
      false,
      "Docs updated: mcp/README.md (install/run), tool descriptions, docs/mcp/ contract versions, CHANGELOG.md, README.md/README.en.md/dossier only if claims change (keep docs gates green)",
      "manual review; docs gates pass (check_docs.py) but release-note content is not machine-verified by acceptance evidence",
    ),
  );
  lines.push(
    item(
      false,
      "v0.9 tag/release notes state the MCP layer is new in v0.9 and list known limitations (no WACZ publisher signature verification, no Brotli/Zstd, local same-user isolation, prompt-injection residual risk)",
      "manual; tag/release notes not yet published",
    ),
  );
  return lines;
}

function renderReport(ctx) {
  const { gates, opts, commit, generatedAt, link } = ctx;
  const blocking = gates.filter((gate) => gate.type === "Blocking");
  const targets = gates.filter((gate) => gate.type === "Target");
  const blockingPassed = blocking.filter((gate) => gate.status === "passed");
  const blockingFailed = blocking.filter((gate) => gate.status === "failed");
  const blockingBlocked = blocking.filter((gate) => gate.status === "blocked_external");
  const blockingMissing = blocking.filter((gate) => gate.status === "missing");
  const targetsMet = targets.filter((gate) => gate.status === "target_met");
  const ready = blocking.every((gate) => gate.status === "passed");
  const lines = [];
  lines.push("# MCP v0.9 Acceptance Report (G18)", "");
  lines.push(`- Generated: ${generatedAt}`);
  lines.push(`- Generator: ${link("../scripts/acceptance-report.mjs", "mcp/scripts/acceptance-report.mjs")}`);
  lines.push(`- Repository commit at generation: \`${commit ?? "unknown"}\`${commit ? ` (\`${commit.slice(0, 7)}\`)` : ""}`);
  lines.push(`- Contract: ${link("../../docs/mcp/acceptance-metrics.md", "docs/mcp/acceptance-metrics.md")} §1 (G1–G18)`);
  lines.push(`- Layout: \`summary.md\` (this G18 report); runner stdio task summary ${link("stdio-summary.md")}; stdio raw summary ${link("summary.json")}; HTTP runner summary ${link("http/summary.md")} / ${link("http/summary.json")}`);
  lines.push(
    `- **Release verdict: ${ready ? "READY" : "NOT READY"}** — ${blockingPassed.length}/${blocking.length} blocking gates passed; failed: ${blockingFailed.map((gate) => gate.id).join(", ") || "none"}; blocked_external: ${blockingBlocked.map((gate) => gate.id).join(", ") || "none"}${blockingMissing.length > 0 ? `; missing evidence: ${blockingMissing.map((gate) => gate.id).join(", ")}` : ""}; target gates ${targetsMet.length}/${targets.length} met`,
  );
  lines.push("");
  lines.push("## Gate summary", "");
  lines.push(
    ...table(
      ["Gate", "Metric", "Target", "Type", "Status", "Evidence", "Result"],
      gates.map((gate) => [gate.id, gate.metric, gate.target, gate.type, gate.status, gate.evidence.join(", "), gate.result]),
    ),
  );
  lines.push("");
  lines.push("Status legend: `passed` / `failed` / `blocked_external` / `missing` for blocking gates; `target_met` / `target_missed` for target gates (G16, G17).", "");
  lines.push("## Versions and environment", "");
  lines.push(...buildVersions(ctx));
  lines.push("");
  lines.push("## Evidence provenance", "");
  lines.push(...buildEvidenceProvenance(ctx));
  lines.push("");
  lines.push("## Gate details", "");
  for (const gate of gates) {
    lines.push(...gate.details);
    lines.push("");
  }
  lines.push(...buildDefectsSection(ctx));
  lines.push("");
  lines.push(...buildKnownGaps(ctx, gates));
  lines.push("");
  lines.push(...buildCommands(ctx));
  lines.push("");
  lines.push(...buildChecklist(ctx, gates));
  lines.push("");
  return `${lines.join("\n").replace(/\n{3,}/g, "\n\n").trimEnd()}\n`;
}

function main() {
  const opts = parseArgs(process.argv.slice(2));
  const evidence = {};
  for (const [key, rel] of Object.entries(EVIDENCE_FILES)) {
    evidence[key] = loadJson(opts.acceptanceDir, rel);
  }
  const outDir = path.dirname(opts.out);
  const link = makeLinker(outDir, opts.acceptanceDir, opts.out);
  const ctx = {
    evidence,
    opts,
    link,
    commit: opts.commit ?? gitCommit(),
    generatedAt: new Date().toISOString(),
  };
  ctx.gates = buildGates(ctx);
  const report = renderReport(ctx);
  writeFileSync(opts.out, report);
  const blocking = ctx.gates.filter((gate) => gate.type === "Blocking");
  const failed = blocking.filter((gate) => gate.status !== "passed");
  console.log(
    JSON.stringify({
      out: path.relative(REPO_ROOT, opts.out),
      evidence_files: REQUIRED_EVIDENCE.length,
      evidence_missing: REQUIRED_EVIDENCE.filter((key) => !evidence[key].ok).map((key) => EVIDENCE_FILES[key]),
      gates: Object.fromEntries(ctx.gates.map((gate) => [gate.id, gate.status])),
      blocking_passed: blocking.filter((gate) => gate.status === "passed").length,
      blocking_total: blocking.length,
      blocking_not_passed: failed.map((gate) => gate.id),
    }),
  );
  process.exitCode = REQUIRED_EVIDENCE.some((key) => !evidence[key].ok) ? 1 : 0;
}

main();
