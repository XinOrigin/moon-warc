#!/usr/bin/env python3
"""Build docs/moon_warc_web.js directly from XinOrigin/moon_warc via MoonBit JS foreign_library."""

from __future__ import annotations

import atexit
import json
import os
from pathlib import Path
import pwd
import re
import shutil
import subprocess
import sys

REPO_ROOT = Path(__file__).resolve().parent.parent
TMP_PKG = "_web_build_tmp"


def resolve_moon_bin() -> tuple[str | None, str | None]:
    which_moon = shutil.which("moon")
    if which_moon:
        moon_bin = str(Path(which_moon).resolve().parent)
        return moon_bin, str(Path(moon_bin).parent)
    candidates: list[Path] = []
    if os.environ.get("MOON_HOME"):
        candidates.append(Path(os.environ["MOON_HOME"]))
    candidates.append(Path.home() / ".moon")
    try:
        candidates.append(Path(pwd.getpwuid(os.getuid()).pw_dir) / ".moon")
    except KeyError:
        pass
    candidates.append(Path("/Users/xinorigin/.moon"))
    for home_dir in candidates:
        exe = home_dir / "bin" / "moon"
        if exe.is_file() and os.access(exe, os.X_OK):
            return str(exe.parent), str(home_dir)
    return None, None


def moon_env() -> dict[str, str]:
    env = os.environ.copy()
    moon_bin, moon_home = resolve_moon_bin()
    if not moon_bin:
        raise FileNotFoundError(
            "Unable to locate 'moon' binary via PATH, MOON_HOME, HOME, or passwd home."
        )
    parts = env.get("PATH", "").split(os.pathsep) if env.get("PATH") else []
    if moon_bin not in parts:
        env["PATH"] = moon_bin + os.pathsep + env.get("PATH", "")
    if moon_home and "MOON_HOME" not in env:
        env["MOON_HOME"] = moon_home
    return env


MOON_PKG = """import {
  "XinOrigin/moon_warc" @warc,
  "XinOrigin/moon_warc/codec",
  "XinOrigin/moon_warc/cdxj",
  "XinOrigin/moon_warc/corpus",
  "XinOrigin/moon_warc/digest",
  "XinOrigin/moon_warc/header",
  "XinOrigin/moon_warc/http_payload",
  "XinOrigin/moon_warc/pipeline",
  "XinOrigin/moon_warc/surt",
  "XinOrigin/moon_warc/zip",
  "moonbitlang/core/buffer",
  "moonbitlang/core/encoding/utf8",
}

pkgtype(kind: "foreign_library")
"""

