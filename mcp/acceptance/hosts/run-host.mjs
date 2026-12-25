#!/usr/bin/env node
// Run one independent MCP host headless against the moon-warc stdio server and write a
// transcript under mcp/acceptance/hosts/. The host's own MCP client stack (config loading,
// server spawn, initialize, tools/list, tools/call, result handling) performs the Archive
// Audit workflow; the LLM backend is the deterministic local stub in mock-llm.mjs, so no
// external account or API key is required.
import { spawn, spawnSync } from "node:child_process";
import { existsSync, mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import os from "node:os";
import path from "node:path";
import { fileURLToPath } from "node:url";

const HERE = path.dirname(fileURLToPath(import.meta.url));
const REPO_ROOT = path.resolve(HERE, "..", "..", "..");
const PROMPT =
  "Use the moon-warc MCP server to complete an Archive Audit workflow: register, inspect, and strictly validate docs/sample-timemachine.wacz and docs/sample-cli.warc. Report the results.";
const WORKFLOW = "Archive Audit (register_archive -> inspect_archive -> validate_archive)";
const EXPECTED_SEQUENCE = [
  "register_archive",
  "inspect_archive",
  "validate_archive",
  "register_archive",
  "inspect_archive",
  "validate_archive",
];
const EXPECTED_TOOLS = [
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

const HOSTS = {
  "claude-code": {
    name: "Claude Code",
    binary: "claude",
    api: "anthropic-messages",
    timeoutMs: 120000,
    notes: [
      "Claude Code ran with --bare (ANTHROPIC_API_KEY only, no OAuth/keychain) and --strict-mcp-config.",
      "MCP tools were exposed as mcp__moon-warc__<tool>; the host spawned the stdio server and reported mcp_servers status connected.",
    ],
  },
  "codex-cli": {
    name: "Codex CLI",
    binary: "codex",
    api: "openai-responses",
    timeoutMs: 120000,
    notes: [
      "Codex CLI used a custom model_provider (wire_api = responses) pointing at the local stub and [mcp_servers.moon-warc] in an isolated CODEX_HOME.",
      "Codex 0.180 exposes MCP tools as namespace mcp__moon_warc with nested function tools; tool calls were dispatched as mcp_tool_call items.",
    ],
  },
  continue: {
    name: "Continue",
    binary: "cn",
    api: "openai-chat",
    timeoutMs: 120000,
    notes: [
      "Continue CLI (cn) used an openai provider with apiBase pointing at the local stub and mcpServers in an isolated config.yaml.",
      "Continue exposed the 12 MCP tools with flat names (register_archive, ...) and returned the final response as JSON.",
    ],
  },
  cline: {
    name: "Cline",
    binary: "cline",
    api: "openai-responses",
    timeoutMs: 45000,
    notes: [
      "Cline CLI used provider openai-native with baseUrl pointing at the local stub and cline_mcp_settings.json in an isolated --data-dir.",
    ],
  },
};

function parseArgs(argv) {
  const opts = { host: null, out: null, timeout: null, bin: null, repo: REPO_ROOT, keepWork: false };
  for (let i = 0; i < argv.length; i += 1) {
    const arg = argv[i];
    const next = () => {
      i += 1;
      if (i >= argv.length) throw new Error(`missing value for ${arg}`);
      return argv[i];
    };
    if (arg === "--host") opts.host = next();
    else if (arg === "--out") opts.out = path.resolve(next());
    else if (arg === "--timeout") opts.timeout = Number(next());
    else if (arg === "--bin") opts.bin = path.resolve(next());
    else if (arg === "--repo") opts.repo = path.resolve(next());
    else if (arg === "--keep-work") opts.keepWork = true;
    else if (arg === "--help" || arg === "-h") {
      console.log("Usage: node mcp/acceptance/hosts/run-host.mjs --host <claude-code|codex-cli|continue|cline> [--out FILE] [--timeout MS] [--bin PATH] [--repo DIR] [--keep-work]");
      process.exit(0);
    } else throw new Error(`unknown argument: ${arg}`);
  }
  if (!opts.host || !HOSTS[opts.host]) {
    throw new Error(`--host must be one of: ${Object.keys(HOSTS).join(", ")}`);
  }
  if (!opts.out) opts.out = path.join(REPO_ROOT, "mcp", "acceptance", "hosts", `${opts.host}.json`);
  return opts;
}

function findOnPath(binary) {
  for (const dir of (process.env.PATH ?? "").split(path.delimiter)) {
    if (!dir) continue;
    const candidate = path.join(dir, binary);
    if (existsSync(candidate)) return candidate;
  }
  return null;
}

function resolveCliBinary(repo) {
  const candidates = [
    ["_build", "native", "release", "build", "cmd", "moon-warc", "moon-warc.exe"],
    ["_build", "native", "release", "build", "cmd", "moon-warc", "moon-warc"],
    ["_build", "native", "debug", "build", "cmd", "moon-warc", "moon-warc.exe"],
    ["_build", "native", "debug", "build", "cmd", "moon-warc", "moon-warc"],
  ];
  for (const parts of candidates) {
    const candidate = path.join(repo, ...parts);
    if (existsSync(candidate)) return candidate;
  }
  return null;
}

function detectVersion(binary) {
  const result = spawnSync(binary, ["--version"], {
    encoding: "utf8",
    timeout: 15000,
    env: { ...process.env, TERM: "dumb", NO_COLOR: "1" },
  });
  const text = `${result.stdout ?? ""}\n${result.stderr ?? ""}`.trim();
  const match = text.match(/\d+\.\d+\.\d+/);
  return { version: match ? match[0] : text.split("\n")[0] || "unknown", raw: text.split("\n")[0] || "" };
}

function gitCommit(repo) {
  const result = spawnSync("git", ["-C", repo, "rev-parse", "--short", "HEAD"], { encoding: "utf8" });
  return result.status === 0 ? (result.stdout ?? "").trim() || null : null;
}

function readJsonl(file) {
  if (!existsSync(file)) return [];
  return readFileSync(file, "utf8")
    .split("\n")
    .filter((line) => line.trim().length > 0)
    .map((line) => {
      try {
        return JSON.parse(line);
      } catch {
        return null;
      }
    })
    .filter(Boolean);
}

function extractText(value) {
  if (typeof value === "string") return value;
  if (Array.isArray(value)) {
    return value.map((part) => (typeof part === "string" ? part : part?.text ?? part?.content ?? "")).join("\n");
  }
  if (value && typeof value === "object") return JSON.stringify(value);
  return "";
}

function parseEnvelope(text) {
  if (typeof text !== "string") return null;
  let value = null;
  try {
    value = JSON.parse(text);
  } catch {
    const start = text.indexOf("{");
    const end = text.lastIndexOf("}");
    if (start >= 0 && end > start) {
      try {
        value = JSON.parse(text.slice(start, end + 1));
      } catch {
        return null;
      }
    } else {
      return null;
    }
  }
  if (Array.isArray(value)) {
    const inner = extractText(value);
    return inner && inner !== text ? parseEnvelope(inner) : null;
  }
  return value && typeof value === "object" ? value : null;
}

function buildCall(tool, args, isError, envelope) {
  const result = envelope?.result ?? null;
  const call = {
    tool,
    arguments: args ?? {},
    isError: isError === true || envelope?.ok === false,
    ok: envelope?.ok === true,
    status: envelope?.status ?? null,
  };
  if (tool === "register_archive") {
    call.archive_id = result?.archive_id ?? null;
    call.result_summary = {
      format: result?.format ?? null,
      sha256: result?.sha256 ?? null,
      size_bytes: result?.size_bytes ?? null,
    };
  } else if (tool === "inspect_archive") {
    call.archive_id = result?.archive_id ?? null;
    call.result_summary = { format: result?.format ?? null, records: result?.records ?? null };
  } else if (tool === "validate_archive") {
    call.archive_id = result?.archive_id ?? null;
    call.result_summary = {
      mode: result?.mode ?? null,
      valid: result?.valid ?? null,
      record_count: result?.record_count ?? null,
      error_count: result?.error_count ?? null,
      warning_count: result?.warning_count ?? null,
    };
  }
  if (envelope?.provenance) {
    call.provenance = {
      schema: envelope.provenance.schema ?? null,
      tool: envelope.provenance.tool ?? null,
      tool_version: envelope.provenance.tool_version ?? null,
      moon_warc_version: envelope.provenance.moon_warc_version ?? null,
      request_id: envelope.provenance.request_id ?? null,
      content_trust: envelope.provenance.content_trust ?? null,
    };
  }
  return call;
}

function validateWorkflow(calls) {
  if (!Array.isArray(calls) || calls.length !== EXPECTED_SEQUENCE.length) return false;
  for (let i = 0; i < EXPECTED_SEQUENCE.length; i += 1) {
    const call = calls[i];
    if (call.tool !== EXPECTED_SEQUENCE[i]) return false;
    if (call.isError !== false || call.ok !== true) return false;
    const tripleStart = i - (i % 3);
    if (!call.archive_id) return false;
    if (i % 3 !== 0 && call.archive_id !== calls[tripleStart].archive_id) return false;
    if (i % 3 === 1 && typeof call.result_summary?.records !== "number") return false;
    if (i % 3 === 2 && (call.result_summary?.valid !== true || call.result_summary?.error_count !== 0)) return false;
  }
  return true;
}

function parseClaude(stdout) {
  const events = stdout
    .split("\n")
    .filter((line) => line.trim().length > 0)
    .map((line) => JSON.parse(line));
  let init = null;
  let resultEvent = null;
  const toolUses = [];
  const toolResults = new Map();
  const hostEvents = [];
  for (const event of events) {
    if (event.type === "system" && event.subtype === "init") {
      init = event;
      hostEvents.push({
        type: "system.init",
        mcp_servers: event.mcp_servers ?? [],
        mcp_tools: (event.tools ?? []).filter((name) => name.startsWith("mcp__moon-warc__")).length,
        claude_code_version: event.claude_code_version ?? null,
        model: event.model ?? null,
        api_key_source: event.apiKeySource ?? null,
      });
    } else if (event.type === "assistant") {
      for (const block of event.message?.content ?? []) {
        if (block.type === "tool_use") {
          toolUses.push(block);
          hostEvents.push({ type: "assistant.tool_use", id: block.id, name: block.name });
        } else if (block.type === "text" && block.text) {
          hostEvents.push({ type: "assistant.text", text: block.text });
        }
      }
    } else if (event.type === "user") {
      for (const block of event.message?.content ?? []) {
        if (block.type === "tool_result") {
          toolResults.set(block.tool_use_id, block);
          hostEvents.push({ type: "user.tool_result", tool_use_id: block.tool_use_id, is_error: block.is_error === true });
        }
      }
    } else if (event.type === "result") {
      resultEvent = event;
      hostEvents.push({
        type: "result",
        subtype: event.subtype ?? null,
        is_error: event.is_error === true,
        num_turns: event.num_turns ?? null,
        duration_ms: event.duration_ms ?? null,
      });
    }
  }
  const calls = toolUses.map((use) => {
    const result = toolResults.get(use.id);
    const envelope = parseEnvelope(extractText(result?.content));
    const tool = use.name.startsWith("mcp__moon-warc__") ? use.name.slice("mcp__moon-warc__".length) : use.name;
    return buildCall(tool, use.input, result?.is_error === true, envelope);
  });
  const tools = (init?.tools ?? [])
    .filter((name) => name.startsWith("mcp__moon-warc__"))
    .map((name) => name.slice("mcp__moon-warc__".length));
  const finalMessage = resultEvent?.result ?? null;
  return { calls, tools, finalMessage, hostEvents, warnings: [], init, resultEvent };
}

function parseCodex(stdout, mockRequests) {
  const events = stdout
    .split("\n")
    .filter((line) => line.trim().length > 0)
    .map((line) => JSON.parse(line));
  const calls = [];
  const warnings = [];
  const hostEvents = [];
  let finalMessage = null;
  let threadId = null;
  let usage = null;
  for (const event of events) {
    if (event.type === "thread.started") {
      threadId = event.thread_id ?? null;
      hostEvents.push({ type: "thread.started", thread_id: threadId });
    } else if (event.type === "turn.started") {
      hostEvents.push({ type: "turn.started" });
    } else if (event.type === "turn.completed") {
      usage = event.usage ?? null;
      hostEvents.push({ type: "turn.completed", usage });
    } else if (event.type === "item.completed") {
      const item = event.item;
      if (!item) continue;
      if (item.type === "mcp_tool_call") {
        const envelope = item.result?.structured_content ?? parseEnvelope(extractText(item.result?.content));
        calls.push(buildCall(item.tool, item.arguments, item.error != null || item.status !== "completed", envelope));
        hostEvents.push({
          type: "mcp_tool_call",
          server: item.server ?? null,
          tool: item.tool ?? null,
          status: item.status ?? null,
          error: item.error ?? null,
        });
      } else if (item.type === "agent_message") {
        finalMessage = item.text ?? null;
        hostEvents.push({ type: "agent_message", text: finalMessage });
      } else if (item.type === "error") {
        warnings.push({ severity: item.severity ?? null, message: item.message ?? "" });
        hostEvents.push({ type: "error", severity: item.severity ?? null, message: item.message ?? "" });
      }
    }
  }
  const rawTools = mockRequests[0]?.tools ?? [];
  const tools = rawTools.filter((name) => name.startsWith("mcp__moon_warc.")).map((name) => name.slice("mcp__moon_warc.".length));
  return { calls, tools, finalMessage, hostEvents, warnings, threadId, usage };
}

function parseFromMockLog(stdout, mockRequests) {
  let parsed = null;
  try {
    parsed = JSON.parse(stdout.trim());
  } catch {
    parsed = null;
  }
  const last = mockRequests[mockRequests.length - 1] ?? null;
  const toolCalls = last?.toolCalls ?? [];
  const toolResults = last?.toolResults ?? [];
  const calls = toolCalls.map((call, index) => buildCall(call.name, call.input, false, parseEnvelope(toolResults[index] ?? "")));
  const rawTools = mockRequests[0]?.tools ?? [];
  const tools = rawTools.filter((name) => EXPECTED_TOOLS.includes(name));
  const hostEvents = mockRequests.map((request) => ({
    type: "model.request",
    step: request.step,
    plan: request.plan?.kind === "tool" ? request.plan.name : "text",
  }));
  hostEvents.push({ type: "final_response", status: parsed?.status ?? null });
  return { calls, tools, finalMessage: parsed?.response ?? null, hostEvents, status: parsed?.status ?? null };
}

function parseCline(stdout, mockRequests) {
  const events = [];
  for (const line of stdout.split("\n").filter((entry) => entry.trim().length > 0)) {
    try {
      events.push(JSON.parse(line));
    } catch {
      // ignore non-JSON lines
    }
  }
  let errorMessage = null;
  let finalMessage = null;
  let finishReason = null;
  const hostEvents = [];
  for (const event of events) {
    if (event.type === "agent_event") {
      const inner = event.event ?? {};
      if (inner.type === "error") {
        errorMessage = inner.error?.message ?? inner.message ?? "unknown error";
        hostEvents.push({ type: "agent_event.error", message: errorMessage });
      } else if (inner.type === "content_end" && inner.contentType === "text") {
        finalMessage = inner.text ?? finalMessage;
        hostEvents.push({ type: "agent_event.content_end", text: inner.text ?? null });
      } else if (inner.type === "iteration_start") {
        hostEvents.push({ type: "agent_event.iteration_start", iteration: inner.iteration ?? null });
      }
    } else if (event.type === "run_result") {
      finishReason = event.finishReason ?? null;
      if (event.text && finishReason !== "error") finalMessage = event.text;
      hostEvents.push({ type: "run_result", finishReason, text: event.text ?? null });
    }
  }
  const last = mockRequests[mockRequests.length - 1] ?? null;
  const toolCalls = last?.toolCalls ?? [];
  const toolResults = last?.toolResults ?? [];
  const calls = toolCalls.map((call, index) => buildCall(call.name, call.input, false, parseEnvelope(toolResults[index] ?? "")));
  const rawTools = mockRequests[0]?.tools ?? [];
  const tools = rawTools.filter((name) => EXPECTED_TOOLS.includes(name));
  return { calls, tools, finalMessage, errorMessage, finishReason, hostEvents };
}

function runProcess(binary, args, { cwd, env, timeoutMs }) {
  return new Promise((resolve) => {
    const started = Date.now();
    const child = spawn(binary, args, {
      cwd,
      env,
      stdio: ["ignore", "pipe", "pipe"],
      detached: process.platform !== "win32",
    });
    let stdout = "";
    let stderr = "";
    let timedOut = false;
    child.stdout.on("data", (chunk) => {
      stdout += chunk.toString();
    });
    child.stderr.on("data", (chunk) => {
      stderr += chunk.toString();
    });
    const timer = setTimeout(() => {
      timedOut = true;
      try {
        if (process.platform !== "win32") process.kill(-child.pid, "SIGKILL");
        else child.kill("SIGKILL");
      } catch {
        // already exited
      }
    }, timeoutMs);
    child.on("error", (err) => {
      clearTimeout(timer);
      resolve({ stdout, stderr: `${stderr}\n${err}`, exitCode: null, timedOut, durationMs: Date.now() - started });
    });
    child.on("close", (code) => {
      clearTimeout(timer);
      resolve({ stdout, stderr, exitCode: code, timedOut, durationMs: Date.now() - started });
    });
  });
}

function startMock({ logFile, repo }) {
  const mock = spawn(
    process.execPath,
    [
      path.join(HERE, "mock-llm.mjs"),
      "--port",
      "0",
      "--log",
      logFile,
      "--wacz",
      path.join(repo, "docs", "sample-timemachine.wacz"),
      "--warc",
      path.join(repo, "docs", "sample-cli.warc"),
    ],
    { stdio: ["ignore", "pipe", "pipe"] },
  );
  return new Promise((resolve, reject) => {
    let buffer = "";
    const timer = setTimeout(() => reject(new Error("mock-llm did not start in time")), 10000);
    mock.stdout.on("data", (chunk) => {
      buffer += chunk.toString();
      const match = buffer.match(/LISTENING (\d+)/);
      if (match) {
        clearTimeout(timer);
        resolve({ mock, port: Number(match[1]) });
      }
    });
    mock.on("exit", (code) => {
      clearTimeout(timer);
      reject(new Error(`mock-llm exited early with code ${code}`));
    });
  });
}

async function runHost(hostId, opts) {
  const spec = HOSTS[hostId];
  const repo = opts.repo;
  const binary = findOnPath(spec.binary);
  if (!binary) {
    throw new Error(`host binary not found on PATH: ${spec.binary}. Install it first (e.g. npm i -g ...).`);
  }
  const serverEntry = path.join(repo, "mcp", "dist", "index.js");
  if (!existsSync(serverEntry)) {
    throw new Error(`MCP server build not found: ${serverEntry}. Run (cd mcp && npm ci && npm run build).`);
  }
  const cliBin = opts.bin ?? resolveCliBinary(repo);
  if (!cliBin) {
    throw new Error("moon-warc CLI binary not found. Build it first: moon build cmd/moon-warc --target native --release");
  }
  const { version, raw: versionRaw } = detectVersion(binary);
  const workDir = mkdtempSync(path.join(os.tmpdir(), `moon-warc-host-${hostId}-`));
  const home = path.join(workDir, "home");
  const moonWarcHome = path.join(workDir, "moon-warc-home");
  mkdirSync(home, { recursive: true });
  mkdirSync(moonWarcHome, { recursive: true });
  const logFile = path.join(workDir, "mock-requests.jsonl");
  const baseEnv = {
    PATH: process.env.PATH ?? "",
    HOME: home,
    TERM: "dumb",
    NO_COLOR: "1",
  };
  const serverEnv = { MOON_WARC_BIN: cliBin, MOON_WARC_HOME: moonWarcHome };
  const mcpServer = { command: process.execPath, args: [serverEntry], env: serverEnv };

  const { mock, port } = await startMock({ logFile, repo });
  let run;
  let command;
  let parse;
  try {
    if (hostId === "claude-code") {
      const mcpConfigPath = path.join(workDir, "mcp.json");
      writeFileSync(mcpConfigPath, JSON.stringify({ mcpServers: { "moon-warc": mcpServer } }, null, 2));
      const args = [
        "-p",
        PROMPT,
        "--bare",
        "--mcp-config",
        mcpConfigPath,
        "--strict-mcp-config",
        "--allowedTools",
        "mcp__moon-warc__register_archive,mcp__moon-warc__inspect_archive,mcp__moon-warc__validate_archive",
        "--output-format",
        "stream-json",
        "--verbose",
        "--model",
        "claude-sonnet-4-5",
        "--no-session-persistence",
      ];
      const env = {
        ...baseEnv,
        ANTHROPIC_BASE_URL: `http://127.0.0.1:${port}`,
        ANTHROPIC_API_KEY: "sk-ant-local-stub",
        CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC: "1",
        DISABLE_TELEMETRY: "1",
        DISABLE_AUTOUPDATER: "1",
        DISABLE_ERROR_REPORTING: "1",
        DISABLE_BUG_COMMAND: "1",
        CLAUDE_CODE_SIMPLE: "1",
      };
      command = `claude ${args.map((arg) => (arg === PROMPT ? "<prompt>" : arg)).join(" ")}`;
      run = await runProcess(binary, args, { cwd: repo, env, timeoutMs: opts.timeout ?? spec.timeoutMs });
      parse = () => parseClaude(run.stdout);
    } else if (hostId === "codex-cli") {
      const codexHome = path.join(workDir, "codex-home");
      mkdirSync(codexHome, { recursive: true });
      const configToml = `model = "stub-model"
model_provider = "localstub"
approval_policy = "never"
sandbox_mode = "danger-full-access"
model_context_window = 128000

[model_providers.localstub]
name = "localstub"
base_url = "http://127.0.0.1:${port}/v1"
env_key = "STUB_API_KEY"
wire_api = "responses"

[mcp_servers.moon-warc]
command = ${JSON.stringify(process.execPath)}
args = [${JSON.stringify(serverEntry)}]
env = { MOON_WARC_BIN = ${JSON.stringify(cliBin)}, MOON_WARC_HOME = ${JSON.stringify(moonWarcHome)} }
startup_timeout_sec = 20
tool_timeout_sec = 60
`;
      writeFileSync(path.join(codexHome, "config.toml"), configToml);
      const args = [
        "exec",
        "--skip-git-repo-check",
        "--ephemeral",
        "--json",
        "--dangerously-bypass-approvals-and-sandbox",
        "-C",
        repo,
        PROMPT,
      ];
      const env = { ...baseEnv, CODEX_HOME: codexHome, STUB_API_KEY: "local-stub-key" };
      command = `codex ${args.map((arg) => (arg === PROMPT ? "<prompt>" : arg)).join(" ")}`;
      run = await runProcess(binary, args, { cwd: repo, env, timeoutMs: opts.timeout ?? spec.timeoutMs });
      parse = () => parseCodex(run.stdout, readJsonl(logFile));
    } else if (hostId === "continue") {
      const globalDir = path.join(workDir, "continue-global");
      mkdirSync(globalDir, { recursive: true });
      const configPath = path.join(workDir, "config.yaml");
      const configYaml = `name: moon-warc-host-test
version: 1.0.0
schema: v1
allowAnonymousTelemetry: false
models:
  - name: stub-model
    provider: openai
    model: stub-model
    apiBase: http://127.0.0.1:${port}/v1
    apiKey: local-stub-key
    roles:
      - chat
      - edit
      - apply
      - autocomplete
mcpServers:
  - name: moon-warc
    command: ${process.execPath}
    args:
      - ${serverEntry}
    env:
      MOON_WARC_BIN: ${cliBin}
      MOON_WARC_HOME: ${moonWarcHome}
`;
      writeFileSync(configPath, configYaml);
      const args = ["-p", "--config", configPath, "--format", "json", "--auto", PROMPT];
      const env = { ...baseEnv, CONTINUE_GLOBAL_DIR: globalDir };
      command = `cn ${args.map((arg) => (arg === PROMPT ? "<prompt>" : arg)).join(" ")}`;
      run = await runProcess(binary, args, { cwd: repo, env, timeoutMs: opts.timeout ?? spec.timeoutMs });
      parse = () => parseFromMockLog(run.stdout, readJsonl(logFile));
    } else if (hostId === "cline") {
      const dataDir = path.join(workDir, "cline-data");
      mkdirSync(path.join(dataDir, "settings"), { recursive: true });
      const env = { ...baseEnv, CLINE_TRUST_WORKSPACE: "1" };
      spawnSync(
        binary,
        [
          "auth",
          "-p",
          "openai-native",
          "-k",
          "local-stub-key",
          "-m",
          "stub-model",
          "-b",
          `http://127.0.0.1:${port}/v1`,
          "--data-dir",
          dataDir,
        ],
        { cwd: repo, env, encoding: "utf8", timeout: 30000 },
      );
      writeFileSync(
        path.join(dataDir, "settings", "cline_mcp_settings.json"),
        JSON.stringify(
          {
            mcpServers: {
              "moon-warc": {
                transport: { type: "stdio", ...mcpServer },
                timeout: 60,
              },
            },
          },
          null,
          2,
        ),
      );
      const args = [
        "--json",
        "--yolo",
        "-P",
        "openai-native",
        "-m",
        "stub-model",
        "-k",
        "local-stub-key",
        "--data-dir",
        dataDir,
        "--cwd",
        repo,
        PROMPT,
      ];
      command = `cline ${args.map((arg) => (arg === PROMPT ? "<prompt>" : arg)).join(" ")}`;
      run = await runProcess(binary, args, { cwd: repo, env, timeoutMs: opts.timeout ?? spec.timeoutMs });
      parse = () => parseCline(run.stdout, readJsonl(logFile));
    } else {
      throw new Error(`unsupported host: ${hostId}`);
    }
  } finally {
    mock.kill("SIGTERM");
  }

  const mockRequests = readJsonl(logFile);
  const parsed = parse();
  const workflowCompleted = parsed.calls.length === EXPECTED_SEQUENCE.length && validateWorkflow(parsed.calls);
  const pass = workflowCompleted && run.exitCode === 0 && !run.timedOut && Boolean(parsed.finalMessage);
  const serverVersion = JSON.parse(readFileSync(path.join(repo, "mcp", "package.json"), "utf8")).version;
  const moonWarcVersion = parsed.calls.find((call) => call.provenance?.moon_warc_version)?.provenance.moon_warc_version ?? serverVersion;

  const notes = [...spec.notes];
  if (pass) {
    notes.push(`Host completed the Archive Audit workflow over stdio against moon-warc-mcp ${serverVersion}.`);
    notes.push("Model backend was the local deterministic stub (mcp/acceptance/hosts/mock-llm.mjs); no external account or API key was used.");
  } else if (parsed.errorMessage) {
    notes.push(`Host failed before completing the workflow: ${parsed.errorMessage}`);
    if (parsed.errorMessage.includes("propertyNames")) {
      notes.push(
        "Root cause isolated with a minimal MCP server: Cline's JSON Schema validator rejects register_archive's metadata.propertyNames schema ({maxLength: 64}); adding type: \"string\" to propertyNames (or removing the keyword) makes Cline load the tool. The fix belongs in mcp/src (out of scope for this evidence change).",
      );
    }
  } else if (run.timedOut) {
    notes.push(`Host timed out after ${opts.timeout ?? spec.timeoutMs} ms.`);
  } else {
    notes.push(`Host exited with code ${run.exitCode} without completing the workflow.`);
  }

  const transcript = {
    schema: "moon-warc.host-run/1",
    host: spec.name,
    host_id: hostId,
    version,
    version_raw: versionRaw,
    host_kind: "independent_host",
    counts_toward_g2: pass,
    transport: "stdio",
    server: { name: "moon-warc-mcp", version: serverVersion, moon_warc_version: moonWarcVersion },
    source_commit: gitCommit(repo),
    generated_at: new Date().toISOString(),
    workflow: WORKFLOW,
    workflow_completed: workflowCompleted,
    pass,
    model_backend: {
      kind: "local_stub",
      api: spec.api,
      endpoint: "http://127.0.0.1:<ephemeral>",
      script: "mcp/acceptance/hosts/mock-llm.mjs",
      note: "Deterministic scripted stub; no external LLM account or API key was used. The host's own MCP client stack spawned the server and executed the tool calls.",
    },
    credentials_required: false,
    tools_count: parsed.tools.length,
    tools: parsed.tools,
    calls: parsed.calls,
    final_message: parsed.finalMessage ?? null,
    host_events: parsed.hostEvents,
    host_warnings: parsed.warnings ?? [],
    command,
    environment: {
      platform: os.platform(),
      release: os.release(),
      arch: os.arch(),
      hostname: os.hostname(),
      node: process.version,
    },
    duration_ms: run.durationMs,
    exit_code: run.exitCode,
    timed_out: run.timedOut,
    mock_requests: mockRequests.length,
    notes,
  };
  if (!pass) {
    transcript.error = parsed.errorMessage ?? (run.timedOut ? "timeout" : `exit code ${run.exitCode}`);
    if (parsed.finishReason) transcript.finish_reason = parsed.finishReason;
  }

  const normalized = JSON.stringify(transcript, null, 2)
    .replaceAll(repo, "$REPO")
    .replaceAll(workDir, "$WORK")
    .replaceAll(process.execPath, "node");
  mkdirSync(path.dirname(opts.out), { recursive: true });
  writeFileSync(opts.out, `${normalized}\n`);
  if (!opts.keepWork) rmSync(workDir, { recursive: true, force: true });
  return { transcript, out: opts.out };
}

async function main() {
  const opts = parseArgs(process.argv.slice(2));
  const { transcript, out } = await runHost(opts.host, opts);
  console.log(
    `${transcript.host} ${transcript.version}: ${transcript.pass ? "PASS" : "FAIL"} (${transcript.calls.length} tool calls, ${transcript.mock_requests} model requests)`,
  );
  console.log(`wrote ${path.relative(REPO_ROOT, out)}`);
  if (!transcript.pass) process.exitCode = 1;
}

main().catch((err) => {
  console.error(err?.stack ?? String(err));
  process.exit(1);
});
