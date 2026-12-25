import path from "node:path";
import { CliExecutionAdapter } from "./adapter/cli.js";
import type { ExecutionAdapter } from "./adapter/types.js";
import type { ServerConfig } from "./config.js";
import { AppError, isAppError } from "./errors.js";
import { newRequestId } from "./ids.js";
import type { Logger } from "./log.js";
import { ArchiveServiceImpl } from "./services/archive.js";
import { ArtifactServiceImpl } from "./services/artifacts.js";
import { CorpusServiceImpl } from "./services/corpus.js";
import { JobServiceImpl } from "./services/jobs.js";
import { ReplayServiceImpl } from "./services/replay.js";
import { SearchServiceImpl } from "./services/search.js";
import type {
  ArchiveService,
  ArtifactService,
  CorpusService,
  JobService,
  ReplayService,
  Scope,
  SearchService,
  ServiceContext,
} from "./services/types.js";
import { SqliteMetadataStore } from "./store/sqlite.js";

export interface EngineOptions {
  config: ServerConfig;
  logger: Logger;
  clock?: () => Date;
  adapter?: ExecutionAdapter;
}

export class Engine {
  readonly config: ServerConfig;
  readonly logger: Logger;
  readonly clock: () => Date;
  readonly adapter: ExecutionAdapter;
  readonly store: SqliteMetadataStore;
  readonly archive: ArchiveService;
  readonly search: SearchService;
  readonly replay: ReplayService;
  readonly corpus: CorpusService;
  readonly jobs: JobService;
  readonly artifacts: ArtifactService;
  private readonly jobsImpl: JobServiceImpl;
  private readonly artifactsImpl: ArtifactServiceImpl;
  private reaperTimer: NodeJS.Timeout | null = null;
  private closed = false;

  private constructor(
    options: EngineOptions,
    store: SqliteMetadataStore,
    adapter: ExecutionAdapter,
  ) {
    this.config = options.config;
    this.logger = options.logger;
    this.clock = options.clock ?? (() => new Date());
    this.adapter = adapter;
    this.store = store;
    this.artifactsImpl = new ArtifactServiceImpl(store, this.config, this.clock, this.logger);
    this.artifacts = this.artifactsImpl;
    this.jobsImpl = new JobServiceImpl(store, this.config, this.clock, this.logger, this.artifactsImpl);
    this.jobs = this.jobsImpl;
    this.archive = new ArchiveServiceImpl(
      store,
      this.config,
      this.adapter,
      this.artifactsImpl,
      this.jobsImpl,
      this.clock,
      this.logger,
    );
    const searchImpl = new SearchServiceImpl(store, this.config, this.adapter, this.clock, this.logger);
    this.search = searchImpl;
    this.replay = new ReplayServiceImpl(store, this.config, this.adapter, searchImpl, this.clock);
    this.corpus = new CorpusServiceImpl();
  }

  static async create(options: EngineOptions): Promise<Engine> {
    const adapter = options.adapter ?? new CliExecutionAdapter(options.config, options.logger);
    const dbPath = path.join(options.config.homeDir, "metadata.sqlite3");
    const store = await SqliteMetadataStore.open(dbPath);
    const engine = new Engine(options, store, adapter);
    engine.store.ensureAgent(
      engine.config.tenantId,
      engine.config.agentId,
      engine.clock().toISOString(),
      {
        tenantQuotaBytes: engine.config.tenantQuotaBytes,
        agentQuotaBytes: engine.config.agentQuotaBytes,
      },
    );
    try {
      await adapter.version();
    } catch (err) {
      engine.logger.warn("adapter version probe failed at startup", {
        error: err instanceof Error ? err.message : String(err),
      });
    }
    const adminCtx = engine.createContext({ scopes: ["admin"] });
    try {
      await engine.jobsImpl.reap({ now: engine.clock().toISOString() }, adminCtx);
    } catch (err) {
      engine.logger.warn("startup reaper failed", {
        error: err instanceof Error ? err.message : String(err),
      });
    }
    engine.jobsImpl.start();
    engine.reaperTimer = setInterval(() => {
      void engine.jobsImpl
        .reap({ now: engine.clock().toISOString() }, engine.createContext({ scopes: ["admin"] }))
        .catch((err) => {
          engine.logger.debug("periodic reaper failed", {
            error: err instanceof Error ? err.message : String(err),
          });
        });
    }, engine.config.reaperIntervalMs);
    engine.reaperTimer.unref?.();
    return engine;
  }

  createContext(overrides: Partial<ServiceContext> = {}): ServiceContext {
    return {
      tenant_id: this.config.tenantId,
      agent_id: this.config.agentId,
      scopes: [...this.config.scopes] as Scope[],
      request_id: newRequestId(this.clock().getTime()),
      transport: "stdio",
      ...overrides,
    };
  }

  moonWarcVersion(): string {
    return this.adapter.cachedVersion() ?? "unknown";
  }

  killAll(): void {
    this.adapter.killAll();
  }

  async close(): Promise<void> {
    if (this.closed) {
      return;
    }
    this.closed = true;
    if (this.reaperTimer) {
      clearInterval(this.reaperTimer);
      this.reaperTimer = null;
    }
    await this.jobsImpl.stop().catch(() => undefined);
    this.killAll();
    try {
      this.store.close();
    } catch (err) {
      this.logger.debug("error closing metadata store", {
        error: err instanceof Error ? err.message : String(err),
      });
    }
  }
}

export function normalizeError(err: unknown): AppError {
  if (isAppError(err)) {
    return err;
  }
  return new AppError("E_INTERNAL", err instanceof Error ? err.message : String(err));
}
