# Interop Fixtures Manifest

This directory contains small, license-clean real-world WARC/WACZ/CDXJ fixtures used by
`scripts/verify_interop.py` and documented in `docs/INTEROP.md`. The machine-readable
source of truth is [`MANIFEST.json`](MANIFEST.json); this file is a human-readable summary.

- Generated: 2026-12-24
- Pinned reference tools: `warcio==1.8.2`, `wacz==0.6.0`, `cdxj-indexer==1.5.0`
- Total size: ~292 KiB (24 fixtures)
- Verify: `python3 scripts/verify_interop.py` (see `docs/INTEROP.md` for install hints)

## Provenance and integrity

| Fixture | Kind | Bytes | SHA-256 | License | Source |
| --- | --- | ---: | --- | --- | --- |
| `warcio/example.warc` | warc | 5120 | `5cc2724ab2969d5fd00a9b9293cce2a50ba0471ea03822e03f513715171ca0d3` | Apache-2.0 | https://raw.githubusercontent.com/webrecorder/warcio/65a4f78a981760af1a57f9a4ed441803937a5691/test/data/example.warc |
| `warcio/example.warc.gz` | warc.gz | 3816 | `5144459799b3bcb894d5143e0d8171c20c591a41733608e8392346e95e0bcf6b` | Apache-2.0 | https://raw.githubusercontent.com/webrecorder/warcio/65a4f78a981760af1a57f9a4ed441803937a5691/test/data/example.warc.gz |
| `warcio/example-resource.warc.gz` | warc.gz | 1779 | `9d3f830f757a3733d56de5b76b5a3ccabb5de4cfdfed2559205b9c719ee6cbdb` | Apache-2.0 | https://raw.githubusercontent.com/webrecorder/warcio/65a4f78a981760af1a57f9a4ed441803937a5691/test/data/example-resource.warc.gz |
| `warcio/example-iana.org-chunked.warc` | warc | 8831 | `539c746feb63bd12da81375485e906115b874899d68e4f190f5d70d1785c3933` | Apache-2.0 | https://raw.githubusercontent.com/webrecorder/warcio/65a4f78a981760af1a57f9a4ed441803937a5691/test/data/example-iana.org-chunked.warc |
| `warcio/example-trunc.warc` | warc | 3370 | `2f14d2a2ff6ce39a2f76ecd806a838793c33a8a3bd8d1f02868de65b1e1ef908` | Apache-2.0 | https://raw.githubusercontent.com/webrecorder/warcio/65a4f78a981760af1a57f9a4ed441803937a5691/test/data/example-trunc.warc |
| `warcio/example-digest.warc` | warc | 3672 | `bfaf8596b743a8fc018abe7fd47f8e63598dd126f77cebe7142dd896c09f96cd` | Apache-2.0 | https://raw.githubusercontent.com/webrecorder/warcio/65a4f78a981760af1a57f9a4ed441803937a5691/test/data/example-digest.warc |
| `warcio/example-space-in-target-uri.warc.gz` | warc.gz | 583 | `86e0039c4dadb395a1ba1101b964e2524771bbadd9837af1fd1f3ef1c873b5f4` | Apache-2.0 | https://raw.githubusercontent.com/webrecorder/warcio/65a4f78a981760af1a57f9a4ed441803937a5691/test/data/example-space-in-target-uri.warc.gz |
| `warcio/example-wget-bad-target-uri.warc.gz` | warc.gz | 3267 | `46c5ac2c893a5e2036b45821ca373fcb3c57bb4de69ea47bb5a18878248a1fa0` | Apache-2.0 | https://raw.githubusercontent.com/webrecorder/warcio/65a4f78a981760af1a57f9a4ed441803937a5691/test/data/example-wget-bad-target-uri.warc.gz |
| `warcio/example-bad-non-chunked.warc.gz` | warc.gz | 2113 | `2fb33d4b5c6fb2739fbe7d46c60e72b432a44facb456134f0125d5e8faf6d74a` | Apache-2.0 | https://raw.githubusercontent.com/webrecorder/warcio/65a4f78a981760af1a57f9a4ed441803937a5691/test/data/example-bad-non-chunked.warc.gz |
| `warcio/example-bad.warc.gz.bad` | warc | 1950 | `1031dd5e89139b2195863a934aa2d27e2a525c675ad90bf3ccab470953f46e22` | Apache-2.0 | https://raw.githubusercontent.com/webrecorder/warcio/65a4f78a981760af1a57f9a4ed441803937a5691/test/data/example-bad.warc.gz.bad |
| `warcio/example-wrong-chunks.warc.gz` | warc.gz | 1575 | `1f563e1b9ac122efff45b3002928ff873bd84db64dd70b1b00c81dd1a1875160` | Apache-2.0 | https://raw.githubusercontent.com/webrecorder/warcio/65a4f78a981760af1a57f9a4ed441803937a5691/test/data/example-wrong-chunks.warc.gz |
| `warcio/post-test.warc.gz` | warc.gz | 3593 | `4a889c4d15f5624557f5fad4026b4346f33c514f0aae1e18c7823b4c6943dce4` | Apache-2.0 | https://raw.githubusercontent.com/webrecorder/warcio/65a4f78a981760af1a57f9a4ed441803937a5691/test/data/post-test.warc.gz |
| `py-wacz/example-resource.warc.gz` | warc.gz | 1537 | `93b52b397872d2de60357d67ef76059274da9317363fb30c8b36a413e1021a9c` | MIT | https://raw.githubusercontent.com/webrecorder/py-wacz/v0.6.0/tests/fixtures/example-resource.warc.gz |
| `py-wacz/generated-example.wacz` | wacz | 7061 | `06086ea1b1e5afd77c96cd6140c278cc7da12581f65d4875692832d51c3808d6` | MIT | generated locally by wacz 0.6.0 from fixtures/interop/warcio/example.warc |
| `py-wacz/valid_example_2.wacz` | wacz | 4559 | `f8a3fc207be1d0822c3f5a001e589afd362140a54feda1183634239dc599f762` | MIT | https://raw.githubusercontent.com/webrecorder/py-wacz/v0.6.0/tests/fixtures/valid_example_2.wacz |
| `py-wacz/invalid_example_1.wacz` | wacz | 485 | `7204852a23250eb5438ce6c30d4c7157c8361d05774751cf629dd99378776ef4` | MIT | https://raw.githubusercontent.com/webrecorder/py-wacz/v0.6.0/tests/fixtures/invalid_example_1.wacz |
| `replayweb/example.wacz` | wacz | 163224 | `c544f0dee8ea4b22c6e48f5a872fcac00e3909c67d31104327d0f13fb3afae7a` | AGPL-3.0 (repository); sample WACZ recording data | https://raw.githubusercontent.com/webrecorder/replayweb.page/main/mkdocs/site/docs/examples/example.wacz |
| `replayweb/iframetest.wacz` | wacz | 6148 | `12be31d28491037f2accdaeff46e1a83bcd3ba2c7dc7ee447e851fc2bfff3ed3` | AGPL-3.0 (repository); sample WACZ recording data | https://raw.githubusercontent.com/webrecorder/replayweb.page/main/mkdocs/site/docs/examples/iframetest.wacz |
| `commoncrawl/cc-main-2025-38-excerpt.warc.gz` | warc.gz | 6709 | `3cb0ce9fe1e86a72bbff470e2a06bdcee82b4e8c54c2e8df792950f0c2bdc51e` | Common Crawl Terms of Use (public crawl data) | https://data.commoncrawl.org/crawl-data/CC-MAIN-2025-38/segments/1757047532641.17/warc/CC-MAIN-20250905112101-20250905142101-00000.warc.gz |
| `internetarchive/ia-blackbook-excerpt.warc.gz` | warc.gz | 11823 | `cf81f4b3b479021aeede67383df9e0caf5b394a4c9826de365cd1438fc2cb16d` | Internet Archive sample crawl data (public item ExampleArcAndWarcFiles); mirror repo Apache-2.0 | https://archive.org/download/ExampleArcAndWarcFiles/IAH-20080430204825-00000-blackbook.warc.gz |
| `cdxj/cdxj-indexer-example.cdxj` | cdxj | 428 | `e9015d9c0169919800bb728c44521ef7d613e704512be16968eb10480e6024dd` | Apache-2.0 | generated locally by cdxj-indexer 1.5.0 from fixtures/interop/warcio/example.warc |
| `cdxj/cdxj-indexer-example-warc-gz.cdxj` | cdxj | 433 | `349eb1355cae0ac963c07825ced23de43c08b50c3e2659a2625eae74cb55f5e8` | Apache-2.0 | generated locally by cdxj-indexer 1.5.0 from fixtures/interop/warcio/example.warc.gz |
| `cdxj/cdxj-indexer-cc-excerpt.cdxj` | cdxj | 276 | `dcbf17d9f6915829868400eb7dbfa47be8382e258191f53cf1290e930e79d326` | Apache-2.0 | generated locally by cdxj-indexer 1.5.0 from fixtures/interop/commoncrawl/cc-main-2025-38-excerpt.warc.gz |
| `cdxj/cdxj-indexer-ia-excerpt.cdxj` | cdxj | 1614 | `e42a9baa8fde81a81973f59aa96c247da9b06f4fe1addeb7d862386b08dd2564` | Apache-2.0 | generated locally by cdxj-indexer 1.5.0 from fixtures/interop/internetarchive/ia-blackbook-excerpt.warc.gz |

