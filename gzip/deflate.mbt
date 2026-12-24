///|
priv struct BW {
  b : @buffer.Buffer
  mut v : UInt32
  mut c : Int32
}

///|
fn BW::new(capacity~ : Int32 = 256) -> BW {
  { b: @buffer.Buffer(capacity~), v: 0U, c: 0, }
}

///|
fn BW::p(self : BW, val : Int32, n : Int32) -> Unit {
  self.v = self.v | (val.reinterpret_as_uint() << self.c)
  self.c = self.c + n
  while self.c >= 8 {
    self.b.write_byte((self.v & 0xffU).to_byte())
    self.v = self.v >> 8
    self.c = self.c - 8
  }
}

///|
fn BW::fl(self : BW) -> Unit {
  let _ = if self.c > 0 {
    self.b.write_byte((self.v & 0xffU).to_byte())
    self.v = 0U
    self.c = 0
  }
}

///|
fn rv(code : Int32, n : Int32) -> Int32 {
  let mut r = 0
  let mut m = code
  for _ in 0..<n {
    r = (r << 1) | (m & 1)
    m = m >> 1
  }
  r
}

///|
let fll : FixedArray[Int32] = {
  let a = FixedArray::make(288, 8)
  a.fill(9, start=144, end=256)
  a.fill(7, start=256, end=280)
  a
}

///|
let flr : FixedArray[Int32] = FixedArray::makei(288, fn(sym) {
  let (base, n) = if sym <= 143 {
    (48 + sym, 8)
  } else if sym <= 255 {
    (400 + sym - 144, 9)
  } else if sym <= 279 {
    (sym - 256, 7)
  } else {
    (192 + sym - 280, 8)
  }
  rv(base, n)
})

///|
let fdr : FixedArray[Int32] = FixedArray::makei(32, fn(d) { rv(d, 5) })

///|
let fdl : FixedArray[Int32] = FixedArray::make(32, 5)

///|
let lpl : FixedArray[Int32] = {
  let ll = FixedArray::make(259, 0)
  for len in 3..<=257 {
    for idx in 0..<28 {
      let (b, e) = (lb[idx], le[idx])
      if len >= b && len < b + (1 << e) {
        ll[len] = (257 + idx) | ((len - b) << 9) | (e << 16)
        break
      }
    }
  }
  ll[258] = 285
  ll
}

///|
fn edist(d : Int32) -> Int32 {
  let mut i = 29
  for k in 0..<30 {
    let (b, e) = (db[k], de[k])
    if d >= b && d < b + (1 << e) {
      i = k
      break
    }
  }
  i | ((d - db[i]) << 5) | (de[i] << 19)
}

///|
fn ds(d : BytesView) -> Bytes {
  let n = d.length()
  let bw = BW::new(capacity=cap_i32(n.to_int64() + 16L))
  if n == 0 {
    bw.p(1, 1)
    bw.p(0, 2)
    bw.fl()
    bw.b.write_bytesview(b"\x00\x00\xff\xff"[:])
    return bw.b.to_bytes()
  }
  let mut p = 0
  while p < n {
    let r = n - p
    let bl = if r > 65535 { 65535 } else { r }
    bw.p(if bl >= r { 1 } else { 0 }, 1)
    bw.p(0, 2)
    bw.fl()
    let nl = bl ^ 0xffff
    bw.b.write_byte((bl & 0xff).to_byte())
    bw.b.write_byte(((bl >> 8) & 0xff).to_byte())
    bw.b.write_byte((nl & 0xff).to_byte())
    bw.b.write_byte(((nl >> 8) & 0xff).to_byte())
    bw.b.write_bytesview(d[p:p + bl])
    p = p + bl
  }
  bw.b.to_bytes()
}

///|
priv struct DS {
  a : FixedArray[FixedArray[Int32]]
  w : FixedArray[FixedArray[Int64]]
}

///|
let dsl : DS = {
  let sz = [
    32768, 4096, 4096, 4096, 286, 30, 286, 30, 286, 30, 320, 320, 320, 19, 19, 19,
    288, 576, 576, 16, 16,
  ]
  let iv = [-1, -1, 0, -1, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, -1, 0, 0, 0]
  {
    a: FixedArray::makei(sz.length(), fn(i) { FixedArray::make(sz[i], iv[i]) }),
    w: FixedArray::makei(2, fn(i) { FixedArray::make(288 + i * 288, 0L) }),
  }
}

///|
fn h3(d : BytesView, p : Int32, m : Int32) -> Int32 {
  ((d[p].to_int() * 251) ^ (d[p + 1].to_int() << 4) ^ d[p + 2].to_int()) & m
}

