# moon-warc Architecture Guide (`v0.9.0`)

`XinOrigin/moon_warc` is a pure-MoonBit, zero-external-dependency implementation of **ISO 28500 (WARC 1.0 / 1.1) + WARC/0.17**, **32 KiB sliding-window resumable `InflateStream` / Dynamic-Huffman `.warc.gz`**, **zero-copy `BytesView` binary WebRecorder WACZ 1.1.1 (`PKWARE STORE` `.wacz`) + Sans-IO HTTP `206 Range` remote Time Machine**, and a **FineWeb-inspired AI corpus cleaning & SimHash/MinHash near-duplicate engine**, built as a layered **Sans-IO** protocol engine across 14 workspace packages (`moon.mod` version `0.9.0`; adds the real-file CLI including `replay` and directory batch mode, 24 interop fixtures, strict/compat validation, WARC/0.17, WACZ MD5, CDX-11 and SURT non-ASCII interop; **732 tests** on main `a1ed1d3` (wasm-gc 688), across `wasm`, `wasm-gc`, `js`, and `native` + **10/10** `moon bench` native benchmarks + Browser 3-Backend Live Performance Arena `WasmGC` vs `Wasm 1.0` vs `JS`; **40,649** lines after the −50.3% slimming pass, executable verification models, automated gates, and the MCP-first v0.9 implementation: 12 tools over stdio + Streamable HTTP, durable jobs/artifacts, 30/30 stdio acceptance). Minimum toolchain: `moonc v1.0.0-rc3`.

---

## 1. Layered Package DAG

```mermaid
flowchart TD
  CMD["cmd/main (CLI Showcase)"] --> ROOT["moon_warc (Root Facade)"]
  CLI["cmd/moon-warc (Real-file CLI: inspect/validate/index/pack/verify/clean)"] --> ROOT
  EX["examples/crawler_to_rag (End-to-End Example)"] --> ROOT
  EX --> PIPE
  ROOT --> CODEC["codec (Sans-IO Stream Reader, Limits & .warc.gz)"]
  ROOT --> CDXJ["cdxj (Private Sorted Index & Binary Search)"]
  ROOT --> VAL["validate (40 Diagnostic Codes, Strict/Compat Modes & Revisit Resolver)"]
  ROOT --> PIPE["pipeline (§9, Filter, CDX-11, WACZ 1.1.1, Remote 206 & JSONL)"]
  ROOT --> CORPUS["corpus (FineWeb HTML Cleaner, Lang/Quality, SimHash/MinHash LSH)"]
  ROOT --> HDR["header (WARC 1.0/1.1 Headers & UTC Date)"]
  ROOT --> DIG["digest (RFC 1321 MD5, FIPS 180-4 SHA-1/256/384/512 & Base32/64/Hex)"]

  CORPUS --> CODEC
  CORPUS --> HDR
  CORPUS --> DIG
  CORPUS --> GZIP
  CORPUS --> HTTP
  CORPUS --> SURT

  PIPE --> CODEC
  PIPE --> HDR
  PIPE --> DIG
  PIPE --> GZIP
  PIPE --> ZIP["zip (PKWARE STORE/ZIP64 Container & Remote 206 Range Planner)"]
  PIPE --> HTTP["http_payload (HTTP/1.x, RFC 9112 Chunked & Content-Length)"]
  PIPE --> SURT["surt (RFC 3986/5952 URI Parser & SURT Canonicalizer)"]
  PIPE --> CDXJ

  VAL --> CODEC
  VAL --> HDR
  VAL --> DIG
  VAL --> HTTP
  VAL --> SURT

  CDXJ --> CODEC
  CDXJ --> HDR
  CDXJ --> SURT
  CDXJ --> HTTP

  CODEC --> HDR
  CODEC --> DIG
  CODEC --> HTTP
  CODEC --> GZIP["gzip (Dynamic-Huffman DEFLATE/LZ77, 32 KiB InflateStream, GzipMemberStream & CRC-32)"]

  ZIP --> GZIP
  ZIP --> CORE["moonbitlang/core (Zero External Deps)"]
  GZIP --> CORE
  HDR --> CORE
  DIG --> CORE
  SURT --> CORE
  HTTP --> CORE
```

### ASCII Dependency View

