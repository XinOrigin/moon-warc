import { readFileSync } from "node:fs";
import path from "node:path";
import { fileURLToPath } from "node:url";
import { isLogLevel, type LogLevel } from "./log.js";

export type EngineMode = "auto" | "binary" | "moon-run";

export interface ServerConfig {
  serverVersion: string;
  rootDir: string;
  engineMode: EngineMode;
  binaryPath: string | null;
  timeoutMs: number;
  maxOutputBytes: number;
  maxStderrBytes: number;
  logLevel: LogLevel;
  warnings: string[];
}

export const DEFAULT_TIMEOUT_MS = 30_000;
export const DEFAULT_MAX_OUTPUT_BYTES = 4 * 1024 * 1024;
export const DEFAULT_MAX_STDERR_BYTES = 1024 * 1024;

function readServerVersion(): string {
  try {
    const pkgUrl = new URL("../package.json", import.meta.url);
    const raw = readFileSync(fileURLToPath(pkgUrl), "utf8");
    const parsed = JSON.parse(raw) as { version?: unknown };
    if (typeof parsed.version === "string" && parsed.version.length > 0) {
      return parsed.version;
    }
  } catch {
    // Fall through to the hard-coded fallback.
  }
  return "0.1.0";
}

function parsePositiveInt(
  env: NodeJS.ProcessEnv,
  name: string,
  fallback: number,
  warnings: string[],
): number {
  const raw = env[name];
  if (raw === undefined || raw.trim() === "") {
    return fallback;
  }
  const value = Number(raw);
  if (!Number.isSafeInteger(value) || value < 1) {
    warnings.push(`${name}=${JSON.stringify(raw)} is not a positive integer; using default ${fallback}`);
    return fallback;
  }
  return value;
}

function parseEngineMode(env: NodeJS.ProcessEnv, warnings: string[]): EngineMode {
  const raw = env.MOON_WARC_ENGINE?.trim().toLowerCase();
  if (raw === undefined || raw === "" || raw === "auto") {
    return "auto";
  }
  if (raw === "binary" || raw === "moon-run") {
    return raw;
  }
  warnings.push(`MOON_WARC_ENGINE=${JSON.stringify(env.MOON_WARC_ENGINE)} is not auto|binary|moon-run; using auto`);
  return "auto";
}

export function loadConfig(env: NodeJS.ProcessEnv = process.env): ServerConfig {
  const warnings: string[] = [];
  const defaultRoot = path.resolve(fileURLToPath(new URL("../..", import.meta.url)));
  const rootDir = env.MOON_WARC_ROOT?.trim() ? path.resolve(env.MOON_WARC_ROOT) : defaultRoot;
  const binaryPath = env.MOON_WARC_BIN?.trim() ? path.resolve(env.MOON_WARC_BIN) : null;
  const logLevelRaw = env.MOON_WARC_MCP_LOG_LEVEL?.trim().toLowerCase();
  let logLevel: LogLevel = "info";
  if (logLevelRaw !== undefined && logLevelRaw !== "") {
    if (isLogLevel(logLevelRaw)) {
      logLevel = logLevelRaw;
    } else {
      warnings.push(`MOON_WARC_MCP_LOG_LEVEL=${JSON.stringify(env.MOON_WARC_MCP_LOG_LEVEL)} is not debug|info|warn|error|silent; using info`);
    }
  }
  return {
    serverVersion: readServerVersion(),
    rootDir,
    engineMode: parseEngineMode(env, warnings),
    binaryPath,
    timeoutMs: parsePositiveInt(env, "MOON_WARC_MCP_TIMEOUT_MS", DEFAULT_TIMEOUT_MS, warnings),
    maxOutputBytes: parsePositiveInt(env, "MOON_WARC_MCP_MAX_OUTPUT_BYTES", DEFAULT_MAX_OUTPUT_BYTES, warnings),
    maxStderrBytes: parsePositiveInt(env, "MOON_WARC_MCP_MAX_STDERR_BYTES", DEFAULT_MAX_STDERR_BYTES, warnings),
    logLevel,
    warnings,
  };
}
