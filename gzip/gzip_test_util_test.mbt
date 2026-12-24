///|
using @gzip {
  type Crc32Hasher,
  type GzipError,
  type GzipMemberStream,
  type GzipStreamStep,
  type InflateStream,
  compress,
  crc32,
  decompress,
  decompress_members,
  deflate_raw,
  inflate_raw,
  scan_members,
  scan_members_while,
  try_decompress_member,
}

///|
type M = (Int64, Int64, UInt32, Bytes)

///|
type IR = Result[(Bytes, Int32), GzipError]

///|
type GR = Result[Array[M], GzipError]

///|
fn rn(state : UInt64) -> UInt64 {
  state * 6364136223846793005UL + 1442695040888963407UL
}

///|
fn rp(state : UInt64, n : Int32) -> Int32 {
  ((state >> 33).to_int() % n + n) % n
}

///|
fn rb(len : Int32, seed : UInt64) -> Bytes {
  let mut s = seed
  Bytes::makei(len, fn(_) {
    s = rn(s)
    ((s >> 33) & 0xffUL).to_int().to_byte()
  })
}

///|
fn min_i(a : Int32, b : Int32) -> Int32 {
  let r = if a < b { a } else { b }
  r
}

///|
fn le(v : UInt32, n : Int32) -> Bytes {
  Bytes::makei(n, fn(i) { ((v >> (i * 8)) & 0xffU).to_byte() })
}

///|
fn sb(src : Bytes, idx : Int32, value : Byte) -> Bytes {
  src[0:idx].to_owned() + Bytes::make(1, value) + src[idx + 1:].to_owned()
}

///|
fn mm(
  payload : Bytes,
  flg~ : Int32 = 0,
  extra~ : Bytes = b"",
  name~ : Bytes = b"",
  comment~ : Bytes = b"",
  hcrc_ok~ : Bool = true,
  level~ : Int32 = 6,
) -> Bytes {
  let mut h = b"\x1f\x8b\x08" +
    Bytes::make(1, flg.to_byte()) +
    b"\x00\x00\x00\x00\x00\x03"
  let _ = if (flg & 0x04) != 0 {
    h = h + le(extra.length().reinterpret_as_uint(), 2) + extra
  }
  let _ = if (flg & 0x08) != 0 { h = h + name + b"\x00" }
  let _ = if (flg & 0x10) != 0 { h = h + comment + b"\x00" }
  let v = crc32(h[:]) & 0xffffU
  let _ = if (flg & 0x02) != 0 {
    h = h + le(if hcrc_ok { v } else { v ^ 1U }, 2)
  }
  h +
  deflate_raw(payload, level~) +
  le(crc32(payload), 4) +
  le(payload.length().reinterpret_as_uint(), 4)
}

///|
fn cat(parts : ArrayView[Bytes]) -> Bytes {
  let out = @buffer.Buffer()
  parts.each(p => out.write_bytesview(p[:]))
  out.to_bytes()
}

///|
fn inf_run(a : (BytesView, Int32, Int32, UInt64, Int64)) -> IR {
  let (deflated, in_chunk, out_chunk, seed, mo) = a
  let st = InflateStream::new(max_output_bytes=mo)
  let mut state = seed
  let out = @buffer.Buffer()
  let mut pos = 0
  let n = deflated.length()
  let eof = @gzip.UnexpectedEof("eof")
  while true {
    let mut ic = in_chunk
    let mut oc = out_chunk
    let _ = if seed != 0UL { state = rn(state) }
    let _ = if seed != 0UL { ic = 1 + rp(state, 17) }
    let _ = if seed != 0UL { state = rn(state) }
    let _ = if seed != 0UL { oc = 1 + rp(state, 37) }
    let dst = FixedArray::make(oc, b'\x00')
    let end = min_i(pos + ic, n)
    let step = st.step(deflated[pos:end], dst, 0, oc)
    pos = pos + step.consumed
    out.write_bytesview(Bytes::makei(step.produced, i => dst[i])[:])
    if step.status is StreamEnd {
      return Ok((out.to_bytes(), pos))
    }
    if step.status is Failed(e) {
      return Err(e)
    }
    let _ = if end == n && step.consumed + step.produced == 0 {
      return Err(eof)
    }
  }
  Ok((out.to_bytes(), pos))
}

///|
fn si(a : (BytesView, Int32, Int32), mo~ : Int64 = 67108864L) -> IR {
  let (deflated, in_chunk, out_chunk) = a
  inf_run((deflated, in_chunk, out_chunk, 0UL, mo))
}

///|
fn sir(a : (BytesView, UInt64), mo~ : Int64 = 67108864L) -> IR {
  let (deflated, seed) = a
  inf_run((deflated, 0, 0, seed, mo))
}

///|
fn gz_run(a : (BytesView, Int32, Int32, UInt64, Int64, Int64, Int64)) -> GR {
  let (gz, in_chunk, out_chunk, seed, mo, mc, bo) = a
  let st = GzipMemberStream::new(
    base_offset=bo,
    max_member_output_bytes=mo,
    max_compressed_bytes=mc,
  )
  let mut state = seed
  let cur = @buffer.Buffer()
  let out : Array[M] = []
  let mut pos = 0
  let n = gz.length()
  let eof = @gzip.UnexpectedEof("eof")
  while pos < n || !st.is_idle() {
    let mut ic = in_chunk
    let mut oc = out_chunk
    let _ = if seed != 0UL { state = rn(state) }
    let _ = if seed != 0UL { ic = 1 + rp(state, 19) }
    let _ = if seed != 0UL { state = rn(state) }
    let _ = if seed != 0UL { oc = 1 + rp(state, 41) }
    let dst = FixedArray::make(oc, b'\x00')
    let end = min_i(pos + ic, n)
    let step = st.step(gz[pos:end], dst, 0, oc)
    pos = pos + step.consumed
    cur.write_bytesview(Bytes::makei(step.produced, i => dst[i])[:])
    match step.status {
      MemberEnd(off, len, sum) => {
        out.push((off, len, sum, cur.to_bytes()))
        cur.reset()
      }
      Failed(e) => return Err(e)
      OutputFull => ()
      NeedMoreInput =>
        if pos >= n && step.consumed + step.produced == 0 {
          guard st.is_idle() else { return Err(eof) }
          break
        }
    }
  }
  Ok(out)
}

