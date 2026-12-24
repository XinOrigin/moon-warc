import { spawn, type ChildProcess } from "node:child_process";
import { accessSync, constants as fsConstants, statSync } from "node:fs";
import path from "node:path";
import { performance } from "node:perf_hooks";
import type { ServerConfig } from "./config.js";
import { EngineUnavailableError } from "./errors.js";
import type { Logger } from "./log.js";

export type ResolvedEngineMode = "binary" | "moon-run";

export interface EngineCommand {
  file: string;
  args: string[];
  cwd: string;
  mode: ResolvedEngineMode;
}

export interface EngineRunResult {
  command: EngineCommand;
  argv: string[];
  exitCode: number | null;
  signal: NodeJS.Signals | null;
  stdout: string;
  stderr: string;
  stdoutBytes: number;
  stderrBytes: number;
  durationMs: number;
  timedOut: boolean;
  outputLimitExceeded: "stdout" | "stderr" | null;
  spawnError: NodeJS.ErrnoException | null;
}

export interface EngineRunOptions {
  timeoutMs?: number;
}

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

const BINARY_CANDIDATES = [
  ["_build", "native", "release", "build", "cmd", "moon-warc", "moon-warc.exe"],
  ["_build", "native", "release", "build", "cmd", "moon-warc", "moon-warc"],
  ["_build", "native", "debug", "build", "cmd", "moon-warc", "moon-warc.exe"],
  ["_build", "native", "debug", "build", "cmd", "moon-warc", "moon-warc"],
];

const BUILD_HINT =
  "Build the CLI first (`moon build cmd/moon-warc --target native --release`), set MOON_WARC_BIN to a prebuilt binary, or install `moon` on PATH for moon-run mode.";

export class Engine {
  private resolved: EngineCommand | null = null;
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

  async resolveCommand(): Promise<EngineCommand> {
    if (this.resolved) {
      return this.resolved;
    }
    const { config, logger } = this;
    if (config.binaryPath) {
      if (!isExecutableFile(config.binaryPath)) {
        throw new EngineUnavailableError(
          `MOON_WARC_BIN is not an executable file: ${config.binaryPath}`,
          "Point MOON_WARC_BIN at the moon-warc native binary, or unset it to auto-detect.",
        );
      }
      this.resolved = {
        file: config.binaryPath,
        args: [],
        cwd: process.cwd(),
        mode: "binary",
      };
      logger.info("engine resolved", { mode: "binary", file: config.binaryPath });
      return this.resolved;
    }
    if (config.engineMode !== "moon-run") {
      for (const parts of BINARY_CANDIDATES) {
        const candidate = path.join(config.rootDir, ...parts);
        if (isExecutableFile(candidate)) {
          this.resolved = { file: candidate, args: [], cwd: process.cwd(), mode: "binary" };
          logger.info("engine resolved", { mode: "binary", file: candidate });
          return this.resolved;
        }
      }
      if (config.engineMode === "binary") {
        throw new EngineUnavailableError(
          `No prebuilt moon-warc binary found under ${config.rootDir}/_build (MOON_WARC_ENGINE=binary).`,
          BUILD_HINT,
        );
      }
    }
    const moon = findOnPath("moon", process.env);
    if (!moon) {
      throw new EngineUnavailableError(
        "moon executable not found on PATH and no prebuilt moon-warc binary is available.",
        BUILD_HINT,
      );
    }
    this.resolved = {
      file: moon,
      args: ["run", "cmd/moon-warc", "--target", "native", "--"],
      cwd: config.rootDir,
      mode: "moon-run",
    };
    logger.info("engine resolved", { mode: "moon-run", file: moon, cwd: config.rootDir });
    return this.resolved;
  }

  async version(): Promise<string | null> {
    if (this.versionCache !== undefined) {
      return this.versionCache;
    }
    try {
      const result = await this.run(["--version"], {
        timeoutMs: Math.min(this.config.timeoutMs, 15_000),
      });
      if (result.exitCode === 0 && !result.spawnError && !result.timedOut) {
        const match = /moon-warc\s+(\S+)/.exec(result.stdout);
        this.versionCache = match?.[1] ?? null;
      } else {
        this.versionCache = null;
      }
    } catch (err) {
      this.logger.warn("engine version probe failed", {
        error: err instanceof Error ? err.message : String(err),
      });
      this.versionCache = null;
    }
    return this.versionCache;
  }

  async run(cliArgs: string[], options: EngineRunOptions = {}): Promise<EngineRunResult> {
    const command = await this.resolveCommand();
    const args = [...command.args, ...cliArgs];
    const argv = [command.file, ...args];
    const timeoutMs = options.timeoutMs ?? this.config.timeoutMs;
    const maxOutputBytes = this.config.maxOutputBytes;
    const maxStderrBytes = this.config.maxStderrBytes;
    const started = performance.now();

    return new Promise<EngineRunResult>((resolve) => {
      let child: ChildProcess;
      try {
        child = spawn(command.file, args, {
          cwd: command.cwd,
          env: process.env,
          stdio: ["ignore", "pipe", "pipe"],
          detached: process.platform !== "win32",
          windowsHide: true,
        });
      } catch (err) {
        resolve({
          command,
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

      const finish = (exitCode: number | null, signal: NodeJS.Signals | null): void => {
        if (settled) {
          return;
        }
        settled = true;
        if (timer) {
          clearTimeout(timer);
        }
        this.active.delete(child);
        resolve({
          command,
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

      timer = setTimeout(() => {
        if (settled) {
          return;
        }
        timedOut = true;
        this.logger.warn("engine timed out; killing process group", {
          timeout_ms: timeoutMs,
          pid: child.pid,
        });
        this.killTree(child);
      }, timeoutMs);

      child.stdout?.on("data", (chunk: Buffer) => {
        stdoutBytes += chunk.length;
        if (outputLimitExceeded === null && stdoutBytes > maxOutputBytes) {
          outputLimitExceeded = "stdout";
          this.logger.warn("engine stdout limit exceeded; killing process group", {
            limit_bytes: maxOutputBytes,
            pid: child.pid,
          });
          this.killTree(child);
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
          this.logger.warn("engine stderr limit exceeded; killing process group", {
            limit_bytes: maxStderrBytes,
            pid: child.pid,
          });
          this.killTree(child);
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

  killAll(): void {
    for (const child of this.active) {
      this.killTree(child);
    }
    this.active.clear();
  }

  private killTree(child: ChildProcess): void {
    const pid = child.pid;
    if (pid !== undefined && process.platform !== "win32") {
      try {
        process.kill(-pid, "SIGKILL");
        return;
      } catch {
        // Fall through to killing the direct child.
      }
    }
    try {
      child.kill("SIGKILL");
    } catch {
      // Process already exited.
    }
  }
}
