# Ecosystem & Integration

Downstream entry points for `moon-warc` v0.9.0. This is the prepared release
and has not been published to `mooncakes.io`. Everything here is reproducible
locally with the MoonBit toolchain and Python 3; no paid services are required.

| Path | What it shows | Command |
| --- | --- | --- |
| [`REPLAYWEB.md`](REPLAYWEB.md) | ReplayWeb.page replay of `moon-warc` WACZ 1.1.1 (screenshots + 3-browser verification) | `python3 scripts/verify_replayweb.py --screenshots` |
| [`COMMON_CRAWL.md`](COMMON_CRAWL.md) | 3-command verification of a real `CC-MAIN-2025-38` segment | see the 3 lines in the doc |
| [`CONSUMER.md`](CONSUMER.md) | `moon add XinOrigin/moon_warc` consumer project | `moon new` + `moon add` |
| [`examples/corpus_to_jsonl`](../examples/corpus_to_jsonl/) | WARC → FineWeb-style corpus JSONL (native + JS, byte-identical) | `moon run examples/corpus_to_jsonl --target native` |
| [`examples/replayweb`](../examples/replayweb/) | `<replay-web-page>` embed page with sample switcher | `python3 -m http.server 8000` → `/examples/replayweb/` |
| [`examples/crawler_to_rag`](../examples/crawler_to_rag/) | Capture → `.warc.gz` → WACZ → HTTP 206 → corpus pipeline | `moon run examples/crawler_to_rag --target native` |
| [`scripts/demo_ecosystem.sh`](../scripts/demo_ecosystem.sh) | Runs CLI + both examples end to end | `bash scripts/demo_ecosystem.sh` |
| [`scripts/demo_replayweb.sh`](../scripts/demo_replayweb.sh) | Packs samples (incl. real CC) and serves the replay demo | `bash scripts/demo_replayweb.sh` |
| [`scripts/verify_pages.py`](../scripts/verify_pages.py) | Cross-browser smoke test of `docs/index.html` | `python3 scripts/verify_pages.py` |

## Community files

- [`CONTRIBUTING.md`](../CONTRIBUTING.md) — build, test, and PR workflow
- [`CODE_OF_CONDUCT.md`](../CODE_OF_CONDUCT.md) — Contributor Covenant 2.1
- [`SECURITY.md`](../SECURITY.md) — vulnerability reporting and scope
- [`.github/ISSUE_TEMPLATE/`](../.github/ISSUE_TEMPLATE/) — bug / feature forms
- [`.github/pull_request_template.md`](../.github/pull_request_template.md)
- [`docs/community/`](community/) — ready-to-post drafts for awesome-moonbit,
  moonbitlang/skills, and Chinese/English community posts (not posted by CI)
