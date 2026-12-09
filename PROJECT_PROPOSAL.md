# moon-warc 项目申报书

## 基本信息
- 项目名称：`moon-warc`（包名 `XinOrigin/moon_warc`）
- 参赛者：`XinOrigin`
- 联系方式：GitHub @XinOrigin（技术交流走仓库 Issues，个人联系信息见报名表）
- GitHub 仓库链接：https://github.com/XinOrigin/moon-warc （`mooncakes.io`：https://mooncakes.io/docs/XinOrigin/moon_warc · 在线浏览器演示：https://xinorigin.github.io/moon-warc/ ，当前版本 `v0.8.5`）
- 项目方向与通用性说明：协议解析 / 网页归档与大模型语料数据基础设施。ISO 28500 WARC 与多成员 `.warc.gz`、WACZ 1.1.1、RFC 3986 / RFC 5952 / CDXJ / SURT 以及 FineWeb 级网页语料清洗与去重是网页归档、爬虫快照与大模型网页语料管线的通用标准基础设施；内核采用零第三方依赖的 Sans-IO 设计，仅依赖 `moonbitlang/core`，同一套代码编译覆盖 `wasm`、`wasm-gc`、`js` 和 `native` 四个目标：`v0.8.5` 已通过 **354 项**四端 `--warn-list '@a'` 测试（14 个包；`v0.8.5` `main` 基线 Ubuntu / macOS / Windows 3-OS CI 全绿 PR #19 Run `#47992960415`，延续腾讯云 CNB `16C32G` Linux `x86_64` `moonc v1.0.0-rc1` 基线）、**10 项** `moon bench --release` 微基准、92.37 MiB 四端与 CPython `zlib`/`hashlib` 基线对照（Dynamic Huffman `BTYPE=2` 压缩 `118,906 B`，`native 76.26 MiB/s`、`wasm-gc 68.42 MiB/s`）、WebRecorder 官方 `warcio`/`wacz`/`cdxj-indexer` 双向互操作与在线 CSP 加固浏览器工作台、**三后端实时性能竞技场（`WasmGC` `326,162 B` vs `Wasm 1.0` `415,522 B` vs `JS` `2,232,689 B`）**及实时 HTTPS `206 Range` 时光机验证。
- 原创与移植说明：原创项目，非移植项目，不涉及其他开源项目代码移植（无原移植项目名称与来源链接）；参照 ISO 28500:2009/2017、RFC 1951、RFC 1952、RFC 9110/9112、RFC 1321、FIPS 180-4、RFC 4648、RFC 3986/5952、PKWARE APPNOTE ZIP、SURT/CDXJ、WebRecorder WACZ 1.1.1、Charikar SimHash / MinHash LSH 与 RFC 8259 从零设计与实现，采用 `Apache-2.0` 协议（随仓分发的浏览器 JS/Wasm 产物基于 MoonBit 官方标准库 `moonbitlang/core` 编译，已按 Apache-2.0 第 4(d) 项及 BSD/MIT 条款在 [`NOTICE`](NOTICE)、[`docs/NOTICE`](docs/NOTICE) 与 [`docs/moon_warc_web.js`](docs/moon_warc_web.js) 完整保留 IDEA 归属及 Go Authors Eisel-Lemire/bigint/rand、V8、fdlibm、musl、SunPro、FreeBSD 版权、BSD 条件与免责声明）。

## 项目简介
`moon-warc` 是一个纯 MoonBit 实现的 ISO 28500（WARC 1.0/1.1）、多成员 Dynamic-Huffman `.warc.gz`、WebRecorder WACZ 1.1.1（含零拷贝 `BytesView` 验真与 Sans-IO HTTP `206 Range` 远程时光机）与 FineWeb 级 AI 语料清洗/去重库。对照 `mooncakes.io` 既有 `xiaojing012/moon-warc`（`0.1.0`，在其 `docs/limitations.md` 中明确聚焦基础 WARC/1.1 帧且无 `.warc.gz` 与 SHA 摘要计算），本项目提供生产级网页归档与大模型语料流水线的端到端核心能力：
- **流式编解码与 RFC 1951/1952**：支持 `WARC/1.0+1.1` 与多成员 `.warc.gz` 增量流式解码（恒定 32 KiB 滑窗 `InflateStream`、2 GiB 溢出安全防护与缓冲区复用）及零分配 Dynamic Huffman (`BTYPE=2`) 压缩。
- **密码学验真与协议索引**：纯 MoonBit `MD5` / `SHA-1` / `SHA-256` / `SHA-384` / `SHA-512` fail-closed 摘要验真、HTTP/1.x 分块/长度拆解、RFC 3986/5952 URI 与 IPv6 归一化、`String::lexical_compare` SURT/CDXJ/CDX-11 索引、34 码合规诊断、§9 分片重组与环路安全 `revisit` 溯源。
- **WACZ 1.1.1、远程 206 与 AI 语料管线**：零拷贝 `zip/` PKWARE `STORE`/ZIP64 与 WACZ 1.1.1 打包验真（`STORE` 峰值内存 ~1×）、Sans-IO HTTP `206 Range` 远程 `.wacz` 时光机、FineWeb 级 `corpus/` 清洗引擎（`O(N)` HTML5/Win-1252/流式 `deflate`+Adler-32/语种质检/SimHash 4-Band LSH + MinHash LSH 多语种去重）、[`examples/crawler_to_rag/`](examples/crawler_to_rag/) 及浏览器三后端竞技场（`WasmGC` vs `Wasm 1.0` vs `JS`）。

