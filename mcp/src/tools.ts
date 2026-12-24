import type { McpServer } from "@modelcontextprotocol/sdk/server/mcp.js";
import type { CallToolResult } from "@modelcontextprotocol/sdk/types.js";
import { performance } from "node:perf_hooks";
import { z } from "zod";
import { hashArchive, preflightArchive, resolveArchivePath, type ArchiveHash } from "./archive.js";
import type { ServerConfig } from "./config.js";
import type { Engine, EngineRunResult } from "./engine.js";
import { EngineUnavailableError, ToolFailure, type ErrorCode, type ToolErrorEntry } from "./errors.js";
import type { Logger } from "./log.js";
import {
  resultSchema,
  type Artifact,
  type Provenance,
  type ToolName,
  type ToolResult,
  type ToolStatus,
  type ToolWarning,
} from "./result.js";

export interface ToolRuntime {
  config: ServerConfig;
  engine: Engine;
  logger: Logger;
  serverVersion: string;
  getClientInfo(): { name?: string; version?: string } | null;
  getProtocolVersion(): string | null;
}

interface ToolExtra {
  requestId?: string | number;
}

const pathSchema = z
  .string()
  .min(1)
  .max(4096)
  .describe(
    "Path to a single .warc, .warc.gz, or .wacz file. Absolute, or relative to the MCP server working directory; a leading ~ is expanded.",
  );

export const inspectInputSchema = z
  .object({
    path: pathSchema,
  })
  .strict();

export const validateInputSchema = z
  .object({
    path: pathSchema,
    mode: z
      .enum(["strict", "compat"])
      .optional()
      .describe(
        "Validation mode. 'strict' (default) enforces ISO 28500 / WACZ 1.1.1 strictly; 'compat' downgrades known producer quirks (raw-chunked payload digest, truncated archive prefix) to warnings.",
      ),
  })
  .strict();

export type InspectInput = z.infer<typeof inspectInputSchema>;
export type ValidateInput = z.infer<typeof validateInputSchema>;

const READ_ONLY_ANNOTATIONS = {
  readOnlyHint: true,
  destructiveHint: false,
  idempotentHint: true,
  openWorldHint: false,
} as const;

export function registerTools(server: McpServer, runtime: ToolRuntime): void {
  server.registerTool(
    "inspect_archive",
    {
      title: "Inspect archive",
      description:
        "Inspect a single .warc, .warc.gz, or .wacz archive with the Moon-Warc CLI and return a structured summary (format, record counts, offsets, WACZ metadata) plus provenance (engine version, archive_id, command, exit code).",
      inputSchema: inspectInputSchema,
      outputSchema: resultSchema,
      annotations: { title: "Inspect archive", ...READ_ONLY_ANNOTATIONS },
    },
    async (args, extra) => runArchiveTool(runtime, "inspect_archive", args.path, undefined, extra),
  );

  server.registerTool(
    "validate_archive",
    {
      title: "Validate archive",
      description:
        "Validate a single .warc, .warc.gz, or .wacz archive with the Moon-Warc CLI (ISO 28500 / WACZ 1.1.1) and return a structured verdict, diagnostics, and provenance (engine version, archive_id, command, exit code).",
      inputSchema: validateInputSchema,
      outputSchema: resultSchema,
      annotations: { title: "Validate archive", ...READ_ONLY_ANNOTATIONS },
    },
    async (args, extra) => runArchiveTool(runtime, "validate_archive", args.path, args.mode, extra),
  );
}

