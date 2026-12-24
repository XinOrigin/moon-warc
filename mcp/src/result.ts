import { z } from "zod";

export const TOOL_NAMES = [
  "register_archive",
  "inspect_archive",
  "validate_archive",
  "search_snapshots",
  "get_snapshot",
  "compare_snapshots",
] as const;

export type ToolName = (typeof TOOL_NAMES)[number];

export const warningSchema = z
  .object({
    code: z.string(),
    message: z.string().max(512),
  })
  .strict();

export const errorEntrySchema = z
  .object({
    code: z.string(),
    message: z.string().max(1024),
    hint: z.string().optional(),
    retryable: z.boolean(),
    details: z.record(z.unknown()).optional(),
    source: z.enum(["mcp", "cli"]),
  })
  .strict();

export const archiveArtifactSchema = z
  .object({
    kind: z.literal("archive"),
    archive_id: z.string(),
    path: z.string(),
    format: z.enum(["warc", "warc.gz", "wacz"]),
    size_bytes: z.number().int().nonnegative(),
    sha256: z.string(),
  })
  .strict();

export const artifactRefSchema = z
  .object({
    artifact_id: z.string(),
    kind: z.enum([
      "validation_report",
      "inspect_report",
      "cdxj_index",
      "corpus_jsonl",
      "corpus_quality_report",
      "dedup_report",
      "dataset_export",
      "dataset_manifest",
      "snapshot_body",
      "comparison_report",
    ]),
    media_type: z.string(),
    encoding: z.enum(["identity", "gzip"]),
    size_bytes: z.number().int().nonnegative(),
    sha256: z.string(),
    retention_class: z.enum(["ephemeral", "standard", "pinned"]),
    expires_at: z.string().nullable(),
    partial: z.boolean(),
  })
  .strict();

export const artifactSchema = z.union([archiveArtifactSchema, artifactRefSchema]);

export const progressSchema = z
  .object({
    phase: z.string(),
    done: z.number().int().nonnegative(),
    total: z.number().int().nonnegative().nullable(),
    unit: z.string(),
    pct: z.number().min(0).max(100).nullable(),
    message: z.string().max(256).optional(),
  })
  .strict();

export const jobHandleSchema = z
  .object({
    job_id: z.string(),
    state: z.enum(["queued", "running", "cancelling", "interrupted"]),
    progress: progressSchema,
    poll_after_ms: z.number().int().min(250).max(5000),
    poll_tool: z.literal("get_job_status"),
  })
  .strict();

export const provenanceSchema = z
  .object({
    schema: z.literal("moon-warc.provenance/1"),
    tool: z.string(),
    tool_version: z.string(),
    contract_version: z.literal("moon-warc.mcp/1"),
    engine_version: z.string(),
    moon_warc_version: z.string(),
    adapter: z.enum(["cli", "native"]),
    request_id: z.string(),
    tenant_id: z.string(),
    agent_id: z.string(),
    archive_id: z.string().optional(),
    archive_sha256: z.string().optional(),
    snapshot_ids: z.array(z.string()).optional(),
    job_id: z.string().optional(),
    artifact_ids: z.array(z.string()).optional(),
    inputs_hash: z.string(),
    generated_at: z.string(),
    source_commit: z.string().optional(),
    content_trust: z.enum(["trusted", "mixed", "untrusted"]),
    idempotency_replayed: z.boolean().optional(),
    warnings: z.array(warningSchema).optional(),
  })
  .strict();

export type Warning = z.infer<typeof warningSchema>;
export type ErrorEntry = z.infer<typeof errorEntrySchema>;
export type ArtifactRef = z.infer<typeof artifactRefSchema>;
export type ArchiveArtifact = z.infer<typeof archiveArtifactSchema>;
export type EnvelopeArtifact = z.infer<typeof artifactSchema>;
export type Provenance = z.infer<typeof provenanceSchema>;
export type JobHandle = z.infer<typeof jobHandleSchema>;
export type Progress = z.infer<typeof progressSchema>;

export const archiveRecordSchema = z
  .object({
    archive_id: z.string(),
    tenant_id: z.string(),
    owner_agent_id: z.string(),
    visibility: z.enum(["private", "tenant"]),
    sha256: z.string(),
    size_bytes: z.number().int().nonnegative(),
    format: z.enum(["warc", "warc.gz", "wacz"]),
    source: z
      .object({
        kind: z.enum(["path", "url"]),
        path: z.string().optional(),
        url: z.string().optional(),
        final_url: z.string().optional(),
        fetched_bytes: z.number().int().nonnegative().optional(),
        content_type: z.string().optional(),
      })
      .strict(),
    title: z.string().nullable(),
    metadata: z.record(z.string()),
    created_at: z.string(),
    deduplicated: z.boolean(),
  })
  .strict();

export const inspectReportSchema = z
  .object({
    archive_id: z.string(),
    format: z.enum(["warc", "warc.gz", "wacz"]),
    size_bytes: z.number().int().nonnegative(),
    sha256: z.string(),
    records: z.number().int().nonnegative(),
    types: z.record(z.number().int().nonnegative()),
    offsets: z
      .object({
        first: z.number().int().nullable(),
        last: z.number().int().nullable(),
        total_record_bytes: z.number().int(),
        total_payload_bytes: z.number().int(),
        min_record_length: z.number().int().nullable(),
        max_record_length: z.number().int().nullable(),
      })
      .strict(),
    wacz: z
      .object({
        wacz_version: z.string(),
        title: z.string().nullable(),
        entry_count: z.number().int(),
        resource_count: z.number().int(),
        page_count: z.number().int(),
        cdxj_entry_count: z.number().int(),
        range_verified_records: z.number().int(),
        archive_paths: z.array(z.string()).max(256),
        index_paths: z.array(z.string()).max(256),
        datapackage_digest: z.string(),
        lists_truncated: z.boolean(),
      })
      .strict()
      .nullable(),
  })
  .strict();

