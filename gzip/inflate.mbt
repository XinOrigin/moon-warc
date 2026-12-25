///|
#derive(Eq, Debug)
pub(all) enum GzipError {
  InvalidHeader(String)
  InvalidDeflateStream(String)
  UnexpectedEof(String)
  ChecksumMismatch(String)
  SizeMismatch(String)
  LimitExceeded(String)
}

///|
priv suberror Gz {
  GzInv(String)
  GzEof(String)
  GzLim(String)
}

///|
fn gz_err(e : Gz) -> GzipError {
  match e {
    GzInv(s) => InvalidDeflateStream(s)
    GzEof(s) => UnexpectedEof(s)
    GzLim(s) => LimitExceeded(s)
  }
}

///|
let lm_msg : String = "decompressed stream exceeds max_output_bytes limit"

///|
priv struct Bt {
  d : BytesView
  mut p : Int32
  mut b : UInt32
  mut c : Int32
}

///|
fn Bt::bits(self : Bt, n : Int32) -> Int32 raise Gz {
  guard n != 0 else { return 0 }
  let m = "unexpected EOF inside DEFLATE bitstream"
  while self.c < n {
    guard self.p < self.d.length() else { raise GzEof(m) }
    self.b = self.b | (self.d[self.p].to_uint() << self.c)
    self.p = self.p + 1
    self.c = self.c + 8
  }
  let v = (self.b & ((1U << n) - 1U)).reinterpret_as_int()
  self.b = self.b >> n
  self.c = self.c - n
  v
}

///|
priv struct Sk {
  mut a : FixedArray[Byte]
  mut n : Int32
}

///|
fn Sk::new(c : Int32) -> Sk {
  let cap = if c < 256 { 256 } else { c }
  { a: FixedArray::make(cap, b'\x00'), n: 0, }
}

///|
fn Sk::g(self : Sk, x : Int32) -> Unit raise Gz {
  guard x > 0 && x > self.a.length() - self.n else { return }
  let m = "decompressed DEFLATE stream exceeds 2 GiB buffer limit"
  guard x <= 2147483647 - self.n else { raise GzLim(m) }
  let need = self.n + x
  let bl = self.a.length()
  let dbl = if bl > 1073741823 { 2147483647 } else { bl * 2 }
  let cap = if dbl < need { need } else { dbl }
  let nx = FixedArray::make(cap, b'\x00')
  self.a.blit_to(nx, len=self.n)
  self.a = nx
}

///|
fn Bt::rb(self : Bt, n : Int32, out : Sk, mo : Int32) -> Unit raise Gz {
  let bf = self.c / 8
  self.p = self.p - bf
  self.b = 0U
  self.c = 0
  let m1 = "truncated DEFLATE stored block"
  guard self.d.length() - self.p >= n else { raise GzEof(m1) }
  guard mo < 0 || mo - out.n >= n else { raise GzLim(lm_msg) }
  out.g(n)
  let dst = out.n
  out.a.blit_from_bytesview(dst, self.d[self.p:self.p + n])
  out.n = dst + n
  self.p = self.p + n
}

///|
priv struct Hf {
  c : FixedArray[Int32]
  s : FixedArray[Int32]
  f : FixedArray[Int32]
  b : Int32
  m : UInt32
  mut n : Int32
  mut l : Int32
}

///|
let mh : Int32 = 15

///|
fn Hf::new(ms : Int32, fb : Int32) -> Hf {
  let fs = 1 << fb
  {
    c: FixedArray::make(16, 0),
    s: FixedArray::make(ms, 0),
    f: FixedArray::make(fs, 0),
    b: fb,
    m: (fs - 1).reinterpret_as_uint(),
    n: 0,
    l: 0,
  }
}

///|
let bh_of : FixedArray[Int32] = FixedArray::make(16, 0)

///|
let bh_bc : FixedArray[Int32] = FixedArray::make(16, 0)

