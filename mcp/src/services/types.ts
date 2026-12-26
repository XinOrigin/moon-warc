import type { ArchiveFormat } from "../archive.js";
import type { ArtifactRef, JobHandle, Progress, Warning } from "../result.js";
import type { JobRow, JobState, RetentionClass, Visibility } from "../store/sqlite.js";

export type Scope = "read" | "write" | "run" | "cancel" | "admin";

export interface ServiceContext {
  tenant_id: string;
  agent_id: string;
  scopes: Scope[];
  request_id: string;
  transport: "stdio" | "http";
  deadline_ms?: number;
  signal?: AbortSignal;
  submit_rate_checked?: boolean;
}

export type ArtifactKind =
  | "validation_report"
  | "inspect_report"
  | "cdxj_index"
  | "corpus_jsonl"
  | "corpus_quality_report"
  | "dedup_report"
  | "dataset_export"
  | "dataset_manifest"
  | "snapshot_body"
  | "comparison_report";

export interface JobOptions {
  idempotency_key?: string;
  async?: boolean;
  wait_seconds?: number;
  resume?: boolean;
}

export interface RegisterArchiveInput {
  source: { kind: "path"; path: string } | { kind: "url"; url: string };
  format_hint?: ArchiveFormat;
  title?: string;
  visibility?: Visibility;
  metadata?: Record<string, string>;
  idempotency_key?: string;
}

export interface ArchiveRecord {
  archive_id: string;
  tenant_id: string;
  owner_agent_id: string;
  visibility: Visibility;
  sha256: string;
  size_bytes: number;
  format: ArchiveFormat;
  source: {
    kind: "path" | "url";
    path?: string;
    url?: string;
    final_url?: string;
    fetched_bytes?: number;
    content_type?: string;
  };
  title: string | null;
  metadata: Record<string, string>;
  created_at: string;
  deduplicated: boolean;
  idempotency_replayed?: boolean;
}

export interface InspectArchiveInput {
  archive_id: string;
  include_wacz?: boolean;
}

export interface InspectReport {
  archive_id: string;
  format: ArchiveFormat;
  size_bytes: number;
  sha256: string;
  records: number;
  types: Record<string, number>;
  offsets: {
    first: number | null;
    last: number | null;
    total_record_bytes: number;
    total_payload_bytes: number;
    min_record_length: number | null;
    max_record_length: number | null;
  };
  wacz: {
    wacz_version: string;
    title: string | null;
    entry_count: number;
    resource_count: number;
    page_count: number;
    cdxj_entry_count: number;
    range_verified_records: number;
    archive_paths: string[];
    index_paths: string[];
    datapackage_digest: string;
    lists_truncated: boolean;
  } | null;
  warnings?: Warning[];
}

export interface ValidateArchiveInput extends JobOptions {
  archive_id: string;
  mode?: "strict" | "compat";
  max_diagnostics?: number;
  include_wacz?: boolean;
  store_report?: boolean;
  retention?: RetentionClass;
}

export interface ValidateDiagnostic {
  severity: "error" | "warning";
  code: string;
  record_index: number;
  offset: number;
  message: string;
}

export interface ValidateReport {
  archive_id: string;
  format: ArchiveFormat;
  mode: "strict" | "compat";
  valid: boolean;
  record_count: number;
  error_count: number;
  warning_count: number;
  diagnostics: ValidateDiagnostic[];
  diagnostics_truncated: boolean;
  wacz_verified: boolean | null;
  wacz_version: string | null;
  artifact: ArtifactRef | null;
}

export interface JobProvenanceMeta {
  request_id: string;
  generated_at: string;
}

export interface JobProvenanceExtras {
  archiveId?: string;
  archiveSha256?: string;
  jobId?: string;
  artifactIds?: string[];
}

export type JobSubmission<T> =
  | {
      status: "completed";
      result: T;
      job_id: string;
      idempotency_replayed?: boolean;
      provenance_meta?: JobProvenanceMeta;
      provenance_extras?: JobProvenanceExtras;
    }
  | {
      status: "accepted";
      job: JobHandle;
      provenance_meta?: JobProvenanceMeta;
      provenance_extras?: JobProvenanceExtras;
    };

