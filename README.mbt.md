# moon-warc

[![License: Apache-2.0](https://img.shields.io/badge/License-Apache--2.0-blue.svg)](LICENSE)
[![CI](https://github.com/XinOrigin/moon-warc/actions/workflows/ci.yml/badge.svg)](https://github.com/XinOrigin/moon-warc/actions/workflows/ci.yml)
[![mooncakes.io](https://img.shields.io/badge/mooncakes.io-XinOrigin%2Fmoon__warc-blue)](https://mooncakes.io/docs/XinOrigin/moon_warc)
[![Version: v0.8.6](https://img.shields.io/badge/Version-v0.8.6-green.svg)](CHANGELOG.md)
[![Targets: wasm | wasm-gc | js | native](https://img.shields.io/badge/Targets-wasm%20%7C%20wasm--gc%20%7C%20js%20%7C%20native-purple.svg)](#多目标验证矩阵与基准测试--verification--benchmarks)
[![Live Offline Demo](https://img.shields.io/badge/Live%20Demo-GitHub%20Pages-orange.svg)](https://xinorigin.github.io/moon-warc/)

纯 MoonBit 实现的 **ISO 28500 WARC 1.0 / 1.1**、**恒定 32 KiB 滑窗可挂起流式 `InflateStream` / Dynamic Huffman (`BTYPE=2`) `.warc.gz`** 编解码器、**零依赖 PKWARE ZIP `STORE` + WebRecorder WACZ 1.1.1 二进制打包/验真器与 Sans-IO HTTP `206 Range` 远程 `.wacz` 时光机**、**FineWeb 级 AI 语料清洗与 SimHash/MinHash LSH 近似去重引擎 (`corpus/`)**、**MD5 / SHA-1 / SHA-256 / SHA-384 / SHA-512** 摘要校验器与 **RFC 3986 / RFC 5952 / SURT / CDXJ / CDX-11** 归档索引器，零第三方依赖，原生支持 `wasm`、`wasm-gc`、`js` 与 `native` 四大编译目标（同生态已有 `xiaojing012/moon-warc@0.1.0` 提供基础 WARC 1.1 流式读写、索引、校验与分片，区别在于其不做 HTTP 解析/哈希计算/`.warc.gz`/CDXJ/WACZ，详见 [生态对比](#生态对比与差异化说明--moonbit-ecosystem-differentiation)；12 月新增 `zip/` WACZ 1.1.1、Sans-IO HTTP `206` 远程时光机、`corpus/` FineWeb 语料引擎及 `NOTICE` 合规实证详见 [评审导览与增量说明](https://github.com/XinOrigin/moon-warc/blob/main/docs/Q2_JUDGING_DOSSIER.md)）。

> **在线交互演示（100% 浏览器本地 `Uint8Array` 零拷贝运行，支持 `.warc` / `.warc.gz` / `.wacz`、FineWeb AI 语料清洗去重工作台、实时 HTTPS HTTP `206 Range` 远程 `.wacz` 时光机、`<iframe sandbox="">` 隔离预览，以及 Tab 8 浏览器三后端实时性能竞技场 `WasmGC` vs `Wasm 1.0` vs `JS`）：** [https://xinorigin.github.io/moon-warc/](https://xinorigin.github.io/moon-warc/)（源码位于 [`docs/index.html`](https://github.com/XinOrigin/moon-warc/blob/main/docs/index.html)，零 `innerHTML`，由 [`scripts/build_web_demo.py`](https://github.com/XinOrigin/moon-warc/blob/main/scripts/build_web_demo.py) 直接以 `moonc v0.10.22+124d61d05` 编译零导入 [`docs/moon_warc_arena_gc.wasm`](https://github.com/XinOrigin/moon-warc/blob/main/docs/moon_warc_arena_gc.wasm)（`326,162 B` / `gzip -9` `128,295 B`）、[`docs/moon_warc_arena_wasm.wasm`](https://github.com/XinOrigin/moon-warc/blob/main/docs/moon_warc_arena_wasm.wasm)（`415,522 B` / `gzip -9` `184,893 B`）与 [`docs/moon_warc_web.js`](https://github.com/XinOrigin/moon-warc/blob/main/docs/moon_warc_web.js)（`2,232,689 B` / `gzip -9` `272,087 B`）生成，支持 5 组标准负载与自定义拖入文件的体积对比、实时 `µs/iter` & `MiB/s` 柱状图与参与后端输出校验和一致验证）。
>
> **English Summary:** `XinOrigin/moon_warc` (`v0.8.6`) is a zero-dependency, pure-MoonBit library for reading, writing, compressing, streaming, indexing, segmenting, packaging/verifying binary **`WACZ 1.1.1`** (`PKWARE STORE` `.wacz` compatible with `ReplayWeb.page` / `wabac.js` range reads, using zero-copy `BytesView` ZIP/WACZ views for ~1× archive-buffer RAM on `STORE` extraction), replaying remote `.wacz` snapshots over **Sans-IO HTTP `206 Partial Content` byte-range requests** (with fail-closed CDXJ/WARC data-integrity binding — not publisher signatures — ZIP64 LFH retry, single-member non-segmented enforcement, and cumulative `RemoteSessionLimits`), cleaning and deduplicating web archives into **FineWeb-grade LLM pretraining corpora** (`O(N)` HTML5 RCDATA/non-void self-closing/UTF-8 BOM & ISO-8859-1/Windows-1252 cleaner + entity decoder + streaming `deflate`/`gzip` prefix with RFC 1950 Adler-32 verification, Unicode script language detection, windowed MATTR quality scoring, pure `UInt64` optional 64-bit Charikar SimHash 4-Band LSH + dynamic auto-tuned 64-perm MinHash LSH with unified multilingual & CJK shingling), and validating ISO 28500 WARC 1.0/1.1 streams and multi-member RFC 1952 `.warc.gz` archives. Targeting `wasm`, `wasm-gc`, `js`, and `native` identically across **14 packages** (**354/354 tests**), it includes executable doc-tests, `Int64` >2 GiB synthetic stream-offset planning, configurable `ReaderLimits` (with 2 GiB buffer-overflow `sticky_err` protection and `WarcReader::reset` buffer reuse across `.warc.gz` members), a 32 KiB sliding-window resumable `InflateStream` / `GzipMemberStream` (with RFC 1951 §3.2.2 complete/empty dynamic Huffman tree validation, CRC-32 bounds/Int32 overflow guards, and per-reset limit overrides) driving `O(M)` Member-Commit `WarcGzReader`, zero-allocation Dynamic Huffman (`BTYPE=2`) DEFLATE encoding (incl. RFC 1951 len `258` sym `285`), standalone `zip/` PKWARE `STORE`/ZIP64 & remote 206 range planning, RFC 9112 chunked, TE-smuggling & `Content-Length`-framed HTTP entity extraction, RFC 1321 MD5 & FIPS 180-4 SHA-1/SHA-256/SHA-384/SHA-512 + Base32/Base64/Hex fail-closed digests, RFC 3986/5952 URI & IPv6 canonicalization + `String::lexical_compare` SURT/CDXJ/CDX-11 binary-search indexing, **34** conformance diagnostic codes & §9 segmentation/reassembly, single-pass `export_cdx11` & single-HTTP-parse RFC 8259 `export_jsonl`, **10/10** native `moon bench` benchmarks, a zero-copy `Uint8Array` CSP-hardened browser workbench featuring the **Browser 3-Backend Performance Arena (`WasmGC` vs `Wasm 1.0` vs `JS`)** & live HTTPS 206 Time Machine (`88.3%–88.6%` response-body savings on the `56,112 B` synthetic HTML fixture; binary-heavy archives save proportionally less), and a runnable `examples/crawler_to_rag` pipeline.

---

## 安装方式 / Installation

在你的 MoonBit 工程中添加 `XinOrigin/moon_warc` 依赖：

```bash
moon add XinOrigin/moon_warc
```

然后在需要使用本库的包 `moon.pkg` 中导入（推荐别名 `@warc`）：

```moonbit nocheck
///|
import {
  "XinOrigin/moon_warc" @warc,
}
```

---

## 可执行文档测试 / Executable Doc-Tests

以下三个示例使用 MoonBit 原生 `` ```moonbit check `` 块编写——每次运行 `moon test` 都会真实编译并执行它们，确保文档与代码契约永不漂移：

### 1. 端到端归档解析、ISO 28500 合规验证、CDXJ 检索与 JSONL 导出

```moonbit check
///|
test "readme: parse, validate, index CDXJ, lookup_closest, and export" {
  let wire = @moon_warc.sample_archive_bytes()
  let records = @moon_warc.parse_archive(wire).unwrap()
  let report = @moon_warc.validate_archive(records)
  assert_true(report.is_valid())
  assert_eq(report.record_count, 6)

  let index = @moon_warc.build_cdxj_index(
    records,
    filename="sample-crawl-2026.warc",
  )
  assert_eq(index.length(), 3)
  assert_eq(
    index.lookup_exact("https://example.org:443/index.html#top").length(),
    2,
  )
  match
    index.lookup_closest("https://example.org/index.html", "20261125121000") {
    Some(hit) => assert_eq(hit.warc_type, "revisit")
    None => fail("expected closest CDXJ hit")
  }

  assert_eq(@moon_warc.resolve_revisits(records).length(), 1)
  assert_eq(@moon_warc.encode_archive(records), wire)
  assert_true(@moon_warc.export_jsonl(records).contains("Hello WARC"))
}
```

### 2. 多成员 RFC 1952 `.warc.gz` 编解码与压缩成员精确偏移索引

```moonbit check
///|
test "readme: multi-member .warc.gz round-trip and compressed byte-range CDXJ" {
  let records = @moon_warc.parse_archive(@moon_warc.sample_archive_bytes()).unwrap()
  let gz_wire = @moon_warc.encode_archive_gz(records)
  let gz_records = @moon_warc.parse_archive_gz(gz_wire).unwrap()
  assert_eq(gz_records.length(), 6)
  assert_eq(gz_records[0].offset, 0L)
  assert_true(@moon_warc.validate_archive(gz_records).is_valid())

  let gz_index = @moon_warc.build_cdxj_index(
    gz_records,
    filename="sample-crawl-2026.warc.gz",
  )
  assert_eq(gz_index.get(0).map(e => e.offset), Some(gz_records[2].offset))
  assert_eq(
    gz_index.get(0).map(e => e.length),
    Some(gz_records[2].record_length),
  )
}
```

### 3. 恒定成员内存流式 `.warc.gz` 分片解析、HTTP 会话直录与 WACZ 1.1.1 清单生成

```moonbit check
///|
test "readme: chunked WarcGzReader streaming, HTTP exchange capture, and WACZ 1.1.1" {
  let gz_wire = @moon_warc.record_http_exchange_gz(
    request_id="<urn:uuid:doc-req-1>",
    response_id="<urn:uuid:doc-resp-1>",
    date="2026-11-27T12:00:00Z",
    target_uri="https://crawl.example.org/post",
    request_bytes=b"GET /post HTTP/1.1\r\nHost: crawl.example.org\r\n\r\n",
    response_bytes=b"HTTP/1.1 200 OK\r\nContent-Type: text/html\r\n\r\n<h1>Captured</h1>",
  )
  let mut scanned = 0L
  assert_eq(
    @moon_warc.scan_archive_gz(gz_wire, fn(_r) { scanned = scanned + 1L }),
    Ok(2L),
  )
  assert_eq(scanned, 2L)

  let reader = @moon_warc.new_gz_reader()
  let out = []
  let mut pos = 0
  while pos < gz_wire.length() {
    let end = if pos + 13 > gz_wire.length() {
      gz_wire.length()
    } else {
      pos + 13
    }
    reader.feed(gz_wire[pos:end])
    while true {
      match reader.next_record() {
        Ok(Some(r)) => out.push(r)
        Ok(None) => break
        Err(_) => fail("WarcGzReader failed")
      }
    }
    pos = end
  }
  assert_eq(reader.finish(), Ok(()))
  assert_eq(out.length(), 2)
  assert_true(@moon_warc.validate_archive(out).is_valid())

  let wacz = @moon_warc.build_wacz_manifests(
    out,
    gz_wire,
    warc_filename="crawl.warc.gz",
    title="Crawler Capture WACZ",
  )
  assert_true(wacz.datapackage_json.contains("\"wacz_version\":\"1.1.1\""))
  assert_true(wacz.datapackage_digest_json.contains("\"sha256:"))

  let pkg = @moon_warc.package_wacz(
    out,
    gz_wire,
    warc_filename="crawl.warc.gz",
    title="Crawler Capture WACZ",
  ).unwrap()
  let insp = @moon_warc.verify_wacz(pkg.bytes).unwrap()
  assert_eq(insp.entry_count, 5)
  assert_eq(insp.range_verified_records, 1)
}
```

---

## 核心特性 / Key Features

- **Sans-IO 流式解析、`Int64` 偏移、缓冲复用与资源护栏 (`codec`)**：提供平文件状态机 `WarcReader` 与压缩分片状态机 **`WarcGzReader`**（`new_gz_reader`，按 Gzip 成员粒度流式释放内存，并通过 `WarcReader::reset(base_offset~)` 在 `.warc.gz` 成员间复用底层缓冲，支持任意分片大小喂入与 `finish()` 截断审计）；全面采用 **`Int64` 流偏移与 `Content-Length`（突破 2 GiB 上限）**、`ReaderLimits` 资源限制（`feed()` 遭遇 2 GiB 缓冲溢出时零 `abort()`，将 `LimitExceeded` 锁存至 `sticky_err` 并停止继续扩容）、零全量数组驻留的 `scan_archive` / `scan_archive_gz`、CRLF 头注入防护，以及面向爬虫集成的 `record_http_exchange` / `record_http_exchange_gz`。
- **纯 MoonBit Dynamic Huffman `.warc.gz` 编解码 (`gzip`)**：零外部依赖完整实现 RFC 1951 DEFLATE 解压与压缩，编码端在 `level >= 6` 自动在 **Dynamic Huffman (`BTYPE=2`, 零分配双队列 + Kraft 限长哈夫曼编码器与 O(1) 长度/距离查表)**、Fixed Huffman (`BTYPE=1`) 与 Stored (`BTYPE=0`) 间精确比较比特成本并择优输出，使 240 条多成员 `.warc.gz` 体积降至 `118,906 B`（`73.7%`，逼近 C `gzip -6` `118,547 B`）；解码端落实 **RFC 1951 §3.2.2 完整/空动态哈夫曼树校验**（支持距离表 `allow_empty` 与单符号 len-1，并在空距离表解码时零挂起立即拒收）、`Crc32Hasher::update_fixed_array` 越界与 `Int32` 溢出防护、`GzipMemberStream::reset` 可选 `max_member_output_bytes?` / `max_compressed_bytes?` 限流覆写、可复用 **`InflateScratch`** 与 **`scan_members_while`** 早停流式接口，全量支持 `FEXTRA`、`FNAME`、`FCOMMENT`、`FHCRC`、CRC-32 / ISIZE 校验、`max_output_bytes` 压缩炸弹防护与压缩成员 `(offset, record_length)` 精确记录。
- **纯 MoonBit 密码学摘要与编码 (`digest`)**：内置完整增量式 RFC 1321 `Md5Hasher` 与 FIPS 180-4 / RFC 3174 `Sha1Hasher`、`Sha256Hasher`、`Sha384Hasher`、`Sha512Hasher` 及 RFC 4648 `Base32` / `Base64` / `Hex` 编解码，支持 `WARC-Block-Digest` 与 `WARC-Payload-Digest` 格式化、解析与 fail-closed 验真。
- **HTTP/1.x 负载拆解与 Chunked 解码 (`http_payload`)**：对内嵌于 `request` / `response` 记录中的 HTTP 报文进行二进制安全的头体分离（RFC 7230 字段名与裸 CR 拦截、obs-fold 折叠头、多行 `Transfer-Encoding` 走私与重复 `chunked` 拦截、RFC 9112 `Content-Length` 截断及 `\x00` / 非 UTF-8 正文），完整实现 RFC 9112 `Transfer-Encoding: chunked` 解码，确保 `WARC-Payload-Digest` 针对真实实体体校验。
- **SURT 规范化与 CDXJ 二分索引 (`surt`, `cdxj`)**：实现 RFC 3986 URI 归一化、RFC 5952 IPv6 压缩规范化、域名标签反转、默认端口/空端口剥离、`.` / `..` 路径段消解、空白/控制字符百分号转义（保障 CDXJ 往返安全）、查询参数字典序排列（`IPv4` / `[IPv6]`），并采用私有封装的 `CdxjIndex` 与 `String::lexical_compare` 二分检索（`lookup_exact`、`lookup_prefix`、`lookup_closest` 按公历秒差匹配）。
- **ISO 28500 合规验证与 Revisit 溯源 (`validate`)**：校验强制头、`<...>` ID、`WARCDate` 严格闰年日历、Block/Payload 摘要、§9 原点/孤立分片链与段序校验、环路/非载荷 `revisit` 拦截（共 **34 个**诊断码）及 `resolve_revisits`。
- **零拷贝 ZIP/WACZ 1.1.1 打包/验真、Sans-IO HTTP `206 Range` 远程时光机、§9 分片重组与单遍语料导出 (`zip`, `pipeline`, `examples/crawler_to_rag`)**：`ZipArchive` 采用零拷贝 `BytesView` 存储并提供 `extract_view` / `read_range_view`，使 **`verify_wacz`** 在 `STORE` 归档下的缓冲区内存从多份拷贝降至 ~1×；内置 **`package_wacz`** / **`verify_wacz`**（128 MiB 累计索引限额与单成员 Range 校验）/ **`build_wacz_pages_jsonl`** / **`build_wacz_manifests`**（输出兼容 `ReplayWeb.page` 规范格式的 `PKWARE STORE` `.wacz` 二进制归档及双层 SHA-256 数据完整性清单），以及 **`zip/range_plan.mbt`** + **`WaczRemoteSession`** / **`simulate_remote_wacz_replay`**（零整包下载远程 ZIP EOCD/ZIP64/CD/LFH Range 规划、ZIP64 LFH 重试、累计清单限额与单成员非分段按需回放；在合成 `56,112 B` `sample-timemachine.wacz` 样本上，HTML 响应正文较整包节省 `88.3%–88.6%` 带宽，大二进制载荷样本则约省 `2.1%`，不含 `HEAD`/请求头）；配套 `segment_record` / `reassemble_segments`、`ArchiveFilter` / `extract_subset`、单遍 11 列 `export_cdx11`、单次 HTTP 解析且对未知 `Content-Encoding` fail-closed 并有界流式前缀解压的单 `StringBuilder` RFC 8259 `export_jsonl` 及 [`examples/crawler_to_rag/`](examples/crawler_to_rag/)。
- **FineWeb 级 AI 语料清洗与 SimHash/MinHash LSH 近似去重引擎 (`corpus`)**：提供线性 `O(N)` HTML5 噪声剥离器（移除 `<script>`/`<style>`/`<nav>`/`<footer>`/`<aside>`/`<header>`/`<svg>`，支持非空标签防误自闭合与外部命名空间 `<svg/>`/`<math/>` 自闭合、大容量带引号属性与 `<title>` 边界防护、UTF-8 BOM 剥离、显式 `ISO-8859-1`/`Windows-1252` 解码、18 种常见命名实体与十进制/十六进制数字实体解码、流式有界 `Content-Encoding: gzip`/`deflate` 前缀解压）、Unicode 脚本语种识别（中/英/日/韩/俄/阿等）、FineWeb 质量启发式打分、标准化 SHA-256 精确去重，以及支持拉丁词与 CJK 单字切分的纯 `UInt64` **64-bit Charikar SimHash（4-Band 16-bit 鸽巢 LSH）** + **64-置换 MinHash LSH** 流式管线（`CorpusPipeline` / `build_corpus` / `export_corpus_jsonl` / `sample_corpus_warc_bytes`）。
- **浏览器三后端实时性能竞技场 (`WasmGC` vs `Wasm 1.0` vs `JS`, `docs/index.html` Tab 8)**：以 `moonc v0.10.22+124d61d05` 零导入编译的 `docs/moon_warc_arena_gc.wasm`（`--target wasm-gc --release`, `326,162 B`, macOS `zlib` `gzip -9` `128,295 B`）与 `docs/moon_warc_arena_wasm.wasm`（`--target wasm --release`, `415,522 B`, `gzip -9` `184,893 B`）在浏览器本地与 `docs/moon_warc_web.js`（`2,232,689 B`, `gzip -9` `272,087 B`；未压缩比 `6.85×`，`zlib` `gzip -9` 传输比 `2.12×`，GNU `gzip 1.13` 传输比 `2.10×`）同台竞速，覆盖 5 组标准负载与自定义拖入文件，实时呈现产物体积对比、`µs/iter` & `MiB/s` 柱状图与参与后端输出校验和一致验证（全程 0 `innerHTML`）。

> 更多设计细节请参见：[架构设计文档 (`docs/ARCHITECTURE.md`)](https://github.com/XinOrigin/moon-warc/blob/main/docs/ARCHITECTURE.md)、[基准测试报告 (`docs/BENCHMARKS.md`)](https://github.com/XinOrigin/moon-warc/blob/main/docs/BENCHMARKS.md) 与 [设计问答 (`docs/FAQ.md`)](https://github.com/XinOrigin/moon-warc/blob/main/docs/FAQ.md)。

---

## 生态对比与差异化说明 / MoonBit Ecosystem Differentiation

`mooncakes.io` 既有同类库 `xiaojing012/moon-warc@0.1.0` 已实现基础 `WARC/1.1` 流式读写、索引、校验、分片与多端编译支持（据其文档自报四端 208 项测试）；其在 [`docs/limitations.md`](https://github.com/xiaojing012/moon-warc/blob/main/docs/limitations.md) 中明确说明**不解析内嵌 HTTP 载荷（视为不透明二进制块）、不执行哈希摘要计算（`SHA` deferred）、未实现 `.warc.gz`（Gzip/DEFLATE）与 CDXJ/WACZ**。`XinOrigin/moon_warc@0.8.6` 在零第三方 `[deps]` 与核心源码 `Apache-2.0` 原创实现的基础上（标准库 `moonbitlang/core` 及参考算法归属详见 `NOTICE`），补齐了归档压缩与下游生态管线：

| 维度 | `xiaojing012/moon-warc@0.1.0` (`mooncakes.io`) | `XinOrigin/moon_warc@0.8.6` (本仓库) |
| --- | --- | --- |
| **WARC 版本与流式支持** | `WARC/1.1` 流式读写、索引、基础校验与分片 | **WARC 1.0 & 1.1**、严格 RFC 7230 字段名与裸 CR/LF 校验、严格闰年日历、`Int64` >2 GiB 合成偏移规划、`ReaderLimits`（2 GiB 溢出 `sticky_err` 零 `abort()`、`WarcReader::reset` 复用）与 CRLF 注入防护 |
| **`.warc.gz` 多成员流式编解码** | 不包含（未实现 Gzip/DEFLATE） | 纯 MoonBit **Dynamic Huffman (`BTYPE=2`)** 压缩（含 RFC 1951 len `258` sym `285`）、RFC 1951 §3.2.2 完整/空动态哈夫曼树校验、`InflateStream` / `GzipMemberStream` / `WarcGzReader` 恒定内存流式解码、`max_compressed_bytes` 实时限流、`compressed_offset` 范围跟踪 |
| **密码学摘要验真** | 文档注明 `SHA` 摘要计算延后（deferred） | 纯 MoonBit **MD5 / SHA-1 / SHA-256 / SHA-384 / SHA-512** + RFC 4648 Base32/Base64/Hex 增量签发；严格入口 fail-closed 验真（`reassemble_segments`/`WaczRemoteSession` 阻断未知算法降级；容错巡检 `validate_archive` 对未知扩展算法报 Warning） |
| **HTTP/1.x 载荷与 Chunked 解码** | 不做 HTTP 解析（将载荷视为不透明字节） | 二进制安全分割（RFC 7230 字段名与裸 CR 拦截、`obs-fold`、多头 `Transfer-Encoding` 走私与重复 `chunked` 拦截、RFC 9112 `Content-Length` 截断/冲突拦截与无体响应）+ 完整 **RFC 9112 Chunked** 解码 |
| **检索、WACZ 与远程 206 时光机** | 基础内存索引与校验 | RFC 3986/5952 URI/IPv6 等价归一化 + `String::lexical_compare` SURT/CDXJ `lookup_closest`、单遍 CDX-11 & JSONL、**二进制 WACZ 1.1.1（零拷贝 `BytesView` `PKWARE STORE` `.wacz` 打包/验真 ~1× 峰值内存）**、**Sans-IO HTTP `206 Range` 远程 `.wacz` 时光机（fail-closed 密码学 CDXJ/WARC 绑定 — 非发布者数字签名 + ZIP64 LFH 重试 + 累计清单限额 + `py-wacz` 兼容）**、34 诊断码 & §9 分片/孤立链核验、环路安全 `revisit` 溯源 |
| **FineWeb 级 AI 语料清洗与去重** | 不包含 | 独立 **`corpus/`** 包：`O(N)` HTML5 加固清洗（非空防误自闭合、BOM、ISO-8859-1/Win-1252）/实体解码/流式有界 Gzip+Deflate+Adler-32、Unicode 语种识别、窗口化 MATTR 质量打分、纯 `UInt64` **可选 SimHash (4-Band LSH) + 动态调参 MinHash LSH**（多语种 + CJK）、RFC 8259 JSONL |
| **实战接入、基准与交互演示** | 四端 208 项库内单测 | 四端 **354 测试**（14 个包）+ **`moon bench`**（**10/10**）+ 跨平台 Python 差分预言机（含 `zipfile`、`@corpus` 独立模式、`3-RTT`/`4-RTT`、`P0-01` 篡改拒收、`v0.8.2` ISO 28500 与 `v0.8.4` 5 算法/fail-closed/RFC 3986 探针）+ 特定历史样本 `warcio`/`py-wacz`/`cdxj-indexer` 互操作 + CPython `zlib`/`hashlib` 基准 + **`examples/crawler_to_rag`** + CSP 加固浏览器离线工作台、**三后端实时性能竞技场 (`WasmGC` vs `Wasm 1.0` vs `JS`)** 与实时 HTTPS `206` 演示 |

---

## 作用域与非目标 / Scope & Non-Goals

### 在范围内 (In Scope `v0.8.6`)
- ISO 28500:2009 (`WARC/1.0`) 与 ISO 28500:2017 (`WARC/1.1`) 全类型记录帧解析、编码、合规校验与 §9 分片重组。
- 纯 MoonBit RFC 1951 DEFLATE（Stored `BTYPE=0` / Fixed `BTYPE=1` / Dynamic Huffman `BTYPE=2`、恒定 32 KiB 滑窗可挂起 `InflateStream`）与 RFC 1952 **多成员 `.warc.gz`** 压缩、流式解压（`InflateScratch` 复用与 `scan_members_while`）、CRC-32/ISIZE 校验与压缩字节范围索引。
- 纯 MoonBit MD5 / SHA-1 / SHA-256 / SHA-384 / SHA-512、Base32 / Base64 / Hex、HTTP/1.x Chunked & `Content-Length` 实体提取、RFC 3986 URI 归一化、SURT、CDXJ、11 列 CDX、`revisit` 溯源、零依赖 PKWARE ZIP `STORE`/ZIP64、**WebRecorder WACZ 1.1.1** 二进制 `.wacz` 打包/验真与 **Sans-IO HTTP `206 Range` 远程时光机**，以及 **FineWeb 级 AI 语料清洗、SimHash/MinHash LSH 近似去重**与 RFC 8259 JSONL 导出。

### 明确非目标 (Explicit Non-Goals)
- **不包含网络爬虫与套接字 I/O**：采用 Sans-IO 边界，不内置 HTTP 客户端或异步网络调度（远程 `.wacz` HTTP `206` 时光机仅输出确定性 `RemoteRangeRequest`，由调用方驱动 `fetch` 或任意 HTTP 客户端）。
- **不包含本地磁盘持久化与 HTML DOM 重写**：不直接读写磁盘，也不对 HTML/CSS/JS 执行 URL 重写。

---

## 模块架构 / Package Architecture

| 包名 (Package) | 路径 | 核心职责与公开接口 |
| --- | --- | --- |
| `XinOrigin/moon_warc` | [`moon_warc.mbt`](moon_warc.mbt) | 根门面 API：`library_version`、`new_reader`、`new_gz_reader`、`parse_archive`、`scan_archive`、`scan_archive_gz`、`encode_archive`、`encode_record_gz`、`encode_archive_gz`、`parse_archive_gz`、`record_http_exchange`、`record_http_exchange_gz`、`build_cdxj_index`、`validate_archive`、`resolve_revisits`、`segment_record`、`reassemble_segments`、`filter_records`、`extract_subset`、`export_cdx11`、`export_jsonl`、`build_wacz_manifests`、`build_wacz_pages_jsonl`、`package_wacz`、`verify_wacz`、`decode_html_entities`、`extract_html_text`、`extract_html_title`、`tokenize_shingles`、`hash64_fnv1a`、`simhash64_opt`、`simhash64`、`hamming_distance64`、`simhash_hex`、`new_simhash_index`、`minhash_signature`、`minhash_jaccard`、`new_minhash_lsh_index`、`detect_script_language`、`default_corpus_config`、`new_corpus_pipeline`、`build_corpus`、`export_corpus_jsonl`、`sample_corpus_warc_bytes`、`default_remote_session_limits`、`new_remote_wacz_session`、`simulate_remote_wacz_replay`、`sample_archive_bytes` |
| `XinOrigin/moon_warc/gzip` | [`gzip/`](gzip/) | 纯 MoonBit RFC 1951 DEFLATE (`inflate_raw` / `deflate_raw` 含 Dynamic Huffman `BTYPE=2`、RFC 1951 §3.2.2 完整/空动态哈夫曼校验、32 KiB 可挂起流式 `InflateStream`)、越界/溢出防护 `Crc32Hasher` / `crc32`、RFC 1952 多成员 `GzipMemberStream`（`reset` 可选限流覆写）/ `compress` / `decompress` / `scan_members_while` |
| `XinOrigin/moon_warc/zip` | [`zip/`](zip/) | 零依赖 PKWARE APPNOTE ZIP `STORE`（`Method=0`, `GPFlag=0x0800`, `extra_field_length=0`, 条件 ZIP64）编码器 `encode_store_zip`、采用零拷贝 `BytesView` 存储并提供 `extract_view` / `read_range_view` / `DEFLATE` 提取的 `ZipArchive`，以及 `range_plan.mbt` 远程 EOCD/ZIP64/CD/LFH HTTP `206` `ByteRange` 规划器 |
| `XinOrigin/moon_warc/digest` | [`digest/`](digest/) | `md5`、`sha1`、`sha256`、`sha384`、`sha512`、`Md5Hasher`/`Sha1Hasher`/`Sha256Hasher`/`Sha384Hasher`/`Sha512Hasher`、`base32_encode/decode`、`base64_decode`、`hex_encode/decode`、`format/parse/verify_warc_digest` |
| `XinOrigin/moon_warc/surt` | [`surt/`](surt/) | `parse_uri`、`normalize_uri`、`canonical_uri`、`uris_equivalent`、`to_surt`、`ParsedUri`、`SurtError` |
| `XinOrigin/moon_warc/http_payload` | [`http_payload/`](http_payload/) | `parse_http_request`、`parse_http_response`、`decode_chunked`、`extract_entity_body`、`header_value` |
| `XinOrigin/moon_warc/header` | [`header/`](header/) | `WarcVersion`、`WarcType`、`WarcDate`（`parse`、`parse_cdxj_timestamp`）、`WarcHeader`（CRLF 安全序列化、`Int64` `content_length`） |
| `XinOrigin/moon_warc/codec` | [`codec/`](codec/) | `ReaderLimits`、`WarcReader`（`reset(base_offset~)` 复用与 2 GiB `sticky_err` 防护）、`WarcGzReader`、`scan_all`、`scan_all_gz`、`parse_all`、`parse_all_gz`、`encode_record/all/_gz`、`build_http_exchange`、`encode_http_exchange_gz` |
| `XinOrigin/moon_warc/cdxj` | [`cdxj/`](cdxj/) | `CdxjEntry`、`CdxjIndex`（私有排序切片 + `Int64` 偏移、只读访问器与 `lookup_*`） |
| `XinOrigin/moon_warc/validate` | [`validate/`](validate/) | `validate_archive`、`ValidationReport`、`Diagnostic`（34 诊断码）、`resolve_revisits` |
| `XinOrigin/moon_warc/pipeline` | [`pipeline/`](pipeline/) | §9 `segment_record` / `reassemble_segments`、`ArchiveFilter` / `extract_subset`、`export_cdx11`、`export_jsonl`、`WaczManifests` / `build_wacz_manifests`、`build_wacz_pages_jsonl`、`package_wacz`、`verify_wacz`、Sans-IO HTTP `206` 远程 `.wacz` 时光机（`WaczRemoteSession` / `simulate_remote_wacz_replay`） |
| `XinOrigin/moon_warc/corpus` | [`corpus/`](corpus/) | FineWeb 级 AI 语料清洗与去重引擎：`extract_html_text`、`extract_html_title`、`decode_html_entities`、`detect_script_language`、`tokenize_shingles`、`simhash64` / `SimHashIndex`、`minhash_signature` / `MinHashLshIndex`、`CorpusPipeline`、`build_corpus`、`export_corpus_jsonl`、`sample_corpus_warc_bytes` |
| `XinOrigin/moon_warc/cmd/main` | [`cmd/main/`](cmd/main/) | 端到端命令行演示程序（覆盖 plain、multi-member `.warc.gz`、AI 语料清洗去重与远程 `206` `.wacz` 时光机，`native` / `js` 输出字节一致） |
| `XinOrigin/moon_warc/examples/crawler_to_rag` | [`examples/crawler_to_rag/`](examples/crawler_to_rag/) | 爬虫 HTTP 会话捕获 -> `WarcGzReader` -> WACZ 1.1.1 -> Remote 206 & FineWeb AI 语料 RAG JSONL 实战示例（`native` / `js` 一致） |

---

## 快速开始 / Quick Start

```bash
export PATH="$HOME/.moon/bin:$PATH"

# 类型检查与零告警 Lint
moon check --warn-list '@a' --target all

# 格式与 .mbti 接口契约检查
moon fmt --check && moon info

# 运行四目标全量测试（包含 README.mbt.md 可执行文档测试）
moon test --warn-list '@a' --target all

# 运行爬虫到 RAG 示例与原生微基准测试
moon run examples/crawler_to_rag --target native
moon bench --release --target native

# 运行 CLI 演示、示例、Python 差分预言机与全量验收门禁
./scripts/verify_all.sh
```

### 真实文件 CLI 快速上手 / Real-file CLI Quickstart

仓库自带真实小样本 [`docs/sample-cli.warc.gz`](docs/sample-cli.warc.gz)（4 条记录：`warcinfo` / `request` / 2×`response`，含 1 条可清洗 HTML）与 [`docs/sample-timemachine.wacz`](docs/sample-timemachine.wacz)。30 秒内用你自己的 `.warc` / `.warc.gz` / `.wacz` 跑起来：

```bash
# 1. 识别格式并查看记录数、类型分布与偏移摘要（支持 --json）
moon run cmd/moon-warc --target native -- inspect docs/sample-cli.warc.gz

# 2. 校验 ISO 28500 合规性（--strict 默认 / --compat 兼容已知生产者怪癖；退出码 0 合法 / 1 校验失败 / 2 用法或 I/O 错误）
moon run cmd/moon-warc --target native -- validate docs/sample-cli.warc.gz --json

# 3. 打包为 WACZ 1.1.1
moon run cmd/moon-warc --target native -- pack docs/sample-cli.warc.gz -o /tmp/sample-cli.wacz
```

打包后用 `moon run cmd/moon-warc --target native -- verify /tmp/sample-cli.wacz` 验真；`inspect docs/sample-timemachine.wacz` 可直接查看 WACZ 样本。其他子命令：`index <file> [--format cdxj|cdx11] [-o out]`、`clean <file> -o out.jsonl`、`--help`、`--version`。CLI 位于独立包 `cmd/moon-warc`（`native` / `js` / `wasm` 目标；`wasm-gc` 不编译，避免影响四端库测试），`.warc` / `.warc.gz` 以 64 KiB 分块流式喂入 `WarcReader` / `WarcGzReader`，不整包读入内存。

---

## 多目标验证矩阵与基准测试 / Verification & Benchmarks

本仓库通过 [`scripts/verify_all.sh`](https://github.com/XinOrigin/moon-warc/blob/main/scripts/verify_all.sh) 与 [`.github/workflows/ci.yml`](https://github.com/XinOrigin/moon-warc/blob/main/.github/workflows/ci.yml) 严格验证（`v0.8.6` 代码/制品 `main` 基线 Ubuntu / macOS / Windows 三系统 `moon check` / `moon test --target all` 全绿 [Run `#48496020547`](https://github.com/XinOrigin/moon-warc/actions/runs/48496020547)，CLI/Oracle/包洁净度/Apache-2.0 §4(d) 门禁运行于 `ubuntu-latest` CI 与本地 `verify_all.sh`；92.37 MiB 吞吐基线于 `v0.5.0` 腾讯云 CNB `16 vCPU / 32 GiB` `Linux x86_64` 实测），共 **354 项**测试（含模块单元测试/Fuzz/白盒/流式/ZIP/WACZ/Remote 206/AI 语料清洗去重/ISO 28500 载荷摘要与 §9 末段完整性回归 + **3 个 `README.mbt.md` 可执行文档测试**）+ **10 个 `moon bench` 原生基准**（`v0.8.5` M4 实测，核心运行时在 `v0.8.6` 未改动），覆盖全部 **14 个包**：

| 编译目标 / 外部基线 / 门禁 | 实测结果 | 端到端稳态流水线吞吐 (`--release`, 腾讯云 CNB `16C32G` `AMD EPYC 9754`, Dynamic Huffman `BTYPE=2`, `92.37 MiB`) |
| --- | --- | --- |
| **`native`** (纯 MoonBit) | **354 passed** + **10/10 `moon bench`** | **`76.26 MiB/s`** (`steady 1.211 s`, `wall 1.235 s` · 压缩 `118,906 B` = **`73.7%`**) |
| **`wasm-gc`** (纯 MoonBit) | **354 passed** | **`68.42 MiB/s`** (`steady 1.350 s`, `wall 1.393 s` · 压缩与 `native` 比特一致) |
| **`js`** (纯 MoonBit) | **354 passed** | **`43.76 MiB/s`** (`steady 2.111 s`, `wall 2.217 s`) |
| **`wasm`** (纯 MoonBit) | **354 passed** | **`31.74 MiB/s`** (`steady 2.910 s`, `wall 2.969 s`) |
| *外部基线*: CPython (`zlib` + `hashlib` C 扩展) | 同机同语料基线 | `184.19 MiB/s` (`0.501 s`, `gzip -6` `118,547 B` = **`73.4%`** · 与本库仅差 359 B / 0.3%) |
| **浏览器三后端竞技场** (`docs/index.html` Tab 8) | 零导入 `WasmGC` vs `Wasm 1.0` vs `JS` | 5 组标准负载 + 自定义拖入文件，产物体积对比、实时 `µs/iter` & `MiB/s` 柱状图与 100% 比特级一致校验和（0 `innerHTML`） |
| **CLI + 示例** (`cmd/main` + `crawler_to_rag`) | `native` / `js` 逐字节一致 | 含 `.warc.gz` 多成员、分片 `WarcGzReader`、HTTP 会话捕获、二进制 `.wacz` 打包验真与 RAG JSONL |
| **Python 差分预言机** | **通过（exit 0）** | 对照 `hashlib`、`base64`、`zlib.crc32`、`gzip -9` 动态哈夫曼、`scan_archive_gz`、7B 分片 `WarcGzReader`、**`zipfile.ZipFile.testzip()` + `wabac.js` 零额外 RTT Range `.wacz`**、**`@corpus` AI 语料清洗/SimHash-MinHash 去重**、**`@pipeline.simulate_remote_wacz_replay` HTTP `206` 单成员切片解压**与 `json` |
| **包洁净度** (`moon package --list`) | **零泄漏** | 通过 [`.moonignore`](https://github.com/XinOrigin/moon-warc/blob/main/.moonignore) 排除 `scripts/`、`docs/`、`PROJECT_PROPOSAL.md`、`AI_USAGE.md` 等非包文件 |

> 详细基准测试方法与 `moon bench` / 四端各指标数据请见：[`docs/BENCHMARKS.md`](https://github.com/XinOrigin/moon-warc/blob/main/docs/BENCHMARKS.md)；ISO 28500 载荷摘要与 §9 分片重组加固验证与 `warcio` 双向互操作实测请见：[`docs/REMEDIATION_v0.8.2.md`](https://github.com/XinOrigin/moon-warc/blob/main/docs/REMEDIATION_v0.8.2.md)。

---

## 开源协议 / License

本项目采用 [Apache-2.0](LICENSE) 开源协议发布；涉及规范参考与随仓库分发的 `moonbitlang/core`（International Digital Economy Academy / IDEA）编译产物归属声明见 [`NOTICE`](NOTICE) 与 [`docs/NOTICE`](https://github.com/XinOrigin/moon-warc/blob/main/docs/NOTICE)。