```text
                 +-----------------------+   +---------------------------+
                 |   cmd/main (demo)     |   | examples/crawler_to_rag   |
                 +-----------+-----------+   +-------------+-------------+
                             |                             |
                             +--------------+--------------+
                                            |
                                +-----------v-----------+
                                | moon_warc (root API)  |
                                ++---+---+----+----+---++
                                 |   |   |    |    |   |
              +------------------+   |   |    |    |   +-------------------+
              v                      v   v    v    v                       v
    +-------------------+   +--------+ +-+--+ +----+---+  +--------+   +---+-----+
    | pipeline (§9,wacz,|   | corpus | |cdxj| |validate|  | codec  |   | digest/ |
    |  remote 206,jsonl)|   |(dedup) | +--+-+ +----+---+  +---+----+   | header  |
    +----+----+----+----+   +---+----+    |        |          |        +----+----+
         |    |    |            |         |        |          |             |
         |    |    v            |         |        |          |             |
         |    | +-----+         |         |        |          |             |
         |    | | zip |         |         |        |          |             |
         |    | |(206)|         |         |        |          |             |
         |    | +--+--+         |         |        |          |             |
         v    v    v            v         v        v          v             v
      +--+----+----+------------+---------+--------+----------+-------------+--+
      |      digest   |  gzip   |  header | http_payload |  surt   |   core    |
      +------------------------------------------------------------------------+
```

Notice the strict **acyclic bottom-up** design:
- Leaf primitives (`digest`, `gzip`, `surt`, `http_payload`) depend solely on `moonbitlang/core`.
- `zip` (`zip/zip.mbt` + `zip/range_plan.mbt`) builds deterministic PKWARE `STORE`/ZIP64 container encoding, strict LFH/CDFH parsing backed by zero-copy `BytesView` storage (`extract_view`, `read_range_view`, `read_range`), and Sans-IO remote EOCD/ZIP64/CD/LFH `ByteRange` planning atop `gzip` (CRC-32 + DEFLATE).
- `header` adds ISO 28500 framing types, UTC date validation, and folded headers.
- `codec` drives wire-level streaming and serialization without touching filesystems or sockets.
- `cdxj`, `validate`, `corpus`, and `pipeline` sit atop `codec` (with `pipeline` also atop `zip` for WACZ 1.1.1 packaging and remote HTTP `206` replay) for archival indexing, conformance auditing, FineWeb-inspired HTML cleaning & SimHash/MinHash deduplication, segmentation/reassembly, binary `.wacz` packaging/verification, remote HTTP `206` Time Machine replay, subsetting, and corpus export.

---

## 2. Sans-IO Streaming State Machine (`codec/reader.mbt`)

`WarcReader` decouples framing from I/O so the exact same parser runs over Node streams, browser `ReadableStream` chunks, WASM host buffers, or local file reads without conditional compilation.

```mermaid
flowchart LR
  S0["SeekHeader"] -->|"Found \r\n\r\n & valid Content-Length"| S1["ReadPayload (hdr, remaining)"]
  S1 -->|"Available >= remaining"| S2["ReadTrailingCrlf (hdr, payload)"]
  S2 -->|"Found trailing \r\n\r\n"| EMIT["Emit WarcRecord (exact offset, record_length) -> SeekHeader"]
  S2 -->|"Mismatch after payload"| ERR["Err(InvalidTrailingSeparator)"]
  EOF["finish()"] -->|"Non-SeekHeader or leftover bytes"| UEOF["Err(UnexpectedEof)"]
  EOF -->|"SeekHeader & available == 0"| OK["Ok(())"]
```

