///|
#cfg(any(target="native", target="wasm"))
async fn ext_tmpdir() -> String {
  @fs.tmpdir(prefix="moon-warc-extract-test")
}

///|
#cfg(any(target="native", target="wasm"))
async fn ext_cleanup(dir : String) -> Unit {
  @fs.remove(dir, recursive=true) catch {
    _ => ()
  }
}

///|
#cfg(target="js")
extern "js" fn ext_tmpdir_js(prefix : String) -> String =
  #| (prefix) => { const fs = require("node:fs"); const os = require("node:os"); const path = require("node:path"); return fs.mkdtempSync(path.join(os.tmpdir(), prefix)); }

///|
#cfg(target="js")
async fn ext_tmpdir() -> String {
  @async.pause()
  ext_tmpdir_js("moon-warc-extract-test-")
}

///|
#cfg(target="js")
extern "js" fn ext_cleanup_js(path : String) -> Unit =
  #| (path) => { try { require("node:fs").rmSync(path, { recursive: true, force: true }); } catch (e) {} }

///|
#cfg(target="js")
async fn ext_cleanup(dir : String) -> Unit {
  @async.pause()
  ext_cleanup_js(dir)
}

///|
fn ext_http_payload(
  status : String,
  headers : Array[(String, String)],
  body : Bytes,
) -> Bytes {
  let sb = StringBuilder()
  sb.write_string("HTTP/1.1 " + status + "\r\n")
  for pair in headers {
    sb.write_string(pair.0 + ": " + pair.1 + "\r\n")
  }
  sb.write_string("\r\n")
  @utf8.encode(sb.to_string()) + body
}

///|
fn ext_response(
  id : String,
  url : String,
  date : String,
  body : Bytes,
  status~ : String = "200 OK",
  ctype~ : String = "text/html; charset=utf-8",
  extra~ : Array[(String, String)] = [],
) -> @codec.WarcRecord {
  let headers : Array[(String, String)] = [
    ("Content-Type", ctype),
    ("Content-Length", body.length().to_string()),
  ]
  headers.append(extra)
  let payload = ext_http_payload(status, headers, body)
  @codec.make_record(
    @header.Warc1_1,
    [
      ("WARC-Type", "response"),
      ("WARC-Record-ID", "<urn:uuid:" + id + ">"),
      ("WARC-Date", date),
      ("WARC-Target-URI", url),
      ("Content-Type", "application/http; msgtype=response"),
      ("Content-Length", payload.length().to_string()),
    ],
    payload,
  )
}

///|
fn ext_html(text : String) -> Bytes {
  @utf8.encode(
    "<!DOCTYPE html><html><body><main><article><p>" +
    text +
    "</p></article></main></body></html>",
  )
}

///|
fn ext_html_title(title : String, text : String) -> Bytes {
  @utf8.encode(
    "<!DOCTYPE html><html><head><title>" +
    title +
    "</title></head><body><main><article><h1>" +
    title +
    "</h1><p>" +
    text +
    "</p></article></main></body></html>",
  )
}

///|
fn ext_base_text() -> String {
  "MoonBit is a modern programming language for cloud and edge computing. It compiles directly to WebAssembly, native binaries, and JavaScript. Web archives store HTTP responses with cryptographic digests and metadata. Corpus cleaning removes scripts, styles, navigation, and boilerplate. Deduplication uses exact SHA-256, SimHash locality-sensitive hashing, and MinHash LSH. "
}

///|
fn ext_near_text() -> String {
  ext_base_text().replace(old="modern", new="contemporary")
}

///|
fn ext_other_text() -> String {
  "Archival engineering preserves historical web pages for research and auditing. WARC files contain request and response records with headers and payloads. WACZ packages archives with indexes and manifests for replay. Quality metrics include length, language, duplicate lines, and token diversity. Datasets should record provenance so downstream users can verify sources. "
}

///|
fn ext_zh_text() -> String {
  "MoonBit 是一门面向云计算与边缘计算的现代编程语言，支持直接编译为高效紧凑的 WebAssembly、原生二进制与 JavaScript 目标代码，非常适合构建跨平台的网页归档与数据处理工具链。遵循 ISO 28500 标准的 WARC 1.1 网页归档格式完整保留了 HTTP 响应头、内容编码与加密校验摘要，配合多成员 Gzip 压缩布局与 CDXJ 索引即可实现低内存流式解析与精确字节范围定位。面向大语言模型训练的语料清洗流程需要去除脚本、样式表与导航栏噪声，自动识别文本语种并结合字符质量指标、SHA-256 精确去重以及 SimHash 与 MinHash 近似去重算法，持续沉淀高价值中文与多语种知识文档。"
}

///|
fn ext_gz_text() -> String {
  "Gzip encoded archival documents preserve compressed HTTP responses with deterministic decompression. Streaming decoders validate checksums and member boundaries before corpus extraction begins. Researchers rely on reproducible decoding across native binaries and WebAssembly runtimes. Every capture records provenance so downstream datasets remain auditable and trustworthy. "
}

///|
fn ext_xhtml_text() -> String {
  "XHTML documents follow XML serialization rules while sharing HTML text extraction semantics. Archival pipelines normalize markup structure and remove navigation boilerplate before indexing. Deterministic extraction keeps quality metrics comparable across document formats and languages. Explicit content type filters ensure only intended captures enter the training corpus. "
}

///|
fn ext_short_text() -> String {
  "Too short to keep."
}

///|
fn ext_low_text() -> String {
  "$$$ 99999 *** 88888 === !!! ### 123456 --- @@@ %%% 77777 *** $$$ 44444 === !!! ### 20260101 --- @@@ %%% 99% +++ *** === $$$ ### 55555 !!! @@@ 00000"
}

///|
fn ext_long_text() -> String {
  let words : Array[String] = []
  for i in 0..<250 {
    words.push("token" + i.to_string().pad_start(4, '0'))
  }
  let caps : Array[String] = []
  for w in words {
    caps.push("cap" + w)
  }
  words.join(" ") + ". " + caps.join(" ") + "."
}

