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
| Tests pass on 4 targets | 391 tests on main `d43b4f3` | `moon test --warn-list '@a' --target all` | CI `Check and Test` 3 OS; main run [51549630534](https://github.com/XinOrigin/moon-warc/actions/runs/51549630534) on `d43b4f3`; PR #27 run [51547095487](https://github.com/XinOrigin/moon-warc/actions/runs/51547095487) | Local native run 2026-12-24 on main `d43b4f3`: `Total tests: 391, passed: 391` |
| Executable doc-tests | 3 `moonbit check` blocks in `README.mbt.md` | `moon test --target native` | `README.mbt.md` (byte-identical to `README.md`) | Local 2026-12-24 |
| Real-world interop | 24 fixtures + 3 reverse checks, all pass | `python3 scripts/verify_interop.py` | `fixtures/interop/MANIFEST.json`, `docs/INTEROP.md`, CI `interop` job | 2026-12-24; `warcio==1.8.2`, `wacz==0.6.0`, `cdxj-indexer==1.5.0`; Python 3.12.3; moonc rc3 |
| Strict/compat dual-track | `ValidationMode::{Strict,Compat}`, lenient parse; only `PAYLOAD_DIGEST_MATCHES_RAW_CHUNKED` downgraded | `moon test --target native`; `moon run cmd/moon-warc --target native -- validate <file> --compat` | `validate/mode_test.mbt`; fixtures `warcio/example-iana.org-chunked.warc`, `warcio/example-trunc.warc` | 2026-12-24; PR #28 |
| Real-file CLI | `inspect` / `validate` / `index` / `pack` / `verify` / `clean`; `--json`; exit 0/1/2 | `bash scripts/verify_cli.sh` | `docs/sample-cli.warc`, `docs/sample-cli.warc.gz`, `docs/sample-timemachine.wacz`; native & js | Local 2026-12-24; CI `ubuntu-latest` |
| Diagnostic codes | 38 unique codes (35 on main + `PAYLOAD_DIGEST_MATCHES_RAW_CHUNKED`, `TRUNCATED_ARCHIVE`, `PARSE_ERROR` from #28) | `grep -oE '"[A-Z][A-Z0-9_]+"' validate/validate.mbt validate/mode.mbt validate/revisit.mbt \| sort -u` | `validate/` | 2026-12-24 |
| Native microbenchmarks | 10/10 `@bench.T` cases pass | `moon bench --release --target native` | `moon_warc_bench_test.mbt` | Apple M4 `Darwin arm64` v0.8.5 timings (historical); rc3 refresh in [BENCHMARKS.md](BENCHMARKS.md) |
| 92.37 MiB four-target throughput | native 76.26 / wasm-gc 68.42 / js 43.76 / wasm 31.74 MiB/s; CPython 184.19 MiB/s | `python3 scripts/run_benchmarks.py` | `scripts/run_benchmarks.py` | **Historical v0.5.0 baseline**: Tencent Cloud CNB 16 vCPU / 32 GiB, AMD EPYC 9754, Linux x86_64, `moonc v1.0.0-rc1`. Local rc3 spot-check (different hardware, 2026-12-24): native 64.31 / wasm-gc 52.29 / js 15.58 / wasm 29.54 MiB/s, CPython 168.84 MiB/s. Not directly comparable; see BENCHMARKS |
| Dynamic Huffman compression | 118,906 B (73.7%) vs CPython `gzip -6` 118,547 B (73.4%), diff 359 B | `python3 scripts/run_benchmarks.py` | 240-record corpus in `run_benchmarks.py` | CNB 16C32G, v0.5.0, `moonc v1.0.0-rc1` |
| Differential oracle | Passes on native & js | `python3 scripts/verify_oracle.py` | `scripts/verify_oracle.py` | Local 2026-12-24; Python 3.12.3 |
| Browser artifact sizes | WasmGC 326,162 B; Wasm 415,522 B; JS 2,232,689 B | `ls -l docs/moon_warc_arena_gc.wasm docs/moon_warc_arena_wasm.wasm docs/moon_warc_web.js` | `docs/` artifacts; CI 0-import check | Built v0.8.6 with `moonc v0.10.22+124d61d05` |
| gzip sizes | GNU `gzip 1.12 -9 -n`: wasm 183,973 B, gc 129,595 B, js 272,235 B, sample WACZ 54,565 B. zlib `gz9`: wasm 184,893 B, gc 128,295 B, js 272,087 B, sample WACZ 54,505 B (zlib wrapper is 12 B smaller than gzip wrapper) | `gzip -9 -n -c <file> \| wc -c`; `python3 -c 'import zlib,sys; d=open(sys.argv[1],"rb").read(); print(len(zlib.compress(d,9)))' <file>` | `docs/*.wasm`, `docs/moon_warc_web.js`, `docs/sample-timemachine.wacz` | Local Linux x86_64, GNU gzip 1.12, Python 3.12 zlib, 2026-12-24 |
| Browser arena parity | 7/7 workloads `BIT_EXACT` | Open [demo](https://xinorigin.github.io/moon-warc/) Tab 8; Node 22+ check | `docs/index.html`, `docs/moon_warc_arena_*.wasm`, `docs/moon_warc_web.js` | Node 22.12.0 (WasmGC); Node 18 only 5/5 wasm-vs-js |
| Remote 206 savings (fresh session) | 88.3% (`zh/guide.html` 6,588/56,112 B), 88.5% (`index.html` 2026-12-04 6,425 B), 88.6% (`index.html` 2026-10-01 6,404 B); binary-heavy target ~2.1% (54,915 B) | `moon run cmd/moon-warc --target native -- inspect docs/sample-timemachine.wacz --json`; `python3 scripts/verify_oracle.py`; browser demo | Synthetic `docs/sample-timemachine.wacz` (56,112 B, 48 KiB incompressible asset) | Fresh session, archive bytes only; excludes HTTP headers/TLS/static assets. Same-session cumulative replay: 86.42% / 84.62% |
| WACZ conformance | `wacz validate` exit 0 on `sample.wacz` / `sample-timemachine.wacz`; 24 interop fixtures | `python3 scripts/verify_interop.py` | `fixtures/interop/py-wacz/`, `replayweb/` | 2026-12-24; `wacz==0.6.0` |
| Common Crawl / Internet Archive | 55 CC files (incl. 31.5 MB `full_00156.warc.gz`, 11,668 records, 161 revisits) 0 errors / 0 warnings; IA WARC/0.17 rejected as out of scope | Local validation by MOON-4 (2026-12-24); committed excerpts in `fixtures/interop/commoncrawl/`, `internetarchive/` | Not all vendored; download CC-MAIN segments to reproduce | Local 2026-12-24; moonc rc3 |
| Compliance & package gates | `NOTICE` / `LICENSE` byte parity, 0-import Wasm, `moon package --list` clean | `bash scripts/verify_all.sh` | CI `ubuntu-latest`; `.moonignore` | Local 2026-12-24 |
| Versioning | 19 git tags (`v0.2.0`–`v0.8.6`), 17 GitHub Releases, 20 CHANGELOG versions (`0.1.0`–`0.8.6`); `v0.8.7` entry prepared | `git tag --list \| wc -l`; `gh api repos/XinOrigin/moon-warc/releases --jq length`; `grep -c '^## \[' CHANGELOG.md` | `CHANGELOG.md` | 2026-12-24 |
| Community / adoption | 0 stars / 0 forks at time of writing; 118 mooncakes downloads | GitHub / mooncakes.io | — | 2026-12-24; reported honestly, not a claim of adoption |

## CI runs referenced

- `main` at `d43b4f3` (after #23–#28): `Check and Test` run [51549630534](https://github.com/XinOrigin/moon-warc/actions/runs/51549630534) — success (3 OS + interop); `pages-build-deployment` run [51549628522](https://github.com/XinOrigin/moon-warc/actions/runs/51549628522) — success. Previous main `2300eb6`: CI [51548701886](https://github.com/XinOrigin/moon-warc/actions/runs/51548701886), Pages [51548699964](https://github.com/XinOrigin/moon-warc/actions/runs/51548699964) — success.
- PR #27 (`feat/interop-fixtures`, head `6a28d38`): run [51547095487](https://github.com/XinOrigin/moon-warc/actions/runs/51547095487) — 4/4 jobs success (3 OS + interop).
- PR #28 (`feat/interop-compat`, stacked on #27): run [51547607509](https://github.com/XinOrigin/moon-warc/actions/runs/51547607509) — 4/4 jobs success (3 OS + interop); merged as `d43b4f3`.
- Older runs (`#48496020547`, `#47279001161`, `#48500292193`) are historical and are not cited as current evidence.

## What is not claimed

- No formal third-party security audit; adversarial testing and fuzzing are best-effort.
- No WACZ publisher signature verification; only data-integrity binding.
- No full FineWeb reproduction, no distributed processing, no Zstd/LZ4/Brotli, no ARC/WARC/0.17.
- No claim that the v0.5.0 CNB throughput baseline holds on current hardware or toolchains.
- No claim of community adoption beyond the measured stars/forks/downloads.