async function runArchiveTool(
  runtime: ToolRuntime,
  tool: ToolName,
  inputPath: string,
  mode: "strict" | "compat" | undefined,
  extra: ToolExtra,
): Promise<CallToolResult> {
  const startedAt = new Date().toISOString();
  const startedPerf = performance.now();
  const requestId = extra.requestId !== undefined ? String(extra.requestId) : null;
  const clientInfo = runtime.getClientInfo();
  const protocolVersion = runtime.getProtocolVersion();

  let absPath = inputPath;
  let hash: ArchiveHash | null = null;
  let preflightSize: number | null = null;

  const makeResult = (params: {
    status: ToolStatus;
    data: Record<string, unknown> | null;
    warnings?: ToolWarning[];
    errors?: ToolErrorEntry[];
    run?: EngineRunResult | null;
    engineVersion?: string | null;
  }): ToolResult => {
    const run = params.run ?? null;
    const provenance: Provenance = {
      engine: "moon-warc",
      engine_version:
        params.engineVersion !== undefined ? params.engineVersion : runtime.engine.cachedVersion(),
      engine_mode: run ? run.command.mode : "unknown",
      command: run ? run.argv : [],
      cwd: run ? run.command.cwd : runtime.config.rootDir,
      exit_code: run ? run.exitCode : null,
      signal: run ? run.signal : null,
      duration_ms: Math.max(0, Math.round(performance.now() - startedPerf)),
      cli_duration_ms: run ? run.durationMs : null,
      started_at: startedAt,
      finished_at: new Date().toISOString(),
      archive_id: hash?.archive_id ?? null,
      archive_path: absPath,
      archive_sha256: hash?.sha256 ?? null,
      archive_size_bytes: hash?.size_bytes ?? preflightSize,
      server_version: runtime.serverVersion,
      client_name: clientInfo?.name ?? null,
      client_version: clientInfo?.version ?? null,
      protocol_version: protocolVersion,
      request_id: requestId,
    };
    const format = typeof params.data?.format === "string" ? params.data.format : null;
    const artifacts: Artifact[] = [
      {
        kind: "archive",
        path: absPath,
        format,
        size_bytes: provenance.archive_size_bytes,
        sha256: provenance.archive_sha256,
        archive_id: provenance.archive_id,
      },
    ];
    return {
      status: params.status,
      tool,
      data: params.data,
      artifacts,
      warnings: params.warnings ?? [],
      errors: params.errors ?? [],
      provenance,
    };
  };

  const errorResult = (
    entry: ToolErrorEntry,
    extraParams?: { run?: EngineRunResult | null; engineVersion?: string | null },
  ): CallToolResult => {
    const result = makeResult({
      status: "error",
      data: null,
      errors: [entry],
      run: extraParams?.run ?? null,
      engineVersion: extraParams?.engineVersion,
    });
    return toCallToolResult(result, runtime.logger);
  };

  try {
    absPath = resolveArchivePath(inputPath, process.cwd());
  } catch (err) {
    if (err instanceof ToolFailure) {
      return errorResult(err.entry);
    }
    throw err;
  }

  try {
    const pre = await preflightArchive(absPath);
    preflightSize = pre.size_bytes;
    hash = await hashArchive(absPath);
  } catch (err) {
    if (err instanceof ToolFailure) {
      return errorResult(err.entry);
    }
    throw err;
  }

  let engineVersion: string | null = null;
  try {
    await runtime.engine.resolveCommand();
    engineVersion = await runtime.engine.version();
  } catch (err) {
    if (err instanceof EngineUnavailableError) {
      return errorResult({
        code: "ENGINE_UNAVAILABLE",
        message: err.message,
        hint: err.hint,
        source: "mcp",
      });
    }
    throw err;
  }

  const cliArgs =
    tool === "inspect_archive"
      ? ["inspect", absPath, "--json"]
      : ["validate", absPath, "--json", mode === "compat" ? "--compat" : "--strict"];

  const run = await runtime.engine.run(cliArgs);
  runtime.logger.info("cli invocation finished", {
    tool,
    exit_code: run.exitCode,
    signal: run.signal,
    duration_ms: run.durationMs,
    timed_out: run.timedOut,
    output_limit: run.outputLimitExceeded,
    stdout_bytes: run.stdoutBytes,
    stderr_bytes: run.stderrBytes,
  });

  if (run.spawnError) {
    const errno = run.spawnError.code ?? "unknown";
    return errorResult(
      {
        code: "ENGINE_UNAVAILABLE",
        message: `Failed to start moon-warc engine (${errno}): ${run.spawnError.message}`,
        hint: "Check MOON_WARC_BIN / MOON_WARC_ROOT or install `moon` on PATH.",
        source: "mcp",
      },
      { run, engineVersion },
    );
  }
  if (run.timedOut) {
    const command = tool === "inspect_archive" ? "inspect" : "validate";
    return errorResult(
      {
        code: "CLI_TIMEOUT",
        message: `moon-warc ${command} timed out after ${runtime.config.timeoutMs} ms.`,
        hint: "Increase MOON_WARC_MCP_TIMEOUT_MS or prebuild the native binary (`moon build cmd/moon-warc --target native --release`) to avoid moon run startup overhead.",
        source: "mcp",
      },
      { run, engineVersion },
    );
  }
  if (run.outputLimitExceeded) {
    const stream = run.outputLimitExceeded;
    const limit = stream === "stdout" ? runtime.config.maxOutputBytes : runtime.config.maxStderrBytes;
    const observed = stream === "stdout" ? run.stdoutBytes : run.stderrBytes;
    return errorResult(
      {
        code: "OUTPUT_TOO_LARGE",
        message: `moon-warc CLI ${stream} exceeded the ${limit} byte limit (${observed} bytes observed before termination).`,
        hint: "Increase MOON_WARC_MCP_MAX_OUTPUT_BYTES / MOON_WARC_MCP_MAX_STDERR_BYTES, or validate a smaller archive.",
        source: "mcp",
      },
      { run, engineVersion },
    );
  }

  const parsed = parseCliJson(run.stdout);
  const warnings: ToolWarning[] = [];
  if (parsed.noiseLines > 0 && parsed.data !== null) {
    warnings.push({
      code: "CLI_STDOUT_NOISE",
      message: `Ignored ${parsed.noiseLines} non-JSON line(s) printed by the engine wrapper before the JSON payload.`,
      source: "mcp",
    });
  }
  if (run.stdout.trim().length > 0 && parsed.data === null) {
    return errorResult(
      {
        code: "INVALID_CLI_OUTPUT",
        message: `moon-warc CLI exited with code ${run.exitCode ?? "null"} but stdout was not valid JSON: ${snippet(run.stdout)}`,
        hint: "Check that the engine is a compatible moon-warc CLI (--json support) and that stdout is not polluted by build output.",
        source: "mcp",
      },
      { run, engineVersion },
    );
  }

  if (tool === "inspect_archive") {
    if (run.exitCode === 0) {
      if (!parsed.data) {
        return errorResult(
          {
            code: "INVALID_CLI_OUTPUT",
            message: "moon-warc inspect exited 0 but produced no JSON object on stdout.",
            source: "mcp",
          },
          { run, engineVersion },
        );
      }
      const result = makeResult({
        status: "ok",
        data: parsed.data,
        warnings,
        run,
        engineVersion,
      });
      return toCallToolResult(result, runtime.logger);
    }
    return errorResult(classifyCliFailure(run.stderr, run.exitCode, run.signal, "inspect"), {
      run,
      engineVersion,
    });
  }

  if (run.exitCode === 0) {
    if (!parsed.data || parsed.data.valid !== true) {
      return errorResult(
        {
          code: "INVALID_CLI_OUTPUT",
          message: "moon-warc validate exited 0 but did not report valid=true in JSON output.",
          source: "mcp",
        },
        { run, engineVersion },
      );
    }
    const diagWarnings = extractDiagnostics(parsed.data, "warning");
    const result = makeResult({
      status: "valid",
      data: parsed.data,
      warnings: [...warnings, ...diagWarnings],
      run,
      engineVersion,
    });
    return toCallToolResult(result, runtime.logger);
  }

  if (run.exitCode === 1 && parsed.data && parsed.data.valid === false) {
    const errors: ToolErrorEntry[] = [];
    const diagErrors = extractDiagnostics(parsed.data, "error");
    if (typeof parsed.data.error === "string" && parsed.data.error.length > 0) {
      errors.push({
        code: classifyArchiveError(parsed.data.error),
        message: parsed.data.error,
        hint: archiveHint(parsed.data.error),
        source: "cli",
      });
    } else if (diagErrors.length > 0) {
      errors.push(...diagErrors);
    } else {
      errors.push({
        code: "ARCHIVE_INVALID",
        message: "moon-warc validate reported valid=false without diagnostics.",
        source: "cli",
      });
    }
    const diagWarnings = extractDiagnostics(parsed.data, "warning");
    const result = makeResult({
      status: "invalid",
      data: parsed.data,
      warnings: [...warnings, ...diagWarnings],
      errors,
      run,
      engineVersion,
    });
    return toCallToolResult(result, runtime.logger);
  }

  return errorResult(classifyCliFailure(run.stderr, run.exitCode, run.signal, "validate"), {
    run,
    engineVersion,
  });
}

