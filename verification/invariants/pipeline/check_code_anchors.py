"""Source and documentation anchors for the pipeline invariant models.

These checks guard the executable models against drift from the MoonBit sources on
base main 6ec6746: every model constant or behavior claim is tied to a concrete
source line or substring, and the known doc/code mismatches are pinned.
"""

from __future__ import annotations

from pathlib import Path

from checklib import Checker, run_model

ROOT = Path(__file__).resolve().parents[3]

LINE_ANCHORS = [
    ("validate/validate.mbt", 279, "let bl = sc == 204 || sc == 304 || (sc >= 100 && sc < 200)"),
    ("validate/validate.mbt", 280, "let eb = bl || ih || (ic && sc >= 200 && sc <= 299)"),
    ("validate/validate.mbt", 281, "let ec = r.body.is_empty() && r.is_chunked()"),
    ("validate/validate.mbt", 282, "let er = if ec && eb {"),
    ("validate/validate.mbt", 164, "fn ccr(h : @header.WarcHeader, refs : Refs) -> (Bool, Bool, Bool) {"),
    ("validate/validate.mbt", 432, "fn iquirk(rs : Array[@codec.WarcRecord], indices : Array[Int32]) -> Int32 {"),
    ("validate/revisit.mbt", 75, "fn vrh(rev_pd : String, t : @codec.WarcRecord) -> Bool? {"),
    ("validate/revisit.mbt", 79, "Some(vdp(rev_pd, t).unwrap_or(true))"),
    ("pipeline/segment.mbt", 313, "let is_explicit_bodiless = !has_body_req &&"),
    ("pipeline/segment.mbt", 318, "let entity_res = if resp.body.is_empty() &&"),
    ("pipeline/segment.mbt", 320, "is_explicit_bodiless {"),
    ("pipeline/wacz.mbt", 548, "let v = @json.parse(s, reject_duplicate_keys=true, preserve_number_repr=true) catch {"),
    ("pipeline/wacz.mbt", 660, "max_header_bytes: slice.length(),"),
    ("pipeline/wacz.mbt", 661, "max_payload_bytes: slice.length(),"),
    ("pipeline/wacz.mbt", 685, 'const IDX_LIM : String = "cumulative uncompressed WACZ index bytes exceed limit (134217728)"'),
    ("pipeline/wacz.mbt", 750, 'return werr("datapackage.json mainPageUrl must be a non-empty string")'),
    ("pipeline/wacz.mbt", 756, 'return werr("datapackage.json mainPageDate must be a non-empty string")'),
    ("pipeline/wacz.mbt", 803, "_ => 67108864"),
    ("pipeline/wacz.mbt", 833, "let rm = 134217728L - ci"),
    ("pipeline/wacz.mbt", 1041, "@gzip.try_decompress_member(sl, max_member_output_bytes=67108864)"),
    ("pipeline/wacz_remote.mbt", 35, "max_manifest_bytes: 16777216L,"),
    ("pipeline/wacz_remote.mbt", 37, "max_total_index_bytes: 67108864,"),
    ("pipeline/wacz_remote.mbt", 38, "max_replay_compressed_bytes: 33554432L,"),
    ("pipeline/wacz_remote.mbt", 180, "fn norm_dig(raw : String) -> String {"),
    ("pipeline/wacz_remote.mbt", 184, '32 | 40 => "sha1:"'),
    ("pipeline/wacz_remote.mbt", 185, '52 | 56 | 64 => "sha256:"'),
    ("pipeline/wacz_remote.mbt", 312, "fn norm_cdxj_ts(raw : String) -> String? {"),
    ("pipeline/wacz_remote.mbt", 675, "let val = @json.parse(raw) catch { _ => return rf(m) }"),
    ("pipeline/wacz_remote.mbt", 1235, 'let mm = "CDXJ replay member length'),
    ("pipeline/wacz_remote.mbt", 1244, 'let mm = "remote HTTP 206 member replay requires PKWARE STORE (method=0) archive, but'),
    ("corpus/corpus.mbt", 29, "min_chars: 80,"),
    ("corpus/corpus.mbt", 30, "max_chars: 500000,"),
    ("corpus/corpus.mbt", 31, "min_alpha_ratio: 0.50,"),
    ("corpus/corpus.mbt", 32, "max_duplicate_line_ratio: 0.40,"),
    ("corpus/corpus.mbt", 33, "min_unique_token_ratio: 0.25,"),
    ("corpus/corpus.mbt", 38, "max_html_scan_bytes: 1048576,"),
    ("corpus/corpus.mbt", 39, "quality_profile: Basic,"),
    ("corpus/corpus.mbt", 157, "pub fn detect_script_language(text : String) -> String {"),
    ("corpus/corpus.mbt", 635, "fn compute_quality_score("),
    ("corpus/corpus.mbt", 662, "fn sanitize_ratio(v : Double, fallback : Double) -> Double {"),
    ("corpus/corpus.mbt", 675, "fn sanitize_hamming(k : Int32) -> Int32 {"),
    ("corpus/dedup.mbt", 276, "pub fn SimHashIndex::new(max_hamming~ : Int32 = 3) -> SimHashIndex {"),
    ("corpus/dedup.mbt", 441, "fn select_lsh_bands(num_perm : Int32, threshold : Double) -> Int32 {"),
    ("corpus/dedup.mbt", 442, "if num_perm < 2 || threshold <= 0.25 {"),
    ("corpus/dedup.mbt", 448, "let mb = num_perm / 2"),
    ("corpus/dedup.mbt", 455, "if 1.0 - miss >= 0.995 {"),
    ("corpus/dedup.mbt", 477, "pub fn MinHashLshIndex::new("),
    ("corpus/html.mbt", 112, "let win1252 : Array[Int32] = ["),
    ("corpus/html.mbt", 113, "0x20AC, 0, 0x201A, 0x0192, 0x201E, 0x2026, 0x2020, 0x2021, 0x02C6, 0x2030, 0x0160,"),
    ("corpus/html.mbt", 114, "0x2039, 0x0152, 0, 0x017D, 0, 0, 0x2018, 0x2019, 0x201C, 0x201D, 0x2022, 0x2013,"),
    ("corpus/html.mbt", 119, "fn map_win1252_entity(cp : Int32) -> NumericDecode {"),
    ("corpus/html.mbt", 124, "if m == 0 {"),
    ("corpus/html.mbt", 125, "return Omit"),
    ("corpus/html.mbt", 134, "fn decode_numeric_entity("),
    ("corpus/html.mbt", 394, "fn align_utf8_cut(data : BytesView, cut : Int32) -> Int32 {"),
    ("corpus/html.mbt", 404, "let ex = if b < 0xC0 {"),
    ("corpus/html.mbt", 406, "} else if b < 0xE0 {"),
    ("pipeline/export.mbt", 302, "fn utf8_len(b : Int32) -> Int32 {"),
    ("pipeline/export.mbt", 304, "0xC2..<=0xDF => 2"),
    ("pipeline/export.mbt", 312, "fn utf8_cut(data : BytesView, cut : Int32) -> Int32 {"),
    ("pipeline/export.mbt", 313, "let bound = cut.min(data.length())"),
    ("corpus/filters.mbt", 319, "if top.to_double() / tc.to_double() > 0.24 - 0.02 * n.to_double() {"),
    ("corpus/filters.mbt", 535, "if sentences < 5 {"),
    ("cmd/moon-warc/replay.mbt", 20, "fn resolve_redirect_url(base : String, location : String) -> String {"),
    ("cmd/moon-warc/replay.mbt", 143, "fn pick_latest_timestamp(a : (@pipeline.WaczRemoteSession, String)) -> String {"),
    ("cmd/moon-warc/replay.mbt", 147, "if e.url == url && (best is None || e.timestamp.compare(best.unwrap()) > 0) {"),
    ("cmd/moon-warc/replay.mbt", 159, "let probe = http_range_get((wacz_url, 0L, 0L))"),
    ("cmd/moon-warc/replay.mbt", 270, "r.range.end_inclusive - r.range.start + 1L"),
    ("cmd/moon-warc/replay.mbt", 303, "let timestamp = opts.timestamp.map_or(opts.date, t => Some(t))"),
    ("cmd/moon-warc/replay.mbt", 305, "(wacz_url, opts.url, timestamp, opts.tail_bytes),"),
    ("cmd/moon-warc/args.mbt", 9, "fn error_exit_code(err : CliError) -> Int32 {"),
    ("cmd/moon-warc/args.mbt", 89, "fn parse_options(args : Array[String]) -> Options raise CliError {"),
    ("cmd/moon-warc/main.mbt", 40, "fn reject(o : Options, c : String, a : String) -> Unit raise CliError {"),
    ("cmd/moon-warc/main.mbt", 41, 'let bad = (o.strict && !a.contains("s")) ||'),
    ("cmd/moon-warc/main.mbt", 42, '(o.compat && !a.contains("c")) ||'),
    ("cmd/moon-warc/main.mbt", 43, '(o.json && !a.contains("j")) ||'),
    ("cmd/moon-warc/main.mbt", 44, '(o.format is Some(_) && !a.contains("f")) ||'),
    ("cmd/moon-warc/main.mbt", 45, '(o.output is Some(_) && !a.contains("o")) ||'),
    ("cmd/moon-warc/main.mbt", 46, '(o.title is Some(_) && !a.contains("t")) ||'),
    ("cmd/moon-warc/main.mbt", 47, '(o.url is Some(_) && !a.contains("u")) ||'),
    ("cmd/moon-warc/main.mbt", 48, '(o.date is Some(_) && !a.contains("d"))'),
    ("cmd/moon-warc/main.mbt", 63, "async fn dispatch(cmd : String, args : Array[String]) -> Int32 raise CliError {"),
    ("cmd/moon-warc/commands.mbt", 441, "async fn cmd_index(path : String, opts : Options) -> Int32 raise CliError {"),
    ("cmd/moon-warc/commands.mbt", 445, "unsupported index format"),
    ("cmd/moon-warc/commands.mbt", 456, 'let content = if text.is_empty() || text.has_suffix("\\n") {'),
    ("cmd/moon-warc/commands.mbt", 471, "async fn cpack(p : String, o : String, opt : Options) -> Int32 raise CliError {"),
    ("cmd/moon-warc/commands.mbt", 526, "async fn cmd_verify(path : String, json : Bool) -> Int32 raise CliError {"),
    ("cmd/moon-warc/commands.mbt", 552, "async fn cclean("),
    ("cmd/moon-warc/archive.mbt", 36, "fn detect_format(path : String, prefix : Bytes) -> ArchiveFormat raise CliError {"),
    ("cmd/moon-warc/archive.mbt", 37, 'if starts(prefix, b"PK\\x03\\x04") || starts(prefix, b"PK\\x05\\x06") {'),
    ("cmd/moon-warc/archive.mbt", 234, "fn derive_warc_filename(path : String, format : ArchiveFormat) -> String {"),
    ("cmd/moon-warc/archive.mbt", 264, "fn find_main_page(records : Array[@codec.WarcRecord]) -> (String?, String?) {"),
    ("docs/EVIDENCE.md", 26, "40 unique codes"),
    ("docs/ARCHITECTURE.md", 17, "validate (40 Diagnostic Codes"),
    ("docs/ARCHITECTURE.md", 201, "Compat mode downgrades `PAYLOAD_DIGEST_MATCHES_RAW_CHUNKED`, `PAYLOAD_DIGEST_MATCHES_RAW_BODY`"),
    ("CHANGELOG.md", 30, "compat downgrades stale `Content-Length` raw-body digest"),
    ("CHANGELOG.md", 120, "still failing when a concurrent body-carrying request like `GET` exists"),
    ("docs/CORPUS_EVAL.md", 133, "duplicate paragraph/line fraction > 0.30"),
    ("docs/CORPUS_EVAL.md", 134, "50–100,000 words, mean word length 3–10"),
    ("docs/CORPUS_EVAL.md", 135, "terminal-punctuation line ratio >= 0.12"),
    ("docs/CORPUS_EVAL.md", 136, "require terminal punctuation"),
    ("docs/CORPUS_EVAL.md", 137, "`Strict` (C4 rewrite + FineWeb checks)"),
]

