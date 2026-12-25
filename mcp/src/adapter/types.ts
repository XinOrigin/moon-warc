import type { ArchiveFormat } from "../archive.js";

export interface AdapterRunResult {
  argv: string[];
  exitCode: number | null;
  signal: NodeJS.Signals | null;
  stdout: string;
  stderr: string;
  stdoutBytes: number;
  stderrBytes: number;
  durationMs: number;
  timedOut: boolean;
  outputLimitExceeded: "stdout" | "stderr" | null;
  spawnError: NodeJS.ErrnoException | null;
}

export interface AdapterCommand {
  file: string;
  args: string[];
  cwd: string;
  mode: "binary" | "moon-run";
}

export interface InspectOutput {
  file: string;
  format: ArchiveFormat;
  size_bytes: number;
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
  wacz?: {
    wacz_version: string;
    title?: string | null;
    entry_count: number;
    resource_count: number;
    page_count: number;
    cdxj_entry_count: number;
    range_verified_records: number;
    archive_paths?: string[];
    index_paths?: string[];
    datapackage_digest: string;
  };
  noise_lines?: number;
}

export interface ValidateDiagnosticOutput {
  severity: "error" | "warning";
  code: string;
  record_index?: number;
  offset?: number;
  message: string;
}

export interface ValidateOutput {
  file?: string;
  format?: string;
  mode?: string;
  valid: boolean;
  record_count?: number;
  error_count?: number;
  warning_count?: number;
  diagnostics?: ValidateDiagnosticOutput[];
  wacz_verified?: boolean | null;
  wacz_version?: string | null;
  error?: string;
  [key: string]: unknown;
}

export interface IndexRecord {
  snapshot_id: string;
  record_id: string | null;
  offset: number;
  length: number;
  url: string;
  surt: string;
  timestamp: string;
  mime: string | null;
  status: number | null;
  digest: string | null;
  record_type: string;
  filename: string;
}

export interface IndexOutput {
  records: IndexRecord[];
  raw: string;
}

export interface SnapshotRequest {
  path: string;
  snapshotId?: string;
  archiveId?: string;
  url?: string;
  timestamp?: string;
  maxBodyBytes?: number;
  includeBody?: boolean;
  bodyEncoding?: "auto" | "utf8" | "base64";
}

export interface SnapshotOutput {
  snapshot_id?: string;
  url: string;
  surt?: string;
  timestamp: string;
  record_type: string;
  http_status?: number | null;
  mime?: string | null;
  record_id?: string | null;
  offset: number;
  length: number;
  digest?: string | null;
  headers?: Record<string, string>;
  body?: {
    encoding: "utf8" | "base64";
    data: string;
    bytes: number;
    total_bytes: number;
    sha256: string;
    truncated: boolean;
    decoded: boolean;
    content_encoding: string | null;
  } | null;
}

export interface ExtractRequest {
  path: string;
  outputPath: string;
  dedup: "none" | "exact" | "simhash" | "minhash" | "hybrid";
  minChars: number;
  maxChars: number;
  maxDocs: number;
  urlPrefix?: string;
  from?: string;
  to?: string;
  mime?: string;
  statusMin?: number;
  statusMax?: number;
  allowedLanguages?: string[];
  maxBodyBytes: number;
  artifactFormat: "jsonl" | "jsonl.gz";
}

export interface ExtractDroppedOutput {
  non_html: number;
  http_status: number;
  too_short: number;
  low_quality: number;
  language: number;
  exact_dup: number;
  near_dup: number;
  unsupported_encoding?: number;
}

export interface ExtractOutput {
  ok?: boolean;
  file?: string;
  output?: string;
  format?: string;
  records: number;
  html_candidates?: number;
  kept_documents: number;
  dropped: ExtractDroppedOutput;
  jsonl_bytes: number;
  total_input_bytes?: number;
  total_output_chars?: number;
  languages?: Record<string, number>;
  [key: string]: unknown;
}

