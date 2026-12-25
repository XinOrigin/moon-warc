import { createReadStream, createWriteStream } from "node:fs";
import { mkdir, readFile, rm, writeFile } from "node:fs/promises";
import path from "node:path";
import { createInterface } from "node:readline";
import { Transform } from "node:stream";
import { pipeline } from "node:stream/promises";
import { createGunzip } from "node:zlib";
import type { ExecutionAdapter } from "../adapter/types.js";
import type {
  DedupOutput,
  ExportOutput,
  ExtractOutput,
  QualityOutput,
} from "../adapter/types.js";
import { requestHash, stripControlFields } from "../canonical.js";
import { MAX_REPORT_BYTES, type ServerConfig } from "../config.js";
import { AppError, isAppError, sanitizeMessage } from "../errors.js";
import type { Logger } from "../log.js";
import type { Provenance } from "../result.js";
import type { ArchiveRow, JobRow, SqliteMetadataStore, Visibility } from "../store/sqlite.js";
import type { ArtifactServiceImpl } from "./artifacts.js";
import type { DecompressionBudget } from "./decompression.js";
import {
  artifactRecordToRef,
  authorizeArchive,
  ensureBlob,
  nowIso,
  parseJsonObject,
  requireScope,
  tmpDirFor,
} from "./helpers.js";
import { jobErrorFromRow, jobHandleFromRow, jobMeta } from "./jobs.js";
import { buildProvenance } from "./provenance.js";
import type {
  AnalyzeQualityInput,
  ArtifactRecord,
  CorpusFilter,
  CorpusService,
  DatasetExportResult,
  DatasetManifest,
  DatasetPart,
  DedupCluster,
  DedupResult,
  DeduplicateInput,
  ExportDatasetInput,
  ExtractContentInput,
  ExtractContentResult,
  ExtractDropped,
  ExtractPreviewDocument,
  JobProvenanceExtras,
  JobProvenanceMeta,
  JobRunHelpers,
  JobService,
  JobSubmission,
  QualityReport,
  Scope,
  ServiceContext,
} from "./types.js";

const ALL_EXPORT_FIELDS = [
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
] as const;

const DATASET_NAME_PATTERN = /^[A-Za-z0-9._-]{1,64}$/;

function sleep(ms: number): Promise<void> {
  return new Promise((resolve) => setTimeout(resolve, ms));
}

function toInt(value: unknown, fallback = 0): number {
  const n = Number(value);
  return Number.isFinite(n) ? Math.trunc(n) : fallback;
}

function toNumber(value: unknown, fallback = 0): number {
  const n = Number(value);
  return Number.isFinite(n) ? n : fallback;
}

function normalizeDropped(raw: unknown): ExtractDropped {
  const source = raw !== null && typeof raw === "object" ? (raw as Record<string, unknown>) : {};
  return {
    non_html: toInt(source.non_html),
    http_status: toInt(source.http_status),
    too_short: toInt(source.too_short),
    low_quality: toInt(source.low_quality),
    language: toInt(source.language),
    exact_dup: toInt(source.exact_dup),
    near_dup: toInt(source.near_dup),
    unsupported_encoding: toInt(source.unsupported_encoding),
  };
}

function postDropSum(dropped: ExtractDropped): number {
  return (
    dropped.too_short +
    dropped.low_quality +
    dropped.language +
    dropped.exact_dup +
    dropped.near_dup +
    dropped.unsupported_encoding
  );
}

function normalizeLanguages(raw: unknown): Record<string, number> {
  if (raw === null || typeof raw !== "object" || Array.isArray(raw)) {
    return {};
  }
  const out: Record<string, number> = {};
  for (const [key, value] of Object.entries(raw as Record<string, unknown>)) {
    const count = toInt(value);
    if (count > 0) {
      out[key] = count;
    }
  }
  return out;
}

function normalizeHistogram(raw: unknown): Array<{ bucket: string; count: number }> {
  if (!Array.isArray(raw)) {
    return [];
  }
  return raw.map((entry) => {
    const item = entry !== null && typeof entry === "object" ? (entry as Record<string, unknown>) : {};
    return { bucket: String(item.bucket ?? ""), count: toInt(item.count) };
  });
}

function normalizeDomains(raw: unknown): Array<{ domain: string; documents: number }> {
  if (!Array.isArray(raw)) {
    return [];
  }
  return raw.slice(0, 10).map((entry) => {
    const item = entry !== null && typeof entry === "object" ? (entry as Record<string, unknown>) : {};
    return { domain: String(item.domain ?? ""), documents: toInt(item.documents) };
  });
}

function normalizeExamples(raw: unknown, limit: number): QualityReport["examples"] {
  if (!Array.isArray(raw) || limit <= 0) {
    return [];
  }
  return raw.slice(0, limit).map((entry) => {
    const item = entry !== null && typeof entry === "object" ? (entry as Record<string, unknown>) : {};
    return {
      url: String(item.url ?? ""),
      title: typeof item.title === "string" ? item.title : null,
      language: String(item.language ?? "unknown"),
      quality_score: toNumber(item.quality_score),
      char_count: toInt(item.char_count),
    };
  });
}

function normalizePreviewDocument(raw: Record<string, unknown>): ExtractPreviewDocument {
  const text = typeof raw.text === "string" ? raw.text : "";
  return {
    record_id: String(raw.record_id ?? ""),
    url: String(raw.url ?? ""),
    surt: String(raw.surt ?? ""),
    date: String(raw.date ?? ""),
    title: typeof raw.title === "string" ? raw.title : null,
    language: String(raw.language ?? "unknown"),
    text: text.length > 2000 ? text.slice(0, 2000) : text,
    char_count: toInt(raw.char_count),
    word_count: toInt(raw.word_count),
    alpha_ratio: toNumber(raw.alpha_ratio),
    duplicate_line_ratio: toNumber(raw.duplicate_line_ratio),
    unique_token_ratio: toNumber(raw.unique_token_ratio),
    quality_score: toNumber(raw.quality_score),
    content_sha256: String(raw.content_sha256 ?? ""),
    simhash: String(raw.simhash ?? ""),
    warc_offset: toInt(raw.warc_offset),
    warc_length: toInt(raw.warc_length),
  };
}

