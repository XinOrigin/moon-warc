import { readFileSync, realpathSync } from "node:fs";
import { homedir } from "node:os";
import path from "node:path";
import { fileURLToPath } from "node:url";
import { isLogLevel, type LogLevel } from "./log.js";
import { TENANT_ID_PATTERN } from "./ids.js";

export type EngineMode = "auto" | "binary" | "moon-run";
export type AdapterKind = "cli" | "native";
export type Scope = "read" | "write" | "run" | "cancel" | "admin";
export type TransportKind = "stdio" | "http";

export interface ServerConfig {
  serverVersion: string;
  engineVersion: string;
  rootDir: string;
  homeDir: string;
  roots: string[];
  engineMode: EngineMode;
  adapter: AdapterKind;
  binaryPath: string | null;
  timeoutMs: number;
  maxOutputBytes: number;
  maxStderrBytes: number;
  maxArchiveBytes: number;
  maxRecords: number;
  maxInlineBytes: number;
  maxBodyPreviewBytes: number;
  maxSnapshotBodyBytes: number;
  maxCompareBodyBytes: number;
  maxDiffBytes: number;
  maxDiagnostics: number;
  maxSearchLimit: number;
  maxMetadataKeys: number;
  maxTitleChars: number;
  maxArtifactBytes: number;
  maxJobSeconds: number;
  workers: number;
  maxConcurrentPerAgent: number;
  maxConcurrentPerTenant: number;
  jobLeaseSeconds: number;
  jobHeartbeatSeconds: number;
  jobPollMs: number;
  reaperIntervalMs: number;
  tenantQuotaBytes: number;
  agentQuotaBytes: number;
  maxUrlFetchBytes: number;
  urlFetchTimeoutMs: number;
  maxRedirects: number;
  testAllowOrigin: string | null;
  tenantId: string;
  agentId: string;
  scopes: Scope[];
  sourceCommit: string | null;
  logLevel: LogLevel;
  transport: TransportKind;
  httpHost: string;
  httpPort: number;
  httpPublicHosts: string[];
  httpAllowedOrigins: string[];
  httpTrustedProxy: boolean;
  httpAllowInsecureBind: boolean;
  httpToken: string | null;
  rateLimitRpm: number;
  jobSubmitRpm: number;
  maxRequestBodyBytes: number;
  warnings: string[];
}

export const DEFAULT_TIMEOUT_MS = 120_000;
export const DEFAULT_MAX_OUTPUT_BYTES = 16 * 1024 * 1024;
export const DEFAULT_MAX_STDERR_BYTES = 1024 * 1024;
export const DEFAULT_MAX_ARCHIVE_BYTES = 2 * 1024 * 1024 * 1024;
export const DEFAULT_MAX_RECORDS = 2_000_000;
export const DEFAULT_MAX_INLINE_BYTES = 262_144;
export const DEFAULT_MAX_BODY_PREVIEW_BYTES = 262_144;
export const DEFAULT_MAX_SNAPSHOT_BODY_BYTES = 64 * 1024 * 1024;
export const DEFAULT_MAX_COMPARE_BODY_BYTES = 8 * 1024 * 1024;
export const DEFAULT_MAX_DIFF_BYTES = 131_072;
export const DEFAULT_MAX_DIAGNOSTICS = 1_000;
export const DEFAULT_MAX_SEARCH_LIMIT = 500;
export const DEFAULT_MAX_METADATA_KEYS = 32;
export const DEFAULT_MAX_TITLE_CHARS = 256;
export const DEFAULT_MAX_ARTIFACT_BYTES = 1024 * 1024 * 1024;
export const DEFAULT_MAX_JOB_SECONDS = 900;
export const DEFAULT_WORKERS = 2;
export const DEFAULT_MAX_CONCURRENT_PER_AGENT = 2;
export const DEFAULT_MAX_CONCURRENT_PER_TENANT = 4;
export const DEFAULT_JOB_LEASE_SECONDS = 90;
export const DEFAULT_JOB_HEARTBEAT_SECONDS = 15;
export const DEFAULT_JOB_POLL_MS = 250;
export const DEFAULT_REAPER_INTERVAL_MS = 30_000;
export const DEFAULT_TENANT_QUOTA_BYTES = 10 * 1024 * 1024 * 1024;
export const DEFAULT_AGENT_QUOTA_BYTES = 4 * 1024 * 1024 * 1024;
export const DEFAULT_MAX_URL_FETCH_BYTES = 2 * 1024 * 1024 * 1024;
export const DEFAULT_URL_FETCH_TIMEOUT_MS = 300_000;
export const DEFAULT_MAX_REDIRECTS = 5;
export const DEFAULT_HTTP_HOST = "127.0.0.1";
export const DEFAULT_HTTP_PORT = 8787;
export const DEFAULT_RATE_LIMIT_RPM = 120;
export const MAX_RATE_LIMIT_RPM = 600;
export const DEFAULT_JOB_SUBMIT_RPM = 20;
export const MAX_JOB_SUBMIT_RPM = 120;
export const DEFAULT_MAX_REQUEST_BODY_BYTES = 1024 * 1024;

