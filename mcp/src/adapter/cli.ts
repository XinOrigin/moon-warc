import { spawn, type ChildProcess } from "node:child_process";
import { accessSync, constants as fsConstants, readFileSync, statSync } from "node:fs";
import { homedir } from "node:os";
import path from "node:path";
import { performance } from "node:perf_hooks";
import type { ServerConfig } from "../config.js";
import { AppError, sanitizeHostPaths, sanitizeMessage, sanitizeStderrTail } from "../errors.js";
import type { Logger } from "../log.js";
import type {
  AdapterCommand,
  AdapterRunResult,
  DedupOutput,
  DedupRequest,
  ExecutionAdapter,
  ExportOutput,
  ExportRequest,
  ExtractOutput,
  ExtractRequest,
  IndexOutput,
  IndexRecord,
  InspectOutput,
  QualityOutput,
  QualityRequest,
  SnapshotOutput,
  SnapshotRequest,
  ValidateOutput,
} from "./types.js";

const BINARY_CANDIDATES = [
  ["_build", "native", "release", "build", "cmd", "moon-warc", "moon-warc.exe"],
  ["_build", "native", "release", "build", "cmd", "moon-warc", "moon-warc"],
  ["_build", "native", "debug", "build", "cmd", "moon-warc", "moon-warc.exe"],
  ["_build", "native", "debug", "build", "cmd", "moon-warc", "moon-warc"],
];

const BUILD_HINT =
  "Build the CLI first (`moon build cmd/moon-warc --target native --release`), set MOON_WARC_BIN to a prebuilt binary, or install `moon` on PATH for moon-run mode.";

function isExecutableFile(candidate: string): boolean {
  try {
    const st = statSync(candidate);
    if (!st.isFile()) {
      return false;
    }
    accessSync(candidate, fsConstants.X_OK);
    return true;
  } catch {
    return false;
  }
}

function findOnPath(name: string, env: NodeJS.ProcessEnv): string | null {
  const pathValue = env.PATH ?? env.Path ?? "";
  const dirs = pathValue.split(path.delimiter).filter((entry) => entry.length > 0);
  const names = process.platform === "win32" ? [`${name}.exe`, `${name}.cmd`, name] : [name];
  for (const dir of dirs) {
    for (const candidateName of names) {
      const candidate = path.join(dir, candidateName);
      if (isExecutableFile(candidate)) {
        return candidate;
      }
    }
  }
  return null;
}

const CHILD_ENV_PASSTHROUGH = ["MOON_HOME"];

