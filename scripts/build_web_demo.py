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
  "XinOrigin/moon_warc/digest",
  "XinOrigin/moon_warc/header",
  "XinOrigin/moon_warc/http_payload",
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
          title="moon-warc v0.6.1 Sample WACZ",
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
    let co : Map[String, Json] = Map([])
    co["surt"] = Json::string(e.surt)
    co["timestamp"] = Json::string(e.timestamp)
    co["url"] = Json::string(e.url)
    co["warc_type"] = Json::string(e.warc_type)
    co["offset"] = Json::string(e.offset.to_string())
    co["length"] = Json::string(e.length.to_string())
    co["line"] = Json::string(@cdxj.format_line(e))
    match e.mime { Some(m) => co["mime"] = Json::string(m); None => () }
    match e.status { Some(st) => co["status"] = Json::number(st.to_double()); None => () }
    match e.digest { Some(dg) => co["digest"] = Json::string(dg); None => () }
    cdxj_arr.push(Json::object(co))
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
            "if (typeof module !== 'undefined' && module.exports) { module.exports = api; }\n"
            "if (globalScope) { globalScope.MoonWarcWeb = api; }\n"
            "})(typeof window !== 'undefined' ? window : globalThis);\n"
        )
    else:
        raise RuntimeError(f"Unexpected JS export footer in {built_js}:\n{raw_js[-400:]}")

    out_path = REPO_ROOT / "docs" / "moon_warc_web.js"
    out_path.parent.mkdir(parents=True, exist_ok=True)
    out_path.write_text(wrapped, encoding="utf-8")

    # Smoke test under Node.js (zero-copy Uint8Array + subarray + ArrayBuffer + WACZ + large header + Hex)
    node_script = (
        f"const outPath = {json.dumps(str(out_path))};\n"
        + r"""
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

console.log('WEB_BUNDLE_OK', res.version, res.format, res.record_count, 'cdxj=' + res.cdxj_total, 'wacz_bytes=' + waczU8.length, 'range_verified=' + wres.wacz_range_verified);
"""
    )
    node_proc = subprocess.run(["node", "-e", node_script], capture_output=True, text=True, check=False)
    print(node_proc.stdout.strip())
    if node_proc.returncode != 0:
        print(node_proc.stderr, file=sys.stderr)
        return node_proc.returncode
    print(f"Wrote {out_path} ({len(wrapped)} bytes)")
    return 0


if __name__ == "__main__":
    sys.exit(main())
