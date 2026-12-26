import { createHash } from "node:crypto";
import { constants as fsConstants, createWriteStream } from "node:fs";
import { mkdir, open, realpath, stat, unlink, type FileHandle } from "node:fs/promises";
import { homedir } from "node:os";
import path from "node:path";
import dns from "node:dns/promises";
import https from "node:https";
import net from "node:net";
import { AppError, mapErrno, sanitizeMessage } from "./errors.js";

export type ArchiveFormat = "warc" | "warc.gz" | "wacz";

export interface JailedPath {
  resolvedPath: string;
  sizeBytes: number;
}

export function resolveArchivePath(input: string, cwd: string): string {
  if (input.length === 0) {
    throw new AppError("E_INVALID_ARGUMENT", "Archive path must not be empty.", {
      hint: "Pass a path to a .warc, .warc.gz, or .wacz file.",
    });
  }
  if (input.includes("\0")) {
    throw new AppError("E_INVALID_ARGUMENT", "Archive path must not contain NUL bytes.");
  }
  if (/[\u0000-\u001f\u007f]/.test(input)) {
    throw new AppError("E_INVALID_ARGUMENT", "Archive path must not contain control characters.");
  }
  let expanded = input;
  if (expanded === "~") {
    expanded = homedir();
  } else if (expanded.startsWith("~/") || (process.platform === "win32" && expanded.startsWith("~\\"))) {
    expanded = path.join(homedir(), expanded.slice(2));
  }
  return path.resolve(cwd, expanded);
}

export function validatePathShape(input: string, rootCount: number): void {
  if (input.length === 0) {
    throw new AppError("E_INVALID_ARGUMENT", "Archive path must not be empty.");
  }
  if (input.length > 4096) {
    throw new AppError("E_INVALID_ARGUMENT", "Archive path exceeds 4096 characters.");
  }
  if (input.includes("\0")) {
    throw new AppError("E_INVALID_ARGUMENT", "Archive path must not contain NUL bytes.");
  }
  if (/[\u0000-\u001f\u007f]/.test(input)) {
    throw new AppError("E_INVALID_ARGUMENT", "Archive path must not contain control characters.");
  }
  if (/^[A-Za-z]:/.test(input) || input.startsWith("\\\\") || input.startsWith("//")) {
    throw new AppError("E_PATH_OUTSIDE_ROOT", "Absolute drive and UNC paths are not allowed.", {
      details: { root_count: rootCount },
    });
  }
  const segments = input.split(/[\\/]+/);
  if (segments.includes("..")) {
    throw new AppError("E_PATH_OUTSIDE_ROOT", "Path traversal segments ('..') are not allowed.", {
      details: { root_count: rootCount },
    });
  }
}

export function isInsideRoot(resolvedPath: string, root: string): boolean {
  const relative = path.relative(root, resolvedPath);
  return relative === "" || (relative !== ".." && !relative.startsWith(`..${path.sep}`) && !path.isAbsolute(relative));
}

export async function resolveJailedPath(
  input: string,
  options: { roots: string[]; cwd: string },
): Promise<JailedPath> {
  validatePathShape(input, options.roots.length);
  const expanded = resolveArchivePath(input, options.cwd);
  let resolvedPath: string;
  try {
    resolvedPath = await realpath(expanded);
  } catch (err) {
    throw mapErrno(err, expanded);
  }
  let info;
  try {
    info = await stat(resolvedPath);
  } catch (err) {
    throw mapErrno(err, resolvedPath);
  }
  if (!info.isFile()) {
    const basename = path.basename(resolvedPath);
    throw new AppError("E_PATH_NOT_FOUND", `Path is not a regular file: ${basename}`, {
      details: { basename, reason: "not_regular_file" },
    });
  }
  if (!options.roots.some((root) => isInsideRoot(resolvedPath, root))) {
    throw new AppError("E_PATH_OUTSIDE_ROOT", "Path resolves outside the configured roots.", {
      details: { root_count: options.roots.length },
    });
  }
  return { resolvedPath, sizeBytes: info.size };
}

export function noFollowOpenFlags(): number {
  const noFollow = (fsConstants as { O_NOFOLLOW?: number }).O_NOFOLLOW ?? 0;
  const cloexec = (fsConstants as { O_CLOEXEC?: number }).O_CLOEXEC ?? 0;
  return fsConstants.O_RDONLY | noFollow | cloexec;
}

