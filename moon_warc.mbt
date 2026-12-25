///|
type Rec = @codec.WarcRecord

///|
type Recs = Array[Rec]

///|
type L = @codec.ReaderLimits

///|
type Res = Result[Recs, @codec.CodecError]

///|
type CB = (Rec) -> Unit

///|
type BV = BytesView

///|
type LP = @validate.LenientParseResult

///|
type CI = @cdxj.CdxjIndex

///|
type SegRes = Result[Recs, @pipeline.PipelineError]

///|
type JOpt = @pipeline.JsonlOptions

///|
type SS = Array[String]

///|
type MHS = @corpus.MinHashSignature

///|
type ScanRes = Result[Int64, @codec.CodecError]

///|
type AF = @pipeline.ArchiveFilter

///|
type B = Bool

///|
pub fn library_version() -> String {
  "0.9.0"
}

///|
pub fn new_reader(limits~ : L = L::default()) -> @codec.WarcReader {
  @codec.WarcReader::new(limits~)
}

///|
pub fn new_gz_reader(limits~ : L = L::default()) -> @codec.WarcGzReader {
  @codec.WarcGzReader::new(limits~)
}

///|
pub fn parse_archive(b : BV, limits~ : L = L::default()) -> Res {
  @codec.parse_all(b, limits~)
}

///|
pub fn scan_archive(b : BV, limits~ : L = L::default(), cb : CB) -> ScanRes {
  @codec.scan_all(b, limits~, cb)
}

///|
pub fn encode_archive(r : Recs, auto_digest~ : Bool = true) -> Bytes {
  @codec.encode_all(r, auto_digest~)
}

///|
pub fn encode_record_gz(
  r : Rec,
  auto_digest~ : Bool = true,
  level~ : Int32 = 6,
) -> Bytes {
  @codec.encode_record_gz(r, auto_digest~, level~)
}

///|
pub fn encode_archive_gz(
  r : Recs,
  auto_digest~ : Bool = true,
  level~ : Int32 = 6,
) -> Bytes {
  @codec.encode_all_gz(r, auto_digest~, level~)
}

///|
pub fn parse_archive_gz(b : BV, limits~ : L = L::default()) -> Res {
  @codec.parse_all_gz(b, limits~)
}

///|
pub fn scan_archive_gz(b : BV, limits~ : L = L::default(), cb : CB) -> ScanRes {
  @codec.scan_all_gz(b, limits~, cb)
}

///|
pub fn record_http_exchange(
  request_id~ : String,
  response_id~ : String,
  metadata_id? : String,
  date~ : String,
  target_uri~ : String,
  request_bytes~ : Bytes,
  response_bytes~ : Bytes,
  metadata_bytes? : Bytes,
  version~ : @header.WarcVersion = @header.Warc1_1,
) -> Recs {
  @codec.build_http_exchange(
    request_id~,
    response_id~,
    metadata_id?,
    date~,
    target_uri~,
    request_bytes~,
    response_bytes~,
    metadata_bytes?,
    version~,
  )
}

///|
pub fn record_http_exchange_gz(
  request_id~ : String,
  response_id~ : String,
  metadata_id? : String,
  date~ : String,
  target_uri~ : String,
  request_bytes~ : Bytes,
  response_bytes~ : Bytes,
  metadata_bytes? : Bytes,
  version~ : @header.WarcVersion = @header.Warc1_1,
  level~ : Int32 = 6,
) -> Bytes {
  @codec.encode_http_exchange_gz(
    request_id~,
    response_id~,
    metadata_id?,
    date~,
    target_uri~,
    request_bytes~,
    response_bytes~,
    metadata_bytes?,
    version~,
    level~,
  )
}

///|
pub fn build_cdxj_index(r : Recs, filename~ : String = "archive.warc") -> CI {
  @cdxj.CdxjIndex::build(r, filename~)
}

///|
pub fn validate_archive(r : Recs) -> @validate.ValidationReport {
  @validate.validate_archive(r)
}

///|
pub fn validate_archive_with_options(
  r : Recs,
  options : @validate.ValidationOptions,
) -> @validate.ValidationReport {
  @validate.validate_archive_with_options(r, options)
}

///|
pub fn validate_archive_compat(r : Recs) -> @validate.ValidationReport {
  @validate.validate_archive_compat(r)
}