## 预期使用场景
1. 浏览器端离线查看、三后端实时性能对拍与远程 HTTP `206` 时光机回放（已交付上线 [`docs/index.html`](docs/index.html)）：无需上传服务器，在浏览器本地调用 MoonBit 编译生成的纯前端引擎解压多成员 Gzip、校验 MD5/SHA-1/256/384/512 与 ISO 28500 合规性、执行 SURT/`lookup_closest` 检索、在线体验 FineWeb 级 AI 语料清洗与去重，在 Tab 8 三后端实时性能竞技场中零导入同台对比 `WasmGC`、`Wasm 1.0` 与 `JS` 的产物体积、`µs/iter`、`MiB/s` 与 100% 比特级一致校验和（0 `innerHTML`），并直接通过 HTTP `206 Partial Content` 对托管于 GitHub Pages / 对象存储的 `.wacz` 按需拉取单条记录，在 `<iframe sandbox="">` 中安全预览而无需下载全包。
2. JS / Wasm / Native 爬虫采集、WACZ 打包与 LLM 语料清洗：爬虫直接调用 `record_http_exchange_gz` 落盘符合 Common Crawl 惯例的 `.warc.gz`；下游利用 `scan_archive_gz` / `WarcGzReader` 恒定内存扫描，调用 `package_wacz` / `verify_wacz` / `build_wacz_manifests` 生成兼容 `ReplayWeb.page` 的完整二进制 WACZ 1.1.1 包，并直接通过 `corpus/`（`CorpusPipeline` / `build_corpus` / `export_corpus_jsonl`）完成 HTML 噪声剥离、语种与质量过滤、SHA-256 精确去重及 SimHash/MinHash 近似去重后导出大模型预训练 JSONL（参考 [`examples/crawler_to_rag/`](examples/crawler_to_rag/)）。
3. 归档入库审计与超大记录分片处理：通过 `validate_archive` 核验强制头、UTC 公历日期、去分块后真实 `WARC-Payload-Digest` 与 `revisit` 溯源，并对超长记录执行 §9 切分与回拼验真。

## 拟实现的核心功能与迭代完成情况
截至 `v0.8.5`（14 个包；完成四轮对抗安全审计、29 份 PoC 与多 Agent P0/P1 加固清零、`warcio`/`wacz`/`cdxj-indexer` 双向互操作及三后端竞技场），已通过四端 **354 项测试**（`--warn-list '@a'`，`v0.8.5` `main` 基线 3-OS CI 全绿 PR #19 Run `#47992960415`）与 **10 项 `moon bench --release` 微基准**：
- 解析与序列化 ISO 28500 `WARC/1.0` / `WARC/1.1`、8 类标准类型、折叠头、CRLF 注入防护、严格闰年日期与 `Int64` >2 GiB 流偏移。
- 双 Sans-IO 增量读取器（`WarcReader` + 基于恒定 32 KiB 滑窗 `InflateStream`/`GzipMemberStream` 的 `WarcGzReader`）与回调 `scan_archive`/`scan_archive_gz`；纯 MoonBit RFC 1951 DEFLATE（Stored / Fixed / 零分配 Dynamic Huffman `BTYPE=2`，压缩率 `73.7%`）与 RFC 1952 `.warc.gz`（含超限保护、`Crc32Hasher` 溢出防护与 `record_http_exchange_gz`）。
- 纯 MoonBit **MD5 / SHA-1 / SHA-256 / SHA-384 / SHA-512** fail-closed 摘要验真 + RFC 9112 Chunked/`Content-Length` 解码、SURT/CDXJ/单遍 CDX-11、零依赖 `zip/` 零拷贝 WACZ 1.1.1 打包/验真、Sans-IO HTTP `206 Range` 远程时光机、FineWeb 级 AI 语料清洗与 SimHash/MinHash LSH 去重（`corpus/`）、§9 分片重组、RFC 8259 JSONL 导出、`examples/crawler_to_rag`、浏览器三后端竞技场、3-OS CI（[`.github/workflows/ci.yml`](.github/workflows/ci.yml)）、Python 差分预言机与 [`AI_USAGE.md`](AI_USAGE.md)。

后续节奏：
- 已重报 **12 月黑客松 · 新项目赛道**（11 月立项未过验收，按组委会指引在 12 月 4 日–9 日期间以实质性新增代码库继续申报：集中交付 `zip/` 零拷贝 WACZ 1.1.1、Sans-IO HTTP 206 远程时光机、`corpus/` FineWeb 清洗与 SimHash/MinHash LSH 去重、5 算法 fail-closed 验真与三后端 Arena，四端单测增至 **354/354**），[`.github/workflows/ci.yml`](.github/workflows/ci.yml) 已包含 Apache-2.0 §4(d) 与包卫生门禁（`v0.8.5` `main` 基线 3-OS CI 全绿 PR #19 Run `#47992960415`），并在根目录 [`NOTICE`](NOTICE)、[`docs/NOTICE`](docs/NOTICE) 与 [`docs/moon_warc_web.js`](docs/moon_warc_web.js) 完整保留 `moonbitlang/core` 上游 IDEA 归属及 Go/V8/fdlibm/musl/SunPro/FreeBSD 再分发声明。