async function readJsonlLines(filePath: string, gzip: boolean, maxLines: number): Promise<string[]> {
  if (maxLines <= 0) {
    return [];
  }
  const fileStream = createReadStream(filePath);
  const source = gzip ? fileStream.pipe(createGunzip()) : fileStream;
  const reader = createInterface({ input: source, crlfDelay: Infinity });
  const lines: string[] = [];
  try {
    for await (const line of reader) {
      const trimmed = line.trim();
      if (trimmed.length === 0) {
        continue;
      }
      lines.push(trimmed);
      if (lines.length >= maxLines) {
        break;
      }
    }
  } catch (err) {
    throw new AppError("E_ARTIFACT_CORRUPT", "Corpus artifact could not be read.", {
      details: { reason: err instanceof Error ? err.message : String(err) },
    });
  } finally {
    reader.close();
    source.destroy();
    fileStream.destroy();
  }
  return lines;
}

function validateExportInput(input: ExportDatasetInput): void {
  if (input.fields !== undefined) {
    if (!Array.isArray(input.fields) || input.fields.length === 0 || input.fields.length > ALL_EXPORT_FIELDS.length) {
      throw new AppError("E_INVALID_ARGUMENT", "fields must contain 1-17 standard corpus fields.", {
        details: { field: "fields" },
      });
    }
    const seen = new Set<string>();
    for (const field of input.fields) {
      if (!(ALL_EXPORT_FIELDS as readonly string[]).includes(field)) {
        throw new AppError("E_INVALID_ARGUMENT", `Unknown export field: ${field}.`, {
          details: { field: "fields", unknown_field: field },
        });
      }
      if (seen.has(field)) {
        throw new AppError("E_INVALID_ARGUMENT", `Duplicate export field: ${field}.`, {
          details: { field: "fields", duplicate_field: field },
        });
      }
      seen.add(field);
    }
  }
  const name = input.name ?? "dataset";
  if (!DATASET_NAME_PATTERN.test(name)) {
    throw new AppError("E_INVALID_ARGUMENT", "name must be 1-64 characters of [A-Za-z0-9._-].", {
      details: { field: "name" },
    });
  }
  const format = input.format ?? "jsonl.gz";
  if (format !== "jsonl" && format !== "jsonl.gz") {
    throw new AppError("E_INVALID_ARGUMENT", "format must be jsonl or jsonl.gz.", {
      details: { field: "format" },
    });
  }
  const maxDocuments = input.max_documents ?? 100000;
  if (!Number.isInteger(maxDocuments) || maxDocuments < 1 || maxDocuments > 1_000_000) {
    throw new AppError("E_INVALID_ARGUMENT", "max_documents must be in [1, 1000000].", {
      details: { field: "max_documents" },
    });
  }
  const maxBytes = input.max_bytes ?? 536870912;
  if (!Number.isInteger(maxBytes) || maxBytes < 1 || maxBytes > 1_073_741_824) {
    throw new AppError("E_INVALID_ARGUMENT", "max_bytes must be in [1, 1073741824].", {
      details: { field: "max_bytes" },
    });
  }
  if (input.split_bytes !== undefined && input.split_bytes !== null) {
    if (!Number.isInteger(input.split_bytes) || input.split_bytes < 1_048_576 || input.split_bytes > 1_073_741_824) {
      throw new AppError("E_INVALID_ARGUMENT", "split_bytes must be in [1048576, 1073741824].", {
        details: { field: "split_bytes" },
      });
    }
    if (input.split_bytes > maxBytes) {
      throw new AppError("E_INVALID_ARGUMENT", "split_bytes must be <= max_bytes.", {
        details: { field: "split_bytes" },
      });
    }
  }
}

export class CorpusServiceImpl implements CorpusService {
  constructor(
    private readonly store: SqliteMetadataStore,
    private readonly config: ServerConfig,
    private readonly adapter: ExecutionAdapter,
    private readonly artifacts: ArtifactServiceImpl,
    private readonly jobs: JobService,
    private readonly clock: () => Date,
    private readonly logger: Logger,
    private readonly decompression: DecompressionBudget,
  ) {
    this.jobs.registerExecutor("extract_content", (job, ctx, signal, helpers) =>
      this.runExtractJob(job, ctx, signal, helpers),
    );
    this.jobs.registerExecutor("analyze_corpus_quality", (job, ctx, signal, helpers) =>
      this.runQualityJob(job, ctx, signal, helpers),
    );
    this.jobs.registerExecutor("deduplicate_corpus", (job, ctx, signal, helpers) =>
      this.runDedupJob(job, ctx, signal, helpers),
    );
    this.jobs.registerExecutor("export_dataset", (job, ctx, signal, helpers) =>
      this.runExportJob(job, ctx, signal, helpers),
    );
  }

  private internalReadContext(ctx: ServiceContext): ServiceContext {
    if (ctx.scopes.includes("read") || ctx.scopes.includes("admin")) {
      return ctx;
    }
    return { ...ctx, scopes: [...ctx.scopes, "read"] as Scope[] };
  }

  private async preflightArchive(archiveId: string, ctx: ServiceContext): Promise<ArchiveRow> {
    return authorizeArchive(this.store.getArchive(archiveId), archiveId, ctx);
  }

  private async preflightCorpusArtifact(artifactId: string, ctx: ServiceContext): Promise<ArtifactRecord> {
    const { artifact } = await this.artifacts.resolveFile(
      { artifact_id: artifactId },
      this.internalReadContext(ctx),
    );
    if (artifact.kind !== "corpus_jsonl") {
      throw new AppError("E_INVALID_ARGUMENT", "Artifact is not a corpus_jsonl artifact.", {
        details: { field: "corpus_artifact_id", kind: artifact.kind },
      });
    }
    return artifact;
  }

  private async makeJobTmp(job: JobRow, ctx: ServiceContext): Promise<string> {
    const dir = tmpDirFor(this.config.homeDir, ctx.tenant_id, job.job_id);
    await mkdir(dir, { recursive: true, mode: 0o700 });
    return dir;
  }

