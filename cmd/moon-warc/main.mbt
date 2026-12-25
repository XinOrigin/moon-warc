///|
fn print_version() -> Unit {
  println("moon-warc " + @warc.library_version())
}

///|
fn print_help(cmd : String) -> Unit {
  let text = match cmd {
    "inspect" =>
      "Usage: moon-warc inspect <file-or-dir>... [--json]\n\nDetect .warc / .warc.gz / .wacz and print record count, type\ndistribution, and offset summary. .warc and .warc.gz files are\nstreamed in 64 KiB chunks; .warc.gz offsets/lengths are compressed\ngzip member offsets as used by CDXJ/WACZ range reads.\n\nMultiple files and/or directories are accepted. Directories are\nscanned recursively for .warc, .warc.gz, and .wacz files; batch\noutput adds a summary (JSON: files[] + summary)."
    "validate" =>
      "Usage: moon-warc validate <file-or-dir>... [--strict|--compat] [--json]\n\nValidate ISO 28500 conformance. --strict is the default.\n--compat downgrades known producer quirks (raw-chunked payload\ndigest, truncated archive prefix) to warnings.\nExit codes: 0 valid, 1 invalid, 2 usage or I/O error.\n\nMultiple files and/or directories are accepted. Directories are\nscanned recursively for .warc, .warc.gz, and .wacz files; batch\noutput adds a summary (JSON: files[] + summary). Batch exit code\nis 2 on any I/O error, else 1 if any file is invalid or failed."
    "index" =>
      "Usage: moon-warc index <file> [--format cdxj|cdx11|jsonl] [--archive-id <id>] [-o <out>]\n\nBuild a CDXJ (default), CDX-11, or JSONL snapshot index. JSONL\nrequires --archive-id and records include snapshot_id, logical\n(decompressed WARC stream) offset/length, url, surt, timestamp,\nmime, status, digest, record_type, record_id, and filename.\nWithout -o, print to stdout."
    "pack" =>
      "Usage: moon-warc pack <file> -o <out.wacz> [--title <title>] [--url <url>] [--date <date>] [--json]\n\nPackage a .warc or .warc.gz archive as WACZ 1.1.1."
    "verify" =>
      "Usage: moon-warc verify <file.wacz> [--json]\n\nVerify a WACZ 1.1.1 container, manifests, CDXJ, and WARC ranges."
    "clean" =>
      "Usage: moon-warc clean <file-or-dir>... -o <out.jsonl> [--json]\n\nClean and deduplicate HTML captures into LLM corpus JSONL.\nMultiple files and/or directories are accepted; directories are\nscanned recursively for .warc, .warc.gz, and .wacz files. All\ninputs are cleaned into one combined JSONL with cross-file\ndeduplication."
    "replay" =>
      "Usage: moon-warc replay <wacz-url> [--url <target-url>] [--timestamp <ts>] [--tail-bytes <n>] [-o <out>] [--json]\n\nReplay a capture from a remote .wacz over HTTP 206 Range requests.\nWithout --url, replays the first page in pages.jsonl; without\n--timestamp, replays the latest capture of that URL. -o writes the\nraw response body to a file. --tail-bytes sets the ZIP tail probe\nsize (default 65664)."
    "snapshot" =>
      "Usage: moon-warc snapshot <file> --url <url> [--timestamp <ts>] [--max-body-bytes <n>] [--body-encoding auto|utf8|base64] [--no-body] [--archive-id <id>] [--json]\n       moon-warc snapshot <file> --offset <n> [--length <n>] [--max-body-bytes <n>] [--body-encoding auto|utf8|base64] [--no-body] [--archive-id <id>] [--json]\n       moon-warc snapshot <file> --snapshot-id <id> --archive-id <id> [--json]\n\nFetch one snapshot's metadata and bounded body preview from a\n.warc, .warc.gz, or .wacz archive. --url selects the latest capture\nof the URL, or the capture at --timestamp (4-17 digits). --offset\nselects the record at that logical (decompressed) WARC stream offset\n(optionally verified by --length). --snapshot-id resolves the\ndeterministic snap_<26-char> ID derived from archive_id, logical\noffset, and length. Revisit records resolve to their payload record\nwhen possible. HTTP chunked transfer encoding and gzip/deflate\ncontent encodings are decoded; unsupported encodings are returned\nraw with decoded=false. --max-body-bytes defaults to 131072 (max\n67108864). Exit codes: 0 found, 1 not found/data error, 2 usage or\nI/O error."
    "extract" =>
      "Usage: moon-warc extract <file> -o <out.jsonl> [--dedup none|exact|simhash|minhash|hybrid] [--min-chars <n>] [--max-chars <n>] [--max-docs <n>] [--url-prefix <p>] [--from <ts>] [--to <ts>] [--mime <m>] [--status-min <n>] [--status-max <n>] [--allowed-languages <csv>] [--max-body-bytes <n>] [--artifact-format jsonl|jsonl.gz] [--json]\n\nExtract clean text documents from HTML captures in a WARC/WARC.GZ/WACZ\narchive into a corpus JSONL (or JSONL.GZ) file. --dedup defaults to none;\nclean (v0.8.8) keeps its hybrid default for human/CI use. Exit codes:\n0 success, 1 data error, 2 usage or I/O error."
    "dedup" =>
      "Usage: moon-warc dedup <corpus.jsonl> --method exact|simhash|minhash|hybrid [--simhash-max-hamming <n>] [--minhash-threshold <t>] [--keep first|longest|highest_quality] [--preview-clusters <n>] [--max-documents <n>] -o <out.jsonl> --report <report.json> [--json]\n\nDeduplicate an extracted corpus JSONL with exact SHA-256, SimHash\nLSH, MinHash LSH, or hybrid matching. Writes the kept corpus JSONL\nto -o and the full report (clusters + mapping) to --report. The\n--json output is a bounded summary with a cluster preview capped by\n--preview-clusters (default 20) and the 256 KiB inline limit; the\nfull mapping is only written to --report. Exit codes: 0 success,\n1 data error, 2 usage or I/O error."
    "quality" =>
      "Usage: moon-warc quality <corpus.jsonl> [--preview-examples <n>] [--max-documents <n>] [-o <report.json>] [--json]\n\nAnalyze corpus quality metrics from an extracted corpus JSONL:\nlength, word counts, quality-score distribution, language and domain\ndistributions, quality histogram, duplicate diagnostics (exact,\nSimHash, MinHash), and average alpha/duplicate-line/unique-token\nratios. Optional -o writes the JSON report to a file. Exit codes:\n0 success, 1 data error, 2 usage or I/O error."
    "export" =>
      "Usage: moon-warc export <corpus.jsonl> --format jsonl|jsonl.gz --corpus-artifact-id <id> [--fields <csv>] [--include-provenance|--no-provenance] [--split-bytes <n>] [--name <name>] [--max-documents <n>] [--max-bytes <n>] [--archive-id <id>] [--archive-sha256 <sha>] -o <out> --manifest <manifest.json> [--json]\n\nExport a corpus JSONL as a dataset with a moon-warc.dataset/1\nmanifest. --corpus-artifact-id is required and recorded in the\nmanifest source and provenance. --fields selects a comma-separated\nsubset of the 17 standard corpus fields (default all). Per-record\n_provenance is included by default (disable with --no-provenance).\nTimestamps derive from the input file mtime so repeated exports are\nbyte-stable. With --split-bytes, -o is an output directory and parts\nare written as part-00001.<ext> (max 64 parts). Exit codes: 0\nsuccess, 1 data error, 2 usage or I/O error."
    _ =>
      "moon-warc \{@warc.library_version()}\n\nUsage:\n  moon-warc <command> [options]\n\nCommands:\n  inspect <file-or-dir>... [--json]\n      Detect .warc / .warc.gz / .wacz and print record count, type\n      distribution, and offset summary. Multiple files or a directory\n      (recursive .warc/.warc.gz/.wacz scan) produce a batch summary.\n  validate <file-or-dir>... [--strict|--compat] [--json]\n      Validate ISO 28500 conformance. Exit 0 valid, 1 invalid,\n      2 usage or I/O error. Batch mode exits 2 on any I/O error,\n      else 1 if any file is invalid or failed.\n  index <file> [--format cdxj|cdx11|jsonl] [--archive-id <id>] [-o <out>]\n      Build a CDXJ (default), CDX-11, or JSONL snapshot index.\n  pack <file> -o <out.wacz> [--title <title>] [--url <url>] [--date <date>] [--json]\n      Package a .warc or .warc.gz archive as WACZ 1.1.1.\n  verify <file.wacz> [--json]\n      Verify a WACZ 1.1.1 container, manifests, CDXJ, and WARC ranges.\n  clean <file-or-dir>... -o <out.jsonl> [--json]\n      Clean and deduplicate HTML captures into LLM corpus JSONL.\n      Multiple files or a directory are cleaned into one combined\n      JSONL with cross-file deduplication.\n  replay <wacz-url> [--url <target-url>] [--timestamp <ts>] [--tail-bytes <n>] [-o <out>] [--json]\n      Replay a capture from a remote .wacz over HTTP 206 Range requests.\n  snapshot <file> --url <url> [--timestamp <ts>] | --offset <n> [--json]\n      Fetch snapshot metadata and a bounded body preview.\n  extract <file> -o <out.jsonl> [--dedup <m>] [--json]\n      Extract clean text documents from HTML captures into corpus JSONL.\n  dedup <corpus.jsonl> --method <m> -o <out.jsonl> --report <report.json> [--json]\n      Deduplicate a corpus with exact/SimHash/MinHash LSH matching.\n  quality <corpus.jsonl> [--json]\n      Analyze corpus quality metrics.\n  export <corpus.jsonl> --format jsonl|jsonl.gz --corpus-artifact-id <id> -o <out> --manifest <manifest.json> [--json]\n      Export a dataset with a provenance manifest.\n  --help, -h\n      Show this help.\n  --version, -V\n      Show the moon-warc version.\n\nExit codes:\n  0  success / valid\n  1  validation, verification, or archive data error\n  2  usage or I/O error"
  }
  println(text)
}