export async function openRegularFile(resolvedPath: string): Promise<FileHandle> {
  let handle: FileHandle;
  try {
    handle = await open(resolvedPath, noFollowOpenFlags());
  } catch (err) {
    throw mapErrno(err, resolvedPath);
  }
  try {
    const info = await handle.stat();
    if (!info.isFile()) {
      await handle.close();
      throw new AppError("E_PATH_NOT_FOUND", "Path is not a regular file.", {
        details: { reason: "not_regular_file" },
      });
    }
    return handle;
  } catch (err) {
    if (err instanceof AppError) {
      throw err;
    }
    await handle.close().catch(() => undefined);
    throw mapErrno(err, resolvedPath);
  }
}

export function detectFormatFromBuffer(buffer: Uint8Array): ArchiveFormat | null {
  if (buffer.length >= 2 && buffer[0] === 0x1f && buffer[1] === 0x8b) {
    return "warc.gz";
  }
  if (buffer.length >= 5) {
    const magic = Buffer.from(buffer.subarray(0, 5)).toString("latin1");
    if (magic === "WARC/") {
      return "warc";
    }
  }
  if (buffer.length >= 4 && buffer[0] === 0x50 && buffer[1] === 0x4b) {
    if (buffer[2] === 0x03 && buffer[3] === 0x04) {
      return "wacz";
    }
    if (buffer[2] === 0x05 && buffer[3] === 0x06) {
      return "wacz";
    }
  }
  return null;
}

export async function detectFormatFromFile(filePath: string): Promise<ArchiveFormat | null> {
  const handle = await openRegularFile(filePath);
  try {
    const buffer = Buffer.alloc(8);
    const { bytesRead } = await handle.read(buffer, 0, 8, 0);
    return detectFormatFromBuffer(buffer.subarray(0, bytesRead));
  } finally {
    await handle.close().catch(() => undefined);
  }
}

export async function hashAndCopyFile(
  sourcePath: string,
  destPath: string,
  options: { maxBytes: number; signal?: AbortSignal },
): Promise<{ sha256: string; sizeBytes: number }> {
  const source = await openRegularFile(sourcePath);
  let dest: FileHandle | null = null;
  try {
    const info = await source.stat();
    if (info.size > options.maxBytes) {
      throw new AppError("E_LIMIT_EXCEEDED", `Archive exceeds MAX_ARCHIVE_BYTES (${options.maxBytes}).`, {
        details: { limit: "MAX_ARCHIVE_BYTES", max: options.maxBytes, actual: info.size },
      });
    }
    await mkdir(path.dirname(destPath), { recursive: true, mode: 0o700 });
    dest = await open(destPath, "w", 0o600);
    const hash = createHash("sha256");
    let size = 0;
    const stream = source.createReadStream({ autoClose: false });
    for await (const chunk of stream) {
      if (options.signal?.aborted) {
        throw new AppError("E_BUDGET_EXCEEDED", "Operation cancelled.", {
          details: { budget: "cancellation" },
        });
      }
      const buffer = typeof chunk === "string" ? Buffer.from(chunk) : chunk;
      size += buffer.length;
      if (size > options.maxBytes) {
        throw new AppError("E_LIMIT_EXCEEDED", `Archive exceeds MAX_ARCHIVE_BYTES (${options.maxBytes}).`, {
          details: { limit: "MAX_ARCHIVE_BYTES", max: options.maxBytes, actual: size },
        });
      }
      hash.update(buffer);
      let offset = 0;
      while (offset < buffer.length) {
        const { bytesWritten } = await dest.write(buffer, offset, buffer.length - offset);
        offset += bytesWritten;
      }
    }
    await dest.sync();
    await dest.close();
    dest = null;
    return { sha256: `sha256:${hash.digest("hex")}`, sizeBytes: size };
  } catch (err) {
    if (dest) {
      await dest.close().catch(() => undefined);
    }
    await unlink(destPath).catch(() => undefined);
    if (err instanceof AppError) {
      throw err;
    }
    throw mapErrno(err, sourcePath);
  } finally {
    await source.close().catch(() => undefined);
  }
}