### Memory, Scratch Reuse & Offset Invariants
1. **Amortized Compaction, Buffer Reuse & 2 GiB Overflow Guard (`WarcReader`)**: `WarcReader::compact_if_needed()` resets exhausted buffers immediately and only compacts non-empty buffers when `cursor >= 4096 && cursor >= remaining`, while `header_scan_pos` tracks the `\r\n\r\n` scan watermark across incremental `feed()` calls so large `parse_all()` buffers and multi-chunk streams avoid `O(n²)` copying or rescanning. In `v0.8.0`, `WarcReader::feed` and `WarcGzReader::feed` eliminate `abort()` on 2 GiB buffer overflow by latching `LimitExceeded` into `sticky_err` and halting buffer growth after errors, and `WarcReader::reset(base_offset~)` reuses inner buffers across `.warc.gz` members inside `WarcGzReader`.
2. **Zero-Allocation Dynamic Huffman, RFC 1951 §3.2.2 Tree Validation & `InflateScratch` (`gzip/deflate.mbt`, `gzip/inflate.mbt`, `gzip/inflate_stream.mbt`, `gzip/gzip_stream.mbt`, `gzip/crc32.mbt`)**:
   - **Encoding (`deflate_raw`)**: Uses module-level O(1) packed LUTs (`len_packed_lut`, `dist_lo_lut`, `dist_hi_lut`), an adaptive-sized LZ77 hash chain (`1024` / `4096` / `32768`), and a reusable `DeflateScratch` (`in_use` re-entrancy guard) running flat insertion sort + Van Leeuwen two-queue Huffman tree construction + exact Kraft `max_bits` (`15`/`7`) clamping; selects exact minimum-bit-cost output among Dynamic (`BTYPE=2`), Fixed (`BTYPE=1`), and Stored (`BTYPE=0`) before invoking `BitWriter` once.
   - **Decoding (`inflate_raw` / `scan_members_while` / `InflateStream` / `WarcGzReader`)**: Enforces RFC 1951 §3.2.2 complete/empty dynamic Huffman tree validation (`allow_empty` for distance tables, single-symbol len-1 support) with immediate zero-hang rejection when decoding from empty distance tables, bounds/Int32 overflow guards on `Crc32Hasher::update_fixed_array`, and optional `max_member_output_bytes?` / `max_compressed_bytes?` overrides on `GzipMemberStream::reset`. Reuses a single `InflateScratch` (`cl_tbl` 7-bit, `lit_tbl` 9-bit, `dist_tbl` 8-bit fast lookup tables + `ByteSink` shrinking >1 MiB buffers back to `32 KiB`) across all `.warc.gz` members in `scan_members_while` and `scan_all_gz`, falling back cleanly on re-entrant callbacks. For incremental streaming, `WarcGzReader` (`new_gz_reader()`) pairs the stackless 32 KiB sliding-window `InflateStream` / `GzipMemberStream` with a reused inner `WarcReader` (`reset(base_offset~)`) and `member_staging` commit queue, enforcing `max_compressed_bytes`, `max_output_bytes`, and CRC-32/ISIZE before committing member records while tracking exact `bytes_consumed() -> Int64`.
3. **Arbitrary Slice Independence**: `codec/fuzz_test.mbt`, `codec/codec_test.mbt`, `gzip/gzip_test.mbt`, and `moon_warc_test.mbt` verify identical decoded records, `Int64` byte offsets, and `record_length` values across plain chunks and compressed `.warc.gz` chunks (`1B`, `2B`, `3B`, `5B`, `7B`, `13B`, `17B`, `32B`, `64B`).
4. **Crawler Exchange Capture (`record_http_exchange` / `record_http_exchange_gz`)**: Generates bidirectional `WARC-Concurrent-To` linked `request` + `response` (+ optional `metadata`) captures with automatic SHA-256 block & de-chunked HTTP entity payload digests.
5. **Exact `Int64` Offset Tracking & Overflow Guard**: `total_consumed` / `compressed_consumed` track cumulative stream bytes using `checked_add_i64` (exceeding 2 GiB streams cleanly while rejecting `Int64` wraparound).

---

## 3. Block Digest vs. De-Chunked Payload Digest Closed Loop

ISO 28500 distinguishes two cryptographic integrity levels on HTTP captures:
- **`WARC-Block-Digest`**: MD5, SHA-1, SHA-256, SHA-384, or SHA-512 (Base32, Base64, or Hex) over the raw WARC record payload bytes (`HTTP/1.x status line + headers + body`, including chunked framing).
- **`WARC-Payload-Digest`**: Digest over the **logical entity payload** inside the record. For HTTP `response` records encoded with `Transfer-Encoding: chunked`, RFC 9112 chunk sizes, `;ext=val` extensions, CRLFs, and trailers must be stripped first via `http_payload::extract_entity_body()` (which also enforces RFC 9112 §6.3 `Content-Length` truncation and bodiless `1xx`/`204`/`304` handling).

Both `codec::encode_record(..., auto_digest=true)` and `validate::validate_archive()` apply this same HTTP parser + chunk decoder, and `scripts/verify_oracle.py` cross-checks both digests against Python's `hashlib` + `base64.b32encode`.

