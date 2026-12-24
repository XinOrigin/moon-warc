# Common Crawl Quickstart (3 commands)

Verify a real Common Crawl WARC segment with `moon-warc` in three commands.
The example uses the small `robotstxt` segment from `CC-MAIN-2025-38`
(1.9 MB, 1,759 records); the same commands work on main crawl segments
(~0.9–1.0 GB each).

```bash
curl -fsSL -o cc-robotstxt.warc.gz https://data.commoncrawl.org/crawl-data/CC-MAIN-2025-38/segments/1757047532641.17/robotstxt/CC-MAIN-20250905112101-20250905142101-00000.warc.gz
moon run cmd/moon-warc --target native -- inspect cc-robotstxt.warc.gz
moon run cmd/moon-warc --target native -- validate cc-robotstxt.warc.gz --json
```

Verified output on 2026-12-24:

```text
File: cc-robotstxt.warc.gz
Format: warc.gz
Size: 1891879 bytes
Records: 1759
Types:
  warcinfo: 1
  request: 879
  response: 879
Offsets:
  first: 0
  last: 1889805
  total_record_bytes: 1891879
  total_payload_bytes: 2573252
  min_record_length: 425
  max_record_length: 492862

{"file":"cc-robotstxt.warc.gz","format":"warc.gz","mode":"strict","valid":true,"record_count":1759,"error_count":0,"warning_count":0,"diagnostics":[]}
```

## Next steps

Index the segment to CDXJ (or CDX-11):

```bash
moon run cmd/moon-warc --target native -- index cc-robotstxt.warc.gz | head -3
```

```text
ag,hmw)/robots.txt 20250905112154 {"url":"https://hmw.ag/robots.txt","mime":"text/plain","status":"200","digest":"sha1:RKJ77EASWQ6U27QCKANJ6FGAAQ3235RS","length":"692","offset":"646173","filename":"cc-robotstxt.warc.gz","warc-type":"response"}
ai,liteworker)/robots.txt 20250905114909 {"url":"https://liteworker.ai/robots.txt","mime":"text/plain","status":"200","digest":"sha1:2NMZESEGKN74PN5Z7C3LSMGHCJQO7CA6","length":"814","offset":"738873","filename":"cc-robotstxt.warc.gz","warc-type":"response"}
app,nokumo,web-5)/robots.txt 20250905112558 {"url":"https://web-5.nokumo.app/robots.txt","status":"500","digest":"sha1:3I42H3S6NNFQ2MSVX7XZKYAYSCX5QBYJ","length":"520","offset":"985798","filename":"cc-robotstxt.warc.gz","warc-type":"response"}
```

Pack it as WACZ 1.1.1, verify it, and replay it in ReplayWeb.page:

```bash
moon run cmd/moon-warc --target native -- pack cc-robotstxt.warc.gz \
  -o cc-robotstxt.wacz \
  --title "Common Crawl CC-MAIN-2025-38 robotstxt sample" \
  --url "https://hmw.ag/robots.txt" \
  --date "2025-09-05T11:21:54Z"
moon run cmd/moon-warc --target native -- verify cc-robotstxt.wacz --json
```

`verify` reports `valid: true`, `wacz_version: "1.1.1"`, `entry_count: 5`,
`page_count: 3`, `cdxj_entry_count: 879`, and `range_verified_records: 879`.
See [`REPLAYWEB.md`](REPLAYWEB.md) for the replay screenshots and steps.

## Main crawl segments

Main crawl segments are listed in `warc.paths.gz` for each collection, e.g.:

```bash
curl -fsSL https://data.commoncrawl.org/crawl-data/CC-MAIN-2025-38/warc.paths.gz | gzip -dc | head -1
# crawl-data/CC-MAIN-2025-38/segments/1757047532641.17/warc/CC-MAIN-20250905112101-20250905142101-00000.warc.gz
```

Prepend `https://data.commoncrawl.org/` and download the segment, then run the
same `inspect` / `validate` / `index` / `pack` commands. `moon-warc` streams
`.warc.gz` in 64 KiB chunks, so memory stays bounded even for ~1 GB segments.
Use `--compat` only when you need the documented compatibility profile for
known producer quirks; strict mode is the default.

## WET `conversion` archives

Common Crawl WET (`wet.paths.gz`) archives contain `conversion` records whose
`WARC-Refers-To` points at the source `response` in the companion WARC file.
Validating a standalone WET archive therefore does not emit
`UNRESOLVED_REFERS_TO` for `conversion` records (the `<...>` syntax is still
checked, and `revisit`/other record types still warn). A sweep of 38 real
Common Crawl samples across 8 crawls (86,901 records, including the full
31.6 MB `CC-MAIN-2025-38` segment and the 73.2 MB `CC-MAIN-2025-30` WET
segment) validates with 0 errors / 0 warnings in both strict and compat modes;
`warcio check` agrees on all 38 files. See [`INTEROP.md`](INTEROP.md) for the
remaining SURT/CDXJ differences.

## Library usage

To use `moon-warc` from your own MoonBit project instead of the CLI, see
[`CONSUMER.md`](CONSUMER.md). For the full downstream demo, run
`bash scripts/demo_ecosystem.sh`.
