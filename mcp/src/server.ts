import { McpServer } from "@modelcontextprotocol/sdk/server/mcp.js";
import { loadConfig, type ServerConfig } from "./config.js";
import { Engine } from "./engine.js";
import { Logger } from "./log.js";
import { registerTools, type ToolRuntime } from "./tools.js";

export interface CreateServerOptions {
  config?: ServerConfig;
  logger?: Logger;
}

export interface MoonWarcServer {
  server: McpServer;
  runtime: ToolRuntime;
  engine: Engine;
}

interface InitializeLike {
  params?: { protocolVersion?: unknown };
}

interface InitializeResultLike {
  protocolVersion?: unknown;
}

interface RawServerWithInitialize {
  _oninitialize?: (request: InitializeLike) => Promise<InitializeResultLike>;
}

export function createMoonWarcServer(options: CreateServerOptions = {}): MoonWarcServer {
  const config = options.config ?? loadConfig();
  const logger = options.logger ?? new Logger(config.logLevel);
  const engine = new Engine(config, logger);
  let protocolVersion: string | null = null;

  const server = new McpServer(
    { name: "moon-warc-mcp", version: config.serverVersion },
    {
      capabilities: { tools: {} },
      instructions:
        "Moon-Warc MCP server. inspect_archive summarizes a single .warc/.warc.gz/.wacz file; validate_archive checks ISO 28500 / WACZ 1.1.1 conformance (mode=strict|compat). Both return structured results with provenance (engine_version, archive_id, command, exit code).",
    },
  );

  const rawServer = server.server as unknown as RawServerWithInitialize;
  const originalInitialize = rawServer._oninitialize?.bind(rawServer);
  if (typeof originalInitialize === "function") {
    rawServer._oninitialize = async (request: InitializeLike): Promise<InitializeResultLike> => {
      const response = await originalInitialize(request);
      if (typeof response?.protocolVersion === "string") {
        protocolVersion = response.protocolVersion;
      }
      return response;
    };
  }

  const runtime: ToolRuntime = {
    config,
    engine,
    logger,
    serverVersion: config.serverVersion,
    getClientInfo: () => {
      const info = server.server.getClientVersion();
      if (!info) {
        return null;
      }
      return { name: info.name, version: info.version };
    },
    getProtocolVersion: () => protocolVersion,
  };

  registerTools(server, runtime);
  return { server, runtime, engine };
}
