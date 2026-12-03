# moon-warc 项目申报书

## 基本信息
- 项目名称：`moon-warc`（包名 `XinOrigin/moon_warc`）
- 参赛者：`XinOrigin`
- 联系方式：GitHub @XinOrigin（技术交流走仓库 Issues，个人联系信息见报名表）
- GitHub 仓库链接：https://github.com/XinOrigin/moon-warc （`mooncakes.io`：https://mooncakes.io/docs/XinOrigin/moon_warc · 在线浏览器演示：https://xinorigin.github.io/moon-warc/ ，当前版本 `v0.7.1`）
- 项目方向与通用性说明：协议解析 / 网页归档与大模型语料数据基础设施。ISO 28500 WARC 与多成员 `.warc.gz`、WACZ 1.1.1、CDXJ/SURT 以及 FineWeb 级网页语料清洗与去重是网页归档、爬虫快照与大模型网页语料管线的通用标准基础设施；内核采用零第三方依赖的 Sans-IO 设计，仅依赖 `moonbitlang/core`，同一套代码编译覆盖 `wasm`、`wasm-gc`、`js` 和 `native` 四个目标，已在本地 macOS `arm64` 与腾讯云 CNB `16C32G` Linux `x86_64`（`moonc v1.0.0-rc1`）双平台通过 **285 项**四端 `--deny-warn` 测试（14 个包）、**9 项** `moon bench --release` 微基准、92.37 MiB 四端与 CPython `zlib`/`hashlib` 基线对照（Dynamic Huffman `BTYPE=2` 压缩 `118,906 B`，`native 76.26 MiB/s`、`wasm-gc 68.42 MiB/s`）与在线 CSP 加固浏览器工作台及实时 HTTPS `206 Range` 时光机验证。
- 原创与移植说明：原创项目，非移植项目，不涉及其他开源项目代码移植（无原移植项目名称与来源链接）；参照 ISO 28500:2009/2017、RFC 1951、RFC 1952、RFC 9110/9112、FIPS 180-4、RFC 4648、PKWARE APPNOTE ZIP、SURT/CDXJ、WebRecorder WACZ 1.1.1、Charikar SimHash / MinHash LSH 与 RFC 8259 从零设计与实现，采用 `Apache-2.0` 协议。

## 项目简介
`moon-warc` 是一个纯 MoonBit 实现的 ISO 28500（WARC 1.0/1.1）、多成员 Dynamic-Huffman `.warc.gz`、WebRecorder WACZ 1.1.1（含 Sans-IO HTTP `206 Range` 远程时光机）与 FineWeb 级 AI 语料清洗/去重库。对照 `mooncakes.io` 既有 `xiaojing012/moon-warc`（`0.1.0`，在其 `docs/limitations.md` 中明确聚焦基础 WARC/1.1 帧且无 `.warc.gz` 与 SHA 摘要计算），本项目补齐了生产级网页归档与大模型语料流水线的全套核心能力：`WARC/1.0+1.1` 与多成员 `.warc.gz` 增量分片编解码（`WarcReader` + 基于 32 KiB 滑窗 `InflateStream` 的 `WarcGzReader` + `scan_archive_gz`，支持 `Int64` >2 GiB 偏移与 `ReaderLimits`）、纯 MoonBit RFC 1951 DEFLATE/LZ77（含零分配 `DeflateScratch` Dynamic Huffman `BTYPE=2` 压缩与 `InflateScratch` 多成员解压复用）及 CRC-32、HTTP/1.x 分块负载拆解、纯 MoonBit SHA-1/SHA-256 验真、`String::lexical_compare` SURT/CDXJ 二分检索、22 码合规诊断与 `revisit` 溯源、§9 分片重组、爬虫 HTTP 会话捕获 `record_http_exchange_gz`、零依赖 `zip/` PKWARE `STORE`/ZIP64 与二进制 WACZ 1.1.1 打包/验真、Sans-IO HTTP `206 Range` 远程 `.wacz` 时光机（`zip/range_plan.mbt` + `WaczRemoteSession` / `simulate_remote_wacz_replay`）、FineWeb 级 AI 语料引擎 `corpus/`（`O(N)` HTML 清洗与实体解码、透明 `Content-Encoding: gzip`/`deflate` 解压、Unicode 脚本语种识别、质量打分与纯 `UInt64` 64-bit Charikar SimHash 4-Band LSH + 64-perm MinHash LSH 近似去重）、CDX-11/RFC 8259 JSONL 导出、[`examples/crawler_to_rag/`](examples/crawler_to_rag/) 示例及升级版浏览器离线巡检台与实时 206 演示。