///|
fn bh(ls : ArrayView[Int32], t : Hf, mode : Int32) -> Unit raise Gz {
  let counts = t.c
  counts.fill(0)
  bh_of.fill(0)
  bh_bc.fill(0)
  t.n = 0
  t.l = 0
  let mut total = 0
  let mut max_len = 0
  for i in 0..<ls.length() {
    let l = ls[i]
    guard l >= 0 && l <= mh else { raise GzInv("invalid Huffman code length") }
    let _ = if l > 0 { counts[l] = counts[l] + 1 }
    let _ = if l > 0 { total = total + 1 }
    let _ = if l > 0 { max_len = if l > max_len { l } else { max_len } }
  }
  guard total != 0 || (mode & 1) != 0 else {
    raise GzInv("empty Huffman code tree")
  }
  let _ = if total == 0 { t.f.fill(0) }
  let _ = if total == 0 { return }
  let mut left = 1
  for len in 1..<=mh {
    left = (left << 1) - counts[len]
    guard left >= 0 else { raise GzInv("oversubscribed Huffman code tree") }
  }
  let ok = left == 0 || ((mode & 2) != 0 && total == 1 && counts[1] == 1)
  guard ok else { raise GzInv("incomplete Huffman code tree") }
  t.n = total
  t.l = max_len
  let mut c = 0
  for len in 1..<mh {
    bh_of[len + 1] = bh_of[len] + counts[len]
    c = (c + counts[len]) << 1
    bh_bc[len + 1] = c
  }
  let syms = t.s
  let fast = t.f
  let fs = fast.length()
  fast.fill(0)
  let fb = t.b
  for sym in 0..<ls.length() {
    let l = ls[sym]
    guard l != 0 else { continue }
    syms[bh_of[l]] = sym
    bh_of[l] = bh_of[l] + 1
    guard l <= fb else { continue }
    let mc = bh_bc[l]
    bh_bc[l] = mc + 1
    let rev = rv(mc, l)
    let entry = (l << 16) | sym
    let step = 1 << l
    let mut slot = rev
    while slot < fs {
      fast[slot] = entry
      slot = slot + step
    }
  }
}

///|
fn dh(br : Bt, t : Hf) -> Int32 raise Gz {
  let m = "cannot decode symbol from empty Huffman tree"
  guard t.n != 0 else { raise GzInv(m) }
  while br.c <= 23 && br.p < br.d.length() {
    br.b = br.b | (br.d[br.p].to_uint() << br.c)
    br.p = br.p + 1
    br.c = br.c + 8
  }
  let e = t.f[(br.b & t.m).reinterpret_as_int()]
  let l = e >> 16
  let ok = e != 0 && br.c >= l
  let _ = if ok { br.b = br.b >> l }
  let _ = if ok { br.c = br.c - l }
  let _ = if ok { return e & 0xffff }
  let mut c = 0
  let mut f = 0
  let mut i = 0
  for len in 1..<=t.l {
    c = c | br.bits(1)
    let n = t.c[len]
    guard c - n >= f else { return t.s[i + (c - f)] }
    i = i + n
    f = (f + n) << 1
    c = c << 1
  }
  raise GzInv("invalid Huffman code in DEFLATE stream")
}

///|
fn bft() -> (Hf, Hf) {
  let ll = FixedArray::make(288, 8)
  ll.fill(9, start=144, end=256)
  ll.fill(7, start=256, end=280)
  let dl = FixedArray::make(32, 5)
  let lt = Hf::new(288, 9)
  let _ = bh(ll[:], lt, 2) catch { _ => abort("fixed lit table build failed") }
  let dt = Hf::new(32, 8)
  let _ = bh(dl[:], dt, 2) catch { _ => abort("fixed dist table build failed") }
  (lt, dt)
}

///|
let ft : (Hf, Hf) = bft()

///|
let lb : FixedArray[Int32] = [
  3, 4, 5, 6, 7, 8, 9, 10, 11, 13, 15, 17, 19, 23, 27, 31, 35, 43, 51, 59, 67, 83,
  99, 115, 131, 163, 195, 227, 258,
]

///|
let le : FixedArray[Int32] = [
  0, 0, 0, 0, 0, 0, 0, 0, 1, 1, 1, 1, 2, 2, 2, 2, 3, 3, 3, 3, 4, 4, 4, 4, 5, 5, 5,
  5, 0,
]

///|
let db : FixedArray[Int32] = [
  1, 2, 3, 4, 5, 7, 9, 13, 17, 25, 33, 49, 65, 97, 129, 193, 257, 385, 513, 769,
  1025, 1537, 2049, 3073, 4097, 6145, 8193, 12289, 16385, 24577,
]

///|
let de : FixedArray[Int32] = [
  0, 0, 0, 0, 1, 1, 2, 2, 3, 3, 4, 4, 5, 5, 6, 6, 7, 7, 8, 8, 9, 9, 10, 10, 11, 11,
  12, 12, 13, 13,
]

///|
let co : FixedArray[Int32] = [
  16, 17, 18, 0, 8, 7, 9, 6, 10, 5, 11, 4, 12, 3, 13, 2, 14, 1, 15,
]

///|
priv struct Sc {
  c : Hf
  l : Hf
  d : Hf
  a : FixedArray[FixedArray[Int32]]
  k : Sk
}

///|
fn Sc::new() -> Sc {
  {
    c: Hf::new(19, 7),
    l: Hf::new(288, 9),
    d: Hf::new(32, 8),
    a: FixedArray::makei(2, fn(i) { FixedArray::make([19, 320][i], 0) }),
    k: Sk::new(4096),
  }
}

