import type { CallToolResult } from "@modelcontextprotocol/sdk/types.js";
import type { Engine } from "../engine.js";
import { AppError, sanitizeMessage } from "../errors.js";
import type { Logger } from "../log.js";
import {
  dataSchemas,
  makeResultSchema,
  type EnvelopeArtifact,
  type ErrorEntry,
  type JobHandle,
  type Provenance,
  type ToolEnvelope,
  type ToolName,
  type ToolStatus,
  type Warning,
} from "../result.js";
import { buildProvenance } from "../services/provenance.js";
import type { ServiceContext } from "../services/types.js";

export interface ProvenanceExtras {
  archiveId?: string;
  archiveSha256?: string;
  snapshotIds?: string[];
  jobId?: string;
  artifactIds?: string[];
  idempotencyReplayed?: boolean;
}

export interface SuccessEnvelopeParams {
  engine: Engine;
  tool: ToolName;
  ctx: ServiceContext;
  inputsHash: string;
  status: ToolStatus;
  data: unknown;
  artifacts?: EnvelopeArtifact[];
  warnings?: Warning[];
  job?: JobHandle | null;
  contentTrust: "trusted" | "mixed" | "untrusted";
  extras?: ProvenanceExtras;
  generatedAt: string;
}

export function makeSuccessEnvelope(params: SuccessEnvelopeParams): ToolEnvelope {
  const provenance: Provenance = buildProvenance({
    config: params.engine.config,
    adapter: params.engine.adapter,
    tool: params.tool,
    ctx: params.ctx,
    inputsHash: params.inputsHash,
    contentTrust: params.contentTrust,
    generatedAt: params.generatedAt,
    archiveId: params.extras?.archiveId,
    archiveSha256: params.extras?.archiveSha256,
    snapshotIds: params.extras?.snapshotIds,
    jobId: params.extras?.jobId,
    artifactIds: params.extras?.artifactIds,
    idempotencyReplayed: params.extras?.idempotencyReplayed,
  });
  return {
    status: params.status,
    tool: params.tool,
    data: params.data,
    job: params.job ?? null,
    artifacts: params.artifacts ?? [],
    warnings: params.warnings ?? [],
    errors: [],
    provenance,
  };
}

function boundDetails(details: Record<string, unknown> | undefined): Record<string, unknown> | undefined {
  if (!details) {
    return undefined;
  }
  const cleaned: Record<string, unknown> = {};
  for (const [key, value] of Object.entries(details)) {
    if (value !== undefined) {
      cleaned[key] = value;
    }
  }
  if (Object.keys(cleaned).length === 0) {
    return undefined;
  }
  const serialized = JSON.stringify(cleaned);
  if (serialized.length > 4096) {
    return { truncated: true };
  }
  return cleaned;
}

export interface ErrorEnvelopeParams {
  engine: Engine;
  tool: ToolName;
  ctx: ServiceContext;
  inputsHash: string;
  error: AppError;
  warnings?: Warning[];
  contentTrust?: "trusted" | "mixed" | "untrusted";
  extras?: ProvenanceExtras;
  generatedAt: string;
}

export function makeErrorEnvelope(params: ErrorEnvelopeParams): ToolEnvelope {
  const entry: ErrorEntry = {
    code: params.error.code,
    message: sanitizeMessage(params.error.message, 1024),
    retryable: params.error.retryable,
    source: params.error.source,
  };
  if (params.error.hint !== undefined) {
    entry.hint = sanitizeMessage(params.error.hint, 512);
  }
  const details = boundDetails(params.error.details);
  if (details !== undefined) {
    entry.details = details;
  }
  const provenance = buildProvenance({
    config: params.engine.config,
    adapter: params.engine.adapter,
    tool: params.tool,
    ctx: params.ctx,
    inputsHash: params.inputsHash,
    contentTrust: params.contentTrust ?? (params.error.source === "cli" ? "untrusted" : "trusted"),
    generatedAt: params.generatedAt,
    archiveId: params.extras?.archiveId,
    archiveSha256: params.extras?.archiveSha256,
    snapshotIds: params.extras?.snapshotIds,
    jobId: params.extras?.jobId,
    artifactIds: params.extras?.artifactIds,
    idempotencyReplayed: params.extras?.idempotencyReplayed,
  });
  return {
    status: "error",
    tool: params.tool,
    data: null,
    job: null,
    artifacts: [],
    warnings: params.warnings ?? [],
    errors: [entry],
    provenance,
  };
}

function envelopeBytes(envelope: ToolEnvelope): number {
  return Buffer.byteLength(JSON.stringify(envelope), "utf8");
}

