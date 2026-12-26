# `examples/crawler_to_rag` — Crawl capture → `.warc.gz` → WACZ 1.1.1 → HTTP 206 → RAG JSONL

A minimal, dependency-free MoonBit example that exercises the end-to-end
`moon-warc` pipeline:

1. Records two HTTP exchanges with `record_http_exchange_gz` (chunked HTML
   response + metadata) and streams the multi-member `.warc.gz` through
   `WarcGzReader` in 19-byte chunks.
2. Validates the capture and packages it as a WACZ 1.1.1 archive
   (`package_wacz` / `verify_wacz`).
3. Appends a 32 KiB incompressible binary asset and replays the WACZ over
   simulated HTTP 206 Range requests (`simulate_remote_wacz_replay`,
   `tail_bytes=2048`), asserting 3 RTTs, status 200, and >65% bandwidth saved.
4. Filters the captured responses into RAG JSONL (`filter_records` +
   `export_jsonl`) and runs the 7-record sample corpus through `build_corpus`
   and `export_corpus_jsonl`.

## Run

```bash
moon run examples/crawler_to_rag --target native
moon run examples/crawler_to_rag --target js
```

Stdout is byte-identical on `native` and `js` (checked by
`scripts/verify_oracle.py`).

## Expected output

```text
moon-warc v0.9.0 Example: Crawler Capture -> .warc.gz -> WarcGzReader -> WACZ 1.1.1 -> Remote 206 & Corpus RAG JSONL
Captured: bytes=1741 records=5 valid=true errors=0
WACZ 1.1.1 datapackage bytes=642 cdxj_entries=2
WACZ digest: {"path":"datapackage.json","hash":"sha256:26d273833e7f34426c17bdacb4f2fe95dd929db2a25b280cf24d9aa4f487dbbc"}
WACZ binary .wacz: bytes=4029 entries=5 pages=2 range_verified=2
Closest hit @20261128010400: ts=20261128010500 offset=1341 length=400
RAG JSONL lines: 2
{"record_id":"<urn:uuid:crawl-resp-1>","warc_type":"response","date":"2026-11-28T01:00:00Z","offset":305,"length":422,"payload_length":136,"target_uri":"https://docs.example.org/moonbit/warc.html","surt":"org,example,docs)/moonbit/warc.html","mime":"text/html","status":200,"block_digest":"sha256:ZAOB2ULMZXYSMIB6SN6NWXEWHWIEGIKY7CBNKM2NN6AE4EXEJ43A====","payload_digest":"sha256:AKN2EUXXEXC3RDRPUQU6LG4FHZBCBIKIFJ5HKEODWPLRIEQVYPWQ====","text":"<html><body>MoonBit WARC</body></html>"}
{"record_id":"<urn:uuid:crawl-resp-2>","warc_type":"response","date":"2026-11-28T01:05:00Z","offset":1341,"length":400,"payload_length":100,"target_uri":"https://docs.example.org/moonbit/warc.html","surt":"org,example,docs)/moonbit/warc.html","mime":"text/html","status":200,"block_digest":"sha256:ITGOOAYZ6TTQ77W64TLSIK7IOQWRF2JCRLPIR63ERIFONLGBRGGQ====","payload_digest":"sha256:KXRIS55SACPOSHZ34INO736OWJYVYMS4ZEACHDZLEY5Q7ADODKPA====","text":"<html><body>MoonBit WARC v2</body></html>"}
Remote HTTP 206 replay: wacz=37516B rtts=3 requests=7 fetched=5419B saved=85.6% index_entries=3 status=200 body=<html><body>MoonBit WARC v2</body></html>
Corpus pipeline: records=7 kept=2 exact_dup=1 near_dup=1 low_quality=1 jsonl_lines=2
  corpus_doc lang=en chars=1019 simhash=3bc8a4fedd3a08f9 url=https://docs.example.org/articles/moonbit-warc-guide.html
  corpus_doc lang=zh chars=335 simhash=99cebdf92e6cd3bf url=https://cn.example.org/blog/moonbit-web-archive.html
```

The two RAG JSONL rows are full `export_jsonl` objects with `record_id`,
`warc_type`, `date`, `offset`, `length`, `payload_length`, `target_uri`,
`surt`, `mime`, `status`, `block_digest`, `payload_digest`, and `text` fields.

See also [`examples/corpus_to_jsonl`](../corpus_to_jsonl/) for the standalone
corpus JSONL example.