export async function hashFile(
  filePath: string,
  options: { maxBytes?: number; limitName?: string; signal?: AbortSignal } = {},
): Promise<{ sha256: string; sizeBytes: number }> {
  const handle = await openRegularFile(filePath);
  try {
    const hash = createHash("sha256");
    let size = 0;
    const stream = handle.createReadStream({ autoClose: false });
    for await (const chunk of stream) {
      if (options.signal?.aborted) {
        throw new AppError("E_BUDGET_EXCEEDED", "Operation cancelled.", {
          details: { budget: "cancellation" },
        });
      }
      const buffer = typeof chunk === "string" ? Buffer.from(chunk) : chunk;
      size += buffer.length;
      if (options.maxBytes !== undefined && size > options.maxBytes) {
        const limit = options.limitName ?? "MAX_ARTIFACT_BYTES";
        throw new AppError("E_LIMIT_EXCEEDED", `File exceeds ${limit} (${options.maxBytes} bytes).`, {
          details: { limit, max: options.maxBytes, actual: size },
        });
      }
      hash.update(buffer);
    }
    return { sha256: `sha256:${hash.digest("hex")}`, sizeBytes: size };
  } finally {
    await handle.close().catch(() => undefined);
  }
}

export function computeSurt(rawUrl: string): string | null {
  let parsed: URL;
  try {
    parsed = new URL(rawUrl.trim());
  } catch {
    return null;
  }
  const scheme = parsed.protocol.replace(/:$/, "").toLowerCase();
  if (scheme !== "http" && scheme !== "https") {
    return null;
  }
  let host = parsed.hostname.toLowerCase();
  if (host.startsWith("[") && host.endsWith("]")) {
    host = host.slice(1, -1);
  }
  const port = parsed.port && !((scheme === "http" && parsed.port === "80") || (scheme === "https" && parsed.port === "443"))
    ? `:${parsed.port}`
    : "";
  const labels = host.split(".").reverse();
  const surtHost = `${labels.join(",")}${port})`;
  const pathPart = parsed.pathname === "" ? "/" : parsed.pathname;
  const query = parsed.search ? parsed.search.slice(1) : "";
  const sortedQuery = query
    ? query
        .split("&")
        .sort()
        .join("&")
    : "";
  return `${surtHost}${pathPart}${sortedQuery ? `?${sortedQuery}` : ""}`;
}

export function classifyIpv4(ip: string): string | null {
  const rawParts = ip.split(".");
  if (rawParts.length !== 4 || rawParts.some((part) => !/^(0|[1-9]\d{0,2})$/.test(part))) {
    return "private_ip";
  }
  const parts = rawParts.map((part) => Number(part));
  if (parts.some((part) => part > 255)) {
    return "private_ip";
  }
  const [a, b, c] = parts as [number, number, number, number];
  if (a === 127) return "loopback";
  if (a === 0) return "private_ip";
  if (a === 10) return "private_ip";
  if (a === 172 && b >= 16 && b <= 31) return "private_ip";
  if (a === 192 && b === 168) return "private_ip";
  if (a === 169 && b === 254) return "link_local";
  if (a === 100 && b >= 64 && b <= 127) return "private_ip";
  if (a >= 224) return "private_ip";
  if (a === 192 && b === 0 && (c === 0 || c === 2)) return "private_ip";
  if (a === 192 && b === 31 && c === 196) return "private_ip";
  if (a === 192 && b === 52 && c === 193) return "private_ip";
  if (a === 192 && b === 88 && c === 99) return "private_ip";
  if (a === 192 && b === 175 && c === 48) return "private_ip";
  if (a === 198 && (b === 18 || b === 19)) return "private_ip";
  if (a === 198 && b === 51 && c === 100) return "private_ip";
  if (a === 203 && b === 0 && c === 113) return "private_ip";
  return null;
}

function ipv4FromGroups(hi: number, lo: number): string {
  return `${(hi >> 8) & 0xff}.${hi & 0xff}.${(lo >> 8) & 0xff}.${lo & 0xff}`;
}