///|
fn lz(d : BytesView, lv : Int32, sc : DS) -> Int32 {
  let n = d.length()
  if n > sc.a[1].length() {
    let c = if n < 4096 { 4096 } else { n }
    sc.a[1] = FixedArray::make(c, -1)
    sc.a[2] = FixedArray::make(c, 0)
    sc.a[3] = FixedArray::make(c, -1)
  }
  let hs = if n < 2048 { 1024 } else if n < 16384 { 4096 } else { 32768 }
  let hm = hs - 1
  let (hd, pv, tl, td) = (sc.a[0], sc.a[1], sc.a[2], sc.a[3])
  let (lf, df) = (sc.a[4], sc.a[5])
  hd.fill(-1, start=0, end=hs)
  lf.fill(0)
  df.fill(0)
  let mc = if lv >= 6 { 64 } else { 16 }
  let mut tc = 0
  let mut p = 0
  while p < n {
    let mut bl = 0
    let mut bd = 0
    if n - p >= 3 {
      let h = h3(d, p, hm)
      let mut c = hd[h]
      pv[p] = c
      hd[h] = p
      let mp = if p > 32768 { p - 32768 } else { 0 }
      let mm = if n - p > 258 { 258 } else { n - p }
      for _ in 0..<mc {
        guard c >= mp else { break }
        if bl < 3 || d[c + bl] == d[p + bl] {
          let mut m = 0
          while m < mm && d[c + m] == d[p + m] {
            m = m + 1
          }
          if m >= 3 && m > bl {
            bl = m
            bd = p - c
            guard bl != mm else { break }
          }
        }
        c = pv[c]
      }
    }
    if bl >= 3 {
      let lp = lpl[bl]
      let dp = edist(bd)
      lf[lp & 0x1ff] = lf[lp & 0x1ff] + 1
      df[dp & 0x1f] = df[dp & 0x1f] + 1
      tl[tc] = lp
      td[tc] = dp
      tc = tc + 1
      for q in (p + 1)..<(p + bl) {
        guard n - q >= 3 else { continue }
        let hh = h3(d, q, hm)
        pv[q] = hd[hh]
        hd[hh] = q
      }
      p = p + bl
    } else {
      let lit = d[p].to_int()
      lf[lit] = lf[lit] + 1
      tl[tc] = lit
      td[tc] = -1
      tc = tc + 1
      p = p + 1
    }
  }
  lf[256] = lf[256] + 1
  tc
}

///|
fn clen(a : (FixedArray[Int32], Int32, Int32, FixedArray[Int32], DS)) -> Unit {
  let (fr, n, mb, ls, sc) = a
  ls.fill(0, start=0, end=n)
  let (sy, wt) = (sc.a[16], sc.w[0])
  let mut k = 0
  for sym in 0..<n {
    let f = fr[sym]
    guard f > 0 else { continue }
    sy[k] = sym
    wt[k] = f.to_int64()
    k = k + 1
  }
  guard k != 0 else { return }
  if k == 1 {
    ls[sy[0]] = 1
    ls[if sy[0] == 0 { 1 } else { 0 }] = 1
    return
  }
  for i in 1..<k {
    let (ks, kw) = (sy[i], wt[i])
    let mut j = i - 1
    while j >= 0 && (wt[j] > kw || (wt[j] == kw && sy[j] > ks)) {
      sy[j + 1] = sy[j]
      wt[j + 1] = wt[j]
      j = j - 1
    }
    sy[j + 1] = ks
    wt[j + 1] = kw
  }
  let (pa, nw, dp) = (sc.a[17], sc.w[1], sc.a[18])
  wt.blit_to(nw, len=k)
  pa.fill(-1, end=k)
  let mut l = 0
  let mut i = k
  let mut m = k
  for _ in 0..<(k - 1) {
    let c1 = l < k && (i >= m || nw[l] <= nw[i])
    let (ln, l1, i1) = if c1 { (l, l + 1, i) } else { (i, l, i + 1) }
    let c2 = l1 < k && (i1 >= m || nw[l1] <= nw[i1])
    let (rn, l2, i2) = if c2 { (l1, l1 + 1, i1) } else { (i1, l1, i1 + 1) }
    l = l2
    i = i2
    nw[m] = nw[ln] + nw[rn]
    pa[ln] = m
    pa[rn] = m
    m = m + 1
  }
  pa[m - 1] = -1
  let root = m - 1
  dp[root] = 0
  for j in 0..<root {
    let node = root - 1 - j
    dp[node] = dp[pa[node]] + 1
  }
  let bc = sc.a[19]
  bc.fill(0, start=0, end=mb + 1)
  let target = 1 << mb
  let mut kraft = 0
  for j in 0..<k {
    let d = dp[j]
    let c = if d > mb { mb } else { d }
    bc[c] = bc[c] + 1
    kraft = kraft + (1 << (mb - c))
  }
  while kraft > target {
    let mut bits = mb - 1
    while bits > 1 && bc[bits] == 0 {
      bits = bits - 1
    }
    bc[bits] = bc[bits] - 1
    bc[bits + 1] = bc[bits + 1] + 2
    bc[mb] = bc[mb] - 1
    kraft = kraft - 1
  }
  let mut si = 0
  let mut bits = mb
  while bits >= 1 {
    let cnt = bc[bits]
    for _ in 0..<cnt {
      ls[sy[si]] = bits
      si = si + 1
    }
    bits = bits - 1
  }
}

