import http from "node:http";
import net from "node:net";
import type { IncomingMessage, ServerResponse } from "node:http";
import type { AuthInfo } from "@modelcontextprotocol/sdk/server/auth/types.js";
import { StreamableHTTPServerTransport } from "@modelcontextprotocol/sdk/server/streamableHttp.js";
import { bootstrapToken, verifyBearerToken, type TokenClaims } from "../auth/tokens.js";
import type { ServerConfig } from "../config.js";
import type { Engine } from "../engine.js";
import { AppError, isAppError, sanitizeMessage } from "../errors.js";
import { newRequestId } from "../ids.js";
import type { Logger } from "../log.js";
import { buildMcpServer } from "../server.js";
import { writeAudit } from "../services/helpers.js";
import type { ServiceContext } from "../services/types.js";
import { createToolRegistry, type ToolDefinition } from "../tools/registry.js";
import { SlidingWindowLimiter } from "./rateLimit.js";

const JOB_SUBMIT_TOOLS = new Set([
  "validate_archive",
  "extract_content",
  "analyze_corpus_quality",
  "deduplicate_corpus",
  "export_dataset",
]);

const LOOPBACK_HOSTS = new Set(["127.0.0.1", "::1", "localhost"]);

export interface HttpServerOptions {
  engine: Engine;
  logger: Logger;
  registry?: ToolDefinition[];
  clock?: () => Date;
}

export interface RunningHttpServer {
  server: http.Server;
  host: string;
  port: number;
  url: string;
  close(): Promise<void>;
}

interface JsonRpcMessage {
  jsonrpc?: unknown;
  id?: unknown;
  method?: unknown;
  params?: unknown;
}

function isLoopbackHost(host: string): boolean {
  const normalized = host.trim().toLowerCase().replace(/^\[|\]$/g, "");
  if (LOOPBACK_HOSTS.has(normalized) || normalized === "::1") {
    return true;
  }
  if (net.isIP(normalized) === 4) {
    const octets = normalized.split(".").map((part) => Number(part));
    return octets.length === 4 && octets[0] === 127 && octets.every((part) => part >= 0 && part <= 255);
  }
  return false;
}

function forwardedHostHeader(value: string | string[] | undefined): string | undefined {
  const raw = Array.isArray(value) ? value[value.length - 1] : value;
  if (raw === undefined) {
    return undefined;
  }
  const parts = raw.split(",").map((part) => part.trim()).filter((part) => part.length > 0);
  return parts.length > 0 ? parts[parts.length - 1] : undefined;
}

function normalizeOrigin(origin: string): string {
  try {
    return new URL(origin).origin.toLowerCase();
  } catch {
    return origin.trim().toLowerCase().replace(/\/+$/, "");
  }
}

function hostHasPort(host: string): boolean {
  if (host.startsWith("[")) {
    return /\]:\d+$/.test(host);
  }
  return /:\d+$/.test(host);
}

function buildAllowedHosts(config: ServerConfig, port: number): Set<string> {
  const hosts = new Set<string>();
  const add = (value: string): void => {
    const normalized = value.trim().toLowerCase();
    if (normalized.length === 0) {
      return;
    }
    hosts.add(normalized);
    if (!hostHasPort(normalized)) {
      hosts.add(`${normalized}:${port}`);
    }
  };
  for (const loopback of ["127.0.0.1", "localhost", "[::1]"]) {
    add(loopback);
  }
  if (!["0.0.0.0", "::", "[::]"].includes(config.httpHost.toLowerCase())) {
    add(config.httpHost);
  }
  for (const entry of config.httpPublicHosts) {
    add(entry);
  }
  return hosts;
}

function buildAllowedOrigins(config: ServerConfig, port: number): Set<string> {
  const origins = new Set<string>();
  const add = (value: string): void => {
    const normalized = normalizeOrigin(value);
    if (normalized.length > 0) {
      origins.add(normalized);
    }
  };
  for (const loopback of ["127.0.0.1", "localhost", "[::1]"]) {
    add(`http://${loopback}:${port}`);
    add(`https://${loopback}:${port}`);
  }
  for (const entry of config.httpPublicHosts) {
    add(`https://${entry}`);
  }
  for (const entry of config.httpAllowedOrigins) {
    add(entry);
  }
  return origins;
}

