import { createHash } from "node:crypto";
import { createReadStream } from "node:fs";
import { stat } from "node:fs/promises";
import { homedir } from "node:os";
import path from "node:path";
import { mapErrno, ToolFailure } from "./errors.js";

export interface ArchiveHash {
  sha256: string;
  archive_id: string;
  size_bytes: number;
}

export function resolveArchivePath(input: string, cwd: string): string {
  if (input.length === 0) {
    throw new ToolFailure({
      code: "INVALID_ARGUMENT",
      message: "Archive path must not be empty.",
      hint: "Pass a path to a .warc, .warc.gz, or .wacz file.",
      source: "mcp",
    });
  }
  if (input.includes("\0")) {
    throw new ToolFailure({
      code: "INVALID_ARGUMENT",
      message: "Archive path must not contain NUL bytes.",
      source: "mcp",
    });
  }
  let expanded = input;
  if (expanded === "~") {
    expanded = homedir();
  } else if (expanded.startsWith("~/") || (process.platform === "win32" && expanded.startsWith("~\\"))) {
    expanded = path.join(homedir(), expanded.slice(2));
  }
  return path.resolve(cwd, expanded);
}

export async function preflightArchive(absPath: string): Promise<{ size_bytes: number }> {
  let info;
  try {
    info = await stat(absPath);
  } catch (err) {
    throw new ToolFailure(mapErrno(err, absPath));
  }
  if (info.isDirectory()) {
    throw new ToolFailure({
      code: "IS_DIRECTORY",
      message: `Path is a directory, not an archive file: ${absPath}`,
      hint: "Pass a single .warc, .warc.gz, or .wacz file; directory batch mode is not exposed by this server.",
      source: "mcp",
    });
  }
  if (!info.isFile()) {
    throw new ToolFailure({
      code: "NOT_A_FILE",
      message: `Path is not a regular file: ${absPath}`,
      hint: "Pass a single .warc, .warc.gz, or .wacz file.",
      source: "mcp",
    });
  }
  return { size_bytes: info.size };
}

export async function hashArchive(absPath: string): Promise<ArchiveHash> {
  return new Promise<ArchiveHash>((resolve, reject) => {
    const hash = createHash("sha256");
    let size = 0;
    const stream = createReadStream(absPath);
    stream.on("data", (chunk: Buffer | string) => {
      const buf = typeof chunk === "string" ? Buffer.from(chunk) : chunk;
      size += buf.length;
      hash.update(buf);
    });
    stream.on("error", (err) => {
      reject(new ToolFailure(mapErrno(err, absPath)));
    });
    stream.on("end", () => {
      const sha256 = hash.digest("hex");
      resolve({ sha256, archive_id: `sha256:${sha256}`, size_bytes: size });
    });
  });
}
