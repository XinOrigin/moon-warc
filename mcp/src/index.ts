#!/usr/bin/env node
import process from "node:process";
import { format } from "node:util";
import { StdioServerTransport } from "@modelcontextprotocol/sdk/server/stdio.js";
import { loadConfig } from "./config.js";
import { Logger } from "./log.js";
import { createMoonWarcServer } from "./server.js";

const consoleSink = console as unknown as Record<string, (...args: unknown[]) => void>;
for (const method of ["log", "info", "debug", "warn"] as const) {
  consoleSink[method] = (...args: unknown[]): void => {
    process.stderr.write(`${format(...args)}\n`);
  };
}

const config = loadConfig();
const logger = new Logger(config.logLevel);
for (const warning of config.warnings) {
  logger.warn("config", { warning });
}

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