WEB_MBT = r'''///|
fn truncate_str(s : String, max_chars : Int32) -> String {
  let sb = StringBuilder()
  let mut count = 0
  for ch in s {
    if count >= max_chars {
      sb.write_string("\n... (truncated)")
      break
    }
    sb.write_char(ch)
    count = count + 1
  }
  sb.to_string()
}

///|
fn extract_preview(rec : @codec.WarcRecord) -> String {
  match rec.header.warc_type() {
    Some(@header.Response) =>
      match @http_payload.parse_http_response(rec.payload) {
        Ok(resp) =>
          match @http_payload.extract_entity_body(resp) {
            Ok(ent) => {
              let decoded = @utf8.decode(ent) catch { _ => return "<binary HTTP body: " + ent.length().to_string() + " bytes>" }
              truncate_str(decoded, 1200)
            }
            Err(_) => truncate_str(@utf8.decode_lossy(rec.payload), 1200)
          }
        Err(_) => truncate_str(@utf8.decode_lossy(rec.payload), 1200)
      }
    _ => {
      let decoded = @utf8.decode(rec.payload) catch { _ => return "<binary payload: " + rec.payload.length().to_string() + " bytes>" }
      truncate_str(decoded, 1200)
    }
  }
}

///|
fn error_json(msg : String) -> String {
  let obj : Map[String, Json] = Map([])
  obj["ok"] = Json::boolean(false)
  obj["error"] = Json::string(msg)
  Json::object(obj).stringify(escape_slash=false)
}

///|
let last_pkg_error : Ref[String] = { val: "" }

///|
#export_name("lastPackageError")
pub fn last_package_error() -> String {
  last_pkg_error.val
}

///|
fn set_pkg_err(msg : String) -> Bytes {
  last_pkg_error.val = msg
  b""
}

///|
fn is_warc_archive_path(path : String) -> Bool {
  let low = path.trim().to_owned().to_lower()
  low.has_suffix(".warc.gz") || low.has_suffix(".warc")
}

///|
fn extract_safe_basename(raw : String) -> String {
  let mut last_seg = ""
  for part_slash in raw.split("/") {
    for part in part_slash.split("\\") {
      let seg = part.trim().to_owned()
      if !seg.is_empty() {
        last_seg = seg
      }
    }
  }
  if last_seg.is_empty() || last_seg == "." || last_seg == ".." {
    return ""
  }
  for ch in last_seg {
    let code = ch.to_int()
    if code < 32 || code == 127 || ch == ':' {
      return ""
    }
  }
  last_seg
}

///|
fn sanitize_web_warc_filename(raw : String, want_gz : Bool) -> String {
  let base = extract_safe_basename(raw)
  if base.is_empty() {
    return if want_gz { "archive.warc.gz" } else { "archive.warc" }
  }
  if !want_gz {
    return base
  }
  let low = base.to_lower()
  if low.has_suffix(".warc.gz") {
    if base.length() > 8 { base } else { "archive.warc.gz" }
  } else if low.has_suffix(".warc") {
    if base.length() > 5 { base + ".gz" } else { "archive.warc.gz" }
  } else if low.has_suffix(".wacz") {
    let stem = if base.length() > 5 {
      base[0:base.length() - 5].trim().to_owned()
    } else {
      ""
    }
    if stem.is_empty() || stem == "." || stem == ".." {
      "archive.warc.gz"
    } else {
      stem + ".warc.gz"
    }
  } else if low.has_suffix(".gz") {
    if base.length() > 3 { base } else { "archive.warc.gz" }
  } else {
    base + ".warc.gz"
  }
}

///|
#export_name("sampleWarcGzBytes")
pub fn sample_warc_gz_bytes() -> Bytes {
  let raw = @warc.sample_archive_bytes()
  match @warc.parse_archive(raw) {
    Ok(recs) => @warc.encode_archive_gz(recs)
    Err(_) => b""
  }
}

///|
#export_name("sampleWaczBytes")
pub fn sample_wacz_bytes() -> Bytes {
  let gz = sample_warc_gz_bytes()
  match @warc.parse_archive_gz(gz) {
    Ok(recs) =>
      match
        @warc.package_wacz(
          recs,
          gz,
          warc_filename="sample-crawl-2026.warc.gz",
          title="moon-warc v0.7.0 Sample WACZ",
          main_page_url="https://example.org/index.html",
          main_page_date="2026-11-25T12:00:01Z",
        ) {
        Ok(pkg) => pkg.bytes
        Err(_) => b""
      }
    Err(_) => b""
  }
}

///|
fn http_html_response(html : String) -> Bytes {
  let body = @utf8.encode(html)
  let head = @utf8.encode(
    "HTTP/1.1 200 OK\r\nContent-Type: text/html; charset=utf-8\r\nContent-Length: " +
      body.length().to_string() +
      "\r\nX-Archive-Engine: moon-warc/0.7.0\r\n\r\n",
  )
  let buf = @buffer.Buffer(capacity=head.length() + body.length())
  buf.write_bytesview(head[:])
  buf.write_bytesview(body[:])
  buf.to_bytes()
}

///|
#export_name("sampleCorpusWarcGzBytes")
pub fn sample_corpus_warc_gz_bytes() -> Bytes {
  let raw = @corpus.sample_corpus_warc_bytes()
  match @warc.parse_archive(raw) {
    Ok(recs) => @warc.encode_archive_gz(recs, auto_digest=false)
    Err(_) => b""
  }
}

///|
#export_name("sampleTimeMachineWaczBytes")
pub fn sample_time_machine_wacz_bytes() -> Bytes {
  let r_info = @codec.build_warcinfo(
    record_id="<urn:uuid:70000000-0000-4000-8000-000000000001>",
    date="2026-12-04T08:00:00Z",
    filename="timemachine-2026.warc.gz",
    b"software: moon-warc/0.7.0\r\nformat: WARC File Format 1.1\r\ndescription: HTTP 206 Range Time Machine Sample WACZ\r\n",
  )
  let en_old_html = "<!DOCTYPE html><html lang=\"en\"><head><meta charset=\"utf-8\"><title>MoonBit WARC Time Machine (Oct 2026)</title><style>body{font-family:system-ui,sans-serif;max-width:720px;margin:24px auto;padding:0 16px;color:#0f172a;line-height:1.6}header{border-bottom:2px solid #cbd5e1;padding-bottom:10px;margin-bottom:16px}.tag{display:inline-block;background:#e2e8f0;color:#334155;padding:2px 8px;border-radius:999px;font-size:12px}</style></head><body><header><span class=\"tag\">Snapshot: 2026-10-01T08:00:00Z</span><h1>MoonBit WARC Time Machine</h1></header><main><p>Welcome to the October 2026 historical snapshot of the MoonBit Web Archive specification portal. At this milestone, moon-warc introduced constant-memory resumable RFC 1952 Gzip streaming, ISO 28500 conformance diagnostics, SURT canonicalization, and binary PKWARE STORE WACZ packaging.</p><p>Use the timestamp selector to compare this earlier October edition against the December 2026 v0.7.0 release snapshot without ever downloading the large binary dataset stored inside the same archive.</p></main></body></html>"
  let r_en_old = @codec.build_response(
    record_id="<urn:uuid:70000000-0000-4000-8000-000000000002>",
    date="2026-10-01T08:00:00Z",
    target_uri="https://moonbit-archive.org/index.html",
    http_html_response(en_old_html),
  )
  let en_new_html = "<!DOCTYPE html><html lang=\"en\"><head><meta charset=\"utf-8\"><title>MoonBit WARC Time Machine</title><style>body{font-family:system-ui,sans-serif;max-width:720px;margin:24px auto;padding:0 16px;color:#0f172a;line-height:1.6}header{border-bottom:2px solid #3b82f6;padding-bottom:10px;margin-bottom:16px}.tag{display:inline-block;background:#dbeafe;color:#1d4ed8;padding:2px 8px;border-radius:999px;font-size:12px;font-weight:600}</style></head><body><header><span class=\"tag\">Snapshot: 2026-12-04T08:00:00Z · v0.7.0</span><h1>MoonBit WARC Time Machine</h1></header><main><p>This December 2026 snapshot is replayed directly over HTTP 206 Partial Content byte ranges by moon-warc v0.7.0. The Sans-IO state machine reads only the ZIP End of Central Directory, signed WACZ 1.1.1 manifests, CDXJ index, Local File Header offset, and this single compressed WARC member.</p><p>Because the 48 KiB binary dataset member in this archive is never transferred over the wire, browser and edge clients save more than 80 percent bandwidth while keeping cryptographic SHA-256 verification intact.</p></main></body></html>"
  let r_en_new = @codec.build_response(
    record_id="<urn:uuid:70000000-0000-4000-8000-000000000003>",
    date="2026-12-04T08:00:00Z",
    target_uri="https://moonbit-archive.org/index.html",
    http_html_response(en_new_html),
  )
  let zh_html = "<!DOCTYPE html><html lang=\"zh-CN\"><head><meta charset=\"utf-8\"><title>MoonBit 网页归档与 206 时光机指南</title><style>body{font-family:-apple-system,PingFang SC,Noto Sans SC,sans-serif;max-width:720px;margin:24px auto;padding:0 16px;color:#0f172a;line-height:1.7}header{border-bottom:2px solid #10b981;padding-bottom:10px;margin-bottom:16px}.tag{display:inline-block;background:#d1fae5;color:#047857;padding:2px 8px;border-radius:999px;font-size:12px;font-weight:600}</style></head><body><header><span class=\"tag\">中文快照 · 2026-12-04T08:05:00Z</span><h1>MoonBit 网页归档与 206 时光机指南</h1></header><main><p>moon-warc v0.7.0 将 Sans-IO HTTP 206 分片拉取状态机编译至浏览器端，无需下载整包 .wacz 文件即可完成 ZIP 中央目录解析、datapackage 摘要验真与 CDXJ 索引构建。</p><p>点击任意历史时间戳时，客户端仅请求对应多成员 Gzip 压缩块的精确字节区间，完整跳过同包内的 48 KiB 不可压缩二进制数据资产，实测可节省超过 80% 的网络传输流量。</p></main></body></html>"
  let r_zh = @codec.build_response(
    record_id="<urn:uuid:70000000-0000-4000-8000-000000000004>",
    date="2026-12-04T08:05:00Z",
    target_uri="https://moonbit-archive.org/zh/guide.html",
    http_html_response(zh_html),
  )
  let mut lcg : UInt32 = 0x5d17a9c3U
  let asset_buf = @buffer.Buffer(capacity=49152)
  for _ in 0..<49152 {
    lcg = lcg * 1664525U + 1013904223U
    asset_buf.write_byte(((lcg >> 16) & 0xffU).to_byte())
  }
  let r_asset = @codec.build_resource(
    record_id="<urn:uuid:70000000-0000-4000-8000-000000000005>",
    date="2026-12-04T08:06:00Z",
    target_uri="https://moonbit-archive.org/assets/dataset.bin",
    content_type="application/octet-stream",
    asset_buf.to_bytes(),
  )
  let recs = [r_info, r_en_old, r_en_new, r_zh, r_asset]
  let gz = @warc.encode_archive_gz(recs)
  match @warc.parse_archive_gz(gz) {
    Ok(gz_recs) =>
      match
        @warc.package_wacz(
          gz_recs,
          gz,
          warc_filename="timemachine-2026.warc.gz",
          title="moon-warc v0.7.0 HTTP 206 Time Machine",
          main_page_url="https://moonbit-archive.org/index.html",
          main_page_date="2026-12-04T08:00:00Z",
        ) {
        Ok(pkg) => pkg.bytes
        Err(_) => b""
      }
    Err(_) => b""
  }
}

///|
fn load_records_from_any(raw : Bytes) -> Result[Array[@codec.WarcRecord], String] {
  let is_wacz = raw.length() >= 4 &&
    raw[0] == b'\x50' &&
    raw[1] == b'\x4b' &&
    raw[2] == b'\x03' &&
    raw[3] == b'\x04'
  if is_wacz {
    let insp = match @warc.verify_wacz(raw) {
      Ok(v) => v
      Err(e) =>
        return Err("WACZ verify failed: " + Debug::to_repr(e).to_string())
    }
    let archive = match @zip.ZipArchive::parse(raw) {
      Ok(z) => z
      Err(e) =>
        return Err("WACZ ZIP parse failed: " + Debug::to_repr(e).to_string())
    }
    let records : Array[@codec.WarcRecord] = []
    let mut warc_count = 0
    for apath in insp.archive_paths {
      if !is_warc_archive_path(apath) {
        continue
      }
      let inner_bytes = match archive.extract(apath) {
        Ok(b) => b
        Err(e) =>
          return Err(
            "WACZ extract failed (" +
              apath +
              "): " +
              Debug::to_repr(e).to_string(),
          )
      }
      let part_is_gz = inner_bytes.length() >= 2 &&
        inner_bytes[0] == b'\x1f' &&
        inner_bytes[1] == b'\x8b'
      let part_recs = if part_is_gz {
        match @warc.parse_archive_gz(inner_bytes) {
          Ok(r) => r
          Err(e) =>
            return Err(
              "WACZ inner WARC.GZ failed (" +
                apath +
                "): " +
                Debug::to_repr(e).to_string(),
            )
        }
      } else {
        match @warc.parse_archive(inner_bytes) {
          Ok(r) => r
          Err(e) =>
            return Err(
              "WACZ inner WARC failed (" +
                apath +
                "): " +
                Debug::to_repr(e).to_string(),
            )
        }
      }
      for rec in part_recs {
        records.push(rec)
      }
      warc_count = warc_count + 1
    }
    if warc_count == 0 {
      return Err("WACZ contains no WARC archives")
    }
    return Ok(records)
  }
  let is_gz = raw.length() >= 2 && raw[0] == b'\x1f' && raw[1] == b'\x8b'
  if is_gz {
    match @warc.parse_archive_gz(raw) {
      Ok(r) => Ok(r)
      Err(e) => Err("WARC.GZ parse failed: " + Debug::to_repr(e).to_string())
    }
  } else {
    match @warc.parse_archive(raw) {
      Ok(r) => Ok(r)
      Err(e) => Err("WARC parse failed: " + Debug::to_repr(e).to_string())
    }
  }
}

///|
fn cdxj_entry_json(e : @cdxj.CdxjEntry) -> Json {
  let co : Map[String, Json] = Map([])
  co["surt"] = Json::string(e.surt)
  co["timestamp"] = Json::string(e.timestamp)
  co["url"] = Json::string(e.url)
  co["warc_type"] = Json::string(e.warc_type)
  co["filename"] = Json::string(e.filename)
  co["offset"] = Json::string(e.offset.to_string())
  co["length"] = Json::string(e.length.to_string())
  co["line"] = Json::string(@cdxj.format_line(e))
  match e.mime { Some(m) => co["mime"] = Json::string(m); None => () }
  match e.status { Some(st) => co["status"] = Json::number(st.to_double()); None => () }
  match e.digest { Some(dg) => co["digest"] = Json::string(dg); None => () }
  Json::object(co)
}

///|
#export_name("buildCorpusBytes")
pub fn build_corpus_bytes(
  raw : Bytes,
  min_chars : Int32,
  simhash_hamming : Int32,
  minhash_jaccard : Double,
  lang_filter : String,
  dedup_mode_name : String,
) -> String {
  let records = match load_records_from_any(raw) {
    Ok(r) => r
    Err(msg) => return error_json(msg)
  }
  let clean_min_chars = if min_chars < 0 { 0 } else { min_chars }
  let clean_hamming = if simhash_hamming < 0 { 0 } else { simhash_hamming }
  let clean_jaccard = if minhash_jaccard.is_nan() || minhash_jaccard < 0.0 {
    0.8
  } else if minhash_jaccard > 1.0 {
    1.0
  } else {
    minhash_jaccard
  }
  let mode_norm = dedup_mode_name.trim().to_owned().to_lower()
  let dedup_mode : @corpus.DedupMode = if mode_norm == "exact" {
    @corpus.ExactOnly
  } else if mode_norm == "simhash" {
    @corpus.SimHash(clean_hamming)
  } else if mode_norm == "minhash" {
    @corpus.MinHash(clean_jaccard)
  } else {
    @corpus.Hybrid(clean_hamming, clean_jaccard)
  }
  let lang_norm = lang_filter.trim().to_owned().to_lower()
  let allowed_languages : Array[String]? = if lang_norm.is_empty() ||
    lang_norm == "all" {
    None
  } else {
    let langs : Array[String] = []
    for part in lang_norm.split(",") {
      let tok = part.trim().to_owned()
      if !tok.is_empty() {
        langs.push(tok)
      }
    }
    if langs.is_empty() { None } else { Some(langs) }
  }
  let base = @corpus.CorpusConfig::default()
  let config : @corpus.CorpusConfig = {
    ..base,
    min_chars: clean_min_chars,
    allowed_languages,
    dedup_mode,
  }
  let result = @corpus.build_corpus(records, config~)
  let st = result.stats
  let stats_obj : Map[String, Json] = Map([])
  stats_obj["total_records"] = Json::number(st.total_records.to_double())
  stats_obj["html_candidates"] = Json::number(st.html_candidates.to_double())
  stats_obj["kept_documents"] = Json::number(st.kept_documents.to_double())
  stats_obj["dropped_non_html"] = Json::number(st.dropped_non_html.to_double())
  stats_obj["dropped_http_status"] = Json::number(st.dropped_http_status.to_double())
  stats_obj["dropped_too_short"] = Json::number(st.dropped_too_short.to_double())
  stats_obj["dropped_low_quality"] = Json::number(st.dropped_low_quality.to_double())
  stats_obj["dropped_language"] = Json::number(st.dropped_language.to_double())
  stats_obj["dropped_exact_dup"] = Json::number(st.dropped_exact_dup.to_double())
  stats_obj["dropped_near_dup"] = Json::number(st.dropped_near_dup.to_double())
  stats_obj["total_input_bytes"] = Json::number(st.total_input_bytes.to_double())
  stats_obj["total_output_chars"] = Json::number(st.total_output_chars.to_double())

  let docs_arr : Array[Json] = []
  for doc in result.documents {
    let do_obj : Map[String, Json] = Map([])
    do_obj["record_id"] = Json::string(doc.record_id)
    do_obj["url"] = Json::string(doc.url)
    do_obj["surt"] = Json::string(doc.surt)
    do_obj["date"] = Json::string(doc.date)
    do_obj["title"] = match doc.title {
      Some(t) => Json::string(t)
      None => Json::null()
    }
    do_obj["language"] = Json::string(doc.language)
    do_obj["char_count"] = Json::number(doc.char_count.to_double())
    do_obj["word_count"] = Json::number(doc.word_count.to_double())
    do_obj["alpha_ratio"] = Json::number(doc.alpha_ratio)
    do_obj["duplicate_line_ratio"] = Json::number(doc.duplicate_line_ratio)
    do_obj["unique_token_ratio"] = Json::number(doc.unique_token_ratio)
    do_obj["quality_score"] = Json::number(doc.quality_score)
    do_obj["content_sha256"] = Json::string(doc.content_sha256)
    do_obj["simhash"] = Json::string(doc.simhash)
    do_obj["warc_offset"] = Json::number(doc.warc_offset.to_double())
    do_obj["warc_length"] = Json::number(doc.warc_length.to_double())
    do_obj["text"] = Json::string(doc.text)
    docs_arr.push(Json::object(do_obj))
  }

  let out : Map[String, Json] = Map([])
  out["ok"] = Json::boolean(true)
  out["stats"] = Json::object(stats_obj)
  out["documents"] = Json::array(docs_arr)
  out["jsonl"] = Json::string(@corpus.export_corpus_jsonl(result))
  Json::object(out).stringify(escape_slash=false)
}

///|
let remote_sessions : Map[Int32, @pipeline.WaczRemoteSession] = Map([])

///|
let next_remote_id : Ref[Int32] = { val: 1 }

///|
fn parse_decimal_i64_web(s : String) -> Int64? {
  let trimmed = s.trim().to_owned()
  if trimmed.is_empty() {
    return None
  }
  let mut acc = 0L
  for ch in trimmed {
    let c = ch.to_int()
    if c < 48 || c > 57 {
      return None
    }
    let d = (c - 48).to_int64()
    if acc > (9223372036854775807L - d) / 10L {
      return None
    }
    acc = acc * 10L + d
  }
  Some(acc)
}

///|
fn remote_stats_json(stats : @pipeline.RemoteFetchStats) -> Json {
  let o : Map[String, Json] = Map([])
  o["total_archive_bytes"] = Json::number(stats.total_archive_bytes.to_double())
  o["total_archive_bytes_str"] = Json::string(
    stats.total_archive_bytes.to_string(),
  )
  o["fetched_bytes"] = Json::number(stats.fetched_bytes.to_double())
  o["fetched_bytes_str"] = Json::string(stats.fetched_bytes.to_string())
  o["request_count"] = Json::number(stats.request_count.to_double())
  o["round_trips"] = Json::number(stats.round_trips.to_double())
  o["bandwidth_saved_pct"] = Json::number(stats.bandwidth_saved_pct)
  Json::object(o)
}

///|
fn remote_range_req_json(req : @pipeline.RemoteRangeRequest) -> Json {
  let o : Map[String, Json] = Map([])
  o["tag"] = Json::string(req.tag)
  o["start"] = Json::string(req.range.start.to_string())
  o["end_inclusive"] = Json::string(req.range.end_inclusive.to_string())
  o["length"] = Json::string(req.range.length().to_string())
  o["range_header"] = Json::string(req.range.to_http_range_header())
  o["purpose"] = Json::string(req.purpose)
  Json::object(o)
}

///|
fn step_to_json(
  session_id : Int32,
  step : @pipeline.RemoteStep,
  stats : @pipeline.RemoteFetchStats,
) -> String {
  match step {
    @pipeline.NeedRanges(reqs) => {
      let out : Map[String, Json] = Map([])
      out["ok"] = Json::boolean(true)
      out["session_id"] = Json::number(session_id.to_double())
      out["step"] = Json::string("NeedRanges")
      let reqs_arr : Array[Json] = []
      for r in reqs {
        reqs_arr.push(remote_range_req_json(r))
      }
      out["requests"] = Json::array(reqs_arr)
      out["stats"] = remote_stats_json(stats)
      Json::object(out).stringify(escape_slash=false)
    }
    @pipeline.IndexReady(idx) => {
      let out : Map[String, Json] = Map([])
      out["ok"] = Json::boolean(true)
      out["session_id"] = Json::number(session_id.to_double())
      out["step"] = Json::string("IndexReady")
      out["wacz_version"] = Json::string(idx.wacz_version)
      out["title"] = match idx.title {
        Some(t) => Json::string(t)
        None => Json::null()
      }
      out["entry_count"] = Json::number(idx.entry_count.to_double())
      let arch_arr : Array[Json] = []
      for p in idx.archive_paths {
        arch_arr.push(Json::string(p))
      }
      out["archive_paths"] = Json::array(arch_arr)
      let idx_arr : Array[Json] = []
      for p in idx.index_paths {
        idx_arr.push(Json::string(p))
      }
      out["index_paths"] = Json::array(idx_arr)
      let pages_arr : Array[Json] = []
      for pg in idx.pages {
        let po : Map[String, Json] = Map([])
        po["url"] = Json::string(pg.url)
        po["ts"] = Json::string(pg.ts)
        po["title"] = match pg.title {
          Some(t) => Json::string(t)
          None => Json::null()
        }
        pages_arr.push(Json::object(po))
      }
      out["pages"] = Json::array(pages_arr)
      let cdxj_arr : Array[Json] = []
      for e in idx.cdxj_entries {
        cdxj_arr.push(cdxj_entry_json(e))
      }
      out["cdxj_entries"] = Json::array(cdxj_arr)
      out["datapackage_json"] = Json::string(idx.datapackage_json)
      out["datapackage_digest_json"] = Json::string(idx.datapackage_digest_json)
      out["pages_jsonl"] = Json::string(idx.pages_jsonl)
      out["stats"] = remote_stats_json(idx.stats)
      Json::object(out).stringify(escape_slash=false)
    }
    @pipeline.Failed(err) => {
      let out : Map[String, Json] = Map([])
      out["ok"] = Json::boolean(false)
      out["session_id"] = Json::number(session_id.to_double())
      out["step"] = Json::string("Failed")
      out["error"] = Json::string(Debug::to_repr(err).to_string())
      out["stats"] = remote_stats_json(stats)
      Json::object(out).stringify(escape_slash=false)
    }
  }
}

///|
#export_name("remoteWaczCreate")
pub fn remote_wacz_create(total_size_str : String, tail_bytes : Int32) -> String {
  let total_size = match parse_decimal_i64_web(total_size_str) {
    Some(v) => v
    None => return error_json("Invalid total_size_str: " + total_size_str)
  }
  let effective_tail = if tail_bytes > 0 {
    tail_bytes.to_int64()
  } else if total_size <= 131072L {
    2048L
  } else if total_size <= 524288L {
    8192L
  } else {
    65558L
  }
  let session = match
    @pipeline.WaczRemoteSession::new(total_size, tail_bytes=effective_tail) {
    Ok(s) => s
    Err(e) =>
      return error_json(
        "remoteWaczCreate failed: " + Debug::to_repr(e).to_string(),
      )
  }
  let id = next_remote_id.val
  next_remote_id.val = id + 1
  remote_sessions[id] = session
  step_to_json(id, session.next_step(), session.stats())
}

///|
#export_name("remoteWaczSupplyRange")
pub fn remote_wacz_supply_range(
  session_id : Int32,
  tag : String,
  range_start_str : String,
  data : Bytes,
) -> String {
  let session = match remote_sessions.get(session_id) {
    Some(s) => s
    None =>
      return error_json(
        "Unknown remote WACZ session_id: " + session_id.to_string(),
      )
  }
  let range_start = match parse_decimal_i64_web(range_start_str) {
    Some(v) => v
    None => return error_json("Invalid range_start_str: " + range_start_str)
  }
  match session.supply_range(tag, range_start, data[:]) {
    Ok(_) => step_to_json(session_id, session.next_step(), session.stats())
    Err(e) =>
      error_json(
        "remoteWaczSupplyRange failed: " + Debug::to_repr(e).to_string(),
      )
  }
}

///|
#export_name("remoteWaczRequestReplay")
pub fn remote_wacz_request_replay(
  session_id : Int32,
  url : String,
  timestamp : String,
) -> String {
  let session = match remote_sessions.get(session_id) {
    Some(s) => s
    None =>
      return error_json(
        "Unknown remote WACZ session_id: " + session_id.to_string(),
      )
  }
  match session.request_replay(url, timestamp) {
    Ok(req) => {
      let out : Map[String, Json] = Map([])
      out["ok"] = Json::boolean(true)
      out["session_id"] = Json::number(session_id.to_double())
      out["request"] = remote_range_req_json(req)
      out["stats"] = remote_stats_json(session.stats())
      Json::object(out).stringify(escape_slash=false)
    }
    Err(e) =>
      error_json(
        "remoteWaczRequestReplay failed: " + Debug::to_repr(e).to_string(),
      )
  }
}

///|
#export_name("remoteWaczSupplyReplay")
pub fn remote_wacz_supply_replay(
  session_id : Int32,
  data : Bytes,
) -> String {
  let session = match remote_sessions.get(session_id) {
    Some(s) => s
    None =>
      return error_json(
        "Unknown remote WACZ session_id: " + session_id.to_string(),
      )
  }
  match session.supply_replay_range(data[:]) {
    Ok(replay) => {
      let out : Map[String, Json] = Map([])
      out["ok"] = Json::boolean(true)
      out["session_id"] = Json::number(session_id.to_double())
      out["cdxj_entry"] = cdxj_entry_json(replay.cdxj_entry)
      out["archive_path"] = Json::string(replay.archive_path)
      let ro : Map[String, Json] = Map([])
      ro["start"] = Json::string(replay.range.start.to_string())
      ro["end_inclusive"] = Json::string(replay.range.end_inclusive.to_string())
      ro["length"] = Json::string(replay.range.length().to_string())
      ro["range_header"] = Json::string(replay.range.to_http_range_header())
      out["range"] = Json::object(ro)
      out["record_id"] = Json::string(
        replay.record.header.record_id().unwrap_or("-"),
      )
      out["warc_type"] = Json::string(
        match replay.record.header.warc_type() {
          Some(t) => t.to_wire_string()
          None => "unknown"
        },
      )
      out["warc_headers_text"] = Json::string(
        @utf8.decode_lossy(replay.record.header.serialize()),
      )
      match replay.http_status {
        Some(st) => out["http_status"] = Json::number(st.to_double())
        None => out["http_status"] = Json::null()
      }
      match replay.mime {
        Some(m) => out["mime"] = Json::string(m)
        None => out["mime"] = Json::null()
      }
      out["http_headers_text"] = Json::string(replay.http_headers_text)
      out["body_byte_length"] = Json::number(
        replay.body_bytes.length().to_double(),
      )
      let is_binary_mime = match replay.mime {
        Some(m) => {
          let lm = m.trim().to_owned().to_lower()
          lm == "application/octet-stream" ||
          lm.has_prefix("image/") ||
          lm.has_prefix("audio/") ||
          lm.has_prefix("video/") ||
          lm == "application/zip" ||
          lm == "application/gzip"
        }
        None => false
      }
      let body_text_out = if is_binary_mime && replay.body_bytes.length() > 1024 {
        "<binary payload: " +
        replay.body_bytes.length().to_string() +
        " bytes (" +
        replay.mime.unwrap_or("application/octet-stream") +
        ")>"
      } else {
        replay.body_text
      }
      out["body_text"] = Json::string(body_text_out)
      let is_html = match replay.mime {
        Some(m) => {
          let lm = m.trim().to_owned().to_lower()
          lm == "text/html" || lm == "application/xhtml+xml"
        }
        None => false
      }
      if is_html {
        let ext = @corpus.extract_html_text(replay.body_bytes[:])
        out["cleaned_text"] = Json::string(ext.text)
        out["html_title"] = match ext.title {
          Some(t) => Json::string(t)
          None => Json::null()
        }
      } else {
        out["cleaned_text"] = Json::string(body_text_out)
        out["html_title"] = Json::null()
      }
      out["stats"] = remote_stats_json(replay.stats)
      Json::object(out).stringify(escape_slash=false)
    }
    Err(e) =>
      error_json(
        "remoteWaczSupplyReplay failed: " + Debug::to_repr(e).to_string(),
      )
  }
}

///|
#export_name("remoteWaczClose")
pub fn remote_wacz_close(session_id : Int32) -> Bool {
  if remote_sessions.contains(session_id) {
    remote_sessions.remove(session_id)
    true
  } else {
    false
  }
}

///|
#export_name("sampleWarcGzHex")
pub fn sample_warc_gz_hex() -> String {
  @digest.hex_encode(sample_warc_gz_bytes())
}

///|
#export_name("packageWaczBytes")
pub fn package_wacz_bytes(
  raw : Bytes,
  filename : String,
  title : String,
) -> Bytes {
  last_pkg_error.val = ""
  let clean_title = if title.trim().is_empty() {
    "moon-warc WACZ 1.1.1"
  } else {
    title.trim().to_owned()
  }
  if raw.length() >= 4 &&
    raw[0] == b'\x50' &&
    raw[1] == b'\x4b' &&
    raw[2] == b'\x03' &&
    raw[3] == b'\x04' {
    let insp = match @warc.verify_wacz(raw) {
      Ok(v) => v
      Err(e) =>
        return set_pkg_err(
          "WACZ verify failed: " + Debug::to_repr(e).to_string(),
        )
    }
    let archive = match @zip.ZipArchive::parse(raw) {
      Ok(z) => z
      Err(e) =>
        return set_pkg_err(
          "WACZ ZIP parse failed: " + Debug::to_repr(e).to_string(),
        )
    }
    let combined = @buffer.Buffer()
    let mut out_name = ""
    let mut warc_count = 0
    for apath in insp.archive_paths {
      if !is_warc_archive_path(apath) {
        continue
      }
      let part_raw = match archive.extract(apath) {
        Ok(b) => b
        Err(e) =>
          return set_pkg_err(
            "WACZ extract failed (" + apath + "): " + Debug::to_repr(e).to_string(),
          )
      }
      let part_is_gz = part_raw.length() >= 2 &&
        part_raw[0] == b'\x1f' &&
        part_raw[1] == b'\x8b'
      let part_gz = if part_is_gz {
        part_raw
      } else {
        match @warc.parse_archive(part_raw) {
          Ok(part_recs) => @warc.encode_archive_gz(part_recs, auto_digest=false)
          Err(e) =>
            return set_pkg_err(
              "WACZ inner WARC parse failed (" +
                apath +
                "): " +
                Debug::to_repr(e).to_string(),
            )
        }
      }
      combined.write_bytesview(part_gz[:])
      if out_name.is_empty() {
        let base = extract_safe_basename(apath)
        if !base.is_empty() {
          out_name = sanitize_web_warc_filename(base, true)
        }
      }
      warc_count = warc_count + 1
    }
    if warc_count == 0 {
      return set_pkg_err("WACZ contains no WARC archives")
    }
    if out_name.is_empty() {
      out_name = sanitize_web_warc_filename(filename, true)
    }
    let gz_bytes = combined.to_bytes()
    let gz_recs = match @warc.parse_archive_gz(gz_bytes) {
      Ok(r) => r
      Err(e) =>
        return set_pkg_err(
          "WACZ WARC.GZ parse failed: " + Debug::to_repr(e).to_string(),
        )
    }
    match
      @warc.package_wacz(
        gz_recs,
        gz_bytes,
        warc_filename=out_name,
        title=clean_title,
      ) {
      Ok(pkg) => return pkg.bytes
      Err(e) =>
        return set_pkg_err(
          "WACZ package failed: " + Debug::to_repr(e).to_string(),
        )
    }
  }
  let is_gz = raw.length() >= 2 && raw[0] == b'\x1f' && raw[1] == b'\x8b'
  let gz_bytes = if is_gz {
    raw
  } else {
    match @warc.parse_archive(raw) {
      Ok(r) => @warc.encode_archive_gz(r, auto_digest=false)
      Err(e) =>
        return set_pkg_err("WARC parse failed: " + Debug::to_repr(e).to_string())
    }
  }
  let gz_recs = match @warc.parse_archive_gz(gz_bytes) {
    Ok(r) => r
    Err(e) =>
      return set_pkg_err(
        "WARC.GZ parse failed: " + Debug::to_repr(e).to_string(),
      )
  }
  let clean_name = sanitize_web_warc_filename(filename, true)
  match
    @warc.package_wacz(
      gz_recs,
      gz_bytes,
      warc_filename=clean_name,
      title=clean_title,
    ) {
    Ok(pkg) => pkg.bytes
    Err(e) =>
      set_pkg_err("WACZ package failed: " + Debug::to_repr(e).to_string())
  }
}

///|
#export_name("inspectArchiveBytes")
pub fn inspect_archive_bytes(
  raw : Bytes,
  filename : String,
  surt_prefix : String,
  closest_url : String,
  closest_ts : String,
) -> String {
  let is_wacz = raw.length() >= 4 &&
    raw[0] == b'\x50' &&
    raw[1] == b'\x4b' &&
    raw[2] == b'\x03' &&
    raw[3] == b'\x04'
  let mut is_gz = raw.length() >= 2 && raw[0] == b'\x1f' && raw[1] == b'\x8b'
  let mut format_str = if is_gz {
    "Multi-Member .warc.gz (RFC 1952)"
  } else {
    "Uncompressed WARC (ISO 28500)"
  }
  let mut wacz_dp = ""
  let mut wacz_dd = ""
  let mut wacz_pages = ""
  let mut wacz_range_verified = 0
  let effective_fname = filename.trim().to_owned()
  let mut records : Array[@codec.WarcRecord] = []
  let wacz_cdxj_entries : Array[@cdxj.CdxjEntry] = []
  let wacz_cdx11_lines : Array[String] = []

  if is_wacz {
    let insp = match @warc.verify_wacz(raw) {
      Ok(v) => v
      Err(e) =>
        return error_json("WACZ verify failed: " + Debug::to_repr(e).to_string())
    }
    wacz_dp = insp.datapackage_json
    wacz_dd = insp.datapackage_digest_json
    wacz_pages = insp.pages_jsonl
    wacz_range_verified = insp.range_verified_records
    let archive = match @zip.ZipArchive::parse(raw) {
      Ok(z) => z
      Err(e) =>
        return error_json("WACZ ZIP parse failed: " + Debug::to_repr(e).to_string())
    }
    let mut has_store = false
    let mut has_deflate = false
    let mut has_other_zip = false
    for entry in archive.entries() {
      if entry.name.has_suffix("/") {
        continue
      }
      if entry.compression_method == 0 {
        has_store = true
      } else if entry.compression_method == 8 {
        has_deflate = true
      } else {
        has_other_zip = true
      }
    }
    let zip_mode = if has_other_zip || (has_store && has_deflate) {
      "MIXED"
    } else if has_deflate {
      "DEFLATE"
    } else {
      "PKWARE STORE"
    }
    format_str = "WebRecorder WACZ " + insp.wacz_version + " (" + zip_mode + ")"
    let warc_paths : Array[String] = []
    for apath in insp.archive_paths {
      if is_warc_archive_path(apath) {
        warc_paths.push(apath)
      }
    }
    if warc_paths.is_empty() {
      return error_json("WACZ contains no WARC archives")
    }
    let mut any_gz = false
    let mut all_gz = true
    for apath in warc_paths {
      let inner_bytes = match archive.extract(apath) {
        Ok(b) => b
        Err(e) =>
          return error_json(
            "WACZ extract failed (" + apath + "): " + Debug::to_repr(e).to_string(),
          )
      }
      let part_is_gz = inner_bytes.length() >= 2 &&
        inner_bytes[0] == b'\x1f' &&
        inner_bytes[1] == b'\x8b'
      if part_is_gz {
        any_gz = true
      } else {
        all_gz = false
      }
      let part_recs = if part_is_gz {
        match @warc.parse_archive_gz(inner_bytes) {
          Ok(r) => r
          Err(e) =>
            return error_json(
              "WACZ inner WARC.GZ failed (" +
                apath +
                "): " +
                Debug::to_repr(e).to_string(),
            )
        }
      } else {
        match @warc.parse_archive(inner_bytes) {
          Ok(r) => r
          Err(e) =>
            return error_json(
              "WACZ inner WARC failed (" +
                apath +
                "): " +
                Debug::to_repr(e).to_string(),
            )
        }
      }
      let bare_raw = extract_safe_basename(apath)
      let bare_name = if bare_raw.is_empty() {
        if part_is_gz { "archive.warc.gz" } else { "archive.warc" }
      } else {
        bare_raw
      }
      for rec in part_recs {
        records.push(rec)
        match @cdxj.from_record(rec, filename=bare_name) {
          Some(entry) => wacz_cdxj_entries.push(entry)
          None => ()
        }
      }
      let part_cdx11 = @warc.export_cdx11(
        part_recs,
        filename=bare_name,
        include_header=false,
      )
      for lv in part_cdx11.split("\n") {
        let line = lv.trim().to_owned()
        if !line.is_empty() {
          wacz_cdx11_lines.push(line)
        }
      }
    }
    is_gz = any_gz && all_gz
  } else {
    records = if is_gz {
      match @warc.parse_archive_gz(raw) {
        Ok(r) => r
        Err(e) =>
          return error_json("WARC.GZ parse failed: " + Debug::to_repr(e).to_string())
      }
    } else {
      match @warc.parse_archive(raw) {
        Ok(r) => r
        Err(e) =>
          return error_json("WARC parse failed: " + Debug::to_repr(e).to_string())
      }
    }
    let gz_for_wacz = if is_gz {
      raw
    } else {
      @warc.encode_archive_gz(records, auto_digest=false)
    }
    let gz_recs_for_wacz = if is_gz {
      records
    } else {
      match @warc.parse_archive_gz(gz_for_wacz) {
        Ok(r) => r
        Err(e) =>
          return error_json(
            "WARC.GZ re-parse for WACZ preview failed: " +
              Debug::to_repr(e).to_string(),
          )
      }
    }
    let fname_hint = sanitize_web_warc_filename(effective_fname, true)
    match
      @warc.package_wacz(
        gz_recs_for_wacz,
        gz_for_wacz,
        warc_filename=fname_hint,
        title="moon-warc WACZ 1.1.1",
      ) {
      Ok(pkg) => {
        wacz_dp = pkg.datapackage_json
        wacz_dd = pkg.datapackage_digest_json
        wacz_pages = pkg.pages_jsonl
      }
      Err(_) => ()
    }
  }

  let fname = sanitize_web_warc_filename(effective_fname, is_gz)
  let report = @warc.validate_archive(records)
  let revisits = @warc.resolve_revisits(records)
  let index = if is_wacz {
    @cdxj.CdxjIndex::from_entries(wacz_cdxj_entries)
  } else {
    @warc.build_cdxj_index(records, filename=fname)
  }
  let cdx11_str = if is_wacz {
    wacz_cdx11_lines.sort_by(fn(a, b) { a.lexical_compare(b) })
    if wacz_cdx11_lines.is_empty() {
      " CDX N b a m s k r M S V g"
    } else {
      " CDX N b a m s k r M S V g\n" + wacz_cdx11_lines.join("\n")
    }
  } else {
    @warc.export_cdx11(records, filename=fname)
  }

  let diags_arr : Array[Json] = []
  for d in report.diagnostics {
    let do_obj : Map[String, Json] = Map([])
    do_obj["severity"] = Json::string(Debug::to_repr(d.severity).to_string())
    do_obj["code"] = Json::string(d.code)
    do_obj["record_index"] = Json::number(d.record_index.to_double())
    do_obj["offset"] = Json::string(d.offset.to_string())
    do_obj["message"] = Json::string(d.message)
    diags_arr.push(Json::object(do_obj))
  }

  let recs_arr : Array[Json] = []
  for idx in 0..<records.length() {
    let r = records[idx]
    let h = r.header
    let ro : Map[String, Json] = Map([])
    ro["index"] = Json::number(idx.to_double())
    ro["version"] = Json::string(h.version.to_wire_string())
    ro["warc_type"] = Json::string(
      match h.warc_type() { Some(t) => t.to_wire_string(); None => "unknown" },
    )
    ro["record_id"] = Json::string(h.record_id().unwrap_or("-"))
    ro["target_uri"] = Json::string(h.target_uri().unwrap_or("-"))
    ro["date"] = Json::string(h.warc_date().unwrap_or("-"))
    ro["offset"] = Json::string(r.offset.to_string())
    ro["length"] = Json::string(r.record_length.to_string())
    ro["payload_bytes"] = Json::number(r.payload.length().to_double())
    ro["block_digest"] = Json::string(h.block_digest().unwrap_or("-"))
    ro["payload_digest"] = Json::string(h.payload_digest().unwrap_or("-"))
    ro["headers_text"] = Json::string(@utf8.decode_lossy(h.serialize()))
    ro["body_preview"] = Json::string(extract_preview(r))
    match h.warc_type() {
      Some(@header.Response) =>
        match @http_payload.parse_http_response(r.payload) {
          Ok(resp) => {
            ro["http_status"] = Json::number(resp.status_code.to_double())
            match resp.content_type_mime() {
              Some(m) => ro["mime"] = Json::string(m)
              None => ()
            }
          }
          Err(_) => ()
        }
      _ =>
        match h.content_type() {
          Some(ct) => ro["mime"] = Json::string(ct)
          None => ()
        }
    }
    recs_arr.push(Json::object(ro))
  }

  let rev_arr : Array[Json] = []
  for rv in revisits {
    let rvo : Map[String, Json] = Map([])
    rvo["revisit_index"] = Json::number(rv.revisit_index.to_double())
    rvo["revisit_id"] = Json::string(rv.revisit_id)
    rvo["match_kind"] = Json::string(Debug::to_repr(rv.match_kind).to_string())
    match rv.target_index {
      Some(ti) => rvo["target_index"] = Json::number(ti.to_double())
      None => ()
    }
    match rv.target_record_id {
      Some(tid) => rvo["target_record_id"] = Json::string(tid)
      None => ()
    }
    rev_arr.push(Json::object(rvo))
  }

  let prefix_clean = surt_prefix.trim().to_owned()
  let cdxj_list = if prefix_clean.is_empty() {
    index.entries()
  } else if prefix_clean.has_prefix("http://") || prefix_clean.has_prefix("https://") || prefix_clean.has_prefix("ftp://") {
    match @surt.to_surt(prefix_clean) {
      Ok(s) => index.lookup_prefix(s)
      Err(_) => index.lookup_prefix(prefix_clean)
    }
  } else {
    index.lookup_prefix(prefix_clean)
  }
  let cdxj_arr : Array[Json] = []
  for e in cdxj_list {
    cdxj_arr.push(cdxj_entry_json(e))
  }

  let out : Map[String, Json] = Map([])
  out["ok"] = Json::boolean(true)
  out["version"] = Json::string(@warc.library_version())
  out["format"] = Json::string(format_str)
  out["is_gz"] = Json::boolean(is_gz)
  out["is_wacz"] = Json::boolean(is_wacz)
  out["wacz_datapackage"] = Json::string(wacz_dp)
  out["wacz_digest"] = Json::string(wacz_dd)
  out["wacz_pages"] = Json::string(wacz_pages)
  out["wacz_range_verified"] = Json::number(wacz_range_verified.to_double())
  out["input_bytes"] = Json::number(raw.length().to_double())
  out["record_count"] = Json::number(report.record_count.to_double())
  out["valid"] = Json::boolean(report.is_valid())
  out["error_count"] = Json::number(report.error_count.to_double())
  out["warning_count"] = Json::number(report.warning_count.to_double())
  out["cdxj_total"] = Json::number(index.length().to_double())
  out["diagnostics"] = Json::array(diags_arr)
  out["records"] = Json::array(recs_arr)
  out["revisits"] = Json::array(rev_arr)
  out["cdxj_entries"] = Json::array(cdxj_arr)
  out["cdxj_text"] = Json::string(index.format_all())
  out["cdx11"] = Json::string(cdx11_str)
  out["jsonl"] = Json::string(@warc.export_jsonl(records))

  let cu = closest_url.trim().to_owned()
  let ct = closest_ts.trim().to_owned()
  if !cu.is_empty() {
    match index.lookup_closest(cu, ct) {
      Some(hit) => {
        let ho : Map[String, Json] = Map([])
        ho["surt"] = Json::string(hit.surt)
        ho["timestamp"] = Json::string(hit.timestamp)
        ho["warc_type"] = Json::string(hit.warc_type)
        ho["offset"] = Json::string(hit.offset.to_string())
        ho["length"] = Json::string(hit.length.to_string())
        match hit.digest { Some(dg) => ho["digest"] = Json::string(dg); None => () }
        out["closest_hit"] = Json::object(ho)
      }
      None => ()
    }
  }
  Json::object(out).stringify(escape_slash=false)
}

///|
#export_name("inspectArchiveHex")
pub fn inspect_archive_hex(
  hex_bytes : String,
  filename : String,
  surt_prefix : String,
  closest_url : String,
  closest_ts : String,
) -> String {
  let raw = match @digest.hex_decode(hex_bytes.trim().to_owned()) {
    Ok(b) => b
    Err(e) => return error_json("Invalid hex bytes: " + Debug::to_repr(e).to_string())
  }
  inspect_archive_bytes(raw, filename, surt_prefix, closest_url, closest_ts)
}
'''


