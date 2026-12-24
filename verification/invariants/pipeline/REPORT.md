# Implicit invariants report: pipeline / validate / corpus / cmd

Base: `XinOrigin/moon-warc` main `6ec6746` (2026-12-24, after slimming PRs #49-#55).
Scope: `pipeline/{wacz,wacz_remote,segment,export,filter}.mbt`, `validate/`,
`corpus/`, `cmd/moon-warc/`. Only files under `verification/invariants/pipeline/`
are added.

## Method

1. Read the MoonBit sources and enumerate implicit invariants: structural
   acceptance conditions, accounting identities, monotonicity/ordering rules,
   error-completeness claims, and documented behavior.
2. Encode each invariant as a small executable Python model over a bounded
   domain (exhaustive where the state space is small, targeted where it is not).
3. Prove the arithmetic/combinatorial cores with z3 via the SMT-LIB2 CLI
   (`smt_proofs.py`); skip cleanly if z3 is absent.
4. Record every violated invariant as a reproducible counterexample with a
   concrete witness; pin constants and behavior claims to source lines in
   `check_code_anchors.py`.
5. Probe representative findings against the actual MoonBit code where the
   public API allows it (W1-CE1, S5-CE1, S6-CE1, L7-CE1 were re-probed during
   this pass; the remaining findings were reproduced earlier in the thread via
   `_probe`/CLI or follow directly from the anchored source).

## Invariants that hold

### validate (`validate_model.py`)

- `ValidationReport`: `error_count`/`warning_count` equal diagnostic counts,
  `is_valid() == (error_count == 0)`, `record_count` preserved.
- Duplicate `WARC-Record-ID`: exactly one diagnostic per duplicated ID, at its
  first occurrence, with the occurrence count.
- `resolve_revisits`: every result has `target_index` in range, never self,
  and targets a payload-bearing record; `Unresolved` iff `target_index` is
  `None`; a proven same-algorithm digest conflict never resolves `ByRecordId`;
  URI+digest fallback priority is exact ref URI, normalized ref URI, exact
  target URI, normalized target URI.
- Strict/compat: same diagnostic count; compat never increases errors, never
  decreases warnings, and strict-valid implies compat-valid; all five
  documented downgrade scenarios downgrade, and docs list every downgraded
  code (raw-chunked, raw-body, request-line-without-version, identical
  warcinfo duplicate IDs, wget metadata duplicate IDs).
- ISO 28500 §9 segment chain: an accepted chain has contiguous segment numbers
  `2..N`, final `WARC-Segment-Total-Length == sum(payload lengths)`, no
  truncation on origin or non-final continuations, equivalent target URIs, and
  no orphan continuation; every structural violation emits a segmentation
  diagnostic (except the duplicate-ID origin case below).
- Lenient parse: `complete` iff strict parse would succeed; incomplete parse
  emits exactly one `Error` (`TRUNCATED_ARCHIVE` or `PARSE_ERROR`) pointing past
  the prefix at the parse offset.
- `append_truncated_warning`: `None` leaves the report unchanged; otherwise
  `record_count`/`error_count` unchanged, `warning_count + 1`, diagnostics
  preserved plus one `TRUNCATED_ARCHIVE` warning at `bytes_read`.
- Diagnostic inventory: 40 unique codes in `validate/` (36 static codes in
  `validate.mbt` + 2 dynamic block-digest codes emitted by `rdv` + 2 in
  `mode.mbt`, excluding HTTP method names `HEAD`/`CONNECT`); both
  `docs/EVIDENCE.md` and `docs/ARCHITECTURE.md` claim 40 codes.

### segment (`segment_model.py`)

- `segment_record`: rejects non-positive max size, continuation input, and
  already-segmented input; small records are returned unchanged; oversized
  records require an angle-wrapped `WARC-Record-ID`; output has `ceil(total/m)`
  segments numbered `1..N`, each payload `<= m`, lengths sum to `total`,
  origin has no origin-id/total-length/truncation, continuations carry the
  origin id, only the final continuation carries total length and truncation,
  origin preserves the logical payload digest, continuation IDs are unique and
  derived as `<origin-seg-N>`.
- `reassemble_segments`: accepted output excludes continuations, has one
  rebuilt record with payload length and `Content-Length` equal to the sum,
  segment headers stripped, truncation taken from the final continuation;
  every structural violation (orphan, duplicate origin/continuation ID,
  continuation before origin, wrong numbering, URI mismatch, non-final total
  length/truncation, missing/invalid/mismatched final total length, bad
  content length, bad block digest, bad payload digest, duplicate singleton
  header) returns an error.
- `segment_record` -> `reassemble_segments` roundtrip preserves payload length,
  content length, truncation, and payload digest for raw records.

### WACZ (`wacz_model.py`)

- `package_wacz`: 5 unique ZIP entries (`archive/`, `indexes/`,
  `pages/pages.jsonl`, `datapackage.json`, `datapackage-digest.json`), 3
  resources with safe paths and SHA-256 hashes, `profile=data-package`,
  `wacz_version=1.1.1`, default title, pages header `json-pages-1.0` with
  non-empty title, page entries with non-empty url/ts/title, CDXJ trailing
  newline, `verify_wacz` returns `entry_count=5`, `resource_count=3`,
  `page_count == pages entries`, `cdxj_entry_count == range_verified_records`.
- `verify_wacz` limits: cumulative index bytes `<= 134217728`; STORE archive
  extract limit `raw.length()`; DEFLATE/non-archive limit `67108864`; CDXJ
  range `offset >= 0`, `length > 0`, `offset + length <= archive_size` without
  overflow; gzip slice must be a single member consuming the slice, start with
  `WARC/`, and parse as a non-empty WARC record (with `\r\n\r\n` padding
  fallback).
- `WaczRemoteSession` accounting: planned wire/compressed/uncompressed
  `<= max_total_manifest` (`min(i64_max, 4*max_manifest_bytes)`), planned
  requests `<= max_manifest_requests`, fetched manifest wire `<= planned wire`,
  fetched manifest bytes `<= planned uncompressed`, `0 <= round_trips <=
  request_count`, `bandwidth_saved_pct` in `[0,100]` with the documented
  formula, `AwaitManifests` has `remaining >= 1`, `Ready` has `remaining == 0`,
  `FailedState` is sticky, pending replay is single-flight, wrong-size replay
  supply clears pending without inflating stats, duplicate manifest tags and
  `supply_range` in `Ready`/`Failed` do not inflate stats.
- Remote replay acceptance: exactly one record, range/compressed limits,
  gzip/plain magic, type/URI/timestamp compatibility, block digest verified if
  present, segmented rejected, truncated requires verified block digest, CDXJ
  digest present, response HTTP parse/status/MIME, payload digest verified,
  CDXJ digest matches entity/raw body/record payload (or verified block digest
  fallback), revisit profile present and revisit digest/body rules enforced.

### corpus (`corpus_model.py`)

- Stats accounting: `total_records == kept + all drops`;
  `html_candidates == kept + post-html drops`; `kept == documents.length`;
  `total_output_chars == sum(char_count)`.
- Config sanitization: `min_chars >= 0`, `max_chars >= min_chars`, ratios in
  `[0,1]` (NaN -> fallback), `max_html_scan_bytes > 0`, SimHash hamming in
  `[0,64]`, MinHash threshold in `[0,1]`.
- SimHash: 4-band 16-bit pigeonhole completeness for `max_hamming <= 3`
  (exhaustive over all 64-bit masks with `<= 3` bits and z3 proof); tightness
  at 4 bits; index returns only fingerprints within `max_hamming`, never
  returns `None` slots, and has no false negatives for `<= 3` or in exact-scan
  mode.
- MinHash: `select_lsh_bands` returns 0 for `num_perm < 2` or
  `threshold <= 0.25`, 1 for `threshold >= 1.0`, otherwise `b` in
  `1..num_perm/2` with rows `>= 2` and theoretical recall `>= 0.995`, or 0
  when no such `b` exists; `MinHashLshIndex::new` clamps threshold/num_perm/
  bands as documented; find has no false positives and exact-scan fallback has
  no false negatives.
- Filter: `ArchiveFilter::all()` matches everything; empty `warc_types` matches
  nothing; SURT/MIME/status/date predicates are inclusive and fail closed on
  missing fields; `filter_records` preserves order and `include_warcinfo`
  semantics.
- Quality profiles: Basic always passes and preserves text; Gopher checks
  quality then repetition; C4 returns rewritten text; FineWeb checks
  repetition, FineWeb quality, then Gopher quality; Strict checks C4 then
  repetition/FineWeb/Gopher quality; failure reasons carry the documented
  prefixes; docs thresholds match source constants.
- `align_utf8_cut`: on valid UTF-8, html and export agree and return a valid
  UTF-8 boundary for every cut.
- `decode_numeric_entity`: emits only valid non-surrogate, non-NUL scalars,
  omits the documented ASCII/C1 controls, maps Windows-1252 `0x80..0x9F`
  exactly (including omitted `0x81/0x8D/0x8F/0x90/0x9D`), rejects NUL,
  surrogates, out-of-range, and malformed references.
- `detect_script_language`: returns one of the 8 documented labels; `unknown`
  iff no classified letters; `ja`/`zh`/`ko`/`en`/`ru`/`ar` satisfy the 60%
  and Kana rules; `mixed` otherwise.

### CLI (`cli_model.py`)

- `parse_options`: `--` ends option parsing; bare `-` is positional; unknown
  options and missing values are `Usage`; value options consume the next token
  even if option-like; `=` forms accept empty values; `--tail-bytes` requires a
  positive int64; positionals preserve order; repeated flags idempotent.
- `error_exit_code`: `Usage`/`Io` -> 2, `Data` -> 1.
- Dispatch: help/version short-circuit; positional count rules; pack/clean
  require output; validate rejects `--strict --compat`; option matrix matches
  source (except replay-only leak below).
- Batch aggregation: inspect/validate summary counts and exit codes (2 if any
  Usage/Io, else 1 if any Data/invalid/failed, else 0); clean dropped sum +
  kept == records.
- `detect_format`: ZIP local/EOCD magic -> wacz, gzip magic -> warc.gz, `WARC/`
  magic -> warc, magic wins over extension, extension fallback is
  case-insensitive, unrecognized -> Data error.
- `derive_warc_filename`: empty basename -> empty; otherwise bare filename with
  the documented suffix rules; `find_main_page`: first response with both
  url+date, else first response with either, else `(None, None)`.
- JSON contracts: inspect `sum(types) == records`, offsets empty iff no records,
  first <= last, min <= max, total record bytes >= payload bytes; validate
  `valid == (error_count == 0)`, counts match diagnostics; clean dropped sum +
  kept == records; pack/verify fields; replay request `length == end - start +
  1`, `stats.fetched_bytes == sum(request lengths)` (0-0 probe excluded),
  `request_count == len(requests)`, `round_trips <= request_count`, bandwidth
  pct in `[0,100]`.

## SMT proofs (`smt_proofs.py`)

23 z3 checks in 8 proof groups, all `PROVED` (plus one `SAT` tightness
witness):

- P1 `next_segment_end` progress and bounds.
- P2 segment slice sum/bounds for `n = 2..6`.
- P3 reassemble 2 GiB overflow check equivalence.
- P4 SimHash 4x16-bit pigeonhole (`hamming <= 3` leaves an equal band) and
  tightness at 4 bits.
- P5 WACZ cumulative index limit, CDXJ range equivalence, manifest wire guard,
  `max_total_manifest` overflow guard.
- P6 remote accounting preservation (wire, manifest bytes, round trips with
  slack, bandwidth pct bounds).
- P7 MinHash rows-per-band `>= 2` and recall in `[0,1]` for four `(r,b)`
  configurations.
- P8 14-digit timestamp lexical order equals chronological order.

## Counterexamples (45 recorded)

All are reproducible from the models; `probe` marks findings re-probed against
the MoonBit code in this pass.

| ID | Finding | Class |
| --- | --- | --- |
| V3-CE1 | `resolve_revisits` resolves `ByRecordId` a bogus revisit digest when the target is segmented/truncated and omits `WARC-Payload-Digest` (`vrh` maps inconclusive `vdp` `None` to `Some(true)`) | leniency bug |
| V3-CE2 | Same leniency when the referenced HTTP response target is unparseable and omits `WARC-Payload-Digest` | leniency bug |
| V6-CE1 | `validate_archive` emits no diagnostic for a revisit with bogus digest against a same-URI segmented/truncated target lacking `WARC-Payload-Digest`; non-segmented target warns `UNRESOLVED_REVISIT` | leniency bug |
| V4-CE2 | Compat diagnostics are not a same-code subset: strict `INVALID_HTTP_PAYLOAD` becomes compat `HTTP_REQUEST_LINE_WITHOUT_VERSION` (documented code change) | design note |
| V5-CE1 | Duplicate-ID segmented origin with no continuations is skipped by the cross-record loop; only `DUPLICATE_RECORD_ID` is emitted, `INCOMPLETE_SEGMENTED_RECORD` is missing | validation gap |
| V5-CE2 | Diagnostics are emitted pass-1 record order then cross-record origin order, so `record_index` is not monotonic (origin idx 1 before continuation idx 0) | ordering contract |
| V8-CE1 | CLI compat `append_truncated_warning` appends `record_index = -1`, violating the library `record_index in [0, record_count)` invariant | contract violation |
| S5-CE1 | `validate_archive` accepts HEAD + concurrent GET with empty chunked body and `sha256("")` (0 errors, 0 warnings); `reassemble_segments` rejects with `PayloadDigestMismatch` because segment's `is_explicit_bodiless` includes `!has_body_req` and validate's does not | validate/segment drift (probe) |
| S6-CE1 | `validate_archive` accepts standalone 200 empty chunked body with `sha256("")` and only Warning `INVALID_HTTP_CHUNKED_BODY`; `reassemble_segments` rejects with `PayloadDigestMismatch` (no empty-chunked fallback in segment) | validate/segment drift (probe) |
| S3-CE1 | `segment_record` preserves a producer-quirk `WARC-Payload-Digest` matching raw chunked body; `reassemble_segments` strictly verifies de-chunked entity and fails | roundtrip gap |
| S4-CE1 | Same for a stale `Content-Length` raw-body digest | roundtrip gap |
| W1-CE1 | `package_wacz` writes empty/whitespace `mainPageUrl`/`mainPageDate`, but `verify_wacz` rejects them | package/verify drift (probe) |
| W2-CE1 | `verify_wacz` extracts STORE archive with limit `raw.length()`; CLI `load_wacz` uses default 64 MiB, so >64 MiB STORE WACZ verifies but CLI inspect/validate/index/clean fail | limit drift |
| W2-CE2 | `verify_wacz` slice limits are `slice.length()`; CLI `scan_warc_stream` uses 64 KiB header / 64 MiB payload | limit drift |
| W3-CE1 | Non-string `title`: verify rejects, remote ignores | manifest drift |
| W3-CE2 | Duplicate JSON keys in `datapackage.json`: verify rejects, remote accepts | manifest drift |
| W3-CE3 | Whitespace-only `wacz_version`: verify trims/rejects, remote accepts | manifest drift |
| W3-CE4 | Empty `mainPageUrl`: verify rejects, remote ignores | manifest drift |
| W3-CE5 | Missing resource `name`: verify rejects, remote ignores | manifest drift |
| W3-CE6 | Non-string pages `title`: verify rejects, remote ignores | manifest drift |
| W3-CE7 | Invalid CDXJ timestamp: verify accepts, remote `parse_line` rejects | manifest drift |
| W3-CE8 | Empty CDXJ `url`: verify rejects, remote accepts | manifest drift |
| W3-CE9 | Duplicate CDXJ JSON keys: verify rejects, remote accepts | manifest drift |
| W3-CE10 | Cumulative index 64 MiB + 1: verify accepts (128 MiB limit), remote default rejects (64 MiB) | limit drift |
| W3-CE11 | Non-archive resource 16 MiB + 1: verify accepts (64 MiB), remote default rejects (16 MiB) | limit drift |
| W3-CE2b | Duplicate `datapackage-digest.json` keys: verify rejects, remote accepts | manifest drift |
| W3-CE2c | Duplicate `pages.jsonl` keys: verify rejects, remote accepts | manifest drift |
| W3-CE4b | Whitespace `mainPageDate`: verify rejects, remote ignores | manifest drift |
| W3-CE4c | Non-string `mainPageUrl`: verify rejects, remote ignores | manifest drift |
| W3-CE12 | DEFLATE archive: verify supports, remote replay rejects (STORE-only) | documented limitation |
| W3-CE13 | Default limits differ: index 128 MiB vs 64 MiB, resource 64 MiB vs 16 MiB, remote replay compressed 32 MiB | limit drift |
| W6-CE1 | Bare 32-char MD5 hex is normalized as `sha1:` (Base32 SHA-1), so it fails parse or is compared as SHA-1 | digest ambiguity |
| W6-CE2 | Bare 56-char digest is normalized as `sha256:`, but sha256 parser accepts only 52/43-44/64 | digest ambiguity |
| C3-CE1 | SimHash 4-band LSH bound is tight: 4 differing bits (one per band) share no band key | design bound |
| C4-CE1 | Explicit `bands=2, num_perm=4, threshold=0.5` misses A/B with exact Jaccard 0.5; auto bands returns 0 and falls back to exact scan | design tradeoff |
| C5-CE1 | `pipeline/filter.mbt` rejects 17-digit CDXJ timestamps, so `date_from`/`date_to` with 17-digit timestamps match nothing while remote/replay accept them | filter drift |
| C7-CE1 | `align_utf8_cut` differs on invalid lead bytes: html treats C0/C1 as 2-byte and F5-F7 as 4-byte; export treats only C2-DF/F0-F4 | drift |
| C7-CE2 | html `align_utf8_cut` does not clamp `cut` to `data.length()`; export clamps | drift |
| L2-CE1 | Replay-only `--timestamp`/`--tail-bytes` are accepted by inspect/validate/index/pack/verify/clean | CLI option leak |
| L7-CE1 | `pick_latest_timestamp` uses MoonBit `String::compare` (shortlex), so 17-digit 08:59:59.999 beats 14-digit 09:00:00 | ordering bug (probe) |
| L7-CE2 | `pick_latest_timestamp` requires exact URL; equivalent-but-differently-cased URL yields `""`, then `lookup_closest` picks `matches[0]` (earliest) | fallback bug |
| L8-CE1 | `resolve_redirect_url` does not resolve dot segments (`../c` -> `/a/../c`) | redirect bug (known MOON-20 P2) |
| L8-CE2 | Query-only Location `?q=1` drops the last path segment | redirect bug |
| L8-CE3 | Fragment-only Location `#frag2` drops the last path segment | redirect bug |
| L8-CE4 | Base without path (`https://example.org`) + relative `x` yields `https://x` | redirect bug |

## Undecided / out of scope

- Full HTML5 parsing/tokenization equivalence between `corpus/html.mbt` and
  WHATWG/browser parsers: not modeled; only entity decoding, UTF-8 cut, and
  language classification are modeled.
- Full JSON, ZIP, and gzip/deflate semantics: delegated to the standard
  library/packages; models abstract them as booleans/byte lengths and pin the
  relevant limits and error branches.
- Probabilistic LSH false negatives for auto-selected MinHash bands: the model
  proves the theoretical recall target and exact-scan fallback, not zero
  false negatives for arbitrary signatures; explicit bands can miss (C4-CE1).
- Model-vs-code refinement: the Python models are hand-written abstractions.
  `check_code_anchors.py` pins constants, function names, and key lines, but
  there is no mechanical extraction/refinement proof from MoonBit semantics.
- Full WARC header validation: the 40 diagnostic codes are inventoried and
  selected rules modeled; every trigger condition of every code is not
  exhaustively modeled.
- Full HTTP chunked/Content-Length decoder behavior: abstracted as
  `body_kind`/`digest_target`; the `http_payload` package itself is not modeled.
- Full corpus tokenization, SimHash/MinHash hash functions, and HTML text
  extraction quality: modeled at signature/band/stat level, not hash outputs.
- Network replay transport, redirect loop hop limits, and HTTP server behavior:
  only URL resolution and JSON/accounting contracts are modeled.

## Reproduction

```bash
bash verification/invariants/pipeline/run.sh
```

Individual models can be run directly, e.g. `python3
verification/invariants/pipeline/wacz_model.py`. `smt_proofs.py` prints `SKIP`
when `z3` is not on `PATH`.
