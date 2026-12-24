# Evidence Map — claim → command / CI / fixture / machine / toolchain

Every quantitative claim in the README, dossier, FAQ, and Feishu copy maps to a command, a CI job, or a committed fixture below. Numbers are machine- and toolchain-specific; where a figure is a historical baseline it is labeled as such.

## Toolchain and environment

| Item | Value |
| --- | --- |
| Current toolchain (2026-12-24) | `moon 0.1.20261218 (6ec65ea 2026-12-18)`, `moonc v1.0.0-rc3+59b6157b9 (2026-12-22)`, `moonrun 0.1.20261218` |
| Minimum supported toolchain | `moonc v1.0.0-rc3` (PR #23 adapted 16 opaque structs and regenerated `.mbti`; older `v0.10.22` / `v1.0.0-rc1` / `rc2` are not verified) |
| Local machine | Linux x86_64, 8 cores / 16 GiB (this workspace) |
| CI | GitHub Actions `Check and Test` on `ubuntu-latest`, `macos-latest`, `windows-latest`; `interop` job on `ubuntu-latest` |
| Python | 3.12.3 (local); CI `setup-python` 3.12 |
| Node | Node 22+ required for the WasmGC 0-import check (`WebAssembly.Module.imports`); Node 18 cannot decode WasmGC |
| Browser artifacts | Built at v0.8.6 with `moonc v0.10.22+124d61d05` and the verbatim 157-line `moonbitlang/core` NOTICE |

## Claims

| Claim | Value | Reproduce | CI / fixture | Machine / toolchain / date |
| --- | --- | --- | --- | --- |
| Tests pass on 4 targets | 397 tests on main `8c1a6f3` | `moon test --warn-list '@a' --target all` | CI `Check and Test` 3 OS; main run [51553627415](https://github.com/XinOrigin/moon-warc/actions/runs/51553627415) on `8c1a6f3`; PR #27 run [51547095487](https://github.com/XinOrigin/moon-warc/actions/runs/51547095487) | Local native run 2026-12-24 on main `8c1a6f3`: `Total tests: 397, passed: 397` |
| Executable doc-tests | 3 `moonbit check` blocks in `README.mbt.md` | `moon test --target native` | `README.mbt.md` (byte-identical to `README.md`) | Local 2026-12-24 |
| Real-world interop | 24 fixtures + 3 reverse checks, all pass | `python3 scripts/verify_interop.py` | `fixtures/interop/MANIFEST.json`, `docs/INTEROP.md`, CI `interop` job | 2026-12-24; `warcio==1.8.2`, `wacz==0.6.0`, `cdxj-indexer==1.5.0`; Python 3.12.3; moonc rc3 |
| Strict/compat dual-track | `ValidationMode::{Strict,Compat}`, lenient parse; only `PAYLOAD_DIGEST_MATCHES_RAW_CHUNKED` downgraded | `moon test --target native`; `moon run cmd/moon-warc --target native -- validate <file> --compat` | `validate/mode_test.mbt`; fixtures `warcio/example-iana.org-chunked.warc`, `warcio/example-trunc.warc` | 2026-12-24; PR #28 |
| Real-file CLI | `inspect` / `validate` / `index` / `pack` / `verify` / `clean`; `--json`; exit 0/1/2 | `bash scripts/verify_cli.sh` | `docs/sample-cli.warc`, `docs/sample-cli.warc.gz`, `docs/sample-timemachine.wacz`; native & js | Local 2026-12-24; CI `ubuntu-latest` |
| Diagnostic codes | 38 unique codes (35 on main + `PAYLOAD_DIGEST_MATCHES_RAW_CHUNKED`, `TRUNCATED_ARCHIVE`, `PARSE_ERROR` from #28) | `grep -oE '"[A-Z][A-Z0-9_]+"' validate/validate.mbt validate/mode.mbt validate/revisit.mbt \| sort -u` | `validate/` | 2026-12-24 |
| Native microbenchmarks | 10/10 `@bench.T` cases pass; rc3: parse 12.25 µs, encode+parse_gz 169.55 µs, scan_gz 81.61 µs, sha256 14.03 µs, cdxj 8.42 µs, WarcGzReader 69.66 µs, wacz 122.72 µs, corpus 314.19 µs, remote 56.70 µs, export 26.44 µs | `moon bench --release --target native` | `moon_warc_bench_test.mbt` | rc3 host `ede0b852942c`: AMD EPYC 9K65 (8 vCPU) / 16 GiB, Linux 5.4 x86_64, `moonc v1.0.0-rc3+59b6157b9`, 2026-12-24; Apple M4 v0.8.5 historical timings in [BENCHMARKS.md](BENCHMARKS.md) |
| 92.37 MiB four-target throughput | rc3 (wall / steady): native 61.09 / 62.16, wasm-gc 56.66 / 58.52, js 16.41 / 17.12 (Node 18.19.1), wasm 27.48 / 27.98 MiB/s; CPython raw 180.18 MiB/s. Historical v0.5.0 CNB: native 76.26, wasm-gc 68.42, js 43.76, wasm 31.74; CPython 184.19 | `python3 scripts/run_benchmarks.py` | `scripts/run_benchmarks.py` | **rc3 host** `ede0b852942c`: AMD EPYC 9K65 (8 vCPU) / 16 GiB, Linux 5.4 x86_64, `moonc v1.0.0-rc3+59b6157b9`, Python 3.12.3, Node 18.19.1, 2026-12-24. **Historical v0.5.0 baseline**: CNB 16 vCPU / 32 GiB, AMD EPYC 9754, `moonc v1.0.0-rc1`. The 184/180 MiB/s figure is CPython C `zlib`+`hashlib`+minimal loop, **not warcio** |
| Dynamic Huffman compression | Synthetic 240-record L6: 118,906 B vs CPython per-record 118,547 B (+0.30%); real 400-record subset L6: 376,424 B vs 372,531 B (+1.04%, vs L9 +1.73%); L1 fixed Huffman +13.5% / +9.6%; L9 == L6 | `python3 scripts/run_benchmarks.py`; `python3 scripts/bench_external.py` | `scripts/run_benchmarks.py`, `scripts/bench_external.py` | rc3 host, 2026-12-24; v0.5.0 CNB baseline for synthetic corpus |
| Real-WARC comparison | CC-MAIN-2025-38 prefix 31,570,000 B (11,668 records): moon-warc inspect 1.066 s / validate strict 2.307 s / index 1.126 s; warcio 1.8.2 check 1.071 s / scan 0.751 s / index 0.678 s; FastWARC 2.1.0 scan 0.209 s / block-digest 0.299 s / payload-digest 0.303 s. moon-warc validate is 2.15× slower than warcio check and 7.7× slower than FastWARC block-digest; inspect is 1.42× slower than warcio scan and 5.1× slower than FastWARC scan | `python3 scripts/bench_external.py` | `scripts/bench_external.py`; CC-MAIN-2025-38 prefix (SHA-256 `fee4856d…`) | rc3 host, 2026-12-24; warcio 1.8.2, FastWARC 2.1.0. Selling point is pure MoonBit zero-FFI four-target portability, not beating C backends |
| Differential oracle | Passes on native & js | `python3 scripts/verify_oracle.py` | `scripts/verify_oracle.py` | Local 2026-12-24; Python 3.12.3 |
| Browser artifact sizes | WasmGC 326,162 B; Wasm 415,522 B; JS 2,232,689 B | `ls -l docs/moon_warc_arena_gc.wasm docs/moon_warc_arena_wasm.wasm docs/moon_warc_web.js` | `docs/` artifacts; CI 0-import check | Built v0.8.6 with `moonc v0.10.22+124d61d05` |
| gzip sizes | GNU `gzip 1.12 -9 -n`: wasm 183,973 B, gc 129,595 B, js 272,235 B, sample WACZ 54,565 B. zlib `gz9`: wasm 184,893 B, gc 128,295 B, js 272,087 B, sample WACZ 54,505 B (zlib wrapper is 12 B smaller than gzip wrapper) | `gzip -9 -n -c <file> \| wc -c`; `python3 -c 'import zlib,sys; d=open(sys.argv[1],"rb").read(); print(len(zlib.compress(d,9)))' <file>` | `docs/*.wasm`, `docs/moon_warc_web.js`, `docs/sample-timemachine.wacz` | Local Linux x86_64, GNU gzip 1.12, Python 3.12 zlib, 2026-12-24 |
| Browser arena parity | 7/7 workloads `BIT_EXACT` | Open [demo](https://xinorigin.github.io/moon-warc/) Tab 8; Node 22+ check | `docs/index.html`, `docs/moon_warc_arena_*.wasm`, `docs/moon_warc_web.js` | Node 22.12.0 (WasmGC); Node 18 only 5/5 wasm-vs-js |
| Remote 206 savings (fresh session) | 88.3% (`zh/guide.html` 6,588/56,112 B), 88.5% (`index.html` 2026-12-04 6,425 B), 88.6% (`index.html` 2026-10-01 6,404 B); binary-heavy target ~2.1% (54,915 B) | `moon run cmd/moon-warc --target native -- inspect docs/sample-timemachine.wacz --json`; `python3 scripts/verify_oracle.py`; browser demo | Synthetic `docs/sample-timemachine.wacz` (56,112 B, 48 KiB incompressible asset) | Fresh session, archive bytes only; excludes HTTP headers/TLS/static assets. Same-session cumulative replay: 86.42% / 84.62% |
| Memory peak | inspect 31.0 MB constant; validate 178.5 MB (4× file 687.7 MB); index 181.0 MB (4× 697.7 MB); warcio check 31.7→32.1 MB; FastWARC scan 25.8→26.2 MB | `python3 scripts/bench_external.py` | `scripts/bench_external.py` | rc3 host, 2026-12-24 |
| Corpus extraction eval | 300 WebMainBench pages: moon-warc F1 0.685 / 1.87 ms/page vs trafilatura 2.4.0 F1 0.810 / 26.16 ms/page (14× faster, recall 0.993, precision 0.582, output 3.99× gold; not a parity claim) | `python3 scripts/corpus_eval.py` | `docs/CORPUS_EVAL.md` | 8-core / 16 GB Linux x86_64, 2026-12-24; trafilatura 2.4.0 |
| WACZ conformance | `wacz validate` exit 0 on `sample.wacz` / `sample-timemachine.wacz`; 24 interop fixtures | `python3 scripts/verify_interop.py` | `fixtures/interop/py-wacz/`, `replayweb/` | 2026-12-24; `wacz==0.6.0` |
| Common Crawl / Internet Archive | 55 CC files (incl. 31.5 MB `full_00156.warc.gz`, 11,668 records, 161 revisits) 0 errors / 0 warnings; IA WARC/0.17 rejected as out of scope | Local validation by MOON-4 (2026-12-24); committed excerpts in `fixtures/interop/commoncrawl/`, `internetarchive/` | Not all vendored; download CC-MAIN segments to reproduce | Local 2026-12-24; moonc rc3 |
| Compliance & package gates | `NOTICE` / `LICENSE` byte parity, 0-import Wasm, `moon package --list` clean | `bash scripts/verify_all.sh` | CI `ubuntu-latest`; `.moonignore` | Local 2026-12-24 |
| Versioning | 19 git tags (`v0.2.0`–`v0.8.6`), 17 GitHub Releases, 20 CHANGELOG versions (`0.1.0`–`0.8.6`); `v0.8.7` entry prepared | `git tag --list \| wc -l`; `gh api repos/XinOrigin/moon-warc/releases --jq length`; `grep -c '^## \[' CHANGELOG.md` | `CHANGELOG.md` | 2026-12-24 |
| Community / adoption | 0 stars / 0 forks at time of writing; 118 mooncakes downloads | GitHub / mooncakes.io | — | 2026-12-24; reported honestly, not a claim of adoption |

## CI runs referenced

- `main` at `8c1a6f3` (after #29–#31): `Check and Test` run [51553627415](https://github.com/XinOrigin/moon-warc/actions/runs/51553627415) — success (3 OS + interop); `pages-build-deployment` run [51553624956](https://github.com/XinOrigin/moon-warc/actions/runs/51553624956) — success. Previous main `d43b4f3`: CI [51549630534](https://github.com/XinOrigin/moon-warc/actions/runs/51549630534), Pages [51549628522](https://github.com/XinOrigin/moon-warc/actions/runs/51549628522) — success.
- PR #27 (`feat/interop-fixtures`, head `6a28d38`): run [51547095487](https://github.com/XinOrigin/moon-warc/actions/runs/51547095487) — 4/4 jobs success (3 OS + interop).
- PR #28 (`feat/interop-compat`, stacked on #27): run [51547607509](https://github.com/XinOrigin/moon-warc/actions/runs/51547607509) — 4/4 jobs success (3 OS + interop); merged as `d43b4f3`.
- PR #36 (`docs/benchmarks-rc3`): run [51556023913](https://github.com/XinOrigin/moon-warc/actions/runs/51556023913) — 4/4 jobs success (3 OS + interop); refreshes `docs/BENCHMARKS.md` with rc3 numbers and adds `scripts/bench_external.py`.
- Older runs (`#48496020547`, `#47279001161`, `#48500292193`) are historical and are not cited as current evidence.

## What is not claimed

- No formal third-party security audit; adversarial testing and fuzzing are best-effort.
- No WACZ publisher signature verification; only data-integrity binding.
- No full FineWeb reproduction, no distributed processing, no Zstd/LZ4/Brotli, no ARC/WARC/0.17.
- No claim that the v0.5.0 CNB throughput baseline holds on current hardware or toolchains.
- No claim that moon-warc is faster than C-backed `warcio` / `FastWARC` on real WARC; on the 31.57 MB CC-MAIN-2025-38 prefix it is slower (see Real-WARC comparison). The 184/180 MiB/s CPython figure is C `zlib`+`hashlib`+minimal loop, not `warcio`. The selling point is pure MoonBit, zero FFI, four-target portability.
- No claim of community adoption beyond the measured stars/forks/downloads.
