# English community post draft (ready to publish)

> Release status: v0.9.0 pre-release candidate; mooncakes.io still serves
> v0.8.8, pending merge and release. Verify numbers and links before posting.

## Title

moon-warc: a pure-MoonBit WARC / WARC.GZ / WACZ 1.1.1 toolkit with HTTP 206 remote replay and web-corpus cleaning

## Body

Web archiving tooling is mostly Python, Java, or C++: `warcio`, `py-wacz`,
`cdxj-indexer`, Heritrix. If you are working in MoonBit and want to read a
`.warc.gz`, verify digests, build a CDXJ index, package a replayable `.wacz`,
or clean web captures into an LLM corpus, there has not been much to reach for.

[`moon-warc`](https://github.com/XinOrigin/moon-warc) is a pure-MoonBit,
zero-third-party-dependency toolkit for that layer. It depends only on
`moonbitlang/core` and builds for `wasm`, `wasm-gc`, `js`, and `native`.

### What it covers

- **ISO 28500 WARC 1.0 / 1.1** parsing and writing, plus multi-member
  `.warc.gz` streaming with a 32 KiB sliding-window `InflateStream`
- **MD5 / SHA-1 / SHA-256 / SHA-384 / SHA-512** fail-closed digest verification,
  including `WARC-Block-Digest` and `WARC-Payload-Digest` over decoded HTTP
  entity bodies (chunked and gzip/deflate aware)
- **HTTP/1.x payload parsing**, RFC 3986/5952 URI normalization, SURT, CDXJ,
  and CDX-11 indexing
- **WACZ 1.1.1** packaging/verification (PKWARE STORE, zero-copy `BytesView`)
  and a Sans-IO **HTTP 206 Range** remote replay state machine
- **FineWeb-inspired corpus cleaning**: HTML extraction, quality/language
  filters, SimHash + MinHash LSH near-duplicate removal, RFC 8259 JSONL export
- **CLI**: `inspect` / `validate` / `index` / `pack` / `verify` / `clean` / `replay` with
  `--json`, `--strict`, and `--compat`
- **Browser workbench**: <https://xinorigin.github.io/moon-warc/> — local
  `Uint8Array` parsing, no uploads, and a live WasmGC / Wasm 1.0 / JS arena

### Try a real Common Crawl segment in three commands

The `CC-MAIN-2025-38` robotstxt segment is only 1.9 MB (1,759 records), so it
is a quick way to exercise the real format:

```bash
curl -fsSL -o cc-robotstxt.warc.gz https://data.commoncrawl.org/crawl-data/CC-MAIN-2025-38/segments/1757047532641.17/robotstxt/CC-MAIN-20250905112101-20250905142101-00000.warc.gz
moon run cmd/moon-warc --target native -- inspect cc-robotstxt.warc.gz
moon run cmd/moon-warc --target native -- validate cc-robotstxt.warc.gz --json
```

Verified result: 1,759 records (1 warcinfo, 879 requests, 879 responses),
strict validation `valid: true`, 0 errors, 0 warnings. Packing it as WACZ 1.1.1
and running `verify` reports 879 CDXJ entries and 879 range-verified records.

### It actually replays in ReplayWeb.page

WACZ files produced by `moon-warc pack` were replayed with the official
`<replay-web-page>` component in Chromium, Firefox, and WebKit:

- `docs/sample-timemachine.wacz` (three HTML snapshots + a 48 KiB binary asset)
- `examples/replayweb/sample-cli.wacz` (CLI sample)
- a WACZ packed from the real Common Crawl robotstxt segment (replaying
  `hmw.ag/robots.txt`)

Steps, screenshots, and the Playwright verification script are in
[`docs/REPLAYWEB.md`](https://github.com/XinOrigin/moon-warc/blob/main/docs/REPLAYWEB.md);
the GitHub Pages replay page is
<https://xinorigin.github.io/moon-warc/replayweb.html>.

### Interoperability is tested against reference tools

`scripts/verify_interop.py` runs a reproducible matrix against `warcio 1.8.2`,
`py-wacz 0.6.0`, and `cdxj-indexer 1.5.0`: 24 real/reference fixtures covering
WARC, WARC.GZ, WACZ, and CDXJ, with strict / compat / lenient validation
profiles. Known producer quirks (for example raw-chunked payload digests) are
errors in strict mode and downgraded to warnings under `--compat`; structural
errors are never silently accepted.

### Use it from your own project

```bash
moon new my-warc-app
cd my-warc-app
moon add XinOrigin/moon_warc
```

Then add `import { "XinOrigin/moon_warc" @warc }` to your package. A minimal
consumer example with verified output is in
[`docs/CONSUMER.md`](https://github.com/XinOrigin/moon-warc/blob/main/docs/CONSUMER.md).

### Scope and limitations

- It is not a crawler; it handles what happens after you have an archive
  (parsing, validation, indexing, packaging, replay, corpus cleaning).
- WARC/0.17 (Internet Archive's pre-ISO draft) is supported; ARC is out of scope.
  Lenient parsing reports `PARSE_ERROR` rather than pretending a truncated archive
  is complete.
- Strict and compat are explicit profiles: strict rejects known producer quirks,
  `--compat` only downgrades documented ones.
- The browser demo runs locally and uploads nothing. GitHub Pages currently
  answers Range requests with `200 OK`, so host large WACZ files on a
  Range-capable server for partial replay.
- AI assistance and verification scripts are disclosed in `AI_USAGE.md`; claims
  are tied to reproducible commands and fixtures.

### Links

- GitHub: <https://github.com/XinOrigin/moon-warc>
- mooncakes: <https://mooncakes.io/docs/XinOrigin/moon_warc>
- Browser demo: <https://xinorigin.github.io/moon-warc/>
- Ecosystem & integration guide: <https://github.com/XinOrigin/moon-warc/blob/main/docs/ECOSYSTEM.md>
- Interoperability notes: <https://github.com/XinOrigin/moon-warc/blob/main/docs/INTEROP.md>

If you are building data pipelines, WebAssembly tools, or archive-related
projects in MoonBit, feedback and real-world WARC edge cases are very welcome.