---

## 4. ISO 28500 §9 Segmentation, Filtering, WACZ 1.1.1 & Export Pipeline (`pipeline/`)

```mermaid
flowchart TD
  REC["Oversized WarcRecord"] --> SEG["segment_record(max_segment_bytes)"]
  SEG --> O["Origin Record (WARC-Segment-Number: 1, preserves logical WARC-Payload-Digest)"]
  SEG --> C["Continuation Records (WARC-Segment-Origin-ID, Number: 2..N, Total-Length on N)"]
  O --> WIRE["encode_archive + parse_archive + validate_archive"]
  C --> WIRE
  WIRE --> RE["reassemble_segments()"]
  RE --> CHECK["Verify contiguous 2..N + Total-Length + Block/Payload Digests"]
  CHECK --> OUT["Logical Restored WarcRecord"]

  WIRE --> FLT["filter_records / extract_subset(ArchiveFilter)"]
  WIRE --> CDX["export_cdx11 (CDX-11) & CdxjIndex (CDXJ)"]
  WIRE --> WACZ["build_wacz_manifests / package_wacz / verify_wacz (WACZ 1.1.1)"]
  WACZ --> REMOTE["WaczRemoteSession / simulate_remote_wacz_replay (HTTP 206 Time Machine)"]
  WIRE --> CORP["corpus: CorpusPipeline / build_corpus (HTML Clean + SimHash/MinHash LSH)"]
  WIRE --> JSONL["export_jsonl / export_corpus_jsonl (RFC 8259 JSONL)"]
```

### Key Pipeline Guarantees
1. **Digest Preservation Across Wire Re-Encoding**: `codec::encode_record` checks `if h.get("WARC-Segment-Number") is None` before recomputing `WARC-Payload-Digest` on `Response` records, ensuring segmented origin records retain their full logical entity digest while per-segment `Content-Length` and `WARC-Block-Digest` are recomputed automatically.
2. **Validation Rules in `validate`**: `continuation` records require `<...>` wrapped `WARC-Segment-Origin-ID` (`MISSING_SEGMENT_ORIGIN_ID` / `INVALID_SEGMENT_ORIGIN_ID` Errors; `UNRESOLVED_SEGMENT_ORIGIN_ID` Warning if origin missing in stream) and `WARC-Segment-Number >= 2` (`INVALID_SEGMENT_NUMBER` Error). Segmented origin records (`WARC-Segment-Number: 1`) syntax-check `WARC-Payload-Digest`, delegating byte-level entity verification to `reassemble_segments()`.
3. **Zero-Copy WebRecorder WACZ 1.1.1, Single-Pass Exporters & Sans-IO HTTP `206` Time Machine (`zip/zip.mbt`, `zip/range_plan.mbt`, `pipeline/wacz.mbt`, `pipeline/wacz_remote.mbt`, `pipeline/export.mbt`)**: Packages deterministic `PKWARE STORE` (`Method=0`, `GPFlag=0x0800`, `extra_field_length=0`) binary `.wacz` archives directly playable in `ReplayWeb.page` alongside Frictionless Data `datapackage.json`, `datapackage-digest.json`, `pages/pages.jsonl` (`json-pages-1.0`), and `indexes/index.cdx`/`index.cdxj`. In `v0.8.0`–`v0.8.8`, `ZipArchive` stores zero-copy `BytesView` slices (`extract_view` / `read_range_view`) and `verify_wacz` uses zero-copy views for `STORE` archives (cutting peak RAM from 2×–4× to ~1×), while `export_cdx11` runs in a single pass and `export_jsonl` runs a single HTTP parse into a single `StringBuilder` with fail-closed `Content-Encoding` classification and bounded streaming gzip/UTF-8 prefix decoding (`min(16 MiB, max_body_chars * 4 + 4)`). For remote archives, `zip/range_plan.mbt` plans suffix EOCD/ZIP64 tail probes, Central Directory slices, LFH probes (with automatic non-zero `extra_field_length` / Bit-3 ZIP64 `0x0001` placeholder handling and `py-wacz` directory-entry interop), overlapping-ZIP rejection, and single-member `STORE` byte ranges while `WaczRemoteSession` enforces `RemoteSessionLimits` (including wire-byte and cumulative manifest caps) across `AwaitTail -> (optional AwaitCd) -> batched AwaitManifests -> IndexReady -> request_replay/supply_replay_range`, binding replayed `.warc.gz` slices cryptographically to CDXJ & WARC digests, URL, timestamp, and `WARC-Type` without ever downloading the full archive.
4. **FineWeb-Inspired AI Corpus Engine (`corpus/html.mbt`, `corpus/dedup.mbt`, `corpus/corpus.mbt`)**: `CorpusPipeline` / `build_corpus` decodes HTTP `Content-Encoding: gzip`/`deflate` bodies with bounded streaming prefix decompression (`inflate_raw_prefix` / `decompress_gzip_prefix`, halting empty-stored-block and multi-member empty-gzip DoS bombs) and RFC 1950 Adler-32 checksum verification across multi-chunk `16 KiB–1 MiB` streams, runs linear `O(N)` HTML5-hardened boilerplate stripping (RCDATA `<title>`/`<textarea>`, non-void self-closing guard with foreign `<svg/>`/`<math/>` self-closing, nested skip stacks, `>64 KiB` quoted attribute/declaration linear scanning, implicit `<head>` bare-text preservation, short comments, UTF-8 BOM stripping, explicit `ISO-8859-1`/`Windows-1252` charset decoding, UTF-8 cut alignment) and entity decoding (`18` named + numeric decimal/hex entities), detects Unicode script languages (`en`, `zh`, `ja`, `ko`, `ru`, `ar`, etc.), filters by FineWeb-inspired heuristics (`alpha_ratio`, `duplicate_line_ratio`, windowed MATTR `unique_token_ratio`, `quality_score`), removes exact duplicates by normalized SHA-256 and near-duplicates via pure `UInt64` optional 64-bit Charikar SimHash (`simhash64_opt`, 4-Band 16-bit pigeonhole LSH) and/or dynamically auto-tuned 64-permutation MinHash LSH (falling back safely to exact scan rather than degenerate `r=1` buckets) with unified multilingual + CJK shingling, and exports clean RFC 8259 JSONL (`export_corpus_jsonl`).