///|
pub fn parse_archive_lenient(b : BV, limits~ : L = L::default()) -> LP {
  @validate.parse_archive_lenient(b, limits~)
}

///|
pub fn parse_archive_gz_lenient(b : BV, limits~ : L = L::default()) -> LP {
  @validate.parse_archive_gz_lenient(b, limits~)
}

///|
pub fn resolve_revisits(r : Recs) -> Array[@validate.ResolvedRevisit] {
  @validate.resolve_revisits(r)
}

///|
pub fn segment_record(r : Rec, max_segment_bytes~ : Int32) -> SegRes {
  @pipeline.segment_record(r, max_segment_bytes~)
}

///|
pub fn reassemble_segments(r : Recs) -> Result[Recs, @pipeline.PipelineError] {
  @pipeline.reassemble_segments(r)
}

///|
pub fn filter_records(r : Recs, f : AF, include_warcinfo~ : B = false) -> Recs {
  @pipeline.filter_records(r, f, include_warcinfo~)
}

///|
pub fn extract_subset(r : Recs, f : AF, include_warcinfo~ : B = true) -> Bytes {
  @pipeline.extract_subset(r, f, include_warcinfo~)
}

///|
pub fn export_cdx11(
  r : Recs,
  filename~ : String = "archive.warc",
  include_header~ : Bool = true,
) -> String {
  @pipeline.export_cdx11(r, filename~, include_header~)
}

///|
pub fn export_jsonl(r : Recs, options~ : JOpt = JOpt::default()) -> String {
  @pipeline.export_jsonl(r, options~)
}

///|
/// Pass all records in archive order. For indexed input, use the unmodified
/// records parsed from g. Layout checks cannot verify their contents.
pub fn build_wacz_manifests(
  r : Recs,
  g : BytesView,
  warc_filename~ : String = "data.warc.gz",
  title~ : String = "moon-warc archive",
  main_page_url? : String,
  main_page_date? : String,
) -> @pipeline.WaczManifests {
  @pipeline.build_wacz_manifests(
    r,
    g,
    warc_filename~,
    title~,
    main_page_url?,
    main_page_date?,
  )
}

///|
pub fn build_wacz_pages_jsonl(r : Recs) -> String {
  @pipeline.build_wacz_pages_jsonl(r)
}

///|
/// Pass all records in archive order. For indexed input, use the unmodified
/// records parsed from g. Layout checks cannot verify their contents.
pub fn package_wacz(
  r : Recs,
  g : BytesView,
  warc_filename~ : String = "data.warc.gz",
  index_filename~ : String = "index.cdx",
  title~ : String = "moon-warc archive",
  main_page_url? : String,
  main_page_date? : String,
) -> Result[@pipeline.WaczPackage, @pipeline.PipelineError] {
  @pipeline.package_wacz(
    r,
    g,
    warc_filename~,
    index_filename~,
    title~,
    main_page_url?,
    main_page_date?,
  )
}

///|
pub fn verify_wacz(
  b : BytesView,
) -> Result[@pipeline.WaczInspection, @pipeline.PipelineError] {
  @pipeline.verify_wacz(b)
}

///|
pub fn decode_html_entities(b : String) -> String {
  @corpus.decode_html_entities(b)
}

///|
pub fn extract_html_text(
  h : BytesView,
  max_scan_bytes~ : Int32 = 1048576,
) -> @corpus.ExtractedHtml {
  @corpus.extract_html_text(h, max_scan_bytes~)
}

///|
pub fn extract_html_title(h : BV, max_scan_bytes~ : Int32 = 262144) -> String? {
  @corpus.extract_html_title(h, max_scan_bytes~)
}

///|
pub fn tokenize_shingles(text : String, shingle_size~ : Int32 = 3) -> SS {
  @corpus.tokenize_shingles(text, shingle_size~)
}

///|
pub fn hash64_fnv1a(s : String) -> UInt64 {
  @corpus.hash64_fnv1a(s)
}

///|
pub fn simhash64_opt(text : String, shingle_size~ : Int32 = 3) -> UInt64? {
  @corpus.simhash64_opt(text, shingle_size~)
}

///|
pub fn simhash64(text : String, shingle_size~ : Int32 = 3) -> UInt64 {
  @corpus.simhash64(text, shingle_size~)
}

///|
pub fn hamming_distance64(a : UInt64, b : UInt64) -> Int32 {
  @corpus.hamming_distance64(a, b)
}

