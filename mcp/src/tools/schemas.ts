import { z } from "zod";

const archiveIdSchema = z
  .string()
  .regex(/^arc_[0-9A-HJKMNP-TV-Z]{26}$/, "archive_id must be arc_<26 Crockford Base32 chars>")
  .describe("Archive ID returned by register_archive (arc_<ULID>).");

const snapshotIdSchema = z
  .string()
  .regex(/^snap_[0-9A-HJKMNP-TV-Z]{26}$/, "snapshot_id must be snap_<26 Crockford Base32 chars>");

const corpusArtifactIdSchema = z
  .string()
  .regex(/^art_[0-9A-HJKMNP-TV-Z]{26}$/, "corpus_artifact_id must be art_<26 Crockford Base32 chars>");

const jobIdSchema = z
  .string()
  .regex(/^job_[0-9A-HJKMNP-TV-Z]{26}$/, "job_id must be job_<26 Crockford Base32 chars>");

const timestampSchema = z
  .string()
  .regex(/^[0-9]{4,17}$/, "timestamp must be 4-17 digits (YYYY...YYYYMMDDhhmmssSSS)");

const idempotencyKeySchema = z
  .string()
  .min(16)
  .max(128)
  .regex(/^[A-Za-z0-9._:-]+$/, "idempotency_key must match ^[A-Za-z0-9._:-]+$");

const retentionSchema = z.enum(["ephemeral", "standard", "pinned"]);

const pathSourceSchema = z
  .object({
    kind: z.literal("path"),
    path: z.string().min(1).max(4096),
  })
  .strict();

const urlSourceSchema = z
  .object({
    kind: z.literal("url"),
    url: z.string().max(2048).url(),
  })
  .strict();

export const registerInputSchema = z
  .object({
    source: z.union([pathSourceSchema, urlSourceSchema]),
    format_hint: z.enum(["warc", "warc.gz", "wacz"]).optional(),
    title: z.string().max(256).optional(),
    visibility: z.enum(["private", "tenant"]).optional(),
    metadata: z
      .record(z.string().max(64), z.string().max(512))
      .refine((value) => Object.keys(value).length <= 32, "metadata must have at most 32 keys")
      .optional(),
    idempotency_key: idempotencyKeySchema.optional(),
  })
  .strict();

export const inspectInputSchema = z
  .object({
    archive_id: archiveIdSchema,
    include_wacz: z.boolean().optional(),
  })
  .strict();

export const validateInputSchema = z
  .object({
    archive_id: archiveIdSchema,
    mode: z.enum(["strict", "compat"]).optional(),
    max_diagnostics: z.number().int().min(1).max(1000).optional(),
    include_wacz: z.boolean().optional(),
    store_report: z.boolean().optional(),
    retention: retentionSchema.optional(),
    idempotency_key: idempotencyKeySchema.optional(),
    async: z.boolean().optional(),
    wait_seconds: z.number().int().min(0).max(60).optional(),
    resume: z.boolean().optional(),
  })
  .strict();

export const searchInputSchema = z
  .object({
    archive_id: archiveIdSchema,
    url: z.string().min(1).max(2048).optional(),
    url_prefix: z.string().max(2048).optional(),
    surt_prefix: z.string().max(2048).optional(),
    text: z.string().min(1).max(256).optional(),
    from: timestampSchema.optional(),
    to: timestampSchema.optional(),
    mime: z.string().max(128).optional(),
    status: z.number().int().min(100).max(599).optional(),
    record_type: z.enum(["response", "revisit", "resource", "request", "metadata", "warcinfo"]).optional(),
    sort: z.enum(["surt_time", "time_asc", "time_desc"]).optional(),
    limit: z.number().int().min(1).max(500).optional(),
    cursor: z.string().max(2048).optional(),
  })
  .strict();

export const getSnapshotInputSchema = z
  .object({
    archive_id: archiveIdSchema,
    snapshot_id: snapshotIdSchema.optional(),
    url: z.string().min(1).max(2048).optional(),
    timestamp: timestampSchema.optional(),
    include_body: z.boolean().optional(),
    max_body_bytes: z.number().int().min(1).max(262144).optional(),
    body_encoding: z.enum(["auto", "utf8", "base64"]).optional(),
  })
  .strict();

const selectorSchema = z
  .object({
    archive_id: archiveIdSchema,
    snapshot_id: snapshotIdSchema.optional(),
    url: z.string().min(1).max(2048).optional(),
    timestamp: timestampSchema.optional(),
  })
  .strict();

export const compareInputSchema = z
  .object({
    left: selectorSchema,
    right: selectorSchema,
    mode: z.enum(["auto", "text", "metadata"]).optional(),
    max_diff_bytes: z.number().int().min(0).max(131072).optional(),
    context_lines: z.number().int().min(0).max(10).optional(),
    ignore_whitespace: z.boolean().optional(),
  })
  .strict();

const corpusFilterSchema = z
  .object({
    url_prefix: z.string().max(2048).optional(),
    from: timestampSchema.optional(),
    to: timestampSchema.optional(),
    mime: z.string().max(128).optional(),
    status_min: z.number().int().min(100).max(599).optional(),
    status_max: z.number().int().min(100).max(599).optional(),
  })
  .strict();

