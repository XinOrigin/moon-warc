import type { CallToolResult } from "@modelcontextprotocol/sdk/types.js";
import type { Engine } from "../engine.js";
import { AppError, sanitizeMessage } from "../errors.js";
import type { Logger } from "../log.js";
import {
  dataSchemas,
  errorBodySchema,
  jobHandleSchema,
  provenanceSchema,
  warningSchema,
  type ErrorBody,
  type JobHandle,
  type Provenance,
  type ToolEnvelope,
  type ToolName,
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
  status: "completed" | "accepted";
  result: unknown;
  job?: JobHandle | null;
  warnings?: Warning[];
  contentTrust: "trusted" | "mixed" | "untrusted";
  extras?: ProvenanceExtras;
  generatedAt: string;
}

export function makeSuccessEnvelope(params: SuccessEnvelopeParams): ToolEnvelope {
  const warnings = params.warnings ?? [];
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
    warnings: warnings.length > 0 ? warnings : undefined,
  });
  if (params.status === "accepted") {
    return {
      ok: true,
      status: "accepted",
      result: null,
      job: params.job ?? null,
      provenance,
      warnings,
    };
  }
  return {
    ok: true,
    status: "completed",
    result: params.result,
    job: null,
    provenance,
    warnings,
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
  if (Buffer.byteLength(serialized, "utf8") > 4096) {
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
  contentTrust?: "trusted" | "mixed" | "untrusted";
  extras?: ProvenanceExtras;
  generatedAt: string;
}

export function makeErrorEnvelope(params: ErrorEnvelopeParams): ToolEnvelope {
  const body: ErrorBody = {
    code: params.error.code,
    message: sanitizeMessage(params.error.message, 1024),
    retryable: params.error.retryable,
    request_id: params.ctx.request_id,
  };
  let mergedDetails = params.error.details;
  if (params.error.code === "E_INTERNAL") {
    mergedDetails = { ...(mergedDetails ?? {}), request_id: params.ctx.request_id };
  }
  const details = boundDetails(mergedDetails);
  if (details !== undefined) {
    body.details = details;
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
    ok: false,
    error: body,
    provenance,
  };
}

function envelopeBytes(envelope: ToolEnvelope): number {
  return Buffer.byteLength(JSON.stringify(envelope), "utf8");
}

function truncateUtf8Prefix(data: string, maxBytes: number): { text: string; bytes: number } {
  const buffer = Buffer.from(data, "utf8");
  let length = Math.min(Math.max(0, maxBytes), buffer.length);
  while (length > 0 && length < buffer.length && (buffer[length]! & 0xc0) === 0x80) {
    length -= 1;
  }
  return { text: buffer.subarray(0, length).toString("utf8"), bytes: length };
}

function trimSnapshotBody(result: Record<string, unknown>): boolean {
  const body = result.body as Record<string, unknown> | null | undefined;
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
    const halfBytes = Math.floor(Buffer.byteLength(body.data, "utf8") / 2);
    const truncated = truncateUtf8Prefix(body.data, halfBytes);
    nextData = truncated.text;
    body.bytes = truncated.bytes;
  }
  if (nextData.length === body.data.length) {
    return false;
  }
  body.data = nextData;
  body.truncated = typeof body.bytes === "number" ? body.bytes < totalBytes : true;
  return true;
}

function trimCompareDiff(result: Record<string, unknown>): boolean {
  const body = result.body as Record<string, unknown> | null | undefined;
  if (!body || typeof body.diff !== "string" || body.diff.length === 0) {
    return false;
  }
  const halfBytes = Math.floor(Buffer.byteLength(body.diff, "utf8") / 2);
  const nextDiff = truncateUtf8Prefix(body.diff, halfBytes).text;
  if (nextDiff.length === body.diff.length) {
    return false;
  }
  body.diff = nextDiff;
  body.diff_truncated = true;
  return true;
}

