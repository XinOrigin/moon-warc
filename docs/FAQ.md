# 设计问答与技术说明 / Design FAQ (`v0.8.5`)

本文档记录 `XinOrigin/moon-warc` 在架构选型、MoonBit 语义细节、恒定 32 KiB 滑窗 `InflateStream` 与 `.warc.gz` 多成员 Dynamic Huffman 设计、零拷贝 PKWARE ZIP / 二进制 WACZ 1.1.1、Sans-IO HTTP `206 Range` 远程时光机、FineWeb 级 AI 语料清洗与 SimHash/MinHash 去重、浏览器三后端实时性能竞技场（`WasmGC` vs `Wasm 1.0` vs `JS`）、验证方法与 AI 使用披露上的 13 个常见问题。

---

### Q1：为什么选择实现纯 MoonBit 的 ISO 28500 WARC 与 `.warc.gz` 解析与管线库？生态查重情况如何？
- **生态定位与差异化**：MoonBit 生态中已有 `xiaojing012/moon-warc`（`0.1.0`），其 [`docs/limitations.md`](https://github.com/xiaojing012/moon-warc/blob/main/docs/limitations.md) 明确聚焦基础 `WARC/1.1` 帧解析，暂未实现 `.warc.gz`（Gzip/DEFLATE）、摘要计算（`SHA` deferred）、RFC 9112 Chunked 解码与导出管线。本项目截至 `v0.8.5` 已完整覆盖 `WARC/1.0+1.1`、纯 MoonBit 增量 MD5/SHA-1/SHA-256/SHA-384/SHA-512 与 Base32/Base64/Hex fail-closed 验真、恒定 32 KiB 可挂起 `InflateStream` / RFC 1951 §3.2.2 完整动态哈夫曼校验 / 多成员 Dynamic Huffman (`BTYPE=2`) `.warc.gz`、零依赖 `zip/` 零拷贝 `BytesView` PKWARE `STORE`/ZIP64 容器与二进制 WebRecorder WACZ 1.1.1（`package_wacz` / `verify_wacz`）、Sans-IO HTTP `206 Range` 远程 `.wacz` 时光机（`zip/range_plan.mbt` + `WaczRemoteSession` / `simulate_remote_wacz_replay`，支持密码学 CDXJ/WARC 绑定与 `RemoteSessionLimits`）、FineWeb 级 AI 语料清洗与 SimHash/MinHash LSH 去重引擎（`corpus/`）、RFC 9112 Chunked & `Content-Length` HTTP 实体提取、RFC 3986/5952 URI/IPv6 等价归一化、SURT/CDXJ/单遍 CDX-11 词法序索引、34 诊断码合规验证、`revisit` 溯源、§9 分片重组与单次 HTTP 解析 RFC 8259 JSONL 导出。
- **真实需求**：WARC 与多成员 `.warc.gz` 是 Internet Archive、Common Crawl 及大模型预训练网页语料库的标准载体。主流工具链依赖 Python/Java/C++，而 `moon-warc` 零第三方依赖，一次编写可编译到 `wasm`、`wasm-gc`、`js` 与 `native` 运行（含纯前端 [`docs/index.html`](https://xinorigin.github.io/moon-warc/) 离线分析台、实时 HTTPS `206 Range` 时光机与 Tab 8 浏览器三后端性能竞技场 `WasmGC` vs `Wasm 1.0` vs `JS`）。

### Q2：核心解析器 `WarcReader` 为什么采用 Sans-IO 设计，如何防范超大文件与畸形流？
- **跨四端零条件编译**：WASM 沙箱、浏览器 `ReadableStream`、Node/Deno JS 与 Native 文件句柄的 I/O 原语完全不同。Sans-IO 只负责状态机（`SeekHeader -> ReadPayload -> ReadTrailingCrlf`）和字节切片：`feed(BytesView)` 喂入、`next_record()` 增量产出、`finish()` 做 EOF 截断审计，`scan_archive` 支持逐条流式消费而无需将整文件 `Array[WarcRecord]` 驻留内存。
- **`Int64` 偏移、均摊压缩、缓冲复用与 `ReaderLimits`**：消费游标耗尽缓冲时会直接清空重置，仅在 `cursor >= 4096 && cursor >= remaining` 时触发 `compact_if_needed()` 压缩；同时通过 `header_scan_pos` 记录 `\r\n\r\n` 扫描水位、`checked_add_i64` 支持超过 2 GiB 的 `Int64` 流偏移，并内置可配置 `ReaderLimits`（默认头部 64 KiB、载荷 64 MiB）防御畸形未闭合头与超大记录。`v0.8.0` 进一步消除了 `WarcReader::feed` / `WarcGzReader::feed` 在 2 GiB 缓冲溢出时的 `abort()`（将 `LimitExceeded` 锁存到 `sticky_err` 并在出错后停止缓冲增长），并新增 `WarcReader::reset(base_offset~)` 在 `WarcGzReader` 跨 `.warc.gz` 成员时复用底层缓冲。

### Q3：`WARC-Block-Digest` 与 `WARC-Payload-Digest` 有何区别？遇到 HTTP Chunked 如何处理？
- **ISO 28500 语义差异**：`WARC-Block-Digest` 对记录体完整字节流（例如包含 `HTTP/1.1 200 OK` 状态行、HTTP 头和 chunk 帧）计算摘要；而对于 `response` 记录，`WARC-Payload-Digest` 必须穿透 HTTP 头与 `Transfer-Encoding: chunked` 分块边界，仅对**解码后的真实 HTTP 实体体（entity body）**计算哈希。
- **工程实现**：`http_payload::extract_entity_body()` 先解码 chunk 大小、`;ext=val` 分块扩展和末尾 trailer 头，再由 `codec::encode_record`（生成）和 `validate::validate_archive`（验真）共同调用，确保生成与审计完全闭环。

### Q4：为什么不能直接用 MoonBit 的 `String::compare` 做 SURT 排序、CDXJ 二分检索或时间范围过滤？
- **关键语言陷阱**：MoonBit 标准库中 `String::compare` 采用 **shortlex 序（先比字符串长度，同长度再比字典序）**，这会导致 `"k=v"` 排在 `"flag"` 之前，或者变长查询参数/SURT 键顺序错乱。
- **修复与锁定**：所有涉及规范字典序的位置——`surt::sort_query`、`cdxj::compare_entries` / `lower_bound_surt` 二分查找，以及 `pipeline` 中标准化 14 位时间戳比较——均显式调用 **`String::lexical_compare`**，并通过 Python `sorted()` 在差分预言机中逐行交叉验证。

### Q5：`md5`/`sha1`/`sha256`/`sha384`/`sha512` 以及 SimHash/MinHash 在 `wasm` / `wasm-gc` / `js` / `native` 上如何保证比特级一致？
- **确定性算术**：纯 MoonBit 实现的 RFC 1321 / FIPS 180-4 / RFC 3174 哈希器与 AI 语料指纹器在 [`digest/`](../digest/) 与 [`corpus/dedup.mbt`](../corpus/dedup.mbt) 中显式使用 32/64 位无符号整型（`UInt32` / `UInt64`）和定长掩码位运算，完全规避 JS 53-bit float 精度截断及有符号右移语义差异。
- **实测覆盖**：同一套包含 5 种密码学摘要、Dynamic Huffman、流式 `InflateStream`、PKWARE ZIP/WACZ、Remote HTTP `206`、AI 语料清洗与 SimHash/MinHash LSH、Fuzz 与安全负例的 **344 个测试用例**（覆盖全部 **14 个包**）在四大编译目标及 `Darwin arm64` / CNB `Linux x86_64` 双平台全部跑通（**10/10 `moon bench`**），CLI 与 `examples/crawler_to_rag` 在 `--target native` 与 `--target js` 下的 stdout 字节级一致，且浏览器端 Tab 8 三后端竞技场在 `WasmGC`、`Wasm 1.0` 与 `JS` 上实时核验 100% 比特级一致校验和。

### Q6：ISO 28500 §9 分片记录（`WARC-Segment-Number`）是如何解决 `auto_digest` 冲突的？
- 当一条超长 HTTP `response` 被 `segment_record` 切分为第 1 段（origin）和第 `2..N` 段（`continuation`）时，第 1 段的 `payload` 仅包含前 `max_segment_bytes` 字节，但协议要求其保留整个完整逻辑实体的 `WARC-Payload-Digest`。
- 在 [`codec/writer.mbt`](../codec/writer.mbt) 中，`encode_record` 会检测 `h.get("WARC-Segment-Number") is None`：未分片记录正常重算 Block + Payload 双摘要；分片记录仅重算当前分段自己的 `Content-Length` 与 `WARC-Block-Digest`，保留原逻辑 `WARC-Payload-Digest` 不被部分切片覆盖。待 `reassemble_segments()` 拼回全文后再执行整包实体摘要验真。

### Q7：`export_jsonl` 面向大模型预训练语料/检索场景做了哪些安全处理？
- **严格 RFC 8259 转义**：手写字符遍历转义 `\"`、`\\`、`\b`、`\f`、`\n`、`\r`、`\t` 以及 `< 0x20` 控制字节的 `\u00XX` 编码，并支持按 Unicode 标量字符数截断（`max_body_chars`），不会撕裂中文或 Emoji（如 `🌙`）多字节 UTF-8 序列。
- **二进制安全优雅降级**：仅当 MIME 属于文本类型（`text/*`、`application/json`、`application/xml`、`application/warc-fields`、`application/xhtml+xml`、`+json`、`+xml`）且 `@utf8.decode` 无错误时才提取 `"text"` 字段；遇到 PNG 等二进制负载或混合非 UTF-8 字节流时自动跳过 `"text"`，保证每行严格可被 Python `json.loads()` 解析。

### Q8：你们声称“零依赖”，是如何证明没有意外打包临时脚本或文档到发布包里的？
- [`moon.mod`](../moon.mod) 中无任何外部 `[deps]`，全仓库仅引用 `moonbitlang/core` 标准库。
- 通过 [`.moonignore`](../.moonignore) 严格排除 `scripts/`、`.github/`、`docs/`、`PROJECT_PROPOSAL.md`、`AI_USAGE.md` 与 `pkg-list.txt`。
- 本地验收门禁 [`scripts/verify_all.sh`](../scripts/verify_all.sh) 每次运行都会执行 `moon package --list` 并使用正则断言**未泄漏任何非包源码文件**。

### Q9：如何回应大赛规则中的“AI 辅助编程必须可解释、可审查、可验证”？
- **透明披露**：仓库根目录 [`AI_USAGE.md`](../AI_USAGE.md) 明确披露了 `v0.1.0`–`v0.2.0` 初始原型的高密度 AI 辅助过程，以及后续 `v0.2.1`–`v0.8.5` 的多轮安全与协议交叉审计（含 `v0.8.1–v0.8.3` 十一月验收整改与 `warcio`/`wacz`/`cdxj-indexer` 互操作、`v0.8.4` 29-PoC 5 算法 fail-closed/RFC 3986 加固及 `v0.8.5` 10-Agent P0 安全/规范/Arena 清零）、AI 语料与 HTTP `206` 远程 `.wacz` 演进、浏览器三后端竞技场、CNB `16C32G` Linux + 本地 macOS 双平台验证、`moonc v1.0.0-rc1` 弃用检查清理与真实拦错记录。
- **跨后端、覆盖率与 Python 对照**：通过四编译目标全量测试（**344 项**，覆盖全部 **14 个包**）+ **10 项** `moon bench --release`、`moon coverage analyze` 分支统计，并在 `native` & `js` 探针下由跨平台（Windows 兼容）[`scripts/verify_oracle.py`](../scripts/verify_oracle.py) 调用 Python 标准库（`hashlib`、`base64`、`zlib`、`gzip -9`、`zipfile`、`json`）核对摘要、动态哈夫曼、流式 `scan_archive_gz`、7B 分片 `WarcGzReader`、HTTP 会话捕获、WACZ 1.1.1 清单与二进制 PKWARE `STORE` `.wacz`（`zipfile.testzip()` + 零额外 RTT Range `gzip` 切片）、`@corpus` 独立 `SimHash(3)`/`MinHash(0.8)`/`ExactOnly` 去重及模板剥离，以及 `@pipeline.simulate_remote_wacz_replay` 3-RTT/4-RTT `AwaitCd` 单成员 HTTP `206` Range 解压与 `P0-01` 等长篡改切片拒收。
- **公共契约固化**：通过 `moon info` 生成并跟踪各包 `pkg.generated.mbti` 接口文件，`v0.2.1+` 已将 `WarcReader`、`WarcGzReader`、`Sha1Hasher`、`Sha256Hasher`、`CdxjIndex`、`SimHashIndex`、`MinHashLshIndex`、`CorpusPipeline` 与 `WaczRemoteSession` 内部可变字段收紧至包内私有（`v0.6.1` 进一步将 `ReaderState` 设为 `priv`）。

### Q10：多成员 `.warc.gz` 流式解码、Dynamic Huffman 压缩与 WACZ/爬虫对接达到了什么水平？
- **已全面交付至 `v0.8.5`**：
  1. **零分配 Dynamic Huffman (`BTYPE=2`) 与 `InflateScratch` 复用**：`deflate_raw(level >= 6)` 采用 O(1) 查找表、自适应哈希窗口、`DeflateScratch` 双队列+Kraft 限长哈夫曼构造，在 240 条多成员 `.warc.gz` 语料上将压缩体积从 `v0.4.0` 的 `136,056 B` (`84.3%`) 压降至 **`118,906 B` (`73.7%`)**（与 CPython `gzip -6` `118,547 B` 仅差 `359 B` / `0.3%`）；同时 `scan_members_while` + `InflateScratch` 复用使全流程在腾讯云 CNB `16C32G`（`Linux x86_64`, `moonc v1.0.0-rc1`）保持 **`native 76.26 MiB/s`**、**`wasm-gc 68.42 MiB/s`**、**`js 43.76 MiB/s`**、**`wasm 31.74 MiB/s`**。
  2. **恒定 32 KiB 可挂起流式 `InflateStream`、RFC 1951 §3.2.2 完整哈夫曼校验与 `O(M)` Member-Commit `WarcGzReader`**：`v0.6.0` 引入无栈 12 阶段 `InflateStream` / `GzipMemberStream` 驱动线性 `O(M)` 成员提交式 `WarcGzReader`；`v0.6.1` 严格加固各状态下的 `max_compressed_bytes` 限流、10..15-bit EOB 零余量输出边界与 CRC/ISIZE 优先报错；`v0.8.0` 进一步补齐 RFC 1951 §3.2.2 完整/空动态哈夫曼树校验（含距离表 `allow_empty`、单符号 len-1 支持及空距离表零挂起立即拒收）、`Crc32Hasher::update_fixed_array` 越界与 `Int32` 溢出防护、`GzipMemberStream::reset` 可选限流覆写以及 `WarcReader::reset(base_offset~)` 跨成员缓冲复用。
  3. **零拷贝二进制 WACZ 1.1.1、单遍导出、爬虫直录接口与零拷贝工作台**：内置独立 `zip/` 包（`v0.8.0` 升级为零拷贝 `BytesView` 存储并提供 `extract_view` / `read_range_view`，将 `STORE` 归档下的 `verify_wacz` 峰值内存由 2×–4× 降至 ~1×）与 `package_wacz` / `verify_wacz` / `build_wacz_pages_jsonl` / `build_wacz_manifests`，直接产出兼容 `ReplayWeb.page` / `wabac.js` 零额外 RTT Range 读取的 `PKWARE STORE` `.wacz` 二进制包（`v0.6.1` 严格拦截重复项、路径穿越、走私项与 LFH/CDFH 失配），配套单遍 `export_cdx11` 与单次 HTTP 解析 `export_jsonl`、[`examples/crawler_to_rag/`](../examples/crawler_to_rag/) 端到端示例、**10 项** [`moon_warc_bench_test.mbt`](../moon_warc_bench_test.mbt) 原生基准与零拷贝 `Uint8Array` 浏览器工作台 [`docs/index.html`](https://xinorigin.github.io/moon-warc/)。

### Q11：`v0.7.0`–`v0.8.5` 的 `corpus/` AI 语料清洗与 SimHash/MinHash 去重引擎如何支持中英文混合网页与安全防护？
- **线性 `O(N)` HTML5 加固清洗与有界 HTTP 解压 (`corpus/html.mbt`, `corpus/corpus.mbt`)**：在单遍扫描中以栈式嵌套跳过剥离 `<script>`、`<style>`、`<nav>`、`<footer>`、`<aside>`、`<header>` 与 `<svg>` 等模板噪声，支持 HTML5 RCDATA（`<title>`/`<textarea>`）、非空元素 `/>` 防误自闭合、<=64 KiB 带引号/无引号属性、短注释（`<!-->`/`<!--->`）、UTF-8 BOM 剥离、显式 `ISO-8859-1`/`Windows-1252` 字符集解码与 UTF-8 截断对齐，解码 18 种常见命名实体及十进制/十六进制数字字符引用（保持 UTF-16 代理对完整）；并对 HTTP `Content-Encoding: gzip`/`deflate` 执行流式有界前缀解压（`inflate_raw_prefix`，支持 >1.2 MiB 前缀提取与空 Stored 块炸弹阻断）、编码链深度限制及 RFC 1950 zlib Adler-32 校验（`UnsupportedEncoding` 由 `CorpusPipeline::unsupported_encoding_counts` 单独追踪）。
- **多语种统一 Shingling + 纯 `UInt64` 动态 LSH 去重 (`corpus/dedup.mbt`)**：`tokenize_shingles` 统一处理多语种字母分词与大小写折叠，同时对中日韩表意文字（CJK / 平假名 / 片假名）按单字切分生成滑动 n-gram，再通过纯 `UInt64` 可选 64-bit Charikar SimHash（`simhash64_opt` + 4-Band 16-bit 鸽巢 LSH，`max_hamming <= 3` 零漏报）与动态自动调参 64-置换 MinHash LSH（低阈值自动回退精确扫描以规避 `r=1` 退化分桶，支持 `ExactOnly` / `SimHash` / `MinHash` / `Hybrid` 模式）实现跨四端比特一致的近似去重，并结合 Unicode 脚本语种识别与窗口化 MATTR 词汇多样性（`unique_token_ratio`）输出干净的 RFC 8259 JSONL（`P1-01`..`P1-06`）。

### Q12：Sans-IO HTTP `206 Partial Content` 远程 `.wacz` 时光机如何在不下载全包的情况下安全回放任意历史快照？
- **两层 Sans-IO 分工 (`zip/range_plan.mbt` + `pipeline/wacz_remote.mbt`)**：底层 `zip/range_plan.mbt` 只基于远端文件总长度规划 `Range: bytes=start-end` 字节区间——先探测文件尾部 EOCD（含 ZIP64 Locator/Record），必要时补拉 Central Directory，拦截重叠 ZIP 项与截断 LFH ZIP64 extra 字段，再按目录项定位 Manifest 与 `archive/*.warc.gz` 的 Local File Header (`data_offset`，兼容 `py-wacz` 目录项、ZIP64 `0xffffffffU` `lfh:` 自动重试及非零 `extra_field_length` 自动重试）。
- **密码学绑定、资源护栏与极简往返**：`WaczRemoteSession` 在 `RemoteSessionLimits`（含累计 `total_manifest_bytes` 上限）下推进 `AwaitTail` ->（按需 `AwaitCd`）-> 批量 `AwaitManifests` -> `IndexReady`，在内存中验真 `datapackage-digest.json` / `datapackage.json` / `pages/pages.jsonl` 并建立 CDXJ 索引；回放单条 `.warc.gz` 成员时强制单成员、非分段单记录并 fail-closed 绑定校验字节长度、`WARC-Block-Digest`（截断记录及非空 `revisit` 必验）、去分块 `WARC-Payload-Digest`（5 算法支持，拒收 `sha999:` 及全无摘要）、CDXJ `digest`、SURT/URL、时间戳与 `WARC-Type`（`P0-01`/`P0-02`），在浏览器离线模拟器和实时 HTTPS GitHub Pages 演示中搭配严格 `206` 校验、`AbortController` 与 CSP 加固的 `<iframe sandbox="" srcdoc>` 安全隔离预览。

### Q13：`v0.8.0–v0.8.5` 的浏览器三后端实时性能竞技场（`WasmGC` vs `Wasm 1.0` vs `JS`）与零冗余拷贝优化是如何工作的？
- **零导入三后端同台实时竞速（[`docs/index.html`](https://xinorigin.github.io/moon-warc/) Tab 8）**：[`scripts/build_web_demo.py`](../scripts/build_web_demo.py) 从同一份零依赖 MoonBit 核心分别以 `--target wasm-gc --release` 与 `--target wasm --release` 编译零导入 [`docs/moon_warc_arena_gc.wasm`](moon_warc_arena_gc.wasm)（`325,205 B`）与 [`docs/moon_warc_arena_wasm.wasm`](moon_warc_arena_wasm.wasm)（`414,316 B`），与 [`docs/moon_warc_web.js`](moon_warc_web.js)（`2,186,602 B`）在浏览器本地针对 5 组标准协议负载及用户自定义拖入文件执行实时压测，直接展示三端产物体积、`µs/iter` 与 `MiB/s` 柱状图，并核验三端输出校验和 100% 比特级一致（全程零 `innerHTML`）。
- **零冗余拷贝与单遍热路径优化**：`ZipArchive` 内部切换为零拷贝 `BytesView` 存储并开放 `extract_view` / `read_range_view`，`verify_wacz` 在 `STORE` 归档下直接零拷贝校验，将峰值内存占用由 2×–4× 降至 ~1×；`WarcGzReader` 借助 `WarcReader::reset(base_offset~)` 跨成员复用解析缓冲；`export_cdx11` 与 `export_jsonl` 分别重构为单遍与单次 HTTP 解析单 `StringBuilder` 实现（输出逐字节不变），并新增第 10 项原生微基准 `bench: export_cdx11 + export_jsonl (single-pass)` 纳入回归守护。
