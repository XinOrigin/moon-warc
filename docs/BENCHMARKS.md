# Multi-Target Throughput & External Baseline Benchmarks (`v0.9.0`, rc3)

On **2026-12-26**, the four-target pipeline and 10 native microbenchmarks ran on **`494d00b`** (the local `origin/main` snapshot at measurement time). Native reached **83.04 MiB/s** steady and JavaScript reached **34.02 MiB/s** on Node.js 24. All 10 native cases passed the regression gate.

**External comparison skipped.** Python lacked both `warcio` and `fastwarc`, so the real-WARC comparison, peak RSS, compression tests, per-package benchmarks and stage profile below retain the **2026-12-24** results from `8c1a6f3`. The synthetic CPython comparison ran as part of the four-target script.

## Environment & Toolchain

- **2026-12-26 (UTC+08)** · `494d00b61d2a4e77d53c99e97f5efad01c7169c8` · AMD EPYC 9K65 192-Core Processor, 8 CPUs available to the process, 16 GiB RAM, `Linux 5.4.241-1-tlinux4-0025.20 x86_64`.
- **Toolchain** · `moon 0.1.20261218`, `moonc v1.0.0-rc3+59b6157b9`, `moonrun 0.1.20261218`, Node.js `v24.24.0`, CPython `3.12.3` (`zlib 1.3`).
- **Load** · Each pair below gives the one-minute load average at the start and end of the command on a shared host. Timing differences across runs can reflect contention.
- **Historical rc3 host (2026-12-24, `8c1a6f3`, v0.8.6)** · Tencent Cloud device `ede0b852942c`, `AMD EPYC 9K65 192-Core Processor` (8 vCPU allocated), 16 GiB RAM, `Linux 5.4.241-1-tlinux4-0025.20 x86_64`. Toolchain: `moon 0.1.20261218` / `moonc v1.0.0-rc3+59b6157b9` / `moonrun 0.1.20261218`, Python `3.12.3` (`zlib 1.3`), Node.js `v18.19.1`, GNU `gzip 1.12`, `warcio 1.8.2`, `FastWARC 2.1.0`. CI on measurement commit `8c1a6f3`: [Run `51553627415`](https://github.com/XinOrigin/moon-warc/actions/runs/51553627415) (success, 3 OS × 4 targets), Pages [Run `51553624956`](https://github.com/XinOrigin/moon-warc/actions/runs/51553624956) (success). Final v0.8.8 main `309858d`: CI [Run `51627342805`](https://github.com/XinOrigin/moon-warc/actions/runs/51627342805), Pages [Run `51627340114`](https://github.com/XinOrigin/moon-warc/actions/runs/51627340114) (both success). v0.9.0 release-prep base main `a1ed1d3`: CI [Run `51760391318`](https://github.com/XinOrigin/moon-warc/actions/runs/51760391318) (5/5 success: 3 OS + interop + mcp).
- **Historical baseline (`v0.5.0`)**: Tencent Cloud CNB `16 vCPU / 32 GiB RAM` (`AMD EPYC 9754`, `Linux 5.4 x86_64`), `moon 0.1.20261126` / `moonc v1.0.0-rc1+3c0520448` / `moonrun 0.1.20261126`, Node.js `v22.20.0`, Python `3.12.3`. Kept for reference only; not directly comparable to the rc3 host.
- **Harnesses**: [`scripts/run_benchmarks.py`](../scripts/run_benchmarks.py) (4-target 92.37 MiB pipeline + CPython raw baseline), native [`moon_warc_bench_test.mbt`](../moon_warc_bench_test.mbt) (`moon bench --release --target native`), and [`scripts/bench_external.py`](../scripts/bench_external.py) (real-WARC comparison vs warcio/FastWARC, peak RSS via `os.wait4`, compression ratio, stage breakdown, per-package microbenchmarks). `bench_external.py` materializes its temporary MoonBit probe packages (`_bench_ext_probe`, `_bench_ext_micro`) and removes them on exit.

## Workload Definition (`92.37 MiB` Verified Pipeline)

Each `run_benchmarks.py` run constructs a 240-record ISO 28500 digest-bearing corpus (`161,420 B` plain WARC/1.1 with `WARC-Block-Digest` and de-chunked `WARC-Payload-Digest`; **`118,906 B`** multi-member Dynamic-Huffman `.warc.gz` compressed by `moon-warc`) and executes **150 full iterations**:
1. **Plain WARC zero-copy parse (`parse_archive`)**: `24,213,000` bytes (`23.09 MiB`)
2. **Pure-MoonBit FIPS 180-4 SHA-256 (`@digest.sha256`)**: `24,213,000` bytes (`23.09 MiB`)
3. **Multi-member `.warc.gz` batch decode (`parse_archive_gz`)**: `17,835,900` compressed bytes -> `24,213,000` uncompressed bytes (`23.09 MiB`)
4. **Constant-member-RAM `.warc.gz` streaming scan (`scan_archive_gz` + `InflateScratch`)**: `17,835,900` compressed bytes -> `24,213,000` uncompressed bytes (`23.09 MiB`)
5. **150 `String::lexical_compare` CDXJ index rebuilds (`build_cdxj_index`) + 7,500 exact binary-search lookups (`lookup_exact`)**

Total uncompressed/verified stream data processed per target run: **`92.37 MiB`** (`96,852,000` bytes).

## Measured 4-Target Results (`rc3`, `494d00b`, 2026-12-26, load avg `0.01 -> 2.91`)

All four targets processed `96,852,000 B` (`92.37 MiB`) and returned `7,500` CDXJ hits. For each target the script warms up the 0- and 150-iteration workloads separately, then takes the minimum of three runs for each. Steady time subtracts the 0-iteration baseline (startup and corpus construction) from the 150-iteration wall time. The script calculates rates before rounding. CPython times the loop once, after corpus construction.

| Target | Wall (s) | Baseline (s) | Steady (s) | Wall (MiB/s) | Steady (MiB/s) |
| --- | ---: | ---: | ---: | ---: | ---: |
| `native` | `1.143` | `0.031` | `1.112` | `80.81` | **`83.04`** |
| `js` (Node.js `v24.24.0`) | `2.837` | `0.122` | `2.715` | `32.56` | **`34.02`** |
| `wasm-gc` | `1.834` | `0.054` | `1.781` | `50.35` | **`51.87`** |
| `wasm` | `2.601` | `0.070` | `2.531` | `35.51` | **`36.50`** |
| CPython `python3-c-ext` | `0.598` | — | — | `154.56` | — |

JS steady throughput was **1.99×** the `17.12 MiB/s` measured with Node.js `v18.19.1` on `8c1a6f3`. Wall throughput rose from `16.41` to `32.56 MiB/s`, and the zero-iteration baseline fell from `0.232` to `0.122 s`. The commit and host load also changed, so these runs cannot isolate the effect of Node.js 24.

### Historical throughput (`8c1a6f3`, 2026-12-24, load avg `3.05 -> 3.44`)

| Implementation / Target | Wall (s) | Baseline (s) | Steady (s) | Pipeline Processed | Wall Throughput | Steady Throughput | Historical `v0.5.0` CNB (wall / steady) |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| **CPython `python3-c-ext`** (`zlib` + `hashlib` C ext + hand-rolled SURT/bisect) | `0.513 s` | — | `0.513 s` | `92.37 MiB` | `180.18 MiB/s` | `180.18 MiB/s` | `184.19 MiB/s` |
| **`moon-warc native`** (Pure MoonBit, zero C FFI) | `1.512 s` | `0.026 s` | `1.486 s` | `92.37 MiB` | **`61.09 MiB/s`** | **`62.16 MiB/s`** | `74.77 / 76.26 MiB/s` |
| **`moon-warc wasm-gc`** (Pure MoonBit -> WasmGC) | `1.630 s` | `0.052 s` | `1.578 s` | `92.37 MiB` | **`56.66 MiB/s`** | **`58.52 MiB/s`** | `66.31 / 68.42 MiB/s` |
| **`moon-warc js`** (Pure MoonBit -> JS, Node `v18.19.1`) | `5.628 s` | `0.232 s` | `5.397 s` | `92.37 MiB` | **`16.41 MiB/s`** | **`17.12 MiB/s`** | `41.67 / 43.76 MiB/s` |
| **`moon-warc wasm`** (Pure MoonBit -> Wasm32) | `3.362 s` | `0.061 s` | `3.301 s` | `92.37 MiB` | **`27.48 MiB/s`** | **`27.98 MiB/s`** | `31.11 / 31.74 MiB/s` |

The `v0.5.0` CNB run used Node.js `v22.20.0` with a `0.106 s` JS baseline. The different hosts and runtimes limit comparisons across these snapshots.

## Native `@bench.T` Microbenchmarks (10 Cases, `rc3`, `494d00b`, 2026-12-26)

[`moon_warc_bench_test.mbt`](../moon_warc_bench_test.mbt) defines **10** `@bench.T` microbenchmarks covering `sample_archive_bytes()` (`3,188 B`, 6 ISO 28500 records / 6 `.warc.gz` members), FineWeb-inspired AI corpus cleaning & SimHash/MinHash deduplication (`sample_corpus_warc_bytes()`), Sans-IO HTTP `206 Range` remote `.wacz` replay (padded with a 32 KiB LCG binary asset at `tail_bytes=2048L`), and single-pass `export_cdx11` + single-HTTP-parse `export_jsonl`.

The first four columns come from `moon bench --release --target native` (load avg `2.91 -> 4.06`, 10/10 passed). The last column shows the first independent run by [`check_bench.py`](../tools/gates/check_bench.py) (load avg `3.44 -> 2.90`).

| Benchmark case | Mean ± σ | Range (min … max) | Sample size | Gate mean |
| --- | ---: | ---: | ---: | ---: |
| `bench: parse_archive plain WARC/1.1` | **`21.55 µs`** ± `489.09 ns` | `21.13 µs … 22.60 µs` | `10 × 4,726` | `21.01 µs` |
| `bench: encode_archive_gz + parse_archive_gz (Dynamic Huffman)` | **`169.48 µs`** ± `21.33 µs` | `154.44 µs … 204.68 µs` | `10 × 645` | `155.24 µs` |
| `bench: scan_archive_gz streaming` | **`53.92 µs`** ± `1.25 µs` | `53.12 µs … 56.81 µs` | `10 × 1,803` | `54.71 µs` |
| `bench: sha256 FIPS 180-4 digest` | **`13.32 µs`** ± `1.19 µs` | `12.36 µs … 15.81 µs` | `10 × 8,011` | `12.56 µs` |
| `bench: build_cdxj_index + lookup_closest` | **`11.44 µs`** ± `37.19 ns` | `11.41 µs … 11.54 µs` | `10 × 7,669` | `11.82 µs` |
| `bench: WarcGzReader incremental 64B chunked streaming` | **`158.97 µs`** ± `452.59 ns` | `158.52 µs … 159.74 µs` | `10 × 629` | `162.70 µs` |
| `bench: package_wacz + verify_wacz (PKWARE STORE + Range)` | **`117.56 µs`** ± `22.13 µs` | `102.06 µs … 161.35 µs` | `10 × 912` | `102.34 µs` |
| `bench: build_corpus + SimHash/MinHash dedup (FineWeb-inspired pipeline)` | **`729.43 µs`** ± `12.73 µs` | `714.37 µs … 747.67 µs` | `10 × 131` | `746.62 µs` |
| `bench: simulate_remote_wacz_replay (HTTP 206 Range Time Machine)` | **`74.97 µs`** ± `2.90 µs` | `73.84 µs … 83.19 µs` | `10 × 1,324` | `76.98 µs` |
| `bench: export_cdx11 + export_jsonl (single-pass)` | **`39.25 µs`** ± `1.09 µs` | `38.70 µs … 42.30 µs` | `10 × 2,560` | `39.64 µs` |

**Gate passed (10/10).** Each gate mean was within `4.00×` its entry in the `benchmarks` map in [`bench_baseline.json`](../tools/gates/bench_baseline.json). Corpus construction and deduplication reached `2.23×` its baseline. Incremental `WarcGzReader` reached `2.18×`. The gate baseline remains unchanged.

### Historical native microbenchmarks (`8c1a6f3`, 2026-12-24, load avg `2.91 -> 2.69`, 10/10 passed)

| Benchmark Case | rc3 Mean ± σ | rc3 Range (Min … Max) | Sample Size | Historical `v0.5.0` CNB (original 5 cases) |
| --- | ---: | ---: | ---: | ---: |
| `bench: parse_archive plain WARC/1.1` | **`12.25 µs`** ± `0.13 µs` | `12.15 µs … 12.59 µs` | `10 × 8,263` | `10.65 µs ± 17.27 ns` (`10 × 9,380`) |
| `bench: encode_archive_gz + parse_archive_gz (Dynamic Huffman)` | **`169.55 µs`** ± `2.17 µs` | `167.53 µs … 173.18 µs` | `10 × 590` | `139.98 µs ± 165.49 ns` (`10 × 709`) |
| `bench: scan_archive_gz streaming` | **`81.61 µs`** ± `0.71 µs` | `80.90 µs … 83.12 µs` | `10 × 1,241` | `64.05 µs ± 146.46 ns` (`10 × 1,566`) |
| `bench: sha256 FIPS 180-4 digest` | **`14.03 µs`** ± `0.27 µs` | `13.74 µs … 14.39 µs` | `10 × 6,770` | `13.36 µs ± 6.34 ns` (`10 × 7,468`) |
| `bench: build_cdxj_index + lookup_closest` | **`8.42 µs`** ± `2.00 µs` | `7.03 µs … 12.21 µs` | `10 × 14,124` | `5.65 µs ± 9.59 ns` (`10 × 17,785`) |
| `bench: WarcGzReader incremental 64B chunked streaming` | **`69.66 µs`** ± `0.42 µs` | `69.13 µs … 70.29 µs` | `10 × 1,445` | *Added in `v0.6.0`* |
| `bench: package_wacz + verify_wacz (PKWARE STORE + Range)` | **`122.72 µs`** ± `9.42 µs` | `113.94 µs … 139.02 µs` | `10 × 821` | *Added in `v0.6.0`* |
| `bench: build_corpus + SimHash/MinHash dedup (FineWeb-inspired pipeline)` | **`314.19 µs`** ± `6.97 µs` | `306.81 µs … 326.84 µs` | `10 × 310` | *Added in `v0.7.0`* |
| `bench: simulate_remote_wacz_replay (HTTP 206 Range Time Machine)` | **`56.70 µs`** ± `0.86 µs` | `55.80 µs … 58.39 µs` | `10 × 1,785` | *Added in `v0.7.0`* |
| `bench: export_cdx11 + export_jsonl (single-pass)` | **`26.44 µs`** ± `0.06 µs` | `26.36 µs … 26.54 µs` | `10 × 3,731` | *Added in `v0.8.0`* |

The 2026-12-24 rc3 measurements superseded the `v0.8.5` Apple M4 (`moonc v0.10.22`) timings. The table uses the cleanest of three shared-host runs on `d43b4f3`/`8c1a6f3`. Across those runs, the means ranged from `12.25–16.27 µs` for `parse_archive`, `169.55–274.06 µs` for `encode_archive_gz + parse_archive_gz` and `26.44–47.03 µs` for `export_cdx11 + export_jsonl`.

## Historical external benchmarks (`8c1a6f3`, 2026-12-24)

All results in E03–E07 and E10 come from the previous [`bench_external.py`](../scripts/bench_external.py) run with `warcio 1.8.2` and `FastWARC 2.1.0`.

### Real-World WARC External Baselines (`E03`/`E04`/`E05`)

**Workload**: a `31,570,000 B` prefix of the Common Crawl segment `CC-MAIN-20250911014741-20250911044741-00156.warc.gz` (CC-MAIN-2025-38), SHA-256 `fee4856d4ac4ecfaa781d9659e6e7f18674045fd88deb3eb43d9e7ab2f15d106`. It contains **11,668 records** (`1 warcinfo`, `3,889 request`, `3,889 metadata`, `3,728 response`, `161 revisit`), `140,436,981` payload bytes, and `146,738,654` uncompressed member bytes. The prefix ends at a record boundary; `moon-warc validate --strict` reports `valid=true`, `0` errors, `0` warnings.

**Method**: same file, same host (`8c1a6f3`, 2026-12-24, load avg `2.69 -> 3.06`), min of 3 runs per command. Wall/CPU/peak-RSS come from `os.wait4` rusage via a tiny `python3 -S` helper using `os.posix_spawnp` (the parent Python process is excluded from the measured child rusage; the helper itself is a minimal `python3 -S` process). `warcio 1.8.2` and `FastWARC 2.1.0` were installed with `pip3 install --user`.

| Tool / command | What it does | Wall min (s) | CPU min (s) | Peak RSS (MiB) | Output / notes |
| --- | --- | ---: | ---: | ---: | --- |
| `moon-warc inspect --json` | stream parse, count types/offsets | `1.066` | `1.064` | `31.0` | `11,668` records; `131.2 MiB/s` uncompressed (`29.6 MB/s` compressed) |
| `moon-warc validate --json` (strict) | parse + block/payload digests + HTTP + structure + revisit | `2.307` | `2.304` | `178.5` | `valid=true`, `0` errors, `0` warnings; `60.7 MiB/s` uncompressed |
| `moon-warc index -o` (CDXJ) | parse + CDXJ for response/revisit | `1.126` | `1.122` | `181.0` | `3,889` CDXJ entries |
| `warcio check` | C `zlib` + `hashlib` block/payload digest check | `1.071` | `1.070` | `31.7` | exit `0`, `0` failures; `130.7 MiB/s` uncompressed |
| `warcio index -o` | JSON lines for all records | `0.678` | `0.677` | `31.9` | `11,668` JSON lines (all record types) |
| `warcio` `ArchiveIterator` + content read | scan + read payload | `0.751` | `0.750` | `29.9` | `11,668` records; `186.5 MiB/s` uncompressed |
| `FastWARC` `ArchiveIterator` scan | C++ `zlib` scan + read payload | `0.209` | `0.209` | `25.8` | `11,668` records; `668.6 MiB/s` uncompressed (`150.8 MB/s` compressed) |
| `FastWARC` `verify_digests=True` | block-digest filter (valid only) | `0.299` | `0.298` | `32.5` | `3,889` records (all block-digest carriers: 3,728 response + 161 revisit) |
| `FastWARC` `has_valid_payload_digest` | payload-digest filter (valid only) | `0.303` | `0.301` | `33.0` | `3,728` responses (all payload digests valid) |
| `FastWARC` `parse_http=True` | HTTP parse + read payload | `0.217` | `0.216` | `24.5` | `11,668` records |

Throughput denominators: `MiB/s` values use uncompressed member bytes (`146,738,654 B`) unless labeled plain; `MB/s` values are decimal (`10^6 B/s`) over the `31,570,000 B` compressed file. Using payload bytes (`140,436,981 B`) instead would give ~4.3% lower uncompressed `MiB/s` (e.g., `inspect` `125.6 MiB/s`, `validate` `58.1 MiB/s`).

Caveats (semantics differ):
- `warcio check` verifies block and payload digests for records that carry them (3,889 block / 3,728 payload); `warcio` does not verify revisit payload digests (`digest_checker.passed is None` for revisit).
- `FastWARC`'s `verify_digests` / `has_valid_payload_digest` are **filters** that skip records with missing or invalid digests; the counts match every block-digest and payload-digest carrier in the file, so all digests are valid. `FastWARC` is C++ with `zlib`; `warcio` is Python with C `zlib`/`hashlib`; `moon-warc` is pure MoonBit with zero C FFI.
- `warcio index` emits all 11,668 records; `moon-warc index` emits 3,889 response/revisit CDXJ entries — the outputs are not identical.
- On this file, `moon-warc validate` is **2.15× slower** than `warcio check` (`2.307 s` vs `1.071 s`) and **7.7× slower** than the FastWARC block-digest pass (`0.299 s`); `moon-warc inspect` is **1.42× slower** than `warcio` scan (`1.066 s` vs `0.751 s`) and **5.1× slower** than FastWARC scan (`0.209 s`). `moon-warc` is not faster than C-backed tools; its differentiator is pure-MoonBit portability across `native`/`wasm-gc`/`js`/`wasm`.

### Peak-RSS Scaling (`E05`)

The same WARC was concatenated 4× (`126,280,000 B`) as a synthetic memory-scaling test (strict validation flags `DUPLICATE_RECORD_ID` on the repeated copies, as expected):

| Tool | 1× RSS (MiB) | 4× RSS (MiB) | Scaling | 4× exit code |
| --- | ---: | ---: | --- | ---: |
| `moon-warc inspect` | `31.0` | `31.0` | constant | `0` |
| `moon-warc validate` | `178.5` | `687.7` | linear (~3.85×) | `1` (`DUPLICATE_RECORD_ID`, expected) |
| `moon-warc index` | `181.0` | `697.7` | linear (~3.85×) | `0` |
| `warcio check` | `31.7` | `32.1` | constant | `0` |
| `FastWARC` scan | `25.8` | `26.2` | constant | `0` |

`moon-warc inspect` streams with constant memory (~31 MiB, independent of file size), but the `8c1a6f3` CLI `validate` and `index` commands collect every record into an `Array[@codec.WarcRecord]` before processing, so their peak RSS grows linearly with the archive (`178.5 MiB` is ~5.9× the `31.57 MB` compressed file, ~1.28× the `146.74 MB` uncompressed member bytes, and ~1.33× the `140.44 MB` payload bytes). This is the second optimization candidate below.

### Compression Ratio (`E06`)

Measured with the temporary MoonBit probe (`encode_archive_gz` at levels 1/6/9) vs CPython `gzip.compress(record_bytes, compresslevel=L, mtime=0)` per record (same per-record multi-member layout), plus single-member CPython gzip for reference:

| Corpus | Plain (B) | moon-warc L1 | moon-warc L6 | moon-warc L9 | CPython gzip L1 | CPython gzip L6 | CPython gzip L9 |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| Synthetic 240-record corpus | `161,420` | `136,056` (`84.3%`) | `118,906` (`73.7%`) | `118,906` (`73.7%`) | `119,822` (`74.2%`) | `118,547` (`73.4%`) | `118,547` (`73.4%`) |
| Real 400-record subset | `1,039,511` | `438,678` (`42.2%`) | `376,424` (`36.2%`) | `376,424` (`36.2%`) | `400,150` (`38.5%`) | `372,531` (`35.8%`) | `370,033` (`35.6%`) |

- CPython single-member gzip on the real subset: L1 `251,574 B` (`24.2%`), L6 `214,453 B` (`20.6%`), L9 `211,159 B` (`20.3%`). Single-member gzip shares the 32 KiB dictionary across records; `moon-warc` emits one gzip member per record (required for CDXJ/WACZ range reads), so the per-record comparison is the fair one.
- `moon-warc` L6 vs CPython per-record L6: `+359 B` (`+0.30%`) on the synthetic corpus, `+3,893 B` (`+1.04%`) on the real subset; vs CPython L9: `+1.73%` on the real subset.
- `moon-warc` L1 uses Fixed Huffman (`BTYPE=1`) and is `+13.5%` (synthetic) / `+9.6%` (real) larger than CPython L1. `moon-warc` L9 currently equals L6 (no extra search at level 9).
- Encode time on the real 400-record subset (`1.04 MB` plain): L1 `25.6 ms`, L6 `30.2 ms`, L9 `29.6 ms` (~33–39 MiB/s input).

### Per-Package Microbenchmarks (`E07`)

Temporary package `_bench_ext_micro` (materialized by `scripts/bench_external.py`), `moon bench --release --target native -p _bench_ext_micro`, 8/8 pass. Inputs: HTML `48,522 B` (`47.4 KiB`), text `18,850 B` (`18.4 KiB`). Table is the cleanest single run (load avg `2.96 -> 5.11`; best-of-3 runs):

| Case | Input | Mean ± σ | Range (Min … Max) | Sample | Derived throughput |
| --- | ---: | ---: | ---: | ---: | ---: |
| `gzip inflate` (`@gzip.decompress`) | `48,522 B` HTML | `185.46 µs` ± `2.88 µs` | `182.99 µs … 191.11 µs` | `10 × 542` | `249.5 MiB/s` output |
| `gzip deflate` (`@gzip.compress`, level 6) | `48,522 B` HTML | `277.88 µs` ± `1.42 µs` | `276.13 µs … 279.81 µs` | `10 × 361` | `166.5 MiB/s` input |
| `sha256` (`@digest.sha256`) | `48,522 B` | `275.48 µs` ± `50.94 µs` | `203.22 µs … 314.23 µs` | `10 × 493` | `168–228 MiB/s` (min `203.22 µs` → `227.7 MiB/s`) |
| `sha1` (`@digest.sha1`) | `48,522 B` | `176.74 µs` ± `1.56 µs` | `175.00 µs … 179.51 µs` | `10 × 558` | `261.8 MiB/s` |
| `md5` (`@digest.md5`) | `48,522 B` | `134.02 µs` ± `6.40 µs` | `127.89 µs … 144.41 µs` | `10 × 683` | `345.2 MiB/s` |
| `corpus extract_html_text` | `48,522 B` HTML | `434.21 µs` ± `1.88 µs` | `431.83 µs … 437.12 µs` | `10 × 229` | `106.6 MiB/s` |
| `corpus simhash64` | `18,850 B` text | `335.61 µs` ± `0.68 µs` | `335.19 µs … 337.48 µs` | `10 × 241` | `53.6 MiB/s` |
| `corpus minhash_signature` | `18,850 B` text | `370.25 µs` ± `11.68 µs` | `362.45 µs … 392.59 µs` | `10 × 276` | `48.6 MiB/s` |

The `sha256` mean was inflated by a contention spike; its minimum (`203.22 µs`) is consistent across runs (`202.6–204.3 µs`), i.e. ~`228 MiB/s` uncontended.

### Stage Breakdown & Optimization Candidates (`E10`)

Temporary probe `stats` on the real WARC (`8c1a6f3`, min of 3 runs, load avg `12.17 -> 5.91`). `MB/s` is decimal (`10^6 B/s`) for compressed bytes; `MiB/s` is binary (`2^20 B/s`) for uncompressed/plain bytes:

| Stage | Min (ms) | Bytes | Derived |
| --- | ---: | ---: | ---: |
| `read_file` | `14.02` | `31,570,000` | `2.15 GiB/s` |
| `parse_archive_gz` (full parse to records) | `1,436.44` | `31,570,000` compressed / `146,738,654` uncompressed | `21.98 MB/s` compressed / `97.4 MiB/s` uncompressed |
| `scan_archive_gz` (streaming scan) | `1,344.47` | `31,570,000` compressed | `23.48 MB/s` compressed |
| `validate_archive` (on parsed records) | `1,135.91` | `147,590,080` plain | `123.9 MiB/s` plain |
| `build_cdxj_index` | `43.82` | `11,668` records | `3,889` entries |
| `gzip_decompress_members` | `1,365.38` | `146,738,654` uncompressed | `102.5 MiB/s` |
| `gzip_scan_members` | `1,292.23` | `146,738,654` uncompressed | `108.3 MiB/s` |
| `encode_archive_plain` (`auto_digest=true`) | `1,549.24` | `147,590,080` plain | `90.9 MiB/s` |
| `sha1_plain` | `557.55` | `147,590,080` plain | `252.4 MiB/s` |
| `sha256_plain` | `632.79` | `147,590,080` plain | `222.4 MiB/s` |
| `parse_archive_plain` | `70.64` | `147,590,080` plain | `1,992 MiB/s` |

Reading:
- **Inflate dominates**: `gzip_scan_members` (`1,292 ms`) / `gzip_decompress_members` (`1,365 ms`) account for **~90–95%** of `parse_archive_gz` (`1,436 ms`); WARC header parsing is only ~`71 ms` (`parse_archive_plain` on 147.6 MB). `validate_archive` (`1,136 ms`) is roughly SHA-1 (`558 ms`, 49%) + HTTP/chunked/structure/revisit checks (~`578 ms`, 51%). `build_cdxj_index` is `44 ms`.
- **Candidate 1 — inflate fast path (highest leverage)**: in `gzip/inflate.mbt`, `decode_huffman` refills the bit buffer one byte at a time (`while br.bit_cnt <= 23 && br.byte_pos < data_len`), returns `Result[Int32, GzipError]` per symbol, and `inflate_huffman_block` calls `out.push_byte` / `out.copy_match` per symbol (each checks capacity and returns `Result`). A zlib-style `inflate_fast` loop with 32-bit bulk bit refill, local `bit_buf/bit_cnt/byte_pos/out_len` state, direct `FixedArray[Byte]` writes, and one capacity check per block would target the ~90–95% inflate share. Inflate on `8c1a6f3` measured ~`102–108 MiB/s` output vs C `zlib` ~`400+ MiB/s`; a 2×+ inflate gain would lift `parse_archive_gz`, `scan_archive_gz`, `validate`, `index`, and the CLI proportionally. Must preserve RFC 1951 validation (invalid codes, distance checks, output limits) and the existing fuzz/property suites.
- **Candidate 2 — streaming CLI `validate` / `index` (constant memory)**: `cmd_validate` and `cmd_index` push every record into `Array[@codec.WarcRecord]` (`scan_warc_stream(path, format, fn(rec) { records.push(rec) })`), so peak RSS is `178.5 MiB` / `181.0 MiB` on the 31.57 MB file and `687.7 MiB` / `697.7 MiB` on the 126 MB 4× file, vs `31.0 MiB` for streaming `inspect`. Making `validate` and `index` incremental (validate per record with an incremental revisit digest index; append `@cdxj.from_record` entries) would keep peak RSS ~`31 MiB` and improve cache locality. Secondary throughput note: SHA-1/SHA-256 `update` copies byte-by-byte into a 64-byte block and `compress_block` branches per round in an 80-round loop; bulk block processing + four unrolled 20-round loops could improve the `252` / `222 MiB/s` digest throughput (SHA-1 is ~49% of `validate_archive`).
- No library or CLI code was changed in this benchmark PR; these are profile-backed candidates for a follow-up.

## Interpreting the throughput comparison

The synthetic pipeline times 150 iterations over 240 records. CPython uses C `zlib` and `hashlib` with a minimal WARC/SURT/CDXJ loop. Native uses the pure MoonBit library. On `494d00b`, CPython's `154.56 MiB/s` was **1.86×** native's steady `83.04 MiB/s`.

The historical **76 vs 184 MiB/s** comparison came from the `v0.5.0` CNB run (`76.26` native steady and `184.19 MiB/s` CPython, about `2.4×`). On `8c1a6f3`, the same figures were `62.16` and `180.18 MiB/s` (about `2.9×`).

The real-WARC results measure different operations. On `8c1a6f3`, `moon-warc validate` took `2.307 s`, `warcio check` took `1.071 s` and the FastWARC block-digest pass took `0.299 s`. The historical external tables detail which records and digests each command checks.

## Dynamic Huffman (`BTYPE=2`) Compression Ratio (`v0.4.0` -> `v0.5.0` -> rc3)

On the 240-record multi-member `.warc.gz` corpus (`161,420 B` uncompressed containing ~116 B high-entropy Base32 SHA-256 headers per record):
- **`v0.4.0` Fixed Huffman (`BTYPE=1`)**: `136,056 B` (`84.3%` of raw size)
- **`v0.5.0` / rc3 Dynamic Huffman (`BTYPE=2`, zero-alloc `DeflateScratch`)**: **`118,906 B`** (**`73.7%`** of raw size — saves `17,150 B` / `12.6%`)
- **CPython `gzip.compress(..., compresslevel=6)`**: **`118,547 B`** (**`73.4%`** of raw size — `moon-warc` is within **`359 B` (`0.3%`)** of C `zlib`)

At `level >= 6`, `deflate_raw` builds length-limited canonical Huffman trees (`compute_code_lengths_into` via Van Leeuwen two-queue merge + Kraft `<= 15`/`<= 7` clamping inside pre-allocated `DeflateScratch`), compares exact bit costs of Dynamic (`BTYPE=2`), Fixed (`BTYPE=1`), and Stored (`BTYPE=0`), and runs `BitWriter` once for the smallest representation.

## Browser 3-Backend Live Performance Arena (`v0.8.0`: `WasmGC` vs `Wasm 1.0` vs `JS`)

Starting in `v0.8.0`, [`docs/index.html`](index.html) Tab 8 embeds an interactive, 100% client-side **3-Backend Live Performance Arena** built by [`scripts/build_web_demo.py`](../scripts/build_web_demo.py) (zero `innerHTML`):
- **3 Live MoonBit Compilation Artifacts**: Zero-import [`docs/moon_warc_arena_gc.wasm`](moon_warc_arena_gc.wasm) (`--target wasm-gc --release`) and [`docs/moon_warc_arena_wasm.wasm`](moon_warc_arena_wasm.wasm) (`--target wasm --release`) race head-to-head against [`docs/moon_warc_web.js`](moon_warc_web.js) (`--target js --release`) directly in the visitor's browser.
- **Workloads & Provenance**: Runs 5 canonical protocol workloads plus arbitrary custom dragged files, reporting compiled binary sizes side-by-side (raw `347,262 B` WasmGC / `373,370 B` Wasm 1.0 / `2,306,347 B` JS; raw JS/WasmGC `6.641×`; `gzip -9` transfer ratio `2.092×` under GNU `gzip 1.12 -9 -n` `292,095 B` / `139,623 B`, or `2.089×` under `zlib` gz9 `291,907 B` / `139,731 B`; `zlib` differs by `68–438 B` depending on file: larger for Wasm, smaller for JS/WACZ), live `µs/iter` and `MiB/s` comparison bars, and participating-backend output checksum consistency across the tested workloads. Built at `v0.8.8` with `moonc v1.0.0-rc3+59b6157b9` and verbatim 157-line `core/NOTICE` (`SHA-256 a20a618afc132a32e340f567fc2fb4296cfbefda7284422b6085afcd394e478d`): `docs/moon_warc_arena_gc.wasm` (`bb48dda699758cbcdd5c92451c6b64cba0b07ba9b249f9a29c8c5c6d7e228063`), `docs/moon_warc_arena_wasm.wasm` (`e8cadc0f95a42254fae25e65f25e5295419c771cbf00f412b46c50bb5c5748db`), `docs/moon_warc_web.js` (`1091c8b03022b7c575d62b6156cd7644d90f006bc6c7f9702716c2b81d842bff`), and synthetic fixture `docs/sample-timemachine.wacz` (`94ae42583c52aa420d23da0a434a34ad4bdbab1942cff7e20fbf6e595c2eaf1e`; raw `56,113 B`, GNU `gzip -9 -n` `54,565 B`, `zlib` gz9 `54,497 B`).
- **`v0.8.0` Zero-Redundant-Copy Hot-Path Improvements**: Alongside the Arena, `v0.8.0` cuts `verify_wacz` peak RAM from 2×–4× to ~1× on `STORE` archives via `ZipArchive` zero-copy `BytesView` (`extract_view` / `read_range_view`), reuses inner `WarcReader` buffers across `.warc.gz` members via `WarcReader::reset(base_offset~)`, and switches `export_cdx11` / `export_jsonl` to single-pass / single-HTTP-parse single-`StringBuilder` execution.
- **Remote 206 savings**: `88.3%–88.6%` is a **fresh-session single-snapshot** measurement on synthetic HTML inside the `56,113 B` fixture (same-session cumulative: `86.42%` / `84.61%`; binary-heavy target: ~`2.1%`).

## MoonBit Ecosystem Comparison (`mooncakes.io` Baseline)

| Capability | `xiaojing012/moon-warc@0.1.0` (`docs/limitations.md`) | `XinOrigin/moon_warc@0.9.0` (this project) |
| --- | --- | --- |
| ISO 28500 WARC 1.0 & 1.1 Streaming (`Sans-IO`) | WARC/1.1 streaming R/W, index, validation, segmentation | WARC/1.0 & WARC/1.1, strict RFC 7230 field-name & CRLF checks, `Int64` > 2 GiB synthetic offsets, `ReaderLimits` (2 GiB `sticky_err` overflow guard & `WarcReader::reset` reuse), `scan_archive` |
| Pure-MoonBit RFC 1951/1952 `.warc.gz` | Not included | Multi-member **Dynamic Huffman (`BTYPE=2`)** encoder (incl. RFC 1951 len `258` sym `285`), RFC 1951 §3.2.2 complete/empty dynamic Huffman validation, 32 KiB sliding-window **`InflateStream`** / **`GzipMemberStream`** (per-reset limit overrides), `InflateScratch` reuse, `scan_members_while` with `max_compressed_bytes`, `O(M)` **`WarcGzReader`**, guarded `Crc32Hasher` |
| Pure-MoonBit Digests & Encodings | Deferred (not implemented) | Full RFC 1321 **MD5** & FIPS 180-4 / RFC 3174 **SHA-1 / SHA-256 / SHA-384 / SHA-512** + Base32/Base64/Hex fail-closed block & payload verifier & auto-digest writer |
| HTTP/1.x Header Split & RFC 9112 Chunked Decode | No HTTP parsing (opaque block bytes) | Binary-safe splitter (`obs-fold`, strict token/CR, `Content-Length` truncation/conflict, multi-TE & duplicate-`chunked` rejection) + full chunked decoder for `WARC-Payload-Digest` |
| SURT / CDXJ / ZIP / WACZ 1.1.1 / Remote 206 / §9 | Basic WARC index / validate | **RFC 3986 / RFC 5952** URI/IPv6 canonicalization + `String::lexical_compare` SURT, CDXJ `lookup_closest`, single-pass CDX-11 & JSONL, standalone **`zip/` zero-copy `BytesView` PKWARE `STORE`/ZIP64 + Remote 206 Range Planner**, binary **WACZ 1.1.1 (`package_wacz` / ~1× buffer RAM `verify_wacz` / `WaczRemoteSession` / `simulate_remote_wacz_replay` with fail-closed CDXJ/WARC data-integrity binding & cumulative manifest limits)**, **40** diagnostic codes, cycle-safe `resolve_revisits`, §9 split/reassembly & orphan-chain checks, `record_http_exchange_gz` |
| FineWeb-Inspired AI Corpus Engine (`corpus/`) | Not included | `O(N)` HTML5-hardened boilerplate stripper (non-void self-closing guard, UTF-8 BOM, ISO-8859-1/Win-1252 charset) + entity decoder + streaming `deflate`/`gzip` prefix + Adler-32, Unicode script language detection, windowed MATTR quality scoring, deterministic quality filters, pure `UInt64` optional 64-bit Charikar SimHash (4-Band LSH) + dynamic auto-tuned 64-perm MinHash LSH (multilingual & CJK), RFC 8259 JSONL |
| Cross-Target Verification, `moon bench` & Examples | Unit tests & multi-target | **771 tests** (wasm/native 771, js 768; 694 wasm-gc) across **14 packages** on all 4 targets + **10/10 `moon bench`** + `examples/crawler_to_rag` + `examples/corpus_to_jsonl` + Windows-safe Python oracle (`zipfile`, `@corpus` modes, 3-RTT/4-RTT & `P0-01` tamper rejection) + zero-copy `Uint8Array` CSP-hardened browser workbench, **3-Backend Live Performance Arena (`WasmGC` `347,262 B` vs `Wasm 1.0` `373,370 B` vs `JS` `2,306,347 B`; GNU gzip -9 `139,623 B` / `157,300 B` / `292,095 B`)** & live HTTPS 206 demo (fresh-session single-snapshot `88.3%–88.6%` response body bytes saved on synthetic HTML inside `56,113 B` fixture; same-session cumulative `86.42%`/`84.61%`; ~`2.1%` on a binary-heavy target) |

## Raw Data (2026-12-26, `494d00b`)

### 4-target runs (`scripts/run_benchmarks.py`, load avg `0.01 -> 2.91`)

```text
native: wall=1.143s (baseline=0.031s, steady=1.112s) pipeline=92.37MiB wall_throughput=80.81 MiB/s steady_throughput=83.04 MiB/s
js: wall=2.837s (baseline=0.122s, steady=2.715s) pipeline=92.37MiB wall_throughput=32.56 MiB/s steady_throughput=34.02 MiB/s
wasm-gc: wall=1.834s (baseline=0.054s, steady=1.781s) pipeline=92.37MiB wall_throughput=50.35 MiB/s steady_throughput=51.87 MiB/s
wasm: wall=2.601s (baseline=0.070s, steady=2.531s) pipeline=92.37MiB wall_throughput=35.51 MiB/s steady_throughput=36.50 MiB/s
python3-c-ext (zlib+hashlib+surt+cdx): wall=0.598s pipeline=92.37MiB throughput=154.56 MiB/s cdx_hits=7500 py_corpus_plain=161420B py_corpus_gz_lvl6=118547B
```

## Historical Raw Data (2026-12-24, `8c1a6f3`)

### 4-target runs (`scripts/run_benchmarks.py`, load avg `3.05 -> 3.44`)

```
native: wall=1.512s (baseline=0.026s, steady=1.486s) pipeline=92.37MiB wall_throughput=61.09 MiB/s steady_throughput=62.16 MiB/s
js: wall=5.628s (baseline=0.232s, steady=5.397s) pipeline=92.37MiB wall_throughput=16.41 MiB/s steady_throughput=17.12 MiB/s
wasm-gc: wall=1.630s (baseline=0.052s, steady=1.578s) pipeline=92.37MiB wall_throughput=56.66 MiB/s steady_throughput=58.52 MiB/s
wasm: wall=3.362s (baseline=0.061s, steady=3.301s) pipeline=92.37MiB wall_throughput=27.48 MiB/s steady_throughput=27.98 MiB/s
python3-c-ext (zlib+hashlib+surt+cdx): wall=0.513s pipeline=92.37MiB throughput=180.18 MiB/s cdx_hits=7500 py_corpus_plain=161420B py_corpus_gz_lvl6=118547B
```

### Real-WARC runs (`scripts/bench_external.py`, min of 3; wall / CPU seconds, peak RSS KB)

```
moon_warc_inspect        wall [1.1743, 1.0664, 1.1739]  cpu [1.1551, 1.0642, 1.0919]  rss 31748  rc 0
moon_warc_validate       wall [2.4897, 2.6578, 2.3067]  cpu [2.4914, 2.6599, 2.3041]  rss 182816 rc 0
moon_warc_index          wall [1.1409, 1.1345, 1.1259]  cpu [1.1395, 1.1225, 1.1240]  rss 185356 rc 0
warcio_check             wall [1.0810, 1.0746, 1.0709]  cpu [1.0731, 1.0740, 1.0703]  rss 32508  rc 0
warcio_index             wall [0.7195, 0.6778, 0.6780]  cpu [0.7048, 0.6768, 0.6773]  rss 32660  rc 0
warcio_scan              wall [0.7505, 0.7959, 0.7631]  cpu [0.7500, 0.7953, 0.7625]  rss 30600  rc 0
fastwarc_scan            wall [0.2103, 0.2097, 0.2093]  cpu [0.2096, 0.2092, 0.2087]  rss 26444  rc 0
fastwarc_digest          wall [0.2990, 0.3016, 0.3188]  cpu [0.2984, 0.3010, 0.3181]  rss 33328  rc 0
fastwarc_payload_digest  wall [0.3066, 0.3077, 0.3032]  cpu [0.3016, 0.3011, 0.3008]  rss 33784  rc 0
fastwarc_http            wall [0.2170, 0.2188, 0.2174]  cpu [0.2164, 0.2182, 0.2167]  rss 25072  rc 0
```

### 4× memory-scaling runs (`126,280,000 B`, load avg `12.17 -> 5.91`)

```
moon_warc_inspect   wall [4.3458, 4.2368, 4.2122]  cpu [4.2185, 4.2037, 4.2133]  rss 31768  rc 0
moon_warc_validate  wall [9.9723, 9.3558, 9.1387]  cpu [9.9323, 9.3406, 9.1463]  rss 704172 rc 1
moon_warc_index     wall [5.8749, 5.9233, 5.8386]  cpu [5.6641, 5.6504, 5.0139]  rss 714472 rc 0
warcio_check        wall [4.0697, 4.1014, 4.0183]  cpu [4.0692, 4.1007, 4.0176]  rss 32872  rc 0
fastwarc_scan       wall [0.7649, 0.7812, 0.7997]  cpu [0.7643, 0.7804, 0.7975]  rss 26864  rc 0
```

### Stage breakdown (`stats`, min of 3, microseconds)

```
read_file 14024.5 | parse_archive_gz 1436443.3 | scan_archive_gz 1344473.6 | validate_archive 1135909.9
build_cdxj_index 43819.0 | gzip_decompress_members 1365378.0 | gzip_scan_members 1292227.0
encode_archive_plain 1549243.4 | sha1_plain 557546.8 | sha256_plain 632792.8 | parse_archive_plain 70638.0
```

### Compression (`encode`, bytes)

```
synthetic_240: plain=161420  moon={1:136056, 6:118906, 9:118906}  cpython_per_record={1:119822, 6:118547, 9:118547}
real_subset:   plain=1039511 moon={1:438678, 6:376424, 9:376424}  cpython_per_record={1:400150, 6:372531, 9:370033}
               cpython_single_member={1:251574, 6:214453, 9:211159}
```

### Per-package microbenchmarks (`moon bench --release --target native -p _bench_ext_micro`, 8/8 pass)

```
gzip inflate 48,522 B HTML:            185.46 µs ± 2.88 µs   (182.99 … 191.11)  10 × 542
gzip deflate L6 48,522 B HTML:         277.88 µs ± 1.42 µs   (276.13 … 279.81)  10 × 361
sha256 48,522 B:                       275.48 µs ± 50.94 µs  (203.22 … 314.23)  10 × 493
sha1 48,522 B:                         176.74 µs ± 1.56 µs   (175.00 … 179.51)  10 × 558
md5 48,522 B:                          134.02 µs ± 6.40 µs   (127.89 … 144.41)  10 × 683
corpus extract_html_text 48,522 B:     434.21 µs ± 1.88 µs   (431.83 … 437.12)  10 × 229
corpus simhash64 18,850 B text:        335.61 µs ± 0.68 µs   (335.19 … 337.48)  10 × 241
corpus minhash_signature 18,850 B:     370.25 µs ± 11.68 µs  (362.45 … 392.59)  10 × 276
```

## Reproduce locally

```bash
export PATH="$HOME/.moon/bin:$PATH"
python3 scripts/run_benchmarks.py
moon bench --release --target native
python3 tools/gates/check_bench.py
```

To reproduce the historical external comparison, use the same local WARC prefix with `warcio==1.8.2` and `fastwarc==2.1.0` installed.

```bash
python3 scripts/bench_external.py --warc /path/to/segment.warc.gz --repeats 3 --memory-scale
```