///|
fn ext_fixture_records() -> Array[@codec.WarcRecord] {
  let recs : Array[@codec.WarcRecord] = []
  recs.push(
    @codec.build_warcinfo(
      record_id="<urn:uuid:info>",
      date="2026-01-01T00:00:00Z",
      filename="extract-fixture.warc",
      b"software: moon-warc-test\r\n",
    ),
  )
  recs.push(
    @codec.build_request(
      record_id="<urn:uuid:req>",
      date="2026-01-01T00:00:01Z",
      target_uri="https://example.org/a",
      b"GET /a HTTP/1.1\r\nHost: example.org\r\n\r\n",
    ),
  )
  recs.push(
    ext_response(
      "d1",
      "https://example.org/a",
      "2026-01-01T00:00:01Z",
      ext_html(ext_base_text()),
    ),
  )
  recs.push(
    ext_response(
      "d2",
      "https://mirror.example.org/a",
      "2026-01-01T00:00:02Z",
      ext_html(ext_base_text()),
    ),
  )
  recs.push(
    ext_response(
      "d3",
      "https://example.org/a2",
      "2026-01-02T00:00:03Z",
      ext_html(ext_near_text()),
    ),
  )
  recs.push(
    ext_response(
      "d4",
      "https://other.example.net/b",
      "2026-01-03T00:00:04Z",
      ext_html(ext_other_text()),
    ),
  )
  recs.push(
    ext_response(
      "zh1",
      "https://cn.example.org/zh",
      "2026-01-04T00:00:05Z",
      ext_html(ext_zh_text()),
    ),
  )
  recs.push(
    ext_response(
      "s1",
      "https://example.org/short",
      "2026-01-05T00:00:06Z",
      ext_html(ext_short_text()),
    ),
  )
  recs.push(
    ext_response(
      "lq1",
      "https://example.org/low",
      "2026-01-06T00:00:07Z",
      ext_html(ext_low_text()),
    ),
  )
  recs.push(
    ext_response(
      "nf1",
      "https://example.org/missing",
      "2026-01-07T00:00:08Z",
      ext_html(ext_other_text()),
      status="404 Not Found",
    ),
  )
  recs.push(
    ext_response(
      "tp1",
      "https://example.org/plain",
      "2026-01-08T00:00:09Z",
      @utf8.encode(ext_other_text()),
      ctype="text/plain",
    ),
  )
  recs.push(
    ext_response(
      "gz1",
      "https://example.org/gz",
      "2026-01-09T00:00:10Z",
      @gzip.compress(ext_html(ext_gz_text())),
      extra=[("Content-Encoding", "gzip")],
    ),
  )
  recs.push(
    ext_response(
      "br1",
      "https://example.org/br",
      "2026-01-10T00:00:11Z",
      b"\x0b\x02\x80hello",
      extra=[("Content-Encoding", "br")],
    ),
  )
  recs.push(
    ext_response(
      "xhtml1",
      "https://example.org/xhtml",
      "2026-01-11T00:00:12Z",
      ext_html(ext_xhtml_text()),
      ctype="application/xhtml+xml",
    ),
  )
  recs
}

///|
fn ext_long_records() -> Array[@codec.WarcRecord] {
  [
    ext_response(
      "long1",
      "https://example.org/long",
      "2026-02-01T00:00:01Z",
      ext_html(ext_long_text()),
    ),
    ext_response(
      "short1",
      "https://example.org/short",
      "2026-02-01T00:00:02Z",
      ext_html(ext_short_text()),
    ),
  ]
}

///|
fn ext_opts(args : Array[String]) -> Options {
  parse_options(args) catch {
    e => abort("parse_options failed: " + error_message(e))
  }
}

///|
fn ext_params(args : Array[String]) -> ExtractParams {
  let opts = ext_opts(args)
  extract_params_from_options(opts) catch {
    e => abort("extract_params_from_options failed: " + error_message(e))
  }
}

///|
fn ext_usage_err(args : Array[String]) -> String {
  try {
    let opts = parse_options(args)
    ignore(extract_params_from_options(opts))
    "ok"
  } catch {
    Usage(m) => m
    _ => "other"
  }
}

///|
async fn ext_write_bytes(path : String, data : Bytes) -> Unit {
  write_file_bytes(path, data) catch {
    e => abort("write failed: " + error_message(e))
  }
}

///|
async fn ext_write_warc(
  dir : String,
  name : String,
  records : Array[@codec.WarcRecord],
) -> String {
  let path = dir + "/" + name
  ext_write_bytes(path, @warc.encode_archive(records))
  path
}

///|
async fn ext_write_warc_gz(
  dir : String,
  name : String,
  records : Array[@codec.WarcRecord],
) -> String {
  let path = dir + "/" + name
  ext_write_bytes(path, @warc.encode_archive_gz(records))
  path
}

///|
async fn ext_write_wacz(
  dir : String,
  name : String,
  records : Array[@codec.WarcRecord],
) -> String {
  let archive_bytes = @warc.encode_archive_gz(records)
  let pkg = match
    @warc.package_wacz(
      records,
      archive_bytes,
      warc_filename="extract-fixture.warc.gz",
      title="Extract Fixture",
    ) {
    Ok(p) => p
    Err(_) => abort("package_wacz failed")
  }
  let path = dir + "/" + name
  ext_write_bytes(path, pkg.bytes)
  path
}

///|
async fn ext_read_text(path : String) -> String {
  let bytes = read_file_bytes(path) catch {
    e => abort("read failed: " + error_message(e))
  }
  @utf8.decode(bytes) catch {
    _ => abort("invalid UTF-8 in " + path)
  }
}

///|
async fn ext_run(path : String, opts : Options) -> Int32 {
  cmd_extract(path, opts) catch {
    e => abort("extract failed: " + error_message(e))
  }
}

///|
async fn ext_run_docs(
  warc : String,
  out : String,
  args : Array[String],
) -> Array[Json] {
  let opts = ext_opts([warc, "-o", out] + args)
  let code = ext_run(warc, opts)
  if code != 0 {
    abort("extract returned " + code.to_string())
  }
  ext_parse_jsonl(ext_read_text(out))
}

///|
fn ext_parse_jsonl(text : String) -> Array[Json] {
  let out : Array[Json] = []
  for raw in text.split("\n") {
    let line = raw.trim().to_owned()
    if line.is_empty() {
      continue
    }
    let parsed = @json.parse(line) catch {
      _ => abort("invalid JSONL line: " + line)
    }
    out.push(parsed)
  }
  out
}

///|
fn ext_obj(j : Json) -> Map[String, Json] {
  match j {
    Json::Object(o) => o
    _ => abort("expected JSON object")
  }
}

///|
fn ext_str(o : Map[String, Json], key : String) -> String {
  match o.get(key) {
    Some(Json::String(s)) => s
    _ => abort("missing string field " + key)
  }
}

///|
fn ext_record_ids(docs : Array[Json]) -> Array[String] {
  let out : Array[String] = []
  for d in docs {
    out.push(ext_str(ext_obj(d), "record_id"))
  }
  out
}

///|
fn ext_urls(docs : Array[Json]) -> Array[String] {
  let out : Array[String] = []
  for d in docs {
    out.push(ext_str(ext_obj(d), "url"))
  }
  out
}