const ALL_SCOPES: Scope[] = ["read", "write", "run", "cancel"];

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
  return "0.9.0";
}

function parsePositiveInt(
  env: NodeJS.ProcessEnv,
  name: string,
  fallback: number,
  warnings: string[],
  hardCap?: number,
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
  if (hardCap !== undefined && value > hardCap) {
    warnings.push(`${name}=${value} exceeds hard cap ${hardCap}; using ${hardCap}`);
    return hardCap;
  }
  return value;
}

function parseTransport(env: NodeJS.ProcessEnv, warnings: string[]): TransportKind {
  const raw = env.MOON_WARC_TRANSPORT?.trim().toLowerCase();
  if (raw === undefined || raw === "" || raw === "stdio") {
    return "stdio";
  }
  if (raw === "http") {
    return "http";
  }
  warnings.push(`MOON_WARC_TRANSPORT=${JSON.stringify(env.MOON_WARC_TRANSPORT)} is not stdio|http; using stdio`);
  return "stdio";
}

function parsePort(env: NodeJS.ProcessEnv, warnings: string[]): number {
  const raw = env.MOON_WARC_HTTP_PORT?.trim();
  if (raw === undefined || raw === "") {
    return DEFAULT_HTTP_PORT;
  }
  const value = Number(raw);
  if (!Number.isSafeInteger(value) || value < 0 || value > 65535) {
    warnings.push(`MOON_WARC_HTTP_PORT=${JSON.stringify(raw)} is not a port number; using ${DEFAULT_HTTP_PORT}`);
    return DEFAULT_HTTP_PORT;
  }
  return value;
}

function parseList(env: NodeJS.ProcessEnv, name: string): string[] {
  const raw = env[name]?.trim();
  if (raw === undefined || raw === "") {
    return [];
  }
  const seen: string[] = [];
  for (const entry of raw.split(",").map((item) => item.trim()).filter(Boolean)) {
    if (!seen.includes(entry)) {
      seen.push(entry);
    }
  }
  return seen;
}