SUBSTRING_ANCHORS = [
    ("validate/validate.mbt", "fn ccr(", "validate concurrent request classifier"),
    ("validate/validate.mbt", "INVALID_HTTP_CHUNKED_BODY", "validate empty chunked warning/error code"),
    ("validate/validate.mbt", "PAYLOAD_DIGEST_MATCHES_RAW_BODY", "compat downgrades raw body quirk"),
    ("validate/validate.mbt", "fn iquirk(", "compat downgrades wget metadata / identical warcinfo duplicate id"),
    ("validate/validate.mbt", "HTTP_REQUEST_LINE_WITHOUT_VERSION", "compat accepts request line without version"),
    ("validate/revisit.mbt", "Some(vdp(rev_pd, t).unwrap_or(true))", "revisit digest leniency maps inconclusive None to true"),
    ("pipeline/segment.mbt", "failed to decode chunked HTTP body for reassembled WARC-Payload-Digest verification", "segment chunked error"),
    ("pipeline/wacz.mbt", "reject_duplicate_keys=true", "verify_wacz rejects duplicate JSON keys"),
    ("pipeline/wacz.mbt", "max_member_output_bytes=67108864", "verify_wacz gzip member cap 64MiB"),
    ("pipeline/wacz.mbt", "max_header_bytes: slice.length(),", "verify slice header limit scales with slice length"),
    ("pipeline/wacz.mbt", "max_payload_bytes: slice.length(),", "verify slice payload limit scales with slice length"),
    ("pipeline/wacz_remote.mbt", "fn norm_dig(raw : String) -> String {", "remote digest normalization"),
    ("pipeline/wacz_remote.mbt", "requires PKWARE STORE (method=0) archive", "remote replay rejects DEFLATE"),
    ("pipeline/wacz_remote.mbt", "let val = @json.parse(raw) catch { _ => return rf(m) }", "remote JSON parsing does not reject duplicate keys"),
    ("corpus/dedup.mbt", "1.0 - miss >= 0.995", "MinHash recall target 0.995"),
    ("corpus/dedup.mbt", "threshold <= 0.25", "MinHash low threshold fallback"),
    ("corpus/dedup.mbt", "let mb = num_perm / 2", "MinHash max bands num_perm/2"),
    ("corpus/filters.mbt", "0.24 - 0.02 * n.to_double()", "Gopher top n-gram thresholds 0.20/0.18/0.16"),
    ("corpus/filters.mbt", "if sentences < 5", "C4 minimum sentences"),
    ("corpus/html.mbt", "0x20AC, 0, 0x201A", "Win1252 0x80 mapping and omitted controls"),
    ("corpus/html.mbt", "if m == 0 {", "Win1252 omitted controls map to Omit"),
    ("corpus/html.mbt", "let ex = if b < 0xC0 {", "html align treats C0/C1 as 2-byte lead"),
    ("pipeline/export.mbt", "0xC2..<=0xDF => 2", "export align treats only C2-DF as 2-byte lead"),
    ("cmd/moon-warc/replay.mbt", "opts.timestamp", "cmd_replay timestamp option"),
    ("cmd/moon-warc/replay.mbt", "opts.tail_bytes", "cmd_replay tail_bytes option"),
    ("cmd/moon-warc/commands.mbt", "unsupported index format", "cmd_index format validation"),
    ("cmd/moon-warc/commands.mbt", 'text.has_suffix("\\n")', "cmd_index trailing newline handling"),
    ("cmd/moon-warc/archive.mbt", 'starts(prefix, b"PK\\x03\\x04")', "ZIP local magic"),
    ("cmd/moon-warc/archive.mbt", 'starts(prefix, b"PK\\x05\\x06")', "ZIP EOCD magic"),
    ("cmd/moon-warc/replay.mbt", "let probe = http_range_get((wacz_url, 0L, 0L))", "replay 0-0 probe excluded from requests"),
    ("cmd/moon-warc/replay.mbt", "r.range.end_inclusive - r.range.start + 1L", "replay request length formula"),
]

