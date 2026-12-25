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

export interface ExecutionAdapter {
  readonly kind: "cli" | "native";
  resolveCommand(): Promise<AdapterCommand>;
  version(): Promise<string | null>;
  cachedVersion(): string | null;
  inspect(path: string, options?: { signal?: AbortSignal }): Promise<InspectOutput>;
  validate(path: string, mode: "strict" | "compat", options?: { signal?: AbortSignal }): Promise<ValidateOutput>;
  index(path: string, outPath: string, archiveId: string, options?: { signal?: AbortSignal }): Promise<IndexOutput>;
  snapshot(request: SnapshotRequest, options?: { signal?: AbortSignal }): Promise<SnapshotOutput>;
  killAll(): void;
}