///|
pub fn simhash_hex(fp : UInt64) -> String {
  @corpus.simhash_hex(fp)
}

///|
pub fn new_simhash_index(max_hamming~ : Int32 = 3) -> @corpus.SimHashIndex {
  @corpus.SimHashIndex::new(max_hamming~)
}

///|
pub fn minhash_signature(
  text : String,
  num_perm~ : Int32 = 64,
  shingle_size~ : Int32 = 5,
) -> @corpus.MinHashSignature {
  @corpus.minhash_signature(text, num_perm~, shingle_size~)
}

///|
pub fn minhash_jaccard(a : MHS, b : MHS) -> Double {
  @corpus.minhash_jaccard(a, b)
}

///|
pub fn new_minhash_lsh_index(
  threshold~ : Double = 0.8,
  num_perm~ : Int32 = 64,
  bands~ : Int32 = 0,
) -> @corpus.MinHashLshIndex {
  @corpus.MinHashLshIndex::new(threshold~, num_perm~, bands~)
}

///|
pub fn detect_script_language(text : String) -> String {
  @corpus.detect_script_language(text)
}

///|
pub fn default_corpus_config() -> @corpus.CorpusConfig {
  @corpus.CorpusConfig::default()
}

///|
pub fn new_corpus_pipeline(
  config~ : @corpus.CorpusConfig = @corpus.CorpusConfig::default(),
) -> @corpus.CorpusPipeline {
  @corpus.CorpusPipeline::new(config~)
}

///|
pub fn build_corpus(
  r : Recs,
  config~ : @corpus.CorpusConfig = @corpus.CorpusConfig::default(),
) -> @corpus.CorpusResult {
  @corpus.build_corpus(r, config~)
}

///|
pub fn export_corpus_jsonl(r : @corpus.CorpusResult) -> String {
  @corpus.export_corpus_jsonl(r)
}

///|
pub fn sample_corpus_warc_bytes() -> Bytes {
  @corpus.sample_corpus_warc_bytes()
}

///|
pub fn default_remote_session_limits() -> @pipeline.RemoteSessionLimits {
  @pipeline.RemoteSessionLimits::default()
}

///|
pub fn new_remote_wacz_session(
  n : Int64,
  tail_bytes~ : Int64 = 65664L,
  limits~ : @pipeline.RemoteSessionLimits = @pipeline.RemoteSessionLimits::default(),
) -> Result[@pipeline.WaczRemoteSession, @pipeline.PipelineError] {
  @pipeline.WaczRemoteSession::new(n, tail_bytes~, limits~)
}

///|
pub fn simulate_remote_wacz_replay(
  b : BytesView,
  u : String,
  ts : String,
  tail_bytes~ : Int64 = 65664L,
  limits~ : @pipeline.RemoteSessionLimits = @pipeline.RemoteSessionLimits::default(),
) -> Result[
  (
    @pipeline.WaczRemoteIndex,
    @pipeline.WaczRemoteReplay,
    Array[@pipeline.RemoteRangeRequest],
  ),
  @pipeline.PipelineError,
] {
  @pipeline.simulate_remote_wacz_replay(b, u, ts, tail_bytes~, limits~)
}