///|
async test "extract params: defaults, aliases, and valid boundaries" {
  let d = ext_params([])
  assert_eq(d.dedup, "none")
  assert_eq(d.min_chars, 80)
  assert_eq(d.max_chars, 500000)
  assert_eq(d.max_docs, 1000)
  assert_eq(d.url_prefix, None)
  assert_eq(d.from_ts, None)
  assert_eq(d.to_ts, None)
  assert_eq(d.allowed_languages, None)
  assert_eq(d.max_body_bytes, 2097152)
  assert_eq(d.artifact_format, "jsonl")
  assert_eq(d.status_min, 200)
  assert_eq(d.status_max, 299)
  assert_eq(d.mime, "text/html")
  let full = ext_params([
    "in.warc", "--dedup", "hybrid", "--min-chars", "10", "--max-chars", "2000", "--max-docs",
    "5", "--url-prefix", "https://example.org/", "--from", "2026", "--to", "20260102",
    "--mime", "text/*", "--status-min", "201", "--status-max", "404", "--allowed-languages",
    " en , zh ,, ", "--max-body-bytes", "4096", "--artifact-format", "jsonl.gz",
    "-o", "out.jsonl.gz", "--json",
  ])
  assert_eq(full.dedup, "hybrid")
  assert_eq(full.min_chars, 10)
  assert_eq(full.max_chars, 2000)
  assert_eq(full.max_docs, 5)
  assert_eq(full.url_prefix, Some("https://example.org/"))
  assert_eq(full.from_ts, Some("20260000000000000"))
  assert_eq(full.to_ts, Some("20260102999999999"))
  assert_eq(full.allowed_languages, Some(["en", "zh"]))
  assert_eq(full.max_body_bytes, 4096)
  assert_eq(full.artifact_format, "jsonl.gz")
  assert_eq(full.status_min, 201)
  assert_eq(full.status_max, 404)
  assert_eq(full.mime, "text/*")
  let alias_opts = ext_params(["in.warc", "--max-documents", "7"])
  assert_eq(alias_opts.max_docs, 7)
  let alias_inline = ext_params(["in.warc", "--max-documents=9"])
  assert_eq(alias_inline.max_docs, 9)
  let alias_override = ext_params([
    "in.warc", "--max-docs", "3", "--max-documents", "4",
  ])
  assert_eq(alias_override.max_docs, 4)
  let empty_langs = ext_params(["in.warc", "--allowed-languages", " , , "])
  assert_eq(empty_langs.allowed_languages, None)
  let empty_langs_str = ext_params(["in.warc", "--allowed-languages", ""])
  assert_eq(empty_langs_str.allowed_languages, None)
  let from17 = ext_params(["in.warc", "--from", "20260101000000000"])
  assert_eq(from17.from_ts, Some("20260101000000000"))
  let from5 = ext_params(["in.warc", "--from", "20261"])
  assert_eq(from5.from_ts, Some("20261000000000000"))
  let to11 = ext_params(["in.warc", "--to", "20260101999"])
  assert_eq(to11.to_ts, Some("20260101999999999"))
  let to9 = ext_params(["in.warc", "--to", "202601019"])
  assert_eq(to9.to_ts, Some("20260101999999999"))
  let to4 = ext_params(["in.warc", "--to", "2026"])
  assert_eq(to4.to_ts, Some("20269999999999999"))
  let modes = ["none", "exact", "simhash", "minhash", "hybrid"]
  for m in modes {
    assert_eq(ext_params(["in.warc", "--dedup", m]).dedup, m)
  }
  for f in ["jsonl", "jsonl.gz"] {
    assert_eq(
      ext_params(["in.warc", "--artifact-format", f]).artifact_format,
      f,
    )
  }
  let min_ok = ext_params(["in.warc", "--min-chars", "0", "--max-chars", "1000"])
  assert_eq((min_ok.min_chars, min_ok.max_chars), (0, 1000))
  let max_ok = ext_params([
    "in.warc", "--min-chars", "100000", "--max-chars", "2000000",
  ])
  assert_eq((max_ok.min_chars, max_ok.max_chars), (100000, 2000000))
  assert_eq(ext_params(["in.warc", "--max-docs", "1"]).max_docs, 1)
  assert_eq(ext_params(["in.warc", "--max-docs", "1000000"]).max_docs, 1000000)
  assert_eq(ext_params(["in.warc", "--max-body-bytes", "1"]).max_body_bytes, 1)
  assert_eq(
    ext_params(["in.warc", "--max-body-bytes", "16777216"]).max_body_bytes,
    16777216,
  )
  let status_ok = ext_params([
    "in.warc", "--status-min", "100", "--status-max", "599",
  ])
  assert_eq((status_ok.status_min, status_ok.status_max), (100, 599))
  let mime128 = "a".repeat(128)
  assert_eq(ext_params(["in.warc", "--mime", mime128]).mime, mime128)
  let mime_spaced = " " + mime128 + " "
  assert_eq(ext_params(["in.warc", "--mime", mime_spaced]).mime, mime_spaced)
  let lang16 = "一二三四五六七八九十一二三四五六"
  assert_eq(lang16.char_length(), 16)
  assert_eq(
    ext_params(["in.warc", "--allowed-languages", lang16]).allowed_languages,
    Some([lang16]),
  )
  let langs32 : Array[String] = []
  for i in 0..<32 {
    langs32.push("l" + i.to_string())
  }
  let parsed32 = ext_params([
    "in.warc",
    "--allowed-languages",
    langs32.join(","),
  ])
  assert_eq(parsed32.allowed_languages.unwrap().length(), 32)
}

///|
async test "extract params: validation errors and ranges" {
  let cases : Array[(Array[String], String)] = [
    (
      ["in.warc", "--dedup", "bogus"],
      "--dedup must be none, exact, simhash, minhash, or hybrid",
    ),
    (
      ["in.warc", "--min-chars", "-1"],
      "--min-chars requires an integer in [0, 100000]",
    ),
    (
      ["in.warc", "--min-chars", "100001"],
      "--min-chars requires an integer in [0, 100000]",
    ),
    (
      ["in.warc", "--max-chars", "999"],
      "--max-chars requires an integer in [1000, 2000000]",
    ),
    (
      ["in.warc", "--max-chars", "2000001"],
      "--max-chars requires an integer in [1000, 2000000]",
    ),
    (
      ["in.warc", "--min-chars", "2000", "--max-chars", "1000"],
      "--min-chars must be <= --max-chars",
    ),
    (
      ["in.warc", "--max-docs", "0"],
      "--max-docs requires an integer in [1, 1000000]",
    ),
    (
      ["in.warc", "--max-docs", "1000001"],
      "--max-docs requires an integer in [1, 1000000]",
    ),
    (
      ["in.warc", "--max-body-bytes", "0"],
      "--max-body-bytes requires a positive integer",
    ),
    (
      ["in.warc", "--max-body-bytes", "16777217"],
      "--max-body-bytes requires an integer in [1, 16777216]",
    ),
    (
      ["in.warc", "--artifact-format", "bogus"],
      "--artifact-format must be jsonl or jsonl.gz",
    ),
    (
      ["in.warc", "--status-min", "300", "--status-max", "200"],
      "--status-min must be <= --status-max",
    ),
    (
      ["in.warc", "--status-min", "99"],
      "--status-min requires an integer in [100, 599]",
    ),
    (
      ["in.warc", "--status-max", "600"],
      "--status-max requires an integer in [100, 599]",
    ),
    (
      ["in.warc", "--mime", ""],
      "--mime requires a non-empty value of at most 128 characters",
    ),
    (
      ["in.warc", "--mime", "   "],
      "--mime requires a non-empty value of at most 128 characters",
    ),
    (
      ["in.warc", "--mime", "a".repeat(129)],
      "--mime requires a non-empty value of at most 128 characters",
    ),
    (["in.warc", "--from", "123"], "--from requires 4-17 digits"),
    (["in.warc", "--from", "2026-01-01"], "--from requires 4-17 digits"),
    (["in.warc", "--from", "123456789012345678"], "--from requires 4-17 digits"),
    (["in.warc", "--to", "abc"], "--to requires 4-17 digits"),
    (["in.warc", "--to", "202601010000000000"], "--to requires 4-17 digits"),
    (
      ["in.warc", "--allowed-languages", "a".repeat(17)],
      "--allowed-languages entries must be <= 16 characters",
    ),
    (
      [
        "in.warc", "--allowed-languages", "一二三四五六七八九十一二三四五六七",
      ],
      "--allowed-languages entries must be <= 16 characters",
    ),
  ]
  for c in cases {
    let got = ext_usage_err(c.0)
    assert_true(got.contains(c.1))
  }
  let langs33 : Array[String] = []
  for i in 0..<33 {
    langs33.push("l" + i.to_string())
  }
  let too_many = ext_usage_err([
    "in.warc",
    "--allowed-languages",
    langs33.join(","),
  ])
  assert_true(
    too_many.contains("--allowed-languages accepts at most 32 languages"),
  )
  let mime129 = ext_usage_err(["in.warc", "--mime", "中".repeat(129)])
  assert_true(
    mime129.contains(
      "--mime requires a non-empty value of at most 128 characters",
    ),
  )
}