///|
fn rc(a : (FixedArray[Int32], Int32, Int32, FixedArray[Int32], DS)) -> Unit {
  let (ls, n, mb, out, sc) = a
  let bc = sc.a[19]
  bc.fill(0, start=0, end=mb + 1)
  for l in ls[0:n] {
    let _ = if l > 0 { bc[l] = bc[l] + 1 }
  }
  let nc = sc.a[20]
  nc[0] = 0
  let mut c = 0
  for b in 1..<=mb {
    c = (c + bc[b - 1]) << 1
    nc[b] = c
  }
  for s in 0..<n {
    let l = ls[s]
    let c = l > 0
    let _ = if c { out[s] = rv(nc[l], l) }
    let _ = if c { nc[l] = nc[l] + 1 }
    let _ = if !c { out[s] = 0 }
  }
}

///|
fn re_(sc : DS, o : Int32, s : Int32, e : Int32) -> Int32 {
  sc.a[13][s] = sc.a[13][s] + 1
  sc.a[11][o] = s
  sc.a[12][o] = e
  o + 1
}

///|
fn rle(sc : DS, n : Int32) -> Int32 {
  let (ls, cf) = (sc.a[10], sc.a[13])
  cf.fill(0)
  let mut o = 0
  let mut i = 0
  while i < n {
    let v = ls[i]
    let mut k = 1
    while i + k < n && ls[i + k] == v {
      k = k + 1
    }
    if v == 0 {
      let mut r = k
      while r >= 3 {
        if r >= 11 {
          let c = if r > 138 { 138 } else { r }
          o = re_(sc, o, 18, c - 11)
          r = r - c
        } else {
          o = re_(sc, o, 17, r - 3)
          r = 0
        }
      }
      for _ in 0..<r {
        o = re_(sc, o, 0, 0)
      }
    } else {
      o = re_(sc, o, v, 0)
      let mut r = k - 1
      while r >= 3 {
        let c = if r > 6 { 6 } else { r }
        o = re_(sc, o, 16, c - 3)
        r = r - c
      }
      for _ in 0..<r {
        o = re_(sc, o, v, 0)
      }
    }
    i = i + k
  }
  o
}

///|
fn et(bw : BW, sc : DS, tc : Int32, fx : Bool) -> Unit {
  let (lr, ll, dr, dl) = if fx {
    (flr, fll, fdr, fdl)
  } else {
    (sc.a[8], sc.a[6], sc.a[9], sc.a[7])
  }
  let (tl, td) = (sc.a[2], sc.a[3])
  for i in 0..<tc {
    let dp = td[i]
    if dp < 0 {
      let lit = tl[i]
      bw.p(lr[lit], ll[lit])
    } else {
      let lp = tl[i]
      let (ls, lx, lb) = (lp & 0x1ff, (lp >> 9) & 0x1f, (lp >> 16) & 0x7)
      bw.p(lr[ls], ll[ls])
      let _ = if lb > 0 { bw.p(lx, lb) }
      let (ds, dx, db) = (dp & 0x1f, (dp >> 5) & 0x1fff, (dp >> 19) & 0xf)
      bw.p(dr[ds], dl[ds])
      let _ = if db > 0 { bw.p(dx, db) }
    }
  }
  bw.p(lr[256], ll[256])
}

///|
fn ef(sc : DS, tc : Int32, cap : Int32) -> Bytes {
  let bw = BW::new(capacity=cap)
  bw.p(1, 1)
  bw.p(1, 2)
  et(bw, sc, tc, true)
  bw.fl()
  bw.b.to_bytes()
}

