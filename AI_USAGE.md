# AI 使用声明与可解释性说明 / AI Usage & Explainability Disclosure

为响应 MoonBit Hackathon 2026 官方规则中关于 **“AI 辅助开发需做到可解释、可审查、可独立验证”** 的要求，本文档透明披露 [`XinOrigin/moon-warc`](https://github.com/XinOrigin/moon-warc) 开发过程中的 AI 协助方式，以及人工审查与自动化验证机制。

---

## 1. AI 协助范围 (How AI Assisted)

本项目在设计与开发过程中使用了 AI 编码助手，主要辅助完成以下工作：
- **架构拆解与文档起草**：将 ISO 28500 WARC 规范拆分为职责正交的 14 个子包（`digest`、`gzip`、`zip`、`surt`、`http_payload`、`header`、`codec`、`cdxj`、`validate`、`pipeline`、`corpus`、根门面 `moon_warc`、`cmd/main` 与 `examples/crawler_to_rag`），并起草 README、项目说明、架构文档（[`docs/ARCHITECTURE.md`](docs/ARCHITECTURE.md)）、设计问答（[`docs/FAQ.md`](docs/FAQ.md)）与变更日志。
- **样板代码与边界测试生成**：辅助编写结构化测试集，包括 RFC 3174 / FIPS 180-4 / RFC 4648 标准向量测试、多切片尺寸流式状态机测试（[`codec/fuzz_test.mbt`](codec/fuzz_test.mbt)）、畸形与篡改报文负例测试（[`validate/negative_test.mbt`](validate/negative_test.mbt)）、ISO 28500 §9 分片重组与过滤导出及远程 HTTP `206` `.wacz` 状态机测试（[`pipeline/pipeline_test.mbt`](pipeline/pipeline_test.mbt)、[`pipeline/wacz_remote_test.mbt`](pipeline/wacz_remote_test.mbt)）、AI 语料 HTML 清洗与 SimHash/MinHash 去重测试（[`corpus/corpus_test.mbt`](corpus/corpus_test.mbt)）以及根门面集成测试（[`moon_warc_test.mbt`](moon_warc_test.mbt)、[`moon_warc_hardening_test.mbt`](moon_warc_hardening_test.mbt)）。
- **差分验证脚本与交互构建**：辅助构建 [`scripts/verify_oracle.py`](scripts/verify_oracle.py)（在 `native` 与 `js` 下调用 Python `hashlib`、`base64`、`zlib.crc32`、`gzip` 动态哈夫曼、`zipfile` 及 `json` 做双向差分对拍，覆盖 `@corpus` 与 `@pipeline.simulate_remote_wacz_replay`），以及 [`scripts/run_benchmarks.py`](scripts/run_benchmarks.py) 与 [`scripts/build_web_demo.py`](scripts/build_web_demo.py)（将 MoonBit 编译产出的零导入 `docs/moon_warc_arena_gc.wasm`、`docs/moon_warc_arena_wasm.wasm` 与 `docs/moon_warc_web.js` 接入 [`docs/index.html`](docs/index.html)，包含 Tab 8 浏览器三后端实时性能竞技场）。

---

## 2. 审查方式、确定性工程门禁与 Harness 实际拦错记录 (Verification & Defects Caught)

本项目 `v0.1.0`–`v0.2.0` 初始版本于 2026-11-25 在高密度 AI 辅助开发下完成，后续 `v0.2.1`–`v0.8.0` 经过完整的**多轮安全与协议交叉审计与缺陷清零**、`Int64` 位宽升级、多成员 `.warc.gz` 流式扩展、零分配 Dynamic Huffman (`BTYPE=2`) 与恒定 32 KiB 滑窗 `InflateStream`、零依赖 `zip/` 零拷贝 `BytesView` PKWARE `STORE`/ZIP64 与二进制 WACZ 1.1.1 支持、Sans-IO HTTP `206 Range` 远程 `.wacz` 时光机（`zip/range_plan.mbt`、`pipeline/wacz_remote.mbt`）、FineWeb 级 AI 语料清洗与 SimHash/MinHash 去重引擎（`corpus/`）、四路并发对抗安全加固、浏览器三后端实时性能竞技场（`WasmGC` vs `Wasm 1.0` vs `JS`）与 `P2`/`P3` 鲁棒性及零冗余拷贝优化、`moon coverage` 覆盖率加固及腾讯云 CNB `16C32G` Linux / 本地 macOS 双平台压测：

1. **Harness 实际发现并阻止的真实缺陷（具体案例）**：
   - **`String::compare` shortlex 排序语义陷阱**：单测 `surt_test.mbt` 早期暴露 MoonBit `String::compare` 按“先长度后字典序”比较，导致查询串 `"k=v"` 排在 `"flag"` 之前、长 URL 无法正确接入 CDXJ 二分边界。发现后在 [`surt/surt.mbt`](surt/surt.mbt)、[`cdxj/cdxj.mbt`](cdxj/cdxj.mbt) 与 [`pipeline/filter.mbt`](pipeline/filter.mbt) 全部切换为显式 `String::lexical_compare`，并用 Python `sorted()` 在 [`scripts/verify_oracle.py`](scripts/verify_oracle.py) 逐条锁死。
   - **ISO 28500 §9 Origin 记录被 `auto_digest` 覆写摘要**：分片测试发现第 1 段 Origin 的 `payload` 仅含截断前缀，若按未分片 HTTP 响应重新计算 `WARC-Payload-Digest` 会覆盖整包逻辑摘要，导致 `reassemble_segments` 校验失败；随后在 [`codec/writer.mbt`](codec/writer.mbt) 对 `WARC-Segment-Number` 记录保留逻辑实体摘要，由全包重组后再验真。
   - **`Int32` 流偏移溢出与畸形流无界缓存**：审计定位原 `Int32` 无法表达 >2 GiB WARC 归档偏移且 `WarcReader` 缺头/体上限；重构升级为 `Int64` + `ReaderLimits`，并在 `gzip/` 全部长度加法中引入减法防溢出边界检查。
   - **`v0.5.0` Dynamic Huffman 初版堆分配退化**：初版 Package-Merge 在每条 ~670 B WARC 成员上频繁拷贝嵌套 `Array[Int32]` 与 `32768` 哈希表，引发 `native` 降至 `16.49 MiB/s` 与 `wasm-gc` 超时；基准门禁捕获后彻底重写为 [`gzip/deflate.mbt`](gzip/deflate.mbt) 零分配 `DeflateScratch`（自适应哈希、`len_packed_lut`/`dist_lo_lut`/`dist_hi_lut`、Van Leeuwen 双队列 + Kraft 限长）与 [`gzip/inflate.mbt`](gzip/inflate.mbt) `InflateScratch` 跨成员复用，在压缩率降至 `118,906 B` (`73.7%`) 的同时恢复 `native 76.26 MiB/s` / `wasm-gc 68.42 MiB/s`。
   - **CNB 云端 `moonc v1.0.0-rc1` `--deny-warn` 捕获接口弃用告警**：本地 `moonc v0.10.22` 未提示的 `@buffer.Buffer::write_bytes` 在腾讯云 CNB `moonc v1.0.0-rc1` 下触发严格 `--deny-warn` 阻断；立即将全库 14 处调用迁移至 `write_bytesview(...[:])`，实现新旧编译器双端零告警通过。
   - **`examples/crawler_to_rag` HTTP Chunked 字节长度误算**：差分预言机早期校验指出内联 chunked 示例响应正文长度为 38 字节（`0x26`）而非 `0x24`，立即修正为 `"26\r\n"` 并验证去分块后 SHA-256 与 Python 一致。
   - **发布前对抗安全审计发现的 6 项边界缺陷（`v0.5.0` 压线清零）**：在最终封板前通过人工对抗审计捕获并修复了 `decode_chunked` 处理 `7fffffff\r\n\r\n` 时的 `Int32` 加法溢出 panic、`WarcGzReader` 未闭合压缩成员缺省限流及成员完成后未缩容、`export_jsonl` 误将 `revisit`/`continuation` 协议头导出为正文 `"text"`、`build_wacz_manifests` 未剥离 `warc_filename` 目录穿越前缀、`deflate_raw` 比特成本统计的 `Int32` 位宽上限，以及 `validate_archive` 中 `<...>` ID 包裹缺少内嵌空白/嵌套括号检查，并补齐 4 组专项负例单测。
   - **并发三维审计与 6 路单测矩阵捕获的 6 项 P0 漏洞 + 2 项脚本门禁隐患（`v0.5.1` 落地清零）**：通过 6 路并发代码审计（安全 / 性能 / 类型规范）与 6 路隔离单测工作流捕获并修复了多成员 `gzip::decompress` 聚合解压炸弹绕过、`WarcHeader::with_field` 先查找后洗脱引发的重复 `Content-Length` 与折叠头注入、`gzip/` 与 `segment_record` 中的 `Int32` 加法溢出、`inflate_raw` 负偏移越界与 `ByteSink` `abort()` 崩溃、`encode_record(auto_digest=false)` 长度失配走私，以及 `$HOME` 沙盒改写下 `verify_oracle.py` 找不到工具链的隐患，并新增 11 项回归与白盒单元测试。
   - **全链路安全与协议加固审计（`v0.6.1` 落地清零）**：消除 [`docs/index.html`](docs/index.html) 离线工作台 DOM XSS（将 `innerHTML` 改写为安全 DOM 节点与 `BigInt` 渲染），在 [`zip/zip.mbt`](zip/zip.mbt) 与 [`pipeline/wacz.mbt`](pipeline/wacz.mbt) 中拦截重复文件名、路径穿越与未清单化 ZIP 走私项，加固流式 Gzip/Codec 的 `max_compressed_bytes`、10..15-bit EOB、CRC/ISIZE 优先校验及 ZIP/WACZ LFH/CDFH 交叉验证与 Range 校验，并修复 [`scripts/verify_oracle.py`](scripts/verify_oracle.py) 压缩偏移对齐与跨文档版本/计数漂移。
   - **HTML 提取边界加固与双新引擎落地（`v0.7.0`）**：修复 `P2-05` HTML 提取器中带引号属性含 `>`、`<title-bar>`/`<title/>`/`<head>` 误匹配及脚本内伪标签陷阱，并补齐 `corpus/` 纯 `UInt64` SimHash/MinHash LSH 引擎与 `zip/range_plan.mbt` + `pipeline/wacz_remote.mbt` Sans-IO HTTP `206 Range` 远程 `.wacz` 时光机（同步清理 `P2-12` 示例与浏览器沙箱 `<iframe sandbox="">` 预览）。
   - **四路并发对抗交叉审计（`v0.7.1` 清零 `3 P0 + 23 P1 + 关键 P2/P3`）**：捕获并修复远程 HTTP `206` 回放缺少 CDXJ/WARC 密码学摘要与元数据绑定（`P0-01`）、多成员/无界资源放大与重叠 ZIP 项（`P0-02`）、HTTP `Content-Encoding` 无界解压与 RFC 1950 Adler-32 缺失（`P0-03`/`P1-07`/`P1-08`）、MinHash 静态分桶/SimHash 空文本零值碰撞/多语种分词与长文 TTR 衰减（`P1-01`..`P1-06`）、HTML5 RCDATA/栈式跳过/省略 `</head>`/属性与短注释/UTF-8 切分边界（`P1-09`..`P1-14`）、`py-wacz` 兼容与 LFH 重试（`P1-15`/`P1-16`/`P2-10`）、前端 CSP `srcdoc`/严格 `206`/`AbortController`/UMD 校验（`P1-17`..`P1-23`），以及根门面补齐、CLI/示例 `abort()` 失败退出 + 32 KiB 真实带宽节省演示和 Windows 兼容强化预言机（`P2-11`/`P2-16`/`P2-17`/`P3-06`）。
   - **浏览器三后端实时性能竞技场与 `P2`/`P3` 鲁棒性/零冗余拷贝清零（`v0.8.0`）**：在 [`docs/index.html`](docs/index.html) Tab 8 落地零导入 `WasmGC`（`docs/moon_warc_arena_gc.wasm`）vs `Wasm 1.0`（`docs/moon_warc_arena_wasm.wasm`）vs `JS`（`docs/moon_warc_web.js`）实时性能竞技场（5 组标准负载 + 自定义拖入文件、产物体积对比、`µs/iter` & `MiB/s` 柱状图与 100% 比特级一致校验和，保持 0 `innerHTML`）；同步完成 RFC 1951 §3.2.2 完整/空动态哈夫曼树校验与空距离表零挂起立即拒收（`P2-01`、`gzip/inflate.mbt` / `gzip/inflate_stream.mbt`）、`Crc32Hasher::update_fixed_array` 越界与 `Int32` 溢出防护（`P2-04`）、`GzipMemberStream::reset` 可选限流覆写（`P3-02`）、`WarcReader::feed` / `WarcGzReader::feed` 消除 2 GiB 溢出 `abort()`（`LimitExceeded` 锁存 `sticky_err`）与 `WarcReader::reset(base_offset~)` 跨成员缓冲复用（`P2-03`/`P2-07`）、`ZipArchive` 零拷贝 `BytesView` 视图使 `verify_wacz` 在 `STORE` 下峰值内存降至 ~1×（`P2-06`），以及单遍 `export_cdx11` 与单次 HTTP 解析 `export_jsonl`（`P2-07`）+ 第 10 项原生基准 `bench: export_cdx11 + export_jsonl (single-pass)`。

   - **自治差分 Fuzz 集群与三路异构审计闭环（`v0.8.0` 流式/整包同构加固）**：通过差分 Fuzz 探针与三路异构代码审计捕获并修复了 `WarcReader` vs `parse_all`/`scan_all` 在截断头窗口 `(max_header_bytes, max_header_bytes + 3]` 下的变体分歧（以 `\r\n\r\n` 真前缀后缀自动机 `committed_hdr_len = rem - k` 及 `finish()` 未消费帧先行判别达成全分块严格同构）、`WarcGzReader` vs `parse_all_gz` 在 `@gzip.LimitExceeded` 映射与压缩成员上限上的不对称、1 字节分片 `.warc.gz` 流中内层 WARC `HeaderError` 抢跑掩盖外层 Gzip `ChecksumMismatch`/`UnexpectedEof` 尾校验的时序缺陷（`pending_member_err` 延后至 `MemberEnd` 验签后提交），以及 `reassemble_segments` >2 GiB `Int64` 累加防溢出护栏。
2. **编译器静态契约、文档测试、覆盖率与零告警门禁**：
   - 运行 `moon check --deny-warn --target all` 确保全部 **14 个包**（含 `zip/` 与 `corpus/`）在 `moonc v0.10.22` 与 `v1.0.0-rc1` 下均零编译错误、零静态警告。
   - 运行 `moon fmt --check` 与 `moon info`，通过各包的 `pkg.generated.mbti` 追踪公共签名，并在 [`README.mbt.md`](README.mbt.md) 中提供由 `moon test` 直接编译运行的 **3 个 `` ```moonbit check `` 文档测试**（覆盖二进制 WACZ 1.1.1 打包与验真）。
   - 运行 `moon test --target native --enable-coverage && moon coverage analyze` 持续巡检未覆盖分支（`v0.5.0` 的 `295` 行在 `v0.5.1` 进一步下降至 **`286` 行**）。

3. **四目标矩阵一致性测试、`moon bench` 与跨平台外部基准测量**：
   - 全套 **300 项**四端测试（含模块单测/Fuzz/白盒/流式/ZIP/WACZ/Remote 206/AI 语料清洗去重/安全加固负例 + 3 项 `README.mbt.md` 文档测试）+ **10 项** [`moon_warc_bench_test.mbt`](moon_warc_bench_test.mbt) 原生 `@bench.T` 基准在 `wasm`、`wasm-gc`、`js` 与 `native` 四个后端及 CNB `16C32G` Linux `x86_64` 均实测全部通过（0 失败）。按 [`docs/BENCHMARKS.md`](docs/BENCHMARKS.md) 92.37 MiB 流水线实测压缩体积 `118,906 B` (`73.7%`，仅距 C `gzip -6` `118,547 B` 差 `359 B`)，稳态吞吐 **`native 76.26 MiB/s`**、**`wasm-gc 68.42 MiB/s`**、**`js 43.76 MiB/s`**、**`wasm 31.74 MiB/s`**（对比 CPython `zlib`+`hashlib` C 扩展 `184.19 MiB/s`）。

4. **Python 差分验证交叉校验**：
   - 通过跨平台（Windows 兼容）[`scripts/verify_oracle.py`](scripts/verify_oracle.py) 在 `native` 与 `js` 探针下调用 Python 标准库（`hashlib`、`base64`、`zlib`、`gzip`、`zipfile`、`json`）核对 SHA-1/SHA-256 Base32、双向 multi-member Dynamic Huffman `.warc.gz`（含 `gzip -9` 与 `FNAME`）、流式 `scan_archive_gz`、7 字节分片 `WarcGzReader`、爬虫 HTTP 会话捕获、WACZ 1.1.1 清单与二进制 PKWARE `STORE` `.wacz`（`zipfile.testzip()` + 零额外 RTT Range `gzip` 切片）、`@corpus` AI 语料清洗与独立 `SimHash(3)`/`MinHash(0.8)`/`ExactOnly` 去重（含 `hashlib.sha256` 对拍、HTML 实体解码与脚本/导航/页脚/侧栏剥离验证）、远程 HTTP `206` 3-RTT 与 4-RTT `AwaitCd` 单成员 `gzip.decompress` 切片 + `zipfile.testzip()` + `P0-01` 等长篡改切片拒收，以及 RFC 8259 JSONL 解析，并核验 CLI 与 `examples/crawler_to_rag` 在 `native`/`js` 下的输出逐字节一致且远程 `206` 展示 >65% 真实带宽节省。

---

## 3. 作者可解释性承诺 (Explainability Statement)

项目作者对仓库中每一份 `.mbt` 源码、`pkg.generated.mbti` 接口契约及测试断言均可独立解释其状态转换、错误处理分支、复杂度边界及对应的标准条款；所有构建与验证均可由第三方通过 [`scripts/verify_all.sh`](scripts/verify_all.sh) 一键复现。
