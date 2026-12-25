import type { ExecutionAdapter } from "../adapter/types.js";
import type { ServerConfig } from "../config.js";
import type { Provenance, Warning } from "../result.js";
import type { ServiceContext } from "./types.js";

export interface ProvenanceParams {
  config: ServerConfig;
  adapter: ExecutionAdapter;
  tool: string;
  ctx: ServiceContext;
  inputsHash: string;
  contentTrust: "trusted" | "mixed" | "untrusted";
  generatedAt: string;
  archiveId?: string;
  archiveSha256?: string;
  snapshotIds?: string[];
  jobId?: string;
  artifactIds?: string[];
  idempotencyReplayed?: boolean;
  warnings?: Warning[];
}

export function buildProvenance(params: ProvenanceParams): Provenance {
  const provenance: Provenance = {
    schema: "moon-warc.provenance/1",
    tool: params.tool,
    tool_version: params.config.serverVersion,
    contract_version: "moon-warc.mcp/1",
    engine_version: params.config.engineVersion,
    moon_warc_version: params.adapter.cachedVersion() ?? "unknown",
    adapter: params.adapter.kind,
    request_id: params.ctx.request_id,
    tenant_id: params.ctx.tenant_id,
    agent_id: params.ctx.agent_id,
    inputs_hash: params.inputsHash,
    generated_at: params.generatedAt,
    content_trust: params.contentTrust,
  };
  if (params.archiveId !== undefined) provenance.archive_id = params.archiveId;
  if (params.archiveSha256 !== undefined) provenance.archive_sha256 = params.archiveSha256;
  if (params.snapshotIds !== undefined) provenance.snapshot_ids = params.snapshotIds;
  if (params.jobId !== undefined) provenance.job_id = params.jobId;
  if (params.artifactIds !== undefined) provenance.artifact_ids = params.artifactIds;
  if (params.config.sourceCommit !== null) provenance.source_commit = params.config.sourceCommit;
  if (params.idempotencyReplayed !== undefined) provenance.idempotency_replayed = params.idempotencyReplayed;
  if (params.warnings !== undefined && params.warnings.length > 0) provenance.warnings = params.warnings;
  return provenance;
}