function trimSnapshotBody(data: Record<string, unknown>): boolean {
  const body = data.body as Record<string, unknown> | null | undefined;
  if (!body || typeof body.data !== "string" || body.data.length === 0) {
    return false;
  }
  const encoding = body.encoding === "base64" ? "base64" : "utf8";
  const totalBytes = typeof body.total_bytes === "number" ? body.total_bytes : 0;
  let nextData: string;
  if (encoding === "base64") {
    const nextLength = Math.max(0, Math.floor(body.data.length / 2 / 4) * 4);
    nextData = body.data.slice(0, nextLength);
    if (nextData.length === body.data.length) {
      nextData = body.data.slice(0, Math.max(0, body.data.length - 4));
    }
    const padding = nextData.endsWith("==") ? 2 : nextData.endsWith("=") ? 1 : 0;
    body.bytes = Math.max(0, (nextData.length / 4) * 3 - padding);
  } else {
    const nextLength = Math.max(0, Math.floor(body.data.length / 2));
    nextData = body.data.slice(0, nextLength);
    body.bytes = Buffer.byteLength(nextData, "utf8");
  }
  body.data = nextData;
  body.truncated = typeof body.bytes === "number" ? body.bytes < totalBytes : true;
  return true;
}

function trimCompareDiff(data: Record<string, unknown>): boolean {
  const body = data.body as Record<string, unknown> | null | undefined;
  if (!body || typeof body.diff !== "string" || body.diff.length === 0) {
    return false;
  }
  const nextLength = Math.max(0, Math.floor(body.diff.length / 2));
  body.diff = body.diff.slice(0, nextLength);
  body.diff_truncated = true;
  return true;
}

function trimValidateDiagnostics(data: Record<string, unknown>): boolean {
  const diagnostics = data.diagnostics;
  if (!Array.isArray(diagnostics) || diagnostics.length === 0) {
    return false;
  }
  const nextLength = Math.max(0, Math.floor(diagnostics.length / 2));
  data.diagnostics = diagnostics.slice(0, nextLength);
  data.diagnostics_truncated = true;
  return true;
}

function trimInspectWacz(data: Record<string, unknown>): boolean {
  const wacz = data.wacz as Record<string, unknown> | null | undefined;
  if (!wacz) {
    return false;
  }
  let changed = false;
  for (const key of ["archive_paths", "index_paths"]) {
    const list = wacz[key];
    if (Array.isArray(list) && list.length > 0) {
      wacz[key] = list.slice(0, Math.max(0, Math.floor(list.length / 2)));
      changed = true;
    }
  }
  if (changed) {
    wacz.lists_truncated = true;
  }
  return changed;
}

export function fitEnvelopeToInlineLimit(engine: Engine, envelope: ToolEnvelope): ToolEnvelope {
  const limit = engine.config.maxInlineBytes;
  let guard = 0;
  while (envelopeBytes(envelope) > limit && guard < 64) {
    guard += 1;
    const data = envelope.data as Record<string, unknown> | null;
    if (!data) {
      break;
    }
    let changed = false;
    if (envelope.tool === "get_snapshot") {
      changed = trimSnapshotBody(data);
    } else if (envelope.tool === "compare_snapshots") {
      changed = trimCompareDiff(data);
    } else if (envelope.tool === "validate_archive") {
      changed = trimValidateDiagnostics(data);
    } else if (envelope.tool === "inspect_archive") {
      changed = trimInspectWacz(data);
    }
    if (!changed) {
      break;
    }
  }
  if (envelopeBytes(envelope) > limit) {
    throw new AppError("E_LIMIT_EXCEEDED", `Tool result exceeds MAX_INLINE_BYTES (${limit}).`, {
      details: { limit: "MAX_INLINE_BYTES", max: limit },
    });
  }
  return envelope;
}

export function validateEnvelope(tool: ToolName, envelope: ToolEnvelope, logger: Logger): void {
  const schema = makeResultSchema(tool, dataSchemas[tool]);
  const check = schema.safeParse(envelope);
  if (!check.success) {
    logger.error("result failed self-validation", {
      tool,
      issues: check.error.issues.map((issue) => `${issue.path.join(".")}: ${issue.message}`),
    });
  }
}

export function toCallToolResult(envelope: ToolEnvelope, logger: Logger): CallToolResult {
  validateEnvelope(envelope.tool, envelope, logger);
  return {
    content: [{ type: "text", text: JSON.stringify(envelope, null, 2) }],
    structuredContent: envelope as unknown as Record<string, unknown>,
    isError: envelope.status === "error",
  };
}
