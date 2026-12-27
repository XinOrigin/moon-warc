# moon-warc 项目申报书

## 基本信息
- 项目名称：`moon-warc`（包名 `XinOrigin/moon_warc`）
- 参赛者：`XinOrigin`
- 联系方式：GitHub @XinOrigin（技术交流走仓库 Issues，个人联系信息见报名表）
- GitHub 仓库链接：https://github.com/XinOrigin/moon-warc （`mooncakes.io`：https://mooncakes.io/docs/XinOrigin/moon_warc · 在线浏览器演示：https://xinorigin.github.io/moon-warc/ ；准备发布 `v0.9.0`，尚未发布到 `mooncakes.io`）
- 项目方向与通用性说明：协议解析 / 网页归档与大模型语料数据基础设施。ISO 28500 WARC 与多成员 `.warc.gz`、WACZ 1.1.1、RFC 3986 / RFC 5952 / CDXJ / SURT 以及 FineWeb-inspired 网页语料清洗与去重是网页归档、爬虫快照与大模型网页语料管线的通用标准基础设施。内核采用零第三方依赖的 Sans-IO 设计，同一套源码编译覆盖 `wasm`、`wasm-gc`、`js` 和 `native` 四个目标（详见 [BENCHMARKS.md](https://github.com/XinOrigin/moon-warc/blob/main/docs/BENCHMARKS.md) 与 [EVIDENCE.md](https://github.com/XinOrigin/moon-warc/blob/main/docs/EVIDENCE.md)）。
- 原创与移植说明：原创项目，非移植项目，不涉及其他开源项目代码移植（无原移植项目名称与来源链接）；参照 ISO 28500、RFC 1951/1952、RFC 9110/9112、RFC 1321/FIPS 180-4、RFC 4648、RFC 3986/5952、PKWARE APPNOTE ZIP、SURT/CDXJ、WACZ 1.1.1、Charikar SimHash/MinHash LSH 与 RFC 8259 从零实现，采用 `Apache-2.0` 协议；随仓分发的浏览器 JS/Wasm 产物基于 MoonBit 官方标准库 `moonbitlang/core` 编译，已在 [NOTICE](https://github.com/XinOrigin/moon-warc/blob/main/NOTICE)、[docs/NOTICE](https://github.com/XinOrigin/moon-warc/blob/main/docs/NOTICE) 与 `docs/moon_warc_web.js` 完整保留 IDEA 归属及 Go Authors Eisel-Lemire/bigint/rand、V8、fdlibm、musl、SunPro、FreeBSD 版权、BSD 条件与免责声明。

## 项目简介
`moon-warc` 是纯 MoonBit 实现的 ISO 28500（WARC 1.0/1.1）、多成员 Dynamic-Huffman `.warc.gz`、WebRecorder WACZ 1.1.1（含零拷贝验真与 Sans-IO HTTP `206 Range` 远程时光机）及 FineWeb-inspired AI 语料清洗与去重库。对照 `mooncakes.io` 既有 `xiaojing012/moon-warc@0.1.0`（已提供 WARC/1.1 流式读写、索引与分片，但在其 `docs/limitations.md` 中明确不做内嵌 HTTP 解析、不做哈希计算且未实现 `.warc.gz`/CDXJ/WACZ），本项目补齐端到端能力：
- **流式编解码与 RFC 1951/1952**：支持 `WARC/1.0+1.1` 与多成员 `.warc.gz` 增量流式解码（恒定 32 KiB 滑窗、2 GiB 溢出安全防护与缓冲区复用）及零分配 Dynamic Huffman 压缩。
- **密码学验真与协议索引**：纯 MoonBit `MD5` / `SHA-1` / `SHA-256` / `SHA-384` / `SHA-512` 摘要（严格入口 fail-closed，巡检对未知扩展算法报 Warning）、HTTP/1.x 分块/长度拆解、RFC 3986/5952 URI 与 IPv6 归一化、SURT/CDXJ/CDX-11 索引、40 个合规诊断码、§9 分片重组与环路安全 `revisit` 溯源。
- **WACZ 1.1.1、远程 206 与 AI 语料管线**：零拷贝 `zip/` PKWARE `STORE`/ZIP64 与 WACZ 1.1.1 打包验真、Sans-IO HTTP `206 Range` 远程 `.wacz` 时光机、FineWeb-inspired `corpus/` 清洗与 SimHash/MinHash LSH 多语种去重（示例见 `examples/crawler_to_rag/`），以及浏览器三后端竞技场（`WasmGC` vs `Wasm 1.0` vs `JS`）。
- **真实文件 CLI 与互操作**：`cmd/moon-warc` 提供 `inspect` / `validate` / `index` / `pack` / `verify` / `clean` / `replay`（`--json`、退出码 0/1/2、`--strict`/`--compat`、目录批处理、远程 HTTP 206 回放）；`fixtures/interop/` 提供 24 个真实夹具与 `scripts/verify_interop.py`，与 `warcio 1.8.2`、`wacz 0.6.0`、`cdxj-indexer 1.5.0` 对照；支持 WARC/0.17、WACZ MD5 清单、CDX-11 去摘要前缀、SURT 非 ASCII 与 CC WET `conversion`，差异公开记录在 `docs/INTEROP.md`。

## 预期使用场景
1. **浏览器离线巡检与远程 HTTP `206` 时光机**（https://xinorigin.github.io/moon-warc/ ）：本地解压多成员 Gzip、校验 5 种摘要与 ISO 28500 合规性、体验语料清洗去重与三后端性能竞技场，并按 `Range` 拉取远程 `.wacz` 单条快照安全预览，无需下载全包。
2. **爬虫归档与大模型语料管线**：将 HTTP 会话直接落盘 `.warc.gz`，恒定内存扫描并打包为 `ReplayWeb.page` 兼容 WACZ 1.1.1，或经由 `corpus/` 剥离 HTML 噪声、过滤语种质量与近似去重后导出预训练 JSONL。
3. **归档入库审计与超大记录分片**：核验强制头、UTC 公历日期、去分块后真实 `WARC-Payload-Digest` 与 `revisit` 溯源，并对超长记录执行 §9 切分与回拼验真；对真实生产者怪癖可用 `--compat` 显式降级为 Warning，默认 strict 不放宽。

## 拟实现的核心功能与迭代完成情况
截至准备发布的 `v0.9.0`（14 个包，已完成多轮对抗审计、29 份 PoC 加固、24 个真实互操作夹具、B01–B20 确定性 fuzz、三后端竞技场、瘦身 50.3% 至 40,649 行、可执行验证模型/门禁，以及 MCP-first v0.9 的 12 工具、stdio + Streamable HTTP、30/30 stdio 验收），已通过四端 **771 项测试**（`--warn-list '@a'`，0 告警；main `b8c61dc`；wasm-gc 694）与 **10 项原生微基准**（`moon bench --release --target native`，rc3 10/10）：
- 解析与序列化 ISO 28500 `WARC/1.0` / `WARC/1.1`、8 类标准类型、折叠头、CRLF 注入防护、严格闰年日期与 `Int64` >2 GiB 流偏移。
- 双 Sans-IO 增量读取器与回调扫描；纯 MoonBit RFC 1951 DEFLATE（Stored / Fixed / Dynamic Huffman）与 RFC 1952 `.warc.gz`（超限保护、CRC-32 溢出防护与采集写入）。
- 纯 MoonBit **MD5 / SHA-1 / SHA-256 / SHA-384 / SHA-512** 摘要 + RFC 9112 Chunked/`Content-Length` 解码、SURT/CDXJ/单遍 CDX-11、零拷贝 WACZ 1.1.1 打包/验真、Sans-IO HTTP `206 Range` 远程时光机、FineWeb-inspired AI 语料清洗与 SimHash/MinHash LSH 去重、§9 分片重组、RFC 8259 JSONL 导出、真实文件 CLI、3-OS CI、Python 差分预言机、24 个真实互操作夹具、`verification/` 形式化/并发/不变量模型、`tools/gates/` 自动化门禁、`docs/mcp/` v0.9 架构冻结 + `mcp/` stdio Spike 与 [AI_USAGE.md](https://github.com/XinOrigin/moon-warc/blob/main/AI_USAGE.md)。
- 工具链：最低支持 `moonc v1.0.0-rc3`（PR #23 适配 16 个不透明 struct 并重生成 `.mbti`）；旧 `v0.10.22` / `v1.0.0-rc1` / `rc2` 未验证。
- 性能口径：rc3 主机 92.37 MiB 四端吞吐 native 61.09 / wasm-gc 56.66 / js 16.41 / wasm 27.48 MiB/s（CPython raw 180.18）；真实 WARC 上慢于 C 后端 warcio/FastWARC，卖点是纯 MoonBit 零 FFI 四端可移植（详见 `docs/BENCHMARKS.md`）。

后续节奏与增量边界：
- 11 月 28 日 `v0.5.2` 基线（11 月验收未通过）已包含基础流式 Gzip/Digest/Index/WACZ 清单；按群内组委会讨论指引拟以**十二月期实质性新增代码架构 `v0.6.0–v0.9.0`**申报本期有效增量（最终参赛赛道及原记录更新/重报路径以个人 11 月回执与组委会当期审核为准）：新增 `zip/` 零拷贝二进制 PKWARE `STORE`/ZIP64 与 WACZ 1.1.1、Sans-IO HTTP `206` 远程时光机、无栈 32 KiB 滑窗 `InflateStream`、`corpus/` FineWeb-inspired 清洗与 SimHash/MinHash LSH 去重、严格验真入口 5 算法 fail-closed 验真、三后端 Arena、真实文件 CLI（`replay`/批处理/`--compat`）、24 个真实互操作夹具、WARC/0.17/WACZ MD5/CDX-11/SURT 非 ASCII 互操作与 strict/compat 双轨校验（四端单测由 `v0.5.2` 的 211 增至 **771**；十二月阶段完成 −50.3% 瘦身、形式化/并发/不变量验证与自动化门禁，准备发布的 `v0.9.0` 完成 MCP-first v0.9 的 12 工具、stdio + Streamable HTTP 与 30/30 stdio 验收）。并在 [NOTICE](https://github.com/XinOrigin/moon-warc/blob/main/NOTICE)、[docs/NOTICE](https://github.com/XinOrigin/moon-warc/blob/main/docs/NOTICE) 与 `docs/moon_warc_web.js` 完整保留 IDEA 及 Go/V8/fdlibm/musl/SunPro/FreeBSD 再分发声明。
- 明确边界与不做什么见 [docs/LIMITATIONS.md](https://github.com/XinOrigin/moon-warc/blob/main/docs/LIMITATIONS.md)：不支持 ARC、Zstd/LZ4/Brotli、WACZ 发布者签名、分布式处理与完整 FineWeb 复现。
