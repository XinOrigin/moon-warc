"""Source and documentation anchors for the pipeline invariant models.

These checks guard the executable models against drift from the MoonBit sources on
base main 987ffbd: every model constant or behavior claim is tied to a concrete
source line or substring, and the known doc/code mismatches are pinned.
"""

from __future__ import annotations

from pathlib import Path

from checklib import Checker, run_model

ROOT = Path(__file__).resolve().parents[3]

LINE_ANCHORS = [
    ("validate/validate.mbt", 424, "let is_explicit_bodiless = is_bodiless_status ||"),
    ("validate/revisit.mbt", 117, "fn verify_revisit_digest_without_target_header("),
    ("pipeline/segment.mbt", 347, "let is_explicit_bodiless = !has_body_req &&"),
    ("pipeline/wacz.mbt", 1030, "let extract_limit = if path.has_prefix(\"archive/\") {"),
    ("pipeline/wacz.mbt", 1075, "let max_idx_bytes = 134217728L"),
    ("pipeline/wacz_remote.mbt", 39, "max_manifest_bytes: 16777216L,"),
    ("pipeline/wacz_remote.mbt", 41, "max_total_index_bytes: 67108864,"),
    ("pipeline/wacz_remote.mbt", 42, "max_replay_compressed_bytes: 33554432L,"),
    ("corpus/corpus.mbt", 32, "min_chars: 80,"),
    ("corpus/corpus.mbt", 33, "max_chars: 500000,"),
    ("corpus/corpus.mbt", 34, "min_alpha_ratio: 0.50,"),
    ("corpus/corpus.mbt", 35, "max_duplicate_line_ratio: 0.40,"),
    ("corpus/corpus.mbt", 36, "min_unique_token_ratio: 0.25,"),
    ("corpus/corpus.mbt", 41, "max_html_scan_bytes: 1048576,"),
    ("corpus/corpus.mbt", 42, "quality_profile: Basic,"),
    ("corpus/corpus.mbt", 153, "pub fn detect_script_language(text : String) -> String {"),
    ("corpus/corpus.mbt", 748, "fn compute_quality_score("),
    ("corpus/corpus.mbt", 775, "fn sanitize_ratio(v : Double, fallback : Double) -> Double {"),
    ("corpus/corpus.mbt", 788, "fn sanitize_hamming(k : Int32) -> Int32 {"),
    ("corpus/dedup.mbt", 408, "pub fn SimHashIndex::new(max_hamming~ : Int32 = 3) -> SimHashIndex {"),
    ("corpus/dedup.mbt", 603, "fn select_lsh_bands(num_perm : Int32, threshold : Double) -> Int32 {"),
    ("corpus/dedup.mbt", 641, "pub fn MinHashLshIndex::new("),
    ("corpus/html.mbt", 125, "fn map_win1252_entity(cp : Int32) -> NumericDecode {"),
    ("corpus/html.mbt", 164, "fn decode_numeric_entity("),
    ("corpus/html.mbt", 480, "fn align_utf8_cut(data : BytesView, cut : Int32) -> Int32 {"),
    ("pipeline/export.mbt", 431, "fn align_utf8_cut(data : BytesView, cut : Int32) -> Int32 {"),
    ("cmd/moon-warc/replay.mbt", 61, "fn resolve_redirect_url(base : String, location : String) -> String {"),
    ("cmd/moon-warc/replay.mbt", 227, "fn pick_latest_timestamp("),
    ("cmd/moon-warc/replay.mbt", 237, "Some(b) => if e.timestamp.compare(b) > 0 { best = Some(e.timestamp) }"),
    ("cmd/moon-warc/args.mbt", 9, "fn error_exit_code(err : CliError) -> Int32 {"),
    ("cmd/moon-warc/args.mbt", 77, "fn parse_options(args : Array[String]) -> Options raise CliError {"),
    ("cmd/moon-warc/main.mbt", 143, "async fn dispatch_inspect(args : Array[String]) -> Int32 raise CliError {"),
    ("cmd/moon-warc/main.mbt", 169, "async fn dispatch_validate(args : Array[String]) -> Int32 raise CliError {"),
    ("cmd/moon-warc/main.mbt", 312, "async fn dispatch_replay(args : Array[String]) -> Int32 raise CliError {"),
    ("cmd/moon-warc/commands.mbt", 846, "async fn cmd_index("),
    ("cmd/moon-warc/commands.mbt", 910, "async fn cmd_pack("),
    ("cmd/moon-warc/commands.mbt", 1002, "async fn cmd_verify(path : String, json : Bool) -> Int32 raise CliError {"),
    ("cmd/moon-warc/commands.mbt", 1055, "async fn cmd_clean("),
    ("cmd/moon-warc/archive.mbt", 18, "fn detect_format(path : String, prefix : Bytes) -> ArchiveFormat raise CliError {"),
    ("cmd/moon-warc/archive.mbt", 295, "fn derive_warc_filename(path : String, format : ArchiveFormat) -> String {"),
    ("cmd/moon-warc/archive.mbt", 325, "fn find_main_page(records : Array[@codec.WarcRecord]) -> (String?, String?) {"),
    ("docs/EVIDENCE.md", 26, "38 unique codes"),
    ("docs/ARCHITECTURE.md", 17, "validate (38 Diagnostic Codes"),
    ("docs/ARCHITECTURE.md", 200, "Compat mode downgrades only `PAYLOAD_DIGEST_MATCHES_RAW_CHUNKED`"),
    ("CHANGELOG.md", 16, "compat downgrades only `PAYLOAD_DIGEST_MATCHES_RAW_CHUNKED`"),
    ("CHANGELOG.md", 106, "still failing when a concurrent body-carrying request like `GET` exists"),
    ("docs/CORPUS_EVAL.md", 133, "duplicate paragraph/line fraction > 0.30"),
    ("docs/CORPUS_EVAL.md", 134, "50–100,000 words, mean word length 3–10"),
    ("docs/CORPUS_EVAL.md", 135, "terminal-punctuation line ratio >= 0.12"),
    ("docs/CORPUS_EVAL.md", 136, "require terminal punctuation"),
    ("docs/CORPUS_EVAL.md", 137, "`Strict` (C4 rewrite + FineWeb checks)"),
]