export interface SnapshotSummary {
  snapshot_id: string;
  url: string;
  surt: string;
  timestamp: string;
  record_type: string;
  http_status: number | null;
  mime: string | null;
  digest: string | null;
  offset: number;
  length: number;
  record_id: string | null;
}

export interface SnapshotPage {
  archive_id: string;
  items: SnapshotSummary[];
  next_cursor: string | null;
  has_more: boolean;
  total_estimate: number | null;
  index: { built_at: string; records: number };
}

export interface SearchSnapshotsInput {
  archive_id: string;
  url?: string;
  url_prefix?: string;
  surt_prefix?: string;
  text?: string;
  from?: string;
  to?: string;
  mime?: string;
  status?: number;
  record_type?: "response" | "revisit" | "resource" | "request" | "metadata" | "warcinfo";
  sort?: "surt_time" | "time_asc" | "time_desc";
  limit?: number;
  cursor?: string;
}

export interface IndexStatus {
  archive_id: string;
  indexed: boolean;
  indexed_at: string | null;
  records: number | null;
  source_sha256: string;
}

export interface SnapshotSelector {
  archive_id: string;
  snapshot_id?: string;
  url?: string;
  timestamp?: string;
}

export interface GetSnapshotInput {
  archive_id: string;
  snapshot_id?: string;
  url?: string;
  timestamp?: string;
  include_body?: boolean;
  max_body_bytes?: number;
  body_encoding?: "auto" | "utf8" | "base64";
}

export interface SnapshotBody {
  encoding: "utf8" | "base64";
  data: string;
  bytes: number;
  total_bytes: number;
  sha256: string;
  truncated: boolean;
  decoded: boolean;
  content_encoding: string | null;
}

export interface SnapshotDetail {
  archive_id: string;
  snapshot_id: string;
  url: string;
  surt: string;
  timestamp: string;
  record_type: string;
  http_status: number | null;
  mime: string | null;
  record_id: string | null;
  offset: number;
  length: number;
  digest: string | null;
  headers: Record<string, string>;
  body: SnapshotBody | null;
}

export interface CompareSnapshotsInput {
  left: SnapshotSelector;
  right: SnapshotSelector;
  mode?: "auto" | "text" | "metadata";
  max_diff_bytes?: number;
  context_lines?: number;
  ignore_whitespace?: boolean;
}

export interface SnapshotDetailSummary {
  archive_id: string;
  snapshot_id: string;
  url: string;
  timestamp: string;
  http_status: number | null;
  mime: string | null;
  body_bytes: number;
  body_sha256: string;
}

export interface ComparisonReport {
  left: SnapshotDetailSummary;
  right: SnapshotDetailSummary;
  metadata_diff: {
    changed: Array<{ field: string; left: unknown; right: unknown }>;
    unchanged: string[];
  };
  body: {
    equal: boolean;
    mode: "text" | "metadata";
    diff_mode: "myers" | "linear" | null;
    similarity: number | null;
    lines_added: number;
    lines_removed: number;
    diff: string | null;
    diff_truncated: boolean;
    left_sha256: string;
    right_sha256: string;
  };
  summary: string;
}

export interface Page<T> {
  items: T[];
  next_cursor: string | null;
  has_more: boolean;
  total_estimate: number | null;
}

export interface JobStatus {
  job_id: string;
  tool: string;
  state: JobState;
  attempt: number;
  max_attempts: number;
  progress: Progress;
  created_at: string;
  started_at: string | null;
  updated_at: string;
  finished_at: string | null;
  cancel_requested: boolean;
  resumable: boolean;
  result: unknown | null;
  artifacts: ArtifactRef[];
  artifacts_truncated: boolean;
  error: { code: string; message: string; retryable: boolean; details?: Record<string, unknown> } | null;
  provenance?: import("../result.js").Provenance;
}

