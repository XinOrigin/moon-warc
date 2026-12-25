#!/usr/bin/env node
import path from "node:path";
import process from "node:process";
import { format } from "node:util";
import { StdioServerTransport } from "@modelcontextprotocol/sdk/server/stdio.js";
import {
  issueToken,
  parseScopes,
  publicTokenRecord,
  VALID_SCOPES,
} from "./auth/tokens.js";
import { loadConfig, type ServerConfig, type TransportKind } from "./config.js";
import { Logger } from "./log.js";
import { createEngineAndRegistry, createMoonWarcServer } from "./server.js";
import { SqliteMetadataStore } from "./store/sqlite.js";
import { startHttpServer } from "./transport/http.js";

const consoleSink = console as unknown as Record<string, (...args: unknown[]) => void>;
for (const method of ["log", "info", "debug", "warn"] as const) {
  consoleSink[method] = (...args: unknown[]): void => {
    process.stderr.write(`${format(...args)}\n`);
  };
}

const USAGE = `Usage:
  moon-warc-mcp [--transport stdio|http] [--host HOST] [--port PORT] [--allow-insecure-bind]
  moon-warc-mcp token create [--tenant-id ID] [--agent-id ID] [--scopes read,write,run,cancel] [--expires-at ISO | --ttl-seconds N]
  moon-warc-mcp token list [--tenant-id ID]
  moon-warc-mcp token revoke --token-id TOKEN_ID

Environment: MOON_WARC_TRANSPORT, MOON_WARC_HTTP_HOST, MOON_WARC_HTTP_PORT, MOON_WARC_HTTP_TOKEN,
MOON_WARC_HTTP_PUBLIC_HOSTS, MOON_WARC_HTTP_ALLOWED_ORIGINS, MOON_WARC_HTTP_TRUSTED_PROXY,
MOON_WARC_HTTP_ALLOW_INSECURE_BIND, MOON_WARC_HTTP_RATE_LIMIT_RPM, MOON_WARC_HTTP_JOB_SUBMIT_RPM,
MOON_WARC_HTTP_MAX_BODY_BYTES, MOON_WARC_TENANT_QUOTA_BYTES, MOON_WARC_AGENT_QUOTA_BYTES.`;

interface ServeArgs {
  transport?: TransportKind;
  host?: string;
  port?: number;
  allowInsecureBind?: boolean;
}

function parseServeArgs(argv: string[]): ServeArgs | "help" {
  const parsed: ServeArgs = {};
  for (let i = 0; i < argv.length; i += 1) {
    const arg = argv[i] as string;
    const next = (): string => {
      i += 1;
      if (i >= argv.length) {
        throw new Error(`missing value for ${arg}`);
      }
      return argv[i] as string;
    };
    if (arg === "--transport") {
      const value = next().trim().toLowerCase();
      if (value !== "stdio" && value !== "http") {
        throw new Error(`--transport must be stdio or http`);
      }
      parsed.transport = value;
    } else if (arg === "--host") {
      parsed.host = next();
    } else if (arg === "--port") {
      const value = Number(next());
      if (!Number.isSafeInteger(value) || value < 0 || value > 65535) {
        throw new Error("--port must be an integer between 0 and 65535");
      }
      parsed.port = value;
    } else if (arg === "--allow-insecure-bind") {
      parsed.allowInsecureBind = true;
    } else if (arg === "--help" || arg === "-h") {
      return "help";
    } else {
      throw new Error(`unknown argument: ${arg}`);
    }
  }
  return parsed;
}

function parseTokenArgs(argv: string[], allowed: string[]): Record<string, string | boolean> {
  const parsed: Record<string, string | boolean> = {};
  const allowedSet = new Set(allowed);
  for (let i = 0; i < argv.length; i += 1) {
    const arg = argv[i] as string;
    if (arg === "--help" || arg === "-h") {
      parsed.help = true;
      continue;
    }
    if (!arg.startsWith("--")) {
      throw new Error(`unexpected argument: ${arg}`);
    }
    const key = arg.slice(2);
    if (!allowedSet.has(key)) {
      throw new Error(`unknown flag for token ${allowed.length > 0 ? "subcommand" : "command"}: --${key}`);
    }
    const next = (): string => {
      i += 1;
      if (i >= argv.length) {
        throw new Error(`missing value for ${arg}`);
      }
      return argv[i] as string;
    };
    parsed[key] = next();
  }
  return parsed;
}

const TOKEN_FLAGS: Record<string, string[]> = {
  create: ["tenant-id", "agent-id", "scopes", "expires-at", "ttl-seconds"],
  list: ["tenant-id"],
  revoke: ["token-id"],
};