///|
pub fn sample_archive_bytes() -> Bytes {
  ignore(@digest.format_warc_digest_sha256(b""))
  b"WARC/1.1\r\nWARC-Type: warcinfo\r\nWARC-Record-ID: <urn:uuid:00000000-0000-4000-8000-000000000001>\r\nWARC-Date: 2026-11-25T12:00:00Z\r\nContent-Type: application/warc-fields\r\nWARC-Filename: sample-crawl-2026.warc\r\nContent-Length: 150\r\nWARC-Block-Digest: sha256:MFCPIIBTI5BNU7VSZMUWVIOK6MWZD7QKBB42EG4RKEZT7G74SBIQ====\r\n\r\nsoftware: moon-warc/0.9.0\r\nformat: WARC File Format 1.1\r\nconformsTo: https://iipc.github.io/warc-specifications/specifications/warc-format/warc-1.1/\r\n\r\n\r\nWARC/1.1\r\nWARC-Type: request\r\nWARC-Record-ID: <urn:uuid:00000000-0000-4000-8000-000000000002>\r\nWARC-Date: 2026-11-25T12:00:01Z\r\nWARC-Target-URI: https://example.org/index.html\r\nContent-Type: application/http; msgtype=request\r\nWARC-Concurrent-To: <urn:uuid:00000000-0000-4000-8000-000000000003>\r\nContent-Length: 95\r\nWARC-Block-Digest: sha256:3FKMIZ3JT7Y53JJR5T2IMGWXPT4LX6W2Q6DHBUB3ZO3DI44QNGOA====\r\n\r\nGET /index.html HTTP/1.1\r\nHost: example.org\r\nUser-Agent: moon-warc/0.9.0\r\nAccept: text/html\r\n\r\n\r\n\r\nWARC/1.1\r\nWARC-Type: response\r\nWARC-Record-ID: <urn:uuid:00000000-0000-4000-8000-000000000003>\r\nWARC-Date: 2026-11-25T12:00:01Z\r\nWARC-Target-URI: https://example.org/index.html\r\nContent-Type: application/http; msgtype=response\r\nWARC-Concurrent-To: <urn:uuid:00000000-0000-4000-8000-000000000002>\r\nContent-Length: 164\r\nWARC-Block-Digest: sha256:C5IUASBYEF766GJBCVFXJCWPKOALZJMXESITIXXTT7X3IFNICOVA====\r\nWARC-Payload-Digest: sha256:PYDFIEG33DIQDE7JE73F4LKHUKHF6CWBTGOAYMQJWHUEG5PKBZ7A====\r\n\r\nHTTP/1.1 200 OK\r\nContent-Type: text/html; charset=utf-8\r\nTransfer-Encoding: chunked\r\n\r\nf\r\n<!doctype html>\r\n2e\r\n<html><body><h1>Hello WARC</h1></body></html>\n\r\n0\r\n\r\n\r\n\r\nWARC/1.1\r\nWARC-Type: metadata\r\nWARC-Record-ID: <urn:uuid:00000000-0000-4000-8000-000000000004>\r\nWARC-Date: 2026-11-25T12:00:01Z\r\nWARC-Target-URI: https://example.org/index.html\r\nContent-Type: application/warc-fields\r\nWARC-Concurrent-To: <urn:uuid:00000000-0000-4000-8000-000000000003>\r\nContent-Length: 61\r\nWARC-Block-Digest: sha256:2FG3YSJYB3N7HJPSNEXXTB7IZ4O2NDZJJNQGCJQK726VUYVTXIRA====\r\n\r\nfetchTimeMs: 42\r\nvia: https://example.org/\r\nhopsFromSeed: L\r\n\r\n\r\nWARC/1.1\r\nWARC-Type: resource\r\nWARC-Record-ID: <urn:uuid:00000000-0000-4000-8000-000000000005>\r\nWARC-Date: 2026-11-25T12:00:05Z\r\nWARC-Target-URI: https://cdn.example.org/app.json\r\nContent-Type: application/json\r\nContent-Length: 28\r\nWARC-Payload-Digest: sha256:APOI67ZDJSRHVPVLBSCDTNKNGTCELBQREHFF6TKQVTT2FLZCRN5Q====\r\nWARC-Block-Digest: sha256:APOI67ZDJSRHVPVLBSCDTNKNGTCELBQREHFF6TKQVTT2FLZCRN5Q====\r\n\r\n{\"status\":\"ok\",\"version\":1}\n\r\n\r\nWARC/1.1\r\nWARC-Type: revisit\r\nWARC-Record-ID: <urn:uuid:00000000-0000-4000-8000-000000000006>\r\nWARC-Date: 2026-11-25T12:15:00Z\r\nWARC-Target-URI: https://example.org/index.html\r\nWARC-Profile: http://netpreserve.org/warc/1.1/revisit/identical-payload-digest\r\nWARC-Payload-Digest: sha256:PYDFIEG33DIQDE7JE73F4LKHUKHF6CWBTGOAYMQJWHUEG5PKBZ7A====\r\nWARC-Refers-To: <urn:uuid:00000000-0000-4000-8000-000000000003>\r\nWARC-Refers-To-Target-URI: https://example.org/index.html\r\nWARC-Refers-To-Date: 2026-11-25T12:00:01Z\r\nContent-Type: application/http; msgtype=response\r\nContent-Length: 0\r\nWARC-Block-Digest: sha256:4OYMIQUY7QOBJGX36TEJS35ZEQT24QPEMSNZGTFESWMRW6CSXBKQ====\r\n\r\n\r\n\r\n"
}
