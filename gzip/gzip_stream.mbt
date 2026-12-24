///|
#derive(Eq, Debug)
pub(all) enum GzipStreamStatus {
  NeedMoreInput
  OutputFull
  MemberEnd(Int64, Int64, UInt32)
  Failed(GzipError)
}

///|
#derive(Eq, Debug)
pub(all) struct GzipStreamStep {
  consumed : Int32
  produced : Int32
  status : GzipStreamStatus
}

///|
#derive(Eq)
priv enum GzipPhase {
  I
  HF
  HX
  HE
  HS
  HC
  D
  T
  E
}

///|
struct GzipMemberStream {
  i : InflateStream
  hs : FixedArray[Crc32Hasher]
  mut ph : GzipPhase
  b : FixedArray[Byte]
  s : FixedArray[Int32]
  l : FixedArray[Int64]
  mut e : GzipError?
}

///|
pub fn GzipMemberStream::new(
  base_offset~ : Int64 = 0L,
  max_member_output_bytes~ : Int64 = 67108864L,
  max_compressed_bytes~ : Int64 = -1L,
) -> GzipMemberStream {
  let st = {
    i: InflateStream::new(max_output_bytes=max_member_output_bytes),
    hs: [Crc32Hasher::new(), Crc32Hasher::new()],
    ph: I,
    b: FixedArray::make(10, b'\x00'),
    s: FixedArray::make(4, 0),
    l: FixedArray::make(7, 0L),
    e: None,
  }
  st.l.fill(base_offset, end=3)
  st.l[5] = max_member_output_bytes
  st.l[6] = max_compressed_bytes
  st
}

///|
pub fn GzipMemberStream::is_idle(self : GzipMemberStream) -> Bool {
  self.ph == I
}

///|
pub fn GzipMemberStream::bytes_consumed(self : GzipMemberStream) -> Int64 {
  self.l[1] - self.l[0]
}

///|
pub fn GzipMemberStream::current_member_offset(
  self : GzipMemberStream,
) -> Int64 {
  self.l[2]
}

///|
pub fn GzipMemberStream::current_member_bytes(self : GzipMemberStream) -> Int64 {
  self.l[3]
}

///|
pub fn GzipMemberStream::reset(
  self : GzipMemberStream,
  base_offset~ : Int64 = 0L,
  max_member_output_bytes? : Int64,
  max_compressed_bytes? : Int64,
) -> Unit {
  self.l[5] = max_member_output_bytes.unwrap_or(self.l[5])
  self.l[6] = max_compressed_bytes.unwrap_or(self.l[6])
  self.i.reset(max_output_bytes=self.l[5])
  self.hs[0].reset()
  self.hs[1].reset()
  self.ph = I
  self.s.fill(0)
  self.l.fill(base_offset, end=3)
  self.l.fill(0L, start=3, end=5)
  self.e = None
}

///|
fn GzipMemberStream::fa(
  self : GzipMemberStream,
  a : (GzipError, Int32, Int32),
) -> GzipStreamStep {
  let (err, consumed, produced) = a
  self.e = Some(err)
  self.ph = E
  { consumed, produced, status: Failed(err), }
}

///|
fn GzipMemberStream::bd(
  self : GzipMemberStream,
  msg : String,
  p : (Int32, Int32),
) -> GzipStreamStep {
  self.fa((InvalidHeader(msg), p.0, p.1))
}

///|
fn gnm(consumed : Int32, produced : Int32) -> GzipStreamStep {
  { consumed, produced, status: NeedMoreInput, }
}

///|
fn gof(consumed : Int32, produced : Int32) -> GzipStreamStep {
  { consumed, produced, status: OutputFull, }
}

///|
fn GzipMemberStream::ov(self : GzipMemberStream) -> Bool {
  self.l[6] >= 0L && self.l[3] > self.l[6]
}

///|
fn GzipMemberStream::ot(self : GzipMemberStream, p : Int32) -> Bool {
  let n = if p >= 8 { 0L } else { 8L - p.to_int64() }
  self.l[6] >= 0L && (self.l[6] < n || self.l[3] > self.l[6] - n)
}

///|
fn GzipMemberStream::ce(
  self : GzipMemberStream,
  p : (Int32, Int32),
) -> GzipStreamStep {
  let msg = "incomplete RFC 1952 Gzip member (\{self.l[3].to_string()} bytes) exceeds compressed member limit (\{self.l[6].to_string()})"
  self.fa((LimitExceeded(msg), p.0, p.1))
}

