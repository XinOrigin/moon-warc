# Core package implicit invariants

Deterministic, dependency-light models of implicit invariants in the core
`moon-warc` packages: `header`, `codec`, `gzip`, `zip`, `digest`, `surt`,
`cdxj`, and `http_payload`.

The models are Python re-implementations of the MoonBit logic, paired with
SMT-LIB checks run through the `z3` CLI where a bounded arithmetic/coverage
property benefits from a solver proof. They are **not** a proof of the MoonBit
implementation itself; every reported counterexample was additionally
reproduced against the MoonBit code with temporary probe tests (probes were
run in a scratch copy and are not committed, because this change only adds
files under `verification/invariants/`).

## Run

```bash
bash verification/invariants/core/run.sh
```

Requirements: `python3` (tested with 3.12.3) and optionally `z3` on `PATH`
(tested with 4.8.12). Without `z3`, SMT checks print `SKIP` and the rest of
the models still run. The suite is deterministic and completes in about 2-3
seconds on the shared 8-core/16 GB device.

Exit status is 0 when all model checks pass. Counterexamples are expected
findings, not test failures: each is printed with its input, actual/expected
behavior, source location, severity, and MoonBit probe evidence.

## Files

| File | Scope |
| --- | --- |
| `checklib.py` | Tiny check harness and optional z3 CLI wrapper |
| `header_model.py` | `header/date.mbt`, `header/header.mbt` |
| `digest_model.py` | `digest/*.mbt` |
| `surt_model.py` | `surt/surt.mbt` |
| `cdxj_model.py` | `cdxj/cdxj.mbt` |
| `http_payload_model.py` | `http_payload/http_payload.mbt` |
| `codec_model.py` | `codec/reader.mbt` |
| `gzip_model.py` | `gzip/*.mbt` |
| `zip_model.py` | `zip/zip.mbt`, `zip/range_plan.mbt` |
| `run.sh` | Runs all eight models in a fixed order |

## Verified invariants (model checks)

38 model checks pass, 0 fail, 16 counterexamples are reported.

- **header**: calendar month lengths/leap years and `WarcDate`/`CDXJ` 14-digit
  parse-format roundtrips; `parse_nonneg_int32/64` boundaries, randomized
  inputs, and a z3 proof that the overflow guards are equivalent to the
  intended bounds; `WarcHeader` parse/serialize/fold/Content-Length matrix.
- **digest**: base32/base64/hex roundtrips and exhaustive fail-closed checks for
  short malformed inputs (1..3 base32 chars, 1..2 base64 chars); WARC digest
  algorithm/encoding matrix and `verify` parity with Python `hashlib`.
- **surt**: `parse_uri` valid/invalid matrix; `normalize_uri` idempotence and
  canonical forms; `sort_query` total order and idempotence; IPv4/host
  normalization; IPv6 RFC 5952 canonicalization against Python `ipaddress`;
  percent-encoding and `to_surt` examples.
- **cdxj**: `timestamp_to_epoch_seconds` against `datetime` for every day in
  2000..2399, boundary years, and every second of leap days; 14..17 digit
  timestamp validation matrix; `parse_line` JSON/field matrix plus a z3 proof
  of the `parse_int64_string` guard; `compare_entries` total order and
  transitivity; `lower_bound`/`lookup_exact`/`lookup_prefix`/`lookup_closest`
  compared with brute force.
- **http_payload**: header splitting and response status/header/1xx matrix;
  request line/header matrix; Transfer-Encoding, chunk-size parsing, and
  chunked decode/roundtrip (valid, malformed, random); Content-Length and
  entity/request body extraction matrix.
- **codec**: `scan_all`/`parse_all` roundtrip, offsets, record lengths, limits
  boundaries, and malformed inputs; `WarcReader` chunk invariance (1-byte and
  random chunking), limits, `finish`, and sticky errors; z3 proofs for
  `checked_add_i64` and the compressed-member formula.
- **gzip**: CRC-32 standard vectors, incremental parity, and zlib comparison;
  exhaustive DEFLATE length (3..258) and distance (1..32768) LUT checks; Huffman
  build accept/reject rules; `compute_code_lengths_into` randomized/adversarial
  Kraft equality and `max_bits`; gzip member header/trailer/FHCRC/limit matrix.