///|
fn sg(
  a : (BytesView, Int32, Int32),
  mo~ : Int64 = 67108864L,
  mc~ : Int64 = -1L,
) -> GR {
  let (gz, in_chunk, out_chunk) = a
  gz_run((gz, in_chunk, out_chunk, 0UL, mo, mc, 0L))
}

///|
fn sgr(
  a : (BytesView, UInt64),
  mo~ : Int64 = 67108864L,
  mc~ : Int64 = -1L,
  bo~ : Int64 = 0L,
) -> GR {
  let (gz, seed) = a
  gz_run((gz, 0, 0, seed, mo, mc, bo))
}

///|
priv struct BO {
  buf : @buffer.Buffer
  mut bb : UInt32
  mut bc : Int32
}

///|
fn BO::new() -> BO {
  { buf: @buffer.Buffer(), bb: 0U, bc: 0, }
}

///|
fn BO::w(self : BO, val : Int32, n : Int32) -> Unit {
  self.bb = self.bb | (val.reinterpret_as_uint() << self.bc)
  self.bc = self.bc + n
  while self.bc >= 8 {
    self.buf.write_byte((self.bb & 0xffU).to_byte())
    self.bb = self.bb >> 8
    self.bc = self.bc - 8
  }
}

///|
fn BO::ws(self : BO, ps : Array[(Int32, Int32)]) -> Unit {
  ps.each(p => self.w(p.0, p.1))
}

///|
fn BO::f(self : BO) -> Bytes {
  let _ = if self.bc > 0 { self.buf.write_byte((self.bb & 0xffU).to_byte()) }
  self.buf.to_bytes()
}

///|
let co : FixedArray[Int32] = [
  16, 17, 18, 0, 8, 7, 9, 6, 10, 5, 11, 4, 12, 3, 13, 2, 14, 1, 15,
]

///|
fn msm(n : Int32) -> Bytes {
  b"\x1f\x8b\x08\x00\x00\x00\x00\x00\x00\xff" +
  cat(FixedArray::make(n, b"\x00\x00\x00\xff\xff")[:]) +
  b"\x01\x00\x00\xff\xff\x00\x00\x00\x00\x00\x00\x00\x00"
}

///|
fn msb(data : Bytes, is_final~ : Bool, corrupt_nlen~ : Bool = false) -> Bytes {
  let len = data.length()
  let nlen = if corrupt_nlen { len ^ 0xfffe } else { len ^ 0xffff }
  Bytes::make(1, if is_final { b'\x01' } else { b'\x00' }) +
  le(len.reinterpret_as_uint(), 2) +
  le(nlen.reinterpret_as_uint(), 2) +
  data
}

///|
fn max_len(xs : Array[Bytes]) -> Int32 {
  xs.fold(init=0, fn(a, x) { if x.length() > a { x.length() } else { a } })
}

///|
fn check_st(a : (GzipMemberStream, Bool, Int64, Int64, Int64)) -> Unit raise {
  let (st, idle, bytes, off, cur) = a
  assert_eq(st.is_idle(), idle)
  assert_eq(st.bytes_consumed(), bytes)
  assert_eq(st.current_member_offset(), off)
  assert_eq(st.current_member_bytes(), cur)
}

///|
fn check_inf(d : Bytes, p : Bytes) -> Unit raise {
  assert_eq(inflate_raw(d[:]), Ok((p, d.length())))
  assert_eq(inflate_raw(d[:], max_output_bytes=p.length()), Ok((p, d.length())))
}

///|
fn check_inf_lim(d : Bytes, n : Int32) -> Unit raise {
  assert_true(
    inflate_raw(d[:], max_output_bytes=n) is Err(@gzip.LimitExceeded(_)),
  )
}

///|
fn check_end(a : (GzipStreamStep, Int64, Int64, UInt32)) -> Unit raise {
  let (s, off, len, crc) = a
  assert_eq(s.status, @gzip.MemberEnd(off, len, crc))
}

///|
fn cem(
  st : GzipMemberStream,
  b : Bytes,
  dst : FixedArray[Byte],
  off : Int64,
  p : Bytes,
) -> Unit raise {
  check_end(
    (st.step(b[:], dst, 0, dst.length()), off, b.length().to_int64(), crc32(p)),
  )
}

///|
fn check_gm(a : (@gzip.GzipMember, Int64, Int64, Bytes)) -> Unit raise {
  let (g, off, len, data) = a
  assert_eq(g.compressed_offset, off)
  assert_eq(g.compressed_length, len)
  assert_eq(g.uncompressed, data)
  assert_eq(g.crc32, crc32(data))
}

///|
fn scan_lim(gz : BytesView, max_c : Int64) -> Result[Int64, GzipError] {
  scan_members_while(gz, max_compressed_bytes=max_c, fn(_m) { true })
}

///|
fn[T] bad_msg(r : Result[T, GzipError]) -> String {
  guard r is Err(@gzip.InvalidDeflateStream(m)) else { abort("bad") }
  m
}

///|
fn step_lim_msg(s : GzipStreamStep) -> String {
  guard s.status is @gzip.Failed(@gzip.LimitExceeded(m)) else { abort("lim") }
  m
}
