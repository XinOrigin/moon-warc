export const ERROR_CODES = [
  "INVALID_ARGUMENT",
  "FILE_NOT_FOUND",
  "PERMISSION_DENIED",
  "IS_DIRECTORY",
  "NOT_A_FILE",
  "NOT_AN_ARCHIVE",
  "CORRUPT_ARCHIVE",
  "ARCHIVE_INVALID",
  "CLI_NONZERO_EXIT",
  "CLI_TIMEOUT",
  "OUTPUT_TOO_LARGE",
  "ENGINE_UNAVAILABLE",
  "INVALID_CLI_OUTPUT",
  "INTERNAL_ERROR",
] as const;

export type ErrorCode = (typeof ERROR_CODES)[number];

export interface ToolErrorEntry {
  code: ErrorCode;
  message: string;
  hint?: string;
  source: "mcp" | "cli";
}

export class ToolFailure extends Error {
  readonly entry: ToolErrorEntry;

  constructor(entry: ToolErrorEntry) {
    super(entry.message);
    this.name = "ToolFailure";
    this.entry = entry;
  }
}

export class EngineUnavailableError extends Error {
  readonly hint: string;

  constructor(message: string, hint: string) {
    super(message);
    this.name = "EngineUnavailableError";
    this.hint = hint;
  }
}

export function mapErrno(err: unknown, target: string): ToolErrorEntry {
  const code = (err as NodeJS.ErrnoException | undefined)?.code;
  const detail = err instanceof Error ? err.message : String(err);
  switch (code) {
    case "ENOENT":
    case "ENOTDIR":
      return {
        code: "FILE_NOT_FOUND",
        message: `Archive file not found: ${target}`,
        hint: "Check the path; relative paths resolve against the MCP server working directory.",
        source: "mcp",
      };
    case "EACCES":
    case "EPERM":
      return {
        code: "PERMISSION_DENIED",
        message: `Permission denied while accessing archive: ${target}`,
        hint: "Ensure the MCP server process can read the archive file and traverse its parent directories.",
        source: "mcp",
      };
    case "EISDIR":
      return {
        code: "IS_DIRECTORY",
        message: `Path is a directory, not an archive file: ${target}`,
        hint: "Pass a single .warc, .warc.gz, or .wacz file; directory batch mode is not exposed by this server.",
        source: "mcp",
      };
    case "ENAMETOOLONG":
    case "ELOOP":
    case "EINVAL":
      return {
        code: "INVALID_ARGUMENT",
        message: `Invalid archive path: ${target}`,
        hint: detail,
        source: "mcp",
      };
    default:
      return {
        code: "INTERNAL_ERROR",
        message: `Failed to access archive ${target}: ${detail}`,
        source: "mcp",
      };
  }
}