///|
fn rd(br : Bt, sc : Sc) -> Unit raise Gz {
  let v = br.bits(14)
  let hlit = (v & 0x1f) + 257
  let hdist = ((v >> 5) & 0x1f) + 1
  let hclen = ((v >> 10) & 0xf) + 4
  let m = "invalid dynamic Huffman symbol counts"
  guard hlit <= 286 && hdist <= 30 else { raise GzInv(m) }
  let cll = sc.a[0]
  cll.fill(0)
  for i in 0..<hclen {
    cll[co[i]] = br.bits(3)
  }
  bh(cll[:], sc.c, 0)
  let alll = sc.a[1]
  let mut idx = 0
  while idx < hlit + hdist {
    let sym = dh(br, sc.c)
    if sym < 16 {
      alll[idx] = sym
      idx = idx + 1
    } else {
      let mut rep_len = 0
      let rep_cnt = if sym == 16 {
        guard idx != 0 else { raise GzInv("code length repeat 16 at index 0") }
        rep_len = alll[idx - 1]
        3 + br.bits(2)
      } else if sym == 17 {
        3 + br.bits(3)
      } else {
        11 + br.bits(7)
      }
      let m = "dynamic Huffman code lengths overflow table"
      guard idx + rep_cnt <= hlit + hdist else { raise GzInv(m) }
      for _ in 0..<rep_cnt {
        alll[idx] = rep_len
        idx = idx + 1
      }
    }
  }
  guard alll[256] != 0 else { raise GzInv("missing end-of-block symbol 256") }
  bh(alll[0:hlit], sc.l, 2)
  bh(alll[hlit:hlit + hdist], sc.d, 3)
}

///|
fn ibk(br : Bt, lt : Hf, dt : Hf, out : Sk, mo : Int32) -> Unit raise Gz {
  while true {
    let sym = dh(br, lt)
    if sym < 256 {
      guard mo < 0 || mo - out.n >= 1 else { raise GzLim(lm_msg) }
      out.g(1)
      out.a[out.n] = sym.to_byte()
      out.n = out.n + 1
    } else if sym == 256 {
      return
    } else {
      let li = sym - 257
      guard li >= 0 && li < 29 else {
        raise GzInv("invalid literal/length symbol \{sym.to_string()}")
      }
      let ml = lb[li] + br.bits(le[li])
      let ds = dh(br, dt)
      guard ds < 30 else {
        raise GzInv("invalid distance symbol \{ds.to_string()}")
      }
      let dist = db[ds] + br.bits(de[ds])
      guard dist > 0 && dist <= out.n else {
        raise GzInv("DEFLATE match distance exceeds output history")
      }
      guard mo < 0 || mo - out.n >= ml else { raise GzLim(lm_msg) }
      out.g(ml)
      let dst = out.n
      let src = dst - dist
      if dist >= ml {
        FixedArray::unsafe_blit(out.a, dst, out.a, src, ml)
      } else {
        for i in 0..<ml {
          out.a[dst + i] = out.a[src + i]
        }
      }
      out.n = dst + ml
    }
  }
}

///|
fn ii(
  data : BytesView,
  start : Int32,
  mo : Int32,
  sc : Sc,
) -> (Bytes, Int32) raise Gz {
  let m = "invalid DEFLATE start offset \{start.to_string()} for buffer length \{data.length().to_string()}"
  guard start >= 0 && start <= data.length() else { raise GzInv(m) }
  let br : Bt = { d: data, p: start, b: 0U, c: 0, }
  sc.k.n = 0
  let out = sc.k
  let rem = data.length() - start
  let est = if rem > 32768 { 65536 } else { rem * 2 }
  let target = if mo >= 0 && est > mo { mo } else { est }
  out.g(target)
  let mut bfinal = 0
  while bfinal == 0 {
    bfinal = br.bits(1)
    let btype = br.bits(2)
    if btype == 0 {
      let drop = br.c % 8
      br.b = br.b >> drop
      br.c = br.c - drop
      let len = br.bits(16)
      let nlen = br.bits(16)
      let m = "stored block LEN/NLEN mismatch"
      guard (len ^ 0xffff) == nlen else { raise GzInv(m) }
      br.rb(len, out, mo)
    } else if btype == 1 {
      let (lt, dt) = ft
      ibk(br, lt, dt, out, mo)
    } else if btype == 2 {
      rd(br, sc)
      ibk(br, sc.l, sc.d, out, mo)
    } else {
      raise GzInv("reserved DEFLATE block type 3")
    }
  }
  let drop = br.c % 8
  br.b = br.b >> drop
  br.c = br.c - drop
  let ep = br.p - br.c / 8
  (Bytes::from_array(out.a.exact_view(start=0, end=out.n)), ep)
}

///|
fn isc(
  data : BytesView,
  start : Int32,
  mo : Int32,
  sc : Sc,
) -> Result[(Bytes, Int32), GzipError] {
  Ok(ii(data, start, mo, sc)) catch {
    e => Err(gz_err(e))
  }
}

///|
pub fn inflate_raw(
  data : BytesView,
  start~ : Int32 = 0,
  max_output_bytes~ : Int32 = 67108864,
) -> Result[(Bytes, Int32), GzipError] {
  isc(data, start, max_output_bytes, Sc::new())
}