function parseIpv6Groups(ip: string): number[] | null {
  let input = ip.toLowerCase();
  const zoneIndex = input.indexOf("%");
  if (zoneIndex >= 0) {
    input = input.slice(0, zoneIndex);
  }
  if (input.includes(".")) {
    const idx = input.lastIndexOf(":");
    if (idx < 0) {
      return null;
    }
    const v4part = input.slice(idx + 1);
    if (net.isIP(v4part) !== 4) {
      return null;
    }
    const octets = v4part.split(".").map(Number) as [number, number, number, number];
    input = `${input.slice(0, idx)}:${(((octets[0] << 8) | octets[1]) >>> 0).toString(16)}:${(((octets[2] << 8) | octets[3]) >>> 0).toString(16)}`;
  }
  const halves = input.split("::");
  if (halves.length > 2) {
    return null;
  }
  const parseSide = (side: string): number[] =>
    side.length === 0 ? [] : side.split(":").map((group) => parseInt(group, 16));
  const left = parseSide(halves[0] ?? "");
  const right = halves.length === 2 ? parseSide(halves[1] ?? "") : [];
  const total = left.length + right.length;
  if (halves.length === 1 && total !== 8) {
    return null;
  }
  if (halves.length === 2 && total > 7) {
    return null;
  }
  const groups = [...left, ...new Array<number>(8 - total).fill(0), ...right];
  if (groups.length !== 8 || groups.some((g) => !Number.isInteger(g) || g < 0 || g > 0xffff)) {
    return null;
  }
  return groups;
}

function classifyIpv6(groups: number[]): string | null {
  const g = groups;
  const zeroPrefix = (count: number): boolean => g.slice(0, count).every((value) => value === 0);
  if (zeroPrefix(8)) return "private_ip";
  if (zeroPrefix(7) && g[7] === 1) return "loopback";
  const embeddedClassification = (): string | null =>
    classifyIpv4(ipv4FromGroups(g[6] as number, g[7] as number)) === null ? null : "private_ip";
  if (zeroPrefix(6)) {
    return embeddedClassification() ?? "private_ip";
  }
  if (zeroPrefix(5) && g[5] === 0xffff) {
    return embeddedClassification();
  }
  if (zeroPrefix(4) && g[4] === 0xffff && g[5] === 0) {
    return "private_ip";
  }
  if (g[0] === 0x0064 && g[1] === 0xff9b) {
    if (g.slice(2, 6).every((value) => value === 0)) {
      return embeddedClassification() ?? "private_ip";
    }
    if (g[2] === 0x0001) {
      return "private_ip";
    }
  }
  if (g[0] === 0x0100 && g.slice(1, 4).every((value) => value === 0)) return "private_ip";
  if (g[0] === 0x2001) {
    if ((g[1] as number) <= 0x01ff) return "private_ip";
    if (g[1] === 0x0db8) return "private_ip";
  }
  if (g[0] === 0x2002) return "private_ip";
  if (g[0] === 0x3fff && (((g[1] as number) & 0xf000) === 0x0000)) return "private_ip";
  if (g[0] === 0x5f00) return "private_ip";
  if (((g[0] as number) & 0xfe00) === 0xfc00) return "private_ip";
  if (((g[0] as number) & 0xffc0) === 0xfe80) return "link_local";
  if (((g[0] as number) & 0xffc0) === 0xfec0) return "private_ip";
  if (((g[0] as number) & 0xff00) === 0xff00) return "private_ip";
  return null;
}

export function classifyIp(ip: string): string | null {
  const family = net.isIP(ip);
  if (family === 4) {
    return classifyIpv4(ip);
  }
  if (family === 6) {
    const groups = parseIpv6Groups(ip);
    if (!groups) {
      return "private_ip";
    }
    return classifyIpv6(groups);
  }
  return "private_ip";
}

export interface UrlGuardOptions {
  maxRedirects: number;
  maxBytes: number;
  timeoutMs: number;
  testAllowOrigin: string | null;
  userAgent: string;
}

interface ValidatedTarget {
  url: URL;
  addresses: string[];
}