  private async materializeCorpus(
    artifactId: string,
    ctx: ServiceContext,
    tmpDir: string,
    jobId: string,
    signal?: AbortSignal,
  ): Promise<{ path: string; artifact: ArtifactRecord }> {
    const { path: filePath, artifact } = await this.artifacts.resolveFile(
      { artifact_id: artifactId },
      this.internalReadContext(ctx),
    );
    if (artifact.kind !== "corpus_jsonl") {
      throw new AppError("E_INVALID_ARGUMENT", "Artifact is not a corpus_jsonl artifact.", {
        details: { field: "corpus_artifact_id", kind: artifact.kind },
      });
    }
    if (artifact.encoding === "gzip" || artifact.filename.endsWith(".gz")) {
      await this.decompression.consume(
        jobId,
        artifact.archive_id ?? artifact.artifact_id,
        filePath,
        "gzip",
        { signal },
      );
      const dest = path.join(tmpDir, "input.jsonl");
      const maxBytes = this.config.maxDecompressedBytes;
      let total = 0;
      const limiter = new Transform({
        transform(chunk: Buffer, _encoding, callback): void {
          if (signal?.aborted) {
            callback(
              new AppError("E_BUDGET_EXCEEDED", "Operation cancelled.", {
                details: { budget: "cancellation" },
              }),
            );
            return;
          }
          total += chunk.length;
          if (total > maxBytes) {
            callback(
              new AppError("E_LIMIT_EXCEEDED", `Corpus artifact exceeds MAX_DECOMPRESSED_BYTES (${maxBytes}).`, {
                details: { limit: "MAX_DECOMPRESSED_BYTES", max: maxBytes, actual: total },
              }),
            );
            return;
          }
          callback(null, chunk);
        },
      });
      try {
        await pipeline(createReadStream(filePath), createGunzip(), limiter, createWriteStream(dest, { mode: 0o600 }));
      } catch (err) {
        await rm(dest, { force: true }).catch(() => undefined);
        if (isAppError(err)) {
          throw err;
        }
        throw new AppError("E_ARTIFACT_CORRUPT", "Corpus artifact could not be decompressed.", {
          details: { artifact_id: artifact.artifact_id, reason: err instanceof Error ? err.message : String(err) },
        });
      }
      return { path: dest, artifact };
    }
    return { path: filePath, artifact };
  }

  private archiveLink(archiveId: string | null | undefined): { archiveId?: string; archiveSha256?: string } {
    if (archiveId === null || archiveId === undefined) {
      return {};
    }
    const archive = this.store.getArchive(archiveId);
    return archive
      ? { archiveId: archive.archive_id, archiveSha256: archive.sha256 }
      : { archiveId };
  }

  private buildArtifactProvenance(
    tool: string,
    job: JobRow,
    ctx: ServiceContext,
    meta: JobProvenanceMeta,
    options: { archiveId?: string; archiveSha256?: string } = {},
  ): Provenance {
    return buildProvenance({
      config: this.config,
      adapter: this.adapter,
      tool,
      ctx: { ...ctx, request_id: meta.request_id },
      inputsHash: job.request_hash,
      contentTrust: "untrusted",
      generatedAt: meta.generated_at,
      archiveId: options.archiveId,
      archiveSha256: options.archiveSha256,
      jobId: job.job_id,
    });
  }

  private async extrasFor(
    tool: string,
    job: JobRow,
    result: unknown | null,
  ): Promise<JobProvenanceExtras> {
    const extras: JobProvenanceExtras = { jobId: job.job_id };
    if (tool === "extract_content" || (tool === "analyze_corpus_quality" && job.archive_id !== null)) {
      if (job.archive_id !== null) {
        extras.archiveId = job.archive_id;
        const archive = this.store.getArchive(job.archive_id);
        if (archive) {
          extras.archiveSha256 = archive.sha256;
        }
      }
    }
    if (result !== null) {
      if (tool === "extract_content") {
        const r = result as ExtractContentResult;
        extras.artifactIds = [r.artifact.artifact_id];
      } else if (tool === "analyze_corpus_quality") {
        const r = result as QualityReport;
        if (r.artifact) {
          extras.artifactIds = [r.artifact.artifact_id];
        }
      } else if (tool === "deduplicate_corpus") {
        const r = result as DedupResult;
        extras.artifactIds = [r.artifacts.deduplicated_corpus.artifact_id, r.artifacts.dedup_report.artifact_id];
      } else if (tool === "export_dataset") {
        const r = result as DatasetExportResult;
        extras.artifactIds = [...r.dataset.parts.map((part) => part.artifact_id), r.dataset.manifest_artifact_id];
      }
    }
    return extras;
  }

