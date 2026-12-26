import { z } from "zod";

export const TOOL_NAMES = [
  "register_archive",
  "inspect_archive",
  "validate_archive",
  "search_snapshots",
  "get_snapshot",
  "compare_snapshots",
  "extract_content",
  "analyze_corpus_quality",
  "deduplicate_corpus",
  "export_dataset",
  "get_job_status",
  "cancel_job",
] as const;

export type ToolName = (typeof TOOL_NAMES)[number];

const warcTimestampSchema = z
  .string()
  .regex(/^[0-9]{4,17}$/, "timestamp must be 4-17 digits (YYYY...YYYYMMDDhhmmssSSS)");

export const warningSchema = z
  .object({
    code: z.string(),
    message: z.string().max(512),
  })
  .strict();

export const errorBodySchema = z
  .object({
    code: z.string(),
    message: z.string().max(1024),
    retryable: z.boolean(),
    details: z.record(z.unknown()).optional(),
    request_id: z.string().regex(/^req_[0-9A-HJKMNP-TV-Z]{26}$/),
  })
  .strict();

export const artifactRefSchema = z
  .object({
    artifact_id: z.string().regex(/^art_[0-9A-HJKMNP-TV-Z]{26}$/),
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
    sha256: z.string().regex(/^sha256:[0-9a-f]{64}$/),
    retention_class: z.enum(["ephemeral", "standard", "pinned"]),
    expires_at: z.string().nullable(),
    partial: z.boolean(),
  })
  .strict();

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
    job_id: z.string().regex(/^job_[0-9A-HJKMNP-TV-Z]{26}$/),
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
    request_id: z.string().regex(/^req_[0-9A-HJKMNP-TV-Z]{26}$/),
    tenant_id: z.string(),
    agent_id: z.string(),
    archive_id: z.string().optional(),
    archive_sha256: z.string().optional(),
    snapshot_ids: z.array(z.string()).optional(),
    job_id: z.string().optional(),
    artifact_ids: z.array(z.string()).optional(),
    inputs_hash: z.string().regex(/^sha256:[0-9a-f]{64}$/),
    generated_at: z.string(),
    source_commit: z.string().optional(),
    content_trust: z.enum(["trusted", "mixed", "untrusted"]),
    idempotency_replayed: z.boolean().optional(),
    warnings: z.array(warningSchema).optional(),
  })
  .strict();

export type Warning = z.infer<typeof warningSchema>;
export type ErrorBody = z.infer<typeof errorBodySchema>;
export type ArtifactRef = z.infer<typeof artifactRefSchema>;
export type Provenance = z.infer<typeof provenanceSchema>;
export type JobHandle = z.infer<typeof jobHandleSchema>;
export type Progress = z.infer<typeof progressSchema>;