---

## 5. MoonBit-Specific Engineering Decisions

| Decision | Problem Prevented | Implementation |
| --- | --- | --- |
| Explicit `String::lexical_compare` | MoonBit `String::compare` is shortlex (length-first: `"z"` < `"aa"`), breaking canonical SURT queries and binary search | Used in [`surt/surt.mbt`](../surt/surt.mbt), [`cdxj/cdxj.mbt`](../cdxj/cdxj.mbt), and [`pipeline/filter.mbt`](../pipeline/filter.mbt) (`date_from` / `date_to` normalized to `YYYYMMDDhhmmss`) |
| Unsigned 32/64-bit arithmetic (`UInt32`/`UInt64`) | JS numbers vs 32-bit Wasm / Native signed overflow divergence in bitwise digest rounds & SimHash/MinHash | [`digest/md5.mbt`](../digest/md5.mbt), [`digest/sha1.mbt`](../digest/sha1.mbt), [`digest/sha256.mbt`](../digest/sha256.mbt), [`digest/sha512.mbt`](../digest/sha512.mbt), and [`corpus/dedup.mbt`](../corpus/dedup.mbt) verified bit-identical across `wasm`, `wasm-gc`, `js`, `native` |
| `Bytes` / `BytesView` zero-copy slicing | UTF-8 normalization or NUL termination mangling binary HTTP bodies (`\x00\r\n\r\n\xff`) and 2×–4× ZIP/WACZ verification copies | [`http_payload/http_payload.mbt`](../http_payload/http_payload.mbt), [`codec/reader.mbt`](../codec/reader.mbt), [`zip/zip.mbt`](../zip/zip.mbt), and [`pipeline/wacz.mbt`](../pipeline/wacz.mbt) (`ZipArchive::extract_view` / `read_range_view`) operate over zero-copy `BytesView` slices without converting arbitrary bodies to `String` unless verified valid UTF-8 for textual `export_jsonl` / `corpus` |
| Minimal core-only `.moon` dependency footprint & Zero-Import Browser Wasm | Host/FFI incompatibilities blocking browser Wasm or Mooncakes reuse | Zero `[deps]` in [`moon.mod`](../moon.mod); all crypto, Base32/Hex, URI, HTTP, WARC, ZIP/WACZ, Remote 206 Range planning, SimHash/MinHash LSH, CDX/CDXJ, and JSONL logic lives inside the repository and compiles directly to zero-import `docs/moon_warc_arena_gc.wasm` (`wasm-gc`), `docs/moon_warc_arena_wasm.wasm` (`wasm`), and `docs/moon_warc_web.js` (`js`) powering the `docs/index.html` Tab 8 3-Backend Live Performance Arena |

