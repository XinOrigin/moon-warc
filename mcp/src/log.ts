import { appendFileSync, mkdirSync, readdirSync, unlinkSync } from "node:fs";
import path from "node:path";

export const LOG_LEVELS = ["debug", "info", "warn", "error", "silent"] as const;
export type LogLevel = (typeof LOG_LEVELS)[number];

const LEVEL_WEIGHT: Record<LogLevel, number> = {
  debug: 10,
  info: 20,
  warn: 30,
  error: 40,
  silent: 99,
};

export const DEFAULT_LOG_RETENTION_DAYS = 14;

export interface LoggerOptions {
  logsDir?: string;
  retentionDays?: number;
}

export function isLogLevel(value: string | undefined): value is LogLevel {
  return value !== undefined && (LOG_LEVELS as readonly string[]).includes(value);
}

function formatValue(value: unknown): string {
  if (typeof value === "string") {
    return /^[A-Za-z0-9_./:@+-]+$/.test(value) ? value : JSON.stringify(value);
  }
  if (typeof value === "number" || typeof value === "boolean" || typeof value === "bigint") {
    return String(value);
  }
  if (value === null || value === undefined) {
    return String(value);
  }
  if (value instanceof Error) {
    return formatValue(value.message);
  }
  try {
    return JSON.stringify(jsonSafe(value));
  } catch {
    return Object.prototype.toString.call(value);
  }
}

function jsonSafe(value: unknown, depth = 0): unknown {
  if (typeof value === "bigint") {
    return value.toString();
  }
  if (value instanceof Error) {
    return value.message;
  }
  if (depth >= 8) {
    return value !== null && typeof value === "object" ? Object.prototype.toString.call(value) : String(value);
  }
  if (Array.isArray(value)) {
    return value.map((entry) => jsonSafe(entry, depth + 1));
  }
  if (value !== null && typeof value === "object") {
    const out: Record<string, unknown> = {};
    for (const [key, entry] of Object.entries(value as Record<string, unknown>)) {
      if (entry === undefined) {
        continue;
      }
      out[key] = jsonSafe(entry, depth + 1);
    }
    return out;
  }
  return value;
}

export class Logger {
  private readonly threshold: number;
  private readonly logsDir: string | null;
  private readonly retentionDays: number;
  private lastCleanupDay: string | null = null;

  constructor(level: LogLevel = "info", options: LoggerOptions = {}) {
    this.threshold = LEVEL_WEIGHT[level];
    this.logsDir = options.logsDir ? options.logsDir : null;
    this.retentionDays = Math.max(1, Math.trunc(options.retentionDays ?? DEFAULT_LOG_RETENTION_DAYS));
  }

  private write(level: Exclude<LogLevel, "silent">, message: string, fields?: Record<string, unknown>): void {
    if (LEVEL_WEIGHT[level] < this.threshold) {
      return;
    }
    const parts = ["[moon-warc-mcp]", `${level.toUpperCase()}`, message];
    if (fields) {
      for (const [key, value] of Object.entries(fields)) {
        if (value === undefined) {
          continue;
        }
        parts.push(`${key}=${formatValue(value)}`);
      }
    }
    process.stderr.write(`${parts.join(" ")}\n`);
    this.writeJsonl(level, message, fields);
  }

  private writeJsonl(level: Exclude<LogLevel, "silent">, message: string, fields?: Record<string, unknown>): void {
    if (this.logsDir === null) {
      return;
    }
    try {
      const now = new Date();
      const day = now.toISOString().slice(0, 10);
      mkdirSync(this.logsDir, { recursive: true, mode: 0o700 });
      const entry: Record<string, unknown> = {
        timestamp: now.toISOString(),
        level,
        message,
      };
      if (fields) {
        const clean: Record<string, unknown> = {};
        for (const [key, value] of Object.entries(fields)) {
          if (value === undefined) {
            continue;
          }
          clean[key] = jsonSafe(value);
        }
        if (Object.keys(clean).length > 0) {
          entry.fields = clean;
        }
      }
      const filePath = path.join(this.logsDir, `mcp-${day}.jsonl`);
      appendFileSync(filePath, `${JSON.stringify(entry)}\n`, { mode: 0o600 });
      this.cleanupOldLogs(now, day);
    } catch {
      // Logging must never crash the server.
    }
  }

  private cleanupOldLogs(now: Date, day: string): void {
    if (this.lastCleanupDay === day || this.logsDir === null) {
      return;
    }
    this.lastCleanupDay = day;
    const cutoff = now.getTime() - this.retentionDays * 86_400_000;
    let entries: string[];
    try {
      entries = readdirSync(this.logsDir);
    } catch {
      return;
    }
    for (const name of entries) {
      const match = /^mcp-(\d{4}-\d{2}-\d{2})\.jsonl$/.exec(name);
      if (!match) {
        continue;
      }
      const fileTime = Date.parse(`${match[1]}T00:00:00.000Z`);
      if (!Number.isFinite(fileTime) || fileTime >= cutoff) {
        continue;
      }
      try {
        unlinkSync(path.join(this.logsDir, name));
      } catch {
        // Best-effort retention cleanup.
      }
    }
  }

  debug(message: string, fields?: Record<string, unknown>): void {
    this.write("debug", message, fields);
  }

  info(message: string, fields?: Record<string, unknown>): void {
    this.write("info", message, fields);
  }

  warn(message: string, fields?: Record<string, unknown>): void {
    this.write("warn", message, fields);
  }

  error(message: string, fields?: Record<string, unknown>): void {
    this.write("error", message, fields);
  }
}