async function validateUrlTarget(raw: string, options: UrlGuardOptions): Promise<ValidatedTarget> {
  let url: URL;
  try {
    url = new URL(raw);
  } catch {
    throw new AppError("E_INVALID_ARGUMENT", "Invalid URL.");
  }
  if (url.protocol !== "https:") {
    throw new AppError("E_NETWORK_BLOCKED", "Only HTTPS URLs are allowed.", {
      details: { reason: "scheme" },
    });
  }
  if (url.username !== "" || url.password !== "") {
    throw new AppError("E_NETWORK_BLOCKED", "URLs with credentials are not allowed.", {
      details: { reason: "credentials" },
    });
  }
  const allowOrigin = options.testAllowOrigin !== null && url.origin === options.testAllowOrigin;
  if (!allowOrigin && url.port !== "" && url.port !== "443") {
    throw new AppError("E_NETWORK_BLOCKED", "Only port 443 is allowed for URL fetches.", {
      details: { reason: "port" },
    });
  }
  url.hash = "";
  const host =
    url.hostname.startsWith("[") && url.hostname.endsWith("]")
      ? url.hostname.slice(1, -1)
      : url.hostname;
  let addresses: string[];
  if (net.isIP(host) !== 0) {
    addresses = [host];
  } else {
    try {
      const resolved = await dns.lookup(host, { all: true, verbatim: true });
      addresses = resolved.map((entry) => entry.address);
    } catch {
      throw new AppError("E_NETWORK_BLOCKED", "DNS resolution failed for URL host.", {
        details: { reason: "dns", host },
      });
    }
  }
  if (addresses.length === 0) {
    throw new AppError("E_NETWORK_BLOCKED", "DNS resolution returned no addresses.", {
      details: { reason: "dns", host },
    });
  }
  if (!allowOrigin) {
    for (const address of addresses) {
      const reason = classifyIp(address);
      if (reason !== null) {
        throw new AppError("E_NETWORK_BLOCKED", "URL host resolves to a non-public address.", {
          details: { reason, host },
        });
      }
    }
  }
  return { url, addresses };
}

export interface UrlFetchResult {
  tempPath: string;
  finalUrl: string;
  fetchedBytes: number;
  contentType: string | null;
  sha256: string;
  sizeBytes: number;
}

export async function fetchUrlToFile(
  rawUrl: string,
  tempDir: string,
  options: UrlGuardOptions,
): Promise<UrlFetchResult> {
  await mkdir(tempDir, { recursive: true, mode: 0o700 });
  const tempPath = path.join(tempDir, "url-download.tmp");
  const deadline = Date.now() + options.timeoutMs;
  let current = rawUrl;
  for (let redirects = 0; redirects <= options.maxRedirects; redirects += 1) {
    const target = await validateUrlTarget(current, options);
    const response = await requestOnce(target, options, deadline);
    if (response.statusCode !== undefined && response.statusCode >= 300 && response.statusCode < 400) {
      const location = response.headers.location;
      response.on("error", () => undefined);
      response.destroy();
      if (typeof location !== "string" || location.length === 0) {
        throw new AppError("E_UPSTREAM_ERROR", "Redirect response missing Location header.", {
          details: { status: response.statusCode, host: target.url.hostname },
        });
      }
      if (redirects === options.maxRedirects) {
        throw new AppError("E_UPSTREAM_ERROR", "Too many redirects while fetching URL.", {
          details: { reason: "too_many_redirects", host: target.url.hostname },
        });
      }
      let next: URL;
      try {
        next = new URL(location, target.url);
      } catch {
        throw new AppError("E_UPSTREAM_ERROR", "Invalid redirect Location.", {
          details: { host: target.url.hostname },
        });
      }
      current = next.toString();
      continue;
    }
    if (response.statusCode === undefined || response.statusCode < 200 || response.statusCode >= 300) {
      const status = response.statusCode ?? 0;
      response.resume();
      throw new AppError("E_UPSTREAM_ERROR", `URL fetch failed with HTTP ${status}.`, {
        retryable: status >= 500,
        details: { status, host: target.url.hostname },
      });
    }
    const contentTypeHeader = response.headers["content-type"];
    const contentType = typeof contentTypeHeader === "string" ? contentTypeHeader : null;
    const hash = createHash("sha256");
    let size = 0;
    const out = createWriteStream(tempPath, { mode: 0o600 });
    try {
      await new Promise<void>((resolve, reject) => {
        let settled = false;
        const fail = (err: Error): void => {
          if (settled) return;
          settled = true;
          response.destroy();
          out.destroy();
          reject(err);
        };
        const timer = setTimeout(() => {
          fail(
            new AppError("E_UPSTREAM_TIMEOUT", "URL fetch timed out.", {
              details: { host: target.url.hostname, timeout_ms: options.timeoutMs },
            }),
          );
        }, Math.max(1, deadline - Date.now()));
        response.on("data", (chunk: Buffer) => {
          size += chunk.length;
          if (size > options.maxBytes) {
            clearTimeout(timer);
            fail(
              new AppError("E_LIMIT_EXCEEDED", `URL fetch exceeds MAX_URL_FETCH_BYTES (${options.maxBytes}).`, {
                details: { limit: "MAX_URL_FETCH_BYTES", max: options.maxBytes, actual: size },
              }),
            );
            return;
          }
          hash.update(chunk);
          if (!out.write(chunk)) {
            response.pause();
            out.once("drain", () => response.resume());
          }
        });
        response.on("error", (err) => {
          clearTimeout(timer);
          fail(
            new AppError("E_UPSTREAM_ERROR", `URL fetch stream error: ${sanitizeMessage(err.message, 256)}`, {
              details: { host: target.url.hostname },
            }),
          );
        });
        out.on("error", (err) => {
          clearTimeout(timer);
          fail(new AppError("E_INTERNAL", `Failed to write URL download: ${sanitizeMessage(err.message, 256)}`));
        });
        response.on("end", () => {
          clearTimeout(timer);
          if (settled) return;
          out.end(() => {
            if (settled) return;
            settled = true;
            resolve();
          });
        });
      });
    } catch (err) {
      await unlink(tempPath).catch(() => undefined);
      throw err;
    }
    return {
      tempPath,
      finalUrl: target.url.toString(),
      fetchedBytes: size,
      contentType,
      sha256: `sha256:${hash.digest("hex")}`,
      sizeBytes: size,
    };
  }
  throw new AppError("E_UPSTREAM_ERROR", "Too many redirects while fetching URL.", {
    details: { reason: "too_many_redirects" },
  });
}

