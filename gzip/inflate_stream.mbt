///|
#derive(Eq, Debug)
pub(all) enum InflateStatus {
  NeedMoreInput
  OutputFull
  StreamEnd
  Failed(GzipError)
}

///|
#derive(Eq, Debug)
pub(all) struct InflateStep {
  consumed : Int32
  produced : Int32
  status : InflateStatus
}

///|
#derive(Eq)
priv enum InflatePhase {
  BH
  SH
  SB
  DH
  DC
  DS
  DL
  LE
  DD
  DE
  CM
  Dn
  Er
}

///|
struct InflateStream {
  mut bb : UInt64
  s : FixedArray[Int32]
  l : FixedArray[Int64]
  w : FixedArray[Byte]
  mut fin : Bool
  mut fx : Bool
  mut ph : InflatePhase
  h : FixedArray[Hf]
  all : FixedArray[Int32]
  hd : FixedArray[Byte]
  mut e : GzipError?
}

///|
pub fn InflateStream::new(
  max_output_bytes~ : Int64 = 67108864L,
) -> InflateStream {
  let st = {
    bb: 0UL,
    s: FixedArray::make(16, 0),
    l: FixedArray::make(2, 0L),
    w: FixedArray::make(32768, b'\x00'),
    fin: false,
    fx: true,
    ph: BH,
    h: [Hf::new(19, 7), Hf::new(288, 9), Hf::new(32, 8)],
    all: FixedArray::make(339, 0),
    hd: FixedArray::make(4, b'\x00'),
    e: None,
  }
  st.l[1] = max_output_bytes
  st
}

///|
pub fn InflateStream::reset(
  self : InflateStream,
  max_output_bytes? : Int64,
) -> Unit {
  self.bb = 0UL
  self.s.fill(0)
  self.l[0] = 0L
  self.l[1] = max_output_bytes.unwrap_or(self.l[1])
  self.fin = false
  self.fx = true
  self.ph = BH
  self.e = None
}

///|
pub fn InflateStream::total_out(self : InflateStream) -> Int64 {
  self.l[0]
}

///|
pub fn InflateStream::trailing_bytes_count(self : InflateStream) -> Int32 {
  let r = if self.ph == Dn { self.s[0] / 8 } else { 0 }
  r
}

///|
pub fn InflateStream::take_trailing_byte(self : InflateStream) -> Byte? {
  guard self.ph == Dn && self.s[0] >= 8 else { return None }
  let b = (self.bb & 0xffUL).to_int().to_byte()
  self.bb = self.bb >> 8
  self.s[0] = self.s[0] - 8
  Some(b)
}

///|
fn InflateStream::ag(self : InflateStream) -> Unit {
  let d = self.s[0] & 7
  self.bb = self.bb >> d
  self.s[0] = self.s[0] - d
}

///|
fn InflateStream::fl(self : InflateStream, s : BytesView, ip : Int32) -> Int32 {
  let mut p = ip
  while self.s[0] <= 56 && p < s.length() {
    self.bb = self.bb | (s[p].to_uint().to_uint64() << self.s[0])
    self.s[0] = self.s[0] + 8
    p = p + 1
  }
  p
}

///|
fn InflateStream::tk(self : InflateStream, n : Int32) -> Int32 {
  let v = (self.bb & ((1UL << n) - 1UL)).to_int()
  self.bb = self.bb >> n
  self.s[0] = self.s[0] - n
  v
}

///|
fn InflateStream::em(
  self : InflateStream,
  a : (FixedArray[Byte], Int32, Byte),
) -> Int32 {
  let (d, op, b) = a
  d[op] = b
  self.w[self.s[1]] = b
  self.s[1] = (self.s[1] + 1) & 0x7fff
  self.s[2] = if self.s[2] < 32768 { self.s[2] + 1 } else { self.s[2] }
  self.l[0] = self.l[0] + 1L
  op + 1
}

///|
fn InflateStream::fa(
  self : InflateStream,
  a : (GzipError, Int32, Int32),
) -> InflateStep {
  let (e, ip, op) = a
  self.e = Some(e)
  self.ph = Er
  { consumed: ip, produced: op, status: Failed(e), }
}

///|
fn InflateStream::bd(
  self : InflateStream,
  a : (String, Int32, Int32),
) -> InflateStep {
  let (m, ip, op) = a
  self.fa((InvalidDeflateStream(m), ip, op))
}