export interface CancelJobResult extends JobStatus {
  already_terminal: boolean;
  poll_after_ms?: number;
}

export interface ArtifactRecord extends ArtifactRef {
  tenant_id: string;
  agent_id: string;
  job_id: string | null;
  archive_id: string | null;
  filename: string;
  storage_key: string;
  visibility: Visibility;
  created_at: string;
  deleted_at: string | null;
  provenance: import("../result.js").Provenance;
}

export interface ArtifactPutInput {
  tenant_id: string;
  agent_id: string;
  job_id?: string;
  archive_id?: string;
  kind: ArtifactKind;
  media_type: string;
  encoding: "identity" | "gzip";
  filename: string;
  source_path: string;
  retention_class: RetentionClass;
  visibility: Visibility;
  provenance: import("../result.js").Provenance;
  partial?: boolean;
}

export interface ArchiveService {
  register(input: RegisterArchiveInput, ctx: ServiceContext): Promise<ArchiveRecord>;
  inspect(input: InspectArchiveInput, ctx: ServiceContext): Promise<InspectReport>;
  validate(input: ValidateArchiveInput, ctx: ServiceContext): Promise<JobSubmission<ValidateReport>>;
  get(input: { archive_id: string }, ctx: ServiceContext): Promise<ArchiveRecord>;
  list(
    input: { cursor?: string; limit?: number; visibility?: "private" | "tenant" | "all" },
    ctx: ServiceContext,
  ): Promise<Page<ArchiveRecord>>;
  delete(input: { archive_id: string }, ctx: ServiceContext): Promise<{ archive_id: string; deleted_at: string }>;
  openBlob(
    input: { archive_id: string },
    ctx: ServiceContext,
  ): Promise<{ path: string; size_bytes: number; sha256: string }>;
}

export interface SearchService {
  searchSnapshots(input: SearchSnapshotsInput, ctx: ServiceContext): Promise<SnapshotPage>;
  ensureIndex(input: { archive_id: string }, ctx: ServiceContext): Promise<IndexStatus>;
  getSnapshotRef(input: { archive_id: string; snapshot_id: string }, ctx: ServiceContext): Promise<SnapshotSummary>;
}

export interface ReplayService {
  getSnapshot(input: GetSnapshotInput, ctx: ServiceContext): Promise<SnapshotDetail>;
  compareSnapshots(input: CompareSnapshotsInput, ctx: ServiceContext): Promise<ComparisonReport>;
  replayRemote(input: unknown, ctx: ServiceContext): Promise<never>;
}

export interface CorpusFilter {
  url_prefix?: string;
  from?: string;
  to?: string;
  mime?: string;
  status_min?: number;
  status_max?: number;
}

export interface ExtractContentInput extends JobOptions {
  archive_id: string;
  filter?: CorpusFilter;
  min_chars?: number;
  max_chars?: number;
  allowed_languages?: string[];
  dedup?: "none" | "exact" | "simhash" | "minhash" | "hybrid";
  max_documents?: number;
  max_body_bytes?: number;
  preview_documents?: number;
  artifact_format?: "jsonl" | "jsonl.gz";
  retention?: RetentionClass;
  require_valid?: boolean;
}

export interface ExtractDropped {
  non_html: number;
  http_status: number;
  too_short: number;
  low_quality: number;
  language: number;
  exact_dup: number;
  near_dup: number;
  unsupported_encoding: number;
}

export interface ExtractPreviewDocument {
  record_id: string;
  url: string;
  surt: string;
  date: string;
  title: string | null;
  language: string;
  text: string;
  char_count: number;
  word_count: number;
  alpha_ratio: number;
  duplicate_line_ratio: number;
  unique_token_ratio: number;
  quality_score: number;
  content_sha256: string;
  simhash: string;
  warc_offset: number;
  warc_length: number;
}