///|
fn early(opts : Options, cmd : String) -> Bool {
  match (opts.help, opts.version) {
    (true, _) => print_help(cmd)
    (false, true) => print_version()
    _ => return false
  }
  true
}

///|
fn reject(
  o : Options,
  c : String,
  allowed : Array[String],
) -> Unit raise CliError {
  let used : Array[String] = []
  if o.strict {
    used.push("strict")
  }
  if o.compat {
    used.push("compat")
  }
  if o.json {
    used.push("json")
  }
  if o.format is Some(_) {
    used.push("format")
  }
  if o.output is Some(_) {
    used.push("output")
  }
  if o.title is Some(_) {
    used.push("title")
  }
  if o.url is Some(_) {
    used.push("url")
  }
  if o.date is Some(_) {
    used.push("date")
  }
  if o.timestamp is Some(_) {
    used.push("timestamp")
  }
  if o.tail_bytes is Some(_) {
    used.push("tail-bytes")
  }
  if o.snapshot_id is Some(_) {
    used.push("snapshot-id")
  }
  if o.offset is Some(_) {
    used.push("offset")
  }
  if o.length is Some(_) {
    used.push("length")
  }
  if o.max_body_bytes is Some(_) {
    used.push("max-body-bytes")
  }
  if o.body_encoding is Some(_) {
    used.push("body-encoding")
  }
  if o.no_body {
    used.push("no-body")
  }
  if o.archive_id is Some(_) {
    used.push("archive-id")
  }
  if o.archive_sha256 is Some(_) {
    used.push("archive-sha256")
  }
  if o.corpus_artifact_id is Some(_) {
    used.push("corpus-artifact-id")
  }
  if o.dedup_method is Some(_) {
    used.push("method")
  }
  if o.extract_dedup is Some(_) {
    used.push("dedup")
  }
  if o.min_chars is Some(_) {
    used.push("min-chars")
  }
  if o.max_chars is Some(_) {
    used.push("max-chars")
  }
  if o.url_prefix is Some(_) {
    used.push("url-prefix")
  }
  if o.from_ts is Some(_) {
    used.push("from")
  }
  if o.to_ts is Some(_) {
    used.push("to")
  }
  if o.allowed_languages is Some(_) {
    used.push("allowed-languages")
  }
  if o.artifact_format is Some(_) {
    used.push("artifact-format")
  }
  if o.mime is Some(_) {
    used.push("mime")
  }
  if o.status_min is Some(_) {
    used.push("status-min")
  }
  if o.status_max is Some(_) {
    used.push("status-max")
  }
  if o.simhash_max_hamming is Some(_) {
    used.push("simhash-max-hamming")
  }
  if o.minhash_threshold is Some(_) {
    used.push("minhash-threshold")
  }
  if o.keep is Some(_) {
    used.push("keep")
  }
  if o.preview_clusters is Some(_) {
    used.push("preview-clusters")
  }
  if o.max_documents is Some(_) {
    used.push("max-documents")
  }
  if o.report is Some(_) {
    used.push("report")
  }
  if o.preview_examples is Some(_) {
    used.push("preview-examples")
  }
  if o.manifest is Some(_) {
    used.push("manifest")
  }
  if o.fields is Some(_) {
    used.push("fields")
  }
  if o.provenance_flag {
    if o.no_provenance {
      used.push("no-provenance")
    } else {
      used.push("include-provenance")
    }
  }
  if o.split_bytes is Some(_) {
    used.push("split-bytes")
  }
  if o.name is Some(_) {
    used.push("name")
  }
  if o.max_bytes is Some(_) {
    used.push("max-bytes")
  }
  for k in used {
    if !allowed.contains(k) {
      raise Usage("unsupported option for " + c)
    }
  }
}