  private async submitAndRun<T>(
    tool: string,
    input: {
      archive_id?: string;
      raw: Record<string, unknown>;
      idempotency_key?: string;
      async?: boolean;
      wait_seconds?: number;
      resume?: boolean;
    },
    ctx: ServiceContext,
  ): Promise<JobSubmission<T>> {
    requireScope(ctx, "run");
    if (input.resume === true && !input.idempotency_key) {
      throw new AppError("E_INVALID_ARGUMENT", "resume requires idempotency_key.", {
        details: { field: "resume", reason: "requires_idempotency_key" },
      });
    }
    const semantic = stripControlFields(input.raw);
    const hash = requestHash(semantic);
    const now = nowIso(this.clock);
    this.store.ensureAgent(ctx.tenant_id, ctx.agent_id, now);
    const submitted = await this.jobs.submit(
      {
        tool_name: tool,
        archive_id: input.archive_id,
        request: semantic,
        request_hash: hash,
        idempotency_key: input.idempotency_key,
      },
      ctx,
    );
    let job: JobRow = submitted.job;
    if (!submitted.created) {
      if (job.state === "succeeded") {
        const result = parseJsonObject<T | null>(job.result_json, null);
        if (result === null) {
          throw new AppError("E_INTERNAL", "Succeeded job has no stored result.", {
            details: { job_id: job.job_id },
          });
        }
        return {
          status: "completed",
          result,
          job_id: job.job_id,
          idempotency_replayed: true,
          provenance_meta: jobMeta(job),
          provenance_extras: await this.extrasFor(tool, job, result),
        };
      }
      if (job.state === "queued" || job.state === "running" || job.state === "cancelling") {
        return {
          status: "accepted",
          job: jobHandleFromRow(job),
          provenance_meta: jobMeta(job),
          provenance_extras: await this.extrasFor(tool, job, null),
        };
      }
      if (job.state === "interrupted" && input.resume !== true) {
        return {
          status: "accepted",
          job: jobHandleFromRow(job),
          provenance_meta: jobMeta(job),
          provenance_extras: await this.extrasFor(tool, job, null),
        };
      }
      if (job.state === "failed" && input.resume !== true) {
        throw this.jobFailure(job);
      }
      if (job.state === "cancelled" && input.resume !== true) {
        throw new AppError("E_JOB_NOT_RESUMABLE", "Job was cancelled; pass resume:true to resume it.", {
          details: {
            state: job.state,
            attempt: job.attempt,
            max_attempts: job.max_attempts,
            job_id: job.job_id,
          },
        });
      }
      const resumed = await this.jobs.resume({ job_id: job.job_id }, ctx);
      if (!resumed.resumed) {
        const current = this.store.getJob(job.job_id) ?? job;
        if (current.state === "succeeded") {
          const result = parseJsonObject<T | null>(current.result_json, null);
          if (result === null) {
            throw new AppError("E_INTERNAL", "Succeeded job has no stored result.", {
              details: { job_id: current.job_id },
            });
          }
          return {
            status: "completed",
            result,
            job_id: current.job_id,
            idempotency_replayed: true,
            provenance_meta: jobMeta(current),
            provenance_extras: await this.extrasFor(tool, current, result),
          };
        }
        if (
          current.state === "queued" ||
          current.state === "running" ||
          current.state === "cancelling" ||
          current.state === "interrupted"
        ) {
          return {
            status: "accepted",
            job: jobHandleFromRow(current),
            provenance_meta: jobMeta(current),
            provenance_extras: await this.extrasFor(tool, current, null),
          };
        }
        throw new AppError("E_JOB_NOT_RESUMABLE", `Job is ${current.state}.`, {
          details: { state: current.state, attempt: current.attempt, max_attempts: current.max_attempts },
        });
      }
      job = this.store.getJob(job.job_id) ?? job;
    } else {
      job = this.store.getJob(job.job_id) ?? job;
    }
    if (input.async === true || input.wait_seconds === 0) {
      return {
        status: "accepted",
        job: jobHandleFromRow(job),
        provenance_meta: jobMeta(job),
        provenance_extras: await this.extrasFor(tool, job, null),
      };
    }
    const waitMs = Math.min(Math.max(input.wait_seconds ?? 30, 0), 60) * 1000;
    const deadline = this.clock().getTime() + waitMs;
    for (;;) {
      const current = this.store.getJob(job.job_id) ?? job;
      if (current.state === "succeeded") {
        const result = parseJsonObject<T | null>(current.result_json, null);
        if (result === null) {
          throw new AppError("E_INTERNAL", "Succeeded job has no stored result.", {
            details: { job_id: current.job_id },
          });
        }
        return {
          status: "completed",
          result,
          job_id: current.job_id,
          provenance_meta: jobMeta(current),
          provenance_extras: await this.extrasFor(tool, current, result),
        };
      }
      if (current.state === "failed") {
        throw this.jobFailure(current);
      }
      if (current.state === "cancelled") {
        throw new AppError("E_JOB_NOT_RESUMABLE", "Job was cancelled.", {
          details: {
            state: current.state,
            attempt: current.attempt,
            max_attempts: current.max_attempts,
            job_id: current.job_id,
          },
        });
      }
      if (current.state === "interrupted") {
        return {
          status: "accepted",
          job: jobHandleFromRow(current),
          provenance_meta: jobMeta(current),
          provenance_extras: await this.extrasFor(tool, current, null),
        };
      }
      if (ctx.signal?.aborted || this.clock().getTime() >= deadline) {
        return {
          status: "accepted",
          job: jobHandleFromRow(current),
          provenance_meta: jobMeta(current),
          provenance_extras: await this.extrasFor(tool, current, null),
        };
      }
      await sleep(50);
    }
  }

  private jobFailure(row: JobRow): AppError {
    const stored = jobErrorFromRow(row);
    if (!stored) {
      return new AppError("E_INTERNAL", "Job failed without an error record.", {
        details: { job_id: row.job_id, state: row.state, attempt: row.attempt, max_attempts: row.max_attempts },
      });
    }
    return new AppError(stored.code, stored.message, {
      retryable: stored.retryable,
      details: {
        ...(stored.details ?? {}),
        job_id: row.job_id,
        state: row.state,
        attempt: row.attempt,
        max_attempts: row.max_attempts,
      },
      hint: stored.hint,
      source: stored.source,
    });
  }

  async extractContent(
    input: ExtractContentInput,
    ctx: ServiceContext,
  ): Promise<JobSubmission<ExtractContentResult>> {
    const row = await this.preflightArchive(input.archive_id, ctx);
    return this.submitAndRun<ExtractContentResult>(
      "extract_content",
      {
        archive_id: row.archive_id,
        raw: input as unknown as Record<string, unknown>,
        idempotency_key: input.idempotency_key,
        async: input.async,
        wait_seconds: input.wait_seconds,
        resume: input.resume,
      },
      ctx,
    );
  }

  async analyzeQuality(
    input: AnalyzeQualityInput,
    ctx: ServiceContext,
  ): Promise<JobSubmission<QualityReport>> {
    requireScope(ctx, "run");
    const hasArchive = typeof input.archive_id === "string" && input.archive_id.length > 0;
    const hasArtifact = typeof input.corpus_artifact_id === "string" && input.corpus_artifact_id.length > 0;
    if (hasArchive === hasArtifact) {
      throw new AppError("E_INVALID_ARGUMENT", "Provide exactly one of archive_id or corpus_artifact_id.", {
        details: { field: "archive_id", reason: "exactly_one_source" },
      });
    }
    if (hasArtifact && (input.filter !== undefined || input.min_chars !== undefined || input.max_chars !== undefined)) {
      throw new AppError("E_INVALID_ARGUMENT", "filter, min_chars, and max_chars are only valid with archive_id.", {
        details: { field: "filter", reason: "archive_source_only" },
      });
    }
    let archiveId: string | undefined;
    if (hasArchive) {
      const row = await this.preflightArchive(input.archive_id as string, ctx);
      archiveId = row.archive_id;
    } else {
      await this.preflightCorpusArtifact(input.corpus_artifact_id as string, ctx);
    }
    return this.submitAndRun<QualityReport>(
      "analyze_corpus_quality",
      {
        archive_id: archiveId,
        raw: input as unknown as Record<string, unknown>,
        idempotency_key: input.idempotency_key,
        async: input.async,
        wait_seconds: input.wait_seconds,
        resume: input.resume,
      },
      ctx,
    );
  }

