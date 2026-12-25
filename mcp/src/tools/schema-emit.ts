import type { ToolName } from "../result.js";

export const JSON_SCHEMA_DIALECT = "https://json-schema.org/draft/2020-12/schema";

const TOOL_DEFAULTS: Record<ToolName, Record<string, unknown>> = {
  register_archive: { visibility: "private" },
  inspect_archive: { include_wacz: true },
  validate_archive: {
    mode: "strict",
    max_diagnostics: 200,
    include_wacz: true,
    store_report: false,
    retention: "ephemeral",
    async: false,
    wait_seconds: 30,
    resume: false,
  },
  search_snapshots: { sort: "surt_time", limit: 100 },
  get_snapshot: { include_body: true, max_body_bytes: 131072, body_encoding: "auto" },
  compare_snapshots: { mode: "auto", max_diff_bytes: 65536, context_lines: 3, ignore_whitespace: false },
  extract_content: {
    "filter.mime": "text/html",
    "filter.status_min": 200,
    "filter.status_max": 299,
    min_chars: 80,
    max_chars: 500000,
    dedup: "none",
    max_documents: 1000,
    max_body_bytes: 2097152,
    preview_documents: 10,
    artifact_format: "jsonl",
    retention: "standard",
    require_valid: false,
    async: false,
    wait_seconds: 30,
    resume: false,
  },
  analyze_corpus_quality: {
    "filter.mime": "text/html",
    "filter.status_min": 200,
    "filter.status_max": 299,
    min_chars: 80,
    max_chars: 500000,
    max_documents: 100000,
    preview_examples: 5,
    store_report: true,
    retention: "standard",
    async: false,
    wait_seconds: 30,
    resume: false,
  },
  deduplicate_corpus: {
    method: "hybrid",
    simhash_max_hamming: 3,
    minhash_threshold: 0.8,
    keep: "first",
    preview_clusters: 20,
    max_documents: 100000,
    retention: "standard",
    async: false,
    wait_seconds: 30,
    resume: false,
  },
  export_dataset: {
    format: "jsonl.gz",
    include_provenance: true,
    max_documents: 100000,
    max_bytes: 536870912,
    name: "dataset",
    retention: "standard",
    async: false,
    wait_seconds: 30,
    resume: false,
  },
  get_job_status: { wait_seconds: 0, include_result: true, include_artifacts: true },
  cancel_job: { grace_seconds: 5 },
};

type SchemaNode = Record<string, unknown>;

function isRecord(value: unknown): value is SchemaNode {
  return value !== null && typeof value === "object" && !Array.isArray(value);
}

function clone<T>(value: T): T {
  return JSON.parse(JSON.stringify(value)) as T;
}