///|
fn InflateStream::lm(self : InflateStream, p : (Int32, Int32)) -> InflateStep {
  self.fa((LimitExceeded(lm_msg), p.0, p.1))
}

///|
fn InflateStream::ov(self : InflateStream, n : Int64) -> Bool {
  self.l[1] >= 0L && self.l[1] - self.l[0] < n
}

///|
fn nm(consumed : Int32, produced : Int32) -> InflateStep {
  { consumed, produced, status: NeedMoreInput, }
}

///|
fn of(consumed : Int32, produced : Int32) -> InflateStep {
  { consumed, produced, status: OutputFull, }
}

///|
fn InflateStream::pk(
  self : InflateStream,
  t : Hf,
) -> Result[(Int32, Int32), GzipError]? {
  let m1 = "cannot decode symbol from empty Huffman tree"
  guard t.n != 0 else { return Some(Err(InvalidDeflateStream(m1))) }
  let e = t.f[(self.bb & t.m.to_uint64()).to_int()]
  let l = e >> 16
  let _ = if e != 0 && self.s[0] >= l { return Some(Ok((e & 0xffff, l))) }
  let _ = if e != 0 { return None }
  let mut tmp = self.bb
  let mut c = 0
  let mut f = 0
  let mut i = 0
  for len in 1..<=t.l {
    guard len <= self.s[0] else { return None }
    let bit = (tmp & 1UL).to_int()
    tmp = tmp >> 1
    c = c | bit
    let n = t.c[len]
    let _ = if c - n < f { return Some(Ok((t.s[i + (c - f)], len))) }
    i = i + n
    f = (f + n) << 1
    c = c << 1
  }
  Some(Err(InvalidDeflateStream("invalid Huffman code in DEFLATE stream")))
}

///|
fn InflateStream::dc(self : InflateStream, t : Hf) -> Result[Int32, GzipError]? {
  match self.pk(t) {
    None => None
    Some(Err(e)) => Some(Err(e))
    Some(Ok((sym, len))) => {
      self.bb = self.bb >> len
      self.s[0] = self.s[0] - len
      Some(Ok(sym))
    }
  }
}

///|
fn InflateStream::fsh(self : InflateStream, a : (Int32, Int32)) -> InflateStep {
  let (ip, p) = a
  self.ag()
  let u = self.s[0] / 8
  let b = if u <= ip { u } else { ip }
  let fc = ip - b
  let _ = if b > 0 { self.s[0] = self.s[0] - b * 8 }
  let _ = if b > 0 { self.bb = self.bb & ((1UL << self.s[0]) - 1UL) }
  self.ph = Dn
  { consumed: fc, produced: p, status: StreamEnd, }
}