---

## 6. Real-File CLI, Interop Fixtures & Strict/Compat Validation (`v0.8.8`)

### 6.1 `cmd/moon-warc` (real-file CLI)

`cmd/moon-warc` is a separate package (targets `native`, `js`, `wasm`; `wasm-gc` is excluded so it does not affect the four-target library test matrix). It reads `.warc` / `.warc.gz` streams in 64 KiB chunks through `WarcReader` / `WarcGzReader` and never loads a whole archive into memory for `inspect`.

| Subcommand | Behavior |
| --- | --- |
| `inspect <file-or-dir...> [--json]` | Detects `.warc` / `.warc.gz` / `.wacz`; prints record count, type distribution, and offset summary; batch mode adds `files[]` + `summary` |
| `validate <file-or-dir...> [--strict\|--compat] [--json]` | ISO 28500 validation; exit `0` valid, `1` invalid, `2` usage/I/O error; batch mode adds `files[]` + `summary` |
| `index <file> [--format cdxj\|cdx11] [-o out]` | Builds a CDXJ (default) or CDX-11 index (CDX-11 strips the digest algorithm prefix) |
| `pack <file> -o <out.wacz> [--title ...] [--url ...] [--date ...] [--json]` | Packages a `.warc` / `.warc.gz` archive as WACZ 1.1.1 (`PKWARE STORE`) |
| `verify <file.wacz> [--json]` | Verifies container, SHA-256/MD5 manifests, CDXJ, and WARC byte ranges |
| `clean <file-or-dir...> -o <out.jsonl> [--json]` | Cleans and deduplicates HTML captures into corpus JSONL (batch merges inputs with cross-file dedup) |
| `replay <wacz-url> [--url ...] [--timestamp\|--date ...] [--tail-bytes n] [-o out] [--json]` | Remote HTTP 206 Range replay via `WaczRemoteSession` + `moonbitlang/core/async/http`; sends `Accept-Encoding: identity`; exit `0` success, `1` replay/verification failure, `2` usage/network/I/O error |

### 6.2 Interop fixtures & verifier

`fixtures/interop/` contains 24 license-clean fixtures (12 warcio, 4 py-wacz, 2 ReplayWeb.page, 1 Common Crawl excerpt, 1 Internet Archive excerpt, 4 cdxj-indexer outputs) with provenance, licenses, SHA-256 hashes, and expected outcomes in `fixtures/interop/MANIFEST.json` / `MANIFEST.md`. `scripts/verify_interop.py` pins `warcio==1.8.2`, `wacz==0.6.0`, and `cdxj-indexer==1.5.0`, runs the 24 fixtures plus 3 reverse checks (reference tools generate → moon-warc reads/verifies), and is wired into CI as the `interop` job. The matrix and known differences are documented in [INTEROP.md](INTEROP.md).

### 6.3 Strict/compat dual-track

`validate/mode.mbt` adds `ValidationMode::{Strict,Compat}`, `ValidationOptions`, `validate_archive_with_options`, `validate_archive_compat`, `parse_archive_lenient`, and `parse_archive_gz_lenient` (`LenientParseResult { records, diagnostics, complete }`). `validate_archive` remains the strict default wrapper and relaxes nothing. Compat mode downgrades `PAYLOAD_DIGEST_MATCHES_RAW_CHUNKED`, `PAYLOAD_DIGEST_MATCHES_RAW_BODY` (stale HTTP `Content-Length` captures such as ArchiveWeb.page/warcio.js), `HTTP_REQUEST_LINE_WITHOUT_VERSION`, identical repeated `warcinfo` duplicate IDs, and wget `<1.14.1` metadata duplicate IDs to Warnings; structural corruption stays an error. Truncated archives return `TRUNCATED_ARCHIVE` (or `PARSE_ERROR`) with `complete = false` and are never silently treated as complete. Duplicate `WARC-Record-ID` diagnostics are summarized once per duplicated ID. The CLI `validate --compat` delegates to `ValidationOptions::compat()`.