SUBSTRING_ANCHORS = [
    ("validate/validate.mbt", "has_concurrent_body_carrying_request", "validate has concurrent body request helper"),
    ("validate/validate.mbt", "INVALID_HTTP_CHUNKED_BODY", "validate empty chunked warning/error code"),
    ("validate/validate.mbt", "PAYLOAD_DIGEST_MATCHES_RAW_BODY", "compat downgrades raw body quirk"),
    ("validate/validate.mbt", "is_wget_metadata_duplicate", "compat downgrades wget metadata duplicate id"),
    ("validate/validate.mbt", "is_identical_warcinfo_duplicate", "compat downgrades identical warcinfo duplicate id"),
    ("validate/validate.mbt", "HTTP_REQUEST_LINE_WITHOUT_VERSION", "compat accepts request line without version"),
    ("pipeline/segment.mbt", "failed to decode chunked HTTP body for reassembled WARC-Payload-Digest verification", "segment chunked error"),
    ("pipeline/wacz.mbt", "reject_duplicate_keys=true", "verify_wacz rejects duplicate JSON keys"),
    ("pipeline/wacz.mbt", "max_member_output_bytes=67108864", "verify_wacz gzip member cap 64MiB"),
    ("pipeline/wacz_remote.mbt", "remote_normalize_cdxj_digest", "remote digest normalization"),
    ("pipeline/wacz_remote.mbt", "requires PKWARE STORE (method=0) archive", "remote replay rejects DEFLATE"),
    ("corpus/dedup.mbt", "1.0 - miss >= 0.995", "MinHash recall target 0.995"),
    ("corpus/dedup.mbt", "threshold <= 0.25", "MinHash low threshold fallback"),
    ("corpus/dedup.mbt", "let max_bands = num_perm / 2", "MinHash max bands num_perm/2"),
    ("corpus/filters.mbt", "let top_rules : Array[(Int32, Double)] = [(2, 0.20), (3, 0.18), (4, 0.16)]", "Gopher top n-gram thresholds"),
    ("corpus/filters.mbt", "if sentences < 5", "C4 minimum sentences"),
    ("corpus/html.mbt", "0x80 => 0x20AC", "Win1252 0x80 mapping"),
    ("corpus/html.mbt", "0x81 | 0x8D | 0x8F | 0x90 | 0x9D => return Omit", "Win1252 omitted controls"),
    ("corpus/html.mbt", "if b >= 0xC0 && b <= 0xDF", "html align C0-DF lead"),
    ("pipeline/export.mbt", "if b >= 0xC2 && b <= 0xDF", "export align C2-DF lead"),
    ("cmd/moon-warc/main.mbt", "opts.timestamp", "dispatch timestamp option"),
    ("cmd/moon-warc/main.mbt", "opts.tail_bytes", "dispatch tail_bytes option"),
    ("cmd/moon-warc/commands.mbt", "unsupported index format", "cmd_index format validation"),
    ("cmd/moon-warc/commands.mbt", "text.has_suffix(\"\\n\")", "cmd_index trailing newline handling"),
    ("cmd/moon-warc/archive.mbt", "prefix[2] == b'\\x03' && prefix[3] == b'\\x04'", "ZIP local magic"),
    ("cmd/moon-warc/archive.mbt", "prefix[2] == b'\\x05' && prefix[3] == b'\\x06'", "ZIP EOCD magic"),
    ("cmd/moon-warc/replay.mbt", "let probe = http_range_get(wacz_url, 0L, 0L)", "replay 0-0 probe excluded from requests"),
    ("cmd/moon-warc/replay.mbt", "robj[\"length\"] = json_int64(r.range.end_inclusive - r.range.start + 1L)", "replay request length formula"),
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
    c.eq(wacz_text.count("reject_duplicate_keys=true"), 4, "verify_wacz has 4 duplicate-key rejections")
    c.eq(remote_text.count("reject_duplicate_keys"), 0, "remote has 0 duplicate-key rejections")
    c.case()
    validate_text = (ROOT / "validate/validate.mbt").read_text(encoding="utf-8")
    c.check("let is_explicit_bodiless = is_bodiless_status ||" in validate_text,
            "validate is_explicit_bodiless starts with bodiless status")
    c.check("!has_body_req" not in validate_text,
            "validate is_explicit_bodiless omits !has_body_req")


def main() -> int:
    return 0 if run_model("code-anchors", check_anchors) else 1


if __name__ == "__main__":
    raise SystemExit(main())