  async deduplicate(
    input: DeduplicateInput,
    ctx: ServiceContext,
  ): Promise<JobSubmission<DedupResult>> {
    const artifact = await this.preflightCorpusArtifact(input.corpus_artifact_id, ctx);
    return this.submitAndRun<DedupResult>(
      "deduplicate_corpus",
      {
        archive_id: artifact.archive_id ?? undefined,
        raw: input as unknown as Record<string, unknown>,
        idempotency_key: input.idempotency_key,
        async: input.async,
        wait_seconds: input.wait_seconds,
        resume: input.resume,
      },
      ctx,
    );
  }

  async exportDataset(
    input: ExportDatasetInput,
    ctx: ServiceContext,
  ): Promise<JobSubmission<DatasetExportResult>> {
    validateExportInput(input);
    const artifact = await this.preflightCorpusArtifact(input.corpus_artifact_id, ctx);
    return this.submitAndRun<DatasetExportResult>(
      "export_dataset",
      {
        archive_id: artifact.archive_id ?? undefined,
        raw: input as unknown as Record<string, unknown>,
        idempotency_key: input.idempotency_key,
        async: input.async,
        wait_seconds: input.wait_seconds,
        resume: input.resume,
      },
      ctx,
    );
  }

  private async runExtractJob(
    job: JobRow,
    ctx: ServiceContext,
    signal: AbortSignal,
    helpers: JobRunHelpers,
  ): Promise<ExtractContentResult> {
    const input = parseJsonObject<ExtractContentInput>(job.request_json, {} as ExtractContentInput);
    const archiveId = input.archive_id ?? job.archive_id ?? "";
    const row = authorizeArchive(this.store.getArchive(archiveId), archiveId, ctx);
    const blobPath = await ensureBlob(this.config.homeDir, row.tenant_id, row.sha256);
    const tmpDir = await this.makeJobTmp(job, ctx);
    try {
      helpers.updateProgress({ phase: "extract", done: 0, total: null, unit: "records", pct: null });
      if (input.require_valid === true) {
        await this.decompression.consume(job.job_id, row.archive_id, blobPath, row.format, { signal });
        const validation = await this.adapter.validate(blobPath, "strict", { signal });
        if (validation.valid !== true) {
          const codes = (validation.diagnostics ?? [])
            .filter((diag) => diag.severity === "error")
            .map((diag) => String(diag.code ?? "PARSE_ERROR"));
          if (codes.length === 0 && typeof validation.error === "string" && validation.error.length > 0) {
            codes.push(
              /truncat|trailing .*incomplete|unexpectedeof|unexpected eof|eof/i.test(validation.error)
                ? "TRUNCATED_ARCHIVE"
                : "PARSE_ERROR",
            );
          }
          const topCodes = [...new Set(codes)].slice(0, 5);
          throw new AppError("E_VALIDATION_FAILED", "Archive failed strict validation.", {
            source: "cli",
            details: {
              top_codes: topCodes,
              error_count: toInt(validation.error_count, codes.length),
              warning_count: toInt(validation.warning_count, 0),
            },
          });
        }
      }
      const format = input.artifact_format ?? "jsonl";
      const outPath = path.join(tmpDir, format === "jsonl.gz" ? "corpus.jsonl.gz" : "corpus.jsonl");
      const filter: CorpusFilter = input.filter ?? {};
      await this.decompression.consume(job.job_id, row.archive_id, blobPath, row.format, { signal });
      const output: ExtractOutput = await this.adapter.extract(
        {
          path: blobPath,
          outputPath: outPath,
          dedup: input.dedup ?? "none",
          minChars: input.min_chars ?? 80,
          maxChars: input.max_chars ?? 500000,
          maxDocs: input.max_documents ?? 1000,
          urlPrefix: filter.url_prefix,
          from: filter.from,
          to: filter.to,
          mime: filter.mime,
          statusMin: filter.status_min,
          statusMax: filter.status_max,
          allowedLanguages: input.allowed_languages,
          maxBodyBytes: input.max_body_bytes ?? 2097152,
          artifactFormat: format,
        },
        { signal },
      );
      const recordsScanned = toInt(output.records);
      if (recordsScanned > this.config.maxRecords) {
        throw new AppError("E_LIMIT_EXCEEDED", `Archive exceeds MAX_RECORDS (${this.config.maxRecords}).`, {
          details: { limit: "MAX_RECORDS", max: this.config.maxRecords, actual: recordsScanned },
        });
      }
      const dropped = normalizeDropped(output.dropped);
      const documentsExtracted = toInt(output.kept_documents);
      const documentsDropped = postDropSum(dropped);
      const htmlCandidates = toInt(output.html_candidates, documentsExtracted + documentsDropped);
      const previewLimit = Math.min(Math.max(input.preview_documents ?? 10, 0), 50);
      let previewTruncated = documentsExtracted > previewLimit;
      const documentsPreview: ExtractPreviewDocument[] = [];
      if (previewLimit > 0) {
        const lines = await readJsonlLines(outPath, format === "jsonl.gz", previewLimit);
        for (const line of lines) {
          let parsed: unknown;
          try {
            parsed = JSON.parse(line);
          } catch {
            throw new AppError("E_ARTIFACT_CORRUPT", "Corpus artifact contains invalid JSON.", {
              details: { stage: "extract_preview" },
            });
          }
          if (parsed === null || typeof parsed !== "object" || Array.isArray(parsed)) {
            continue;
          }
          const raw = parsed as Record<string, unknown>;
          const text = typeof raw.text === "string" ? raw.text : "";
          if (text.length > 2000) {
            previewTruncated = true;
          }
          documentsPreview.push(normalizePreviewDocument(raw));
        }
      }
      const languages = normalizeLanguages(output.languages);
      const summary: ExtractContentResult["summary"] = {
        records_scanned: recordsScanned,
        html_candidates: htmlCandidates,
        documents_extracted: documentsExtracted,
        documents_dropped: documentsDropped,
        dropped,
        total_input_bytes: toInt(output.total_input_bytes),
        total_output_chars: toInt(output.total_output_chars),
        languages,
      };
      helpers.writeCheckpoint({
        phase: "commit",
        records_processed: recordsScanned,
        documents_written: documentsExtracted,
        temp_files: [path.basename(outPath)],
      });
      const provenance = this.buildArtifactProvenance("extract_content", job, ctx, helpers.meta, {
        archiveId: row.archive_id,
        archiveSha256: row.sha256,
      });
      const artifact = await helpers.putArtifact({
        tenant_id: ctx.tenant_id,
        agent_id: ctx.agent_id,
        job_id: job.job_id,
        archive_id: row.archive_id,
        kind: "corpus_jsonl",
        media_type: "application/x-ndjson",
        encoding: format === "jsonl.gz" ? "gzip" : "identity",
        filename: format === "jsonl.gz" ? "corpus.jsonl.gz" : "corpus.jsonl",
        source_path: outPath,
        retention_class: input.retention ?? "standard",
        visibility: row.visibility,
        provenance,
      });
      helpers.updateProgress({
        phase: "done",
        done: recordsScanned,
        total: recordsScanned,
        unit: "records",
        pct: 100,
      });
      return {
        archive_id: row.archive_id,
        summary,
        documents_preview: documentsPreview,
        preview_truncated: previewTruncated,
        artifact: artifactRecordToRef(artifact),
      };
    } finally {
      await rm(tmpDir, { recursive: true, force: true }).catch(() => undefined);
    }
  }