- **zip**: `ByteRange`/`checked_add_nonneg`/`plan_tail_probe` with z3 proofs;
  path validation and `encode_store_zip` determinism/roundtrip; remote EOCD/CD
  planning, `plan_entry_fetch`, `parse_lfh_data_offset`, extraction, and
  `plan_store_member_range`; z3 coverage proof for `plan_entry_fetch`.

## Counterexamples (16)

### header

1. **header-value-ctl-accepted** (low-medium) — `WARC/1.1\r\nX-Test: a\x01b\x7fc`.
   `WarcHeader::parse` returns `Ok` and preserves `\x01` and DEL in the value;
   serialize also preserves both bytes. Expected: reject or sanitize CTL
   (0x00-0x1F) and DEL (0x7F), not only NUL/CR/LF. Source:
   `header/header.mbt` `WarcHeader::parse` / `sanitize_header_value`.
   MoonBit probe: `HDR_CTL_OK val=a\u0001b\x7fc`.

### surt

2. **surt-host-comma-collision** (high) — `http://a,b.com/` and
   `http://b.a.com/` both produce `com,a,b)/`. A raw comma in a host label
   collides with the SURT label separator. Source: `surt/surt.mbt`
   `surt_host` / `percent_encode_surt_component` / `to_surt`.
   MoonBit probe: both inputs print `com,a,b)/`.
3. **surt-host-paren-ambiguity** (medium) — `http://a)b.com/` produces
   `com,a)b)/`; the host terminator `)` is not escaped, so the host/path
   boundary is ambiguous. Source: `surt/surt.mbt` `surt_host`.
   MoonBit probe: `SURT http://a)b.com/ => com,a)b)/`.
4. **surt-empty-path-segment-collapse** (medium) —
   `to_surt("http://example.com/a//b") == to_surt("http://example.com/a/b") ==
   "com,example)/a/b"` and `to_surt("http://example.com//") ==
   to_surt("http://example.com/") == "com,example)/"`, while `normalize_uri`
   preserves `http://example.com/a//b`. Distinct RFC 3986 paths collapse to
   one SURT key. Source: `surt/surt.mbt` `normalize_path` / `to_surt`.
   MoonBit probe: `SURT http://example.com/a//b => com,example)/a/b`;
   `NORM_DOUBLE=http://example.com/a//b`.
5. **surt-ipv4-mapped-ipv6-hex-only** (low) —
   `http://[::ffff:192.0.2.1]/` becomes `[::ffff:c000:201])/` and
   `normalize_uri` returns `http://[::ffff:c000:201]/`. RFC 5952 §5 says
   IPv4-mapped addresses SHOULD use dotted-quad mixed notation. Source:
   `surt/surt.mbt` `canonicalize_ipv6_literal`. MoonBit probe:
   `SURT_V6 http://[::ffff:192.0.2.1]/ => [::ffff:c000:201])/`.
6. **surt-dot-segment-trailing-slash** (medium-low) —
   `to_surt("http://example.com/a/b/..") == "com,example)/a"` while
   `normalize_uri` returns `http://example.com/a/` and
   `to_surt(normalize_uri(...)) == "com,example)/a/"`; `/a/b/.` similarly
   gives `com,example)/a/b` vs `com,example)/a/b/`. `to_surt` is not
   congruent with `normalize_uri` for dot-segment paths ending in `/.` or
   `/..`. Source: `surt/surt.mbt` `normalize_path` vs
   `remove_dot_segments_rfc3986`. MoonBit probe: `SURT4 .../a/b/.. =>
   com,example)/a; NORM4 => http://example.com/a/`.
7. **surt-normalize-uri-raw-space** (low-medium) —
   `normalize_uri("http://exa mple.com/a b?q=x y#f g")` returns the input
   unchanged with raw spaces, while `to_surt` escapes them as `%20`.
   `normalize_uri` does not produce a valid RFC 3986 URI for this input.
   Source: `surt/surt.mbt` `normalize_uri` / `normalize_percent_encoding`.
   MoonBit probe: `NORM_SPACE=http://exa mple.com/a b?q=x y#f g`.

### cdxj

