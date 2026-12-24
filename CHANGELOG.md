# Changelog

All notable changes to `XinOrigin/moon_warc` are documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

> **Versioning note (20 tags vs 21 versions)**: this changelog records **21 released versions** (`0.1.0`–`0.8.7`). Git tags exist for **20** of them (`v0.2.0`–`v0.8.7`); `v0.1.0` was the initial prototype before tagging/releases (before `v0.8.7` the repository had 19 tags vs 20 versions). GitHub Releases cover 18 tags (`v0.2.0`, `v0.2.1`, `v0.4.0`–`v0.8.7`).

## [0.8.7] - 2026-12-24

### December Re-Review Readiness: Real CLI, Real-World Interop, Fuzz Hardening, Benchmarks, Docs Convergence

- **Real-file CLI (`cmd/moon-warc`, PR #26)**: Added `inspect`, `validate`, `index`, `pack`, `verify`, and `clean` subcommands with `--json`, `--help`, `--version`, exit codes `0` (valid/success), `1` (validation/verification/data error), and `2` (usage/I/O error). `validate` defaults to `--strict`; `--compat` downgrades only documented producer quirks to explicit warnings. WARC streams are fed in 64 KiB chunks through `WarcReader` / `WarcGzReader`; `pack` writes `PKWARE STORE` WACZ 1.1.1; `clean` exports corpus JSONL. Smoke matrix: `scripts/verify_cli.sh` on `native` and `js`; fixtures `docs/sample-cli.warc`, `docs/sample-cli.warc.gz`, `docs/sample-timemachine.wacz`.
- **CLI remote 206 replay, directory batch mode, library-level `--compat` (PR #32)**: Added `replay <wacz-url> [--url] [--timestamp|--date] [--tail-bytes] [-o] [--json]` using `WaczRemoteSession` + `moonbitlang/core/async/http`; live sample `sample-timemachine.wacz --tail-bytes 2048` replays `https://moonbit-archive.org/index.html` @ `20261204080000` with 7 HTTP 206 Range requests, 3 RTTs, 6,424 of 56,115 B fetched (88.6% saved), native and js identical. Requests send `Accept-Encoding: identity` so CDNs do not gzip Range responses and break `Content-Range` offsets. `inspect`/`validate`/`clean` accept multiple files or directories (recursive `.warc`/`.warc.gz`/`.wacz`, hidden entries skipped, sorted); batch JSON adds `files[]` + `summary` (`inspect`: files/ok/failed/records/total_bytes; `validate`: files/valid/invalid/failed/error_count/warning_count; `clean`: output/files/file_count/records/kept_documents/dropped/jsonl_bytes with cross-file dedup); batch exit codes: any I/O error → 2, else any invalid/failed → 1, all pass → 0, empty directory → 2. `validate --compat` now delegates to `validate_archive_with_options(records, ValidationOptions::compat())` instead of reimplementing downgrade logic; truncation (`UnexpectedEof` / `InvalidTrailingSeparator` / `GzipError(UnexpectedEof)`) stays `TRUNCATED_ARCHIVE` warning, structural corruption stays an error. JS exits via `process.exitCode` so large piped JSON is not truncated.
- **Real-world interop fixtures & verifier (PR #27)**: Added `fixtures/interop/` (24 license-clean fixtures: 12 warcio, 4 py-wacz, 2 ReplayWeb.page, 1 Common Crawl excerpt, 1 Internet Archive excerpt, 4 cdxj-indexer outputs), `fixtures/interop/MANIFEST.json` / `MANIFEST.md`, `scripts/verify_interop.py` (pinned `warcio==1.8.2`, `wacz==0.6.0`, `cdxj-indexer==1.5.0`; 24 fixtures + 3 reverse checks), `docs/INTEROP.md`, and a CI `interop` job. Known differences (raw-chunked payload digest, CDXJ fields/SURT/length, gzip member layout, WACZ `pages/pages.jsonl`) are documented rather than hidden.
- **Strict/compat dual-track & lenient parsing (PR #28)**: Added `ValidationMode::{Strict,Compat}`, `ValidationOptions`, `validate_archive_with_options`, `validate_archive_compat`, `parse_archive_lenient`, and `parse_archive_gz_lenient` (`LenientParseResult { records, diagnostics, complete }`). Strict remains the default and relaxes nothing; compat downgrades only documented producer quirks. Truncated archives return `TRUNCATED_ARCHIVE` (or `PARSE_ERROR`) with `complete = false` and are never silently treated as complete. Duplicate `WARC-Record-ID` diagnostics are summarized once per duplicated ID.
- **Toolchain compatibility (PR #23)**: Adapted 16 opaque public structs to `moonc v1.0.0-rc3` (E0102) and regenerated all 14 `pkg.generated.mbti` files; minimum supported toolchain is now `moonc v1.0.0-rc3` (`moon 0.1.20261218`). Older `v0.10.22` / `v1.0.0-rc1` / `rc2` are not verified.
- **December robustness & fuzz (PR #24)**: Fixed WACZ gzip-magic detection (`.warc` entry containing gzip data), remote 206 CDXJ compatibility (17-digit millisecond timestamps, SURT/URL fallbacks, `uris_equivalent`), Windows drive-letter path traversal rejection, and MinHash LSH `r >= 2` band clamping; added 5 fuzz/property test files (22 tests).
- **Real-world WARC validation fixes (PR #25)**: Eliminated false positives for HTTP `request`, `text/dns`, `WARC-Truncated`, and continuation records; verified revisit digests without `WARC-Refers-To`; added RFC 3986 URI equivalence for revisit/segment checks; fixed CDXJ digest fallback and non-hierarchical SURT; validated 55 Common Crawl files (including 31.5 MB `full_00156.warc.gz`, 11,668 records, 161 revisits) with 0 errors / 0 warnings.
- **Deterministic fuzz/property suites B01–B20 (PRs #33, #34, #35)**:
  - **Core codec B01–B06 (PR #33, 41 tests)**: `header/header_fuzz_test.mbt`, `codec/codec_fuzz_property_test.mbt`, `gzip/gzip_property_test.mbt`, `zip/zip_property_test.mbt`, `pipeline/wacz_fuzz_test.mbt`. Fixes: reject NUL in header lines and sanitize stored field names in `get`/`get_all`; `scan_all_gz` stages records per gzip member; `WarcReader::finish` / `WarcGzReader::finish` validate trailing payload/separator and map `LimitExceeded`; gzip budget early rejection, single-symbol code-length tree rejection, trailing-byte API only after `StreamEnd`; ZIP EOCD candidate validation, DEL/C1 path rejection, range-plan data-offset checks; WACZ CDXJ offset/length normalization, strict JSON duplicate-key rejection, CDXJ url/status/timestamp validation, range-slice WARC validation, HTML title extraction hardening, invalid-date page skip, DEL/C1 sanitizer, index byte accounting.
  - **Protocol & index B07–B12, B17–B19 (PR #35, 34 tests)**: `surt/surt_fuzz_test.mbt`, `cdxj/cdxj_fuzz_test.mbt`, `http_payload/http_payload_fuzz_test.mbt`, `digest/digest_property_test.mbt`, `validate/validate_fuzz_test.mbt`, `pipeline/segment_fuzz_test.mbt`, `pipeline/export_fuzz_test.mbt`, `pipeline/wacz_remote_property_test.mbt`. Fixes: non-hierarchical SURT percent-encoding; CDXJ SURT control-character and timestamp validation; strict HTTP version/method/control-character validation; `segment_record` no longer fabricates `sha256(empty)` for standalone empty-chunked 200 responses; `reassemble_segments` pre-pass for segmented HEAD/CONNECT requests; CDX-11 C0/DEL escaping.
  - **Corpus & CLI B13–B16, B20 (PR #34)**: `corpus/{html,encoding,language,dedup}_fuzz_test.mbt` + white-box tests and `cmd/moon-warc/cli_fuzz_wbtest.mbt`; `scripts/verify_cli.sh` extended with native+JS regression checks. Fixes: HTML cleaner Unicode whitespace/control handling, Windows-1252 undefined/control omission, unclosed `<?` PI recovery, incomplete tag at EOF, raw-text tags in foreign SVG/MathML; fullwidth Latin detection/case folding, Arabic letter/digit consistency, Indic/Thai/fullwidth digit exclusion, Latin Extended-B/Greek final sigma/ẞ/ſ folding; CLI compat only downgrades genuine truncation errors, uses library compat classification, reports actual parse error offset; `index --format` validated before I/O, `derive_warc_filename` fixes, `find_main_page` URL/date pairing, `validate --json` emits JSON for parse errors, JS `process.exitCode`.
- **Internet Archive / WARC/0.17 / WACZ MD5 / CDX-11 / remote replay interop (PR #38)**:
  - **WARC/0.17 support**: `header/` parses/serializes the 2008 pre-ISO draft used by Internet Archive's canonical blackbook sample (822 records in the full 2.4 MiB file; strict/compat valid; CDXJ emitted). `docs/INTEROP.md` and fixtures updated.
  - **WACZ MD5 manifests**: `verify_wacz` and `WaczRemoteSession` accept `md5:` alongside `sha256:` for `datapackage-digest.json` and resources, with algorithm-specific mismatch messages. (`wacz validate` itself rejects MD5 WACZs due to a py-wacz bug; moon-warc accepts them.)
  - **CDX-11 digest format**: `export_cdx11` strips the `sha1:`/`sha256:` algorithm prefix to match `cdxj-indexer -11` / CDX-11 convention; CDXJ keeps the prefixed digest.
  - **Remote 206 replay**: accept plain-WARC CDXJ lengths that exclude the trailing `

`; accept raw-chunked payload digest quirk; accept stale HTTP `Content-Length` captures (ArchiveWeb.page/warcio.js) where the WARC payload digest matches the full HTTP body after headers and replay the full body.
  - **ArchiveWeb.page compat validation**: compat downgrades stale `Content-Length` raw-body digest (`PAYLOAD_DIGEST_MATCHES_RAW_BODY`), request lines without HTTP version (`HTTP_REQUEST_LINE_WITHOUT_VERSION`), identical repeated `warcinfo` duplicate IDs, and wget `<1.14.1` metadata duplicate IDs to warnings; strict still rejects them. Diagnostic codes: **40**.
- **Common Crawl WET conversion / CDX-11 / SURT non-ASCII (PR #39)**: `conversion` records legitimately reference the source `response` in the companion WARC file, so standalone CC WET validation no longer emits `UNRESOLVED_REFERS_TO` (eliminated 24,115 false warnings on `CC-MAIN-2025-30` WET; `<...>` syntax still enforced; revisit/other types still warn). `export_cdx11` digest prefix strip (shared with #38). Raw non-ASCII URI code points are percent-encoded as UTF-8 (uppercase hex) in `normalize_uri`, `canonical_uri`, and `to_surt`, so raw and percent-encoded forms are RFC 3986-equivalent and SURT/CDXJ keys stay ASCII-safe. Sweep: 38 real CC samples across 8 crawls (86,901 records, incl. full 31.6 MB `CC-MAIN-2025-38` segment and 73.2 MB WET segment) → 76 strict/compat runs, 0 errors / 0 warnings; `warcio check` 38/38 exit 0; CDXJ offsets/lengths/digests/status/mime match `cdxj-indexer` (SURT differences documented).
- **Corpus quality filters & extraction evaluation (PR #30)**: Added `corpus/filters.mbt` (`gopher_repetition_verdict`, `gopher_quality_verdict`, `fineweb_quality_verdict`, `c4_filter_text`, `QualityFilterProfile::{Basic,Gopher,C4,FineWeb,Strict}`, `apply_quality_profile`; `CorpusConfig.quality_profile` defaults to `Basic`). Added `docs/CORPUS_EVAL.md`, `scripts/corpus_eval.py`, and `scripts/corpus_eval/`: on 300 WebMainBench pages, `moon-warc` extraction is 14× faster than `trafilatura 2.4.0` (1.87 vs 26.16 ms/page) with recall 0.993, precision 0.582, F1 0.685 vs 0.810 — an honest baseline, not a parity claim.
- **Ecosystem & integration (PR #31)**: ReplayWeb.page 2.6.0 replay verified on Chromium 161 / Firefox 162 / WebKit 27.2 for `sample-cli.wacz`, `sample-timemachine.wacz`, and a real `CC-MAIN-2025-38` robotstxt WACZ (2,129,529 B, 1,759 records, 879 range-verified); added `docs/REPLAYWEB.md`, `docs/COMMON_CRAWL.md`, `docs/CONSUMER.md`, `docs/ECOSYSTEM.md`, `examples/corpus_to_jsonl/`, `examples/replayweb/`, `scripts/demo_ecosystem.sh`, `scripts/demo_replayweb.sh`, `scripts/verify_pages.py`, `scripts/verify_replayweb.py`, `CONTRIBUTING.md`, `CODE_OF_CONDUCT.md`, `SECURITY.md`, issue/PR templates, community post drafts, and a `docs/index.html` Start-here panel with real sample buttons (0 `innerHTML`).
- **Benchmarks refresh (PRs #36, #37)**: `docs/BENCHMARKS.md` rewritten with rc3 host numbers (AMD EPYC 9K65 8 vCPU / 16 GiB, Linux x86_64, `moonc v1.0.0-rc3+59b6157b9`, 2026-12-24): 92.37 MiB four-target throughput native 61.09 / wasm-gc 56.66 / js 16.41 / wasm 27.48 MiB/s (steady 62.16/58.52/17.12/27.98; CPython raw 180.18), 10/10 microbenchmarks, real-WARC comparison against `warcio 1.8.2` and `FastWARC 2.1.0` (moon-warc is slower on real WARC; the selling point is pure MoonBit zero-FFI four-target portability), memory peaks, compression ratios, and stage profile; added `scripts/bench_external.py`. PR #37 synced the rc3 numbers into the surrounding docs.
- **Documentation & narrative convergence (PR #29)**:
  - `README.md` rewritten to ≤10 KB (positioning, why MoonBit, 30-second real-file Quickstart, evidence table, limitations, ecosystem) and kept byte-identical to `README.mbt.md`; all relative links in `README.mbt.md` converted to canonical GitHub URLs to eliminate mooncakes.io 404s; 3 executable doc-tests retained.
  - `docs/Q2_JUDGING_DOSSIER.md` reduced to ≤12 KB with a claim → evidence → command table (no "9/9 100%" claim; gaps stated honestly).
  - Added `docs/EVIDENCE.md` (claim → command / CI / fixture / machine / toolchain), `docs/LIMITATIONS.md` (explicit non-goals), `docs/QUICKSTART.md`, `docs/FEISHU_COPY.md` (200/500-character copy), and `README.en.md`.
  - Updated `PROJECT_PROPOSAL.md`, `docs/FAQ.md`, `docs/ARCHITECTURE.md`, `AI_USAGE.md` (v0.8.6/rc3, tool/model disclosure, honest gaps), and `docs/REMEDIATION_v0.8.2.md` for the v0.8.7 state.
  - Wording and numbers: "FineWeb 级 / FineWeb-grade" → "FineWeb-inspired"; "production-grade" removed; diagnostic codes corrected to **40**; test counts updated to the final v0.8.7 matrix (**549/549/549/521** on main `987ffbd`; wasm/js/native, wasm-gc); gzip sizes and browser artifact sizes refreshed after the rc3 rebuild; remote 206 savings labeled fresh-session (`88.3%–88.6%`, same-session cumulative `86.42%`/`84.62%`, binary-heavy ~`2.1%`); stale CI/Pages run references replaced with runs on the final main head `987ffbd` (CI `51576943658`, Pages `51576941241`).
- **Release engineering (v0.8.7)**: Version bumped to `0.8.7` in `moon.mod`, `library_version()`, sample archives (`moon-warc/0.8.7`), `docs/index.html`, `scripts/verify_oracle.py`, and docs; browser artifacts (`docs/moon_warc_web.js`, `docs/moon_warc_arena_{gc,wasm}.wasm`, `docs/sample-timemachine.wacz`) rebuilt with `moonc v1.0.0-rc3+59b6157b9` (WasmGC 349,333 B / Wasm 368,837 B / JS 2,401,246 B; sample WACZ 56,115 B); `docs/BENCHMARKS.md` and `docs/EVIDENCE.md` P2 nits fixed (MiB/s denominator, bench case title, microbench input labels, MB/MiB units); `docs/INTEROP.md` §6 `dns:` note corrected (dns: URIs are indexed); `docs/CORPUS_EVAL.md` linked from README; `docs/FEISHU_COPY.md` updated to v0.8.7.

## [0.8.6] - 2026-12-10

### Release Packaging, Notice Provenance, & Audit Hardening
- **Apache-2.0 §4(d) & Registry Synchronization**: Prepared `v0.8.6` across `moon.mod`, `moon_warc.mbt`, `docs/index.html`, `docs/`, GitHub `main`/Release tags, and `mooncakes.io` so every published distribution includes `LICENSE` and verbatim 157-line `moonbitlang/core` `NOTICE` (`SHA-256 a20a618afc132a32e340f567fc2fb4296cfbefda7284422b6085afcd394e478d`, compiled with `moonc v0.10.22+124d61d05`).
- **`mooncakes.io` Documentation Links & Claims Clarity**: Converted `.moonignore`-excluded relative links inside `README.mbt.md` (and `README.md`, kept byte-identical) to canonical GitHub `blob/main` URLs (eliminating 404s on `mooncakes.io`); clarified `xiaojing012/moon-warc@0.1.0` capabilities vs limitations, HTTP 206 synthetic `56,112 B` HTML response-body scope (`88.3%–88.6%` vs ~`2.1%` on a binary-heavy target), `32 KiB` Inflate sliding-window memory vs full-archive RAM, synthetic >4 GiB ZIP64 offset planning, raw (`6.845×`) vs `gzip -9` transfer ratio (`2.12×` macOS `zlib` / `2.101×` GNU `gzip 1.13`), November `v0.5.2` baseline vs December `v0.6.0–v0.8.6` incremental architecture, and exact `v0.8.6` artifact SHA-256 hashes.
- **Script, Builder & CI Gate Hardening (`scripts/`, `.github/workflows/ci.yml`, `docs/ci.yml.example`)**:
  - `scripts/build_web_demo.py`: Preflight-checks `node` & `moon`, fails closed if the verbatim upstream `NOTICE` block is missing, builds and validates inside `_build/_web_demo_stage` before atomically replacing `docs/` bundles.
  - `scripts/verify_all.sh`, `.github/workflows/ci.yml`, `docs/ci.yml.example`: Replaced hardcoded `pkg-list.txt` with `mktemp`, eliminated silent skips on missing CLI/example/oracle/fixture files, enforced verbatim `NOTICE` / `LICENSE` parity and Node `WebAssembly.Module.imports(mod).length === 0` checks across both `docs/*.wasm` binaries, and checked untracked `.mbti` files in CI.

## [0.8.5] - 2026-12-07

### Security, Spec & Arena Hardening (Multi-Agent Audit & Verification Sync)

- **Gzip & Streaming Codec Hardening (`gzip/`, `codec/`)**:
  - Fixed RFC 1951 length `258` encoding in `deflate_raw` (`build_len_packed_lut` now emits symbol `285` with `0` extra bits instead of `284` + `5` extra bits), extracted `acquire_deflate_scratch` / `release_deflate_scratch`, and lowered `deflate_scratch_shrink_threshold` to `65536` (`64 KiB`).
  - Enforced `max_compressed_bytes` inside `gzip::parse_member_at` / `gzip::scan_members_while` and wired `codec::scan_all_gz` to pass `max_compressed_bytes`, ensuring oversized/unterminated `FNAME`/`FEXTRA`/`FCOMMENT` members fail fast with `LimitExceeded`.
- **WARC & HTTP Header/Framing Smuggling Defenses (`header/`, `http_payload/`)**:
  - `WarcVersion::parse` and `WarcHeader::parse` now reject leading/trailing whitespace on the version line, reject bare LF or bare CR inside WARC headers, and enforce strict RFC 7230 token characters (`is_valid_header_name`) on field names; `WarcHeader::sanitize_header_name` enforces identical `is_warc_token_char` parity across `serialize`, `with_field`, and `without_field`.
  - `http_payload` rejects bare CR in HTTP start lines and headers, enforces RFC 7230 `is_valid_http_field_name`, validates RFC 9112 §6.3 `Transfer-Encoding` (`parse_transfer_encoding` rejects duplicate `chunked` tokens, empty tokens, and non-chunked `Transfer-Encoding` on HTTP requests while ignoring `Content-Length` on non-chunked `Transfer-Encoding` responses), and rejects control chars / whitespace padding in RFC 9112 §7.1 chunk-size lines and extensions.
- **RFC 3986 / RFC 5952 URI & IPv6 Canonicalization (`surt/`)**:
  - `parse_uri` accepts empty ports (`http://example.com:/`) as `None` per RFC 3986 §3.2.3, strictly validates bracketed IPv6 literals while rejecting unbracketed multi-colon hosts, and applies RFC 5952 lowercase + longest/leftmost `::` zero-compression (`canonicalize_ipv6_literal`).
  - `to_surt` now normalizes percent-encoding on host, path (including `%2e` dot-segment resolution), and query parameters.
- **ISO 28500 Validation, §9 Segmentation, Revisit Chains & Export Hardening (`validate/`, `pipeline/segment.mbt`, `pipeline/export.mbt`)**:
  - `validate_archive` now audits orphan continuation chains (missing segment 1 origin) for `INCOMPLETE_SEGMENTED_RECORD`, `OUT_OF_ORDER_SEGMENT`, `INVALID_SEGMENT_TOTAL_LENGTH`, `INVALID_SEGMENT_TRUNCATION`, `SEGMENT_TARGET_URI_MISMATCH`, and `SEGMENT_TOTAL_LENGTH_MISMATCH`, rejects self-referential, circular, or non-payload-targeting `revisit` chains (`INVALID_REFERS_TO`, `PAYLOAD_DIGEST_MISMATCH`), verifies revisit `WARC-Payload-Digest` directly against payload-bearing targets even when the target omits optional `WARC-Payload-Digest`, and restricts empty chunked `WARC-Payload-Digest` tolerance strictly to bodiless statuses (`1xx`/`204`/`304`) or concurrent `HEAD`/`CONNECT 2xx` requests.
  - `resolve_revisits` (`validate/revisit.mbt`) walks multi-hop `revisit` chains with cycle detection, enforces digest compatibility (including against payload-bearing target payloads omitting optional `WARC-Payload-Digest`), and treats invalid explicit `WARC-Refers-To` targets as `Unresolved` instead of silently falling back.
  - `reassemble_segments` rejects duplicate `WARC-Record-ID`s across normal/origin/continuation records, fails closed on unknown digest algorithms (`sha999:`) on truncated/revisit segments, and drops the standalone empty chunked `200 OK` bypass; `export_jsonl` honors `Content-Length` framing via `extract_entity_body`, fails closed on unsupported or stacked `Content-Encoding` (`br`, `zstd`, `deflate`, `gzip, gzip`), and boundedly streaming-prefix decodes single-layer `gzip`/`x-gzip` and uncompressed UTF-8 (`min(16 MiB, max_body_chars * 4 + 4)` with valid UTF-8 boundary alignment).
- **Fail-Closed WACZ Verification, Remote HTTP 206 & ZIP64 LFH Hardening (`zip/range_plan.mbt`, `pipeline/wacz.mbt`, `pipeline/wacz_remote.mbt`)**:
  - `verify_wacz` enforces a cumulative 128 MiB (`134,217,728 B`) uncompressed limit across all `indexes/*` files, caps per-entry extraction, rejects multi-member or trailing-byte gzip slices in CDXJ Range checks via `try_decompress_member`, and deduplicates repeated slice checks.
  - `zip::verify_lfh_at` rejects truncated LFH ZIP64 extra fields instead of skipping verification and handles Bit-3 ZIP64 LFH `0x0001` `0L` placeholders; `WaczRemoteSession` enforces cumulative `total_manifest_bytes` (`4 * max_manifest_bytes`) and wire-byte caps across LFH probes/extra fields/retries, retries truncated `lfh:` probes on ZIP64 `0xffffffffU` sentinels, rejects segmented (`WARC-Segment-Number` / `Continuation`) remote replay, closes `WARC-Truncated` header-match bypasses, rejects unanchored `digest=None`/forged HTTP status/MIME/revisit metadata, requires verified `WARC-Block-Digest` on `WARC-Truncated` and non-empty `revisit` payloads, and fails closed when all digests are missing or use unknown algorithms (`sha999:`).
- **AI Corpus HTML5 Cleaning, Bounded Streaming Deflate & LSH (`corpus/`)**:
  - `corpus/html.mbt` prevents non-void HTML5 tags from self-closing on `/>` while supporting foreign `<svg/>`/`<math/>` self-closing, handles `>64 KiB` quoted attributes/declarations linearly (`O(N)`), preserves pre-`<body>` / implicit `<head>` bare text instead of wiping on implicit `</head>`, strips leading UTF-8 BOM (`\u{FEFF}`), and decodes explicit `ISO-8859-1` / `Windows-1252` `Content-Type` charsets.
  - `corpus/corpus.mbt` introduces streaming `InflateStream`-based `inflate_raw_prefix` with accurate RFC 1950 zlib `16 KiB–1 MiB` trailer offset & Adler-32 checksum validation (supporting >1.2 MiB prefix-decoded raw/zlib `deflate` HTML pages and halting empty-stored-block & multi-member empty-gzip DoS bombs), fixes chained `Content-Encoding` outer budget accounting, tracks unsupported encodings (`CorpusPipeline::unsupported_encoding_counts`), and guards `select_lsh_bands` against degenerate `r = 1` LSH buckets on low thresholds.
- **Web Workbench, 3-Backend Arena, CI & Documentation Sync (`docs/`, `scripts/build_web_demo.py`, `.github/workflows/ci.yml`, `scripts/verify_all.sh`)**:
  - Fixed `scripts/build_web_demo.py` to report true UTF-8 disk byte sizes (`out_path.stat().st_size`) instead of decoded string character counts, and updated `.github/workflows/ci.yml` + `scripts/verify_all.sh` to use `--warn-list '@a'` (`moonc v0.10.22` & `v1.0.0-rc1` compatible) with Windows-safe Python 3 detection.
  - Rebuilt 3-backend browser artifacts (`docs/moon_warc_arena_gc.wasm` `326,162 B` / `318.5 KB` / `gzip -9` `128,295 B`, `6.8×` smaller than JS; `docs/moon_warc_arena_wasm.wasm` `415,522 B` / `405.8 KB` / `gzip -9` `184,893 B`, `5.4×` smaller than JS; `docs/moon_warc_web.js` `2,232,689 B` / `2,180.4 KB` / `gzip -9` `272,087 B`; `docs/sample-timemachine.wacz` `56,112 B` / `gzip -9` `54,505 B`, saving `88.3%` on initial `zh/guide.html` auto-replay `6,588/56,112 B` and `88.5%`/`88.6%` on `index.html` `2026-12-04`/`2026-10-01`; `ARENA_3BACKEND_OK parity=BIT_EXACT`), refreshed Apple M4 `10/10` `moon bench --release --target native` timings, aligned diagnostic code count (**34** unique codes in `validate/validate.mbt`), and reached **354/354** passing tests across all 4 targets (`wasm`, `wasm-gc`, `js`, `native`, `--warn-list '@a'`) with `v0.8.5` `main` baseline 3-OS GitHub Actions CI green (PR #19 Run `#47992960415`).
  - Added full Apache-2.0 §4(d) & third-party BSD/MIT/SunPro redistribution notices (`NOTICE`, `docs/NOTICE`, `docs/LICENSE`), embedded the complete verbatim `moonbitlang/core` notice (including IDEA and The Go Authors Eisel-Lemire BSD-3 copyright/conditions/disclaimer) at the top of `docs/moon_warc_web.js` via `scripts/build_web_demo.py`, added visible attribution/license links in `docs/index.html`, and enforced notice assertions in `.github/workflows/ci.yml` and `scripts/verify_all.sh`.

## [0.8.4] - 2026-12-07

### Security & Conformance Hardening (29-PoC Adversarial Triage)

- **Fail-Closed Digest Integrity & Pure-MoonBit `MD5` / `SHA-384` / `SHA-512` (`digest/`, `pipeline/segment.mbt`, `pipeline/wacz_remote.mbt`, `validate/`)**:
  - **Pure-MoonBit RFC 1321 `MD5` & FIPS 180-4 `SHA-384` / `SHA-512` (`digest/md5.mbt`, `digest/sha512.mbt`, `digest/warc_digest.mbt`)**: Added incremental & one-shot `Md5Hasher`/`md5`, `Sha384Hasher`/`sha384`, `Sha512Hasher`/`sha512`, `format_warc_digest_{md5,sha384,sha512}`, and multi-encoding parsing (Base32 padded/unpadded with exact 32-char MD5 hex vs `======`-padded Base32 disambiguation, Base64 standard/URL-safe, Hex, and hyphenated `sha-384`/`sha-512`) so real-world ISO 28500 archives using `md5:`, `sha384:`, or `sha512:` are cryptographically verified end-to-end.
  - **Eliminated `InvalidAlgorithm => Ok(())` Integrity Bypass (`pipeline/segment.mbt`, `pipeline/wacz_remote.mbt`, `validate/validate.mbt`)**: Removed all silent `Err(@digest.InvalidAlgorithm(_)) => Ok(())` / `true` bypass branches in `verify_segment_block_digest`, `verify_single_logical_payload_digest`, `WaczRemoteSession::supply_replay_range` (non-segmented/non-truncated block, payload, and CDXJ checks), and `is_standalone_empty_ok`. Unknown/forged algorithms such as `sha999:` now fail closed immediately (preventing tampered segments from being laundered into fresh `sha256` digests on reassembly).
- **RFC 9112 §6.3 HTTP `Content-Length` Framing & Bodiless Status Codes (`http_payload/http_payload.mbt`, `validate/validate.mbt`)**:
  - `extract_entity_body` and `extract_request_entity_body` now enforce `Transfer-Encoding: chunked` precedence, always return `Ok(b"")` on RFC 9112 bodiless status codes (`1xx`, `204`, `304`) even when trailing smuggled bytes are present, reject malformed or conflicting multiple `Content-Length` headers (reporting `INVALID_HTTP_PAYLOAD` in `validate_archive`), and truncate excess trailing bytes when `body.length() > Content-Length` while preserving short bodies (`HEAD` responses and unflagged truncated captures).
- **RFC 3986 §6.2.2/§6.2.3 URI Equivalence for Revisit Resolution & §9 Segmentation (`surt/surt.mbt`, `validate/revisit.mbt`, `validate/validate.mbt`, `pipeline/segment.mbt`)**:
  - Added `surt::normalize_uri`, `surt::canonical_uri`, and `surt::uris_equivalent` implementing RFC 3986 scheme/host case-folding, IPv4 octet normalization, default port removal, unreserved percent-encoding decoding & uppercase hex, and RFC 3986 §5.2.4 dot-segment resolution while preserving distinct schemes, hosts, queries, and empty path segments.
  - Wired `resolve_revisits` (exact-URI priority followed by RFC 3986 normalized fallback, plus `Md5`/`Sha384`/`Sha512` canonical cross-encoding keys) and `validate_archive`/`reassemble_segments` continuation `WARC-Target-URI` verification to use RFC 3986 equivalence.
- **ZIP Duplicate Entry Rejection Retained as `P0-02` Security Invariant**: Explicitly preserved strict duplicate ZIP entry rejection in `zip/` and `pipeline/wacz_remote.mbt` to block ZIP entry-shadowing / parser-differential attacks against signed WACZ containers.
- **Verification**: **325/325** tests passing across all 4 targets (`wasm`, `wasm-gc`, `js`, `native`) with `--deny-warn`, extended `scripts/verify_oracle.py` (`V084_HASH`, `V084_SHA999_FAILCLOSED`, `V084_CL_URI`) passing identically on `native` & `js`, and rebuilt 3-backend browser bundle (`WEB_BUNDLE_OK` + `ARENA_3BACKEND_OK parity=BIT_EXACT`).

## [0.8.3] - 2026-12-04

### Fixed & Hardened

- **Official WebRecorder `wacz==0.6.0` & `cdxj-indexer==1.5.0` Interoperability Hardening (`pipeline/wacz.mbt`, `pipeline/wacz_remote.mbt`, `cdxj/cdxj.mbt`)**:
  - **Frictionless `wacz validate` Conformance (`build_wacz_pages_jsonl`)**: Every row in `pages/pages.jsonl` now always emits a non-empty `"title"` field (extracting `<title>` even from HTTP `Content-Encoding: gzip` bodies and falling back to the page URL when `<title>` is absent), resolving the Frictionless `blank-row` error so both `sample.wacz` and `sample-timemachine.wacz` pass WebRecorder's official `wacz validate` with exit code `0`.
  - **Bounded `.cdx.gz` Extraction & Overflow-Safe Slicing (`verify_wacz`)**: Added a 128 MiB `max_output_bytes` cap on `.cdx.gz`/`.cdxj.gz` decompression, overflow-safe deflated range bounds (`off > full_len || len > full_len - off`), and multi-space-tolerant CDXJ line splitting.
  - **`cdxj-indexer` / `py-wacz` Remote 206 Replay Parity (`cdxj/cdxj.mbt`, `pipeline/wacz_remote.mbt`)**: `cdxj::parse_line` infers `"revisit"` when `"warc-type"` is omitted and `"mime"` is `"warc/revisit"`; `WaczRemoteSession` supports `cdxj-indexer` `resource`/`conversion` entries omitting `"warc-type"`/`"status"`, bare Base32/Hex CDXJ digests, case-sensitive Base64 non-SHA digests, `WARC-Truncated` & empty-body chunked HTTP responses, and valid `sha512:`/`md5:` digests without false failures.
- **Residual ISO 28500 Header & Validator Hardening (`header/header.mbt`, `validate/validate.mbt`)**:
  - Trimmed `record_id()`, `refers_to()`, `concurrent_to()`, and `segment_origin_id()` consistently so in-memory and wire-parsed records match identically across segmentation and revisit resolution.
  - Rejected blank or non-RFC-7230-token `WARC-Type` values with `Error("INVALID_WARC_TYPE")`.
  - Emitted `Warning("UNSUPPORTED_DIGEST_ALGORITHM")` in pass 1 on segmented records so unsupported-algorithm warnings are never suppressed on incomplete chains.
- **PKWARE APPNOTE §4.5.3 Local/Remote ZIP64 Differential Parity (`zip/zip.mbt`, `zip/range_plan.mbt`, `zip/zip_test.mbt`)**:
  - Unified Local File Header validation between in-memory `ZipArchive::parse` and Sans-IO remote `range_plan` via shared `verify_lfh_at`, enforcing APPNOTE §4.5.3 16-byte dual-size `0x0001` extra fields on LFH `0xFFFFFFFF` sentinels, Bit-3 non-zero CRC/size cross-checks, strict ZIP64 EOCD record-size gap checks (`z64_rec_size == loc_pos - z64_off - 12`), non-sentinel EOCD/ZIP64 field agreement, and non-overlapping entry spans.
- **Verification**: **315/315** tests passing across all 4 targets (`native`, `js`, `wasm`, `wasm-gc`), official WebRecorder `wacz validate` (`exit=0`) on both `sample.wacz` and `sample-timemachine.wacz`, bidirectional `warcio==1.8.2` + `py-wacz==0.6.0` + `cdxj-indexer==1.5.0` interop verified.

## [0.8.2] - 2026-12-04

### Fixed & Hardened

- **Deep ISO 28500:2017 / RFC 9112 Red-Team Conformance Hardening (6 P0 + 5 P1 + 3 P2)**:
  - **Duplicate Singleton Header Smuggling & Bypass Guard (`P0-1`, `header/`, `validate/`, `pipeline/segment.mbt`)**: `WarcHeader::parse_content_length` now rejects duplicate `Content-Length` headers (failing fast in `parse_all` / `scan_all` / `WarcReader`), `validate_archive` flags any repeated non-repeatable ISO 28500 §5 header (all standard headers except `WARC-Concurrent-To`) with `Error("DUPLICATE_HEADER")`, and `reassemble_segments` rejects duplicate singleton headers across segments.
  - **Valid Non-SHA1/SHA256 ISO 28500 Digest Algorithms (`P0-2`, `digest/`, `validate/`, `pipeline/segment.mbt`)**: Enforced strict RFC 7230 algorithm token and digest-value character validation in `parse_warc_digest`; syntactically valid unsupported algorithms (`sha512:`, `sha384:`, `md5:`, etc., permitted by ISO 28500 §5.9/§5.10) now emit `Warning("UNSUPPORTED_DIGEST_ALGORITHM")` instead of false-positive `Error` in `validate_archive` and no longer falsely fail `reassemble_segments`.
  - **WARC/1.0 & GNU `wget --warc-file` `<uri>` Normalization (`P0-3`, `header/`)**: `WarcHeader::target_uri` and new `WarcHeader::refers_to_target_uri` strip enclosing `<...>` angle brackets when present (while preserving verbatim wire headers for byte-exact round-trip), preventing silent record drops in `CdxjIndex`, `export_cdx11`, `package_wacz`, and `filter_records`.
  - **Strict §9 `WARC-Truncated` & Segment Integrity Enforcement (`P0-4`, `P0-5`, `P1-1`, `pipeline/segment.mbt`, `validate/`)**: `segment_record` now moves `WARC-Truncated` from Segment 1 to ONLY the final continuation segment, rejects `continuation` / pre-segmented records / non-`<...>` `WARC-Record-ID`s, and does not fabricate payload digests on `revisit` records. Both `validate_archive` and `reassemble_segments` reject illegal `WARC-Truncated` on Segment 1 or intermediate continuations (`INVALID_SEGMENT_TRUNCATION`), enforce matching `WARC-Target-URI` across segments (`SEGMENT_TARGET_URI_MISMATCH`), forbid `WARC-Segment-Origin-ID` on non-continuations (`INVALID_SEGMENT_ORIGIN_ID`), validate segment `Content-Length` and unique `<...>` IDs, and exempt segmented `revisit` records from raw-block payload digest checks.
  - **Standalone `HEAD` & `CONNECT` 2xx Chunked Tolerance (`P0-6`, `validate/`, `pipeline/segment.mbt`, `codec/writer.mbt`)**: Extended bodiless chunked response handling to `CONNECT` `2xx`, standalone `HEAD`/`CONNECT` responses in response-only archives (while still failing when a concurrent body-carrying request like `GET` exists or when the digest does not match `b""`), segmented `HEAD`/`CONNECT` chains, and `encode_record(auto_digest=true)`.
  - **CDXJ Revisit MIME, Canonical `resolve_revisits`, Reference Syntax, `1xx` Exporters & RFC 9112 / §5.4 Edge Cases (`P1-2`, `P1-3`, `P1-5`, `P1-6`, `P2-2`, `P2-3`)**: `cdxj::from_record` always emits `"mime": "warc/revisit"` for `revisit` records carrying HTTP headers; `resolve_revisits` canonicalizes digests across Base32/Base64/Hex/hyphenated forms, honors `WARC-Refers-To-Target-URI`, skips blank digests, and restricts `ByRecordId` to payload-bearing original captures (blocking cycles and non-payload targets); `validate_archive` validates `<...>` syntax on `WARC-Refers-To` (`INVALID_REFERS_TO`) & `WARC-Concurrent-To` (`INVALID_CONCURRENT_TO`) and warns on `WARC/1.0` fractional dates (`WARC10_FRACTIONAL_DATE`); `export_jsonl` & `export_cdx11` advance past `1xx` interim responses; `http_payload` enforces strict 3-digit status codes, propagates errors on broken final responses after `1xx`, and checks RFC 9112 final `Transfer-Encoding` token == `chunked`; `WarcDate::parse` enforces ISO 28500:2017 §5.4 1..=9 fractional digits.
- **Verification & Evidence**: Expanded 4-target test suite to **312/312** passing tests across `native`, `js`, `wasm`, and `wasm-gc`, extended `scripts/verify_oracle.py` with independent `v0.8.2` conformance & missing-final-segment probes, validated bidirectional `warcio==1.8.2` interoperability and clean-directory `mooncakes.io` public consumer installation, and added `docs/REMEDIATION_v0.8.2.md`.

## [0.8.1] - 2026-12-04

### Fixed

- **ISO 28500 §5.10 `WARC-Payload-Digest` Conformance & False-Positive Elimination (`validate/`, `http_payload/`, `digest/`, `codec/`, `pipeline/`)**:
  - **HTTP `request` & Non-HTTP `response` Payload Classification**: `validate_archive`, `reassemble_segments`, `segment_record`, `encode_record`, and `WaczRemoteSession` now inspect `Content-Type` (`application/http`) before invoking HTTP/1.x parsing: HTTP `request` records verify `WARC-Payload-Digest` over their HTTP request entity-body (including `Transfer-Encoding: chunked` via new `HttpRequest::is_chunked` / `extract_request_entity_body`), while non-HTTP `response` records (e.g. `Content-Type: text/dns`) verify `WARC-Payload-Digest` directly against their raw block bytes instead of falsely emitting `INVALID_HTTP_PAYLOAD`.
  - **Truncated & Continuation Records**: `WARC-Truncated` records continue strict `WARC-Block-Digest` verification against stored bytes while syntax-validating `WARC-Payload-Digest` without false mismatches on pre-truncation digests or mid-chunk truncation; `continuation` segments carrying logical `WARC-Payload-Digest` (ISO 28500 §5.10) are syntax-checked per segment and verified against the full reassembled logical payload once complete.
  - **HTTP Edge Cases & Digest Encodings**: Added RFC 9110 `1xx` interim response skipping (`100 Continue` -> final response), RFC 9112 bodiless `204`/`304`/bidirectional-`HEAD` empty-body tolerance with `Transfer-Encoding: chunked`, and `sha-1:`/`sha-256:` hyphenated algorithm names + strict RFC 4648 Base64 decoding (`base64_decode`) in `digest/`.
- **ISO 28500 §9 Mandatory Final-Segment Enforcement (`pipeline/segment.mbt`, `validate/validate.mbt`)**:
  - **`reassemble_segments` Missing-Final-Segment Guard**: Now enforces ISO 28500 §5.16/§9 mandatory `WARC-Segment-Total-Length` on the final `continuation` segment (rejecting missing final segments with `Err(TotalLengthMismatch(...))` even when `WARC-Payload-Digest` is absent, rejecting `WARC-Segment-Total-Length` on segment 1 or non-final segments, verifying per-segment `WARC-Block-Digest`, and adopting final-segment `WARC-Truncated` onto the reassembled record).
  - **`validate_archive` Cross-Record Segment Chain Audit**: Added full §9 segment-chain verification inside `validate_archive`, flagging missing final segments / solo segment 1 (`INCOMPLETE_SEGMENTED_RECORD`), out-of-order continuations (`OUT_OF_ORDER_SEGMENT`), misplaced/duplicate/invalid total lengths (`INVALID_SEGMENT_TOTAL_LENGTH`), length mismatches (`SEGMENT_TOTAL_LENGTH_MISMATCH`), and verifying logical `WARC-Payload-Digest` over the reassembled payload for complete chains.
- **Regression Tests & Browser Bundle**: Expanded the 4-target test suite to **306/306** passing tests across `native`, `js`, `wasm`, and `wasm-gc` and rebuilt `docs/moon_warc_web.js` + Wasm/WasmGC arena artifacts.

## [0.8.0] - 2026-12-04

### Added

- **Browser 3-Backend Live Performance Arena (`WasmGC` vs `Wasm 1.0` vs `JS`)**:
  - Compiled zero-import `docs/moon_warc_arena_gc.wasm` (`--target wasm-gc --release`) and `docs/moon_warc_arena_wasm.wasm` (`--target wasm --release`) running head-to-head alongside `docs/moon_warc_web.js` inside `docs/index.html` Tab 8 across 5 canonical workloads plus custom dragged files, featuring binary size comparison, live `µs/iter` & `MiB/s` bars, and 100% bit-exact checksum verification (preserving zero `innerHTML`).
- **10th Native `@bench.T` Microbenchmark (`moon_warc_bench_test.mbt`)**:
  - Added `bench: export_cdx11 + export_jsonl (single-pass)` benchmarking the optimized single-pass `export_cdx11` and single-HTTP-parse `export_jsonl` over `sample_archive_bytes()` (expanding the native benchmark suite from `9` to `10` cases).

### Fixed & Optimized

- **Core `P2`/`P3` Robustness & Zero-Redundant-Copy Optimizations**:
  - **RFC 1951 §3.2.2 Complete/Empty Dynamic Huffman Validation (`P2-01`, `gzip/inflate.mbt`, `gzip/inflate_stream.mbt`)**: Added complete/empty dynamic Huffman tree validation (`allow_empty` for distance tables, single-symbol len-1 support) and immediate zero-hang rejection when decoding from empty distance tables.
  - **CRC-32 Bounds & Overflow Guards (`P2-04`, `gzip/crc32.mbt`)**: Added bounds and `Int32` overflow guards on `Crc32Hasher::update_fixed_array`.
  - **Per-Reset Gzip Stream Limit Overrides (`P3-02`, `gzip/gzip_stream.mbt`)**: Added optional `max_member_output_bytes?` and `max_compressed_bytes?` overrides on `GzipMemberStream::reset`.
  - **2 GiB Overflow Hardening & Buffer Reuse (`P2-03`, `P2-07`, `codec/reader.mbt`)**: Eliminated `abort()` on 2 GiB buffer overflow in `WarcReader::feed` / `WarcGzReader::feed` by latching `LimitExceeded` into `sticky_err` and halting buffer growth after errors; added `WarcReader::reset(base_offset~)` reusing buffers across `.warc.gz` members in `WarcGzReader`.
  - **Zero-Copy ZIP/WACZ Views (`P2-06`, `zip/zip.mbt`, `pipeline/wacz.mbt`)**: Switched `ZipArchive` to zero-copy `BytesView` storage, added `ZipArchive::extract_view` and `ZipArchive::read_range_view`, and updated `verify_wacz` to use zero-copy views for `STORE` archives (reducing peak RAM from 2×–4× to ~1×).
  - **Single-Pass CDX-11 & JSONL Exporters (`P2-07`, `pipeline/export.mbt`)**: Rewrote `export_cdx11` as single-pass and `export_jsonl` as single-HTTP-parse single-`StringBuilder` with byte-identical output.

## [0.7.1] - 2026-12-04

### Security

- **4-Lane Adversarial Cross-Audit Hardening (3 P0)**:
  - **Cryptographic CDXJ/WARC Digest & Metadata Binding on HTTP `206` Replay (`P0-01`)**: `WaczRemoteSession::supply_replay_range` now verifies exact byte length, `WARC-Block-Digest`, `WARC-Payload-Digest` (de-chunked for HTTP responses), CDXJ `digest`, SURT/URL, 14-digit timestamp, and `WARC-Type` binding so tampered or forged `.warc.gz` range slices cannot spoof historical snapshots.
  - **Single-Member Replay, `RemoteSessionLimits` & Overlapping-ZIP Rejection (`P0-02`)**: Enforced single-member single-record replay, configurable `RemoteSessionLimits` (`max_cd_bytes`, `max_manifest_bytes`, `max_manifest_requests`, `max_total_index_bytes`, `max_replay_compressed_bytes`, `max_replay_uncompressed_bytes`, `max_http_gzip_bytes`), and strict overlapping ZIP entry rejection in `zip/` and `pipeline/wacz_remote.mbt`.
  - **Bounded HTTP `Content-Encoding` Decompression (`P0-03`, `P1-07`, `P1-08`)**: Enforced bounded prefix streaming for HTTP `Content-Encoding: gzip`, depth caps on chained encodings, and strict RFC 1950 zlib Adler-32 checksum + `FDICT` rejection for `deflate` bodies in `corpus/corpus.mbt`.

### Fixed & Hardened

- **AI Corpus Dedup, Tokenization & Quality Scoring (`P1-01`..`P1-06`, `corpus/`)**: Dynamic auto-tuned MinHash LSH band selection (`bands = 0`) with tail-permutation coverage and short-signature symmetry; optional `UInt64?` SimHash (`simhash64_opt`, `SimHashIndex::insert_opt`/`find_near_duplicate_opt`) avoiding empty-token collisions; unified multilingual Unicode script tokenization and case folding; windowed MATTR lexical diversity (`unique_token_ratio`) preventing false drops on long articles.
- **HTML5 Cleaning & UTF-8 Boundary Hardening (`P1-09`..`P1-14`, `corpus/html.mbt`)**: Hardened HTML5 RCDATA (`<title>`/`<textarea>`) parsing, stack-based nested boilerplate tag skipping, omitted-`</head>` recovery, quoted/unquoted attribute parsing, short-comment (`<!-->`, `<!--->`), and UTF-8 cut alignment.
- **WACZ `py-wacz` Interop & LFH Retry (`P1-15`, `P1-16`, `P2-10`, `zip/`, `pipeline/`)**: Added empty directory-entry tolerance, `py-wacz` manifest/ZIP interop, and automatic LFH extra-field retry on non-zero `extra_field_length` archives.
- **Browser Workbench & JS FFI Hardening (`P1-17`..`P1-23`, `docs/index.html`, `scripts/build_web_demo.py`)**: CSP-hardened `<iframe sandbox="" srcdoc>` previews, strict HTTP `206` status & `Content-Range` validation, `AbortController` session cancellation, and strict UMD input validation.
- **Root Facade, CLI/Example/Bench & Windows-Safe Differential Oracle (`P2-11`, `P2-16`, `P2-17`, `P3-06`)**: Exported `default_corpus_config`, `tokenize_shingles`, `hash64_fnv1a`, `simhash64_opt`, `new_simhash_index`, `new_minhash_lsh_index`, and `default_remote_session_limits` at root with updated `tail_bytes=65664L` and optional `limits` on remote session APIs; switched `cmd/main` & `examples/crawler_to_rag` error paths to `abort(...)` and padded Remote `206` showcases/benchmarks with a 32 KiB LCG binary asset (`tail_bytes=2048L`, `>65%` real bandwidth savings); guarded `pwd`/`os.getuid` for Windows in `scripts/verify_oracle.py` and added independent `SimHash(3)`/`MinHash(0.8)`/`ExactOnly` + boilerplate-absence checks, 3-RTT & 4-RTT `AwaitCd` remote probes, `zipfile.testzip()` validation, and a `P0-01` length-matched tampered replay negative probe.

## [0.7.0] - 2026-12-04

### Added

- **New `corpus/` Package — FineWeb-inspired AI Corpus Cleaning & Near-Duplicate Engine (`corpus/html.mbt`, `corpus/dedup.mbt`, `corpus/corpus.mbt`)**:
  - Linear-time `O(N)` HTML cleaner & entity decoder (`extract_html_text`, `extract_html_title`, `decode_html_entities`, fixing `P2-05`): strips `<script>`, `<style>`, `<nav>`, `<footer>`, `<aside>`, `<header>`, and `<svg>` boilerplate; handles quoted attribute `>`, `<title-bar>`/`<title/>`/`<head>` guards, 18 named entities plus decimal/hex numeric references (`&#...;` / `&#x...;`) preserving UTF-16 surrogate pairs, and transparent HTTP `Content-Encoding: gzip`/`deflate` decompression.
  - Pure `UInt64` 64-bit Charikar SimHash (`simhash64`, `simhash_hex`, `hamming_distance64`) with a 4-Band 16-bit pigeonhole LSH index (`SimHashIndex`, zero false negatives for `max_hamming <= 3`) plus 64-permutation MinHash LSH (`minhash_signature`, `minhash_jaccard`, `MinHashLshIndex`) supporting both Latin word and CJK/Hiragana/Katakana/Hangul ideograph shingling (`tokenize_shingles`).
  - Unicode script language detection (`detect_script_language`), FineWeb heuristic quality scoring (`alpha_ratio`, `duplicate_line_ratio`, `unique_token_ratio`, `quality_score`), streaming `CorpusPipeline` (`ExactOnly` / `SimHash` / `MinHash` / `Hybrid`), `build_corpus`, RFC 8259 `export_corpus_jsonl`, and 7-record `sample_corpus_warc_bytes()` showcase archive.
- **Sans-IO HTTP `206 Partial Content` Remote `.wacz` Time Machine (`zip/range_plan.mbt`, `pipeline/wacz_remote.mbt`)**:
  - Zero-full-download remote ZIP byte-range planner (`ByteRange`, `ZipRemoteDirPlan`, `plan_tail_probe`, `parse_remote_eocd` with ZIP64 Locator/Record support, `parse_remote_central_directory`, `plan_entry_fetch`, `plan_lfh_header_probe`, `parse_lfh_data_offset`, `extract_from_lfh_window`, `plan_store_member_range`).
  - Sans-IO `WaczRemoteSession` state machine (`AwaitTail` -> optional `AwaitCd` -> batched `AwaitManifests` -> `IndexReady` -> single-member PKWARE `STORE` `Range: bytes=s-e` replay via `request_replay` / `supply_replay_range`) and in-memory simulator `simulate_remote_wacz_replay` with cumulative `RemoteFetchStats` bandwidth-savings telemetry.
- **Upgraded Browser Workbench & Live GitHub Pages 206 Demo (`docs/index.html`, `scripts/build_web_demo.py`, `docs/sample-timemachine.wacz`)**:
  - Added interactive FineWeb AI Corpus cleaning/dedup tab and Live HTTPS HTTP `206 Range` + Offline Simulator `.wacz` Time Machine tab with sandboxed `<iframe sandbox="">` preview and zero `innerHTML`.
- **Root Facade, Benchmarks, Example & Oracle (`moon_warc.mbt`, `moon_warc_bench_test.mbt`, `cmd/main`, `examples/crawler_to_rag`, `scripts/verify_oracle.py`)**:
  - Full root API re-exports for AI corpus cleaning/dedup and remote `.wacz` Time Machine, expanded native `@bench.T` suite from `7` to `9` benchmarks, `P2-12` example cleanup, and Python differential oracle verification for both `@corpus` (`sample_corpus_warc_bytes` -> `build_corpus` -> JSONL + CPython `hashlib.sha256`) and `@pipeline.simulate_remote_wacz_replay` (CPython `gzip.decompress` over the exact `Range` byte slice + verified >50% bandwidth savings).

## [0.6.1] - 2026-12-04

### Security

- **Security Hardening (4 P0)**: Eliminated DOM XSS (`innerHTML` -> DOM nodes + `BigInt` offset/range rendering) in `docs/index.html`; rejected duplicate ZIP entry names in `zip/zip.mbt`; rejected ZIP/WACZ path traversal and unlisted smuggled ZIP entries in `zip/zip.mbt` and `pipeline/wacz.mbt`.

### Fixed & Hardened

- **Streaming Gzip & Codec Hardening (`P1-01`..`P1-04`, `P2-02`, `P3-01`)**: Strict `max_compressed_bytes` enforcement across header/Stored/Deflate/trailer states; 10..15-bit dynamic Huffman EOB handling at zero-remaining output; prioritized Gzip CRC-32/ISIZE errors ahead of inner WARC header parsing; preserved negative unlimited `ReaderLimits`; fixed `bytes_consumed()` relative to `base_offset` and `MemberEnd -> Idle` reset; hid internal `ReaderState` (`priv`).
- **ZIP & WACZ 1.1.1 Strictness (`P1-05`..`P1-12`)**: LFH/CDFH cross-verification, encrypted entry rejection, accurate LFH `extra_field_length` handling, strict EOCD/ZIP64 single-disk & sentinel checks, `STORE` output-limit & `DEFLATE` trailing-byte checks, and `mod_date` low-16-bit clamp; mandatory `pages/pages.jsonl` & `.cdx`/`.cdxj`/`.cdx.gz` validation, Range verification for both `STORE` & `DEFLATE` archives, strict JSON Number integer parsing, safe `index_filename` sanitization, and UTF-16-safe HTML entity decoding.
- **Offline Web Workbench & JS FFI (`P1-13`..`P1-15`, `P2-08`, `P2-09`)**: Multi-WARC `.wacz` inspection and accurate `STORE`/`DEFLATE`/`MIXED` detection; bare CDXJ/CDX-11 filenames without `archive/` leak; `auto_digest=false` export & visible `lastPackageError()` reporting; UMD `Uint8Array`/`ArrayBuffer`/`ArrayBufferView` normalization with `TypeError` guard.
- **Oracle & Documentation Sync (`P2-10`, `P3-03`)**: Fixed `scripts/verify_oracle.py` to pass `.warc.gz`-parsed records matching `mbt_gz_wire` into `build_wacz_manifests` (with Python `gzip.decompress` Range verification) and synchronized `v0.6.1` version, 13-package, and 7-benchmark documentation across `README.mbt.md`, `README.md`, `AI_USAGE.md`, `PROJECT_PROPOSAL.md`, and `docs/`.

## [0.6.0] - 2026-12-04

### Added

- **Constant-Memory Resumable `InflateStream` & `GzipMemberStream` (`gzip/inflate_stream.mbt`, `gzip/gzip_stream.mbt`)**:
  - Implemented a stackless 12-phase RFC 1951 DEFLATE streaming decompressor with a 64-bit `UInt64` bit accumulator, fixed `32,768 B` sliding ring window (`0x7fff` wraparound + `reset()` cross-member isolation), `avail_in >= 6 && avail_out >= 258` fast inner loop, non-destructive 10..15-bit Huffman slow path, exact `take_trailing_byte()` prefetched-byte draining, and immediate `max_output_bytes` compression-bomb cutoff.
  - Implemented `GzipMemberStream` handling RFC 1952 `FEXTRA`, `FNAME`, `FCOMMENT`, `FHCRC16`, incremental `Crc32Hasher`, and `ISIZE (mod 2^32)` verification without whole-member buffering.
- **Zero-Dependency PKWARE ZIP `STORE`/ZIP64 Package (`zip/zip.mbt`)**:
  - Added standalone `XinOrigin/moon_warc/zip` implementing deterministic `Method=0` (`STORE`), `GPFlag=0x0800` (UTF-8, Bit 3 Data Descriptor cleared), `extra_field_length=0` (activating `wabac.js` / `ReplayWeb.page` zero-extra-RTT HTTP Range offset formula), legal DOS date clamping (`>= 0x0021`), path-traversal rejection, `ZipArchive::parse` (including ZIP64 EOCD/extra fields and `DEFLATE` extraction), and direct `read_range`.
- **Full Binary WebRecorder WACZ 1.1.1 Packager & Verifier (`pipeline/wacz.mbt`, `moon_warc.mbt`)**:
  - Added `build_wacz_pages_jsonl` (`json-pages-1.0` + RFC 3339 `ts` + case-insensitive `<title>` extraction), `package_wacz` (producing `archive/<warc>`, `indexes/index.cdx`, `pages/pages.jsonl`, `datapackage.json`, `datapackage-digest.json`), and `verify_wacz` (ZIP CRC-32, dual-layer SHA-256 manifest digests, `json-pages-1.0` validation, and simulated HTTP Range `gzip` slice verification).
- **Zero-Copy `Uint8Array` Browser Workbench & Python `zipfile` Differential Oracle (`scripts/build_web_demo.py`, `docs/index.html`, `scripts/verify_oracle.py`)**:
  - Exported `sampleWarcGzBytes`, `sampleWaczBytes`, `inspectArchiveBytes` (auto-detecting `.warc` / `.warc.gz` / `.wacz`), and `packageWaczBytes` over native MoonBit JS `Bytes === Uint8Array` (eliminating 6×–12× Hex memory amplification), added one-click `.wacz` download and WACZ manifest preview tab in `docs/index.html`, extended `moon_warc_bench_test.mbt` to 7 benchmarks, and locked `.wacz` binary format against Python `zipfile.ZipFile.testzip()` + `wabac.js` zero-RTT Range `gzip.decompress`.

### Changed

- **Linear `O(M)` Member-Commit `WarcGzReader` (`codec/reader.mbt`)**: Replaced quadratic whole-member re-decompression (`try_decompress_member`) with `GzipMemberStream` streaming into an incremental `WarcReader` + `member_staging` commit queue, guaranteeing zero dirty-record leaks on corrupted trailers while preserving exact `(offset, record_length)` and 100% API compatibility.

## [0.5.2] - 2026-11-28

### Added

- **Live 3-OS GitHub Actions CI ([`.github/workflows/ci.yml`](.github/workflows/ci.yml))**: Activated multi-OS matrix CI across `ubuntu-latest`, `macos-latest`, and `windows-latest` (`ilammy/msvc-dev-cmd@v1` for MSVC `--target native`), verifying `moon check --deny-warn --target all`, `moon fmt --check`, `.mbti` interface freshness, `moon test --deny-warn --target all` (211/211 across `wasm`, `wasm-gc`, `js`, `native`), native `moon bench`, `cmd/main` & `examples/crawler_to_rag` runs, Python differential oracle, and `moon package --list` hygiene checks on every push/PR/tag.
- **`mooncakes.io` Release Packaging & Live Badges (`README.mbt.md`, `moon.mod`)**: Added live GitHub Actions CI and `mooncakes.io` badges, synchronized `README.md`, rebuilt `docs/moon_warc_web.js`, and bumped `XinOrigin/moon_warc` to `0.5.2`.

## [0.5.1] - 2026-11-28

### Fixed & Hardened

- **Multi-Member Gzip Bomb & `>2 GiB` Truncation Guard (`gzip/gzip.mbt`)**: Rewrote `decompress` to stream members via `scan_members_while`-style `parse_member_at` iteration with cumulative `max_output_bytes` clamping (aborting *mid-member* before aggregate overflow, eliminating double-copy on single-member streams and `Int64::to_int()` wraparound when `max_output_bytes < 0`).
- **Signed `Int32` Addition Overflow Guards (`gzip/gzip.mbt`, `gzip/deflate.mbt`, `pipeline/segment.mbt`)**: Replaced addition-based bounds checks (`pos + N > total`) with subtraction-based guards and `Int64`-clamped buffer capacities across `read_u16_le_at`, `read_u32_le_at`, `compress`, `parse_member_at`, `deflate_stored`, `collect_lz77_tokens`, and `segment_record::next_segment_end`.
- **Inflate Entry Validation & Error Propagation (`gzip/inflate.mbt`)**: Rejected negative or out-of-bounds `start` offsets in `inflate_raw_with_scratch`, converted `ByteSink::ensure_extra` / `push_*` / `copy_match` from `abort()` panics to `Result[Unit, GzipError]` (`LimitExceeded`), and capped initial sink preallocation to `64 KiB` so large `.warc.gz` scans do not eagerly allocate `2 * remaining` bytes.
- **WARC Header Name Sanitization & Folded Injection Defense (`header/header.mbt`)**: Sanitized whitespace (`<= 32`, `DEL`), `\r`, `\n`, and `:` consistently inside `WarcHeader::with_field`, `without_field`, and `serialize`, collapsed duplicate header names (preventing dual `Content-Length` smuggling), and stripped NUL bytes (`\u0000`) from header values.
- **`encode_record` Wire Framing & Payload Digest Integrity (`codec/writer.mbt`)**: Synchronized `Content-Length` even under `auto_digest=false` whenever missing, duplicated, or mismatched with `payload.length()` (while preserving byte-for-byte identity for already-valid records), cleared stale `WARC-Payload-Digest` headers when `auto_digest=true` encounters corrupt HTTP `Response` payloads, and clamped `Buffer` preallocation via `Int64`.
- **Verification Script Portability & Cross-Target Probe Parity (`scripts/`)**: Updated `scripts/verify_oracle.py`, `scripts/build_web_demo.py`, `scripts/run_benchmarks.py`, and `scripts/verify_all.sh` to resolve `moon` across `PATH`, `MOON_HOME`, `$HOME`, and `passwd` home directories, run `verify_oracle.py` differential probes on both `native` and `js`, and clean `pkg-list.txt` via `trap ... EXIT`.

### Added

- **P0/P1 Regression & Whitebox Unit-Test Suite (`gzip/gzip_wbtest.mbt`, `pipeline/segment_wbtest.mbt`, `*_test.mbt`)**: Expanded total verification suite from `200` to **`211/211` passing tests** (`12` packages, `40` `.mbt` files) covering multi-member Gzip aggregate bombs, negative `inflate_raw` offsets, near-`Int32::MAX` bounds, header smuggling/folding injection, `encode_record` frame smuggling, `WarcGzReader` multi-record incremental slicing, `reassemble_segments` `Response` entity mismatch, `build_wacz_manifests` SHA-256 verification, Base32 trailing-bit checks, and root-facade `ReaderLimits` / `.warc.gz` negative paths.

## [0.5.0] - 2026-11-28

### Added

- **Zero-Allocation Dynamic Huffman (`BTYPE=2`) Compression & Reusable `InflateScratch` (`gzip/`, `codec/`)**:
  - Upgraded `gzip/deflate.mbt` with O(1) length/distance lookup LUTs (`len_packed_lut`, `dist_lo_lut`, `dist_hi_lut`), adaptive LZ77 hash window (`1024`/`4096`/`32768`), reusable `DeflateScratch` (`in_use` guard), and Van Leeuwen two-queue Huffman construction with exact Kraft `max_bits` (`15`/`7`) clamping, choosing the exact minimum-bit block among Dynamic (`BTYPE=2`), Fixed (`BTYPE=1`), and Stored (`BTYPE=0`). Cut 240-record `.warc.gz` corpus size from `136,056 B` (`84.3%`) to **`118,906 B` (`73.7%`)** — within `359 B` (`0.3%`) of CPython `gzip -6` (`118,547 B`).
  - Upgraded `gzip/inflate.mbt`, `gzip/gzip.mbt`, and `codec/reader.mbt` with parameterized-width `HuffmanTable` (`7`/`9`/`8` fast bits), reusable `InflateScratch` across Gzip members, and `@gzip.scan_members_while` early-stop streaming used by `scan_all_gz`, boosting CNB `16C32G` Linux `x86_64` steady throughput to **`76.26 MiB/s` `native`** and **`68.42 MiB/s` `wasm-gc`** with Dynamic Huffman enabled.
- **WebRecorder WACZ 1.1.1 Manifest Generator (`pipeline/wacz.mbt`, `moon_warc.mbt`)**:
  - Added `WaczManifests` and `build_wacz_manifests` generating `datapackage.json` (`wacz_version: "1.1.1"`), `datapackage-digest.json` (SHA-256 hex digest over `datapackage.json`), and `indexes/index.cdxj`.
- **End-to-End Example, Native `moon bench` Suite & Multi-OS / Ecosystem Readiness**:
  - Added runnable example [`examples/crawler_to_rag/`](examples/crawler_to_rag/) demonstrating HTTP crawler capture -> `WarcGzReader` -> WACZ 1.1.1 -> filtered LLM RAG JSONL (verified byte-identical on `native` & `js`).
  - Added 5 `@bench.T` microbenchmarks in [`moon_warc_bench_test.mbt`](moon_warc_bench_test.mbt) (`moon bench --release --target native`, all 5 passing on macOS `arm64` & CNB Linux `x86_64`).
  - Added strict 3-OS (`ubuntu`, `macos`, `windows`) workflow template in [`docs/ci.yml.example`](docs/ci.yml.example), explicit `xiaojing012/moon-warc@0.1.0` differentiation in [`README.mbt.md`](README.mbt.md), and WACZ + `examples/crawler_to_rag` oracle checks in [`scripts/verify_oracle.py`](scripts/verify_oracle.py) and [`scripts/verify_all.sh`](scripts/verify_all.sh).

### Changed

- **`moonc v1.0.0-rc1` Strict `--deny-warn` Compatibility (`codec/writer.mbt`, `gzip/`, `pipeline/segment.mbt`)**: Replaced all 14 deprecated `@buffer.Buffer::write_bytes` calls with `.write_bytesview(...[:])` caught by Tencent Cloud CNB `moon 0.1.20261126` (`v1.0.0-rc1`), ensuring clean `--deny-warn --target all` passes across both `0.10.22` and `1.0.0-rc1` with **200/200** tests passing (`12` packages, `38` `.mbt` files, **227** uncovered core library lines).

### Fixed & Hardened

- **Chunked Transfer `Int32` Overflow Guard (`http_payload/http_payload.mbt`)**: Replaced addition-based slice bounds checks in `decode_chunked` with subtraction-based guards so `7fffffff\r\n\r\n` returns `Err(TruncatedChunkBody)` instead of panicking on signed overflow.
- **`WarcGzReader` Compressed Member Limits & Buffer Reclamation (`codec/reader.mbt`)**: Enforced `max_compressed_member_for_limits(limits)` against unbounded incomplete gzip streams (`FNAME`/deflate stalling) and immediately released `> 64 KiB` buffers when drained.
- **Pipeline, DEFLATE & Validation Hardening (`pipeline/`, `gzip/`, `validate/`)**: Excluded `revisit` and `continuation` raw payloads from `export_jsonl` `"text"` extraction; normalized `warc_filename` to a clean basename in `build_wacz_manifests`; widened `deflate_raw` bit-cost accumulators to `Int64`; and rejected inner whitespace or nested `<`/`>` characters in `is_uri_angle_wrapped`.

## [0.4.0] - 2026-11-27

### Added

- **Constant-Member-Memory Streaming `.warc.gz` & Chunked `WarcGzReader` (`gzip/`, `codec/`, `moon_warc.mbt`)**:
  - Added `@gzip.scan_members` and `@gzip.try_decompress_member` (`MemberStep::{Parsed, NeedMoreInput, Failed}`) distinguishing truncated prefixes from corrupted RFC 1952 headers, DEFLATE streams, or CRC-32/ISIZE trailers.
  - Added `@codec.scan_all_gz` / `@moon_warc.scan_archive_gz` and chunk-incremental Sans-IO `WarcGzReader` (`new`, `feed`, `next_record`, `finish`, `bytes_consumed`) streaming multi-record and multi-member `.warc.gz` archives at arbitrary chunk boundaries (`1B`/`7B`/`17B`/`64B`) with `O(single-member)` peak memory.
- **Crawler HTTP Exchange Capture API (`codec/writer.mbt`, `moon_warc.mbt`)**:
  - Added `build_http_exchange` / `record_http_exchange` and `encode_http_exchange_gz` / `record_http_exchange_gz`, generating `WARC-Concurrent-To`-linked `request` + `response` (+ optional `metadata`) `.warc.gz` archives with automatic SHA-256 block and de-chunked payload digests.
- **Executable Doc-Test #3, CLI Showcase, External Baseline & Coverage Hardening**:
  - Added Doc-Test #3 (`chunked WarcGzReader streaming and HTTP crawler exchange capture`) in [`README.mbt.md`](README.mbt.md) and extended [`cmd/main/main.mbt`](cmd/main/main.mbt) & [`scripts/verify_oracle.py`](scripts/verify_oracle.py) to differentially test `scan_archive_gz`, 7B-chunked `WarcGzReader`, and `record_http_exchange_gz` against Python `gzip -9`.
  - Extended [`scripts/run_benchmarks.py`](scripts/run_benchmarks.py) and [`docs/BENCHMARKS.md`](docs/BENCHMARKS.md) with a same-machine external CPython (`zlib` + `hashlib` C extensions) baseline (`112.39 MiB/s` pure MoonBit `native` vs `196.11 MiB/s` CPython C-ext) and honest Fixed-vs-Dynamic Huffman compression comparison.
  - Expanded test coverage to **194/194 passing** across `wasm`, `wasm-gc`, `js`, and `native`, reducing uncovered core library lines from 267 to **229** via `moon coverage analyze`.

## [0.3.1] - 2026-11-26

### Performance

- **10x–200x Pipeline Throughput Upgrade across All 4 Targets ([`docs/BENCHMARKS.md`](docs/BENCHMARKS.md), PR #17)**:
  - **9-Bit Huffman Fast Lookup Table & Unboxed `ByteSink` (`gzip/inflate.mbt`)**: Replaced 1-bit-at-a-time Huffman loops and generic `Array[Byte]` pushes with a 512-entry O(1) prefix table (`<= 9`-bit codes) plus unboxed doubling `FixedArray[Byte]` buffers.
  - **Zero-Copy `BytesView` Fast Path in `scan_all` / `parse_archive` & Unboxed `WarcReader` (`codec/reader.mbt`)**: Removed full-stream copies for in-memory archives while preserving identical `ReaderLimits` / `CodecError` diagnostics, and upgraded incremental `WarcReader` buffering to unboxed `FixedArray[Byte]`.
  - **Zero-Allocation Header Comparisons (`header/header.mbt`)**: Replaced per-lookup `.to_owned().to_lower()` allocations in `WarcHeader::{get,get_all,with_field,without_field}` and `WarcType::parse` with `eq_ignore_ascii_case`.
  - Measured steady-state throughput on Apple M4 (`69.28 MiB` combined plain + SHA-256 + `.warc.gz` + CDXJ workload): **`native 87.53 MiB/s`**, **`wasm-gc 66.19 MiB/s`**, **`js 65.65 MiB/s`**, **`wasm 54.30 MiB/s`**.

### Fixed & Hardened

- **Subtraction-Based Overflow Guards (`gzip/inflate.mbt`, `gzip/gzip.mbt`)**: Hardened `FEXTRA` length, trailer 8-byte check (`total_len - deflate_end < 8`), stored-block length, and `max_output_bytes` bounds against signed `Int32` overflow near `Int32::MAX`.
- **Deterministic Multi-Record Single-Member `.warc.gz` CDXJ Tie-Breaking (`cdxj/cdxj.mbt`)**: Extended `compare_entries` with `warc_type`, `url`, and `digest` tie-breakers when multiple records inside one gzip member share `(surt, timestamp, offset)`.

## [0.3.0] - 2026-11-26

### Added

- **Pure-MoonBit Multi-Member `.warc.gz` (`gzip/`, `codec/`, `moon_warc.mbt`, PR #15 closes #11)**:
  - Implemented zero-dependency IEEE 802.3 CRC-32 (`gzip/crc32.mbt`), RFC 1951 DEFLATE decompression (`Stored`, `Fixed Huffman`, `Dynamic Huffman` with `max_output_bytes` zip-bomb guard in `gzip/inflate.mbt`), LZ77 + Fixed Huffman compression (`gzip/deflate.mbt`), and RFC 1952 multi-member container support (`FEXTRA`, `FNAME`, `FCOMMENT`, `FHCRC`, per-member CRC-32 / ISIZE, and exact `compressed_offset` / `compressed_length` in `gzip/gzip.mbt`).
  - Added `encode_record_gz`, `encode_all_gz` / `encode_archive_gz`, and `parse_all_gz` / `parse_archive_gz` to `codec` and the root facade, mapping compressed member spans directly into `CDXJ` / `CDX-11` offsets for HTTP byte-range lookups.
  - Added bidirectional Python `gzip` (`compresslevel=9` dynamic Huffman + `FNAME`) and `zlib.crc32` differential checks in [`scripts/verify_oracle.py`](scripts/verify_oracle.py).
- **64-Bit Offsets, Resource Guardrails & Streaming Scan (`codec/`, `header/`, `cdxj/`, `validate/`, PR #14)**:
  - Widened record `offset`, `record_length`, `Diagnostic.offset`, `Content-Length`, `WARC-Segment-Total-Length`, and `CDXJ` byte positions to `Int64` (> 2 GiB streams).
  - Added configurable `ReaderLimits` (`max_header_bytes`, `max_payload_bytes`) to `WarcReader` / `parse_archive` and zero-array `scan_all` / `scan_archive` streaming callbacks.
- **Executable Doc-Tests, Offline Browser `.warc.gz` Inspector & Multi-Target Benchmarks (PR #16 closes #12)**:
  - Added [`README.mbt.md`](README.mbt.md) with runnable `` ```moonbit check `` doc-tests, aligned [`moon.mod`](moon.mod) package namespace to `XinOrigin/moon_warc` with `supported_targets = [ "wasm", "wasm-gc", "js", "native" ]`, and updated [`cmd/main/main.mbt`](cmd/main/main.mbt) with a `.warc.gz` CLI demo section.
  - Built [`docs/index.html`](docs/index.html) + [`docs/moon_warc_web.js`](docs/moon_warc_web.js) via [`scripts/build_web_demo.py`](scripts/build_web_demo.py) for 100% client-side offline browser inspection of `.warc` and `.warc.gz` files.
  - Added [`scripts/run_benchmarks.py`](scripts/run_benchmarks.py) and published measured Apple M4 throughput across `wasm`, `wasm-gc`, `native`, and `js` in [`docs/BENCHMARKS.md`](docs/BENCHMARKS.md).

### Fixed & Hardened

- Encapsulated `CdxjIndex` internal `entries` field (`priv`) with safe read-only accessors (`length`, `is_empty`, `get`, `entries()`) and strict JSON numeric validation in `cdxj::parse_line`.
- Prevented CRLF header injection in `WarcHeader::serialize`, rejected embedded blank lines in WARC and HTTP headers, percent-encoded whitespace/control bytes in `to_surt` for lossless CDXJ round-tripping, enforced ISO 28500 §9 final-segment `WARC-Segment-Total-Length` and origin target checks, and unified 14-digit calendar validation in `WarcDate::parse_cdxj_timestamp`.
- Fixed missing `docs/` exclusion pattern in [`docs/ci.yml.example`](docs/ci.yml.example).

## [0.2.1] - 2026-11-26

### Fixed & Hardened

- Amortized `WarcReader` compaction and header scan watermark (`O(n)`), Gregorian epoch-second distance in `CdxjIndex::lookup_closest`, HTTP `obs-fold` + multi-header `Transfer-Encoding` handling, CDX-11 redirect/escaping, reusable SHA work buffers, and `173/173` cross-target verification.

## [0.2.0] - 2026-11-25

### Added

- `pipeline` package: ISO 28500 §9 `segment_record` / `reassemble_segments`, multi-criteria `ArchiveFilter` / `extract_subset`, 11-column `export_cdx11`, and RFC 8259 `export_jsonl`.

## [0.1.0] - 2026-11-25

### Added

- Initial `moon-warc` pure-MoonBit release with `digest`, `surt`, `http_payload`, `header`, `codec`, `cdxj`, `validate`, root facade, CLI showcase, and Python differential oracle.
