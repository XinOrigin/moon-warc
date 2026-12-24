import { sha256Prefixed } from "./ids.js";

export const CONTROL_FIELDS = new Set(["idempotency_key", "async", "wait_seconds", "resume"]);

function canonicalize(value: unknown): unknown {
  if (value === null || typeof value !== "object") {
    return value;
  }
  if (Array.isArray(value)) {
    return value.map((item) => canonicalize(item));
  }
  const record = value as Record<string, unknown>;
  const sorted: Record<string, unknown> = {};
  for (const key of Object.keys(record).sort()) {
    const entry = record[key];
    if (entry === undefined) {
      continue;
    }
    sorted[key] = canonicalize(entry);
  }
  return sorted;
}

export function canonicalJson(value: unknown): string {
  return JSON.stringify(canonicalize(value));
}

export function stripControlFields(args: Record<string, unknown>): Record<string, unknown> {
  const semantic: Record<string, unknown> = {};
  for (const [key, value] of Object.entries(args)) {
    if (CONTROL_FIELDS.has(key) || value === undefined) {
      continue;
    }
    semantic[key] = value;
  }
  return semantic;
}

export function requestHash(semanticArgs: unknown): string {
  return sha256Prefixed(canonicalJson(semanticArgs));
}