function resolvePointer(root: SchemaNode, pointer: string): unknown {
  const parts = pointer
    .replace(/^#\//, "")
    .split("/")
    .map((part) => part.replace(/~1/g, "/").replace(/~0/g, "~"));
  let current: unknown = root;
  for (const part of parts) {
    if (Array.isArray(current)) {
      current = current[Number(part)];
    } else if (isRecord(current)) {
      current = current[part];
    } else {
      return undefined;
    }
  }
  return current;
}

function deref(root: SchemaNode, node: unknown, seen: Set<string>): unknown {
  if (Array.isArray(node)) {
    return node.map((entry) => deref(root, entry, seen));
  }
  if (!isRecord(node)) {
    return node;
  }
  if (typeof node.$ref === "string" && node.$ref.startsWith("#/")) {
    if (seen.has(node.$ref)) {
      return { type: "object" };
    }
    const target = resolvePointer(root, node.$ref);
    const nextSeen = new Set(seen);
    nextSeen.add(node.$ref);
    return deref(root, target, nextSeen);
  }
  const next: SchemaNode = {};
  for (const [key, value] of Object.entries(node)) {
    if (key === "$schema") {
      continue;
    }
    next[key] = deref(root, value, seen);
  }
  return next;
}

function mergeNullBranch(branch: SchemaNode): SchemaNode {
  const existing = branch.type;
  if (typeof existing === "string") {
    return { ...branch, type: [existing, "null"] };
  }
  if (Array.isArray(existing)) {
    return existing.includes("null") ? branch : { ...branch, type: [...existing, "null"] };
  }
  return { oneOf: [branch, { type: "null" }] };
}

function normalizeSchema(node: unknown): unknown {
  if (Array.isArray(node)) {
    return node.map(normalizeSchema);
  }
  if (!isRecord(node)) {
    return node;
  }
  const next: SchemaNode = {};
  for (const [key, value] of Object.entries(node)) {
    next[key] = normalizeSchema(value);
  }
  if (Array.isArray(next.anyOf)) {
    const branches = next.anyOf.filter(isRecord);
    const nullBranches = branches.filter((branch) => branch.type === "null");
    const otherBranches = branches.filter((branch) => branch.type !== "null");
    if (nullBranches.length === 1 && otherBranches.length === 1) {
      const merged = mergeNullBranch(otherBranches[0]!);
      delete next.anyOf;
      return merged;
    }
    next.oneOf = branches;
    delete next.anyOf;
  }
  return next;
}

function applyDefaults(node: unknown, defaults: Record<string, unknown>, prefix: string): void {
  if (!isRecord(node)) {
    return;
  }
  const properties = node.properties;
  if (isRecord(properties)) {
    for (const [name, value] of Object.entries(properties)) {
      const path = prefix === "" ? name : `${prefix}.${name}`;
      if (Object.prototype.hasOwnProperty.call(defaults, path) && isRecord(value) && value.default === undefined) {
        value.default = defaults[path];
      }
      applyDefaults(value, defaults, path);
    }
  }
  if (isRecord(node.items)) {
    applyDefaults(node.items, defaults, prefix);
  }
  for (const key of ["allOf", "anyOf", "oneOf"]) {
    if (Array.isArray(node[key])) {
      for (const entry of node[key]) {
        applyDefaults(entry, defaults, prefix);
      }
    }
  }
}

export function transformInputSchema(tool: ToolName, raw: unknown): SchemaNode {
  const root = isRecord(raw) ? clone(raw) : {};
  const inlined = deref(root, root, new Set(["#"])) as SchemaNode;
  const normalized = normalizeSchema(inlined) as SchemaNode;
  normalized.$schema = JSON_SCHEMA_DIALECT;
  const defaults = TOOL_DEFAULTS[tool];
  if (defaults) {
    applyDefaults(normalized, defaults, "");
  }
  const properties = normalized.properties;
  if (tool === "register_archive" && isRecord(properties) && isRecord(properties.source)) {
    const source = properties.source;
    if (Array.isArray(source.oneOf)) {
      source.oneOf = source.oneOf;
    }
    const metadata = properties.metadata;
    if (isRecord(metadata)) {
      metadata.maxProperties = 32;
    }
  }
  if (tool === "get_snapshot") {
    normalized.oneOf = [{ required: ["snapshot_id"] }, { required: ["url"] }];
  }
  if (tool === "analyze_corpus_quality") {
    normalized.oneOf = [{ required: ["archive_id"] }, { required: ["corpus_artifact_id"] }];
  }
  if (tool === "compare_snapshots" && isRecord(properties)) {
    for (const side of ["left", "right"]) {
      const selector = properties[side];
      if (isRecord(selector)) {
        selector.oneOf = [{ required: ["snapshot_id"] }, { required: ["url"] }];
      }
    }
  }
  if (tool === "export_dataset" && isRecord(properties) && isRecord(properties.fields)) {
    properties.fields.uniqueItems = true;
  }
  return normalized;
}

function stripNullType(schema: SchemaNode): SchemaNode {
  const copy: SchemaNode = { ...schema };
  if (Array.isArray(copy.type)) {
    const types = copy.type.filter((entry) => entry !== "null");
    copy.type = types.length === 1 ? types[0] : types;
  }
  if (Array.isArray(copy.anyOf)) {
    const branch = copy.anyOf.find((entry) => isRecord(entry) && entry.type !== "null");
    if (isRecord(branch)) {
      return branch;
    }
  }
  return copy;
}

function extractDataSchema(outputSchema: SchemaNode): SchemaNode {
  const properties = outputSchema.properties;
  if (!isRecord(properties)) {
    return {};
  }
  const result = properties.result;
  if (!isRecord(result)) {
    return {};
  }
  return stripNullType(result);
}

function patchDataSchema(tool: ToolName, data: SchemaNode): SchemaNode {
  const properties = data.properties;
  if (!isRecord(properties)) {
    return data;
  }
  if (tool === "get_snapshot") {
    for (const field of ["offset", "length"]) {
      if (isRecord(properties[field])) {
        properties[field].minimum = 0;
      }
    }
    if (isRecord(properties.headers)) {
      properties.headers.maxProperties = 64;
    }
  }
  if (tool === "compare_snapshots") {
    const metadataDiff = properties.metadata_diff;
    if (isRecord(metadataDiff) && isRecord(metadataDiff.properties)) {
      const changed = metadataDiff.properties.changed;
      if (isRecord(changed) && isRecord(changed.items)) {
        changed.items.required = ["field", "left", "right"];
      }
    }
  }
  return data;
}

function nullable(schema: SchemaNode): SchemaNode {
  if (schema.type === "null") {
    return schema;
  }
  return { anyOf: [schema, { type: "null" }] };
}

export function buildEnvelopeOutputSchema(tool: ToolName, rawOutputSchema: unknown): SchemaNode {
  const root = isRecord(rawOutputSchema) ? clone(rawOutputSchema) : {};
  const inlined = deref(root, root, new Set(["#"])) as SchemaNode;
  const normalized = normalizeSchema(inlined) as SchemaNode;
  const sourceProperties = normalized.properties;
  const properties = isRecord(sourceProperties) ? sourceProperties : {};
  const jobHandleSchema = isRecord(properties.job) ? stripNullType(properties.job) : { type: "object" };
  const provenance = isRecord(properties.provenance) ? properties.provenance : { type: "object" };
  const errorBody = isRecord(properties.error) ? stripNullType(properties.error) : { type: "object" };
  const warnings = isRecord(properties.warnings) ? properties.warnings : { type: "array" };
  const dataSchema = patchDataSchema(tool, extractDataSchema(normalized));
  return {
    $schema: JSON_SCHEMA_DIALECT,
    type: "object",
    oneOf: [
      {
        type: "object",
        required: ["ok", "status", "result", "job", "provenance", "warnings"],
        additionalProperties: false,
        properties: {
          ok: { const: true },
          status: { enum: ["completed", "accepted"] },
          result: nullable(dataSchema),
          job: { oneOf: [jobHandleSchema, { type: "null" }] },
          provenance,
          warnings,
        },
        allOf: [
          {
            if: { properties: { status: { const: "completed" } } },
            then: {
              required: ["result"],
              properties: { result: { not: { type: "null" } }, job: { type: "null" } },
            },
          },
          {
            if: { properties: { status: { const: "accepted" } } },
            then: {
              required: ["job"],
              properties: { job: jobHandleSchema, result: { type: "null" } },
            },
          },
        ],
      },
      {
        type: "object",
        required: ["ok", "error", "provenance"],
        additionalProperties: false,
        properties: {
          ok: { const: false },
          error: errorBody,
          provenance,
        },
      },
    ],
  };
}
