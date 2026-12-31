# Limitations — what moon-warc does not do

This document lists explicit non-goals and known boundaries. If a use case is not listed as supported, assume it is out of scope until verified.

## Formats and protocols

- **WARC versions**: ISO 28500 WARC 1.0 and 1.1, plus WARC/0.17 (the 2008 pre-ISO draft used by Internet Archive's `ExampleArcAndWarcFiles`; parsed/serialized and validated strict/compat, with CDXJ emitted). ARC files are rejected. The IA WARC/0.17 fixture is kept in `fixtures/interop/`.
- **Compression**: gzip/DEFLATE (RFC 1951/1952) only. No Zstd, LZ4, Brotli, or other codecs. ZIP support is PKWARE STORE for WACZ packaging plus DEFLATE extraction for reading; `package_wacz` writes STORE entries only.
- **HTTP**: HTTP/1.x payload parsing (request/response, `Content-Length`, `Transfer-Encoding: chunked`) only. No HTTP/2, HTTP/3, TLS, or browser rendering/DOM/JS execution. No URL rewriting for replay.
- **WACZ**: WACZ 1.1.1 packaging and verification of data integrity (`datapackage.json`, `datapackage-digest.json`, `pages/pages.jsonl`, CDXJ, WARC byte ranges). SHA-256 and MD5 manifest hashes are accepted (`md5:` alongside `sha256:`; note `wacz validate` itself rejects MD5 WACZs due to a py-wacz bug). **No publisher signature verification** (`wacz validate --verify-auth` / `authsign` is not exercised); no encryption. `pages/pages.jsonl` is required (stricter than some `py-wacz` outputs, including archive.org samples that omit it).
- **Remote 206 replay**: Sans-IO byte-range planning and replay for single-member, non-segmented records in `PKWARE STORE` `.wacz` archives. No cross-range §9 segment reassembly, and no partial-range decompression of `DEFLATE`-compressed `archive/*.warc.gz` ZIP entries. The caller must perform the HTTP requests; the library does not open sockets.
- **CDXJ / CDX-11**: `metadata` records are skipped in CDXJ output; `dns:` URIs are indexed with a `dns:` SURT (matching `cdxj-indexer`). CDX-11 strips the digest algorithm prefix (`sha1:` / `sha256:`) to match `cdxj-indexer -11`; CDXJ keeps the prefixed digest. Plain-WARC `length` includes the trailing `\r\n\r\n` (+4 bytes vs `cdxj-indexer`); SURT trailing-slash / `www.` normalization and digest encoding differ from `cdxj-indexer` in documented cases (see `docs/INTEROP.md`). Raw non-ASCII URI code points are percent-encoded as UTF-8 in SURT/CDXJ keys.

## Corpus (`corpus/`)

- **FineWeb-inspired, not FineWeb**: the pipeline implements HTML boilerplate stripping, entity decoding, bounded gzip/deflate prefix decoding, Unicode script language detection, windowed MATTR quality scoring, exact SHA-256 dedup, and SimHash/MinHash LSH near-duplicate removal. "FineWeb-inspired" means heuristics inspired by Gopher/C4/FineWeb; it is **not** a FineWeb pipeline reproduction or a quality-equivalence claim: no model-based classifiers, no exact FineWeb filter thresholds, no Spark/Ray/distributed processing, no tokenizer or training loop.
- **Charsets**: UTF-8 (with BOM stripping) plus explicit `ISO-8859-1` / `Windows-1252` `Content-Type` charsets. No GBK, Big5, Shift_JIS, EUC-KR, or arbitrary legacy transcoding.
- **Content-Encoding**: bounded streaming `gzip`/`x-gzip` and `deflate` (RFC 1950 zlib + raw RFC 1951 fallback). `br` (Brotli) and `zstd` are not decoded; `CorpusPipeline::unsupported_encoding_counts()` counts and drops them. Unknown or stacked encodings fail closed in `export_jsonl`.
- **Deduplication**: SimHash (4-band LSH) and MinHash LSH are heuristic near-duplicate detectors, not semantic deduplication. Thresholds and band selection affect recall/precision.
- **Extraction quality**: on 300 WebMainBench pages, `moon-warc` extraction is 14× faster than `trafilatura 2.4.0` (1.87 vs 26.16 ms/page) with recall 0.993 but lower precision (0.582 vs 0.837) and F1 0.685 vs 0.810; it is not a quality-parity claim. See `docs/CORPUS_EVAL.md`.

## Scope and architecture

- **Sans-IO**: the library does not perform network I/O or filesystem persistence. `cmd/moon-warc` is the only package that reads/writes files and performs HTTP 206 Range requests for `replay`; it streams WARC input in 64 KiB chunks.
- **No distributed / cluster / streaming framework**: single-process library; no built-in parallelism, job queue, or petabyte-scale orchestration.
- **No crawler**: no scheduler, robots.txt handling, or capture engine; the library is Sans-IO and `record_http_exchange` records bytes supplied by the caller. The CLI `replay` subcommand performs HTTP 206 Range requests via `moonbitlang/core/async/http`.
- **CLI targets**: `cmd/moon-warc` builds for `native`, `js`, and `wasm`; `wasm-gc` is excluded from the CLI package so it does not affect the four-target library test matrix.
- **No HTML/CSS/JS URL rewriting**: replay returns archived bytes; rendering is left to the caller (the demo uses a sandboxed iframe).

## CI and toolchain boundary

- **Reproducible required gate**: `.github/workflows/ci.yml` pins and verifies `moonc v1.0.0-rc3+59b6157b9` on Ubuntu, macOS, and Windows before strict check and test. This rc3 pin is the supported judging baseline. The Ubuntu-only gates include repository checks, CLI/oracle checks, and native/js runs of `crawler_to_rag` and `corpus_to_jsonl`, both of which use committed sample bytes. The static `examples/replayweb` fixture is not an executed MoonBit example gate.
- **Stable and nightly compatibility**: `.github/workflows/nightly.yml` has a development-channel `nightly-latest` job and a non-blocking `nightly-stable` job. Each runs strict check and test, while the stable result is only a compatibility signal. It does not establish support for an unpinned release or replace the rc3 gate.
- **Older toolchains**: local `moonc v0.10.22+124d61d05` cannot check the current source because it reports five `#trust_unsafe` unknown-attribute diagnostics in `codec/reader.mbt`. This workspace result does not change source compatibility claims. No support guarantee is made for `v0.10.22`, `rc1`, or `rc2`.
- **Network-dependent confirmation**: this change was not dispatched to GitHub Actions. The rc3 and stable installer endpoints, hosted macOS and Windows runners, PyPI package installation in `interop`, npm installation in `mcp`, online demo assets, and live remote replay still require an online run. Offline example success does not cover those services.

## Verification and claims

- **Tests, fuzzing, and executable verification models are best-effort**, not a formal third-party security audit or certification. Adversarial audits, fuzz suites, and the `verification/` models are documented in `CHANGELOG.md` and `AI_USAGE.md`; the models are Python re-implementations, not machine proofs of the MoonBit implementation.
- **Performance numbers are machine- and toolchain-specific**. rc3 host (AMD EPYC 9K65 8 vCPU / 16 GiB, `moonc v1.0.0-rc3`): 92.37 MiB four-target throughput native 61.09 / wasm-gc 56.66 / js 16.41 / wasm 27.48 MiB/s (CPython raw 180.18). Historical v0.5.0 CNB baseline: 76.26 / 68.42 / 43.76 / 31.74 (CPython 184.19, which is C `zlib`+`hashlib`, not `warcio`). On real WARC (CC-MAIN-2025-38 31.57 MB prefix), `moon-warc` is slower than C-backed `warcio` / `FastWARC`; the selling point is pure MoonBit, zero FFI, four-target portability. See `docs/BENCHMARKS.md`.
- **Remote 206 savings** (`88.3%–88.6%`) are fresh-session archive bytes fetched on the synthetic 56,113 B `sample-timemachine.wacz` fixture, excluding HTTP headers, TLS, and page static assets. Same-session cumulative replay shows 86.42% / 84.61%; a binary-heavy target saves ~2.1%. The CLI `replay --tail-bytes 2048` on the live sample fetches 6,425 of 56,113 B (88.5%) in 7 Range requests / 3 RTTs.
- **Browser artifacts** in `docs/` were built at v0.8.8 with `moonc v1.0.0-rc3+59b6157b9`; source builds since PR #23 require `moonc v1.0.0-rc3+`. The WasmGC 0-import check requires Node 22+.
- **MCP scope**: `docs/mcp/` holds the frozen v0.9–v1.0 contracts; `mcp/` implements the 12 tools over stdio and Streamable HTTP with SQLite metadata, durable jobs/artifacts, bearer auth, and 3-agent isolation (202/202 tests, 30/30 stdio acceptance; HTTP 30/30 evidence committed in `mcp/acceptance/http/`). G2 passed with 3 independent hosts (minimum 2). G8–G12 and G15 also passed ([gate summary](../mcp/acceptance/summary.md#gate-summary)). `mcp/` is excluded from the MoonBit package archive and is not part of the 4-target MoonBit test matrix. `moon.mod`, `mcp/package.json`, the core `library_version()`, and sample archive headers are `0.9.0` (CLI `--version` reports `moon-warc 0.9.0`; D-040 fixed).
- **AI-assisted development**: most code and documentation were drafted with AI coding agents; the author reviews and owns the result. See `AI_USAGE.md` for tools, models, and verification.
- **Community adoption**: at the time of writing the repository has 0 stars / 0 forks and no external contributors; ecosystem growth is a work in progress, not a claim.
- **No formal compatibility guarantee** with older MoonBit toolchains (`v0.10.22`, `v1.0.0-rc1`, `rc2`) after the rc3 opaque-struct migration.
- **Slimming scope**: the 40,649-line count covers `.mbt` + `scripts/*` excluding the new `bug_property` tests; it is not a claim that all repository text (docs, verification models, MCP TypeScript, fixtures) shrank by 50.3%.