///|
fn GzipMemberStream::ah(self : GzipMemberStream, stage : Int32) -> Unit {
  if stage <= 0 && (self.s[1] & 0x04) != 0 {
    self.s[0] = 0
    self.ph = HX
  } else if stage <= 1 && (self.s[1] & 0x08) != 0 {
    self.s[3] = 2
    self.ph = HS
  } else if stage <= 2 && (self.s[1] & 0x10) != 0 {
    self.s[3] = 3
    self.ph = HS
  } else if (self.s[1] & 0x02) != 0 {
    self.s[0] = 0
    self.ph = HC
  } else {
    self.sd()
  }
}

///|
fn GzipMemberStream::sd(self : GzipMemberStream) -> Unit {
  self.i.reset(max_output_bytes=self.l[5])
  self.hs[0].reset()
  self.l[4] = 0L
  self.ph = D
}

///|
fn GzipMemberStream::hb(
  self : GzipMemberStream,
  s : BytesView,
  ip : Int32,
  n : Int32,
  hcrc : Bool,
) -> Int32 {
  let mut p = ip
  while self.s[0] < n && p < s.length() {
    let b = s[p]
    p = p + 1
    self.l[1] = self.l[1] + 1L
    self.l[3] = self.l[3] + 1L
    self.b[self.s[0]] = b
    let _ = if hcrc { self.hs[1].update_byte(b) }
    self.s[0] = self.s[0] + 1
  }
  p
}

///|
fn r4(buf : FixedArray[Byte], o : Int32) -> UInt32 {
  buf[o].to_uint() |
  (buf[o + 1].to_uint() << 8) |
  (buf[o + 2].to_uint() << 16) |
  (buf[o + 3].to_uint() << 24)
}

