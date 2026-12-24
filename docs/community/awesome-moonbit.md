# awesome-moonbit entry draft

Target repository: <https://github.com/moonbitlang/awesome-moonbit>

## Entry

Section: **Libraries and Frameworks → Text, Data, and Parsing** (append after
`Careylq/spell.mbt`).

```markdown
- [XinOrigin/moon-warc](https://github.com/XinOrigin/moon-warc): Pure-MoonBit ISO 28500 WARC 1.0/1.1, multi-member .warc.gz, WACZ 1.1.1, CDXJ/SURT, HTTP 206 remote replay, and FineWeb-inspired web-corpus cleaning toolkit.
```

## Suggested PR

**Title:** `Add XinOrigin/moon-warc to Text, Data, and Parsing`

**Branch:** `add-moon-warc`

**Body:**

```markdown
## What

Adds `XinOrigin/moon-warc` to **Libraries and Frameworks → Text, Data, and Parsing**.

`moon-warc` is a pure-MoonBit, zero-third-party-dependency toolkit for web
archives and LLM corpora:

- ISO 28500 WARC 1.0/1.1 parsing/writing and multi-member `.warc.gz` streaming
- MD5/SHA-1/SHA-256/SHA-384/SHA-512 digest verification
- HTTP/1.x payload parsing (chunked, Content-Length, gzip/deflate)
- RFC 3986/5952 URI normalization, SURT, CDXJ, and CDX-11 indexing
- WACZ 1.1.1 packaging/verification (PKWARE STORE) and Sans-IO HTTP 206 remote replay
- FineWeb-inspired HTML cleaning, quality/language filtering, SimHash/MinHash dedup
- CLI (`inspect`/`validate`/`index`/`pack`/`verify`/`clean`/`replay`, batch mode, `--compat`) and browser demo

It builds on `wasm`, `wasm-gc`, `js`, and `native`, and is published on
mooncakes.io as `XinOrigin/moon_warc@0.8.7`.

## Why it fits

- Pure MoonBit with no external dependencies; only `moonbitlang/core`.
- Real-world interoperability is verified against `warcio`, `py-wacz`, and
  `cdxj-indexer` fixtures, and generated WACZ files replay in ReplayWeb.page.
- Useful for web-archiving, Common Crawl, and LLM-corpus workflows in MoonBit.

## Links

- Repository: https://github.com/XinOrigin/moon-warc
- Package: https://mooncakes.io/docs/XinOrigin/moon_warc
- Browser demo: https://xinorigin.github.io/moon-warc/
- ReplayWeb.page replay: https://xinorigin.github.io/moon-warc/replayweb.html
- Ecosystem guides: https://github.com/XinOrigin/moon-warc/blob/main/docs/ECOSYSTEM.md

## Checklist

- [x] Entry follows the existing `- [name](url): description` format.
- [x] Added under the most relevant category (Text, Data, and Parsing).
- [x] Project is public, maintained, and has documentation/tests.
- [x] No unrelated changes.
```
