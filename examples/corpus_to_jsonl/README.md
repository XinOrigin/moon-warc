# `examples/corpus_to_jsonl` — WARC → FineWeb-style LLM corpus JSONL

A minimal, dependency-free MoonBit consumer of `XinOrigin/moon_warc` that runs
the built-in 7-record sample archive through `build_corpus` and prints one
RFC 8259 JSON object per kept document to stdout. Statistics go to stderr so
stdout stays valid JSONL.

```bash
moon run examples/corpus_to_jsonl --target native > corpus.jsonl
moon run examples/corpus_to_jsonl --target js > corpus-js.jsonl
python3 -c 'import json,sys; rows=[json.loads(l) for l in open("corpus.jsonl")]; print(len(rows), [r["language"] for r in rows])'
```

Expected stderr summary:

```text
moon-warc v0.9.0 corpus_to_jsonl: records=7 kept=2 exact_dup=1 near_dup=1 low_quality=1 http_status=1
```

Expected Python check output:

```text
2 ['en', 'zh']
```

`native` and `js` produce byte-identical stdout and stderr. Run the package
tests with:

```bash
moon test examples/corpus_to_jsonl --target native
```

Each JSONL line contains `record_id`, `url`, `surt`, `date`, `title`,
`language`, `text`, `char_count`, `word_count`, `alpha_ratio`,
`duplicate_line_ratio`, `unique_token_ratio`, `quality_score`,
`content_sha256`, `simhash`, `warc_offset`, and `warc_length`.

For real `.warc` / `.warc.gz` files use the CLI:

```bash
moon run cmd/moon-warc --target native -- clean docs/sample-cli.warc.gz -o corpus.jsonl --json
```

See also [`examples/crawler_to_rag`](../crawler_to_rag/) for the full
capture → `.warc.gz` → WACZ → HTTP 206 → corpus pipeline.