function parseBool(env: NodeJS.ProcessEnv, name: string): boolean {
  const raw = env[name]?.trim().toLowerCase();
  return raw === "1" || raw === "true" || raw === "yes";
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

function parseAdapter(env: NodeJS.ProcessEnv, warnings: string[]): AdapterKind {
  const raw = env.MOON_WARC_ADAPTER?.trim().toLowerCase();
  if (raw === undefined || raw === "" || raw === "cli") {
    return "cli";
  }
  if (raw === "native") {
    warnings.push("MOON_WARC_ADAPTER=native is not implemented in v0.9; using cli");
    return "cli";
  }
  warnings.push(`MOON_WARC_ADAPTER=${JSON.stringify(env.MOON_WARC_ADAPTER)} is not cli|native; using cli`);
  return "cli";
}

function canonicalRoot(candidate: string): string {
  const resolved = path.resolve(candidate);
  try {
    return realpathSync(resolved);
  } catch {
    return resolved;
  }
}

function parseRoots(env: NodeJS.ProcessEnv, rootDir: string, warnings: string[]): string[] {
  const raw = env.MOON_WARC_ROOTS?.trim();
  const candidates =
    raw !== undefined && raw !== ""
      ? raw.split(path.delimiter).map((entry) => entry.trim()).filter((entry) => entry.length > 0)
      : [process.cwd(), rootDir];
  if (candidates.length === 0) {
    warnings.push("MOON_WARC_ROOTS is empty; using the server working directory");
    return [canonicalRoot(process.cwd())];
  }
  const roots: string[] = [];
  for (const candidate of candidates) {
    const canonical = canonicalRoot(candidate);
    if (!roots.includes(canonical)) {
      roots.push(canonical);
    }
  }
  return roots;
}

function parseIdentity(
  env: NodeJS.ProcessEnv,
  name: string,
  fallback: string,
  warnings: string[],
): string {
  const raw = env[name]?.trim();
  if (raw === undefined || raw === "") {
    return fallback;
  }
  if (!TENANT_ID_PATTERN.test(raw)) {
    warnings.push(`${name}=${JSON.stringify(raw)} does not match ^[a-z0-9][a-z0-9_-]{1,63}$; using ${fallback}`);
    return fallback;
  }
  return raw;
}

function parseScopes(env: NodeJS.ProcessEnv, warnings: string[]): Scope[] {
  const raw = env.MOON_WARC_SCOPES?.trim();
  if (raw === undefined || raw === "") {
    return [...ALL_SCOPES];
  }
  const allowed: Scope[] = ["read", "write", "run", "cancel", "admin"];
  const scopes: Scope[] = [];
  for (const entry of raw.split(",").map((item) => item.trim()).filter(Boolean)) {
    if (!(allowed as string[]).includes(entry)) {
      warnings.push(`MOON_WARC_SCOPES contains unknown scope ${JSON.stringify(entry)}; ignoring it`);
      continue;
    }
    if (!scopes.includes(entry as Scope)) {
      scopes.push(entry as Scope);
    }
  }
  if (scopes.length === 0) {
    warnings.push("MOON_WARC_SCOPES has no valid scopes; using read,write,run,cancel");
    return [...ALL_SCOPES];
  }
  return scopes;
}

export function loadConfig(env: NodeJS.ProcessEnv = process.env): ServerConfig {
  const warnings: string[] = [];
  const defaultRoot = path.resolve(fileURLToPath(new URL("../..", import.meta.url)));
  const rootDir = env.MOON_WARC_ROOT?.trim() ? path.resolve(env.MOON_WARC_ROOT) : defaultRoot;
  const homeRaw = env.MOON_WARC_HOME?.trim();
  const homeDir = homeRaw ? path.resolve(homeRaw) : path.join(homedir(), ".moon-warc");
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
  const serverVersion = readServerVersion();
  const sourceCommit = env.MOON_WARC_SOURCE_COMMIT?.trim() || null;
  return {
    serverVersion,
    engineVersion: serverVersion,
    rootDir,
    homeDir,
    roots: parseRoots(env, rootDir, warnings),
    engineMode: parseEngineMode(env, warnings),
    adapter: parseAdapter(env, warnings),
    binaryPath,
    timeoutMs: parsePositiveInt(env, "MOON_WARC_MCP_TIMEOUT_MS", DEFAULT_TIMEOUT_MS, warnings),
    maxOutputBytes: parsePositiveInt(env, "MOON_WARC_MCP_MAX_OUTPUT_BYTES", DEFAULT_MAX_OUTPUT_BYTES, warnings),
    maxStderrBytes: parsePositiveInt(env, "MOON_WARC_MCP_MAX_STDERR_BYTES", DEFAULT_MAX_STDERR_BYTES, warnings),
    maxArchiveBytes: parsePositiveInt(
      env,
      "MOON_WARC_MCP_MAX_ARCHIVE_BYTES",
      DEFAULT_MAX_ARCHIVE_BYTES,
      warnings,
      DEFAULT_MAX_ARCHIVE_BYTES,
    ),
    maxRecords: parsePositiveInt(env, "MOON_WARC_MCP_MAX_RECORDS", DEFAULT_MAX_RECORDS, warnings, DEFAULT_MAX_RECORDS),
    maxInlineBytes: DEFAULT_MAX_INLINE_BYTES,
    maxBodyPreviewBytes: DEFAULT_MAX_BODY_PREVIEW_BYTES,
    maxSnapshotBodyBytes: DEFAULT_MAX_SNAPSHOT_BODY_BYTES,
    maxCompareBodyBytes: DEFAULT_MAX_COMPARE_BODY_BYTES,
    maxDiffBytes: DEFAULT_MAX_DIFF_BYTES,
    maxDiagnostics: DEFAULT_MAX_DIAGNOSTICS,
    maxSearchLimit: DEFAULT_MAX_SEARCH_LIMIT,
    maxMetadataKeys: DEFAULT_MAX_METADATA_KEYS,
    maxTitleChars: DEFAULT_MAX_TITLE_CHARS,
    maxArtifactBytes: DEFAULT_MAX_ARTIFACT_BYTES,
    maxJobSeconds: parsePositiveInt(env, "MOON_WARC_MAX_JOB_SECONDS", DEFAULT_MAX_JOB_SECONDS, warnings, DEFAULT_MAX_JOB_SECONDS),
    workers: parsePositiveInt(env, "MOON_WARC_WORKERS", DEFAULT_WORKERS, warnings, 8),
    maxConcurrentPerAgent: parsePositiveInt(
      env,
      "MOON_WARC_MAX_CONCURRENT_JOBS_PER_AGENT",
      DEFAULT_MAX_CONCURRENT_PER_AGENT,
      warnings,
      8,
    ),
    maxConcurrentPerTenant: parsePositiveInt(
      env,
      "MOON_WARC_MAX_CONCURRENT_JOBS_PER_TENANT",
      DEFAULT_MAX_CONCURRENT_PER_TENANT,
      warnings,
      16,
    ),
    jobLeaseSeconds: parsePositiveInt(
      env,
      "MOON_WARC_JOB_LEASE_SECONDS",
      DEFAULT_JOB_LEASE_SECONDS,
      warnings,
      DEFAULT_JOB_LEASE_SECONDS,
    ),
    jobHeartbeatSeconds: parsePositiveInt(
      env,
      "MOON_WARC_JOB_HEARTBEAT_SECONDS",
      DEFAULT_JOB_HEARTBEAT_SECONDS,
      warnings,
      DEFAULT_JOB_HEARTBEAT_SECONDS,
    ),
    jobPollMs: parsePositiveInt(env, "MOON_WARC_JOB_POLL_MS", DEFAULT_JOB_POLL_MS, warnings, 5000),
    reaperIntervalMs: parsePositiveInt(
      env,
      "MOON_WARC_REAPER_INTERVAL_MS",
      DEFAULT_REAPER_INTERVAL_MS,
      warnings,
      3_600_000,
    ),
    tenantQuotaBytes: parsePositiveInt(
      env,
      "MOON_WARC_TENANT_QUOTA_BYTES",
      DEFAULT_TENANT_QUOTA_BYTES,
      warnings,
    ),
    agentQuotaBytes: parsePositiveInt(
      env,
      "MOON_WARC_AGENT_QUOTA_BYTES",
      DEFAULT_AGENT_QUOTA_BYTES,
      warnings,
    ),
    maxUrlFetchBytes: parsePositiveInt(
      env,
      "MOON_WARC_MCP_MAX_URL_FETCH_BYTES",
      DEFAULT_MAX_URL_FETCH_BYTES,
      warnings,
      DEFAULT_MAX_URL_FETCH_BYTES,
    ),
    urlFetchTimeoutMs: parsePositiveInt(
      env,
      "MOON_WARC_MCP_URL_FETCH_TIMEOUT_MS",
      DEFAULT_URL_FETCH_TIMEOUT_MS,
      warnings,
      DEFAULT_URL_FETCH_TIMEOUT_MS,
    ),
    maxRedirects: parsePositiveInt(env, "MOON_WARC_MCP_MAX_REDIRECTS", DEFAULT_MAX_REDIRECTS, warnings, DEFAULT_MAX_REDIRECTS),
    testAllowOrigin: env.MOON_WARC_TEST_ALLOW_ORIGIN?.trim() || null,
    tenantId: parseIdentity(env, "MOON_WARC_TENANT_ID", "local", warnings),
    agentId: parseIdentity(env, "MOON_WARC_AGENT_ID", "local", warnings),
    scopes: parseScopes(env, warnings),
    sourceCommit,
    logLevel,
    transport: parseTransport(env, warnings),
    httpHost: env.MOON_WARC_HTTP_HOST?.trim() || DEFAULT_HTTP_HOST,
    httpPort: parsePort(env, warnings),
    httpPublicHosts: parseList(env, "MOON_WARC_HTTP_PUBLIC_HOSTS"),
    httpAllowedOrigins: parseList(env, "MOON_WARC_HTTP_ALLOWED_ORIGINS"),
    httpTrustedProxy: parseBool(env, "MOON_WARC_HTTP_TRUSTED_PROXY"),
    httpAllowInsecureBind: parseBool(env, "MOON_WARC_HTTP_ALLOW_INSECURE_BIND"),
    httpToken: env.MOON_WARC_HTTP_TOKEN?.trim() || null,
    rateLimitRpm: parsePositiveInt(env, "MOON_WARC_HTTP_RATE_LIMIT_RPM", DEFAULT_RATE_LIMIT_RPM, warnings, MAX_RATE_LIMIT_RPM),
    jobSubmitRpm: parsePositiveInt(env, "MOON_WARC_HTTP_JOB_SUBMIT_RPM", DEFAULT_JOB_SUBMIT_RPM, warnings, MAX_JOB_SUBMIT_RPM),
    maxRequestBodyBytes: parsePositiveInt(
      env,
      "MOON_WARC_HTTP_MAX_BODY_BYTES",
      DEFAULT_MAX_REQUEST_BODY_BYTES,
      warnings,
      DEFAULT_MAX_REQUEST_BODY_BYTES,
    ),
    warnings,
  };
}