function toCallToolResult(result: ToolResult, logger: Logger): CallToolResult {
  const check = resultSchema.safeParse(result);
  if (!check.success) {
    logger.error("result failed self-validation", {
      issues: check.error.issues.map((issue) => `${issue.path.join(".")}: ${issue.message}`),
    });
  }
  return {
    content: [{ type: "text", text: JSON.stringify(result, null, 2) }],
    structuredContent: result as unknown as Record<string, unknown>,
    isError: result.status === "error",
  };
}

function tryParseObject(text: string): Record<string, unknown> | null {
  try {
    const value: unknown = JSON.parse(text);
    if (value !== null && typeof value === "object" && !Array.isArray(value)) {
      return value as Record<string, unknown>;
    }
  } catch {
    // Not JSON.
  }
  return null;
}

function parseCliJson(stdout: string): { data: Record<string, unknown> | null; noiseLines: number } {
  const trimmed = stdout.trim();
  if (trimmed.length === 0) {
    return { data: null, noiseLines: 0 };
  }
  const direct = tryParseObject(trimmed);
  if (direct) {
    return { data: direct, noiseLines: 0 };
  }
  const lines = trimmed.split(/\r?\n/);
  for (let i = lines.length - 1; i >= 0; i -= 1) {
    const line = lines[i]?.trim() ?? "";
    if (!line.startsWith("{")) {
      continue;
    }
    const parsed = tryParseObject(line);
    if (parsed) {
      const noiseLines = lines.slice(0, i).filter((entry) => entry.trim().length > 0).length;
      return { data: parsed, noiseLines };
    }
  }
  return { data: null, noiseLines: lines.filter((entry) => entry.trim().length > 0).length };
}

