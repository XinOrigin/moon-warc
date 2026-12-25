import { chmodSync, mkdirSync } from "node:fs";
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
import { DecompressionBudget } from "./services/decompression.js";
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
  readonly decompression: DecompressionBudget;
  private readonly jobsImpl: JobServiceImpl;
  private readonly artifactsImpl: ArtifactServiceImpl;
  private reaperTimer: NodeJS.Timeout | undefined;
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
    this.decompression = new DecompressionBudget(this.config.maxDecompressedBytes);
    this.archive = new ArchiveServiceImpl(
      store,
      this.config,
      this.adapter,
      this.artifactsImpl,
      this.jobsImpl,
      this.clock,
      this.logger,
      this.decompression,
    );
    const searchImpl = new SearchServiceImpl(
      store,
      this.config,
      this.adapter,
      this.clock,
      this.logger,
      this.decompression,
    );
    this.search = searchImpl;
    this.replay = new ReplayServiceImpl(
      store,
      this.config,
      this.adapter,
      searchImpl,
      this.clock,
      this.decompression,
    );
    this.corpus = new CorpusServiceImpl(
      store,
      this.config,
      this.adapter,
      this.artifactsImpl,
      this.jobsImpl,
      this.clock,
      this.logger,
      this.decompression,
    );
  }

  static async create(options: EngineOptions): Promise<Engine> {
    const adapter = options.adapter ?? new CliExecutionAdapter(options.config, options.logger);
    mkdirSync(options.config.homeDir, { recursive: true, mode: 0o700 });
    try {
      chmodSync(options.config.homeDir, 0o700);
    } catch {
      // Best-effort on filesystems that do not support POSIX modes.
    }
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
    engine.startReaper();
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

  private startReaper(): void {
    const runReap = (): void => {
      const ctx = this.createContext({ scopes: [...this.config.scopes, "admin"] as Scope[] });
      void this.jobsImpl.reap({ now: this.clock().toISOString() }, ctx).catch((err) => {
        this.logger.debug("reaper failed", {
          error: err instanceof Error ? err.message : String(err),
        });
      });
    };
    runReap();
    this.reaperTimer = setInterval(runReap, 30_000);
    this.reaperTimer.unref?.();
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
      this.reaperTimer = undefined;
    }
    this.jobsImpl.stop();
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
