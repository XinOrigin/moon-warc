///|
#derive(Eq, Debug)
pub(all) enum HeaderError {
  InvalidVersion(String)
  InvalidHeaderLine(String)
  MissingRequiredHeader(String)
  InvalidDate(String)
  InvalidContentLength(String)
  MissingTerminator
}

///|
#derive(Eq, Debug)
pub(all) struct WarcDate {
  year : Int32
  month : Int32
  day : Int32
  hour : Int32
  minute : Int32
  second : Int32
  fraction : String?
  raw : String
}

///|
fn parse_fields(
  raw : String,
  specs : Array[(Int32, Int32)],
) -> Result[Array[Int32], HeaderError] {
  let out : Array[Int32] = []
  for spec in specs {
    let (start, len) = spec
    if start + len > raw.length() {
      return Err(InvalidDate(raw))
    }
    let mut acc = 0
    for i in start..<(start + len) {
      let c = raw[i].to_int()
      let _ = if c < 48 || c > 57 { return Err(InvalidDate(raw)) } else { () }
      acc = acc * 10 + (c - 48)
    }
    out.push(acc)
  }
  Ok(out)
}

///|
fn days_in_m(year : Int32, month : Int32) -> Int32 {
  let _ = if month < 1 || month > 12 { return 0 } else { () }
  if month == 2 && ((year % 4 == 0 && year % 100 != 0) || year % 400 == 0) {
    return 29
  }
  [31, 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31][month - 1]
}

///|
fn pad(v : Int32, width : Int32) -> String {
  v.to_string().pad_start(width, '0')
}

///|
fn build_date(
  parts : Array[Int32],
  fraction : String?,
  raw : String,
) -> Result[WarcDate, HeaderError] {
  let (year, month, day, hour, minute, second) = (
    parts[0],
    parts[1],
    parts[2],
    parts[3],
    parts[4],
    parts[5],
  )
  if year < 1 ||
    month < 1 ||
    month > 12 ||
    day < 1 ||
    day > days_in_m(year, month) ||
    hour < 0 ||
    hour > 23 ||
    minute < 0 ||
    minute > 59 ||
    second < 0 ||
    second > 59 {
    return Err(InvalidDate(raw))
  }
  Ok({ year, month, day, hour, minute, second, fraction, raw, })
}

///|
pub fn WarcDate::parse(raw_view : StringView) -> Result[WarcDate, HeaderError] {
  let raw = raw_view.trim().to_owned()
  let len = raw.length()
  if len < 20 ||
    raw[4] != '-' ||
    raw[7] != '-' ||
    raw[10] != 'T' ||
    raw[13] != ':' ||
    raw[16] != ':' ||
    raw[len - 1] != 'Z' {
    return Err(InvalidDate(raw))
  }
  let parts = match
    parse_fields(raw, [(0, 4), (5, 2), (8, 2), (11, 2), (14, 2), (17, 2)]) {
    Ok(p) => p
    Err(e) => return Err(e)
  }
  let fraction = if len == 20 {
    None
  } else {
    let frac_len = len - 21
    if raw[19] != '.' || frac_len < 1 || frac_len > 9 {
      return Err(InvalidDate(raw))
    }
    for i in 20..<(len - 1) {
      let c = raw[i].to_int()
      let _ = if c < 48 || c > 57 { return Err(InvalidDate(raw)) } else { () }
    }
    Some(raw[20:len - 1].to_owned())
  }
  build_date(parts, fraction, raw)
}

///|
pub fn WarcDate::parse_cdxj_timestamp(
  raw_view : StringView,
) -> Result[WarcDate, HeaderError] {
  let raw = raw_view.trim().to_owned()
  let _ = if raw.length() != 14 { return Err(InvalidDate(raw)) } else { () }
  let parts = match
    parse_fields(raw, [(0, 4), (4, 2), (6, 2), (8, 2), (10, 2), (12, 2)]) {
    Ok(p) => p
    Err(e) => return Err(e)
  }
  build_date(parts, None, raw)
}

///|
pub fn WarcDate::to_cdxj_timestamp(self : WarcDate) -> String {
  pad(self.year, 4) +
  pad(self.month, 2) +
  pad(self.day, 2) +
  pad(self.hour, 2) +
  pad(self.minute, 2) +
  pad(self.second, 2)
}

///|
pub fn WarcDate::to_iso_string(self : WarcDate) -> String {
  let base = pad(self.year, 4) +
    "-" +
    pad(self.month, 2) +
    "-" +
    pad(self.day, 2) +
    "T" +
    pad(self.hour, 2) +
    ":" +
    pad(self.minute, 2) +
    ":" +
    pad(self.second, 2)
  let suffix = if self.fraction is Some(f) { "." + f } else { "" }
  base + suffix + "Z"
}