## 预期使用场景
1. 浏览器端离线查看、校验与远程 HTTP `206` 时光机回放（已交付上线 [`docs/index.html`](docs/index.html)）：无需上传服务器，在浏览器本地调用 MoonBit 编译生成的纯前端引擎解压多成员 Gzip、校验 SHA-1/SHA-256 与 ISO 28500 合规性、执行 SURT/`lookup_closest` 检索、在线体验 FineWeb 级 AI 语料清洗与去重，并直接通过 HTTP `206 Partial Content` 对托管于 GitHub Pages / 对象存储的 `.wacz` 按需拉取单条记录，在 `<iframe sandbox="">` 中安全预览而无需下载全包。
2. JS / Wasm / Native 爬虫采集、WACZ 打包与 LLM 语料清洗：爬虫直接调用 `record_http_exchange_gz` 落盘符合 Common Crawl 惯例的 `.warc.gz`；下游利用 `scan_archive_gz` / `WarcGzReader` 恒定内存扫描，调用 `package_wacz` / `verify_wacz` / `build_wacz_manifests` 生成兼容 `ReplayWeb.page` 的完整二进制 WACZ 1.1.1 包，并直接通过 `corpus/`（`CorpusPipeline` / `build_corpus` / `export_corpus_jsonl`）完成 HTML 噪声剥离、语种与质量过滤、SHA-256 精确去重及 SimHash/MinHash 近似去重后导出大模型预训练 JSONL（参考 [`examples/crawler_to_rag/`](examples/crawler_to_rag/)）。
3. 归档入库审计与超大记录分片处理：通过 `validate_archive` 核验强制头、UTC 公历日期、去分块后真实 `WARC-Payload-Digest` 与 `revisit` 溯源，并对超长记录执行 §9 切分与回拼验真。

## 拟实现的核心功能与迭代完成情况
截至 `v0.7.1`（14 个包，含独立 `zip/` 容器/Range 规划包与 `corpus/` AI 语料清洗去重包，完成四路对抗安全审计 `3 P0 + 23 P1` 加固），已全部交付并通过四端 **285 项测试**（含单测/Fuzz/白盒/流式/ZIP/WACZ/Remote 206/AI 语料清洗去重/安全加固负例 + 3 `README.mbt.md` 可执行文档测试）与 **9 项 `moon bench --release` 微基准**：
- 解析与序列化 ISO 28500 `WARC/1.0` / `WARC/1.1`、8 类标准类型、折叠头、CRLF 注入防护、严格闰年日期与 `Int64` >2 GiB 流偏移。
- 双 Sans-IO 增量读取器（`WarcReader` + 基于恒定 32 KiB 滑窗 `InflateStream`/`GzipMemberStream` 的 `WarcGzReader`）与零数组回调 `scan_archive` / `scan_archive_gz`；纯 MoonBit RFC 1951 DEFLATE（Stored `BTYPE=0` / Fixed `BTYPE=1` / 零分配 Dynamic Huffman `BTYPE=2`，压缩率 `73.7%` 逼近 C `gzip -6` `73.4%`）与 RFC 1952 `.warc.gz`（支持 `scan_members_while`、`FEXTRA`/`FNAME`/`FCOMMENT`/`FHCRC`、`max_output_bytes` / `max_compressed_bytes` 防护）及 `record_http_exchange_gz`。
- 纯 MoonBit SHA-1/SHA-256 + RFC 9112 Chunked 解码、`String::lexical_compare` SURT/CDXJ/CDX-11、零依赖 `zip/` PKWARE `STORE`/ZIP64 与 WebRecorder WACZ 1.1.1 二进制打包/验真（`package_wacz` / `verify_wacz` / `build_wacz_pages_jsonl` / `build_wacz_manifests`）、Sans-IO HTTP `206 Range` 远程 `.wacz` 时光机（`zip/range_plan.mbt` + `WaczRemoteSession` / `simulate_remote_wacz_replay`）、FineWeb 级 AI 语料清洗与 SimHash/MinHash 去重引擎（`corpus/`）、§9 分片重组、`export_jsonl` / `export_corpus_jsonl`、`examples/crawler_to_rag`、已启用的 3-OS GitHub Actions CI（[`.github/workflows/ci.yml`](.github/workflows/ci.yml) 与 [`docs/ci.yml.example`](docs/ci.yml.example)）、Python 差分预言机与 [`AI_USAGE.md`](AI_USAGE.md) 透明披露。

后续节奏：
- 已启用 3-OS（Ubuntu / macOS / Windows）GitHub Actions 工作流（[`.github/workflows/ci.yml`](.github/workflows/ci.yml)），并完成 `mooncakes.io` 发布准备与十一月赛结项闭环，持续迭代面向 Q2 季度与年度奖评优。