function extractDiagnostics(data: Record<string, unknown>, severity: "error"): ToolErrorEntry[];
function extractDiagnostics(data: Record<string, unknown>, severity: "warning"): ToolWarning[];
function extractDiagnostics(
  data: Record<string, unknown>,
  severity: "error" | "warning",
): ToolErrorEntry[] | ToolWarning[] {
  const raw = data.diagnostics;
  if (!Array.isArray(raw)) {
    return [];
  }
  const entries: Array<ToolErrorEntry | ToolWarning> = [];
  for (const item of raw) {
    if (item === null || typeof item !== "object") {
      continue;
    }
    const diag = item as Record<string, unknown>;
    if (diag.severity !== severity) {
      continue;
    }
    const code = typeof diag.code === "string" ? diag.code : severity === "error" ? "ARCHIVE_INVALID" : "DIAGNOSTIC";
    const message = typeof diag.message === "string" ? diag.message : "";
    if (severity === "error") {
      entries.push({ code, message, source: "cli" });
    } else {
      const warning: ToolWarning = { code, message, source: "cli" };
      if (typeof diag.record_index === "number" && Number.isInteger(diag.record_index)) {
        warning.record_index = diag.record_index;
      }
      if (typeof diag.offset === "number" && Number.isInteger(diag.offset)) {
        warning.offset = diag.offset;
      }
      entries.push(warning);
    }
  }
  return entries;
}

function classifyCliFailure(
  stderr: string,
  exitCode: number | null,
  signal: NodeJS.Signals | null,
  command: "inspect" | "validate",
): ToolErrorEntry {
  const raw = stderr.trim();
  const message =
    raw.length > 0
      ? raw
      : signal
        ? `moon-warc ${command} terminated by signal ${signal}`
        : `moon-warc ${command} exited with code ${exitCode ?? "null"} without an error message.`;
  const lower = message.toLowerCase();
  if (/no such file or directory|failed to stat|enoent/.test(lower)) {
    return {
      code: "FILE_NOT_FOUND",
      message,
      hint: "Check the path; relative paths resolve against the MCP server working directory.",
      source: "cli",
    };
  }
  if (/permission denied|access is denied|eacces|eperm/.test(lower)) {
    return {
      code: "PERMISSION_DENIED",
      message,
      hint: "Ensure the MCP server process can read the archive file and traverse its parent directories.",
      source: "cli",
    };
  }
  if (/unrecognized archive format/.test(lower)) {
    return {
      code: "NOT_AN_ARCHIVE",
      message,
      hint: "Expected a .warc, .warc.gz, or .wacz file.",
      source: "cli",
    };
  }
  if (/warc|gzip|zip|eof|truncat|corrupt|invalid|malformed|parse|manifest|datapackage|cdxj|pages\.jsonl/.test(lower)) {
    return {
      code: "CORRUPT_ARCHIVE",
      message,
      hint: "The file is not a valid archive; try validate_archive with mode=compat for known producer quirks.",
      source: "cli",
    };
  }
  return {
    code: "CLI_NONZERO_EXIT",
    message,
    hint: `moon-warc ${command} exited with code ${exitCode ?? "null"}${signal ? ` (signal ${signal})` : ""}.`,
    source: "cli",
  };
}

function classifyArchiveError(message: string): ErrorCode {
  const lower = message.toLowerCase();
  if (/unrecognized archive format/.test(lower)) {
    return "NOT_AN_ARCHIVE";
  }
  if (/warc|gzip|zip|eof|truncat|corrupt|invalid|malformed|parse|manifest|datapackage|cdxj|pages\.jsonl|missing|digest|hash/.test(lower)) {
    return "CORRUPT_ARCHIVE";
  }
  return "ARCHIVE_INVALID";
}

function archiveHint(message: string): string | undefined {
  const code = classifyArchiveError(message);
  if (code === "NOT_AN_ARCHIVE") {
    return "Expected a .warc, .warc.gz, or .wacz file.";
  }
  if (code === "CORRUPT_ARCHIVE") {
    return "The archive failed to parse or verify; try validate_archive with mode=compat for known producer quirks.";
  }
  return undefined;
}

function snippet(text: string, maxLength = 400): string {
  const collapsed = text.replace(/\s+/g, " ").trim();
  if (collapsed.length <= maxLength) {
    return collapsed;
  }
  return `${collapsed.slice(0, maxLength)}…`;
}