export interface ExtractContentResult {
  archive_id: string;
  summary: {
    records_scanned: number;
    html_candidates: number;
    documents_extracted: number;
    documents_dropped: number;
    dropped: ExtractDropped;
    total_input_bytes: number;
    total_output_chars: number;
    languages: Record<string, number>;
  };
  documents_preview: ExtractPreviewDocument[];
  preview_truncated: boolean;
  artifact: ArtifactRef;
}

export interface AnalyzeQualityInput extends JobOptions {
  archive_id?: string;
  corpus_artifact_id?: string;
  filter?: CorpusFilter;
  min_chars?: number;
  max_chars?: number;
  max_documents?: number;
  preview_examples?: number;
  store_report?: boolean;
  retention?: RetentionClass;
}

export interface QualityReport {
  source: { kind: "archive" | "artifact"; archive_id?: string; corpus_artifact_id?: string };
  documents: number;
  total_chars: number;
  total_words: number;
  avg_chars: number;
  median_chars: number;
  quality_score: { mean: number; p50: number; p90: number };
  languages: Record<string, number>;
  domains: Array<{ domain: string; documents: number }>;
  quality_histogram: Array<{ bucket: string; count: number }>;
  duplicates: { exact_sha256: number; simhash_near: number; minhash_near: number };
  extraction: {
    records_scanned: number;
    html_candidates: number;
    kept: number;
    dropped: ExtractDropped;
  } | null;
  warnings: string[];
  warnings_truncated: boolean;
  domains_truncated: boolean;
  examples_truncated: boolean;
  examples: Array<{ url: string; title: string | null; language: string; quality_score: number; char_count: number }>;
  artifact: ArtifactRef | null;
}

export interface DeduplicateInput extends JobOptions {
  corpus_artifact_id: string;
  method?: "exact" | "simhash" | "minhash" | "hybrid";
  simhash_max_hamming?: number;
  minhash_threshold?: number;
  keep?: "first" | "longest" | "highest_quality";
  preview_clusters?: number;
  max_documents?: number;
  retention?: RetentionClass;
}

export interface DedupCluster {
  cluster_id: string;
  kept_document: { record_id: string; url: string; content_sha256: string };
  duplicates: Array<{
    record_id: string;
    url: string;
    content_sha256: string;
    reason: "exact" | "simhash" | "minhash";
    distance?: number;
    similarity?: number;
  }>;
  size: number;
}

export interface DedupResult {
  input_artifact_id: string;
  method: "exact" | "simhash" | "minhash" | "hybrid";
  documents_in: number;
  documents_kept: number;
  documents_dropped: number;
  dropped: { exact: number; simhash: number; minhash: number };
  clusters: DedupCluster[];
  clusters_truncated: boolean;
  artifacts: {
    deduplicated_corpus: ArtifactRef;
    dedup_report: ArtifactRef;
  };
}

export interface ExportDatasetInput extends JobOptions {
  corpus_artifact_id: string;
  format?: "jsonl" | "jsonl.gz";
  fields?: string[];
  include_provenance?: boolean;
  max_documents?: number;
  max_bytes?: number;
  split_bytes?: number | null;
  name?: string;
  retention?: RetentionClass;
}

export interface DatasetPart {
  part: number;
  artifact_id: string;
  filename: string;
  documents: number;
  size_bytes: number;
  sha256: string;
}

export interface DatasetManifest {
  schema: "moon-warc.dataset/1";
  created_at: string;
  name: string;
  format: "jsonl" | "jsonl.gz";
  documents: number;
  bytes: number;
  parts: Array<{ part: number; filename: string; documents: number; size_bytes: number; sha256: string }>;
  source: { corpus_artifact_id: string; archive_id: string | null; archive_sha256: string | null };
  fields: string[];
  include_provenance: boolean;
  provenance: import("../result.js").Provenance;
  license_note: string;
}

export interface DatasetExportResult {
  dataset: {
    name: string;
    format: "jsonl" | "jsonl.gz";
    documents: number;
    bytes: number;
    parts: DatasetPart[];
    manifest_artifact_id: string;
    manifest: DatasetManifest;
  };
}