///|
async test "extract timestamp validation and WARC date normalization" {
  assert_eq(validate_timestamp_flag("--from", "2026", '0'), "20260000000000000")
  assert_eq(validate_timestamp_flag("--to", "2026", '9'), "20269999999999999")
  assert_eq(
    validate_timestamp_flag("--from", " 20260102 ", '0'),
    "20260102000000000",
  )
  assert_eq(
    validate_timestamp_flag("--from", "20260101000000000", '0'),
    "20260101000000000",
  )
  assert_eq(
    validate_timestamp_flag("--to", "20260101000000000", '9'),
    "20260101000000000",
  )
  let bads = ["", "123", "2026-01-01", "202601010000000000", "abcd", "2026 01"]
  for b in bads {
    let msg = try {
      ignore(validate_timestamp_flag("--from", b, '0'))
      "ok"
    } catch {
      Usage(m) => m
      _ => "other"
    }
    assert_true(msg.contains("--from requires 4-17 digits"))
  }
  assert_eq(normalize_warc_date("2026-01-01T00:00:00Z"), "20260101000000000")
  assert_eq(normalize_warc_date("2026-01-01T00:00:00.5Z"), "20260101000000500")
  assert_eq(normalize_warc_date("2026-01-01T00:00:00.05Z"), "20260101000000050")
  assert_eq(
    normalize_warc_date("2026-01-01T00:00:00.123Z"),
    "20260101000000123",
  )
  assert_eq(
    normalize_warc_date("2026-01-01T00:00:00.123456Z"),
    "20260101000000123",
  )
  assert_eq(normalize_warc_date("20260101000000"), "20260101000000000")
  assert_eq(normalize_warc_date("202601010000000001234"), "20260101000000000")
  assert_eq(normalize_warc_date("2026-13-45T99:99:99Z"), "20261345999999000")
  assert_eq(normalize_warc_date("not-a-date"), "")
  assert_eq(normalize_warc_date(""), "")
}

///|
async test "extract filters: url prefix, date range, mime matching" {
  let r1 = ext_response(
    "r1",
    "https://example.org/a",
    "2026-01-01T00:00:00Z",
    ext_html(ext_base_text()),
  )
  let r2 = ext_response(
    "r2",
    "https://example.org/b",
    "2026-01-02T00:00:00.500Z",
    ext_html(ext_base_text()),
  )
  let r3 = ext_response(
    "r3",
    "https://other.example.net/c",
    "2026-01-03T00:00:00Z",
    ext_html(ext_base_text()),
  )
  let r4 = @codec.make_record(
    @header.Warc1_1,
    [
      ("WARC-Type", "response"),
      ("WARC-Record-ID", "<urn:uuid:r4>"),
      ("WARC-Target-URI", "https://example.org/d"),
      ("Content-Type", "application/http; msgtype=response"),
      ("Content-Length", "0"),
    ],
    b"",
  )
  let r5 = ext_response(
    "r5",
    "https://example.org/e",
    "2026-01-04T00:00:00Z",
    @utf8.encode(ext_other_text()),
    ctype="text/plain",
  )
  let r6 = ext_response(
    "r6",
    "https://example.org/f",
    "2026-01-05T00:00:00Z",
    ext_html(ext_xhtml_text()),
    ctype="application/xhtml+xml",
  )
  let r7 = @codec.build_request(
    record_id="<urn:uuid:r7>",
    date="2026-01-06T00:00:00Z",
    target_uri="https://example.org/g",
    b"GET /g HTTP/1.1\r\nHost: example.org\r\n\r\n",
  )
  let r8 = ext_response(
    "r8",
    "https://example.org/h",
    "2026-01-07T00:00:00Z",
    ext_html(ext_base_text()),
    ctype="TEXT/HTML",
  )
  let r9 = ext_response(
    "r9",
    "https://example.org/i",
    "2026-01-08T00:00:00Z",
    ext_html(ext_base_text()),
    ctype="text/html; charset=utf-8",
  )
  let r10 = @codec.make_record(
    @header.Warc1_1,
    [
      ("WARC-Type", "response"),
      ("WARC-Record-ID", "<urn:uuid:r10>"),
      ("WARC-Date", "2026-01-09T00:00:00Z"),
      ("WARC-Target-URI", "https://example.org/j"),
      ("Content-Type", "application/http; msgtype=response"),
      ("Content-Length", "5"),
    ],
    b"nope!",
  )
  let r11 = @codec.make_record(
    @header.Warc1_1,
    [
      ("WARC-Type", "response"),
      ("WARC-Record-ID", "<urn:uuid:r11>"),
      ("WARC-Date", "2026-01-10T00:00:00Z"),
      ("WARC-Target-URI", "https://example.org/k"),
      ("Content-Type", "application/http; msgtype=response"),
      ("Content-Length", "20"),
    ],
    ext_http_payload("200 OK", [], b"<html></html>"),
  )
  let r12 = ext_response(
    "r12",
    "https://example.org/l",
    "202601010000000001234",
    ext_html(ext_base_text()),
  )
  let default = ext_params([])
  for r in [r1, r2, r3, r4, r5, r6, r7, r8, r9, r10, r11, r12] {
    assert_true(extract_record_matches_filter(r, default))
  }
  let prefix = ext_params(["--url-prefix", "https://example.org/"])
  assert_true(extract_record_matches_filter(r1, prefix))
  assert_true(extract_record_matches_filter(r2, prefix))
  assert_false(extract_record_matches_filter(r3, prefix))
  assert_true(extract_record_matches_filter(r4, prefix))
  assert_true(extract_record_matches_filter(r7, prefix))
  let empty_prefix = ext_params(["--url-prefix", ""])
  assert_true(extract_record_matches_filter(r3, empty_prefix))
  let day2 = ext_params(["--from", "20260102", "--to", "20260102"])
  assert_false(extract_record_matches_filter(r1, day2))
  assert_true(extract_record_matches_filter(r2, day2))
  assert_false(extract_record_matches_filter(r3, day2))
  assert_false(extract_record_matches_filter(r4, day2))
  let after_ms = ext_params(["--from", "20260102000000001"])
  assert_true(extract_record_matches_filter(r2, after_ms))
  assert_false(extract_record_matches_filter(r1, after_ms))
  let after_600 = ext_params(["--from", "20260102000000600"])
  assert_false(extract_record_matches_filter(r2, after_600))
  let to_499 = ext_params(["--to", "20260102000000499"])
  assert_false(extract_record_matches_filter(r2, to_499))
  let to_500 = ext_params(["--to", "20260102000000500"])
  assert_true(extract_record_matches_filter(r2, to_500))
  let year = ext_params(["--from", "2026", "--to", "2026"])
  assert_true(extract_record_matches_filter(r1, year))
  assert_true(extract_record_matches_filter(r2, year))
  assert_true(extract_record_matches_filter(r3, year))
  assert_false(extract_record_matches_filter(r4, year))
  assert_true(extract_record_matches_filter(r5, year))
  assert_true(extract_record_matches_filter(r6, year))
  let to_exact = ext_params(["--to", "20260101000000000"])
  assert_true(extract_record_matches_filter(r12, to_exact))
  assert_false(extract_record_matches_filter(r2, to_exact))
  assert_true(extract_mime_matches("text/html", "text/html"))
  assert_true(extract_mime_matches("TEXT/HTML", "text/html"))
  assert_true(extract_mime_matches(" text/html ", " text/html "))
  assert_true(extract_mime_matches("text/*", "text/html"))
  assert_true(extract_mime_matches("text/*", "text/plain"))
  assert_false(extract_mime_matches("text/*", "application/xhtml+xml"))
  assert_true(extract_mime_matches("*", "anything/here"))
  assert_true(extract_mime_matches("*/*", "text/html"))
  assert_true(extract_mime_matches("*/*", "application/xhtml+xml"))
  assert_true(extract_mime_matches(" */* ", "text/plain"))
  assert_true(
    extract_mime_matches("application/xhtml+xml", "application/xhtml+xml"),
  )
  assert_false(extract_mime_matches("text/html", "text/htmlx"))
  assert_false(extract_mime_matches("text/html", "text/plain"))
  assert_true(extract_record_matches_mime(r1, default))
  assert_true(extract_record_matches_mime(r8, default))
  assert_true(extract_record_matches_mime(r9, default))
  assert_false(extract_record_matches_mime(r5, default))
  assert_false(extract_record_matches_mime(r6, default))
  assert_false(extract_record_matches_mime(r7, default))
  assert_false(extract_record_matches_mime(r10, default))
  assert_false(extract_record_matches_mime(r11, default))
  let text_star = ext_params(["--mime", "text/*"])
  assert_true(extract_record_matches_mime(r5, text_star))
  assert_true(extract_record_matches_mime(r1, text_star))
  assert_false(extract_record_matches_mime(r6, text_star))
  let xhtml = ext_params(["--mime", "application/xhtml+xml"])
  assert_true(extract_record_matches_mime(r6, xhtml))
  assert_false(extract_record_matches_mime(r1, xhtml))
  let app_star = ext_params(["--mime", "application/*"])
  assert_true(extract_record_matches_mime(r6, app_star))
  let any_mime = ext_params(["--mime", "*"])
  assert_true(extract_record_matches_mime(r5, any_mime))
  assert_true(extract_record_matches_mime(r6, any_mime))
  assert_false(extract_record_matches_mime(r7, any_mime))
  let star_slash_star = ext_params(["--mime", "*/*"])
  assert_true(extract_record_matches_mime(r1, star_slash_star))
  assert_true(extract_record_matches_mime(r5, star_slash_star))
  assert_true(extract_record_matches_mime(r6, star_slash_star))
  assert_false(extract_record_matches_mime(r7, star_slash_star))
  assert_false(extract_record_matches_mime(r10, star_slash_star))
}

