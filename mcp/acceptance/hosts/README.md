# G2 independent host runs

Transcripts and harness for the G2 host matrix (`docs/mcp/acceptance-metrics.md` §5.2). Each host run is produced by `run-host.mjs`, which configures the host in an isolated temp home, starts the moon-warc MCP server over stdio, and drives the Archive Audit workflow (`register_archive -> inspect_archive -> validate_archive` for `docs/sample-timemachine.wacz` and `docs/sample-cli.warc`).

## Files

- `mock-llm.mjs` — deterministic local LLM API stub (Anthropic Messages, OpenAI Responses, OpenAI Chat Completions). It scripts the six tool calls and final answer; the host under test performs its own MCP client work (config loading, server spawn, `initialize`, `tools/list`, `tools/call`, result handling). No external account or API key is used.
- `run-host.mjs` — runs one host headless and writes `mcp/acceptance/hosts/<host>.json` (`schema: moon-warc.host-run/1`).
- `claude-code.json` — Claude Code 2.1.358, PASS (6 tool calls, 12 tools discovered).
- `codex-cli.json` — Codex CLI 0.180.0, PASS (6 tool calls, 12 tools discovered; MCP tools exposed as namespace `mcp__moon_warc`).
- `continue.json` — Continue CLI 1.5.47, PASS (6 tool calls, 12 tools discovered).
- `cline.json` — Cline 3.0.77, FAIL before any model request: its JSON Schema validator rejects `register_archive`'s `metadata.propertyNames` schema (`'JSON Schema propertyNames that does not use a string schema' functionality not supported.`). Isolated with a minimal MCP server: adding `type: "string"` to `propertyNames` (or removing the keyword) makes Cline load the tool. The fix belongs in `mcp/src`.

## Run

```bash
# Prerequisites: Node >= 22.13, built moon-warc CLI and mcp/ server, host CLI on PATH
node mcp/acceptance/hosts/run-host.mjs --host claude-code
node mcp/acceptance/hosts/run-host.mjs --host codex-cli
node mcp/acceptance/hosts/run-host.mjs --host continue
node mcp/acceptance/hosts/run-host.mjs --host cline

# Regenerate mcp/acceptance/hosts.json from committed transcripts + local validators
node mcp/scripts/hosts.mjs

# Re-run every detected host and regenerate hosts.json
node mcp/scripts/hosts.mjs --run-hosts
```

Host CLIs used on device `4cd71187fc67` (Node v24.24.0, npm 11.21.3):

```bash
npm i -g @anthropic-ai/claude-code@2.1.358 @openai/codex@0.180.0 @continuedev/cli@1.5.47 cline@3.0.77
```

## Hosted-model runs

The committed runs use the local stub because no external LLM account or API key is configured on the device. To run with a hosted model instead, provide credentials and adjust the provider config in `run-host.mjs` (or use the host's own login):

- Claude Code: `ANTHROPIC_API_KEY` (or `claude` login) — remove the local `ANTHROPIC_BASE_URL` override.
- Codex CLI: `OPENAI_API_KEY` (or `codex login`) — remove the `localstub` provider override.
- Continue: an OpenAI-compatible API key / provider in `config.yaml`.
- Cline: an `openai-native` (or other provider) key; blocked until the `propertyNames` schema issue is fixed.
