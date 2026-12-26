import { sha256Prefixed } from "./ids.js";

export const CONTROL_FIELDS = new Set(["idempotency_key", "async", "wait_seconds", "resume"]);

function serializeCanonical(value: unknown): string | undefined {
  if (value === null || typeof value !== "object") {
    return JSON.stringify(value);
  }
  if (Array.isArray(value)) {
    const items = Array.from(value, (item) => serializeCanonical(item) ?? "null");
    return `[${items.join(",")}]`;
  }
  const record = value as Record<string, unknown>;
  const entries: string[] = [];
  for (const key of Object.keys(record).sort()) {
    const serialized = serializeCanonical(record[key]);
    if (serialized === undefined) {
      continue;
    }
    entries.push(`${JSON.stringify(key)}:${serialized}`);
  }
  return `{${entries.join(",")}}`;
}

export function canonicalJson(value: unknown): string {
  return serializeCanonical(value) ?? "null";
}

export function stripControlFields(args: Record<string, unknown>): Record<string, unknown> {
  const semantic: Record<string, unknown> = Object.create(null);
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