///|
async test "extract summary JSON: fields, escaping, sorted languages" {
  let languages : Map[String, Int32] = Map([])
  languages["zh"] = 1
  languages["en"] = 5
  languages["ja"] = 2
  assert_eq(extract_languages_json(languages), "\"en\":5,\"ja\":2,\"zh\":1")
  let empty_langs : Map[String, Int32] = Map([])
  assert_eq(extract_languages_json(empty_langs), "")
  let summary = extract_summary_json(
    "in\"put\\a.warc", "out\n.jsonl", "jsonl.gz", 14, 9, 6, 4, 1, 1, 1, 0, 1, 1,
    1, 7260L, 2218L, languages, 2101,
  )
  let expected = "{\"ok\":true,\"file\":\"in\\\"put\\\\a.warc\",\"output\":\"out\\n.jsonl\",\"format\":\"jsonl.gz\",\"records\":14,\"html_candidates\":9,\"kept_documents\":6,\"dropped\":{\"non_html\":4,\"http_status\":1,\"too_short\":1,\"low_quality\":1,\"language\":0,\"exact_dup\":1,\"near_dup\":1,\"unsupported_encoding\":1},\"total_input_bytes\":7260,\"total_output_chars\":2218,\"languages\":{\"en\":5,\"ja\":2,\"zh\":1},\"jsonl_bytes\":2101}"
  assert_eq(summary, expected)
  let parsed = @json.parse(summary) catch { _ => abort("summary invalid JSON") }
  let o = ext_obj(parsed)
  assert_eq(o.get("ok"), Some(Json::boolean(true)))
  assert_eq(o.get("file"), Some(Json::string("in\"put\\a.warc")))
  assert_eq(o.get("output"), Some(Json::string("out\n.jsonl")))
  assert_eq(o.get("format"), Some(Json::string("jsonl.gz")))
  assert_eq(o.get("records"), Some(Json::number(14.0)))
  assert_eq(o.get("html_candidates"), Some(Json::number(9.0)))
  assert_eq(o.get("kept_documents"), Some(Json::number(6.0)))
  assert_eq(o.get("total_input_bytes"), Some(Json::number(7260.0)))
  assert_eq(o.get("total_output_chars"), Some(Json::number(2218.0)))
  assert_eq(o.get("jsonl_bytes"), Some(Json::number(2101.0)))
  match o.get("dropped") {
    Some(Json::Object(d)) => {
      assert_eq(d.get("non_html"), Some(Json::number(4.0)))
      assert_eq(d.get("http_status"), Some(Json::number(1.0)))
      assert_eq(d.get("too_short"), Some(Json::number(1.0)))
      assert_eq(d.get("low_quality"), Some(Json::number(1.0)))
      assert_eq(d.get("language"), Some(Json::number(0.0)))
      assert_eq(d.get("exact_dup"), Some(Json::number(1.0)))
      assert_eq(d.get("near_dup"), Some(Json::number(1.0)))
      assert_eq(d.get("unsupported_encoding"), Some(Json::number(1.0)))
    }
    _ => abort("dropped not object")
  }
  match o.get("languages") {
    Some(Json::Object(l)) => {
      assert_eq(l.get("en"), Some(Json::number(5.0)))
      assert_eq(l.get("ja"), Some(Json::number(2.0)))
      assert_eq(l.get("zh"), Some(Json::number(1.0)))
    }
    _ => abort("languages not object")
  }
  let empty_summary = extract_summary_json(
    "in.warc", "out.jsonl", "jsonl", 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0L, 0L, empty_langs,
    0,
  )
  assert_true(empty_summary.contains("\"languages\":{}"))
  assert_true(empty_summary.contains("\"jsonl_bytes\":0"))
}

///|
async test "extract corpus_doc_from_extracted preserves fields" {
  let src : @corpus.CorpusDocument = {
    record_id: "<urn:uuid:doc>",
    url: "https://example.org/doc",
    surt: "org,example)/doc",
    date: "2026-01-01T00:00:00Z",
    title: Some("Doc Title"),
    language: "en",
    text: "Extracted document text for conversion checks.",
    char_count: 47,
    word_count: 6,
    alpha_ratio: 0.9,
    duplicate_line_ratio: 0.0,
    unique_token_ratio: 0.8,
    quality_score: 0.75,
    content_sha256: "abc123",
    simhash: "0123456789abcdef",
    warc_offset: 123L,
    warc_length: 456L,
  }
  let doc = corpus_doc_from_extracted(src)
  assert_eq(doc.line, "")
  assert_eq(doc.record_id, src.record_id)
  assert_eq(doc.url, src.url)
  assert_eq(doc.title, src.title)
  assert_eq(doc.language, src.language)
  assert_eq(doc.text, src.text)
  assert_eq(doc.char_count, src.char_count)
  assert_eq(doc.word_count, src.word_count)
  assert_eq(doc.alpha_ratio, src.alpha_ratio)
  assert_eq(doc.duplicate_line_ratio, src.duplicate_line_ratio)
  assert_eq(doc.unique_token_ratio, src.unique_token_ratio)
  assert_eq(doc.quality_score, src.quality_score)
  assert_eq(doc.content_sha256, src.content_sha256)
  assert_eq(doc.simhash, src.simhash)
  assert_eq(doc.link_count, None)
}

