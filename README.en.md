# moon-warc

[![License: Apache-2.0](https://img.shields.io/badge/License-Apache--2.0-blue.svg)](https://github.com/XinOrigin/moon-warc/blob/main/LICENSE)
[![CI](https://github.com/XinOrigin/moon-warc/actions/workflows/ci.yml/badge.svg)](https://github.com/XinOrigin/moon-warc/actions/workflows/ci.yml)
[![mooncakes.io](https://img.shields.io/badge/mooncakes.io-XinOrigin%2Fmoon__warc-blue)](https://mooncakes.io/docs/XinOrigin/moon_warc)
[![Version: v0.9.0](https://img.shields.io/badge/Version-v0.9.0-green.svg)](https://github.com/XinOrigin/moon-warc/blob/main/CHANGELOG.md)

**A zero-dependency, pure-MoonBit web-archive and corpus toolkit**: ISO 28500 WARC 1.0/1.1 and WARC/0.17, multi-member `.warc.gz`, five digest algorithms, HTTP/1.x chunked decoding, SURT/CDXJ/CDX-11, WACZ 1.1.1 (SHA-256/MD5 manifests), Sans-IO HTTP `206` remote `.wacz` replay, FineWeb-inspired cleaning/dedup, and a real-file CLI. One source tree compiles to `wasm`, `wasm-gc`, `js`, and `native`.

> 中文主文档：[README.md](https://github.com/XinOrigin/moon-warc/blob/main/README.md).

> Current release `v0.9.0` (pre-release, not published to mooncakes.io): MCP-first 12 tools (stdio + Streamable HTTP), 30/30 stdio acceptance, CLI v0.9, 24 interop fixtures; **778** four-target tests (wasm-gc 694), **40,649** source lines (−50.3% vs 81,801), executable verification models, automated quality gates. Toolchain: `moonc v1.0.0-rc3+59b6157b9`.

## Why MoonBit needs it

- **Ecosystem gap**: the existing `xiaojing012/moon-warc@0.1.0` package on mooncakes.io covers basic WARC/1.1 streaming read/write, indexing, validation, and segmentation; its `docs/limitations.md` states it does not parse embedded HTTP, compute digests, or implement `.warc.gz`, CDXJ, or WACZ. This project fills the end-to-end path.
- **Real standards and real files**: ISO 28500 WARC 1.0/1.1, WARC/0.17, RFC 1951/1952, RFC 9112, RFC 3986/5952, PKWARE ZIP, WACZ 1.1.1; 24 real-world interop fixtures checked against `warcio 1.8.2`, `wacz 0.6.0`, and `cdxj-indexer 1.5.0`, with differences documented in [docs/INTEROP.md](https://github.com/XinOrigin/moon-warc/blob/main/docs/INTEROP.md).
- **Four targets, one codebase**: the same Sans-IO source runs on `wasm`, `wasm-gc`, `js`, and `native` with zero external `[deps]`; the browser workbench includes a three-backend arena.

## 30-second Quickstart

```bash
# 0) Install in a consumer project (inside this repo use moon run cmd/moon-warc)
moon add XinOrigin/moon_warc

# 1) Inspect / validate / pack and verify (validate defaults to --strict; exit 0/1/2)
moon run cmd/moon-warc --target native -- inspect docs/sample-cli.warc.gz
moon run cmd/moon-warc --target native -- validate docs/sample-cli.warc.gz --json
moon run cmd/moon-warc --target native -- pack docs/sample-cli.warc.gz -o /tmp/sample-cli.wacz
moon run cmd/moon-warc --target native -- verify /tmp/sample-cli.wacz

# 2) Remote HTTP 206 replay (7 Range requests / 3 RTT / 6,425 of 56,113 B, 88.5% saved)
moon run cmd/moon-warc --target native -- replay https://xinorigin.github.io/moon-warc/sample-timemachine.wacz --tail-bytes 2048

# 3) Directory batch mode (recursive .warc/.warc.gz/.wacz; JSON includes summary)
moon run cmd/moon-warc --target native -- validate docs/ --compat --json
```

Other subcommands: `index`, `clean`, `snapshot`, `dedup`, `quality`, `export`, `extract`, `--help`, `--version`. `inspect`/`validate`/`clean` accept multiple files or directories; `validate --compat` delegates to the library strict/compat profiles (raw-chunked/raw-body/versionless request lines downgrade to warnings, structural corruption stays an error, truncated archives report `TRUNCATED_ARCHIVE`). See [docs/QUICKSTART.md](https://github.com/XinOrigin/moon-warc/blob/main/docs/QUICKSTART.md).

## Evidence table (claim → command / fixture)

| Claim | Reproduce | Evidence / fixture |
| --- | --- | --- |
| Tests pass on 4 targets (778 on main `b8c61dc`; wasm-gc 694) | `moon test --warn-list '@a' --target all` | CI 3 OS; [docs/EVIDENCE.md](https://github.com/XinOrigin/moon-warc/blob/main/docs/EVIDENCE.md) |
| MCP v0.9 (12 tools / stdio+HTTP) | `node mcp/acceptance/runner.mjs --transport stdio` | 30/30 stdio; 202/202 tests; `mcp/acceptance/summary.json` |
| Real-world interop: 24 fixtures + 3 reverse checks | `python3 scripts/verify_interop.py` | `fixtures/interop/`, [docs/INTEROP.md](https://github.com/XinOrigin/moon-warc/blob/main/docs/INTEROP.md) |
| Real-file CLI (replay/batch/compat) | `bash scripts/verify_cli.sh` | `docs/sample-cli.warc(.gz)`, `docs/sample-timemachine.wacz` |
| 10 native microbenchmarks | `moon bench --release --target native` | `moon_warc_bench_test.mbt`; see [docs/BENCHMARKS.md](https://github.com/XinOrigin/moon-warc/blob/main/docs/BENCHMARKS.md) |
| 92.37 MiB four-target throughput (rc3) | `python3 scripts/run_benchmarks.py` | native 61.09 / wasm-gc 56.66 / js 16.41 / wasm 27.48 MiB/s (CPython 180.18) |
| Browser three-backend arena | [Live demo](https://xinorigin.github.io/moon-warc/) Tab 8 | WasmGC 347,262 B / Wasm 373,370 B / JS 2,306,347 B; 7/7 `BIT_EXACT` |
| Remote 206 savings (fresh session) | `moon run cmd/moon-warc --target native -- replay <wacz-url> --tail-bytes 2048` | 56,113 B fixture: CLI 7 Range / 3 RTT / 6,425 B (88.5%); single HTML snapshot 88.3%–88.6% (same-session 86.42%/84.61%; binary-heavy ~2.1%) |
| Corpus extraction eval | `python3 scripts/corpus_eval.py` | 300 WebMainBench pages: F1 0.685 / 1.87 ms vs trafilatura 2.4.0 F1 0.810 / 26.16 ms (14× faster); [docs/CORPUS_EVAL.md](https://github.com/XinOrigin/moon-warc/blob/main/docs/CORPUS_EVAL.md) |
| Oracle & compliance gates | `python3 scripts/verify_oracle.py && bash scripts/verify_all.sh` | Python cross-checks; byte-identical `NOTICE`/`LICENSE`, zero-import Wasm, clean package |
| Slimming + verification + gates | `git ls-files '*.mbt' 'scripts/*' \| grep -v bug_property \| xargs wc -l` | 40,649 lines (baseline 81,801, −50.3%); `verification/{formal,concurrency,invariants}/` executable models; `tools/gates/` docs/notice/package/bench/mutation gates; `docs/mcp/` v0.9 freeze + `mcp/` stdio spike (27/27 tests) |

## Limitations (what it does not do)

- Supports ISO 28500 WARC 1.0/1.1 and WARC/0.17 (Internet Archive pre-ISO draft); no ARC.
- gzip/DEFLATE only (no Zstd/LZ4/Brotli); WACZ packaging uses PKWARE STORE; remote 206 replay supports single-member, non-segmented STORE entries only; no WACZ publisher signature verification (data integrity only: SHA-256/MD5 manifests + CDXJ/WARC digest binding); no encryption.
- No distributed/cluster processing, no network I/O (Sans-IO; the caller drives HTTP 206), no disk persistence (except the CLI).
- `corpus/` is FineWeb-inspired heuristics, not a FineWeb reproduction or quality-equivalence claim; no GBK/Big5/Shift_JIS/EUC-KR transcoding and no `br`/`zstd` Content-Encoding.
- Performance numbers are machine- and toolchain-dependent; on real WARC it is slower than warcio/FastWARC; the selling point is pure MoonBit, zero FFI, four-target portability. See [docs/LIMITATIONS.md](https://github.com/XinOrigin/moon-warc/blob/main/docs/LIMITATIONS.md).

## Ecosystem & docs

- Compared with `xiaojing012/moon-warc@0.1.0`, this library adds `.warc.gz` streaming, five digest algorithms, HTTP chunked decoding, SURT/CDXJ/CDX-11, WACZ 1.1.1, remote 206 replay, `corpus/` cleaning/dedup, and a real-file CLI; boundaries are documented in [docs/FAQ.md](https://github.com/XinOrigin/moon-warc/blob/main/docs/FAQ.md).
- **MCP-first v0.9**: 12 tools (stdio + Streamable HTTP), durable jobs/artifacts, SQLite metadata. The MCP suite passed 202/202 tests. Each transport passed 30/30 acceptance tasks. G2 passed with 3 independent hosts. `docs/mcp/` contracts and `mcp/` implementation. The MoonBit core stays pure MoonBit; the CLI is the phase-1 execution adapter.
- **Verification & gates**: `verification/formal/` (executable models, exhaustive/bounded checks, z3 SMT proofs, mutation self-test), `verification/concurrency/` (remote 206 session BFS, segment reassembly, gzip stream), `verification/invariants/{core,pipeline}/`; `tools/gates/` (`check_docs`, `check_notice`, `check_package`, `check_bench`, `mutation_spot_check`, pre-commit) and `.github/workflows/nightly.yml`.
- Docs: [ARCHITECTURE](https://github.com/XinOrigin/moon-warc/blob/main/docs/ARCHITECTURE.md) · [FAQ](https://github.com/XinOrigin/moon-warc/blob/main/docs/FAQ.md) · [EVIDENCE](https://github.com/XinOrigin/moon-warc/blob/main/docs/EVIDENCE.md) · [LIMITATIONS](https://github.com/XinOrigin/moon-warc/blob/main/docs/LIMITATIONS.md) · [QUICKSTART](https://github.com/XinOrigin/moon-warc/blob/main/docs/QUICKSTART.md) · [INTEROP](https://github.com/XinOrigin/moon-warc/blob/main/docs/INTEROP.md) · [BENCHMARKS](https://github.com/XinOrigin/moon-warc/blob/main/docs/BENCHMARKS.md) · [CORPUS_EVAL](https://github.com/XinOrigin/moon-warc/blob/main/docs/CORPUS_EVAL.md) · [Q2_JUDGING_DOSSIER](https://github.com/XinOrigin/moon-warc/blob/main/docs/Q2_JUDGING_DOSSIER.md) · [CHANGELOG](https://github.com/XinOrigin/moon-warc/blob/main/CHANGELOG.md) · [AI_USAGE](https://github.com/XinOrigin/moon-warc/blob/main/AI_USAGE.md) · [README.md](https://github.com/XinOrigin/moon-warc/blob/main/README.md)
- Live demo: <https://xinorigin.github.io/moon-warc/> · License: [Apache-2.0](https://github.com/XinOrigin/moon-warc/blob/main/LICENSE) · Notices: [NOTICE](https://github.com/XinOrigin/moon-warc/blob/main/NOTICE) / [docs/NOTICE](https://github.com/XinOrigin/moon-warc/blob/main/docs/NOTICE)