  private async runQualityJob(
    job: JobRow,
    ctx: ServiceContext,
    signal: AbortSignal,
    helpers: JobRunHelpers,
  ): Promise<QualityReport> {
    const input = parseJsonObject<AnalyzeQualityInput>(job.request_json, {} as AnalyzeQualityInput);
    const tmpDir = await this.makeJobTmp(job, ctx);
    try {
      helpers.updateProgress({ phase: "analyze", done: 0, total: null, unit: "documents", pct: null });
      let corpusPath: string;
      let source: QualityReport["source"];
      let extraction: QualityReport["extraction"] = null;
      let archiveRow: ArchiveRow | null = null;
      let artifactRow: ArtifactRecord | null = null;
      let visibility: Visibility = "private";
      if (input.archive_id) {
        archiveRow = authorizeArchive(this.store.getArchive(input.archive_id), input.archive_id, ctx);
        visibility = archiveRow.visibility;
        const blobPath = await ensureBlob(this.config.homeDir, archiveRow.tenant_id, archiveRow.sha256);
        await this.decompression.consume(job.job_id, archiveRow.archive_id, blobPath, archiveRow.format, { signal });
        const extractPath = path.join(tmpDir, "corpus.jsonl");
        const filter: CorpusFilter = input.filter ?? {};
        const maxDocs = input.max_documents ?? 100000;
        const output = await this.adapter.extract(
          {
            path: blobPath,
            outputPath: extractPath,
            dedup: "none",
            minChars: input.min_chars ?? 80,
            maxChars: input.max_chars ?? 500000,
            maxDocs,
            urlPrefix: filter.url_prefix,
            from: filter.from,
            to: filter.to,
            mime: filter.mime,
            statusMin: filter.status_min,
            statusMax: filter.status_max,
            maxBodyBytes: 2097152,
            artifactFormat: "jsonl",
          },
          { signal },
        );
        corpusPath = extractPath;
        const dropped = normalizeDropped(output.dropped);
        const kept = toInt(output.kept_documents);
        extraction = {
          records_scanned: toInt(output.records),
          html_candidates: toInt(output.html_candidates, kept + postDropSum(dropped)),
          kept,
          dropped,
        };
        source = { kind: "archive", archive_id: archiveRow.archive_id };
      } else {
        const artifactId = input.corpus_artifact_id ?? "";
        const materialized = await this.materializeCorpus(artifactId, ctx, tmpDir, job.job_id, signal);
        corpusPath = materialized.path;
        artifactRow = materialized.artifact;
        visibility = artifactRow.visibility;
        source = { kind: "artifact", corpus_artifact_id: artifactRow.artifact_id };
      }
      const previewExamples = Math.min(Math.max(input.preview_examples ?? 5, 0), 20);
      const quality: QualityOutput = await this.adapter.quality(
        {
          path: corpusPath,
          previewExamples,
          maxDocuments: input.max_documents ?? 100000,
        },
        { signal },
      );
      const report: QualityReport = {
        source,
        documents: toInt(quality.documents),
        total_chars: toInt(quality.total_chars),
        total_words: toInt(quality.total_words),
        avg_chars: toNumber(quality.avg_chars),
        median_chars: toNumber(quality.median_chars),
        quality_score: {
          mean: toNumber(quality.quality_score?.mean),
          p50: toNumber(quality.quality_score?.p50),
          p90: toNumber(quality.quality_score?.p90),
        },
        languages: normalizeLanguages(quality.languages),
        domains: normalizeDomains(quality.domains),
        quality_histogram: normalizeHistogram(quality.quality_histogram),
        duplicates: {
          exact_sha256: toInt(quality.duplicates?.exact_sha256),
          simhash_near: toInt(quality.duplicates?.simhash_near),
          minhash_near: toInt(quality.duplicates?.minhash_near),
        },
        extraction,
        warnings: Array.isArray(quality.warnings)
          ? quality.warnings.slice(0, 20).map((warning) => sanitizeMessage(String(warning), 512))
          : [],
        warnings_truncated: false,
        domains_truncated: false,
        examples_truncated: false,
        examples: normalizeExamples(quality.examples, previewExamples),
        artifact: null,
      };
      if (input.store_report !== false) {
        const reportPath = path.join(tmpDir, "report.json");
        const reportJson = JSON.stringify(report, null, 2);
        const reportBytes = Buffer.byteLength(reportJson, "utf8");
        if (reportBytes > MAX_REPORT_BYTES) {
          throw new AppError("E_LIMIT_EXCEEDED", `Quality report exceeds MAX_REPORT_BYTES (${MAX_REPORT_BYTES}).`, {
            details: { limit: "MAX_REPORT_BYTES", max: MAX_REPORT_BYTES, actual: reportBytes },
          });
        }
        await writeFile(reportPath, reportJson, { mode: 0o600 });
        const provenance = this.buildArtifactProvenance(
          "analyze_corpus_quality",
          job,
          ctx,
          helpers.meta,
          archiveRow
            ? { archiveId: archiveRow.archive_id, archiveSha256: archiveRow.sha256 }
            : this.archiveLink(artifactRow?.archive_id),
        );
        const artifact = await helpers.putArtifact({
          tenant_id: ctx.tenant_id,
          agent_id: ctx.agent_id,
          job_id: job.job_id,
          archive_id: archiveRow?.archive_id ?? artifactRow?.archive_id ?? undefined,
          kind: "corpus_quality_report",
          media_type: "application/json",
          encoding: "identity",
          filename: "report.json",
          source_path: reportPath,
          retention_class: input.retention ?? "standard",
          visibility,
          provenance,
        });
        report.artifact = artifactRecordToRef(artifact);
      }
      helpers.updateProgress({
        phase: "done",
        done: report.documents,
        total: report.documents,
        unit: "documents",
        pct: 100,
      });
      return report;
    } finally {
      await rm(tmpDir, { recursive: true, force: true }).catch(() => undefined);
    }
  }