## Expected results

| Fixture | moon-warc strict | Reference tool | Notes |
| --- | --- | --- | --- |
| `warcio/example.warc` | valid (e=0, w=0) | warcio check exit=0, parse_ok=True, digest_failures=0 | Valid WARC/1.0 with warcinfo, response, request, revisit, request; canonical warcio fixture. |
| `warcio/example.warc.gz` | valid (e=0, w=0) | warcio check exit=0, parse_ok=True, digest_failures=0 | Multi-member .warc.gz version of example.warc; compressed offsets match cdxj-indexer. |
| `warcio/example-resource.warc.gz` | valid (e=0, w=0) | warcio check exit=0, parse_ok=True, digest_failures=0 | Valid .warc.gz with two warcinfo records and a resource record. |
| `warcio/example-iana.org-chunked.warc` | invalid (e=1, w=0) codes=PAYLOAD_DIGEST_MISMATCH | warcio check exit=0, parse_ok=True, digest_failures=0 | Known producer bug (warcio#74 / Heritrix3#769): WARC-Payload-Digest is SHA-1 of the raw chunked HTTP body (hex encoded), not the dechunked entity. Strict rejects (stage 1: PAYLOAD_DIGEST_MISMATCH; stage 2 adds dedicated PAYLOAD_DIGEST_MATCHES_RAW_CHUNKED); compat downgrades to Warning. warcio check passes because its checker also hashes the raw chunked body; moon-warc re-encoding writes the spec-correct dechunked digest, which warcio check then flags. |
| `warcio/example-trunc.warc` | parse error (`InvalidTrailingSeparator`) | warcio check exit=1, parse_ok=True, digest_failures=2 | Truncated/corrupt archive: response Content-Length is 973 but the HTTP payload is 975 bytes, so the trailing CRLFCRLF separator is misaligned. Strict parse fails; lenient parse returns the 2 complete warcinfo records as prefix plus TRUNCATED_ARCHIVE. warcio parses 4 records but reports block+payload digest failures. |
| `warcio/example-digest.warc` | invalid (e=5, w=4) codes=DUPLICATE_RECORD_ID,INVALID_PAYLOAD_DIGEST,UNRESOLVED_CONCURRENT_TO | warcio check exit=1, parse_ok=True, digest_failures=1 | Intentionally invalid: 4 request records share one WARC-Record-ID; first payload digest uses invalid Base32 (digit 1); later digests use Base64. Stage 1 reports 4 duplicate-ID errors; stage 2 summarizes them into one diagnostic. |
| `warcio/example-space-in-target-uri.warc.gz` | valid (e=0, w=0) | warcio check exit=0, parse_ok=True, digest_failures=0 | Resource with a space in WARC-Target-URI (file:///example with spaces.png). Both tools index it (moon-warc emits 1 CDXJ line); differences are URL/SURT percent-encoding (raw space vs %20) and digest encoding (hex preserved vs base32 normalized). |
| `warcio/example-wget-bad-target-uri.warc.gz` | valid (e=0, w=0) | warcio check exit=0, parse_ok=True, digest_failures=0 | Valid wget-style .warc.gz; all digests pass in both tools. cdxj-indexer emits 4 entries (response + 3 metadata/resource records); moon-warc emits 3 because it skips the metadata record type. |
| `warcio/example-bad-non-chunked.warc.gz` | invalid (e=1, w=0) codes=BLOCK_DIGEST_MISMATCH | warcio check exit=1, parse_ok=False, digest_failures=0 | Gzip file with multiple WARC records per gzip member (non-seekable layout). warcio/cdxj-indexer reject with ArchiveLoadFailed; moon-warc parses all 6 records and reports the real block-digest mismatch on record 4. |
| `warcio/example-bad.warc.gz.bad` | valid (e=0, w=0) | warcio check exit=1, parse_ok=False, digest_failures=0 | Gzip file with multiple records per member; warcio/cdxj-indexer reject for seekability, moon-warc parses and validates all 6 records. |
| `warcio/example-wrong-chunks.warc.gz` | parse error (`UnexpectedEof`) | warcio check exit=1, parse_ok=False, digest_failures=0 | Corrupt chunked WARC: first record declares Content-Length 1613 but only 343 payload bytes remain. Both tools fail; lenient parse returns 0 complete records + TRUNCATED_ARCHIVE. |
| `warcio/post-test.warc.gz` | valid (e=0, w=0) | warcio check exit=0, parse_ok=True, digest_failures=0 | Valid .warc.gz with POST request/response pairs. |
| `py-wacz/example-resource.warc.gz` | valid (e=0, w=0) | warcio check exit=0, parse_ok=True, digest_failures=0 | py-wacz test fixture used as input for py-wacz WACZ generation. |
| `py-wacz/generated-example.wacz` | verify_wacz ok | wacz validate exit=0, valid=True | Reverse direction: py-wacz 0.6.0 generates a WACZ 1.1.1 with CDXJ index and pages/pages.jsonl; moon-warc verify_wacz accepts it and range-verifies both index entries. |
| `py-wacz/valid_example_2.wacz` | verify_wacz ok | wacz validate exit=0, valid=True | py-wacz test fixture: archive/example-collection.warc has a .warc extension but gzip-compressed content. Gzip-magic detection accepts it; wacz validate and moon-warc verify_wacz both accept and range-verify the entry. |
| `py-wacz/invalid_example_1.wacz` | verify_wacz error (`datapackage-digest.json`) | wacz validate exit=1, valid=False | Intentionally invalid WACZ (missing datapackage-digest.json, bad resource hash); both tools reject. |
| `replayweb/example.wacz` | verify_wacz ok | wacz validate exit=0, valid=True | ReplayWeb.page docs example WACZ 1.1.1 (ArchiveWeb.page 0.8.1); index file is named index.cdx but contains CDXJ lines. Both tools accept. |
| `replayweb/iframetest.wacz` | verify_wacz ok | wacz validate exit=0, valid=True | ReplayWeb.page docs example WACZ 1.1.1 (ArchiveWeb.page 0.15.1); small iframe/localhost recording. Both tools accept. |
| `commoncrawl/cc-main-2025-38-excerpt.warc.gz` | valid (e=0, w=0) | warcio check exit=0, parse_ok=True, digest_failures=0 | Real Common Crawl WARC/1.0 (Apache Nutch 1.21): warcinfo, request, response, metadata. Both tools validate; CDXJ SURT differs only by trailing slash (moon-warc keeps it, cdxj-indexer strips it). |
| `internetarchive/ia-blackbook-excerpt.warc.gz` | parse error (`InvalidVersion`) | warcio check exit=0, parse_ok=True, digest_failures=0 | Internet Archive canonical example is WARC/0.17 (2008 pre-ISO draft). warcio/cdxj-indexer accept; moon-warc supports ISO 28500 WARC 1.0/1.1 only and rejects with HeaderError(InvalidVersion). Documented scope boundary. |
| `cdxj/cdxj-indexer-example.cdxj` | 2 CDXJ lines (source fixture) | cdxj-indexer reproducible=True | Reference CDXJ output committed for reproducibility comparison. |
| `cdxj/cdxj-indexer-example-warc-gz.cdxj` | 2 CDXJ lines (source fixture) | cdxj-indexer reproducible=True | Reference CDXJ output committed for reproducibility comparison. |
| `cdxj/cdxj-indexer-cc-excerpt.cdxj` | 1 CDXJ lines (source fixture) | cdxj-indexer reproducible=True | Reference CDXJ output committed for reproducibility comparison. |
| `cdxj/cdxj-indexer-ia-excerpt.cdxj` | 7 CDXJ lines (source fixture) | cdxj-indexer reproducible=True | Reference CDXJ output committed for reproducibility comparison. |

## Known reference-tool differences

- **Raw-chunked payload digest** (`warcio/example-iana.org-chunked.warc`): the producer wrote the SHA-1 of the raw chunked HTTP body (hex encoded) instead of the dechunked entity. `warcio check` passes because its checker hashes the raw chunked body too; moon-warc strict rejects it (dedicated `PAYLOAD_DIGEST_MATCHES_RAW_CHUNKED` diagnostic in stage 2; compat downgrades to Warning).
- **Truncated archive** (`warcio/example-trunc.warc`): response `Content-Length` is 2 bytes short of the HTTP payload, misaligning the trailing separator. moon-warc strict parse fails; lenient parse returns the 2 complete warcinfo records plus `TRUNCATED_ARCHIVE`. warcio parses 4 records but reports 2 digest failures.
- **Duplicate Record-ID** (`warcio/example-digest.warc`): 4 request records share one ID. Stage 2 summarizes this into one `DUPLICATE_RECORD_ID` diagnostic instead of one error per record.
- **WARC/0.17** (`internetarchive/ia-blackbook-excerpt.warc.gz`): Internet Archive's canonical 2008 sample is the pre-ISO WARC/0.17 draft. warcio/cdxj-indexer accept it; moon-warc supports ISO 28500 WARC 1.0/1.1 only and rejects with `HeaderError(InvalidVersion)`.
- **Gzip member layout** (`warcio/example-bad-non-chunked.warc.gz`, `warcio/example-bad.warc.gz.bad`): warcio/cdxj-indexer reject gzip files with multiple records per member for seekability; moon-warc parses them and validates the records.
- **CDXJ field differences**: moon-warc includes an extra `warc-type` field; for plain WARC its `length` includes the trailing CRLFCRLF (4 bytes more than cdxj-indexer); SURT normalization differs on trailing slashes, `www.` stripping, and percent-encoding; digest encoding preserves the input header (hex) while cdxj-indexer normalizes to base32; moon-warc skips `metadata` records and `dns:` URIs that cdxj-indexer indexes, while `file:` URIs are now indexed with a non-hierarchical SURT.
- **WACZ archive extension** (`py-wacz/valid_example_2.wacz`): the archive entry is named `.warc` but contains gzip data; gzip-magic detection accepts it and range-verifies the entry, matching `wacz validate`.