///|
pub fn InflateStream::step(
  self : InflateStream,
  s : BytesView,
  d : FixedArray[Byte],
  o : Int32,
  dl : Int32,
) -> InflateStep {
  guard o >= 0 && dl >= 0 && dl <= d.length() - o else {
    return self.bd(("invalid InflateStream destination slice", 0, 0))
  }
  let en = o + dl
  let mut ip = 0
  let mut op = o
  while true {
    match self.ph {
      Er => {
        let m = "InflateStream in errored state"
        return self.fa((self.e.unwrap_or(InvalidDeflateStream(m)), ip, op - o))
      }
      Dn => return { consumed: ip, produced: op - o, status: StreamEnd, }
      BH => {
        ip = self.fl(s, ip)
        guard self.s[0] >= 3 else { return nm(ip, op - o) }
        self.fin = (self.bb & 1UL) != 0UL
        let bt = ((self.bb >> 1) & 3UL).to_int()
        self.bb = self.bb >> 3
        self.s[0] = self.s[0] - 3
        let _ = if bt == 0 { self.ag() }
        let _ = if bt == 0 { self.s[3] = 0 }
        let _ = if bt == 0 { self.ph = SH }
        let _ = if bt == 1 { self.fx = true }
        let _ = if bt == 1 { self.ph = DL }
        let _ = if bt == 2 { self.fx = false }
        let _ = if bt == 2 { self.ph = DH }
        let _ = if bt > 2 {
          return self.bd(("reserved DEFLATE block type 3", ip, op - o))
        }
      }
      SH => {
        while self.s[3] < 4 {
          ip = self.fl(s, ip)
          guard self.s[0] >= 8 else { return nm(ip, op - o) }
          self.hd[self.s[3]] = (self.bb & 0xffUL).to_int().to_byte()
          self.bb = self.bb >> 8
          self.s[0] = self.s[0] - 8
          self.s[3] = self.s[3] + 1
        }
        let len = self.hd[0].to_int() | (self.hd[1].to_int() << 8)
        let nlen = self.hd[2].to_int() | (self.hd[3].to_int() << 8)
        let m = "stored block LEN/NLEN mismatch"
        guard (len ^ 0xffff) == nlen else { return self.bd((m, ip, op - o)) }
        self.s[4] = len
        self.ph = if len == 0 { BH } else { SB }
        guard len != 0 || !self.fin else { return self.fsh((ip, op - o)) }
      }
      SB => {
        while self.s[4] > 0 {
          guard op < en else { return of(ip, op - o) }
          guard !self.ov(1) else { return self.lm((ip, op - o)) }
          ip = self.fl(s, ip)
          guard self.s[0] >= 8 else { return nm(ip, op - o) }
          let b = (self.bb & 0xffUL).to_int().to_byte()
          self.bb = self.bb >> 8
          self.s[0] = self.s[0] - 8
          op = self.em((d, op, b))
          self.s[4] = self.s[4] - 1
        }
        guard !self.fin else { return self.fsh((ip, op - o)) }
        self.ph = BH
      }
      DH => {
        ip = self.fl(s, ip)
        guard self.s[0] >= 14 else { return nm(ip, op - o) }
        let hlit = (self.bb & 0x1fUL).to_int() + 257
        let hdist = ((self.bb >> 5) & 0x1fUL).to_int() + 1
        let hclen = ((self.bb >> 10) & 0xfUL).to_int() + 4
        self.bb = self.bb >> 14
        self.s[0] = self.s[0] - 14
        guard hlit <= 286 && hdist <= 30 else {
          return self.bd(("invalid dynamic Huffman symbol counts", ip, op - o))
        }
        self.all.fill(0, start=320, end=339)
        self.s[5] = hlit
        self.s[6] = hdist
        self.s[7] = hclen
        self.s[8] = 0
        self.ph = DC
      }
      DC => {
        while self.s[8] < self.s[7] {
          ip = self.fl(s, ip)
          guard self.s[0] >= 3 else { return nm(ip, op - o) }
          let v = (self.bb & 7UL).to_int()
          self.bb = self.bb >> 3
          self.s[0] = self.s[0] - 3
          self.all[320 + co[self.s[8]]] = v
          self.s[8] = self.s[8] + 1
        }
        bh(self.all[320:339], self.h[0], 0) catch {
          e => return self.fa((gz_err(e), ip, op - o))
        }
        self.s[8] = 0
        self.s[9] = 0
        self.ph = DS
      }
      DS => {
        let total = self.s[5] + self.s[6]
        while self.s[8] < total {
          ip = self.fl(s, ip)
          if self.s[9] != 0 {
            let sym = self.s[9]
            let eb = if sym == 16 { 2 } else if sym == 17 { 3 } else { 7 }
            let base = if sym == 18 { 11 } else { 3 }
            let rl = if sym == 16 { self.all[self.s[8] - 1] } else { 0 }
            guard self.s[0] >= eb else { return nm(ip, op - o) }
            let ex = self.tk(eb)
            self.s[9] = 0
            let rc = base + ex
            let m = "dynamic Huffman code lengths overflow table"
            guard self.s[8] + rc <= total else {
              return self.bd((m, ip, op - o))
            }
            for _ in 0..<rc {
              self.all[self.s[8]] = rl
              self.s[8] = self.s[8] + 1
            }
          } else {
            match self.dc(self.h[0]) {
              None => return nm(ip, op - o)
              Some(Err(e)) => return self.fa((e, ip, op - o))
              Some(Ok(sym)) =>
                if sym < 16 {
                  self.all[self.s[8]] = sym
                  self.s[8] = self.s[8] + 1
                } else {
                  let m = "code length repeat 16 at index 0"
                  guard !(sym == 16 && self.s[8] == 0) else {
                    return self.bd((m, ip, op - o))
                  }
                  self.s[9] = sym
                }
            }
          }
        }
        guard self.all[256] != 0 else {
          return self.bd(("missing end-of-block symbol 256", ip, op - o))
        }
        bh(self.all[0:self.s[5]], self.h[1], 2) catch {
          e => return self.fa((gz_err(e), ip, op - o))
        }
        bh(self.all[self.s[5]:self.s[5] + self.s[6]], self.h[2], 3) catch {
          e => return self.fa((gz_err(e), ip, op - o))
        }
        self.ph = DL
      }
      DL => {
        let lt = if self.fx { ft.0 } else { self.h[1] }
        ip = self.fl(s, ip)
        if op >= en {
          let r = self.pk(lt)
          if r is Some(Ok((256, clen))) {
            self.bb = self.bb >> clen
            self.s[0] = self.s[0] - clen
            guard !self.fin else { return self.fsh((ip, op - o)) }
            self.ph = BH
            continue
          }
          let _ = if r is Some(Err(e)) { return self.fa((e, ip, op - o)) }
          return if op == o { nm(ip, 0) } else { of(ip, op - o) }
        }
        match self.dc(lt) {
          None => return nm(ip, op - o)
          Some(Err(e)) => return self.fa((e, ip, op - o))
          Some(Ok(sym)) =>
            if sym < 256 {
              guard !self.ov(1) else { return self.lm((ip, op - o)) }
              op = self.em((d, op, sym.to_byte()))
            } else if sym == 256 {
              guard !self.fin else { return self.fsh((ip, op - o)) }
              self.ph = BH
            } else {
              let li = sym - 257
              let m = "invalid literal/length symbol \{sym.to_string()}"
              guard li >= 0 && li < 29 else {
                return self.fa((InvalidDeflateStream(m), ip, op - o))
              }
              self.s[10] = li
              self.ph = LE
            }
        }
      }
      LE => {
        let eb = le[self.s[10]]
        self.s[11] = lb[self.s[10]]
        let _ = if eb > 0 { ip = self.fl(s, ip) }
        let _ = if eb > 0 && self.s[0] < eb { return nm(ip, op - o) }
        let _ = if eb > 0 { self.s[11] = self.s[11] + self.tk(eb) }
        self.ph = DD
      }
      DD => {
        let dt = if self.fx { ft.1 } else { self.h[2] }
        ip = self.fl(s, ip)
        match self.dc(dt) {
          None => return nm(ip, op - o)
          Some(Err(e)) => return self.fa((e, ip, op - o))
          Some(Ok(ds)) => {
            let m = "invalid distance symbol \{ds.to_string()}"
            guard ds >= 0 && ds < 30 else {
              return self.fa((InvalidDeflateStream(m), ip, op - o))
            }
            self.s[12] = ds
            self.ph = DE
          }
        }
      }
      DE => {
        let eb = de[self.s[12]]
        let mut ex = 0
        let _ = if eb > 0 { ip = self.fl(s, ip) }
        let _ = if eb > 0 && self.s[0] < eb { return nm(ip, op - o) }
        let _ = if eb > 0 { ex = self.tk(eb) }
        let dist = db[self.s[12]] + ex
        let m = "DEFLATE match distance exceeds output history"
        guard dist > 0 && dist <= self.s[2] else {
          return self.fa((InvalidDeflateStream(m), ip, op - o))
        }
        self.s[14] = dist
        self.s[13] = self.s[11]
        self.ph = CM
      }
      CM => {
        guard self.s[13] == 0 || op < en else { return of(ip, op - o) }
        guard !self.ov(self.s[13].to_int64()) else {
          return self.lm((ip, op - o))
        }
        let ao = en - op
        let sn = if self.s[13] < ao { self.s[13] } else { ao }
        let w = self.w
        let mut wp = self.s[1]
        let dist = self.s[14]
        for _ in 0..<sn {
          let b = w[(wp - dist) & 0x7fff]
          d[op] = b
          op = op + 1
          w[wp] = b
          wp = (wp + 1) & 0x7fff
        }
        self.s[1] = wp
        let nx = self.s[2] + sn
        self.s[2] = if nx > 32768 { 32768 } else { nx }
        self.l[0] = self.l[0] + sn.to_int64()
        self.s[13] = self.s[13] - sn
        guard self.s[13] <= 0 else { return of(ip, op - o) }
        self.ph = DL
      }
    }
  }
  { consumed: ip, produced: op - o, status: NeedMoreInput, }
}