  private async runDedupJob(
    job: JobRow,
    ctx: ServiceContext,
    signal: AbortSignal,
    helpers: JobRunHelpers,
  ): Promise<DedupResult> {
    const input = parseJsonObject<DeduplicateInput>(job.request_json, {} as DeduplicateInput);
    const tmpDir = await this.makeJobTmp(job, ctx);
    try {
      helpers.updateProgress({ phase: "dedup", done: 0, total: null, unit: "documents", pct: null });
      const materialized = await this.materializeCorpus(input.corpus_artifact_id, ctx, tmpDir, job.job_id, signal);
      const artifactRow = materialized.artifact;
      const method = input.method ?? "hybrid";
      const simhashMaxHamming = input.simhash_max_hamming ?? 3;
      const minhashThreshold = input.minhash_threshold ?? 0.8;
      const keep = input.keep ?? "first";
      const previewClusters = Math.min(Math.max(input.preview_clusters ?? 20, 0), 100);
      const maxDocuments = input.max_documents ?? 100000;
      const outPath = path.join(tmpDir, "dedup.jsonl");
      const reportPath = path.join(tmpDir, "report.json");
      const output: DedupOutput = await this.adapter.dedup(
        {
          path: materialized.path,
          outputPath: outPath,
          reportPath,
          method,
          simhashMaxHamming,
          minhashThreshold,
          keep,
          previewClusters,
          maxDocuments,
        },
        { signal },
      );
      const rawClusters: DedupCluster[] = Array.isArray(output.clusters)
        ? (output.clusters as unknown as DedupCluster[])
        : [];
      const duplicateClusters = rawClusters.filter(
        (cluster) =>
          cluster !== null &&
          typeof cluster === "object" &&
          Array.isArray(cluster.duplicates) &&
          cluster.duplicates.length > 0 &&
          toInt(cluster.size) >= 2,
      );
      const preview = duplicateClusters.slice(0, previewClusters);
      const clustersTruncated =
        duplicateClusters.length > previewClusters || output.clusters_truncated === true;
      const provenance = this.buildArtifactProvenance(
        "deduplicate_corpus",
        job,
        ctx,
        helpers.meta,
        this.archiveLink(artifactRow.archive_id),
      );
      const dedupCorpus = await helpers.putArtifact({
        tenant_id: ctx.tenant_id,
        agent_id: ctx.agent_id,
        job_id: job.job_id,
        archive_id: artifactRow.archive_id ?? undefined,
        kind: "corpus_jsonl",
        media_type: "application/x-ndjson",
        encoding: "identity",
        filename: "corpus.jsonl",
        source_path: outPath,
        retention_class: input.retention ?? "standard",
        visibility: artifactRow.visibility,
        provenance,
      });
      const finalReportPath = path.join(tmpDir, "report.final.json");
      const reportHeader = JSON.stringify({
        input_artifact_id: artifactRow.artifact_id,
        output_artifact_id: dedupCorpus.artifact_id,
        provenance,
      }).slice(1, -1);
      try {
        let inserted = false;
        const merge = new Transform({
          transform(chunk: Buffer, _encoding, callback) {
            if (inserted) {
              callback(null, chunk);
              return;
            }
            const text = chunk.toString("utf8");
            const trimmed = text.replace(/^\s+/, "");
            if (trimmed.startsWith("{")) {
              inserted = true;
              callback(null, `{${reportHeader},${trimmed.slice(1)}`);
            } else {
              inserted = true;
              callback(null, `{${reportHeader},${text}`);
            }
          },
          flush(callback) {
            if (!inserted) {
              callback(null, `{${reportHeader}}`);
              return;
            }
            callback();
          },
        });
        await pipeline(createReadStream(reportPath), merge, createWriteStream(finalReportPath, { mode: 0o600 }));
      } catch {
        const fallback = {
          ...(output as unknown as Record<string, unknown>),
          input_artifact_id: artifactRow.artifact_id,
          output_artifact_id: dedupCorpus.artifact_id,
          provenance,
        };
        await writeFile(finalReportPath, JSON.stringify(fallback, null, 2), { mode: 0o600 });
      }
      const dedupReport = await helpers.putArtifact({
        tenant_id: ctx.tenant_id,
        agent_id: ctx.agent_id,
        job_id: job.job_id,
        archive_id: artifactRow.archive_id ?? undefined,
        kind: "dedup_report",
        media_type: "application/json",
        encoding: "identity",
        filename: "report.json",
        source_path: finalReportPath,
        retention_class: input.retention ?? "standard",
        visibility: artifactRow.visibility,
        provenance,
      });
      const dropped = {
        exact: toInt(output.dropped?.exact),
        simhash: toInt(output.dropped?.simhash),
        minhash: toInt(output.dropped?.minhash),
      };
      const documentsIn = toInt(output.documents_in);
      const documentsKept = toInt(output.documents_kept);
      const documentsDropped = toInt(output.documents_dropped);
      helpers.updateProgress({
        phase: "done",
        done: documentsIn,
        total: documentsIn,
        unit: "documents",
        pct: 100,
      });
      return {
        input_artifact_id: artifactRow.artifact_id,
        method,
        documents_in: documentsIn,
        documents_kept: documentsKept,
        documents_dropped: documentsDropped,
        dropped,
        clusters: preview,
        clusters_truncated: clustersTruncated,
        artifacts: {
          deduplicated_corpus: artifactRecordToRef(dedupCorpus),
          dedup_report: artifactRecordToRef(dedupReport),
        },
      };
    } finally {
      await rm(tmpDir, { recursive: true, force: true }).catch(() => undefined);
    }
  }