///|
async test "extract end-to-end: default jsonl and jsonl.gz output" {
  let dir = ext_tmpdir()
  defer @async.protect_from_cancel(() => ext_cleanup(dir))
  let warc = ext_write_warc(dir, "fixture.warc", ext_fixture_records())
  let out = dir + "/out.jsonl"
  let opts = ext_opts([warc, "-o", out])
  let code = ext_run(warc, opts)
  assert_eq(code, 0)
  let text = ext_read_text(out)
  let docs = ext_parse_jsonl(text)
  assert_eq(docs.length(), 6)
  assert_eq(ext_record_ids(docs), [
    "<urn:uuid:d1>", "<urn:uuid:d2>", "<urn:uuid:d3>", "<urn:uuid:d4>", "<urn:uuid:zh1>",
    "<urn:uuid:gz1>",
  ])
  assert_eq(ext_urls(docs), [
    "https://example.org/a", "https://mirror.example.org/a", "https://example.org/a2",
    "https://other.example.net/b", "https://cn.example.org/zh", "https://example.org/gz",
  ])
  let first = ext_obj(docs[0])
  assert_eq(first.length(), 17)
  assert_true(
    ext_str(first, "text").contains("MoonBit is a modern programming language"),
  )
  assert_eq(ext_str(first, "language"), "en")
  assert_eq(first.get("title"), Some(Json::null()))
  assert_eq(ext_str(first, "content_sha256").length(), 64)
  assert_eq(ext_str(first, "simhash").length(), 16)
  assert_eq(first.get("char_count"), Some(Json::number(372.0)))
  match first.get("warc_offset") {
    Some(Json::Number(n, ..)) => assert_true(n > 0.0)
    _ => abort("warc_offset not a number")
  }
  match first.get("warc_length") {
    Some(Json::Number(n, ..)) => assert_true(n > 0.0)
    _ => abort("warc_length not a number")
  }
  let zh = ext_obj(docs[4])
  assert_eq(ext_str(zh, "language"), "zh")
  assert_true(ext_str(zh, "text").contains("MoonBit 是一门"))
  let gz = ext_obj(docs[5])
  assert_true(ext_str(gz, "text").contains("Gzip encoded archival documents"))
  let gz_out = dir + "/out.jsonl.gz"
  let gz_opts = ext_opts([warc, "-o", gz_out, "--artifact-format", "jsonl.gz"])
  assert_eq(ext_run(warc, gz_opts), 0)
  let gz_bytes = read_file_bytes(gz_out) catch {
    e => abort("read gz failed: " + error_message(e))
  }
  assert_eq(gz_bytes[0], b'\x1f')
  assert_eq(gz_bytes[1], b'\x8b')
  let decompressed = match @gzip.decompress(gz_bytes[:]) {
    Ok(b) => b
    Err(_) => abort("gzip decompress failed")
  }
  assert_eq(@utf8.decode(decompressed), text)
  let empty_out = dir + "/empty.jsonl.gz"
  let empty_opts = ext_opts([
    warc, "-o", empty_out, "--min-chars", "500", "--artifact-format", "jsonl.gz",
  ])
  assert_eq(ext_run(warc, empty_opts), 0)
  let empty_bytes = read_file_bytes(empty_out) catch {
    e => abort("read empty gz failed: " + error_message(e))
  }
  assert_eq(empty_bytes[0], b'\x1f')
  assert_eq(empty_bytes[1], b'\x8b')
  let empty_raw = match @gzip.decompress(empty_bytes[:]) {
    Ok(b) => b
    Err(_) => abort("empty gzip decompress failed")
  }
  assert_eq(empty_raw.length(), 0)
  let filtered_gz_out = dir + "/filtered.jsonl.gz"
  let filtered_gz_opts = ext_opts([
    warc, "-o", filtered_gz_out, "--mime", "text/*", "--dedup", "exact", "--artifact-format",
    "jsonl.gz",
  ])
  assert_eq(ext_run(warc, filtered_gz_opts), 0)
  let filtered_gz_bytes = read_file_bytes(filtered_gz_out) catch {
    e => abort("read filtered gz failed: " + error_message(e))
  }
  let filtered_gz_raw = match @gzip.decompress(filtered_gz_bytes[:]) {
    Ok(b) => b
    Err(_) => abort("filtered gzip decompress failed")
  }
  let filtered_plain_out = dir + "/filtered.jsonl"
  let filtered_plain_opts = ext_opts([
    warc, "-o", filtered_plain_out, "--mime", "text/*", "--dedup", "exact",
  ])
  assert_eq(ext_run(warc, filtered_plain_opts), 0)
  let filtered_plain_text = ext_read_text(filtered_plain_out)
  assert_eq(@utf8.decode(filtered_gz_raw), filtered_plain_text)
  assert_eq(ext_record_ids(ext_parse_jsonl(filtered_plain_text)), [
    "<urn:uuid:d1>", "<urn:uuid:d3>", "<urn:uuid:d4>", "<urn:uuid:zh1>", "<urn:uuid:gz1>",
  ])
}