function trimValidateDiagnostics(result: Record<string, unknown>): boolean {
  const diagnostics = result.diagnostics;
  if (!Array.isArray(diagnostics) || diagnostics.length === 0) {
    return false;
  }
  const nextLength = Math.max(0, Math.floor(diagnostics.length / 2));
  result.diagnostics = diagnostics.slice(0, nextLength);
  result.diagnostics_truncated = true;
  return true;
}

function trimExtractPreview(result: Record<string, unknown>): boolean {
  const preview = result.documents_preview;
  if (!Array.isArray(preview) || preview.length === 0) {
    return false;
  }
  const nextLength = Math.max(0, Math.floor(preview.length / 2));
  result.documents_preview = preview.slice(0, nextLength);
  result.preview_truncated = true;
  return true;
}

function trimQualityExamples(result: Record<string, unknown>): boolean {
  const examples = result.examples;
  if (Array.isArray(examples) && examples.length > 0) {
    result.examples = examples.slice(0, Math.max(0, Math.floor(examples.length / 2)));
    result.examples_truncated = true;
    return true;
  }
  const domains = result.domains;
  if (Array.isArray(domains) && domains.length > 0) {
    result.domains = domains.slice(0, Math.max(0, Math.floor(domains.length / 2)));
    result.domains_truncated = true;
    return true;
  }
  const warnings = result.warnings;
  if (Array.isArray(warnings) && warnings.length > 0) {
    result.warnings = warnings.slice(0, Math.max(0, Math.floor(warnings.length / 2)));
    result.warnings_truncated = true;
    return true;
  }
  return false;
}

function trimDedupClusters(result: Record<string, unknown>): boolean {
  const clusters = result.clusters;
  if (!Array.isArray(clusters) || clusters.length === 0) {
    return false;
  }
  result.clusters = clusters.slice(0, Math.max(0, Math.floor(clusters.length / 2)));
  result.clusters_truncated = true;
  return true;
}

function trimJobStatusResult(result: Record<string, unknown>): boolean {
  const inner = result.result;
  if (inner === null || inner === undefined) {
    return false;
  }
  const artifacts = Array.isArray(result.artifacts) ? result.artifacts : [];
  const artifactIds = artifacts
    .map((artifact) =>
      artifact !== null && typeof artifact === "object"
        ? (artifact as Record<string, unknown>).artifact_id
        : undefined,
    )
    .filter((id): id is string => typeof id === "string");
  result.result = { truncated: true, artifact_ids: artifactIds };
  return true;
}

