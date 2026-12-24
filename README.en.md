# moon-warc

[![License: Apache-2.0](https://img.shields.io/badge/License-Apache--2.0-blue.svg)](https://github.com/XinOrigin/moon-warc/blob/main/LICENSE)
[![CI](https://github.com/XinOrigin/moon-warc/actions/workflows/ci.yml/badge.svg)](https://github.com/XinOrigin/moon-warc/actions/workflows/ci.yml)
[![mooncakes.io](https://img.shields.io/badge/mooncakes.io-XinOrigin%2Fmoon__warc-blue)](https://mooncakes.io/docs/XinOrigin/moon_warc)
[![Version: v0.8.6](https://img.shields.io/badge/Version-v0.8.6-green.svg)](https://github.com/XinOrigin/moon-warc/blob/main/CHANGELOG.md)

**A zero-dependency, pure-MoonBit web-archive and corpus toolkit**: ISO 28500 WARC 1.0/1.1, multi-member `.warc.gz` (RFC 1951/1952), MD5/SHA-1/256/384/512 verification, HTTP/1.x + chunked decoding, SURT/CDXJ/CDX-11 indexing, WACZ 1.1.1 packaging/verification, Sans-IO HTTP `206` remote `.wacz` replay, FineWeb-inspired HTML cleaning and SimHash/MinHash deduplication, plus a real-file CLI. One source tree compiles to `wasm`, `wasm-gc`, `js`, and `native`.

> 中文主文档：[README.md](https://github.com/XinOrigin/moon-warc/blob/main/README.md). Current release `v0.8.6`; `v0.8.7` (prepared for the December re-review, see [CHANGELOG](https://github.com/XinOrigin/moon-warc/blob/main/CHANGELOG.md)) adds the real-file CLI, 24 real-world interop fixtures, and strict/compat validation. Toolchain: `moonc v1.0.0-rc3+59b6157b9` (minimum supported: rc3).

## Why MoonBit needs it

- **Ecosystem gap**: the existing `xiaojing012/moon-warc@0.1.0` package on mooncakes.io covers basic WARC/1.1 streaming read/write, indexing, validation, and segmentation; its `docs/limitations.md` states it does not parse embedded HTTP, compute digests, or implement `.warc.gz`, CDXJ, or WACZ. This project fills the end-to-end path from compression and verification to indexing, packaging, on-demand replay, and corpus cleaning.
- **Real standards and real files**: ISO 28500 WARC 1.0/1.1, RFC 1951/1952, RFC 9112, RFC 3986/5952, PKWARE ZIP, WACZ 1.1.1; 24 real-world interop fixtures (warcio / py-wacz / ReplayWeb.page / Common Crawl / Internet Archive) checked against `warcio 1.8.2`, `wacz 0.6.0`, and `cdxj-indexer 1.5.0`, with differences documented in [docs/INTEROP.md](https://github.com/XinOrigin/moon-warc/blob/main/docs/INTEROP.md).
- **Four targets, one codebase**: the same Sans-IO source runs on `wasm`, `wasm-gc`, `js`, and `native` with zero external `[deps]`; the browser workbench includes a three-backend performance arena.

## 30-second Quickstart (real-file CLI)

```bash
# 0) Install in a consumer project (inside this repo use moon run cmd/moon-warc)
moon add XinOrigin/moon_warc

# 1) Detect format, record count, type distribution, and offsets
moon run cmd/moon-warc --target native -- inspect docs/sample-cli.warc.gz

# 2) Validate ISO 28500 (default --strict; --compat downgrades known producer quirks; exit 0/1/2)
moon run cmd/moon-warc --target native -- validate docs/sample-cli.warc.gz --json

# 3) Package WACZ 1.1.1 and verify it
moon run cmd/moon-warc --target native -- pack docs/sample-cli.warc.gz -o /tmp/sample-cli.wacz
moon run cmd/moon-warc --target native -- verify /tmp/sample-cli.wacz
```

Other subcommands: `index <file> [--format cdxj|cdx11] [-o out]`, `clean <file> -o out.jsonl`, `--help`, `--version`. See [docs/QUICKSTART.md](https://github.com/XinOrigin/moon-warc/blob/main/docs/QUICKSTART.md).

## Evidence table (claim → command / CI / fixture)

| Claim | Reproduce | Evidence / fixture |
| --- | --- | --- |
| Tests pass on 4 targets (397 on main `8c1a6f3`) | `moon test --warn-list '@a' --target all` | CI `Check and Test` (ubuntu / macos / windows); [docs/EVIDENCE.md](https://github.com/XinOrigin/moon-warc/blob/main/docs/EVIDENCE.md) |
| Real-world interop: 24 fixtures + 3 reverse checks | `python3 scripts/verify_interop.py` | `fixtures/interop/`, [docs/INTEROP.md](https://github.com/XinOrigin/moon-warc/blob/main/docs/INTEROP.md); warcio 1.8.2 / wacz 0.6.0 / cdxj-indexer 1.5.0 |
| Real-file CLI (native & js) | `bash scripts/verify_cli.sh` | `docs/sample-cli.warc(.gz)`, `docs/sample-timemachine.wacz` |
| 10 native microbenchmarks | `moon bench --release --target native` | `moon_warc_bench_test.mbt`; machine/date in [docs/BENCHMARKS.md](https://github.com/XinOrigin/moon-warc/blob/main/docs/BENCHMARKS.md) |
| 92.37 MiB four-target throughput (rc3; CNB historical baseline) | `python3 scripts/run_benchmarks.py` | rc3: native 61.09 / wasm-gc 56.66 / js 16.41 / wasm 27.48 MiB/s (CPython 180.18); CNB baseline 76.26/68.42/43.76/31.74; see BENCHMARKS |
| Differential oracle | `python3 scripts/verify_oracle.py` | Python `hashlib`/`zlib`/`zipfile`/`json` cross-checks; native & js |
| Browser three-backend arena | [Live demo](https://xinorigin.github.io/moon-warc/) Tab 8 | zero-import WasmGC 326,162 B / Wasm 415,522 B / JS 2,232,689 B; 7/7 `BIT_EXACT` |
| Remote 206 savings (fresh session) | `moon run cmd/moon-warc --target native -- inspect docs/sample-timemachine.wacz --json` | synthetic 56,112 B fixture: 88.3%–88.6% for a single HTML snapshot (excludes HTTP headers/TLS/static assets; same-session cumulative 86.42%/84.62%; ~2.1% on a binary-heavy target) |
| Compliance & packaging gates | `bash scripts/verify_all.sh` | byte-identical `NOTICE`/`LICENSE`, zero-import Wasm, `moon package --list` clean |

Full claim → command → machine/toolchain mapping: [docs/EVIDENCE.md](https://github.com/XinOrigin/moon-warc/blob/main/docs/EVIDENCE.md).

## Limitations (what it does not do)

- ISO 28500 WARC 1.0/1.1 only; no WARC/0.17 or ARC.
- gzip/DEFLATE only; no Zstd/LZ4/Brotli. WACZ packaging uses PKWARE STORE; remote 206 replay supports single-member, non-segmented STORE entries only.
- No WACZ publisher signature verification (data integrity only: SHA-256 manifests + CDXJ/WARC digest binding); no encryption.
- No distributed/cluster processing, no network I/O (Sans-IO; the caller drives HTTP 206), no disk persistence (except the CLI).
- `corpus/` is FineWeb-inspired heuristics (HTML cleaning, language detection, MATTR, SimHash/MinHash), not a full FineWeb reproduction; no GBK/Big5/Shift_JIS/EUC-KR transcoding and no `br`/`zstd` Content-Encoding.
- Performance numbers are machine- and toolchain-dependent; the v0.5.0 CNB baseline is not a guarantee for current hardware. See [docs/LIMITATIONS.md](https://github.com/XinOrigin/moon-warc/blob/main/docs/LIMITATIONS.md).

## Ecosystem & docs

- Compared with `xiaojing012/moon-warc@0.1.0`, this library adds multi-member `.warc.gz` streaming, five digest algorithms, HTTP/1.x chunked decoding, SURT/CDXJ/CDX-11, WACZ 1.1.1, remote 206 replay, `corpus/` cleaning/dedup, and a real-file CLI; boundaries are documented in [docs/FAQ.md](https://github.com/XinOrigin/moon-warc/blob/main/docs/FAQ.md).
- Docs: [ARCHITECTURE](https://github.com/XinOrigin/moon-warc/blob/main/docs/ARCHITECTURE.md) · [FAQ](https://github.com/XinOrigin/moon-warc/blob/main/docs/FAQ.md) · [EVIDENCE](https://github.com/XinOrigin/moon-warc/blob/main/docs/EVIDENCE.md) · [LIMITATIONS](https://github.com/XinOrigin/moon-warc/blob/main/docs/LIMITATIONS.md) · [QUICKSTART](https://github.com/XinOrigin/moon-warc/blob/main/docs/QUICKSTART.md) · [INTEROP](https://github.com/XinOrigin/moon-warc/blob/main/docs/INTEROP.md) · [BENCHMARKS](https://github.com/XinOrigin/moon-warc/blob/main/docs/BENCHMARKS.md) · [Q2_JUDGING_DOSSIER](https://github.com/XinOrigin/moon-warc/blob/main/docs/Q2_JUDGING_DOSSIER.md) · [CHANGELOG](https://github.com/XinOrigin/moon-warc/blob/main/CHANGELOG.md) · [AI_USAGE](https://github.com/XinOrigin/moon-warc/blob/main/AI_USAGE.md) · [PROJECT_PROPOSAL](https://github.com/XinOrigin/moon-warc/blob/main/PROJECT_PROPOSAL.md)
- Live demo: <https://xinorigin.github.io/moon-warc/> · License: [Apache-2.0](https://github.com/XinOrigin/moon-warc/blob/main/LICENSE) · Notices: [NOTICE](https://github.com/XinOrigin/moon-warc/blob/main/NOTICE) / [docs/NOTICE](https://github.com/XinOrigin/moon-warc/blob/main/docs/NOTICE)