  private async runExportJob(
    job: JobRow,
    ctx: ServiceContext,
    signal: AbortSignal,
    helpers: JobRunHelpers,
  ): Promise<DatasetExportResult> {
    const input = parseJsonObject<ExportDatasetInput>(job.request_json, {} as ExportDatasetInput);
    validateExportInput(input);
    const tmpDir = await this.makeJobTmp(job, ctx);
    try {
      helpers.updateProgress({ phase: "export", done: 0, total: null, unit: "documents", pct: null });
      const materialized = await this.materializeCorpus(input.corpus_artifact_id, ctx, tmpDir, job.job_id, signal);
      const artifactRow = materialized.artifact;
      const format = input.format ?? "jsonl.gz";
      const includeProvenance = input.include_provenance !== false;
      const name = input.name ?? "dataset";
      const maxDocuments = input.max_documents ?? 100000;
      const maxBytes = input.max_bytes ?? 536870912;
      const splitBytes = input.split_bytes ?? null;
      let archiveId: string | null = artifactRow.archive_id;
      let archiveSha256: string | null = null;
      if (archiveId !== null) {
        const archiveRow = this.store.getArchive(archiveId);
        if (archiveRow) {
          archiveSha256 = archiveRow.sha256;
        } else {
          archiveId = null;
        }
      }
      const ext = format === "jsonl.gz" ? "jsonl.gz" : "jsonl";
      const outputPath =
        splitBytes !== null ? path.join(tmpDir, "parts") : path.join(tmpDir, `part-00001.${ext}`);
      const manifestPath = path.join(tmpDir, "manifest.json");
      const output: ExportOutput = await this.adapter.export(
        {
          path: materialized.path,
          outputPath,
          manifestPath,
          format,
          fields: input.fields,
          includeProvenance,
          splitBytes,
          name,
          maxDocuments,
          maxBytes,
          archiveId: archiveId ?? undefined,
          archiveSha256: archiveSha256 ?? undefined,
          corpusArtifactId: artifactRow.artifact_id,
        },
        { signal },
      );
      const sidecarProvenance = this.buildArtifactProvenance("export_dataset", job, ctx, helpers.meta, {
        archiveId: archiveId ?? undefined,
        archiveSha256: archiveSha256 ?? undefined,
      });
      const parts: DatasetPart[] = [];
      for (const part of output.dataset.parts) {
        const sourcePath = part.path ?? path.join(outputPath, part.filename);
        const artifact = await helpers.putArtifact({
          tenant_id: ctx.tenant_id,
          agent_id: ctx.agent_id,
          job_id: job.job_id,
          archive_id: archiveId ?? undefined,
          kind: "dataset_export",
          media_type: format === "jsonl.gz" ? "application/gzip" : "application/x-ndjson",
          encoding: format === "jsonl.gz" ? "gzip" : "identity",
          filename: part.filename,
          source_path: sourcePath,
          retention_class: input.retention ?? "standard",
          visibility: artifactRow.visibility,
          provenance: sidecarProvenance,
        });
        parts.push({
          part: toInt(part.part),
          artifact_id: artifact.artifact_id,
          filename: part.filename,
          documents: toInt(part.documents),
          size_bytes: toInt(part.size_bytes),
          sha256: part.sha256,
        });
      }
      const manifestProvenance = buildProvenance({
        config: this.config,
        adapter: this.adapter,
        tool: "export_dataset",
        ctx: { ...ctx, request_id: helpers.meta.request_id },
        inputsHash: job.request_hash,
        contentTrust: "untrusted",
        generatedAt: helpers.meta.generated_at,
        archiveId: archiveId ?? undefined,
        archiveSha256: archiveSha256 ?? undefined,
        jobId: job.job_id,
        artifactIds: parts.map((part) => part.artifact_id),
      });
      const cliManifest = output.dataset.manifest;
      const manifest: DatasetManifest = {
        schema: "moon-warc.dataset/1",
        created_at: String(cliManifest.created_at ?? helpers.meta.generated_at),
        name: String(cliManifest.name ?? name),
        format,
        documents: toInt(output.dataset.documents),
        bytes: toInt(output.dataset.bytes),
        parts: parts.map((part) => ({
          part: part.part,
          filename: part.filename,
          documents: part.documents,
          size_bytes: part.size_bytes,
          sha256: part.sha256,
        })),
        source: {
          corpus_artifact_id: artifactRow.artifact_id,
          archive_id: archiveId,
          archive_sha256: archiveSha256,
        },
        fields: Array.isArray(cliManifest.fields)
          ? cliManifest.fields.map((field) => String(field))
          : input.fields ?? [...ALL_EXPORT_FIELDS],
        include_provenance: includeProvenance,
        provenance: manifestProvenance,
        license_note: String(
          cliManifest.license_note ??
            "Dataset provenance is recorded; verify the source archive's license before redistribution.",
        ),
      };
      const manifestFile = path.join(tmpDir, "manifest.final.json");
      await writeFile(manifestFile, JSON.stringify(manifest, null, 2), { mode: 0o600 });
      const manifestArtifact = await helpers.putArtifact({
        tenant_id: ctx.tenant_id,
        agent_id: ctx.agent_id,
        job_id: job.job_id,
        archive_id: archiveId ?? undefined,
        kind: "dataset_manifest",
        media_type: "application/json",
        encoding: "identity",
        filename: "manifest.json",
        source_path: manifestFile,
        retention_class: input.retention ?? "standard",
        visibility: artifactRow.visibility,
        provenance: sidecarProvenance,
      });
      helpers.updateProgress({
        phase: "done",
        done: manifest.documents,
        total: manifest.documents,
        unit: "documents",
        pct: 100,
      });
      return {
        dataset: {
          name: manifest.name,
          format: manifest.format,
          documents: manifest.documents,
          bytes: manifest.bytes,
          parts,
          manifest_artifact_id: manifestArtifact.artifact_id,
          manifest,
        },
      };
    } finally {
      await rm(tmpDir, { recursive: true, force: true }).catch(() => undefined);
    }
  }
}