export interface CorpusService {
  extractContent(input: ExtractContentInput, ctx: ServiceContext): Promise<JobSubmission<ExtractContentResult>>;
  analyzeQuality(input: AnalyzeQualityInput, ctx: ServiceContext): Promise<JobSubmission<QualityReport>>;
  deduplicate(input: DeduplicateInput, ctx: ServiceContext): Promise<JobSubmission<DedupResult>>;
  exportDataset(input: ExportDatasetInput, ctx: ServiceContext): Promise<JobSubmission<DatasetExportResult>>;
}

export interface SubmitJobResult {
  job: JobRow;
  created: boolean;
  idempotency_replayed: boolean;
}

export interface ResumeJobResult extends JobStatus {
  resumed: boolean;
}

export interface JobRunHelpers {
  meta: JobProvenanceMeta;
  updateProgress(progress: Progress): void;
  writeCheckpoint(patch: Record<string, unknown>): void;
  putArtifact(input: ArtifactPutInput): Promise<ArtifactRecord>;
  deleteArtifact(artifactId: string): Promise<void>;
}

export type JobExecutor = (
  job: JobRow,
  ctx: ServiceContext,
  signal: AbortSignal,
  helpers: JobRunHelpers,
) => Promise<unknown>;

export interface JobService {
  submit(input: {
    tool_name: string;
    archive_id?: string;
    request: unknown;
    request_hash: string;
    idempotency_key?: string;
    max_attempts?: number;
    priority?: number;
    wake?: boolean;
  }, ctx: ServiceContext): Promise<SubmitJobResult>;
  get(input: { job_id: string; include_result?: boolean; include_artifacts?: boolean }, ctx: ServiceContext): Promise<JobStatus>;
  wait(input: { job_id: string; wait_seconds: number; include_result?: boolean; include_artifacts?: boolean }, ctx: ServiceContext): Promise<JobStatus>;
  cancel(input: { job_id: string; reason?: string; grace_seconds?: number }, ctx: ServiceContext): Promise<CancelJobResult>;
  resume(input: { job_id: string; wake?: boolean }, ctx: ServiceContext): Promise<ResumeJobResult>;
  list(input: { state?: JobState; cursor?: string; limit?: number }, ctx: ServiceContext): Promise<Page<JobStatus>>;
  reap(input: { now: string }, ctx: ServiceContext): Promise<{ interrupted: number; expired_artifacts: number }>;
  registerExecutor(toolName: string, executor: JobExecutor): void;
  wake(): void;
  stop(): void;
  checkSubmitRate(tenantId: string, agentId: string, count?: number): { allowed: boolean; retryAfterMs: number };
}

export interface ArtifactService {
  put(input: ArtifactPutInput, ctx: ServiceContext): Promise<ArtifactRecord>;
  stat(input: { artifact_id: string }, ctx: ServiceContext): Promise<ArtifactRecord>;
  open(input: { artifact_id: string; max_bytes?: number }, ctx: ServiceContext): Promise<{ data: Buffer; truncated: boolean; artifact: ArtifactRecord }>;
  readText(input: { artifact_id: string; max_bytes?: number }, ctx: ServiceContext): Promise<{ text: string; truncated: boolean; artifact: ArtifactRecord }>;
  list(input: { job_id?: string; archive_id?: string; kind?: ArtifactKind; cursor?: string; limit?: number }, ctx: ServiceContext): Promise<Page<ArtifactRecord>>;
  delete(input: { artifact_id: string }, ctx: ServiceContext): Promise<{ artifact_id: string; deleted_at: string }>;
  verify(input: { artifact_id: string }, ctx: ServiceContext): Promise<{ artifact_id: string; ok: boolean; expected_sha256: string; actual_sha256: string }>;
  resolveFile(input: { artifact_id: string }, ctx: ServiceContext): Promise<{ path: string; artifact: ArtifactRecord }>;
  gc(input: { now: string; dry_run?: boolean }, ctx: ServiceContext): Promise<{ expired: number; deleted: number }>;
}

export interface ServiceWarning extends Warning {}