function minimalEnv(overrides: Record<string, string> = {}): NodeJS.ProcessEnv {
  const env: NodeJS.ProcessEnv = {
    PATH: process.env.PATH ?? "",
    HOME: process.env.HOME ?? homedir(),
    TMPDIR: process.env.TMPDIR ?? process.env.TMP ?? "/tmp",
    LANG: "C.UTF-8",
  };
  for (const key of CHILD_ENV_PASSTHROUGH) {
    const value = process.env[key];
    if (value !== undefined) {
      env[key] = value;
    }
  }
  for (const [key, value] of Object.entries(overrides)) {
    env[key] = value;
  }
  if (process.platform === "win32") {
    for (const key of ["SystemRoot", "TEMP", "TMP", "USERPROFILE", "PATHEXT", "ComSpec"]) {
      const value = process.env[key];
      if (value !== undefined) {
        env[key] = value;
      }
    }
  }
  return env;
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

function parseJsonOutput(stdout: string): { data: Record<string, unknown> | null; noiseLines: number } {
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

function corruptIndex(message: string): AppError {
  return new AppError("E_ARCHIVE_CORRUPT", message, {
    source: "cli",
    details: { stage: "index" },
  });
}

function parseIndexJsonl(raw: string): IndexRecord[] {
  const records: IndexRecord[] = [];
  const lines = raw.split(/\r?\n/);
  for (const rawLine of lines) {
    const line = rawLine.trim();
    if (line.length === 0) {
      continue;
    }
    let parsed: unknown;
    try {
      parsed = JSON.parse(line);
    } catch {
      throw corruptIndex("JSONL index line contains invalid JSON.");
    }
    if (parsed === null || typeof parsed !== "object" || Array.isArray(parsed)) {
      throw corruptIndex("JSONL index line is not a JSON object.");
    }
    const obj = parsed as Record<string, unknown>;
    const offset = Number(obj.offset);
    const length = Number(obj.length);
    if (!Number.isInteger(offset) || offset < 0 || !Number.isInteger(length) || length < 0) {
      throw corruptIndex("JSONL index line has invalid offset or length.");
    }
    const snapshotId = obj.snapshot_id;
    if (typeof snapshotId !== "string" || !/^snap_[0-9A-HJKMNP-TV-Z]{26}$/.test(snapshotId)) {
      throw corruptIndex("JSONL index line has an invalid snapshot_id.");
    }
    if (
      typeof obj.url !== "string" ||
      typeof obj.surt !== "string" ||
      typeof obj.timestamp !== "string" ||
      typeof obj.record_type !== "string"
    ) {
      throw corruptIndex("JSONL index line is missing required string fields.");
    }
    let status: number | null = null;
    if (typeof obj.status === "number" && Number.isInteger(obj.status)) {
      status = obj.status;
    } else if (typeof obj.status === "string" && obj.status.trim() !== "") {
      const parsedStatus = Number(obj.status);
      status = Number.isInteger(parsedStatus) ? parsedStatus : null;
    }
    records.push({
      snapshot_id: snapshotId,
      record_id: typeof obj.record_id === "string" ? obj.record_id : null,
      offset,
      length,
      url: obj.url,
      surt: obj.surt,
      timestamp: obj.timestamp,
      mime: typeof obj.mime === "string" ? obj.mime : null,
      status,
      digest: typeof obj.digest === "string" ? obj.digest : null,
      record_type: obj.record_type,
      filename: typeof obj.filename === "string" ? obj.filename : "",
    });
  }
  return records;
}

function limitDetailsFromMessage(
  raw: string,
  command: string,
): { limit: string; max?: number; actual?: number } | null {
  const docLimit = /corpus has (\d+) documents, exceeding --max-documents (\d+)/i.exec(raw);
  if (docLimit) {
    const limit =
      command === "quality"
        ? "MAX_ANALYZE_DOCUMENTS"
        : command === "dedup"
          ? "MAX_DEDUP_DOCUMENTS"
          : command === "export"
            ? "MAX_EXPORT_DOCUMENTS"
            : "MAX_EXTRACT_DOCUMENTS";
    return { limit, max: Number(docLimit[2]), actual: Number(docLimit[1]) };
  }
  const bytesLimit = /dataset is (\d+) bytes, exceeding --max-bytes (\d+)/i.exec(raw);
  if (bytesLimit) {
    return { limit: "MAX_EXPORT_BYTES", max: Number(bytesLimit[2]), actual: Number(bytesLimit[1]) };
  }
  const partsLimit = /dataset exceeds 64 parts(?: \(actual (\d+)\))?/i.exec(raw);
  if (partsLimit) {
    return { limit: "MAX_EXPORT_PARTS", max: 64, actual: partsLimit[1] ? Number(partsLimit[1]) : 65 };
  }
  const payloadLimit = /content-length (\d+) exceeds max_payload_bytes \((\d+)\)/i.exec(raw);
  if (payloadLimit) {
    return { limit: "MAX_RECORD_BYTES", max: Number(payloadLimit[2]), actual: Number(payloadLimit[1]) };
  }
  const headerLimit = /header exceeds max_header_bytes \((\d+)\)/i.exec(raw);
  if (headerLimit) {
    return { limit: "MAX_HEADER_BYTES", max: Number(headerLimit[1]) };
  }
  return null;
}

function classifyStderr(stderr: string, exitCode: number | null, signal: NodeJS.Signals | null, command: string): AppError {
  const raw = sanitizeMessage(sanitizeHostPaths(stderr), 512);
  const lower = raw.toLowerCase().replace(/moon-warc/g, "");
  const limitDetails = limitDetailsFromMessage(raw, command);
  if (limitDetails) {
    return new AppError("E_LIMIT_EXCEEDED", raw, { source: "cli", details: limitDetails });
  }
  if (/no such file or directory|failed to stat|enoent/.test(lower)) {
    return new AppError("E_PATH_NOT_FOUND", raw || `moon-warc ${command} could not find the file.`, {
      source: "cli",
    });
  }
  if (/permission denied|access is denied|eacces|eperm/.test(lower)) {
    return new AppError("E_FORBIDDEN", raw || `moon-warc ${command} permission denied.`, {
      source: "cli",
      details: { reason: "permission_denied" },
    });
  }
  if (/unrecognized archive format/.test(lower)) {
    return new AppError("E_UNSUPPORTED_FORMAT", raw || "Unrecognized archive format.", {
      source: "cli",
      hint: "Expected a .warc, .warc.gz, or .wacz file.",
    });
  }
  if (exitCode === 2) {
    return new AppError("E_INVALID_ARGUMENT", raw || `moon-warc ${command} usage error.`, {
      source: "cli",
    });
  }
  if (/warc|gzip|zip|eof|truncat|corrupt|malformed|manifest|datapackage|cdxj|pages\.jsonl/.test(lower)) {
    return new AppError("E_ARCHIVE_CORRUPT", raw || `moon-warc ${command} reported a corrupt archive.`, {
      source: "cli",
      details: { stage: command },
    });
  }
  return new AppError(
    "E_ADAPTER_ERROR",
    raw || `moon-warc ${command} exited with code ${exitCode ?? "null"}${signal ? ` (signal ${signal})` : ""}.`,
    {
      source: "cli",
      details: {
        exit_code: exitCode ?? undefined,
        stderr_tail: sanitizeStderrTail(stderr, 512),
      },
    },
  );
}

function stdoutErrorEnvelope(data: Record<string, unknown> | null): string | null {
  if (!data || data.ok !== false) {
    return null;
  }
  if (typeof data.error === "string" && data.error.length > 0) {
    return data.error;
  }
  if (data.error !== null && typeof data.error === "object") {
    const message = (data.error as { message?: unknown }).message;
    if (typeof message === "string" && message.length > 0) {
      return message;
    }
  }
  return null;
}

function classifyCliError(
  message: string,
  command: string,
  exitCode: number | null,
  signal: NodeJS.Signals | null,
): AppError {
  const raw = sanitizeMessage(sanitizeHostPaths(message), 512);
  const lower = raw.toLowerCase().replace(/moon-warc/g, "");
  const limitDetails = limitDetailsFromMessage(raw, command);
  if (limitDetails) {
    return new AppError("E_LIMIT_EXCEEDED", raw, { source: "cli", details: limitDetails });
  }
  if (/snapshot not found|not found for|no matching snapshot/.test(lower)) {
    return new AppError("E_NOT_FOUND", raw, { source: "cli", details: { resource: "snapshot" } });
  }
  if (/no such file or directory|failed to stat|enoent/.test(lower)) {
    return new AppError("E_PATH_NOT_FOUND", raw, { source: "cli" });
  }
  if (/permission denied|access is denied|eacces|eperm/.test(lower)) {
    return new AppError("E_FORBIDDEN", raw, { source: "cli", details: { reason: "permission_denied" } });
  }
  if (/unrecognized archive format/.test(lower)) {
    return new AppError("E_UNSUPPORTED_FORMAT", raw, {
      source: "cli",
      hint: "Expected a .warc, .warc.gz, or .wacz file.",
    });
  }
  const limitMatch = /(MAX_[A-Z0-9_]+|--[a-z][a-z-]*)/.exec(raw);
  if (/exceed|exceeds|too many|too large|limit/.test(lower)) {
    return new AppError("E_LIMIT_EXCEEDED", raw, {
      source: "cli",
      details: limitMatch ? { limit: limitMatch[1] } : undefined,
    });
  }
  if (/unknown export field|duplicate export field|--name must be|--split-bytes|--format must be|--method must be|--keep must be|--simhash-max-hamming|--minhash-threshold|--preview-clusters|--max-documents|--max-bytes|--dedup/.test(lower)) {
    return new AppError("E_INVALID_ARGUMENT", raw, { source: "cli" });
  }
  if (/invalid json|invalid corpus|invalid utf-8/.test(lower)) {
    return new AppError("E_ARTIFACT_CORRUPT", raw, {
      source: "cli",
      details: { stage: command },
    });
  }
  if (exitCode === 2) {
    return new AppError("E_INVALID_ARGUMENT", raw, { source: "cli" });
  }
  if (/warc|gzip|zip|eof|truncat|corrupt|malformed|manifest|datapackage|cdxj|pages\.jsonl/.test(lower)) {
    return new AppError("E_ARCHIVE_CORRUPT", raw, {
      source: "cli",
      details: { stage: command },
    });
  }
  return new AppError("E_ADAPTER_ERROR", raw, {
    source: "cli",
    details: { stage: command, exit_code: exitCode ?? undefined, signal: signal ?? undefined },
  });
}

export class CliExecutionAdapter implements ExecutionAdapter {
  readonly kind = "cli" as const;
  private resolved: AdapterCommand | null = null;
  private versionCache: string | null | undefined = undefined;
  private readonly active = new Set<ChildProcess>();

  constructor(
    private readonly config: ServerConfig,
    private readonly logger: Logger,
  ) {}

  cachedVersion(): string | null {
    return this.versionCache ?? null;
  }

  activeCount(): number {
    return this.active.size;
  }

  async resolveCommand(): Promise<AdapterCommand> {
    if (this.resolved) {
      return this.resolved;
    }
    const { config, logger } = this;
    if (config.binaryPath) {
      if (!isExecutableFile(config.binaryPath)) {
        throw new AppError("E_ADAPTER_ERROR", `MOON_WARC_BIN is not an executable file: ${config.binaryPath}`, {
          hint: "Point MOON_WARC_BIN at the moon-warc native binary, or unset it to auto-detect.",
        });
      }
      this.resolved = { file: config.binaryPath, args: [], cwd: process.cwd(), mode: "binary" };
      logger.info("adapter resolved", { mode: "binary", file: config.binaryPath });
      return this.resolved;
    }
    if (config.engineMode !== "moon-run") {
      for (const parts of BINARY_CANDIDATES) {
        const candidate = path.join(config.rootDir, ...parts);
        if (isExecutableFile(candidate)) {
          this.resolved = { file: candidate, args: [], cwd: process.cwd(), mode: "binary" };
          logger.info("adapter resolved", { mode: "binary", file: candidate });
          return this.resolved;
        }
      }
      if (config.engineMode === "binary") {
        throw new AppError("E_ADAPTER_ERROR", `No prebuilt moon-warc binary found under ${config.rootDir}/_build (MOON_WARC_ENGINE=binary).`, {
          hint: BUILD_HINT,
        });
      }
    }
    const moon = findOnPath("moon", process.env);
    if (!moon) {
      throw new AppError("E_ADAPTER_ERROR", "moon executable not found on PATH and no prebuilt moon-warc binary is available.", {
        hint: BUILD_HINT,
      });
    }
    this.resolved = {
      file: moon,
      args: ["run", "cmd/moon-warc", "--target", "native", "--"],
      cwd: config.rootDir,
      mode: "moon-run",
    };
    logger.info("adapter resolved", { mode: "moon-run", file: moon, cwd: config.rootDir });
    return this.resolved;
  }

  async version(): Promise<string | null> {
    if (this.versionCache !== undefined) {
      return this.versionCache;
    }
    try {
      const result = await this.run(["--version"], { timeoutMs: Math.min(this.config.timeoutMs, 15_000) });
      if (result.exitCode === 0 && !result.spawnError && !result.timedOut) {
        const match = /moon-warc\s+(\S+)/.exec(result.stdout);
        this.versionCache = match?.[1] ?? null;
      } else {
        this.versionCache = null;
      }
    } catch (err) {
      this.logger.warn("adapter version probe failed", {
        error: err instanceof Error ? err.message : String(err),
      });
      this.versionCache = null;
    }
    return this.versionCache;
  }

  async run(
    cliArgs: string[],
    options: { timeoutMs?: number; signal?: AbortSignal } = {},
  ): Promise<AdapterRunResult> {
    const command = await this.resolveCommand();
    const args = [...command.args, ...cliArgs];
    const argv = [command.file, ...args];
    const timeoutMs = options.timeoutMs ?? this.config.timeoutMs;
    const maxOutputBytes = this.config.maxOutputBytes;
    const maxStderrBytes = this.config.maxStderrBytes;
    const started = performance.now();

    return new Promise<AdapterRunResult>((resolve) => {
      let child: ChildProcess;
      try {
        child = spawn(command.file, args, {
          cwd: command.cwd,
          env: minimalEnv({
            MOON_WARC_MAX_RECORD_BYTES: String(this.config.maxRecordBytes),
            MOON_WARC_MAX_HEADER_BYTES: String(this.config.maxHeaderBytes),
          }),
          stdio: ["ignore", "pipe", "pipe"],
          shell: false,
          detached: process.platform !== "win32",
          windowsHide: true,
        });
      } catch (err) {
        resolve({
          argv,
          exitCode: null,
          signal: null,
          stdout: "",
          stderr: "",
          stdoutBytes: 0,
          stderrBytes: 0,
          durationMs: Math.round(performance.now() - started),
          timedOut: false,
          outputLimitExceeded: null,
          spawnError: err as NodeJS.ErrnoException,
        });
        return;
      }

      this.active.add(child);
      const stdoutChunks: Buffer[] = [];
      const stderrChunks: Buffer[] = [];
      let stdoutBytes = 0;
      let stderrBytes = 0;
      let timedOut = false;
      let outputLimitExceeded: "stdout" | "stderr" | null = null;
      let spawnError: NodeJS.ErrnoException | null = null;
      let settled = false;
      let timer: NodeJS.Timeout | undefined;
      let killTimer: NodeJS.Timeout | undefined;

      const finish = (exitCode: number | null, signal: NodeJS.Signals | null): void => {
        if (settled) {
          return;
        }
        settled = true;
        if (timer) clearTimeout(timer);
        if (killTimer) clearTimeout(killTimer);
        options.signal?.removeEventListener("abort", onAbort);
        this.active.delete(child);
        resolve({
          argv,
          exitCode,
          signal,
          stdout: Buffer.concat(stdoutChunks).toString("utf8"),
          stderr: Buffer.concat(stderrChunks).toString("utf8"),
          stdoutBytes,
          stderrBytes,
          durationMs: Math.round(performance.now() - started),
          timedOut,
          outputLimitExceeded,
          spawnError,
        });
      };

      const terminate = (graceful: boolean): void => {
        if (settled) return;
        if (graceful) {
          this.killTree(child, "SIGTERM");
          if (!killTimer) {
            killTimer = setTimeout(() => {
              this.killTree(child, "SIGKILL");
            }, 5_000);
          }
        } else {
          this.killTree(child, "SIGKILL");
        }
      };

      const onAbort = (): void => {
        if (settled) return;
        timedOut = false;
        terminate(true);
      };

      if (options.signal) {
        if (options.signal.aborted) {
          onAbort();
        } else {
          options.signal.addEventListener("abort", onAbort, { once: true });
        }
      }

      timer = setTimeout(() => {
        if (settled) return;
        timedOut = true;
        this.logger.warn("adapter timed out; terminating process group", {
          timeout_ms: timeoutMs,
          pid: child.pid,
        });
        terminate(true);
      }, timeoutMs);

      child.stdout?.on("data", (chunk: Buffer) => {
        stdoutBytes += chunk.length;
        if (outputLimitExceeded === null && stdoutBytes > maxOutputBytes) {
          outputLimitExceeded = "stdout";
          this.logger.warn("adapter stdout limit exceeded; killing process group", {
            limit_bytes: maxOutputBytes,
            pid: child.pid,
          });
          terminate(false);
          return;
        }
        if (outputLimitExceeded === null) {
          stdoutChunks.push(chunk);
        }
      });

      child.stderr?.on("data", (chunk: Buffer) => {
        stderrBytes += chunk.length;
        if (outputLimitExceeded === null && stderrBytes > maxStderrBytes) {
          outputLimitExceeded = "stderr";
          this.logger.warn("adapter stderr limit exceeded; killing process group", {
            limit_bytes: maxStderrBytes,
            pid: child.pid,
          });
          terminate(false);
          return;
        }
        if (outputLimitExceeded === null) {
          stderrChunks.push(chunk);
        }
      });

      child.on("error", (err: NodeJS.ErrnoException) => {
        spawnError = err;
        finish(null, null);
      });

      child.on("close", (code, signal) => {
        finish(code, signal);
      });
    });
  }

  private async runChecked(
    cliArgs: string[],
    commandName: string,
    options: { timeoutMs?: number; signal?: AbortSignal } = {},
  ): Promise<AdapterRunResult> {
    const run = await this.run(cliArgs, options);
    if (run.spawnError) {
      throw new AppError(
        "E_ADAPTER_ERROR",
        `Failed to start moon-warc engine (${run.spawnError.code ?? "unknown"}): ${sanitizeMessage(run.spawnError.message, 256)}`,
        {
          hint: "Check MOON_WARC_BIN / MOON_WARC_ROOT or install `moon` on PATH.",
          details: { stderr_tail: sanitizeStderrTail(run.stderr, 512) },
        },
      );
    }
    if (run.timedOut) {
      throw new AppError("E_BUDGET_EXCEEDED", `moon-warc ${commandName} timed out after ${options.timeoutMs ?? this.config.timeoutMs} ms.`, {
        details: { budget: "sync_wall_clock", limit: options.timeoutMs ?? this.config.timeoutMs },
        hint: "Increase MOON_WARC_MCP_TIMEOUT_MS or prebuild the native binary.",
      });
    }
    if (run.outputLimitExceeded) {
      const stream = run.outputLimitExceeded;
      const limit = stream === "stdout" ? this.config.maxOutputBytes : this.config.maxStderrBytes;
      const observed = stream === "stdout" ? run.stdoutBytes : run.stderrBytes;
      throw new AppError("E_LIMIT_EXCEEDED", `moon-warc CLI ${stream} exceeded the ${limit} byte limit (${observed} bytes observed).`, {
        details: {
          limit: stream === "stdout" ? "CLI_STDOUT_BYTES" : "CLI_STDERR_BYTES",
          max: limit,
          actual: observed,
        },
      });
    }
    return run;
  }

  async inspect(filePath: string, options: { signal?: AbortSignal } = {}): Promise<InspectOutput> {
    const run = await this.runChecked(["inspect", "--json", "--", filePath], "inspect", options);
    const parsed = parseJsonOutput(run.stdout);
    if (run.exitCode === 0) {
      if (!parsed.data) {
        throw new AppError("E_ADAPTER_ERROR", "moon-warc inspect exited 0 but produced no JSON object on stdout.", {
          source: "cli",
          details: { exit_code: 0, stderr_tail: sanitizeStderrTail(run.stderr, 512) },
        });
      }
      const output = parsed.data as unknown as InspectOutput;
      output.noise_lines = parsed.noiseLines;
      return output;
    }
    if (run.exitCode === 1) {
      const message = stdoutErrorEnvelope(parsed.data);
      if (message) {
        throw classifyCliError(message, "inspect", run.exitCode, run.signal);
      }
    }
    throw classifyStderr(run.stderr, run.exitCode, run.signal, "inspect");
  }

  async validate(
    filePath: string,
    mode: "strict" | "compat",
    options: { signal?: AbortSignal } = {},
  ): Promise<ValidateOutput> {
    const flag = mode === "compat" ? "--compat" : "--strict";
    const run = await this.runChecked(["validate", flag, "--json", "--", filePath], "validate", options);
    const parsed = parseJsonOutput(run.stdout);
    if (run.exitCode === 0) {
      if (!parsed.data || parsed.data.valid !== true) {
        throw new AppError("E_ADAPTER_ERROR", "moon-warc validate exited 0 but did not report valid=true in JSON output.", {
          source: "cli",
          details: { exit_code: 0, stderr_tail: sanitizeStderrTail(run.stderr, 512) },
        });
      }
      return parsed.data as unknown as ValidateOutput;
    }
    if (run.exitCode === 1 && parsed.data && parsed.data.valid === false) {
      return parsed.data as unknown as ValidateOutput;
    }
    if (run.exitCode === 1) {
      const message = stdoutErrorEnvelope(parsed.data);
      if (message) {
        throw classifyCliError(message, "validate", run.exitCode, run.signal);
      }
    }
    throw classifyStderr(run.stderr, run.exitCode, run.signal, "validate");
  }

  async index(
    filePath: string,
    outPath: string,
    archiveId: string,
    options: { signal?: AbortSignal } = {},
  ): Promise<IndexOutput> {
    const run = await this.runChecked(
      ["index", "--format", "jsonl", "--archive-id", archiveId, "-o", outPath, "--", filePath],
      "index",
      options,
    );
    if (run.exitCode !== 0) {
      if (run.exitCode === 1) {
        const parsed = parseJsonOutput(run.stdout);
        const message = stdoutErrorEnvelope(parsed.data);
        if (message) {
          throw classifyCliError(message, "index", run.exitCode, run.signal);
        }
      }
      throw classifyStderr(run.stderr, run.exitCode, run.signal, "index");
    }
    let raw: string;
    try {
      raw = readFileSync(outPath, "utf8");
    } catch {
      throw new AppError("E_ADAPTER_ERROR", "moon-warc index exited 0 but did not write the JSONL output file.", {
        source: "cli",
        details: { exit_code: 0, stderr_tail: sanitizeStderrTail(run.stderr, 512) },
      });
    }
    return { records: parseIndexJsonl(raw), raw };
  }

  async snapshot(request: SnapshotRequest, options: { signal?: AbortSignal; timeoutMs?: number } = {}): Promise<SnapshotOutput> {
    const args = ["snapshot", "--json"];
    if (request.snapshotId) {
      args.push("--snapshot-id", request.snapshotId);
      if (request.archiveId) {
        args.push("--archive-id", request.archiveId);
      }
    } else if (request.url) {
      args.push("--url", request.url);
      if (request.timestamp) {
        args.push("--timestamp", request.timestamp);
      }
    }
    if (request.maxBodyBytes !== undefined) {
      args.push("--max-body-bytes", String(request.maxBodyBytes));
    }
    if (request.bodyEncoding !== undefined) {
      args.push("--body-encoding", request.bodyEncoding);
    }
    if (request.includeBody === false) {
      args.push("--no-body");
    }
    args.push("--", request.path);
    const run = await this.runChecked(args, "snapshot", options);
    const parsed = parseJsonOutput(run.stdout);
    if (run.exitCode === 0) {
      if (!parsed.data) {
        throw new AppError("E_ADAPTER_ERROR", "moon-warc snapshot exited 0 but produced no JSON object on stdout.", {
          source: "cli",
          details: { exit_code: 0, stderr_tail: sanitizeStderrTail(run.stderr, 512) },
        });
      }
      return parsed.data as unknown as SnapshotOutput;
    }
    if (run.exitCode === 2 && /unknown command/i.test(run.stderr)) {
      throw new AppError("E_NOT_IMPLEMENTED", "The installed moon-warc CLI does not provide the snapshot subcommand.", {
        details: { capability: "snapshot", adapter: "cli" },
        hint: "Upgrade the moon-warc CLI to a v0.9 build with the snapshot subcommand.",
      });
    }
    if (run.exitCode === 1) {
      const message = stdoutErrorEnvelope(parsed.data);
      if (message) {
        throw classifyCliError(message, "snapshot", run.exitCode, run.signal);
      }
    }
    throw classifyStderr(run.stderr, run.exitCode, run.signal, "snapshot");
  }

  private corpusFailure(
    run: AdapterRunResult,
    command: string,
    parsed: { data: Record<string, unknown> | null },
  ): never {
    if (run.exitCode === 2 && /unknown command/i.test(run.stderr)) {
      throw new AppError("E_NOT_IMPLEMENTED", `The installed moon-warc CLI does not provide the ${command} subcommand.`, {
        details: { capability: command, adapter: "cli" },
        hint: `Upgrade the moon-warc CLI to a v0.9 build with the ${command} subcommand.`,
      });
    }
    if (run.exitCode === 2) {
      const raw = sanitizeMessage(sanitizeHostPaths(run.stderr), 512);
      const lower = raw.toLowerCase();
      if (/no such file or directory|failed to stat|enoent/.test(lower)) {
        throw new AppError("E_PATH_NOT_FOUND", raw || `moon-warc ${command} could not find the file.`, {
          source: "cli",
        });
      }
      if (/permission denied|access is denied|eacces|eperm/.test(lower)) {
        throw new AppError("E_FORBIDDEN", raw || `moon-warc ${command} permission denied.`, {
          source: "cli",
          details: { reason: "permission_denied" },
        });
      }
      throw new AppError("E_ADAPTER_ERROR", raw || `moon-warc ${command} usage error.`, {
        source: "cli",
        details: { exit_code: run.exitCode, stderr_tail: sanitizeStderrTail(run.stderr, 512) },
      });
    }
    if (run.exitCode === 1) {
      const message = stdoutErrorEnvelope(parsed.data);
      if (message) {
        throw classifyCliError(message, command, run.exitCode, run.signal);
      }
    }
    throw classifyStderr(run.stderr, run.exitCode, run.signal, command);
  }

  async extract(request: ExtractRequest, options: { signal?: AbortSignal } = {}): Promise<ExtractOutput> {
    const args = [
      "extract",
      "--json",
      "--dedup",
      request.dedup,
      "--min-chars",
      String(request.minChars),
      "--max-chars",
      String(request.maxChars),
      "--max-docs",
      String(request.maxDocs),
      "--max-body-bytes",
      String(request.maxBodyBytes),
      "--artifact-format",
      request.artifactFormat,
      "-o",
      request.outputPath,
    ];
    if (request.urlPrefix !== undefined) {
      args.push("--url-prefix", request.urlPrefix);
    }
    if (request.from !== undefined) {
      args.push("--from", request.from);
    }
    if (request.to !== undefined) {
      args.push("--to", request.to);
    }
    if (request.mime !== undefined) {
      args.push("--mime", request.mime);
    }
    if (request.statusMin !== undefined) {
      args.push("--status-min", String(request.statusMin));
    }
    if (request.statusMax !== undefined) {
      args.push("--status-max", String(request.statusMax));
    }
    if (request.allowedLanguages && request.allowedLanguages.length > 0) {
      args.push("--allowed-languages", request.allowedLanguages.join(","));
    }
    args.push("--", request.path);
    const run = await this.runChecked(args, "extract", options);
    const parsed = parseJsonOutput(run.stdout);
    if (run.exitCode === 0) {
      if (!parsed.data) {
        throw new AppError("E_ADAPTER_ERROR", "moon-warc extract exited 0 but produced no JSON object on stdout.", {
          source: "cli",
          details: { exit_code: 0, stderr_tail: sanitizeStderrTail(run.stderr, 512) },
        });
      }
      return parsed.data as unknown as ExtractOutput;
    }
    this.corpusFailure(run, "extract", parsed);
  }

  async dedup(request: DedupRequest, options: { signal?: AbortSignal } = {}): Promise<DedupOutput> {
    const args = [
      "dedup",
      "--json",
      "--method",
      request.method,
      "--simhash-max-hamming",
      String(request.simhashMaxHamming),
      "--minhash-threshold",
      String(request.minhashThreshold),
      "--keep",
      request.keep,
      "--preview-clusters",
      String(request.previewClusters),
      "--max-documents",
      String(request.maxDocuments),
      "-o",
      request.outputPath,
      "--report",
      request.reportPath,
      "--",
      request.path,
    ];
    const run = await this.runChecked(args, "dedup", options);
    const parsed = parseJsonOutput(run.stdout);
    if (run.exitCode === 0) {
      if (!parsed.data) {
        throw new AppError("E_ADAPTER_ERROR", "moon-warc dedup exited 0 but produced no JSON object on stdout.", {
          source: "cli",
          details: { exit_code: 0, stderr_tail: sanitizeStderrTail(run.stderr, 512) },
        });
      }
      return parsed.data as unknown as DedupOutput;
    }
    this.corpusFailure(run, "dedup", parsed);
  }

  async quality(request: QualityRequest, options: { signal?: AbortSignal } = {}): Promise<QualityOutput> {
    const args = [
      "quality",
      "--json",
      "--preview-examples",
      String(request.previewExamples),
      "--max-documents",
      String(request.maxDocuments),
    ];
    if (request.reportPath !== undefined) {
      args.push("-o", request.reportPath);
    }
    args.push("--", request.path);
    const run = await this.runChecked(args, "quality", options);
    const parsed = parseJsonOutput(run.stdout);
    if (run.exitCode === 0) {
      if (!parsed.data) {
        throw new AppError("E_ADAPTER_ERROR", "moon-warc quality exited 0 but produced no JSON object on stdout.", {
          source: "cli",
          details: { exit_code: 0, stderr_tail: sanitizeStderrTail(run.stderr, 512) },
        });
      }
      return parsed.data as unknown as QualityOutput;
    }
    this.corpusFailure(run, "quality", parsed);
  }

  async export(request: ExportRequest, options: { signal?: AbortSignal } = {}): Promise<ExportOutput> {
    const args = [
      "export",
      "--json",
      "--format",
      request.format,
      "-o",
      request.outputPath,
      "--manifest",
      request.manifestPath,
      "--name",
      request.name,
      "--max-documents",
      String(request.maxDocuments),
      "--max-bytes",
      String(request.maxBytes),
    ];
    if (request.fields && request.fields.length > 0) {
      args.push("--fields", request.fields.join(","));
    }
    args.push(request.includeProvenance ? "--include-provenance" : "--no-provenance");
    if (request.splitBytes !== undefined && request.splitBytes !== null) {
      args.push("--split-bytes", String(request.splitBytes));
    }
    if (request.archiveId) {
      args.push("--archive-id", request.archiveId);
    }
    if (request.archiveSha256) {
      args.push("--archive-sha256", request.archiveSha256);
    }
    if (request.corpusArtifactId) {
      args.push("--corpus-artifact-id", request.corpusArtifactId);
    }
    args.push("--", request.path);
    const run = await this.runChecked(args, "export", options);
    const parsed = parseJsonOutput(run.stdout);
    if (run.exitCode === 0) {
      if (!parsed.data) {
        throw new AppError("E_ADAPTER_ERROR", "moon-warc export exited 0 but produced no JSON object on stdout.", {
          source: "cli",
          details: { exit_code: 0, stderr_tail: sanitizeStderrTail(run.stderr, 512) },
        });
      }
      return parsed.data as unknown as ExportOutput;
    }
    this.corpusFailure(run, "export", parsed);
  }

  killAll(): void {
    for (const child of this.active) {
      this.killTree(child, "SIGKILL");
    }
    this.active.clear();
  }

  private killTree(child: ChildProcess, signal: NodeJS.Signals): void {
    const pid = child.pid;
    if (pid !== undefined && process.platform !== "win32") {
      try {
        process.kill(-pid, signal);
        return;
      } catch {
        // Fall through to killing the direct child.
      }
    }
    try {
      child.kill(signal);
    } catch {
      // Process already exited.
    }
  }
}