8. **cdxj-lookup-closest-17-digit-entry** (medium-high) — entries
   `20261125120000100` and `20261125120000900`, target
   `20261125120000800`: returns the first entry (100 ms away) instead of the
   second (700 ms away). `lookup_closest` only compares 14-digit timestamps
   even though `is_valid_cdxj_timestamp`/`parse_line` accept 14..17 digits.
   Source: `cdxj/cdxj.mbt` `timestamp_to_epoch_seconds` /
   `is_valid_cdxj_timestamp` / `lookup_closest`. MoonBit probe:
   `CLOSEST_17=20261125120000100`.
9. **cdxj-lookup-closest-17-digit-target** (medium-high) — entries
   `20261125120000` and `20261125120010`, target `20261125120009000`:
   returns the first entry (1 s away) instead of the second (9 s away).
   Source: `cdxj/cdxj.mbt` `timestamp_to_epoch_seconds` / `lookup_closest`.
   MoonBit probe: `CLOSEST_TARGET17=20261125120000`.
10. **cdxj-lookup-closest-15-16-digit-entry** (medium) — entries
    `202611251200001` and `202611251200009`, target `20261125120000`:
    returns the first entry; `timestamp_to_epoch_seconds` returns `None` for
    15/16/17-digit timestamps, so `lookup_closest` falls back to the first
    candidate. Source: `cdxj/cdxj.mbt` `is_valid_cdxj_timestamp` /
    `timestamp_to_epoch_seconds` / `lookup_closest`. MoonBit probe:
    `CLOSEST_ENTRY15=202611251200001`.

### http_payload

11. **http-request-target-htab-accepted** (medium-low) —
    `GET /a\tb HTTP/1.1\r\nHost: x\r\n\r\n` returns `Ok` with target
    `/a\tb`. RFC 9112 request-target grammar does not allow HTAB;
    `is_valid_http_field_value` allows HTAB because it is also used for header
    values. Source: `http_payload/http_payload.mbt` `parse_http_request` /
    `is_valid_http_field_value`. MoonBit probe: `TAB_TARGET_OK target=/a\tb`.

### codec

12. **codec-multi-record-gzip-member-output-cap** (high) — six resource
    records (header block 278 B, payload 100 B, total plain 2292 B) in one
    gzip member with limits `{max_header_bytes: 288, max_payload_bytes: 100}`:
    `max_member_output` is 1412 B, so `parse_all_gz` returns
    `LimitExceeded("decompressed stream exceeds max_output_bytes limit")`
    while `parse_all` returns `Ok(6)`. The member cap formula assumes one
    record per member. Source: `codec/reader.mbt`
    `max_member_output_i64_for_limits` / `scan_all_gz` / `WarcGzReader`.
    MoonBit probe: `HDR_LEN=278 TOTAL_PLAIN=2292 MAX_OUT=1412 PARSE_GZ_ERR
    LimitExceeded(...) PARSE_PLAIN_OK count=6`.

### zip

13. **zip-remote-overlap-ignores-lfh-extra** (high) — 187 B ZIP: entry A
    LFH@0 with `extra_len=20` (span 0..51), entry B LFH@40..71, CD@71.
    Local `ZipArchive::parse` rejects with `InvalidArchive("overlapping ZIP
    entries detected in Central Directory (0..51 overlaps 40..71)")`; remote
    `parse_remote_central_directory` returns `Ok(2)` and
    `parse_lfh_data_offset(A)=51`, overlapping B's LFH. Remote overlap spans
    omit LFH `extra_field_length`. Source: `zip/range_plan.mbt`
    `parse_remote_central_directory` `min_end` vs `zip/zip.mbt` `parse`
    `entry_spans`. MoonBit probe: `OVERLAP_LOCAL_ERR ...;
    OVERLAP_REMOTE_OK count=2; OVERLAP_REMOTE_A_DATA_OFF=51`.