///|
pub fn GzipMemberStream::step(
  self : GzipMemberStream,
  s : BytesView,
  d : FixedArray[Byte],
  o : Int32,
  dl : Int32,
) -> GzipStreamStep {
  guard o >= 0 && dl >= 0 && dl <= d.length() - o else {
    return self.bd("invalid GzipMemberStream destination slice", (0, 0))
  }
  let sl = s.length()
  let mut ip = 0
  let mut op = o
  let en = o + dl
  while true {
    match self.ph {
      E => {
        let m = "GzipMemberStream in errored state"
        return self.fa((self.e.unwrap_or(InvalidHeader(m)), ip, op - o))
      }
      I => {
        guard ip < sl else { return gnm(ip, op - o) }
        self.l[2] = self.l[1]
        self.l.fill(0L, start=3, end=5)
        self.s.fill(0, end=2)
        self.hs[1].reset()
        self.ph = HF
      }
      HF => {
        if self.l[6] >= 0L && self.l[6] < 10L && sl.to_int64() > self.l[6] {
          return self.ce((ip, op - o))
        }
        ip = self.hb(s, ip, 10, true)
        guard self.s[0] == 10 else {
          guard !self.ov() else { return self.ce((ip, op - o)) }
          return gnm(ip, op - o)
        }
        let m = "invalid gzip magic bytes at offset \{self.l[2].to_string()}"
        let _ = if self.b[0] != b'\x1f' || self.b[1] != b'\x8b' {
          return self.bd(m, (ip, op - o))
        }
        let m = "unsupported gzip compression method \{self.b[2].to_int().to_string()}"
        let _ = if self.b[2] != b'\x08' { return self.bd(m, (ip, op - o)) }
        let flg = self.b[3].to_int()
        let _ = if (flg & 0xe0) != 0 {
          return self.bd("reserved gzip header flags set", (ip, op - o))
        }
        self.s[1] = flg
        guard !self.ov() else { return self.ce((ip, op - o)) }
        guard !self.ot(0) else { return self.ce((ip, op - o)) }
        self.ah(0)
      }
      HX => {
        ip = self.hb(s, ip, 2, (self.s[1] & 0x02) != 0)
        guard self.s[0] == 2 else {
          guard !self.ov() else { return self.ce((ip, op - o)) }
          return gnm(ip, op - o)
        }
        let xlen = self.b[0].to_int() | (self.b[1].to_int() << 8)
        self.s[2] = xlen
        guard !self.ov() else { return self.ce((ip, op - o)) }
        let _ = if xlen == 0 { self.ah(1) } else { self.ph = HE }
      }
      HE => {
        while self.s[2] > 0 {
          guard ip < sl else { return gnm(ip, op - o) }
          let avail = sl - ip
          let take = if self.s[2] < avail { self.s[2] } else { avail }
          let _ = if (self.s[1] & 0x02) != 0 {
            self.hs[1].update(s[ip:ip + take])
          }
          ip = ip + take
          self.l[1] = self.l[1] + take.to_int64()
          self.l[3] = self.l[3] + take.to_int64()
          self.s[2] = self.s[2] - take
          guard !self.ov() else { return self.ce((ip, op - o)) }
        }
        self.ah(1)
      }
      HS => {
        let mut done = false
        while ip < sl {
          let b = s[ip]
          ip = ip + 1
          self.l[1] = self.l[1] + 1L
          self.l[3] = self.l[3] + 1L
          let _ = if (self.s[1] & 0x02) != 0 { self.hs[1].update_byte(b) }
          let _ = if b == b'\x00' { done = true }
          let _ = if b == b'\x00' { break }
          guard !self.ov() else { return self.ce((ip, op - o)) }
        }
        guard !self.ov() else { return self.ce((ip, op - o)) }
        guard done else { return gnm(ip, op - o) }
        self.ah(self.s[3])
      }
      HC => {
        ip = self.hb(s, ip, 2, false)
        guard self.s[0] == 2 else {
          guard !self.ov() else { return self.ce((ip, op - o)) }
          return gnm(ip, op - o)
        }
        let expected = self.b[0].to_int() | (self.b[1].to_int() << 8)
        let actual = (self.hs[1].finalize() & 0xffffU).reinterpret_as_int()
        let m = "gzip header FHCRC16 mismatch"
        let _ = if expected != actual {
          return self.fa((ChecksumMismatch(m), ip, op - o))
        }
        guard !self.ov() else { return self.ce((ip, op - o)) }
        self.sd()
      }
      D => {
        guard !self.ov() else { return self.ce((ip, op - o)) }
        let mut step_end = sl
        let allowed = if self.l[6] < 0L {
          2147483647L
        } else {
          self.l[6] - self.l[3] + 1L
        }
        let avail = (sl - ip).to_int64()
        let _ = if allowed < avail { step_end = ip + allowed.to_int() }
        let res = self.i.step(s[ip:step_end], d, op, en - op)
        ip = ip + res.consumed
        self.l[1] = self.l[1] + res.consumed.to_int64()
        self.l[3] = self.l[3] + res.consumed.to_int64()
        let _ = if res.produced > 0 {
          self.hs[0].update_fixed_array(d, op, res.produced)
        }
        let _ = if res.produced > 0 { op = op + res.produced }
        let _ = if res.produced > 0 {
          self.l[4] = self.l[4] + res.produced.to_int64()
        }
        guard !self.ov() else { return self.ce((ip, op - o)) }
        match res.status {
          Failed(e) => return self.fa((e, ip, op - o))
          NeedMoreInput => return gnm(ip, op - o)
          OutputFull => return gof(ip, op - o)
          StreamEnd => {
            let tr = self.i.trailing_bytes_count()
            guard !self.ot(tr) else { return self.ce((ip, op - o)) }
            self.s[0] = 0
            self.ph = T
          }
        }
      }
      T => {
        while self.s[0] < 8 {
          let b = match self.i.take_trailing_byte() {
            Some(b) => b
            None => {
              guard ip < sl else {
                guard !self.ov() else { return self.ce((ip, op - o)) }
                return gnm(ip, op - o)
              }
              let b = s[ip]
              ip = ip + 1
              self.l[1] = self.l[1] + 1L
              self.l[3] = self.l[3] + 1L
              b
            }
          }
          self.b[self.s[0]] = b
          self.s[0] = self.s[0] + 1
          guard !self.ov() else { return self.ce((ip, op - o)) }
        }
        guard !self.ov() else { return self.ce((ip, op - o)) }
        let expected_crc = r4(self.b, 0)
        let expected_isize = r4(self.b, 4)
        let actual_crc = self.hs[0].finalize()
        let m = "gzip member CRC-32 mismatch at offset \{self.l[2].to_string()}"
        let _ = if actual_crc != expected_crc {
          return self.fa((ChecksumMismatch(m), ip, op - o))
        }
        let actual_isize = self.l[4].to_uint()
        let m = "gzip member ISIZE mismatch at offset \{self.l[2].to_string()}"
        let _ = if actual_isize != expected_isize {
          return self.fa((SizeMismatch(m), ip, op - o))
        }
        let member_offset = self.l[2]
        let member_len = self.l[3]
        self.ph = I
        self.l[2] = self.l[1]
        self.l[3] = 0L
        self.l[4] = 0L
        return {
          consumed: ip,
          produced: op - o,
          status: MemberEnd(member_offset, member_len, actual_crc),
        }
      }
    }
  }
  { consumed: ip, produced: op - o, status: NeedMoreInput, }
}