ABSENCE_ANCHORS = [
    ("validate/validate.mbt", "!has_body_req", "validate is_explicit_bodiless lacks !has_body_req"),
    ("pipeline/wacz_remote.mbt", "reject_duplicate_keys", "remote JSON parsing does not reject duplicate keys"),
]


def check_anchors(c: Checker) -> None:
    cache: dict[str, list[str]] = {}
    for rel, line_no, needle in LINE_ANCHORS:
        c.case()
        path = ROOT / rel
        c.check(path.exists(), f"{rel} exists")
        lines = cache.setdefault(rel, path.read_text(encoding="utf-8").splitlines())
        c.check(1 <= line_no <= len(lines), f"{rel}:{line_no} in range")
        c.check(needle in lines[line_no - 1], f"{rel}:{line_no} contains {needle!r}",
                witness={"line": lines[line_no - 1]})
    for rel, needle, desc in SUBSTRING_ANCHORS:
        c.case()
        text = (ROOT / rel).read_text(encoding="utf-8")
        c.check(needle in text, f"{desc}: {rel} contains {needle!r}")
    for rel, needle, desc in ABSENCE_ANCHORS:
        c.case()
        text = (ROOT / rel).read_text(encoding="utf-8")
        c.check(needle not in text, f"{desc}: {rel} does not contain {needle!r}")

    # Cross-check counts pinned by the models.
    c.case()
    wacz_text = (ROOT / "pipeline/wacz.mbt").read_text(encoding="utf-8")
    remote_text = (ROOT / "pipeline/wacz_remote.mbt").read_text(encoding="utf-8")
    c.eq(wacz_text.count("reject_duplicate_keys=true"), 1, "verify_wacz central parse_json rejects duplicate keys")
    for call in ("parse_json(ddt)", "parse_json(dpt)", "parse_json(li)", "parse_json(jp)"):
        c.check(call in wacz_text, f"verify_wacz parses {call} via duplicate-key-rejecting parse_json")
    c.eq(remote_text.count("reject_duplicate_keys"), 0, "remote has 0 duplicate-key rejections")
    c.case()
    validate_text = (ROOT / "validate/validate.mbt").read_text(encoding="utf-8")
    segment_text = (ROOT / "pipeline/segment.mbt").read_text(encoding="utf-8")
    c.check("let bl = sc == 204 || sc == 304 || (sc >= 100 && sc < 200)" in validate_text,
            "validate bodiless status set is 204/304/1xx")
    c.check("let eb = bl || ih || (ic && sc >= 200 && sc <= 299)" in validate_text,
            "validate explicit bodiless includes HEAD and 2xx CONNECT without !has_body_req")
    c.check("!has_body_req" not in validate_text,
            "validate is_explicit_bodiless omits !has_body_req")
    c.check("let is_explicit_bodiless = !has_body_req &&" in segment_text,
            "segment is_explicit_bodiless includes !has_body_req")


def main() -> int:
    return 0 if run_model("code-anchors", check_anchors) else 1


if __name__ == "__main__":
    raise SystemExit(main())