14. **zip-remote-extra-field-length-semantics** (high) — 410 B ZIP with LFH
    `extra_len=300`, CDFH `extra_len=0`, data 10 B, `cd_offset=341`.
    Local parse reports `extra_field_length=300, data_offset=331`; remote
    reports `extra_field_length=0`, so `plan_entry_fetch` with default slack
    256 plans range 0..296 and `extract_from_lfh_window` returns
    `TruncatedEntry("fetched LFH window too small for ZIP entry a")`. Remote
    `ZipEntryMeta.extra_field_length` uses CDFH extra length instead of LFH
    extra length. Source: `zip/range_plan.mbt`
    `parse_remote_central_directory` vs `zip/zip.mbt` `parse`. MoonBit probe:
    `LOCAL_EXTRA=300 LOCAL_DATA_OFF=331; REMOTE_EXTRA=0;
    REMOTE_FETCH_RANGE=0..296; REMOTE_EXTRACT_ERR TruncatedEntry(...)`.
15. **zip-remote-cd-bounds-ignore-lfh-extra** (medium) — 119 B ZIP: LFH@0
    name `a`, `extra_len=100`, `comp_size=10`, CD@50. Local parse rejects
    with `TruncatedEntry("ZIP entry data exceeds archive bounds: a")`; remote
    parse returns `Ok(1)` because its CD bounds check omits LFH extra length.
    Source: `zip/range_plan.mbt` `parse_remote_central_directory`
    `avail_before_cd`/`min_end`. MoonBit probe: `BOUNDS_LOCAL_ERR ...;
    BOUNDS_REMOTE_OK count=1`.
16. **zip-remote-rejects-empty-archive** (low) — 22 B valid empty ZIP
    (`encode_store_zip([])`): local `ZipArchive::parse` returns `Ok(0
    entries)`; remote `parse_remote_eocd` returns `InvalidArchive("ZIP archive
    has empty Central Directory")`. Source: `zip/range_plan.mbt`
    `parse_remote_eocd` `cd_size <= 0` check vs `zip/zip.mbt` `parse`.
    MoonBit probe: `EMPTY_LEN=22; EMPTY_LOCAL_OK count=0; EMPTY_REMOTE_ERR
    InvalidArchive("ZIP archive has empty Central Directory")`.

## Open questions and limits

These are recorded separately from the 16 confirmed counterexamples because
they may be intentional or documented behavior:

- **Mixed negative `ReaderLimits`**: `{max_header_bytes: -1, max_payload_bytes:
  64}` makes `max_member_output_i64_for_limits` and
  `max_compressed_member_for_limits` return `-1`. A probe with 20 records of
  10 B payload (5800 B plain, 373 B gzip) returned `parse_all_gz => Ok(20)`;
  the positive `max_payload_bytes` does not bound total member output when
  another limit is negative. Existing tests treat negative limits as
  "unlimited" and only check single-record positive-half limits. This is a
  resource-limit gap, not counted as a confirmed bug.
- **HTTP 1xx interim cap**: the parser skips at most 8 interim 1xx responses;
  with 9 interim responses plus a final 200 it returns the 9th 100 response.
  The model verifies this bounded behavior; whether the cap should be higher
  or an error is a design question.
- **HTTP request-target obs-text**: targets containing bytes >= 0x80 (for
  example `/a\x80b`) are accepted and `decode_lossy` to `/a\ufffdb`.
  This is lenient input validation, not counted as a confirmed counterexample.
- **ZIP remote method 99**: remote parse rejects unsupported method 99 with
  `UnsupportedMethod`, while local parse defers the method check to
  extraction. The API timing differs, but no corruption was demonstrated.
- **Judgment calls**: whether WARC header CTL values are a bug (low-medium);
  whether SURT empty-path-segment collapse and dot-segment trailing-slash
  behavior are intentional; whether IPv4-mapped IPv6 hex-only notation is an
  acceptable deviation from RFC 5952's SHOULD; whether `normalize_uri` should
  reject raw spaces; whether CDXJ 15/16/17-digit timestamps should support
  millisecond-level `lookup_closest`; whether remote ZIP should accept empty
  archives; and whether remote `extra_field_length` semantics are acceptable
  because `WaczRemoteSession` retries on `TruncatedEntry` (the zip-layer API
  inconsistency still reproduces).

## Fidelity note

The Python models mirror the MoonBit control flow and constants for the
checked paths, and the z3 proofs cover the header integer guards, codec
`checked_add_i64` and compressed-member formula, and ZIP `ByteRange` /
`checked_add_nonneg` / `plan_entry_fetch` coverage. The 16 counterexamples
above were reproduced with temporary MoonBit probe tests in a scratch copy of
the repository; those probes are intentionally not part of this change.
