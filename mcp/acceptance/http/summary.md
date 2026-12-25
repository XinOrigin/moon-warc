# MCP v0.9 Acceptance Summary

- Generated: 2026-12-25T08:59:11.153Z
- Transport: http
- Server commit: 3d7e2f5
- CLI version: 0.8.8
- Node: v24.24.0
- Protocol: requested 2026-07-28, negotiated 2025-11-25
- Tools: 8/12 available; missing: extract_content, analyze_corpus_quality, deduplicate_corpus, export_dataset
- Tasks: 20 passed, 0 failed, 10 pending (20/30 (66.7%) overall; 20/20 (100%) of runnable)
- Adaptations: register_archive path sources adapted to HTTPS fixture server (https://127.0.0.1:34043) via MOON_WARC_TEST_ALLOW_ORIGIN and NODE_EXTRA_CA_CERTS

## Workflows

| Workflow | Status | Passed | Failed | Pending | Total |
| --- | --- | --- | --- | --- | --- |
| Archive Audit | passed | 10 | 0 | 0 | 10 |
| Archive-to-Corpus | pending | 0 | 0 | 10 | 10 |
| Historical Change Analysis | passed | 10 | 0 | 0 | 10 |

## Tasks

| ID | Workflow | Status | Duration (ms) | Note |
| --- | --- | --- | --- | --- |
| [A01](tasks/A01.json) | archive-audit | passed | 110 | adapted fixture |
| [A02](tasks/A02.json) | archive-audit | passed | 88 | adapted fixture |
| [A03](tasks/A03.json) | archive-audit | passed | 72 | adapted fixture |
| [A04](tasks/A04.json) | archive-audit | passed | 184 | adapted fixture |
| [A05](tasks/A05.json) | archive-audit | passed | 122 | adapted fixture |
| [A06](tasks/A06.json) | archive-audit | passed | 21 | adapted fixture |
| [A07](tasks/A07.json) | archive-audit | passed | 68 | adapted fixture |
| [A08](tasks/A08.json) | archive-audit | passed | 25 | adapted fixture |
| [A09](tasks/A09.json) | archive-audit | passed | 117 | adapted fixture |
| [A10](tasks/A10.json) | archive-audit | passed | 1872 | adapted fixture |
| [C01](tasks/C01.json) | archive-to-corpus | pending | 0 | missing_tools: extract_content |
| [C02](tasks/C02.json) | archive-to-corpus | pending | 0 | missing_tools: extract_content |
| [C03](tasks/C03.json) | archive-to-corpus | pending | 0 | missing_tools: extract_content |
| [C04](tasks/C04.json) | archive-to-corpus | pending | 0 | missing_tools: extract_content, analyze_corpus_quality |
| [C05](tasks/C05.json) | archive-to-corpus | pending | 0 | missing_tools: analyze_corpus_quality |
| [C06](tasks/C06.json) | archive-to-corpus | pending | 0 | missing_tools: extract_content, deduplicate_corpus |
| [C07](tasks/C07.json) | archive-to-corpus | pending | 0 | missing_tools: extract_content, deduplicate_corpus |
| [C08](tasks/C08.json) | archive-to-corpus | pending | 0 | missing_tools: extract_content, export_dataset |
| [C09](tasks/C09.json) | archive-to-corpus | pending | 0 | missing_tools: extract_content, export_dataset |
| [C10](tasks/C10.json) | archive-to-corpus | pending | 0 | missing_tools: extract_content |
| [H01](tasks/H01.json) | historical-change-analysis | passed | 35 | adapted fixture |
| [H02](tasks/H02.json) | historical-change-analysis | passed | 18 | adapted fixture |
| [H03](tasks/H03.json) | historical-change-analysis | passed | 15 | adapted fixture |
| [H04](tasks/H04.json) | historical-change-analysis | passed | 52 | adapted fixture |
| [H05](tasks/H05.json) | historical-change-analysis | passed | 50 | adapted fixture |
| [H06](tasks/H06.json) | historical-change-analysis | passed | 39 | adapted fixture |
| [H07](tasks/H07.json) | historical-change-analysis | passed | 69 | adapted fixture |
| [H08](tasks/H08.json) | historical-change-analysis | passed | 108 | adapted fixture |
| [H09](tasks/H09.json) | historical-change-analysis | passed | 75 | adapted fixture |
| [H10](tasks/H10.json) | historical-change-analysis | passed | 626 | adapted fixture |

## Pending

- C01: missing_tools: extract_content
- C02: missing_tools: extract_content
- C03: missing_tools: extract_content
- C04: missing_tools: extract_content, analyze_corpus_quality
- C05: missing_tools: analyze_corpus_quality
- C06: missing_tools: extract_content, deduplicate_corpus
- C07: missing_tools: extract_content, deduplicate_corpus
- C08: missing_tools: extract_content, export_dataset
- C09: missing_tools: extract_content, export_dataset
- C10: missing_tools: extract_content

## Commands

```bash
cd mcp && npm ci && npm run build
cd .. && moon build cmd/moon-warc --target native --release
node mcp/acceptance/runner.mjs --transport http --server-dir <server-checkout>
```