///|
async test "extract end-to-end: filters and limits" {
  let dir = ext_tmpdir()
  defer @async.protect_from_cancel(() => ext_cleanup(dir))
  let warc = ext_write_warc(dir, "fixture.warc", ext_fixture_records())
  let out = dir + "/out.jsonl"
  let prefix_docs = ext_run_docs(warc, out, [
    "--url-prefix", "https://example.org/",
  ])
  assert_eq(ext_record_ids(prefix_docs), [
    "<urn:uuid:d1>", "<urn:uuid:d3>", "<urn:uuid:gz1>",
  ])
  let date_docs = ext_run_docs(warc, out, [
    "--from", "20260102", "--to", "20260103",
  ])
  assert_eq(ext_record_ids(date_docs), ["<urn:uuid:d3>", "<urn:uuid:d4>"])
  let year_docs = ext_run_docs(warc, out, ["--from", "2026", "--to", "2026"])
  assert_eq(year_docs.length(), 6)
  let to_day_docs = ext_run_docs(warc, out, ["--to", "20260102"])
  assert_eq(ext_record_ids(to_day_docs), [
    "<urn:uuid:d1>", "<urn:uuid:d2>", "<urn:uuid:d3>",
  ])
  let frac_docs = ext_run_docs(warc, out, ["--from", "20260102000000001"])
  assert_eq(ext_record_ids(frac_docs), [
    "<urn:uuid:d3>", "<urn:uuid:d4>", "<urn:uuid:zh1>", "<urn:uuid:gz1>",
  ])
  let zh_docs = ext_run_docs(warc, out, ["--allowed-languages", "zh"])
  assert_eq(ext_record_ids(zh_docs), ["<urn:uuid:zh1>"])
  assert_eq(ext_str(ext_obj(zh_docs[0]), "language"), "zh")
  let multi_lang_docs = ext_run_docs(warc, out, [
    "--allowed-languages", "en, zh",
  ])
  assert_eq(ext_record_ids(multi_lang_docs), [
    "<urn:uuid:d1>", "<urn:uuid:d2>", "<urn:uuid:d3>", "<urn:uuid:d4>", "<urn:uuid:zh1>",
    "<urn:uuid:gz1>",
  ])
  let xhtml_docs = ext_run_docs(warc, out, ["--mime", "application/xhtml+xml"])
  assert_eq(ext_record_ids(xhtml_docs), ["<urn:uuid:xhtml1>"])
  let text_star_docs = ext_run_docs(warc, out, ["--mime", "text/*"])
  assert_eq(text_star_docs.length(), 6)
  let any_mime_docs = ext_run_docs(warc, out, ["--mime", "*/*"])
  assert_eq(ext_record_ids(any_mime_docs), [
    "<urn:uuid:d1>", "<urn:uuid:d2>", "<urn:uuid:d3>", "<urn:uuid:d4>", "<urn:uuid:zh1>",
    "<urn:uuid:gz1>", "<urn:uuid:xhtml1>",
  ])
  let status_docs = ext_run_docs(warc, out, [
    "--status-min", "400", "--status-max", "499",
  ])
  assert_eq(ext_record_ids(status_docs), ["<urn:uuid:nf1>"])
  let min_docs = ext_run_docs(warc, out, ["--min-chars", "500"])
  assert_eq(min_docs.length(), 0)
  let max_docs = ext_run_docs(warc, out, ["--max-docs", "2"])
  assert_eq(ext_record_ids(max_docs), ["<urn:uuid:d1>", "<urn:uuid:d2>"])
  let max_docs_alias = ext_run_docs(warc, out, ["--max-documents", "2"])
  assert_eq(ext_record_ids(max_docs_alias), ["<urn:uuid:d1>", "<urn:uuid:d2>"])
  let body_docs = ext_run_docs(warc, out, ["--max-body-bytes", "100"])
  assert_eq(body_docs.length(), 0)
  let body_max_docs = ext_run_docs(warc, out, ["--max-body-bytes", "16777216"])
  assert_eq(body_max_docs.length(), 6)
  let long_warc = ext_write_warc(dir, "long.warc", ext_long_records())
  let long_out = dir + "/long.jsonl"
  let long_default = ext_opts([long_warc, "-o", long_out])
  assert_eq(ext_run(long_warc, long_default), 0)
  let long_docs = ext_parse_jsonl(ext_read_text(long_out))
  assert_eq(ext_record_ids(long_docs), ["<urn:uuid:long1>"])
  let long_max = ext_opts([long_warc, "-o", long_out, "--max-chars", "1000"])
  assert_eq(ext_run(long_warc, long_max), 0)
  assert_eq(ext_parse_jsonl(ext_read_text(long_out)).length(), 0)
  let long_min = ext_opts([long_warc, "-o", long_out, "--min-chars", "1000"])
  assert_eq(ext_run(long_warc, long_min), 0)
  assert_eq(ext_record_ids(ext_parse_jsonl(ext_read_text(long_out))), [
    "<urn:uuid:long1>",
  ])
}

///|
async test "extract end-to-end: dedup modes and max-docs interaction" {
  let dir = ext_tmpdir()
  defer @async.protect_from_cancel(() => ext_cleanup(dir))
  let warc = ext_write_warc(dir, "fixture.warc", ext_fixture_records())
  let out = dir + "/out.jsonl"
  let none = ext_run_docs(warc, out, ["--dedup", "none"])
  assert_eq(ext_record_ids(none), [
    "<urn:uuid:d1>", "<urn:uuid:d2>", "<urn:uuid:d3>", "<urn:uuid:d4>", "<urn:uuid:zh1>",
    "<urn:uuid:gz1>",
  ])
  let exact = ext_run_docs(warc, out, ["--dedup", "exact"])
  assert_eq(ext_record_ids(exact), [
    "<urn:uuid:d1>", "<urn:uuid:d3>", "<urn:uuid:d4>", "<urn:uuid:zh1>", "<urn:uuid:gz1>",
  ])
  let simhash = ext_run_docs(warc, out, ["--dedup", "simhash"])
  assert_eq(ext_record_ids(simhash), [
    "<urn:uuid:d1>", "<urn:uuid:d3>", "<urn:uuid:d4>", "<urn:uuid:zh1>", "<urn:uuid:gz1>",
  ])
  let minhash = ext_run_docs(warc, out, ["--dedup", "minhash"])
  assert_eq(ext_record_ids(minhash), [
    "<urn:uuid:d1>", "<urn:uuid:d4>", "<urn:uuid:zh1>", "<urn:uuid:gz1>",
  ])
  let hybrid = ext_run_docs(warc, out, ["--dedup", "hybrid"])
  assert_eq(ext_record_ids(hybrid), [
    "<urn:uuid:d1>", "<urn:uuid:d4>", "<urn:uuid:zh1>", "<urn:uuid:gz1>",
  ])
  let capped_none = ext_run_docs(warc, out, [
    "--dedup", "none", "--max-docs", "2",
  ])
  assert_eq(ext_record_ids(capped_none), ["<urn:uuid:d1>", "<urn:uuid:d2>"])
  let capped_exact = ext_run_docs(warc, out, [
    "--dedup", "exact", "--max-docs", "2",
  ])
  assert_eq(ext_record_ids(capped_exact), ["<urn:uuid:d1>"])
  let capped_hybrid = ext_run_docs(warc, out, [
    "--dedup", "hybrid", "--max-docs", "4",
  ])
  assert_eq(ext_record_ids(capped_hybrid), ["<urn:uuid:d1>", "<urn:uuid:d4>"])
}

///|
async test "extract end-to-end: dedup mode counts" {
  let dir = ext_tmpdir()
  defer @async.protect_from_cancel(() => ext_cleanup(dir))
  let warc = ext_write_warc(dir, "fixture.warc", ext_fixture_records())
  let out = dir + "/out.jsonl"
  let none = ext_run_docs(warc, out, ["--dedup", "none"])
  assert_eq(none.length(), 6)
  let docs = load_corpus_docs(out) catch {
    e => abort("load_corpus_docs failed: " + error_message(e))
  }
  assert_eq(docs.length(), 6)
  let params_for = fn(mode : String) -> DedupParams {
    {
      dedup_method: mode,
      simhash_max_hamming: 3,
      minhash_threshold: 0.8,
      keep: "first",
      preview_clusters: 0,
      max_documents: 1000,
    }
  }
  let exact = dedup_corpus_docs(docs, params_for("exact"))
  assert_eq(exact.documents_kept, 5)
  assert_eq(exact.documents_dropped, 1)
  assert_eq(exact.dropped_exact, 1)
  assert_eq(exact.dropped_simhash, 0)
  assert_eq(exact.dropped_minhash, 0)
  let simhash = dedup_corpus_docs(docs, params_for("simhash"))
  assert_eq(simhash.documents_kept, 5)
  assert_eq(simhash.documents_dropped, 1)
  assert_eq(simhash.dropped_exact, 0)
  assert_eq(simhash.dropped_simhash, 1)
  assert_eq(simhash.dropped_minhash, 0)
  let minhash = dedup_corpus_docs(docs, params_for("minhash"))
  assert_eq(minhash.documents_kept, 4)
  assert_eq(minhash.documents_dropped, 2)
  assert_eq(minhash.dropped_exact, 0)
  assert_eq(minhash.dropped_simhash, 0)
  assert_eq(minhash.dropped_minhash, 2)
  let hybrid = dedup_corpus_docs(docs, params_for("hybrid"))
  assert_eq(hybrid.documents_kept, 4)
  assert_eq(hybrid.documents_dropped, 2)
  assert_eq(hybrid.dropped_exact, 1)
  assert_eq(hybrid.dropped_simhash, 0)
  assert_eq(hybrid.dropped_minhash, 1)
}