export interface DedupRequest {
  path: string;
  outputPath: string;
  reportPath: string;
  method: "exact" | "simhash" | "minhash" | "hybrid";
  simhashMaxHamming: number;
  minhashThreshold: number;
  keep: "first" | "longest" | "highest_quality";
  previewClusters: number;
  maxDocuments: number;
}

export interface DedupClusterOutput {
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

export interface DedupOutput {
  schema?: string;
  input?: string;
  output?: string;
  report?: string;
  method: "exact" | "simhash" | "minhash" | "hybrid";
  simhash_max_hamming?: number;
  minhash_threshold?: number;
  keep?: string;
  documents_in: number;
  documents_kept: number;
  documents_dropped: number;
  dropped: { exact: number; simhash: number; minhash: number };
  clusters: DedupClusterOutput[];
  clusters_truncated: boolean;
  mapping?: unknown[];
  [key: string]: unknown;
}

export interface QualityRequest {
  path: string;
  previewExamples: number;
  maxDocuments: number;
  reportPath?: string;
}

export interface QualityExampleOutput {
  url: string;
  title: string | null;
  language: string;
  quality_score: number;
  char_count: number;
}

export interface QualityOutput {
  file?: string;
  source?: { kind?: string; path?: string };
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
  warnings?: string[];
  examples?: QualityExampleOutput[];
  [key: string]: unknown;
}

export interface ExportRequest {
  path: string;
  outputPath: string;
  manifestPath: string;
  format: "jsonl" | "jsonl.gz";
  fields?: string[];
  includeProvenance: boolean;
  splitBytes?: number | null;
  name: string;
  maxDocuments: number;
  maxBytes: number;
  archiveId?: string;
  archiveSha256?: string;
  corpusArtifactId?: string;
}

export interface ExportPartOutput {
  part: number;
  artifact_id?: string | null;
  filename: string;
  path?: string;
  documents: number;
  size_bytes: number;
  sha256: string;
}

export interface ExportManifestOutput {
  schema: string;
  created_at: string;
  name: string;
  format: "jsonl" | "jsonl.gz";
  documents: number;
  bytes: number;
  parts: Array<{ part: number; filename: string; documents: number; size_bytes: number; sha256: string }>;
  source: { corpus_artifact_id: string | null; archive_id: string | null; archive_sha256: string | null };
  fields: string[];
  include_provenance: boolean;
  provenance: Record<string, unknown>;
  license_note: string;
  [key: string]: unknown;
}

export interface ExportOutput {
  ok?: boolean;
  file?: string;
  output?: string;
  manifest_path?: string;
  dataset: {
    name: string;
    format: "jsonl" | "jsonl.gz";
    documents: number;
    bytes: number;
    parts: ExportPartOutput[];
    manifest_artifact_id?: string | null;
    manifest: ExportManifestOutput;
  };
  [key: string]: unknown;
}

export interface ExecutionAdapter {
  readonly kind: "cli" | "native";
  resolveCommand(): Promise<AdapterCommand>;
  version(): Promise<string | null>;
  cachedVersion(): string | null;
  inspect(path: string, options?: { signal?: AbortSignal }): Promise<InspectOutput>;
  validate(path: string, mode: "strict" | "compat", options?: { signal?: AbortSignal }): Promise<ValidateOutput>;
  index(path: string, outPath: string, archiveId: string, options?: { signal?: AbortSignal }): Promise<IndexOutput>;
  snapshot(request: SnapshotRequest, options?: { signal?: AbortSignal; timeoutMs?: number }): Promise<SnapshotOutput>;
  extract(request: ExtractRequest, options?: { signal?: AbortSignal }): Promise<ExtractOutput>;
  dedup(request: DedupRequest, options?: { signal?: AbortSignal }): Promise<DedupOutput>;
  quality(request: QualityRequest, options?: { signal?: AbortSignal }): Promise<QualityOutput>;
  export(request: ExportRequest, options?: { signal?: AbortSignal }): Promise<ExportOutput>;
  killAll(): void;
}