async function runTokenCommand(argv: string[]): Promise<number> {
  const sub = argv[0];
  if (sub === undefined || sub === "--help" || sub === "-h") {
    process.stdout.write(`${USAGE}\n`);
    return 0;
  }
  const allowedFlags = TOKEN_FLAGS[sub];
  if (allowedFlags === undefined) {
    throw new Error(`unknown token subcommand: ${sub}`);
  }
  const flags = parseTokenArgs(argv.slice(1), allowedFlags);
  if (flags.help === true) {
    process.stdout.write(`${USAGE}\n`);
    return 0;
  }
  const config = loadConfig();
  const logger = new Logger(config.logLevel, { logsDir: path.join(config.homeDir, "logs") });
  for (const warning of config.warnings) {
    logger.warn("config", { warning });
  }
  const store = await SqliteMetadataStore.open(path.join(config.homeDir, "metadata.sqlite3"));
  try {
    if (sub === "create") {
      const tenantId = typeof flags["tenant-id"] === "string" ? flags["tenant-id"] : config.tenantId;
      const agentId = typeof flags["agent-id"] === "string" ? flags["agent-id"] : config.agentId;
      const scopesRaw = typeof flags.scopes === "string" ? flags.scopes : config.scopes.join(",");
      const scopes = parseScopes(scopesRaw);
      if (scopes.length === 0) {
        throw new Error(`--scopes must contain at least one of: ${VALID_SCOPES.join(", ")}`);
      }
      let expiresAt: string | null = null;
      if (typeof flags["expires-at"] === "string") {
        expiresAt = flags["expires-at"];
      } else if (typeof flags["ttl-seconds"] === "string") {
        const ttl = Number(flags["ttl-seconds"]);
        if (!Number.isFinite(ttl) || ttl <= 0) {
          throw new Error("--ttl-seconds must be a positive number");
        }
        expiresAt = new Date(Date.now() + ttl * 1000).toISOString();
      }
      const issued = issueToken(store, {
        tenant_id: tenantId,
        agent_id: agentId,
        scopes,
        expires_at: expiresAt,
        tenantQuotaBytes: config.tenantQuotaBytes,
        agentQuotaBytes: config.agentQuotaBytes,
      });
      process.stdout.write(
        `${JSON.stringify({ token: issued.token, ...publicTokenRecord(issued.record) })}\n`,
      );
      return 0;
    }
    if (sub === "list") {
      const tenantId = typeof flags["tenant-id"] === "string" ? flags["tenant-id"] : undefined;
      const rows = store.listTokens(tenantId).map(publicTokenRecord);
      process.stdout.write(`${JSON.stringify(rows)}\n`);
      return 0;
    }
    if (sub === "revoke") {
      const tokenId = flags["token-id"];
      if (typeof tokenId !== "string" || tokenId.length === 0) {
        throw new Error("token revoke requires --token-id");
      }
      const revokedAt = new Date().toISOString();
      const revoked = store.revokeToken(tokenId, revokedAt);
      if (!revoked) {
        const existing = store.getTokenById(tokenId);
        if (!existing) {
          throw new Error(`token not found: ${tokenId}`);
        }
        process.stdout.write(`${JSON.stringify({ token_id: tokenId, revoked_at: existing.revoked_at })}\n`);
        return 0;
      }
      process.stdout.write(`${JSON.stringify({ token_id: tokenId, revoked_at: revokedAt })}\n`);
      return 0;
    }
    throw new Error(`unknown token subcommand: ${sub}`);
  } finally {
    store.close();
  }
}

function applyServeArgs(config: ServerConfig, args: ServeArgs): void {
  if (args.transport !== undefined) {
    config.transport = args.transport;
  }
  if (args.host !== undefined) {
    config.httpHost = args.host;
  }
  if (args.port !== undefined) {
    config.httpPort = args.port;
  }
  if (args.allowInsecureBind === true) {
    config.httpAllowInsecureBind = true;
  }
}