///|
fn pd(a : (DS, Int64)) -> (Int32, Int32, Int32, Int32, Int64) {
  let (sc, eb) = a
  let (lf, df, ll, dl) = (sc.a[4], sc.a[5], sc.a[6], sc.a[7])
  clen((lf, 286, 15, ll, sc))
  clen((df, 30, 15, dl, sc))
  let mut hlit = 286
  while hlit > 257 && ll[hlit - 1] == 0 {
    hlit = hlit - 1
  }
  let mut hdist = 30
  while hdist > 1 && dl[hdist - 1] == 0 {
    hdist = hdist - 1
  }
  let (cb, cf) = (sc.a[10], sc.a[13])
  ll.blit_to(cb, len=hlit)
  dl.blit_to(cb, len=hdist, dst_offset=hlit)
  let rl = rle(sc, hlit + hdist)
  let cl = sc.a[14]
  clen((cf, 19, 7, cl, sc))
  let mut hclen = 19
  while hclen > 4 && cl[co[hclen - 1]] == 0 {
    hclen = hclen - 1
  }
  let mut bits = (17 + 3 * hclen).to_int64() + eb
  for s in 0..<19 {
    bits = bits + cf[s].to_int64() * cl[s].to_int64()
  }
  bits = bits +
    cf[16].to_int64() * 2L +
    cf[17].to_int64() * 3L +
    cf[18].to_int64() * 7L
  for sym in 0..<hlit {
    bits = bits + lf[sym].to_int64() * ll[sym].to_int64()
  }
  for d in 0..<hdist {
    bits = bits + df[d].to_int64() * dl[d].to_int64()
  }
  (hlit, hdist, hclen, rl, bits)
}

///|
fn ed(a : (DS, Int32, Int32, Int32, Int32, Int32, Int32)) -> Bytes {
  let (sc, tc, hlit, hdist, hclen, rl, ob) = a
  let (cl, cr, ll) = (sc.a[14], sc.a[15], sc.a[6])
  let (lr, dl, dr) = (sc.a[8], sc.a[7], sc.a[9])
  rc((cl, 19, 7, cr, sc))
  rc((ll, hlit, 15, lr, sc))
  rc((dl, hdist, 15, dr, sc))
  let bw = BW::new(capacity=ob + 4)
  bw.p(1, 1)
  bw.p(2, 2)
  bw.p(hlit - 257, 5)
  bw.p(hdist - 1, 5)
  bw.p(hclen - 4, 4)
  for i in 0..<hclen {
    bw.p(cl[co[i]], 3)
  }
  let (rs, re) = (sc.a[11], sc.a[12])
  for i in 0..<rl {
    let sym = rs[i]
    bw.p(cr[sym], cl[sym])
    let eb = if sym == 16 { 2 } else if sym == 17 { 3 } else { 7 }
    let _ = if sym >= 16 { bw.p(re[i], eb) }
  }
  et(bw, sc, tc, false)
  bw.fl()
  bw.b.to_bytes()
}

///|
fn cc(n : Int64) -> Int32 {
  let r = if n <= 0L { 16 } else { n.to_int() }
  let r = if n > 2147483640L { 2147483640 } else { r }
  r
}

///|
pub fn deflate_raw(data : BytesView, level~ : Int32 = 6) -> Bytes {
  guard level > 0 else { return ds(data) }
  let total = data.length()
  if total == 0 {
    let bw = BW::new(capacity=8)
    bw.p(1, 1)
    bw.p(1, 2)
    bw.p(flr[256], fll[256])
    bw.fl()
    return bw.b.to_bytes()
  }
  let sc = dsl
  let tc = lz(data, level, sc)
  let (lf, df) = (sc.a[4], sc.a[5])
  let mut eb = 0L
  for k in 0..<29 {
    eb = eb + lf[257 + k].to_int64() * le[k].to_int64()
  }
  for d in 0..<30 {
    eb = eb + df[d].to_int64() * de[d].to_int64()
  }
  let mut fb = 3L + eb
  for sym in 0..<286 {
    fb = fb + lf[sym].to_int64() * fll[sym].to_int64()
  }
  for d in 0..<30 {
    fb = fb + df[d].to_int64() * 5L
  }
  let fby = (fb + 7L) / 8L
  let out = if level >= 6 && total >= 64 {
    let (hlit, hdist, hclen, rl, db) = pd((sc, eb))
    let dby = (db + 7L) / 8L
    let ti = total.to_int64()
    let sby = ti + 5L * ((ti + 65534L) / 65535L)
    let best = if dby < fby { dby } else { fby }
    if sby < best {
      ds(data)
    } else if dby < fby {
      ed((sc, tc, hlit, hdist, hclen, rl, cc(dby)))
    } else {
      ef(sc, tc, cc(fby + 4L))
    }
  } else {
    ef(sc, tc, cc(fby + 4L))
  }
  out
}