function headerValue(value: string | string[] | undefined): string | undefined {
  if (Array.isArray(value)) {
    return value[0];
  }
  return value;
}

function sendJson(
  res: ServerResponse,
  status: number,
  body: unknown,
  headers: Record<string, string> = {},
): void {
  if (res.headersSent) {
    res.end();
    return;
  }
  const payload = JSON.stringify(body);
  res.writeHead(status, {
    "Content-Type": "application/json; charset=utf-8",
    "Content-Length": Buffer.byteLength(payload, "utf8"),
    "Cache-Control": "no-store",
    "X-Content-Type-Options": "nosniff",
    ...headers,
  });
  res.end(payload);
}

function jsonRpcError(
  status: number,
  code: number,
  message: string,
  data: Record<string, unknown> | undefined,
  id: unknown = null,
  headers: Record<string, string> = {},
): { status: number; body: Record<string, unknown>; headers: Record<string, string> } {
  return {
    status,
    headers,
    body: {
      jsonrpc: "2.0",
      id: id ?? null,
      error: {
        code,
        message,
        ...(data !== undefined ? { data } : {}),
      },
    },
  };
}

function readBody(
  req: IncomingMessage,
  maxBytes: number,
): Promise<{ ok: true; buffer: Buffer } | { ok: false; actual: number }> {
  const declared = Number(headerValue(req.headers["content-length"]));
  if (Number.isFinite(declared) && declared > maxBytes) {
    req.resume();
    return Promise.resolve({ ok: false, actual: declared });
  }
  return new Promise((resolve, reject) => {
    const chunks: Buffer[] = [];
    let total = 0;
    let settled = false;
    const cleanup = (): void => {
      req.off("data", onData);
      req.off("end", onEnd);
      req.off("error", onError);
    };
    const onData = (chunk: Buffer | string): void => {
      const buffer = typeof chunk === "string" ? Buffer.from(chunk) : chunk;
      total += buffer.length;
      if (total > maxBytes) {
        settled = true;
        cleanup();
        req.resume();
        resolve({ ok: false, actual: total });
        return;
      }
      chunks.push(buffer);
    };
    const onEnd = (): void => {
      if (settled) return;
      settled = true;
      cleanup();
      resolve({ ok: true, buffer: Buffer.concat(chunks) });
    };
    const onError = (err: Error): void => {
      if (settled) return;
      settled = true;
      cleanup();
      reject(err);
    };
    req.on("data", onData);
    req.on("end", onEnd);
    req.on("error", onError);
  });
}

function extractJobSubmitRequests(parsed: unknown): Array<{ id: unknown; tool: string }> {
  const messages: JsonRpcMessage[] = Array.isArray(parsed) ? (parsed as JsonRpcMessage[]) : [parsed as JsonRpcMessage];
  const requests: Array<{ id: unknown; tool: string }> = [];
  for (const message of messages) {
    if (message === null || typeof message !== "object") {
      continue;
    }
    if (message.method !== "tools/call") {
      continue;
    }
    const params = message.params as { name?: unknown } | undefined;
    if (params && typeof params.name === "string" && JOB_SUBMIT_TOOLS.has(params.name)) {
      requests.push({ id: message.id ?? null, tool: params.name });
    }
  }
  return requests;
}

function auditContext(claims: TokenClaims | null, clock: () => Date): ServiceContext {
  return {
    tenant_id: claims?.tenant_id ?? "unknown",
    agent_id: claims?.agent_id ?? "unknown",
    scopes: claims?.scopes ?? [],
    request_id: newRequestId(clock().getTime()),
    transport: "http",
  };
}