function trimInspectWacz(result: Record<string, unknown>): boolean {
  const wacz = result.wacz as Record<string, unknown> | null | undefined;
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

export function fitEnvelopeToInlineLimit(engine: Engine, tool: ToolName, envelope: ToolEnvelope): ToolEnvelope {
  if (!envelope.ok) {
    return envelope;
  }
  const limit = engine.config.maxInlineBytes;
  let guard = 0;
  while (envelopeBytes(envelope) > limit && guard < 64) {
    guard += 1;
    const result = envelope.result as Record<string, unknown> | null;
    if (!result || typeof result !== "object") {
      break;
    }
    let changed = false;
    if (tool === "get_snapshot") {
      changed = trimSnapshotBody(result);
    } else if (tool === "compare_snapshots") {
      changed = trimCompareDiff(result);
    } else if (tool === "validate_archive") {
      changed = trimValidateDiagnostics(result);
    } else if (tool === "inspect_archive") {
      changed = trimInspectWacz(result);
    } else if (tool === "extract_content") {
      changed = trimExtractPreview(result);
    } else if (tool === "analyze_corpus_quality") {
      changed = trimQualityExamples(result);
    } else if (tool === "deduplicate_corpus") {
      changed = trimDedupClusters(result);
    } else if (tool === "get_job_status" || tool === "cancel_job") {
      changed = trimJobStatusResult(result);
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

export function validateEnvelope(tool: ToolName, envelope: ToolEnvelope, logger: Logger): string[] {
  const issues: string[] = [];
  const keys = Object.keys(envelope as unknown as Record<string, unknown>).sort();
  if (envelope.ok === true) {
    const expected = ["job", "ok", "provenance", "result", "status", "warnings"];
    if (JSON.stringify(keys) !== JSON.stringify(expected)) {
      issues.push(`unexpected success envelope keys: ${keys.join(",")}`);
    }
    if (envelope.status === "completed") {
      if (envelope.job !== null) {
        issues.push("completed envelope must have job=null");
      }
      const parsed = dataSchemas[tool].safeParse(envelope.result);
      if (!parsed.success) {
        issues.push(
          ...parsed.error.issues.map((issue) => `result.${issue.path.join(".")}: ${issue.message}`),
        );
      }
    } else if (envelope.status === "accepted") {
      if (envelope.result !== null) {
        issues.push("accepted envelope must have result=null");
      }
      const parsed = jobHandleSchema.safeParse(envelope.job);
      if (!parsed.success) {
        issues.push(
          ...parsed.error.issues.map((issue) => `job.${issue.path.join(".")}: ${issue.message}`),
        );
      }
    } else {
      issues.push("success envelope must have status completed or accepted");
    }
    const warnings = warningSchema.array().safeParse(envelope.warnings);
    if (!warnings.success) {
      issues.push("warnings must be an array of {code,message}");
    }
  } else if (envelope.ok === false) {
    const expected = ["error", "ok", "provenance"];
    if (JSON.stringify(keys) !== JSON.stringify(expected)) {
      issues.push(`unexpected error envelope keys: ${keys.join(",")}`);
    }
    const parsed = errorBodySchema.safeParse(envelope.error);
    if (!parsed.success) {
      issues.push(...parsed.error.issues.map((issue) => `error.${issue.path.join(".")}: ${issue.message}`));
    }
  } else {
    issues.push("envelope.ok must be boolean");
  }
  const provenance = provenanceSchema.safeParse(envelope.provenance);
  if (!provenance.success) {
    issues.push(...provenance.error.issues.map((issue) => `provenance.${issue.path.join(".")}: ${issue.message}`));
  }
  if (issues.length > 0) {
    logger.error("result failed self-validation", { tool, issues });
  }
  return issues;
}

export function toCallToolResult(tool: ToolName, envelope: ToolEnvelope, logger: Logger): CallToolResult {
  const issues = validateEnvelope(tool, envelope, logger);
  if (issues.length > 0) {
    const parsedProvenance = provenanceSchema.safeParse(envelope.provenance);
    const safeProvenance: Provenance = parsedProvenance.success
      ? parsedProvenance.data
      : {
          schema: "moon-warc.provenance/1",
          tool,
          tool_version: "0.9.0",
          contract_version: "moon-warc.mcp/1",
          engine_version: "0.9.0",
          moon_warc_version: "unknown",
          adapter: "cli",
          request_id: "req_00000000000000000000000000",
          tenant_id: "unknown",
          agent_id: "unknown",
          inputs_hash: `sha256:${"0".repeat(64)}`,
          generated_at: new Date(0).toISOString(),
          content_trust: "trusted",
        };
    const errorEnvelope: ToolEnvelope = {
      ok: false,
      error: {
        code: "E_INTERNAL",
        message: "Result failed self-validation.",
        retryable: false,
        request_id: safeProvenance.request_id,
        details: { tool, issues: issues.slice(0, 8) },
      },
      provenance: safeProvenance,
    };
    return {
      content: [{ type: "text", text: JSON.stringify(errorEnvelope) }],
      structuredContent: errorEnvelope as unknown as Record<string, unknown>,
      isError: true,
    };
  }
  return {
    content: [{ type: "text", text: JSON.stringify(envelope) }],
    structuredContent: envelope as unknown as Record<string, unknown>,
    isError: envelope.ok === false,
  };
}