function requestOnce(
  target: ValidatedTarget,
  options: UrlGuardOptions,
  deadline: number,
): Promise<import("node:http").IncomingMessage> {
  return new Promise((resolve, reject) => {
    const remaining = deadline - Date.now();
    if (remaining <= 0) {
      reject(
        new AppError("E_UPSTREAM_TIMEOUT", "URL fetch timed out.", {
          details: { host: target.url.hostname, timeout_ms: options.timeoutMs },
        }),
      );
      return;
    }
    const pinned = target.addresses[0] as string;
    const family = net.isIP(pinned);
    const request = https.request(
      {
        protocol: "https:",
        hostname: target.url.hostname,
        port: target.url.port === "" ? 443 : Number(target.url.port),
        path: `${target.url.pathname}${target.url.search}`,
        method: "GET",
        headers: {
          "User-Agent": options.userAgent,
          "Accept-Encoding": "identity",
        },
        lookup: ((hostname: string, lookupOptions: unknown, callback?: (...args: unknown[]) => void) => {
          const cb = typeof lookupOptions === "function" ? lookupOptions : callback;
          const opts = typeof lookupOptions === "object" && lookupOptions !== null ? (lookupOptions as { all?: boolean }) : {};
          if (typeof cb !== "function") return;
          if (opts.all) {
            cb(null, [{ address: pinned, family }]);
          } else {
            cb(null, pinned, family);
          }
        }) as unknown as NonNullable<import("node:https").RequestOptions["lookup"]>,
      },
      (response) => resolve(response),
    );
    request.setTimeout(remaining, () => {
      request.destroy(
        new AppError("E_UPSTREAM_TIMEOUT", "URL fetch timed out.", {
          details: { host: target.url.hostname, timeout_ms: options.timeoutMs },
        }),
      );
    });
    request.on("error", (err) => {
      if (err instanceof AppError) {
        reject(err);
        return;
      }
      reject(
        new AppError("E_UPSTREAM_ERROR", `URL fetch failed: ${sanitizeMessage(err.message, 256)}`, {
          details: { host: target.url.hostname },
        }),
      );
    });
    request.end();
  });
}
