export const ERROR_CODES = [
  "E_INVALID_ARGUMENT",
  "E_NOT_FOUND",
  "E_FORBIDDEN",
  "E_UNAUTHENTICATED",
  "E_PATH_OUTSIDE_ROOT",
  "E_PATH_NOT_FOUND",
  "E_UNSUPPORTED_FORMAT",
  "E_ARCHIVE_CORRUPT",
  "E_VALIDATION_FAILED",
  "E_LIMIT_EXCEEDED",
  "E_BUDGET_EXCEEDED",
  "E_IDEMPOTENCY_CONFLICT",
  "E_CONFLICT",
  "E_JOB_NOT_CANCELLABLE",
  "E_JOB_NOT_RESUMABLE",
  "E_ARTIFACT_EXPIRED",
  "E_ARTIFACT_CORRUPT",
  "E_NETWORK_BLOCKED",
  "E_UPSTREAM_TIMEOUT",
  "E_UPSTREAM_ERROR",
  "E_RATE_LIMITED",
  "E_ADAPTER_ERROR",
  "E_NOT_IMPLEMENTED",
  "E_INTERNAL",
] as const;

export type ErrorCode = (typeof ERROR_CODES)[number];

const RETRYABLE: Record<ErrorCode, boolean> = {
  E_INVALID_ARGUMENT: false,
  E_NOT_FOUND: false,
  E_FORBIDDEN: false,
  E_UNAUTHENTICATED: false,
  E_PATH_OUTSIDE_ROOT: false,
  E_PATH_NOT_FOUND: false,
  E_UNSUPPORTED_FORMAT: false,
  E_ARCHIVE_CORRUPT: false,
  E_VALIDATION_FAILED: false,
  E_LIMIT_EXCEEDED: false,
  E_BUDGET_EXCEEDED: false,
  E_IDEMPOTENCY_CONFLICT: false,
  E_CONFLICT: false,
  E_JOB_NOT_CANCELLABLE: false,
  E_JOB_NOT_RESUMABLE: false,
  E_ARTIFACT_EXPIRED: false,
  E_ARTIFACT_CORRUPT: false,
  E_NETWORK_BLOCKED: false,
  E_UPSTREAM_TIMEOUT: true,
  E_UPSTREAM_ERROR: false,
  E_RATE_LIMITED: true,
  E_ADAPTER_ERROR: false,
  E_NOT_IMPLEMENTED: false,
  E_INTERNAL: true,
};

export interface AppErrorOptions {
  retryable?: boolean;
  details?: Record<string, unknown>;
  hint?: string;
  source?: "mcp" | "cli";
  cause?: unknown;
}

export class AppError extends Error {
  readonly code: ErrorCode;
  readonly retryable: boolean;
  readonly details?: Record<string, unknown>;
  readonly hint?: string;
  readonly source: "mcp" | "cli";

  constructor(code: ErrorCode, message: string, options: AppErrorOptions = {}) {
    super(sanitizeMessage(message, 1024));
    this.name = "AppError";
    this.code = code;
    this.retryable = options.retryable ?? RETRYABLE[code];
    this.details = options.details;
    this.hint = options.hint;
    this.source = options.source ?? "mcp";
    if (options.cause !== undefined) {
      (this as { cause?: unknown }).cause = options.cause;
    }
  }
}

export function isAppError(err: unknown): err is AppError {
  return err instanceof AppError;
}

export function toAppError(err: unknown, fallbackMessage = "Unexpected server error"): AppError {
  if (err instanceof AppError) {
    return err;
  }
  const message = err instanceof Error ? err.message : String(err);
  return new AppError("E_INTERNAL", `${fallbackMessage}: ${message}`, { cause: err });
}

export function sanitizeMessage(text: string, maxLength = 1024): string {
  const cleaned = text
    .replace(/[\u0000-\u0008\u000b\u000c\u000e-\u001f\u007f-\u009f]/g, " ")
    .replace(/\s+/g, " ")
    .trim();
  if (cleaned.length <= maxLength) {
    return cleaned;
  }
  return `${cleaned.slice(0, Math.max(0, maxLength - 1))}…`;
}

function hostBasename(candidate: string): string {
  return candidate.split(/[\\/]/).filter(Boolean).pop() ?? candidate;
}

export function sanitizeHostPaths(text: string): string {
  return text
    .replace(
      /(^|[\s\p{Cc}'"=(\[,;])((?:[A-Za-z]:)?\/(?!\/)[^\s\p{Cc}'")\],;]+)/gu,
      (_match, prefix: string, candidate: string) => prefix + hostBasename(candidate),
    )
    .replace(/(?:\b[A-Za-z]:\\|\\\\)[^\s\p{Cc}'")\],;]+/gu, hostBasename);
}

export function sanitizeStderrTail(text: string, maxLength = 512): string {
  return sanitizeMessage(sanitizeHostPaths(text), maxLength);
}

export function mapErrno(err: unknown, target: string): AppError {
  const code = (err as NodeJS.ErrnoException | undefined)?.code;
  const detail = sanitizeHostPaths(err instanceof Error ? err.message : String(err));
  const basename = hostBasename(target);
  switch (code) {
    case "ENOENT":
    case "ENOTDIR":
      return new AppError("E_PATH_NOT_FOUND", `Path not found: ${basename}`, {
        details: { basename },
      });
    case "EACCES":
    case "EPERM":
      return new AppError("E_FORBIDDEN", `Permission denied while accessing: ${basename}`, {
        details: { reason: "permission_denied" },
      });
    case "EISDIR":
      return new AppError("E_PATH_NOT_FOUND", `Path is a directory, not a regular file: ${basename}`, {
        details: { basename, reason: "not_regular_file" },
      });
    case "ENAMETOOLONG":
    case "ELOOP":
    case "EINVAL":
      return new AppError("E_INVALID_ARGUMENT", `Invalid path: ${sanitizeMessage(detail, 256)}`, {
        details: { reason: "invalid_path" },
      });
    default:
      return new AppError("E_INTERNAL", `Failed to access path: ${sanitizeMessage(detail, 256)}`);
  }
}