const jobControlFields = {
  idempotency_key: idempotencyKeySchema.optional(),
  async: z.boolean().optional(),
  wait_seconds: z.number().int().min(0).max(60).optional(),
  resume: z.boolean().optional(),
};

export const extractInputSchema = z
  .object({
    archive_id: archiveIdSchema,
    filter: corpusFilterSchema.optional(),
    min_chars: z.number().int().min(0).max(100000).optional(),
    max_chars: z.number().int().min(1000).max(2000000).optional(),
    allowed_languages: z.array(z.string().max(16)).max(32).optional(),
    dedup: z.enum(["none", "exact", "simhash", "minhash", "hybrid"]).optional(),
    max_documents: z.number().int().min(1).max(100000).optional(),
    max_body_bytes: z.number().int().min(1).max(16777216).optional(),
    preview_documents: z.number().int().min(0).max(50).optional(),
    artifact_format: z.enum(["jsonl", "jsonl.gz"]).optional(),
    retention: retentionSchema.optional(),
    require_valid: z.boolean().optional(),
    ...jobControlFields,
  })
  .strict();

export const qualityInputSchema = z
  .object({
    archive_id: archiveIdSchema.optional(),
    corpus_artifact_id: corpusArtifactIdSchema.optional(),
    filter: corpusFilterSchema.optional(),
    min_chars: z.number().int().min(0).max(100000).optional(),
    max_chars: z.number().int().min(1000).max(2000000).optional(),
    max_documents: z.number().int().min(1).max(1000000).optional(),
    preview_examples: z.number().int().min(0).max(20).optional(),
    store_report: z.boolean().optional(),
    retention: retentionSchema.optional(),
    ...jobControlFields,
  })
  .strict();

export const dedupInputSchema = z
  .object({
    corpus_artifact_id: corpusArtifactIdSchema,
    method: z.enum(["exact", "simhash", "minhash", "hybrid"]).optional(),
    simhash_max_hamming: z.number().int().min(0).max(16).optional(),
    minhash_threshold: z.number().min(0.5).max(1.0).optional(),
    keep: z.enum(["first", "longest", "highest_quality"]).optional(),
    preview_clusters: z.number().int().min(0).max(100).optional(),
    max_documents: z.number().int().min(1).max(1000000).optional(),
    retention: retentionSchema.optional(),
    ...jobControlFields,
  })
  .strict();

const exportFieldSchema = z.enum([
  "record_id",
  "url",
  "surt",
  "date",
  "title",
  "language",
  "text",
  "char_count",
  "word_count",
  "alpha_ratio",
  "duplicate_line_ratio",
  "unique_token_ratio",
  "quality_score",
  "content_sha256",
  "simhash",
  "warc_offset",
  "warc_length",
]);

export const exportInputSchema = z
  .object({
    corpus_artifact_id: corpusArtifactIdSchema,
    format: z.enum(["jsonl", "jsonl.gz"]).optional(),
    fields: z.array(exportFieldSchema).min(1).max(17).refine((value) => new Set(value).size === value.length, "fields must be unique").optional(),
    include_provenance: z.boolean().optional(),
    max_documents: z.number().int().min(1).max(1000000).optional(),
    max_bytes: z.number().int().min(1).max(1073741824).optional(),
    split_bytes: z.union([z.number().int().min(1048576).max(1073741824), z.null()]).optional(),
    name: z.string().max(64).regex(/^[A-Za-z0-9._-]+$/, "name must match ^[A-Za-z0-9._-]+$").optional(),
    retention: retentionSchema.optional(),
    ...jobControlFields,
  })
  .strict();

export const getJobStatusInputSchema = z
  .object({
    job_id: jobIdSchema,
    wait_seconds: z.number().int().min(0).max(60).optional(),
    include_result: z.boolean().optional(),
    include_artifacts: z.boolean().optional(),
  })
  .strict();

export const cancelJobInputSchema = z
  .object({
    job_id: jobIdSchema,
    reason: z.string().max(500).optional(),
    grace_seconds: z.number().int().min(0).max(30).optional(),
  })
  .strict();

export type RegisterInput = z.infer<typeof registerInputSchema>;
export type InspectInput = z.infer<typeof inspectInputSchema>;
export type ValidateInput = z.infer<typeof validateInputSchema>;
export type SearchInput = z.infer<typeof searchInputSchema>;
export type GetSnapshotInput = z.infer<typeof getSnapshotInputSchema>;
export type CompareInput = z.infer<typeof compareInputSchema>;
export type ExtractInput = z.infer<typeof extractInputSchema>;
export type QualityInput = z.infer<typeof qualityInputSchema>;
export type DedupInput = z.infer<typeof dedupInputSchema>;
export type ExportInput = z.infer<typeof exportInputSchema>;
export type GetJobStatusInput = z.infer<typeof getJobStatusInputSchema>;
export type CancelJobInput = z.infer<typeof cancelJobInputSchema>;