### 6.4 Boundaries and non-goals

Performance note: on real WARC (CC-MAIN-2025-38 31.57 MB prefix) `moon-warc` is slower than C-backed `warcio` / `FastWARC`; the selling point is pure MoonBit, zero FFI, four-target portability (see [BENCHMARKS.md](BENCHMARKS.md)).

See [LIMITATIONS.md](LIMITATIONS.md) for the explicit list: ISO 28500 WARC 1.0/1.1 plus WARC/0.17 (no ARC), gzip/DEFLATE only (no Zstd/LZ4/Brotli), no WACZ publisher signature verification, no distributed processing or network I/O (the library is Sans-IO; the CLI `replay` subcommand performs HTTP 206 Range requests), no full FineWeb reproduction, no legacy charset transcoding beyond UTF-8 / ISO-8859-1 / Windows-1252, and no partial-range decompression of `DEFLATE`-compressed WACZ entries.

---

## 7. Slimming, Verification, Gates & MCP-first v0.9 (`v0.9.0`)

### 7.1 Slimming pass (−50.3%)

The `.mbt` + `scripts/*` tree (excluding the newly added `bug_property` tests) is **40,649** lines vs the 81,801-line baseline: zip 3,458; validate 3,167; pipeline 9,742 (`wacz_remote` 4,354 + rest 5,388); corpus 5,049; cmd 2,629; gzip 3,436; codec 2,392; root+examples 1,078; scripts 3,357; header/http_payload/surt/cdxj/digest 6,341. Public API, behavior, error messages, and test names are unchanged (`moon info` produces no `.mbti` diff). The new `bug_property_test.mbt` / `bug_property_wbtest.mbt` suites add 162 main / 154 wasm-gc tests (549/521 → 711/675); v0.9 adds 21/13 more (732/688).

### 7.2 Executable verification models (`verification/`)

- `verification/formal/`: Python executable models of DEFLATE inflate, ZIP Range planning, CDXJ timestamps/lookup, and WACZ verification; exhaustive/bounded checks, counterexample search, z3 SMT proofs for Int64 range arithmetic, and a 10-mutant self-test.
- `verification/concurrency/`: BFS interleaving model of the remote 206 session (743 states / 1254 transitions), segment reassembly (865 cases), and gzip stream (977 runs), plus code-anchor checks.
- `verification/invariants/core/` and `verification/invariants/pipeline/`: implicit-invariant models for the 8 core packages and pipeline/validate/corpus/CLI, with z3 proofs and recorded counterexample witnesses.

These are Python re-implementations, not machine proofs of the MoonBit implementation; they are deterministic, offline, and run in seconds.

### 7.3 Automated gates (`tools/gates/`, `.github/`)

`check_docs.py` (README/dossier budgets, byte-identical README pair, links, version markers, cross-doc numeric consistency, `--check-actual-tests`), `check_notice.py` (Apache-2.0 §4(d) NOTICE parity + 0-import Wasm), `check_package.py` (`moon package --list` hygiene), `check_bench.py` (10/10 native benchmarks + regression baseline), `mutation_spot_check.py`, and the pre-commit hook. `.github/CODEOWNERS` and `.github/workflows/nightly.yml` (`docs-actual`, mutation spot-check, nightly toolchain) complement the 3-OS + interop CI.

### 7.4 MCP-first v0.9 architecture freeze + spike

`docs/mcp/` contains the frozen contracts (ADR-001 MCP-first architecture, 12 tool schemas, Application API, Job/Artifact model, threat model, acceptance metrics) for the v0.9–v1.0 product line. `mcp/` is a TypeScript MCP SDK 1.32.3 server exposing all 12 tools over stdio and Streamable HTTP, with SQLite metadata, durable jobs/artifacts, bearer auth and 3-agent isolation, 111/111 tests, and 30/30 stdio acceptance (HTTP 30/30 evidence committed in `mcp/acceptance/http/`). The MoonBit core stays pure MoonBit; the CLI is the phase-1 execution adapter. G16 latency, G17 throughput, G13 core regression, and G7 defects (0 open P0/P1) evidence live in `mcp/acceptance/`; G2 (>=2 independent hosts) is blocked on this device (no host installed), and G8-G12/G15 evidence is tracked by separate threads.
