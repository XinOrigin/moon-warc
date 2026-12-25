import { AppError } from "../errors.js";
import type { CorpusService, ServiceContext } from "./types.js";

function notImplemented(capability: string): never {
  throw new AppError("E_NOT_IMPLEMENTED", `${capability} is scheduled for v0.9 Week 4.`, {
    details: { capability, adapter: "cli" },
  });
}

export class CorpusServiceImpl implements CorpusService {
  async extractContent(_input: unknown, _ctx: ServiceContext): Promise<never> {
    return notImplemented("extract_content");
  }

  async analyzeQuality(_input: unknown, _ctx: ServiceContext): Promise<never> {
    return notImplemented("analyze_corpus_quality");
  }

  async deduplicate(_input: unknown, _ctx: ServiceContext): Promise<never> {
    return notImplemented("deduplicate_corpus");
  }

  async exportDataset(_input: unknown, _ctx: ServiceContext): Promise<never> {
    return notImplemented("export_dataset");
  }
}