export async function startHttpServer(options: HttpServerOptions): Promise<RunningHttpServer> {
  const { engine, logger } = options;
  const config = engine.config;
  const clock = options.clock ?? engine.clock;
  const registry = options.registry ?? createToolRegistry(engine);

  if (!isLoopbackHost(config.httpHost) && !config.httpAllowInsecureBind) {
    throw new AppError(
      "E_INVALID_ARGUMENT",
      `Refusing to bind non-loopback address ${config.httpHost} without --allow-insecure-bind (terminate TLS in front of the server).`,
    );
  }
  if (!isLoopbackHost(config.httpHost)) {
    logger.warn("binding non-loopback HTTP address; ensure TLS termination and Host/Origin allowlists are configured", {
      host: config.httpHost,
    });
  }

  bootstrapToken(engine.store, config, logger);

  const tokenLimiter = new SlidingWindowLimiter(config.rateLimitRpm, 60_000, () => clock().getTime());
  const authFailureLimiter = new SlidingWindowLimiter(config.rateLimitRpm, 60_000, () => clock().getTime());

  let actualPort = config.httpPort;
  let allowedHosts = buildAllowedHosts(config, actualPort);
  let allowedOrigins = buildAllowedOrigins(config, actualPort);

  const handleRequest = async (req: IncomingMessage, res: ServerResponse): Promise<void> => {
    const started = Date.now();
    const method = (req.method ?? "GET").toUpperCase();
    let url: URL;
    try {
      url = new URL(req.url ?? "/", "http://localhost");
    } catch {
      sendJson(res, 400, { error: "bad_request" });
      return;
    }
    if (url.pathname !== "/mcp") {
      sendJson(res, 404, { error: "not_found" });
      return;
    }

    const forwardedHost = config.httpTrustedProxy ? forwardedHostHeader(req.headers["x-forwarded-host"]) : undefined;
    const hostHeader = (forwardedHost ?? headerValue(req.headers.host) ?? "").split(",")[0]?.trim().toLowerCase() ?? "";
    if (!allowedHosts.has(hostHeader)) {
      sendJson(res, 421, { error: "misdirected_request", code: "E_FORBIDDEN", reason: "host_not_allowed" });
      return;
    }

    const originHeader = headerValue(req.headers.origin);
    const corsHeaders: Record<string, string> = {};
    if (originHeader !== undefined) {
      const normalizedOrigin = normalizeOrigin(originHeader);
      if (!allowedOrigins.has(normalizedOrigin)) {
        sendJson(res, 403, { error: "forbidden_origin", code: "E_FORBIDDEN", reason: "origin_not_allowed" });
        return;
      }
      corsHeaders["Access-Control-Allow-Origin"] = originHeader;
      corsHeaders["Vary"] = "Origin";
      corsHeaders["Access-Control-Allow-Headers"] = "Authorization, Content-Type, MCP-Protocol-Version, Mcp-Session-Id";
      corsHeaders["Access-Control-Allow-Methods"] = "POST, DELETE";
      corsHeaders["Access-Control-Max-Age"] = "600";
      for (const [key, value] of Object.entries(corsHeaders)) {
        res.setHeader(key, value);
      }
    }
    if (method === "OPTIONS") {
      res.writeHead(204, corsHeaders);
      res.end();
      return;
    }

    const now = clock().toISOString();
    const clientIp = req.socket.remoteAddress ?? "unknown";
    const preAuthDecision = authFailureLimiter.peek(clientIp);
    if (!preAuthDecision.allowed) {
      const retryAfterSeconds = Math.max(1, Math.ceil(preAuthDecision.retryAfterMs / 1000));
      sendJson(
        res,
        429,
        { error: "rate_limited", code: "E_RATE_LIMITED", retry_after_ms: preAuthDecision.retryAfterMs },
        { "Retry-After": String(retryAfterSeconds), ...corsHeaders },
      );
      return;
    }
    let claims: TokenClaims;
    try {
      claims = verifyBearerToken(engine.store, headerValue(req.headers.authorization), now);
    } catch (err) {
      const authDecision = authFailureLimiter.check(clientIp);
      if (!authDecision.allowed) {
        const retryAfterSeconds = Math.max(1, Math.ceil(authDecision.retryAfterMs / 1000));
        sendJson(
          res,
          429,
          {
            error: "rate_limited",
            code: "E_RATE_LIMITED",
            retry_after_ms: authDecision.retryAfterMs,
          },
          { "Retry-After": String(retryAfterSeconds), ...corsHeaders },
        );
        return;
      }
      const appErr = isAppError(err) ? err : new AppError("E_UNAUTHENTICATED", "Unauthorized.");
      const reason = typeof appErr.details?.reason === "string" ? appErr.details.reason : "invalid_token";
      try {
        writeAudit(engine.store, auditContext(null, clock), {
          tool: "http",
          action: "authenticate",
          outcome: "denied",
          errorCode: "E_UNAUTHENTICATED",
          detail: { reason },
          now,
        });
      } catch {
        // Audit failures must not mask the auth response.
      }
      logger.warn("http authentication failed", { reason });
      sendJson(
        res,
        401,
        { error: "unauthorized", code: "E_UNAUTHENTICATED", reason },
        { "WWW-Authenticate": 'Bearer realm="moon-warc-mcp"', ...corsHeaders },
      );
      return;
    }

    const enforceTokenLimit = (count: number): boolean => {
      const tokenDecision = tokenLimiter.checkMany(claims.token_id, count);
      if (tokenDecision.allowed) {
        return true;
      }
      const retryAfterSeconds = Math.max(1, Math.ceil(tokenDecision.retryAfterMs / 1000));
      try {
        writeAudit(engine.store, auditContext(claims, clock), {
          tool: "http",
          action: "rate_limit",
          outcome: "denied",
          errorCode: "E_RATE_LIMITED",
          detail: { scope: "token", retry_after_ms: tokenDecision.retryAfterMs, count },
          now,
        });
      } catch {
        // Ignore audit failures.
      }
      const error = jsonRpcError(
        429,
        -32000,
        "Rate limit exceeded.",
        {
          code: "E_RATE_LIMITED",
          retryable: true,
          details: { retry_after_ms: tokenDecision.retryAfterMs, scope: "token" },
        },
        null,
        { "Retry-After": String(retryAfterSeconds), ...corsHeaders },
      );
      sendJson(res, error.status, error.body, error.headers);
      return false;
    };

    if (method === "GET") {
      if (!enforceTokenLimit(1)) {
        return;
      }
      sendJson(
        res,
        405,
        {
          jsonrpc: "2.0",
          id: null,
          error: { code: -32000, message: "Method not allowed. Stateless server does not offer a GET SSE stream." },
        },
        { Allow: "POST, DELETE", ...corsHeaders },
      );
      return;
    }
    if (method !== "POST" && method !== "DELETE") {
      if (!enforceTokenLimit(1)) {
        return;
      }
      sendJson(
        res,
        405,
        { jsonrpc: "2.0", id: null, error: { code: -32000, message: "Method not allowed." } },
        { Allow: "POST, DELETE", ...corsHeaders },
      );
      return;
    }

    let parsedBody: unknown;
    let submitRateChecked = false;
    if (method === "POST") {
      const contentType = headerValue(req.headers["content-type"]) ?? "";
      if (!/^application\/json(?:\s*;|$)/i.test(contentType.trim())) {
        if (!enforceTokenLimit(1)) {
          return;
        }
        sendJson(res, 415, { error: "unsupported_media_type", code: "E_INVALID_ARGUMENT" }, corsHeaders);
        return;
      }
      const body = await readBody(req, config.maxRequestBodyBytes);
      if (!body.ok) {
        if (!enforceTokenLimit(1)) {
          return;
        }
        sendJson(
          res,
          413,
          {
            error: "payload_too_large",
            code: "E_LIMIT_EXCEEDED",
            details: { limit: "MAX_REQUEST_BODY_BYTES", max: config.maxRequestBodyBytes, actual: body.actual },
          },
          corsHeaders,
        );
        return;
      }
      try {
        parsedBody = JSON.parse(body.buffer.toString("utf8"));
      } catch {
        if (!enforceTokenLimit(1)) {
          return;
        }
        sendJson(
          res,
          400,
          { jsonrpc: "2.0", id: null, error: { code: -32700, message: "Parse error: Invalid JSON" } },
          corsHeaders,
        );
        return;
      }
      const messageCount = Array.isArray(parsedBody) ? Math.max(1, parsedBody.length) : 1;
      if (!enforceTokenLimit(messageCount)) {
        return;
      }
      const jobRequests = extractJobSubmitRequests(parsedBody);
      if (jobRequests.length > 0) {
        const jobDecision = engine.jobs.checkSubmitRate(claims.tenant_id, claims.agent_id, jobRequests.length);
        submitRateChecked = true;
        if (!jobDecision.allowed) {
          const retryAfterSeconds = Math.max(1, Math.ceil(jobDecision.retryAfterMs / 1000));
          try {
            writeAudit(engine.store, auditContext(claims, clock), {
              tool: jobRequests[0]?.tool ?? "http",
              action: "rate_limit",
              outcome: "denied",
              errorCode: "E_RATE_LIMITED",
              detail: { scope: "agent", retry_after_ms: jobDecision.retryAfterMs, count: jobRequests.length },
              now,
            });
          } catch {
            // Ignore audit failures.
          }
          const error = jsonRpcError(
            429,
            -32000,
            "Job submit rate limit exceeded.",
            {
              code: "E_RATE_LIMITED",
              retryable: true,
              details: { retry_after_ms: jobDecision.retryAfterMs, scope: "agent" },
            },
            jobRequests[0]?.id ?? null,
            { "Retry-After": String(retryAfterSeconds), ...corsHeaders },
          );
          sendJson(res, error.status, error.body, error.headers);
          return;
        }
      }
    } else if (!enforceTokenLimit(1)) {
      return;
    }

    const authInfo: AuthInfo = {
      token: claims.token_id,
      clientId: claims.agent_id,
      scopes: claims.scopes,
      ...(claims.expires_at !== null ? { expiresAt: Math.floor(Date.parse(claims.expires_at) / 1000) } : {}),
      extra: {
        tenant_id: claims.tenant_id,
        agent_id: claims.agent_id,
        token_id: claims.token_id,
        submit_rate_checked: submitRateChecked,
      },
    };
    (req as IncomingMessage & { auth?: AuthInfo }).auth = authInfo;

    const mcpServer = buildMcpServer(engine, config, logger, registry);
    const transport = new StreamableHTTPServerTransport({
      sessionIdGenerator: undefined,
      enableJsonResponse: true,
      maxRequestBodySize: config.maxRequestBodyBytes,
    });
    let closed = false;
    const cleanup = (): void => {
      if (closed) {
        return;
      }
      closed = true;
      void mcpServer.close().catch(() => undefined);
    };
    res.on("close", cleanup);
    try {
      await mcpServer.connect(transport);
      if (method === "POST") {
        await transport.handleRequest(req, res, parsedBody);
      } else {
        await transport.handleRequest(req, res);
      }
    } catch (err) {
      cleanup();
      const message = err instanceof Error ? err.message : String(err);
      logger.error("http request failed", {
        method,
        error: sanitizeMessage(message, 256),
        token_id: claims.token_id,
      });
      if (!res.headersSent) {
        sendJson(res, 500, { error: "internal_error", code: "E_INTERNAL" }, corsHeaders);
      } else {
        res.end();
      }
      return;
    }
    logger.debug("http request", {
      method,
      status: res.statusCode,
      duration_ms: Date.now() - started,
      token_id: claims.token_id,
      tenant_id: claims.tenant_id,
      agent_id: claims.agent_id,
    });
  };

  const server = http.createServer((req, res) => {
    void handleRequest(req, res).catch((err) => {
      logger.error("unhandled http error", {
        error: sanitizeMessage(err instanceof Error ? err.message : String(err), 256),
      });
      if (!res.headersSent) {
        sendJson(res, 500, { error: "internal_error", code: "E_INTERNAL" });
      } else {
        res.end();
      }
    });
  });
  server.on("clientError", (_err, socket) => {
    if (socket.writable) {
      socket.end("HTTP/1.1 400 Bad Request\r\nConnection: close\r\n\r\n");
    }
  });

  await new Promise<void>((resolve, reject) => {
    const onError = (err: Error): void => {
      server.off("listening", onListening);
      reject(err);
    };
    const onListening = (): void => {
      server.off("error", onError);
      resolve();
    };
    server.once("error", onError);
    server.once("listening", onListening);
    server.listen(config.httpPort, config.httpHost);
  });
  const address = server.address();
  if (address === null || typeof address === "string") {
    await new Promise<void>((resolve) => server.close(() => resolve()));
    throw new AppError("E_INTERNAL", "HTTP server did not bind a TCP port.");
  }
  actualPort = address.port;
  allowedHosts = buildAllowedHosts(config, actualPort);
  allowedOrigins = buildAllowedOrigins(config, actualPort);
  const displayHost = config.httpHost === "0.0.0.0" || config.httpHost === "::" ? "127.0.0.1" : config.httpHost;
  const urlHost = displayHost.includes(":") && !displayHost.startsWith("[") ? `[${displayHost}]` : displayHost;
  const url = `http://${urlHost}:${actualPort}/mcp`;

  return {
    server,
    host: config.httpHost,
    port: actualPort,
    url,
    async close(): Promise<void> {
      server.closeAllConnections?.();
      await new Promise<void>((resolve) => server.close(() => resolve()));
    },
  };
}