///|
async test "extract end-to-end: warc.gz, wacz, fractional dates, empty archive" {
  let dir = ext_tmpdir()
  defer @async.protect_from_cancel(() => ext_cleanup(dir))
  let records = ext_fixture_records()
  let warc = ext_write_warc(dir, "fixture.warc", records)
  let gz = ext_write_warc_gz(dir, "fixture.warc.gz", records)
  let wacz = ext_write_wacz(dir, "fixture.wacz", records)
  let out = dir + "/out.jsonl"
  for path in [warc, gz, wacz] {
    let opts = ext_opts([path, "-o", out])
    assert_eq(ext_run(path, opts), 0)
    let docs = ext_parse_jsonl(ext_read_text(out))
    assert_eq(docs.length(), 6)
    assert_eq(ext_record_ids(docs), [
      "<urn:uuid:d1>", "<urn:uuid:d2>", "<urn:uuid:d3>", "<urn:uuid:d4>", "<urn:uuid:zh1>",
      "<urn:uuid:gz1>",
    ])
  }
  let frac_records = [
    ext_response(
      "frac1",
      "https://example.org/frac",
      "2026-01-01T00:00:00.500Z",
      ext_html(ext_base_text()),
    ),
  ]
  let frac = ext_write_warc(dir, "frac.warc", frac_records)
  let frac_out = dir + "/frac.jsonl"
  let from_001 = ext_opts([frac, "-o", frac_out, "--from", "20260101000000001"])
  assert_eq(ext_run(frac, from_001), 0)
  assert_eq(ext_record_ids(ext_parse_jsonl(ext_read_text(frac_out))), [
    "<urn:uuid:frac1>",
  ])
  let from_600 = ext_opts([frac, "-o", frac_out, "--from", "20260101000000600"])
  assert_eq(ext_run(frac, from_600), 0)
  assert_eq(ext_parse_jsonl(ext_read_text(frac_out)).length(), 0)
  let to_499 = ext_opts([frac, "-o", frac_out, "--to", "20260101000000499"])
  assert_eq(ext_run(frac, to_499), 0)
  assert_eq(ext_parse_jsonl(ext_read_text(frac_out)).length(), 0)
  let to_500 = ext_opts([frac, "-o", frac_out, "--to", "20260101000000500"])
  assert_eq(ext_run(frac, to_500), 0)
  assert_eq(ext_record_ids(ext_parse_jsonl(ext_read_text(frac_out))), [
    "<urn:uuid:frac1>",
  ])
  let titled_records = [
    ext_response(
      "titled",
      "https://example.org/titled",
      "2026-01-01T00:00:00Z",
      ext_html_title("Titled Doc", ext_base_text()),
    ),
  ]
  let titled = ext_write_warc(dir, "titled.warc", titled_records)
  let titled_out = dir + "/titled.jsonl"
  let titled_opts = ext_opts([titled, "-o", titled_out])
  assert_eq(ext_run(titled, titled_opts), 0)
  let titled_docs = ext_parse_jsonl(ext_read_text(titled_out))
  assert_eq(titled_docs.length(), 1)
  let titled_obj = ext_obj(titled_docs[0])
  assert_eq(ext_str(titled_obj, "title"), "Titled Doc")
  assert_true(ext_str(titled_obj, "text").contains("Titled Doc"))
  let empty = dir + "/empty.warc"
  ext_write_bytes(empty, b"")
  let empty_out = dir + "/empty.jsonl"
  let empty_opts = ext_opts([empty, "-o", empty_out])
  assert_eq(ext_run(empty, empty_opts), 0)
  assert_eq(ext_read_text(empty_out), "")
}

///|
async test "extract end-to-end: error paths and option scoping" {
  let dir = ext_tmpdir()
  defer @async.protect_from_cancel(() => ext_cleanup(dir))
  let warc = ext_write_warc(dir, "fixture.warc", ext_fixture_records())
  let out = dir + "/out.jsonl"
  let missing_out = try {
    ignore(cmd_extract(warc, ext_opts([warc])))
    "ok"
  } catch {
    Usage(m) => m
    _ => "other"
  }
  assert_eq(missing_out, "extract requires -o <out.jsonl>")
  let missing_file = try {
    ignore(
      cmd_extract(
        dir + "/missing.warc",
        ext_opts([dir + "/missing.warc", "-o", out]),
      ),
    )
    "ok"
  } catch {
    Io(_) => "io"
    _ => "other"
  }
  assert_eq(missing_file, "io")
  let bad_out = try {
    ignore(
      cmd_extract(warc, ext_opts([warc, "-o", dir + "/no-such-dir/out.jsonl"])),
    )
    "ok"
  } catch {
    Io(_) => "io"
    _ => "other"
  }
  assert_eq(bad_out, "io")
  let unknown = dir + "/unknown.bin"
  ext_write_bytes(unknown, b"not a warc archive\n")
  let unknown_code = cmd_extract(
    unknown,
    ext_opts([unknown, "-o", out, "--json"]),
  ) catch {
    e => abort("unexpected raise: " + error_message(e))
  }
  assert_eq(unknown_code, 1)
  let corrupt = dir + "/corrupt.warc"
  ext_write_bytes(corrupt, b"WARC/1.1\r\nContent-Length: abc\r\n\r\n")
  let corrupt_code = cmd_extract(
    corrupt,
    ext_opts([corrupt, "-o", out, "--json"]),
  ) catch {
    e => abort("unexpected raise: " + error_message(e))
  }
  assert_eq(corrupt_code, 1)
  let unsupported = try {
    ignore(dispatch("extract", [warc, "-o", out, "--method", "exact"]))
    "ok"
  } catch {
    Usage(m) => m
    _ => "other"
  }
  assert_eq(unsupported, "unsupported option for extract")
  let extra_pos = try {
    ignore(dispatch("extract", [warc, "-o", out, "extra"]))
    "ok"
  } catch {
    Usage(m) => m
    _ => "other"
  }
  assert_eq(extra_pos, "extract requires exactly one <file>")
  let dedup_mime = try {
    ignore(
      dispatch("dedup", [
        warc,
        "--method",
        "exact",
        "--mime",
        "text/html",
        "-o",
        out,
        "--report",
        dir + "/report.json",
      ]),
    )
    "ok"
  } catch {
    Usage(m) => m
    _ => "other"
  }
  assert_eq(dedup_mime, "unsupported option for dedup")
  let quality_status = try {
    ignore(dispatch("quality", [warc, "--status-min", "200"]))
    "ok"
  } catch {
    Usage(m) => m
    _ => "other"
  }
  assert_eq(quality_status, "unsupported option for quality")
  let ok = dispatch("extract", [
    warc, "-o", out, "--mime", "text/html", "--status-min", "200", "--status-max",
    "299", "--json",
  ]) catch {
    e => abort("dispatch extract failed: " + error_message(e))
  }
  assert_eq(ok, 0)
  let help_code = dispatch("extract", ["--help"]) catch {
    e => abort("dispatch help failed: " + error_message(e))
  }
  assert_eq(help_code, 0)
}