///|
fn require_output(opts : Options, msg : String) -> String raise CliError {
  match opts.output {
    Some(o) => o
    None => raise Usage(msg)
  }
}

///|
async fn dispatch(cmd : String, args : Array[String]) -> Int32 raise CliError {
  let opts = parse_options(args)
  if early(opts, cmd) {
    return 0
  }
  let (allowed, max_pos, err_msg) = match cmd {
    "inspect" =>
      (["json"], -1, "inspect requires at least one <file-or-directory>")
    "validate" =>
      (
        ["json", "strict", "compat"],
        -1,
        "validate requires at least one <file-or-directory>",
      )
    "index" =>
      (
        ["format", "output", "archive-id"],
        1,
        "index requires exactly one <file>",
      )
    "pack" =>
      (
        ["json", "output", "title", "url", "date"],
        1,
        "pack requires exactly one <file>",
      )
    "verify" => (["json"], 1, "verify requires exactly one <file.wacz>")
    "clean" =>
      (
        ["json", "output"],
        -1,
        "clean requires at least one <file-or-directory>",
      )
    "replay" =>
      (
        ["json", "output", "url", "date", "timestamp", "tail-bytes"],
        1,
        "replay requires exactly one <wacz-url>",
      )
    "snapshot" =>
      (
        [
          "json", "url", "timestamp", "snapshot-id", "offset", "length", "max-body-bytes",
          "body-encoding", "no-body", "archive-id",
        ],
        1,
        "snapshot requires exactly one <file>",
      )
    "extract" =>
      (
        [
          "json", "output", "dedup", "min-chars", "max-chars", "max-docs", "max-documents",
          "url-prefix", "from", "to", "mime", "status-min", "status-max", "allowed-languages",
          "max-body-bytes", "artifact-format",
        ],
        1,
        "extract requires exactly one <file>",
      )
    "dedup" =>
      (
        [
          "json", "output", "report", "method", "simhash-max-hamming", "minhash-threshold",
          "keep", "preview-clusters", "max-documents",
        ],
        1,
        "dedup requires exactly one <corpus.jsonl>",
      )
    "quality" =>
      (
        ["json", "output", "preview-examples", "max-documents"],
        1,
        "quality requires exactly one <corpus.jsonl>",
      )
    _ =>
      (
        [
          "json", "output", "manifest", "format", "fields", "include-provenance",
          "no-provenance", "split-bytes", "name", "max-documents", "max-bytes", "archive-id",
          "archive-sha256", "corpus-artifact-id",
        ],
        1,
        "export requires exactly one <corpus.jsonl>",
      )
  }
  reject(opts, cmd, allowed)
  if cmd == "validate" && opts.strict && opts.compat {
    raise Usage("--strict and --compat are mutually exclusive")
  }
  let n = opts.positionals.length()
  if n < 1 || (max_pos > 0 && n > 1) {
    raise Usage(err_msg)
  }
  let mode = match opts.compat {
    true => Compat
    false => Strict
  }
  match cmd {
    "inspect" => cinspect(opts.positionals, opts.json)
    "validate" => cmd_validate((opts.positionals, mode, opts.json))
    "index" => cmd_index(opts.positionals[0], opts)
    "pack" =>
      cpack(
        opts.positionals[0],
        require_output(opts, "pack requires -o <out.wacz>"),
        opts,
      )
    "verify" => cmd_verify(opts.positionals[0], opts.json)
    "clean" =>
      cclean(
        opts.positionals,
        require_output(opts, "clean requires -o <out.jsonl>"),
        opts,
      )
    "replay" => cmd_replay(opts.positionals[0], opts)
    "snapshot" => cmd_snapshot(opts.positionals[0], opts)
    "extract" => cmd_extract(opts.positionals[0], opts)
    "dedup" => cmd_dedup(opts.positionals[0], opts)
    "quality" => cmd_quality(opts.positionals[0], opts)
    _ => cmd_export(opts.positionals[0], opts)
  }
}

///|
async fn run_cli(args : Array[String]) -> Int32 raise CliError {
  if args.is_empty() {
    print_help("")
    return 0
  }
  let first = args[0]
  if first == "help" {
    let cmd = if args.length() > 1 { args[1] } else { "" }
    print_help(cmd)
    return 0
  }
  if first == "--help" || first == "-h" {
    print_help("")
    return 0
  }
  if first == "--version" || first == "-V" || first == "version" {
    print_version()
    return 0
  }
  let rest = args[1:].to_owned()
  match first {
    "inspect"
    | "validate"
    | "index"
    | "pack"
    | "verify"
    | "clean"
    | "replay"
    | "snapshot"
    | "extract"
    | "dedup"
    | "quality"
    | "export" => dispatch(first, rest)
    _ => raise Usage("unknown command '\{first}'")
  }
}

///|
async fn main {
  let args = cli_args()
  let mut code = 0
  try {
    code = run_cli(args)
  } catch {
    err => {
      eprintln("error: " + error_message(err))
      if err is Usage(_) {
        eprintln("Run 'moon-warc --help' for usage.")
      }
      code = error_exit_code(err)
    }
  }
  cli_exit(code)
}