export const validateDiagnosticSchema = z
  .object({
    severity: z.enum(["error", "warning"]),
    code: z.string(),
    record_index: z.number().int().min(-1),
    offset: z.number().int().nonnegative(),
    message: z.string().max(512),
  })
  .strict();

export const validateReportSchema = z
  .object({
    archive_id: z.string(),
    format: z.enum(["warc", "warc.gz", "wacz"]),
    mode: z.enum(["strict", "compat"]),
    valid: z.boolean(),
    record_count: z.number().int().nonnegative(),
    error_count: z.number().int().nonnegative(),
    warning_count: z.number().int().nonnegative(),
    diagnostics: z.array(validateDiagnosticSchema).max(1000),
    diagnostics_truncated: z.boolean(),
    wacz_verified: z.boolean().nullable(),
    wacz_version: z.string().nullable(),
    artifact: artifactRefSchema.nullable(),
  })
  .strict();

export const snapshotSummarySchema = z
  .object({
    snapshot_id: z.string(),
    url: z.string(),
    surt: z.string(),
    timestamp: z.string(),
    record_type: z.string(),
    http_status: z.number().int().nullable(),
    mime: z.string().nullable(),
    digest: z.string().nullable(),
    offset: z.number().int().nonnegative(),
    length: z.number().int().nonnegative(),
    record_id: z.string().nullable(),
  })
  .strict();

export const snapshotPageSchema = z
  .object({
    archive_id: z.string(),
    items: z.array(snapshotSummarySchema).max(500),
    next_cursor: z.string().nullable(),
    has_more: z.boolean(),
    total_estimate: z.number().int().nullable(),
    index: z
      .object({
        built_at: z.string(),
        records: z.number().int().nonnegative(),
      })
      .strict(),
  })
  .strict();

export const snapshotBodySchema = z
  .object({
    encoding: z.enum(["utf8", "base64"]),
    data: z.string(),
    bytes: z.number().int().nonnegative(),
    total_bytes: z.number().int().nonnegative(),
    sha256: z.string(),
    truncated: z.boolean(),
    decoded: z.boolean(),
    content_encoding: z.string().nullable(),
  })
  .strict();

export const snapshotDetailSchema = z
  .object({
    archive_id: z.string(),
    snapshot_id: z.string(),
    url: z.string(),
    surt: z.string(),
    timestamp: z.string(),
    record_type: z.string(),
    http_status: z.number().int().nullable(),
    mime: z.string().nullable(),
    record_id: z.string().nullable(),
    offset: z.number().int(),
    length: z.number().int(),
    digest: z.string().nullable(),
    headers: z.record(z.string().max(1024)),
    body: snapshotBodySchema.nullable(),
  })
  .strict();

export const snapshotDetailSummarySchema = z
  .object({
    archive_id: z.string(),
    snapshot_id: z.string(),
    url: z.string(),
    timestamp: z.string(),
    http_status: z.number().int().nullable(),
    mime: z.string().nullable(),
    body_bytes: z.number().int(),
    body_sha256: z.string(),
  })
  .strict();

export const comparisonReportSchema = z
  .object({
    left: snapshotDetailSummarySchema,
    right: snapshotDetailSummarySchema,
    metadata_diff: z
      .object({
        changed: z.array(
          z
            .object({
              field: z.string(),
              left: z.unknown(),
              right: z.unknown(),
            })
            .strict(),
        ),
        unchanged: z.array(z.string()),
      })
      .strict(),
    body: z
      .object({
        equal: z.boolean(),
        mode: z.enum(["text", "metadata"]),
        similarity: z.number().min(0).max(1).nullable(),
        lines_added: z.number().int().nonnegative(),
        lines_removed: z.number().int().nonnegative(),
        diff: z.string().nullable(),
        diff_truncated: z.boolean(),
        left_sha256: z.string(),
        right_sha256: z.string(),
      })
      .strict(),
    summary: z.string().max(512),
  })
  .strict();

export const dataSchemas = {
  register_archive: archiveRecordSchema,
  inspect_archive: inspectReportSchema,
  validate_archive: validateReportSchema,
  search_snapshots: snapshotPageSchema,
  get_snapshot: snapshotDetailSchema,
  compare_snapshots: comparisonReportSchema,
} as const;

export function makeResultSchema<T extends z.ZodTypeAny>(tool: ToolName, dataSchema: T) {
  return z
    .object({
      status: z.enum(["ok", "valid", "invalid", "accepted", "error"]),
      tool: z.literal(tool),
      data: dataSchema.nullable(),
      job: jobHandleSchema.nullable(),
      artifacts: z.array(artifactSchema),
      warnings: z.array(warningSchema),
      errors: z.array(errorEntrySchema),
      provenance: provenanceSchema,
    })
    .strict();
}

export const resultSchema = makeResultSchema("inspect_archive", inspectReportSchema);

export type ToolStatus = "ok" | "valid" | "invalid" | "accepted" | "error";

export interface ToolEnvelope<T = unknown> {
  status: ToolStatus;
  tool: ToolName;
  data: T | null;
  job: JobHandle | null;
  artifacts: EnvelopeArtifact[];
  warnings: Warning[];
  errors: ErrorEntry[];
  provenance: Provenance;
}