async function runStdio(config: ServerConfig, logger: Logger): Promise<void> {
  let serverHandle;
  try {
    serverHandle = await createMoonWarcServer({ config, logger });
  } catch (err) {
    logger.error("failed to initialize moon-warc MCP server", {
      error: err instanceof Error ? err.message : String(err),
    });
    process.exit(1);
  }

  const { server, engine } = serverHandle;
  const transport = new StdioServerTransport();
  let shuttingDown = false;

  async function shutdown(code: number, reason: string): Promise<void> {
    if (shuttingDown) {
      return;
    }
    shuttingDown = true;
    logger.info("shutting down", { reason, code });
    engine.killAll();
    try {
      await server.close();
    } catch (err) {
      logger.debug("error while closing server", {
        error: err instanceof Error ? err.message : String(err),
      });
    }
    await engine.close();
    process.exit(code);
  }

  process.on("SIGINT", () => {
    void shutdown(0, "SIGINT");
  });
  process.on("SIGTERM", () => {
    void shutdown(0, "SIGTERM");
  });
  process.on("SIGHUP", () => {
    void shutdown(0, "SIGHUP");
  });
  process.stdin.on("end", () => {
    void shutdown(0, "stdin end");
  });
  process.stdin.on("close", () => {
    void shutdown(0, "stdin close");
  });
  process.on("uncaughtException", (err) => {
    logger.error("uncaught exception", { error: err.stack ?? err.message });
    engine.killAll();
    process.exit(1);
  });
  process.on("unhandledRejection", (reason) => {
    logger.error("unhandled rejection", {
      error: reason instanceof Error ? (reason.stack ?? reason.message) : String(reason),
    });
    engine.killAll();
    process.exit(1);
  });

  server.server.onclose = () => {
    void shutdown(0, "transport closed");
  };

  await server.connect(transport);
  logger.info("server started", {
    version: config.serverVersion,
    home: config.homeDir,
    roots: config.roots,
    adapter: config.adapter,
    engine_mode: config.engineMode,
    timeout_ms: config.timeoutMs,
    max_output_bytes: config.maxOutputBytes,
    max_stderr_bytes: config.maxStderrBytes,
  });
}

async function runHttp(config: ServerConfig, logger: Logger): Promise<void> {
  let engineHandle;
  let httpServer;
  try {
    const created = await createEngineAndRegistry({ config, logger });
    engineHandle = created.engine;
    httpServer = await startHttpServer({
      engine: created.engine,
      logger,
      registry: created.registry,
    });
  } catch (err) {
    logger.error("failed to initialize moon-warc HTTP server", {
      error: err instanceof Error ? err.message : String(err),
    });
    if (engineHandle) {
      await engineHandle.close().catch(() => undefined);
    }
    process.exit(1);
  }

  const engine = engineHandle;
  const running = httpServer;
  let shuttingDown = false;

  async function shutdown(code: number, reason: string): Promise<void> {
    if (shuttingDown) {
      return;
    }
    shuttingDown = true;
    logger.info("shutting down", { reason, code });
    engine.killAll();
    try {
      await running.close();
    } catch (err) {
      logger.debug("error while closing HTTP server", {
        error: err instanceof Error ? err.message : String(err),
      });
    }
    await engine.close();
    process.exit(code);
  }

  process.on("SIGINT", () => {
    void shutdown(0, "SIGINT");
  });
  process.on("SIGTERM", () => {
    void shutdown(0, "SIGTERM");
  });
  process.on("SIGHUP", () => {
    void shutdown(0, "SIGHUP");
  });
  process.on("uncaughtException", (err) => {
    logger.error("uncaught exception", { error: err.stack ?? err.message });
    engine.killAll();
    process.exit(1);
  });
  process.on("unhandledRejection", (reason) => {
    logger.error("unhandled rejection", {
      error: reason instanceof Error ? (reason.stack ?? reason.message) : String(reason),
    });
    engine.killAll();
    process.exit(1);
  });

  logger.info("http listening", {
    host: running.host,
    port: running.port,
    url: running.url,
    version: config.serverVersion,
    home: config.homeDir,
    adapter: config.adapter,
    engine_mode: config.engineMode,
  });
}

async function main(): Promise<void> {
  const argv = process.argv.slice(2);
  if (argv[0] === "token") {
    try {
      const code = await runTokenCommand(argv.slice(1));
      process.exit(code);
    } catch (err) {
      process.stderr.write(`token command error: ${err instanceof Error ? err.message : String(err)}\n`);
      process.exit(2);
    }
  }
  let serveArgs: ServeArgs | "help";
  try {
    serveArgs = parseServeArgs(argv);
  } catch (err) {
    process.stderr.write(`${err instanceof Error ? err.message : String(err)}\n${USAGE}\n`);
    process.exit(2);
  }
  if (serveArgs === "help") {
    process.stdout.write(`${USAGE}\n`);
    process.exit(0);
  }
  const config = loadConfig();
  applyServeArgs(config, serveArgs);
  const logger = new Logger(config.logLevel, { logsDir: path.join(config.homeDir, "logs") });
  for (const warning of config.warnings) {
    logger.warn("config", { warning });
  }
  if (config.transport === "http") {
    await runHttp(config, logger);
  } else {
    await runStdio(config, logger);
  }
}

await main();
