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
  r : String,
  sp : Array[(Int32, Int32)],
) -> Result[Array[Int32], HeaderError] {
  let o : Array[Int32] = []
  for s in sp {
    let (a, n) = s
    let _ = if a + n > r.length() { return Err(InvalidDate(r)) } else { () }
    let mut v = 0
    for i in a..<(a + n) {
      let c = r[i].to_int()
      let _ = if c < 48 || c > 57 { return Err(InvalidDate(r)) } else { () }
      v = v * 10 + (c - 48)
    }
    o.push(v)
  }
  Ok(o)
}

///|
fn days_in_m(y : Int32, m : Int32) -> Int32 {
  let _ = if m < 1 || m > 12 { return 0 } else { () }
  if m == 2 && ((y % 4 == 0 && y % 100 != 0) || y % 400 == 0) {
    return 29
  }
  [31, 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31][m - 1]
}

///|
fn pad(v : Int32, width : Int32) -> String {
  v.to_string().pad_start(width, '0')
}

///|
fn build_date(
  p : Array[Int32],
  f : String?,
  r : String,
) -> Result[WarcDate, HeaderError] {
  let (y, mo, d, h, mi, s) = (p[0], p[1], p[2], p[3], p[4], p[5])
  if y < 1 ||
    mo < 1 ||
    mo > 12 ||
    d < 1 ||
    d > days_in_m(y, mo) ||
    h < 0 ||
    h > 23 ||
    mi < 0 ||
    mi > 59 ||
    s < 0 ||
    s > 59 {
    return Err(InvalidDate(r))
  }
  Ok({
    year: y,
    month: mo,
    day: d,
    hour: h,
    minute: mi,
    second: s,
    fraction: f,
    raw: r,
  })
}

///|
pub fn WarcDate::parse(raw_view : StringView) -> Result[WarcDate, HeaderError] {
  let r = raw_view.trim().to_owned()
  let n = r.length()
  if n < 20 ||
    r[4] != '-' ||
    r[7] != '-' ||
    r[10] != 'T' ||
    r[13] != ':' ||
    r[16] != ':' ||
    r[n - 1] != 'Z' {
    return Err(InvalidDate(r))
  }
  let ps = parse_fields(r, [(0, 4), (5, 2), (8, 2), (11, 2), (14, 2), (17, 2)])
  let _ = if ps is Err(e) { return Err(e) } else { () }
  let ps = ps.unwrap()
  let f = if n == 20 {
    None
  } else {
    let fl = n - 21
    if r[19] != '.' || fl < 1 || fl > 9 {
      return Err(InvalidDate(r))
    }
    for i in 20..<(n - 1) {
      let c = r[i].to_int()
      let _ = if c < 48 || c > 57 { return Err(InvalidDate(r)) } else { () }
    }
    Some(r[20:n - 1].to_owned())
  }
  build_date(ps, f, r)
}

///|
pub fn WarcDate::parse_cdxj_timestamp(
  raw_view : StringView,
) -> Result[WarcDate, HeaderError] {
  let r = raw_view.trim().to_owned()
  let _ = if r.length() != 14 { return Err(InvalidDate(r)) } else { () }
  let ps = parse_fields(r, [(0, 4), (4, 2), (6, 2), (8, 2), (10, 2), (12, 2)])
  let _ = if ps is Err(e) { return Err(e) } else { () }
  build_date(ps.unwrap(), None, r)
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
