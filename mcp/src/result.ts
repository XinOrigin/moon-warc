import { z } from "zod";

export const toolErrorSchema = z.object({
  code: z.string(),
  message: z.string(),
  hint: z.string().optional(),
  source: z.enum(["mcp", "cli"]).optional(),
});

export const toolWarningSchema = z.object({
  code: z.string(),
  message: z.string(),
  record_index: z.number().int().optional(),
  offset: z.number().int().optional(),
  source: z.enum(["mcp", "cli"]).optional(),
});

export const artifactSchema = z.object({
  kind: z.literal("archive"),
  path: z.string(),
  format: z.string().nullable(),
  size_bytes: z.number().int().nullable(),
  sha256: z.string().nullable(),
  archive_id: z.string().nullable(),
});

export const provenanceSchema = z.object({
  engine: z.literal("moon-warc"),
  engine_version: z.string().nullable(),
  engine_mode: z.enum(["binary", "moon-run", "unknown"]),
  command: z.array(z.string()),
  cwd: z.string(),
  exit_code: z.number().int().nullable(),
  signal: z.string().nullable(),
  duration_ms: z.number().int(),
  cli_duration_ms: z.number().int().nullable(),
  started_at: z.string(),
  finished_at: z.string(),
  archive_id: z.string().nullable(),
  archive_path: z.string(),
  archive_sha256: z.string().nullable(),
  archive_size_bytes: z.number().int().nullable(),
  server_version: z.string(),
  client_name: z.string().nullable(),
  client_version: z.string().nullable(),
  protocol_version: z.string().nullable(),
  request_id: z.string().nullable(),
});

export const resultSchema = z.object({
  status: z.enum(["ok", "valid", "invalid", "error"]),
  tool: z.enum(["inspect_archive", "validate_archive"]),
  data: z.object({}).passthrough().nullable(),
  artifacts: z.array(artifactSchema),
  warnings: z.array(toolWarningSchema),
  errors: z.array(toolErrorSchema),
  provenance: provenanceSchema,
});

export type ToolError = z.infer<typeof toolErrorSchema>;
export type ToolWarning = z.infer<typeof toolWarningSchema>;
export type Artifact = z.infer<typeof artifactSchema>;
export type Provenance = z.infer<typeof provenanceSchema>;
export type ToolResult = z.infer<typeof resultSchema>;
export type ToolStatus = ToolResult["status"];
export type ToolName = ToolResult["tool"];