def main() -> int:
    tmp_dir = REPO_ROOT / TMP_PKG
    if tmp_dir.exists():
        shutil.rmtree(tmp_dir)

    def cleanup() -> None:
        shutil.rmtree(tmp_dir, ignore_errors=True)

    atexit.register(cleanup)
    tmp_dir.mkdir(parents=True, exist_ok=True)
    (tmp_dir / "moon.pkg").write_text(MOON_PKG, encoding="utf-8")
    (tmp_dir / "web_api.mbt").write_text(WEB_MBT, encoding="utf-8")

    proc = subprocess.run(
        ["moon", "build", TMP_PKG, "--target", "js", "--release"],
        cwd=str(REPO_ROOT),
        env=moon_env(),
        capture_output=True,
        text=True,
        check=False,
    )
    if proc.returncode != 0:
        print(proc.stdout)
        print(proc.stderr, file=sys.stderr)
        return proc.returncode

    built_js = REPO_ROOT / "_build" / "js" / "release" / "build" / TMP_PKG / f"{TMP_PKG}.js"
    if not built_js.exists():
        raise FileNotFoundError(f"Expected built JS bundle at {built_js}")

    raw_js = built_js.read_text(encoding="utf-8")
    # Convert trailing ESM export block (if emitted) into dual CJS/Browser global bundle
    wrapped = raw_js
    m = re.search(r"export\s*\{([^}]+)\}\s*;?\s*$", wrapped)
    if m:
        body = wrapped[: m.start()].rstrip()
        pairs = []
        for item in m.group(1).split(","):
            item = item.strip()
            if not item:
                continue
            if " as " in item:
                src, dst = item.split(" as ", 1)
                pairs.append(f"{dst.strip()}: {src.strip()}")
            else:
                pairs.append(f"{item}: {item}")
        api_obj = "{ " + ", ".join(pairs) + " }"
        wrapped = (
            "(function(globalScope){\n"
            + body
            + "\nfunction normalizeBytes(input, fnName) {\n"
            "  if (input instanceof Uint8Array) { return input; }\n"
            "  if (input instanceof ArrayBuffer || Object.prototype.toString.call(input) === '[object ArrayBuffer]') {\n"
            "    return new Uint8Array(input);\n"
            "  }\n"
            "  if (ArrayBuffer.isView(input)) {\n"
            "    return new Uint8Array(input.buffer, input.byteOffset, input.byteLength);\n"
            "  }\n"
            "  throw new TypeError(fnName + ': expected Uint8Array, ArrayBuffer, or ArrayBufferView');\n"
            "}\n"
            + f"const rawApi = {api_obj};\n"
            "const api = Object.assign({}, rawApi);\n"
            "if (typeof rawApi.inspectArchiveBytes === 'function') {\n"
            "  api.inspectArchiveBytes = function(raw, filename, surtPrefix, closestUrl, closestTs) {\n"
            "    return rawApi.inspectArchiveBytes(normalizeBytes(raw, 'inspectArchiveBytes'), filename, surtPrefix, closestUrl, closestTs);\n"
            "  };\n"
            "}\n"
            "if (typeof rawApi.packageWaczBytes === 'function') {\n"
            "  api.packageWaczBytes = function(raw, filename, title) {\n"
            "    return rawApi.packageWaczBytes(normalizeBytes(raw, 'packageWaczBytes'), filename, title);\n"
            "  };\n"
            "}\n"
            "if (typeof rawApi.buildCorpusBytes === 'function') {\n"
            "  api.buildCorpusBytes = function(raw, minChars, simhashHamming, minhashJaccard, langFilter, dedupModeName) {\n"
            "    return rawApi.buildCorpusBytes(normalizeBytes(raw, 'buildCorpusBytes'), minChars, simhashHamming, minhashJaccard, langFilter, dedupModeName);\n"
            "  };\n"
            "}\n"
            "if (typeof rawApi.remoteWaczSupplyRange === 'function') {\n"
            "  api.remoteWaczSupplyRange = function(sessionId, tag, rangeStartStr, data) {\n"
            "    return rawApi.remoteWaczSupplyRange(sessionId, tag, rangeStartStr, normalizeBytes(data, 'remoteWaczSupplyRange'));\n"
            "  };\n"
            "}\n"
            "if (typeof rawApi.remoteWaczSupplyReplay === 'function') {\n"
            "  api.remoteWaczSupplyReplay = function(sessionId, data) {\n"
            "    return rawApi.remoteWaczSupplyReplay(sessionId, normalizeBytes(data, 'remoteWaczSupplyReplay'));\n"
            "  };\n"
            "}\n"
            "if (typeof module !== 'undefined' && module.exports) { module.exports = api; }\n"
            "if (globalScope) { globalScope.MoonWarcWeb = api; }\n"
            "})(typeof window !== 'undefined' ? window : globalThis);\n"
        )
    else:
        raise RuntimeError(f"Unexpected JS export footer in {built_js}:\n{raw_js[-400:]}")

    out_path = REPO_ROOT / "docs" / "moon_warc_web.js"
    sample_tm_path = REPO_ROOT / "docs" / "sample-timemachine.wacz"
    out_path.parent.mkdir(parents=True, exist_ok=True)
    out_path.write_text(wrapped, encoding="utf-8")

    # Smoke test under Node.js (v0.6.1 assertions + v0.7.0 AI Corpus + HTTP 206 Remote WACZ + sample-timemachine.wacz)
    node_script = (
        f"const outPath = {json.dumps(str(out_path))};\n"
        f"const sampleTmPath = {json.dumps(str(sample_tm_path))};\n"
        + r"""
const fs = require('fs');
const api = require(outPath);
const gzU8 = api.sampleWarcGzBytes();
if (!(gzU8 instanceof Uint8Array) || gzU8.length === 0) {
  console.error('expected Uint8Array');
  process.exit(1);
}
const padded = new Uint8Array(gzU8.length + 10);
padded.set(gzU8, 5);
const subView = padded.subarray(5, 5 + gzU8.length);
const res = JSON.parse(
  api.inspectArchiveBytes(subView, 'sample.warc.gz', 'org,example)', 'https://example.org/index.html', '20261125121000')
);
if (!res.ok || res.record_count !== 6 || !res.valid || !res.is_gz || res.closest_hit.warc_type !== 'revisit') {
  console.error(res);
  process.exit(1);
}
const waczU8 = api.packageWaczBytes(gzU8, 'sample.warc.gz', 'Node Zero-Copy WACZ');
if (!(waczU8 instanceof Uint8Array) || waczU8[0] !== 0x50 || waczU8[1] !== 0x4b) {
  console.error('bad wacz', api.lastPackageError());
  process.exit(1);
}
const wres = JSON.parse(
  api.inspectArchiveBytes(waczU8, 'sample.wacz', 'org,example)', 'https://example.org/index.html', '20261125121000')
);
if (!wres.ok || !wres.is_wacz || wres.wacz_range_verified !== 3 || wres.record_count !== 6) {
  console.error(wres);
  process.exit(1);
}
const hexRes = JSON.parse(api.inspectArchiveHex(api.sampleWarcGzHex(), 'sample.warc.gz', '', '', ''));
if (!hexRes.ok || hexRes.record_count !== 6) {
  console.error(hexRes);
  process.exit(1);
}

// 1) ArrayBuffer input succeeds and returns valid record_count === 6
const ab = gzU8.buffer.slice(gzU8.byteOffset, gzU8.byteOffset + gzU8.byteLength);
const abRes = JSON.parse(api.inspectArchiveBytes(ab, 'sample.warc.gz', '', '', ''));
if (!abRes.ok || abRes.record_count !== 6 || !abRes.valid) {
  console.error('ArrayBuffer inspect failed', abRes);
  process.exit(1);
}

// 2) Invalid input throws TypeError
for (const bad of ['not-bytes', [1, 2, 3]]) {
  let threwInspect = false;
  try { api.inspectArchiveBytes(bad, 'bad.warc', '', '', ''); }
  catch (e) { threwInspect = e instanceof TypeError; }
  if (!threwInspect) {
    console.error('expected TypeError in inspectArchiveBytes for', bad);
    process.exit(1);
  }
  let threwPkg = false;
  try { api.packageWaczBytes(bad, 'bad.warc', 'Bad'); }
  catch (e) { threwPkg = e instanceof TypeError; }
  if (!threwPkg) {
    console.error('expected TypeError in packageWaczBytes for', bad);
    process.exit(1);
  }
}

// 3) Traversal filename sanitized to archive/archive.warc.gz; invalid bytes yield empty Uint8Array + lastPackageError
const travWacz = api.packageWaczBytes(gzU8, '../', 'Traversal Safe');
if (!(travWacz instanceof Uint8Array) || travWacz.length === 0) {
  console.error('traversal packageWaczBytes failed', api.lastPackageError());
  process.exit(1);
}
const travRes = JSON.parse(api.inspectArchiveBytes(travWacz, '../', '', '', ''));
const travDp = JSON.parse(travRes.wacz_datapackage || '{}');
const hasSafeArchivePath =
  Array.isArray(travDp.resources) && travDp.resources.some((r) => r.path === 'archive/archive.warc.gz');
if (!travRes.ok || !travRes.is_wacz || !hasSafeArchivePath) {
  console.error('expected archive/archive.warc.gz in datapackage.json', travRes);
  process.exit(1);
}
const badPkg = api.packageWaczBytes(new Uint8Array([1, 2, 3, 4]), 'broken.warc', 'Broken');
const pkgErr = api.lastPackageError();
if (!(badPkg instanceof Uint8Array) || badPkg.length !== 0 || typeof pkgErr !== 'string' || pkgErr.length === 0) {
  console.error('expected empty Uint8Array + non-empty lastPackageError', badPkg.length, pkgErr);
  process.exit(1);
}

// 4) Repackaging sampleWaczBytes honors custom title and returns a distinct buffer
const sampleWacz = api.sampleWaczBytes();
if (!(sampleWacz instanceof Uint8Array) || sampleWacz.length === 0) {
  console.error('sampleWaczBytes failed');
  process.exit(1);
}
const customWacz = api.packageWaczBytes(sampleWacz, 'sample.wacz', 'Custom Title');
if (!(customWacz instanceof Uint8Array) || customWacz.length === 0 || customWacz === sampleWacz) {
  console.error('repackage sampleWacz failed', api.lastPackageError());
  process.exit(1);
}
const customRes = JSON.parse(api.inspectArchiveBytes(customWacz, 'sample.wacz', '', '', ''));
const customDp = JSON.parse(customRes.wacz_datapackage || '{}');
if (!customRes.ok || !customRes.is_wacz || customDp.title !== 'Custom Title') {
  console.error('repackage custom title mismatch', customRes);
  process.exit(1);
}

// 5) Inspected WACZ CDXJ lines do NOT contain "archive/" in the "filename" JSON field
if (!Array.isArray(wres.cdxj_entries) || wres.cdxj_entries.length === 0) {
  console.error('expected non-empty WACZ cdxj_entries');
  process.exit(1);
}
for (const entry of wres.cdxj_entries) {
  const sp1 = entry.line.indexOf(' ');
  const sp2 = entry.line.indexOf(' ', sp1 + 1);
  const meta = JSON.parse(entry.line.slice(sp2 + 1));
  if (!meta.filename || meta.filename.includes('archive/') || meta.filename.includes('/')) {
    console.error('WACZ CDXJ filename must not contain archive/ prefix:', entry.line);
    process.exit(1);
  }
}

// 6) Uncompressed WARC with ~65,400-byte header inspects & packages cleanly via auto_digest=false
const bigBody = 'HTTP/1.1 200 OK\r\nContent-Type: text/html\r\nContent-Length: 5\r\n\r\nhello';
const bigWarcStr =
  'WARC/1.1\r\n' +
  'WARC-Type: response\r\n' +
  'WARC-Record-ID: <urn:uuid:11111111-2222-3333-4444-555555555555>\r\n' +
  'WARC-Date: 2026-11-25T12:00:00Z\r\n' +
  'WARC-Target-URI: https://example.org/big-header\r\n' +
  'Content-Type: application/http; msgtype=response\r\n' +
  'X-Big-Pad: ' + 'x'.repeat(65180) + '\r\n' +
  'Content-Length: ' + bigBody.length + '\r\n' +
  '\r\n' +
  bigBody +
  '\r\n\r\n';
const bigWarcBytes = new TextEncoder().encode(bigWarcStr);
const bigInsp = JSON.parse(api.inspectArchiveBytes(bigWarcBytes, 'big-hdr.warc', '', '', ''));
if (!bigInsp.ok || bigInsp.record_count !== 1 || bigInsp.is_gz || !bigInsp.wacz_datapackage) {
  console.error('large-header WARC inspect failed', bigInsp);
  process.exit(1);
}
const bigWacz = api.packageWaczBytes(bigWarcBytes, 'big-hdr.warc', 'Big Header WACZ');
if (!(bigWacz instanceof Uint8Array) || bigWacz.length === 0) {
  console.error('large-header WARC package failed', api.lastPackageError());
  process.exit(1);
}
const bigWaczInsp = JSON.parse(api.inspectArchiveBytes(bigWacz, 'big-hdr.wacz', '', '', ''));
if (!bigWaczInsp.ok || !bigWaczInsp.is_wacz || bigWaczInsp.record_count !== 1) {
  console.error('large-header WACZ inspect failed', bigWaczInsp);
  process.exit(1);
}

// 7) v0.7.0 AI Corpus Pipeline (FineWeb cleaning + SimHash/MinHash dedup + language gating)
const cU8 = api.sampleCorpusWarcGzBytes();
if (!(cU8 instanceof Uint8Array) || cU8.length === 0 || cU8[0] !== 0x1f || cU8[1] !== 0x8b) {
  console.error('sampleCorpusWarcGzBytes failed');
  process.exit(1);
}
const cRes = JSON.parse(api.buildCorpusBytes(cU8, 80, 3, 0.8, '', 'hybrid'));
if (
  !cRes.ok ||
  !cRes.stats ||
  cRes.stats.kept_documents !== 2 ||
  cRes.stats.dropped_exact_dup !== 1 ||
  cRes.stats.dropped_near_dup !== 1 ||
  !Array.isArray(cRes.documents) ||
  cRes.documents.length !== 2
) {
  console.error('buildCorpusBytes hybrid failed', cRes);
  process.exit(1);
}
const cJsonlLines = (cRes.jsonl || '').trim().split('\n').filter(Boolean);
if (cJsonlLines.length !== 2) {
  console.error('expected 2 FineWeb JSONL lines', cJsonlLines.length);
  process.exit(1);
}
for (const line of cJsonlLines) {
  const row = JSON.parse(line);
  if (!row.url || !row.text || !row.simhash || !row.content_sha256) {
    console.error('malformed corpus JSONL row', row);
    process.exit(1);
  }
}
const cZh = JSON.parse(api.buildCorpusBytes(cU8, 80, 3, 0.8, 'zh', 'hybrid'));
if (!cZh.ok || cZh.stats.kept_documents !== 1 || cZh.documents[0].language !== 'zh') {
  console.error('buildCorpusBytes zh filter failed', cZh);
  process.exit(1);
}
const cExact = JSON.parse(api.buildCorpusBytes(cU8, 80, 3, 0.8, 'all', 'exact'));
if (!cExact.ok || cExact.stats.kept_documents !== 3 || cExact.stats.dropped_near_dup !== 0) {
  console.error('buildCorpusBytes exact mode failed', cExact);
  process.exit(1);
}

// 8) v0.7.0 HTTP 206 Remote WACZ Time Machine + materialize docs/sample-timemachine.wacz
const tmU8 = api.sampleTimeMachineWaczBytes();
if (!(tmU8 instanceof Uint8Array) || tmU8.length < 49152 || tmU8[0] !== 0x50 || tmU8[1] !== 0x4b) {
  console.error('sampleTimeMachineWaczBytes failed', tmU8 ? tmU8.length : tmU8);
  process.exit(1);
}
const tmInsp = JSON.parse(api.inspectArchiveBytes(tmU8, 'sample-timemachine.wacz', '', '', ''));
if (!tmInsp.ok || !tmInsp.is_wacz || !tmInsp.valid || tmInsp.record_count !== 5) {
  console.error('sample-timemachine.wacz inspect failed', tmInsp);
  process.exit(1);
}
const tmCorpus = JSON.parse(api.buildCorpusBytes(tmU8, 80, 3, 0.8, '', 'hybrid'));
if (!tmCorpus.ok || tmCorpus.stats.kept_documents < 2) {
  console.error('buildCorpusBytes on WACZ failed', tmCorpus);
  process.exit(1);
}
fs.writeFileSync(sampleTmPath, tmU8);

let step = JSON.parse(api.remoteWaczCreate(String(tmU8.length), 0));
if (!step.ok || step.step !== 'NeedRanges' || typeof step.session_id !== 'number') {
  console.error('remoteWaczCreate failed', step);
  process.exit(1);
}
const sid = step.session_id;
let guard = 0;
while (step.step === 'NeedRanges' && guard < 16) {
  guard += 1;
  const reqs = step.requests || [];
  if (reqs.length === 0) {
    console.error('empty NeedRanges batch');
    process.exit(1);
  }
  for (const req of reqs) {
    const start = Number(req.start);
    const endExcl = Number(req.end_inclusive) + 1;
    const slice = tmU8.subarray(start, endExcl);
    step = JSON.parse(api.remoteWaczSupplyRange(sid, req.tag, String(req.start), slice));
    if (!step.ok) {
      console.error('remoteWaczSupplyRange failed', step);
      process.exit(1);
    }
  }
}
if (step.step !== 'IndexReady' || !Array.isArray(step.cdxj_entries) || step.cdxj_entries.length !== 4 || !Array.isArray(step.pages) || step.pages.length !== 3) {
  console.error('remote WACZ did not reach expected IndexReady', step);
  process.exit(1);
}
const replayPlan = JSON.parse(api.remoteWaczRequestReplay(sid, 'https://moonbit-archive.org/index.html', '20261204080000'));
if (!replayPlan.ok || !replayPlan.request) {
  console.error('remoteWaczRequestReplay failed', replayPlan);
  process.exit(1);
}
const rStart = Number(replayPlan.request.start);
const rEndExcl = Number(replayPlan.request.end_inclusive) + 1;
const replay = JSON.parse(api.remoteWaczSupplyReplay(sid, tmU8.subarray(rStart, rEndExcl)));
if (
  !replay.ok ||
  replay.http_status !== 200 ||
  replay.mime !== 'text/html' ||
  typeof replay.body_text !== 'string' ||
  !replay.body_text.includes('MoonBit') ||
  !replay.stats ||
  replay.stats.bandwidth_saved_pct <= 70
) {
  console.error('remoteWaczSupplyReplay failed', replay);
  process.exit(1);
}
const oldPlan = JSON.parse(api.remoteWaczRequestReplay(sid, 'https://moonbit-archive.org/index.html', '20261001080000'));
if (!oldPlan.ok || !oldPlan.request) {
  console.error('remoteWaczRequestReplay (Oct snapshot) failed', oldPlan);
  process.exit(1);
}
const oldReplay = JSON.parse(
  api.remoteWaczSupplyReplay(sid, tmU8.subarray(Number(oldPlan.request.start), Number(oldPlan.request.end_inclusive) + 1))
);
if (!oldReplay.ok || !oldReplay.body_text.includes('October 2026')) {
  console.error('remoteWaczSupplyReplay (Oct snapshot) content mismatch', oldReplay);
  process.exit(1);
}
if (api.remoteWaczClose(sid) !== true || api.remoteWaczClose(sid) !== false) {
  console.error('remoteWaczClose lifecycle check failed');
  process.exit(1);
}

// 9) Invalid non-bytes inputs throw TypeError on new v0.7.0 byte-accepting APIs
for (const bad of ['not-bytes', [1, 2, 3]]) {
  let threwCorpus = false;
  try { api.buildCorpusBytes(bad, 80, 3, 0.8, '', 'hybrid'); }
  catch (e) { threwCorpus = e instanceof TypeError; }
  if (!threwCorpus) {
    console.error('expected TypeError in buildCorpusBytes for', bad);
    process.exit(1);
  }
  let threwSupplyRange = false;
  try { api.remoteWaczSupplyRange(1, 'tail', '0', bad); }
  catch (e) { threwSupplyRange = e instanceof TypeError; }
  if (!threwSupplyRange) {
    console.error('expected TypeError in remoteWaczSupplyRange for', bad);
    process.exit(1);
  }
  let threwSupplyReplay = false;
  try { api.remoteWaczSupplyReplay(1, bad); }
  catch (e) { threwSupplyReplay = e instanceof TypeError; }
  if (!threwSupplyReplay) {
    console.error('expected TypeError in remoteWaczSupplyReplay for', bad);
    process.exit(1);
  }
}

console.log(
  'WEB_BUNDLE_OK',
  res.version,
  res.format,
  res.record_count,
  'cdxj=' + res.cdxj_total,
  'wacz_bytes=' + waczU8.length,
  'range_verified=' + wres.wacz_range_verified,
  'corpus_kept=' + cRes.stats.kept_documents,
  'tm_bytes=' + tmU8.length,
  'tm_saved=' + replay.stats.bandwidth_saved_pct.toFixed(1) + '%'
);
"""
    )
    node_proc = subprocess.run(["node", "-e", node_script], capture_output=True, text=True, check=False)
    print(node_proc.stdout.strip())
    if node_proc.returncode != 0:
        print(node_proc.stderr, file=sys.stderr)
        return node_proc.returncode
    print(f"Wrote {out_path} ({len(wrapped)} bytes)")
    if sample_tm_path.exists():
        print(f"Wrote {sample_tm_path} ({sample_tm_path.stat().st_size} bytes)")
    return 0


if __name__ == "__main__":
    sys.exit(main())