export const archiveRecordSchema = z
  .object({
    archive_id: z.string().regex(/^arc_[0-9A-HJKMNP-TV-Z]{26}$/),
    tenant_id: z.string(),
    owner_agent_id: z.string(),
    visibility: z.enum(["private", "tenant"]),
    sha256: z.string().regex(/^sha256:[0-9a-f]{64}$/),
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
    snapshot_id: z.string().regex(/^snap_[0-9A-HJKMNP-TV-Z]{26}$/),
    url: z.string(),
    surt: z.string(),
    timestamp: warcTimestampSchema,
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
    timestamp: warcTimestampSchema,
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
    timestamp: warcTimestampSchema,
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
        diff_mode: z.enum(["myers", "linear"]).nullable(),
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

const extractDroppedSchema = z
  .object({
    non_html: z.number().int(),
    http_status: z.number().int(),
    too_short: z.number().int(),
    low_quality: z.number().int(),
    language: z.number().int(),
    exact_dup: z.number().int(),
    near_dup: z.number().int(),
    unsupported_encoding: z.number().int(),
  })
  .strict();

const extractPreviewDocumentSchema = z
  .object({
    record_id: z.string(),
    url: z.string(),
    surt: z.string(),
    date: z.string(),
    title: z.string().nullable(),
    language: z.string(),
    text: z.string().max(2000),
    char_count: z.number().int(),
    word_count: z.number().int(),
    alpha_ratio: z.number(),
    duplicate_line_ratio: z.number(),
    unique_token_ratio: z.number(),
    quality_score: z.number(),
    content_sha256: z.string(),
    simhash: z.string(),
    warc_offset: z.number().int(),
    warc_length: z.number().int(),
  })
  .strict();

export const extractContentResultSchema = z
  .object({
    archive_id: z.string(),
    summary: z
      .object({
        records_scanned: z.number().int(),
        html_candidates: z.number().int(),
        documents_extracted: z.number().int(),
        documents_dropped: z.number().int(),
        dropped: extractDroppedSchema,
        total_input_bytes: z.number().int(),
        total_output_chars: z.number().int(),
        languages: z.record(z.number().int()),
      })
      .strict(),
    documents_preview: z.array(extractPreviewDocumentSchema).max(50),
    preview_truncated: z.boolean(),
    artifact: artifactRefSchema,
  })
  .strict();

export const qualityReportSchema = z
  .object({
    source: z
      .object({
        kind: z.enum(["archive", "artifact"]),
        archive_id: z.string().optional(),
        corpus_artifact_id: z.string().optional(),
      })
      .strict(),
    documents: z.number().int(),
    total_chars: z.number().int(),
    total_words: z.number().int(),
    avg_chars: z.number(),
    median_chars: z.number(),
    quality_score: z
      .object({
        mean: z.number(),
        p50: z.number(),
        p90: z.number(),
      })
      .strict(),
    languages: z.record(z.number().int()),
    domains: z
      .array(
        z
          .object({
            domain: z.string(),
            documents: z.number().int(),
          })
          .strict(),
      )
      .max(10),
    quality_histogram: z.array(
      z
        .object({
          bucket: z.string(),
          count: z.number().int(),
        })
        .strict(),
    ),
    duplicates: z
      .object({
        exact_sha256: z.number().int(),
        simhash_near: z.number().int(),
        minhash_near: z.number().int(),
      })
      .strict(),
    extraction: z
      .object({
        records_scanned: z.number().int(),
        html_candidates: z.number().int(),
        kept: z.number().int(),
        dropped: extractDroppedSchema,
      })
      .strict()
      .nullable(),
    warnings: z.array(z.string().max(512)),
    warnings_truncated: z.boolean(),
    domains_truncated: z.boolean(),
    examples_truncated: z.boolean(),
    examples: z
      .array(
        z
          .object({
            url: z.string(),
            title: z.string().nullable(),
            language: z.string(),
            quality_score: z.number(),
            char_count: z.number().int(),
          })
          .strict(),
      )
      .max(20),
    artifact: artifactRefSchema.nullable(),
  })
  .strict();

const dedupClusterSchema = z
  .object({
    cluster_id: z.string().regex(/^clu_[0-9A-HJKMNP-TV-Z]{26}$/),
    kept_document: z
      .object({
        record_id: z.string(),
        url: z.string(),
        content_sha256: z.string(),
      })
      .strict(),
    duplicates: z.array(
      z
        .object({
          record_id: z.string(),
          url: z.string(),
          content_sha256: z.string(),
          reason: z.enum(["exact", "simhash", "minhash"]),
          distance: z.number().int().optional(),
          similarity: z.number().optional(),
        })
        .strict(),
    ),
    size: z.number().int().min(2),
  })
  .strict();

export const dedupResultSchema = z
  .object({
    input_artifact_id: z.string(),
    method: z.enum(["exact", "simhash", "minhash", "hybrid"]),
    documents_in: z.number().int(),
    documents_kept: z.number().int(),
    documents_dropped: z.number().int(),
    dropped: z
      .object({
        exact: z.number().int(),
        simhash: z.number().int(),
        minhash: z.number().int(),
      })
      .strict(),
    clusters: z.array(dedupClusterSchema).max(100),
    clusters_truncated: z.boolean(),
    artifacts: z
      .object({
        deduplicated_corpus: artifactRefSchema,
        dedup_report: artifactRefSchema,
      })
      .strict(),
  })
  .strict();

const datasetPartSchema = z
  .object({
    part: z.number().int().min(1),
    artifact_id: z.string(),
    filename: z.string(),
    documents: z.number().int(),
    size_bytes: z.number().int(),
    sha256: z.string(),
  })
  .strict();

const datasetManifestPartSchema = z
  .object({
    part: z.number().int(),
    filename: z.string(),
    documents: z.number().int(),
    size_bytes: z.number().int(),
    sha256: z.string(),
  })
  .strict();

export const datasetManifestSchema = z
  .object({
    schema: z.literal("moon-warc.dataset/1"),
    created_at: z.string(),
    name: z.string(),
    format: z.enum(["jsonl", "jsonl.gz"]),
    documents: z.number().int(),
    bytes: z.number().int(),
    parts: z.array(datasetManifestPartSchema),
    source: z
      .object({
        corpus_artifact_id: z.string(),
        archive_id: z.string().nullable(),
        archive_sha256: z.string().nullable(),
      })
      .strict(),
    fields: z.array(z.string()),
    include_provenance: z.boolean(),
    provenance: provenanceSchema,
    license_note: z.string(),
  })
  .strict();

export const datasetExportResultSchema = z
  .object({
    dataset: z
      .object({
        name: z.string(),
        format: z.enum(["jsonl", "jsonl.gz"]),
        documents: z.number().int(),
        bytes: z.number().int(),
        parts: z.array(datasetPartSchema).max(64),
        manifest_artifact_id: z.string(),
        manifest: datasetManifestSchema,
      })
      .strict(),
  })
  .strict();

const jobStatusErrorSchema = z
  .object({
    code: z.string(),
    message: z.string().max(1024),
    retryable: z.boolean(),
    details: z.record(z.unknown()).optional(),
  })
  .strict();

export const jobStatusSchema = z
  .object({
    job_id: z.string(),
    tool: z.string(),
    state: z.enum(["queued", "running", "cancelling", "interrupted", "succeeded", "failed", "cancelled"]),
    attempt: z.number().int().min(0),
    max_attempts: z.number().int().min(1),
    progress: progressSchema,
    created_at: z.string(),
    started_at: z.string().nullable(),
    updated_at: z.string(),
    finished_at: z.string().nullable(),
    cancel_requested: z.boolean(),
    resumable: z.boolean(),
    result: z.unknown().refine((value) => value !== undefined, { message: "result is required" }),
    artifacts: z.array(artifactRefSchema).max(128),
    artifacts_truncated: z.boolean(),
    error: jobStatusErrorSchema.nullable(),
    provenance: provenanceSchema,
  })
  .strict();

export const cancelJobResultSchema = jobStatusSchema
  .extend({
    already_terminal: z.boolean(),
    poll_after_ms: z.number().int().min(250).max(5000).optional(),
  })
  .strict();

export const dataSchemas = {
  register_archive: archiveRecordSchema,
  inspect_archive: inspectReportSchema,
  validate_archive: validateReportSchema,
  search_snapshots: snapshotPageSchema,
  get_snapshot: snapshotDetailSchema,
  compare_snapshots: comparisonReportSchema,
  extract_content: extractContentResultSchema,
  analyze_corpus_quality: qualityReportSchema,
  deduplicate_corpus: dedupResultSchema,
  export_dataset: datasetExportResultSchema,
  get_job_status: jobStatusSchema,
  cancel_job: cancelJobResultSchema,
} as const;

export const ENVELOPE_ALLOF = [
  {
    if: { properties: { ok: { const: true } } },
    then: {
      required: ["status"],
      oneOf: [
        { required: ["result"], properties: { status: { const: "completed" }, job: { type: "null" } } },
        { required: ["job"], properties: { status: { const: "accepted" }, result: { type: "null" } } },
      ],
    },
    else: { required: ["error"] },
  },
];

export function makeResultSchema<T extends z.ZodTypeAny>(_tool: ToolName, dataSchema: T): z.ZodTypeAny {
  const base = z
    .object({
      ok: z.boolean(),
      status: z.enum(["completed", "accepted"]).optional(),
      result: dataSchema.nullable().optional(),
      job: jobHandleSchema.nullable().optional(),
      error: errorBodySchema.optional(),
      provenance: provenanceSchema,
      warnings: z.array(warningSchema).optional(),
    })
    .strict();
  const refined = base.superRefine((value, ctx) => {
    if (value.ok === true) {
      if (value.status === "completed") {
        if (value.result === undefined || value.result === null) {
          ctx.addIssue({ code: z.ZodIssueCode.custom, message: "completed envelope requires result", path: ["result"] });
        }
        if (value.job !== null) {
          ctx.addIssue({ code: z.ZodIssueCode.custom, message: "completed envelope requires job=null", path: ["job"] });
        }
      } else if (value.status === "accepted") {
        if (value.result !== null) {
          ctx.addIssue({ code: z.ZodIssueCode.custom, message: "accepted envelope requires result=null", path: ["result"] });
        }
        if (value.job === undefined || value.job === null) {
          ctx.addIssue({ code: z.ZodIssueCode.custom, message: "accepted envelope requires job", path: ["job"] });
        }
      } else {
        ctx.addIssue({ code: z.ZodIssueCode.custom, message: "success envelope requires status completed|accepted", path: ["status"] });
      }
      if (value.error !== undefined) {
        ctx.addIssue({ code: z.ZodIssueCode.custom, message: "success envelope must not include error", path: ["error"] });
      }
    } else if (value.ok === false) {
      if (value.error === undefined) {
        ctx.addIssue({ code: z.ZodIssueCode.custom, message: "error envelope requires error", path: ["error"] });
      }
      if (value.status !== undefined || value.result !== undefined || value.job !== undefined || value.warnings !== undefined) {
        ctx.addIssue({ code: z.ZodIssueCode.custom, message: "error envelope must not include success fields", path: [] });
      }
    }
  });
  (refined as unknown as { shape: typeof base.shape }).shape = base.shape;
  return refined as unknown as z.ZodTypeAny;
}

export interface SuccessEnvelope<T = unknown> {
  ok: true;
  status: "completed" | "accepted";
  result: T | null;
  job: JobHandle | null;
  provenance: Provenance;
  warnings: Warning[];
}

export interface ErrorEnvelope {
  ok: false;
  error: ErrorBody;
  provenance: Provenance;
}

export type ToolEnvelope<T = unknown> = SuccessEnvelope<T> | ErrorEnvelope;
