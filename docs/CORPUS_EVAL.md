# Corpus Extraction Evaluation: `moon-warc` vs `trafilatura`

Archived snapshot date: 2026-12-24 · Machine: 8-core / 16 GB Linux x86_64 device · Toolchain: MoonBit `0.1.20261218`, Python 3.12, `trafilatura 2.4.0`

This document reports a reproducible extraction-quality and latency comparison between
`moon-warc`'s `corpus.extract_html_text` (pure MoonBit, zero dependencies) and
[`trafilatura`](https://github.com/adbar/trafilatura) on 300 human-annotated web pages.
The numeric table is an archived `basic`/`off` snapshot from before the cleaning profile
argument was added. It remains useful as a comparison point, but it does not describe the
current default, which is `link_density`. `moon-warc`'s cleaner is a linear tag-based
boilerplate stripper, while `trafilatura` uses DOM-density and fallback heuristics.

## Dataset and sampling

- **Source**: [WebMainBench](https://huggingface.co/datasets/opendatalab/WebMainBench)
  (`opendatalab/WebMainBench`, Apache-2.0), 7,809 human-annotated pages with `html` and
  `main_html` fields. The 1.35 GB `webmainbench.jsonl` is not committed to this repository.
- **Sample**: 300 pages selected deterministically (`seed = 20261224`): 150 English +
  150 Chinese, balanced across news / blog / forum / e-commerce / other. Pages larger than
  2 MB or with fewer than 100 letters/CJK characters in `main_html` were excluded before
  sampling. Language was detected from `main_html` script counts (CJK vs Latin); category
  was assigned by URL pattern heuristics (see `scripts/corpus_eval.py`).
- **Ground truth**: plain text extracted from `main_html` with `lxml.html` (block-level
  newlines, `script`/`style`/`noscript`/`template` removed), then normalized with Unicode
  NFKC, lowercasing, and whitespace collapsing.

| Language | news | blog | forum | e-commerce | other | total |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| en | 45 | 35 | 35 | 30 | 5 | 150 |
| zh | 50 | 22 | 27 | 41 | 10 | 150 |
| **total** | **95** | **57** | **62** | **71** | **15** | **300** |

## Method

- **Tokenization**: Latin alphanumeric words (`[a-z0-9]+`) plus overlapping CJK character
  bigrams (single CJK characters when isolated). This gives one multilingual token space
  without a dictionary segmenter.
- **Metrics**: multiset token precision / recall / F1 (ROUGE-1-like) against the ground
  truth, plus token-bigram F1 (ROUGE-2-like). Macro averages are per-page means; an empty
  extraction scores 0.
- **`trafilatura`**: `trafilatura.extract(html, url=url, include_comments=False,
  include_tables=True, output_format="txt")` with default precision/recall settings.
- **`moon-warc`**: `@corpus.extract_html_text(html, max_scan_bytes=8388608,
  cleaning=StructuralLinkDensity)` through the native harness `scripts/corpus_eval`
  (`moon run scripts/corpus_eval --target native`). The harness accepts `basic`/`off`,
  `structural`, and `link_density`. With no profile argument or `CORPUS_EVAL_PROFILE`, it
  uses `link_density`.
- **Timing**: extraction-only wall clock around each extractor call (file I/O excluded for
  `moon-warc`; `trafilatura` receives the in-memory HTML string). Single run on an idle
  machine; `moon-warc` uses millisecond-resolution `@env.now()`.

## Results

### Archived `basic`/`off` baseline

The following values were produced by the 2026-12-24 run with cleaning disabled. They are
kept as a historical baseline. A run using the current default can change both quality and
timing, so these values must not be read as `link_density` results.

| Tool | Precision | Recall | F1 | Bigram F1 | Median F1 | ms/page (mean) | Total ms | Output/gold length | Empty |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| `moon-warc` corpus (`basic`/`off`) | 0.5819 | **0.9926** | 0.6851 | 0.6798 | 0.7528 | **1.87** | **562** | 3.99× | 0 |
| `trafilatura` 2.4.0 | **0.8373** | 0.8486 | **0.8096** | **0.7968** | **0.9440** | 26.16 | 7,848 | 1.74× | 0 |

In this archived run, `moon-warc` is **14.0× faster** (562 ms vs 7,848 ms for 300 pages; median
1 ms vs 15.6 ms per page) and captures almost all ground-truth content tokens
(recall 0.993), but emits roughly 4× the ground-truth token count because its tag-based
cleaner does not remove boilerplate inside generic `<div>`/`<ul>` containers (menus,
sidebars, related links, product navigation). `trafilatura` balances precision and recall
much better (F1 0.810, median F1 0.944).

### By language

| Language | Tool | n | Precision | Recall | F1 | Bigram F1 |
| --- | --- | ---: | ---: | ---: | ---: | ---: |
| en | `moon-warc` | 150 | 0.6028 | 0.9863 | 0.7016 | 0.6940 |
| en | `trafilatura` | 150 | 0.8260 | 0.8177 | 0.7783 | 0.7577 |
| zh | `moon-warc` | 150 | 0.5610 | 0.9989 | 0.6685 | 0.6656 |
| zh | `trafilatura` | 150 | 0.8486 | 0.8795 | 0.8410 | 0.8358 |

### By page category

| Category | Tool | n | Precision | Recall | F1 |
| --- | --- | ---: | ---: | ---: | ---: |
| news | `moon-warc` | 95 | 0.6643 | 0.9971 | 0.7601 |
| news | `trafilatura` | 95 | 0.9159 | 0.9317 | 0.9116 |
| blog | `moon-warc` | 57 | 0.6222 | 0.9964 | 0.7140 |
| blog | `trafilatura` | 57 | 0.8138 | 0.8396 | 0.7744 |
| forum | `moon-warc` | 62 | 0.5270 | 0.9906 | 0.6417 |
| forum | `trafilatura` | 62 | 0.7453 | 0.7343 | 0.6873 |
| e-commerce | `moon-warc` | 71 | 0.4729 | 0.9876 | 0.5902 |
| e-commerce | `trafilatura` | 71 | 0.8099 | 0.8308 | 0.7862 |
| other | `moon-warc` | 15 | 0.6503 | 0.9821 | 0.7282 |
| other | `trafilatura` | 15 | 0.9382 | 0.9127 | 0.9142 |

For this archived `basic` run, the precision gap is largest on e-commerce and forum pages, where navigation, filters,
and related-item lists live in generic containers. On news pages (cleaner article
structure) `moon-warc` reaches F1 0.760 with 0.997 recall.

## Reproduce

```bash
# 1. Dataset (1.35 GB, Apache-2.0)
curl -L -o /tmp/webmainbench.jsonl \
  https://huggingface.co/datasets/opendatalab/WebMainBench/resolve/main/webmainbench.jsonl

# 2. Python dependency
python3 -m venv /tmp/corpus_eval_venv
/tmp/corpus_eval_venv/bin/pip install trafilatura

# 3. Run from the repository root
/tmp/corpus_eval_venv/bin/python scripts/corpus_eval.py \
  --dataset /tmp/webmainbench.jsonl \
  --work-dir /tmp/moon_warc_corpus_eval
```

The script writes `selected.jsonl`, `pages/`, `manifest.tsv`, `moon_out.jsonl`,
`traf_out.jsonl`, `results.json`, and `report.md` under `--work-dir`. Selection is
deterministic (`SEED = 20261224`); timings vary slightly between runs. Set
`CORPUS_EVAL_PROFILE=basic` to reproduce the archived table. Leaving it unset uses the
current `link_density` default.

Each `moon_out.jsonl` record contains `id`, `title`, `text`, `text_length`, `link_count`,
`paragraph_count`, `cleaning`, and `ms`. The harness summary on stderr includes `pages`,
`profile`, `extraction_ms`, and `wall_ms`. An invalid profile exits with status 2 before
the manifest is read. The repository smoke test is
`bash scripts/corpus_eval_profile_test.sh`.

## Limitations

- Ground truth is `main_html` text, not the 545-page manually calibrated markdown subset;
  markdown formatting is intentionally ignored so both extractors are compared on plain text.
- Category labels are URL-pattern heuristics, not WebMainBench metadata (the public JSONL
  stores `Normal`/`Conversational` styles and `en`/`non_en` language buckets).
- Tokenization is a reproducible approximation (Latin words + CJK bigrams), not a
  language-specific tokenizer; macro F1 is sensitive to very short ground-truth pages.
- Single machine, single run, default settings for both tools; no per-domain tuning.
- The cleaning and quality thresholds were tuned on this sample (`in-sample`). They are
  heuristic operating points and do not represent accuracy on another dataset or a
  cross-dataset generalization guarantee.
- `moon-warc`'s `extract_html_text` is a tag-based cleaner (`<script>`, `<style>`, `<nav>`,
  `<footer>`, `<aside>`, `<header>`, `<svg>`, `<template>`, `<noscript>`, `<iframe>`).
  `structural` additionally removes hidden and control subtrees. `link_density` can remove
  link-heavy blocks only when its page-level guards are satisfied. Improving generic-
  container boilerplate removal (for example `role="navigation"`, `<form>`, `<menu>`,
  class/id hints) is the clearest path to closing the precision gap.

## Deterministic quality filters (F02)

`corpus/filters.mbt` adds four deterministic, zero-dependency filters plus a profile
composer, with unit tests and negative cases in `corpus/filters_test.mbt`:

| Filter / API | Rules (thresholds) |
| --- | --- |
| `gopher_repetition_verdict` | Gopher Table A1: duplicate paragraph/line fraction > 0.30, duplicate paragraph/line character fraction > 0.20, top 2/3/4-gram character fraction > 0.20/0.18/0.16, duplicated 5..10-gram character fraction > 0.15..0.10 |
| `gopher_quality_verdict` | 50–100,000 words, mean word length 3–10 (non-CJK), `#` and ellipsis symbol/word ratio <= 0.10, bullet lines <= 0.90, ellipsis-ending lines <= 0.30, alphabetic-word ratio >= 0.80; English stop-word rule opt-in via `min_stop_words` |
| `fineweb_quality_verdict` | FineWeb-inspired subset: terminal-punctuation line ratio >= 0.12, short-line (<= 30 chars) ratio <= 0.67, duplicate-line character ratio <= 0.01, newline/word ratio <= 0.30 |
| `c4_filter_text` | C4 line filter: strip `[12]`/`[edit]`/`[citation needed]`, require terminal punctuation (incl. `。！？`), >= 3 words per line, drop `javascript` and cookie/policy lines, drop document on `lorem ipsum` or `{`, require >= 5 sentences; returns rewritten text |
| `apply_quality_profile` | `QualityFilterProfile`: `Basic` (default, unchanged), `Gopher`, `C4`, `FineWeb` (Gopher repetition + FineWeb quality + Gopher quality), `Strict` (C4 rewrite + FineWeb checks) |

`CorpusConfig` gains `quality_profile : QualityFilterProfile` (default `Basic`), so existing
callers keep their behavior. Non-`Basic` profiles run after HTML extraction and before
language/quality/dedup checks; failures surface as
`DroppedLowQuality("<filter>: <rule>")` and increment `dropped_low_quality`.

## Terminology: "FineWeb-inspired"

`moon-warc` implements heuristics **inspired by** Gopher, C4, and FineWeb (repetition,
line-punctuation, short-line, duplicate-line, and quality heuristics), not the full FineWeb
pipeline or a claim of FineWeb-grade parity. Documentation and UI copy should say
**"FineWeb-inspired"** (or "受 FineWeb 启发") rather than "FineWeb 级" / "FineWeb-grade".
