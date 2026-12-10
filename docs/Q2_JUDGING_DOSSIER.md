# `moon-warc` (`XinOrigin/moon_warc@0.8.6`) — MoonBit 2026 开源大赛 12 月迭代与评审导览包

> **仓库地址**：[`https://github.com/XinOrigin/moon-warc`](https://github.com/XinOrigin/moon-warc)（`Apache-2.0` · 核心源码独立原创 · 零外部 `[deps]` · 含完整 [`NOTICE`](../NOTICE) 与 [`docs/NOTICE`](NOTICE) 标准库与参考算法归属声明）
> **包注册中心**：[`XinOrigin/moon_warc`（mooncakes.io）](https://mooncakes.io/docs/XinOrigin/moon_warc)
> **当前演进版本**：`v0.8.6`（11 月 `v0.5.2` 立项未通过验收后，按群内组委会口头/书面沟通指引拟于 12 月 4 日–10 日在既有流式/摘要/索引/WACZ 清单基线上实施实质性架构重构与增量交付，实际参赛赛道及原记录更新/重报路径以个人 11 月回执与组委会当期审核为准：12 月核心增量为 `zip/` 零拷贝二进制 WACZ 1.1.1、Sans-IO HTTP `206` 远程时光机、`corpus/` FineWeb 语料清洗与 SimHash/MinHash LSH、`MD5`/`SHA-384`/`SHA-512` 严格验真入口、多 Agent P0/P1 加固及 `v0.8.6` Apache-2.0 §4(d)/构建/链接门禁收敛；`v0.8.6` 代码/制品 `main` 基线三系统 354/354 CI 全绿 [Run `#48496020547`](https://github.com/XinOrigin/moon-warc/actions/runs/48496020547)）
> **在线零安装演示与三后端竞技场**：[`https://xinorigin.github.io/moon-warc/`](https://xinorigin.github.io/moon-warc/)

---

## 一、项目一句话定位与核心差异化

### 一句话定位
**`moon-warc` 是纯 MoonBit、零第三方依赖的生产级网页归档与大模型语料数据基础设施**——从底层 RFC 1951/1952 压缩流与密码学摘要，到 ISO 28500 WARC 1.0/1.1、零拷贝二进制 WebRecorder WACZ 1.1.1、Sans-IO HTTP `206 Range` 远程时光机与 FineWeb 级 AI 语料清洗去重引擎，**一套源码原生编译覆盖 `wasm`、`wasm-gc`、`js`、`native` 四大目标并保持比特级一致**。

### 填补 MoonBit 生态空白（对比既有库）
`mooncakes.io` 既有同领域公开包 `xiaojing012/moon-warc@0.1.0` 已具备基础 `WARC/1.1` 流式读写、索引、校验与分片（据其文档自报四端 208 项测试），并在其 [`docs/limitations.md`](https://github.com/xiaojing012/moon-warc/blob/main/docs/limitations.md) 中明确说明尚未实现 `.warc.gz`（Gzip/DEFLATE）、密码学 SHA 摘要计算、HTTP 载荷解析及下游归档/语料生态。`XinOrigin/moon_warc@0.8.6` 在核心源码自研、零外部 `[deps]`（编译器内联标准库 `moonbitlang/core` 及参考 RFC/Go 改编算法均披露于 `NOTICE`）的前提下，补齐了**从采集、压缩、验真、索引、打包、按需回放到 LLM 语料清洗去重**的端到端能力：

| 对比维度 | `xiaojing012/moon-warc@0.1.0` | `XinOrigin/moon_warc@0.8.6`（本项目） |
| --- | --- | --- |
| **WARC 协议与大文件安全** | `WARC/1.1` 流式读写、索引、基础校验与分片 | **WARC 1.0 & 1.1**、严格 RFC 7230 字段名与 CRLF 校验、`Int64` >2 GiB 偏移、`ReaderLimits`（2 GiB 溢出 `sticky_err` 零 `abort()` + `WarcReader::reset` 复用）、CRLF 头注入防护 |
| **`.warc.gz` 多成员流式编解码** | 未实现 | 纯 MoonBit **Dynamic Huffman (`BTYPE=2`)** 压缩（`73.7%`，距 C `gzip -6` 仅差 `359 B`；含 RFC 1951 len `258` sym `285`）、RFC 1951 §3.2.2 完整/空动态哈夫曼校验、恒定 32 KiB 滑窗可挂起 `InflateStream` / `WarcGzReader`、`max_compressed_bytes` 实时早停 |
| **密码学摘要与 HTTP 拆解** | 文档标注 `SHA` deferred、不做 HTTP 解析 | 纯 MoonBit **MD5 / SHA-1 / SHA-256 / SHA-384 / SHA-512** + Base32/Base64/Hex 增量自动签发与 **严格验真入口 fail-closed 验真**（`validate_archive` 容错模式对未知扩展算法报 Warning）；二进制安全 HTTP/1.x 拆解 + **RFC 9112 Chunked & `Content-Length` 截断/TE 走私拦截/无体响应** |
| **容器打包、索引与远程回放** | 基础内存索引与校验 | **RFC 3986 / RFC 5952 URI/IPv6 等价归一化** + `String::lexical_compare` SURT/CDXJ `lookup_closest`、单遍 CDX-11/JSONL、**零拷贝 `BytesView` PKWARE `STORE`/ZIP64 二进制 WACZ 1.1.1（~1× 峰值内存，通过官方 `wacz validate`）**、**fail-closed 密码学数据绑定 Sans-IO HTTP `206` 远程时光机（非发布者数字签名；ZIP64 LFH 重试 + 累计清单限额 + 兼容 `py-wacz`/`cdxj-indexer`）**、34 诊断码 & §9 分片/孤立链核验、环路安全 `revisit` 溯源 |
| **AI 大模型语料管线** | 未实现 | 独立 **`corpus/`** 包：FineWeb 级 `O(N)` HTML5 加固清洗（非空自闭合防护、BOM、ISO-8859-1/Win-1252）、流式 `deflate`/`gzip` 前缀与 Adler-32、Unicode 语种与窗口化 MATTR 质检、纯 `UInt64` **SimHash (4-Band LSH) + 动态调参 MinHash LSH**（中英多语种 + CJK） |
| **质量验证与交互体验** | 自报四端 208 项测试 | **14 包 354/354 四端测试（`--warn-list '@a'`, 0 告警）** + **10/10 `moon bench`** + **`v0.8.6` `main` 三系统 `moon check`/`test --target all` 全绿（Run `#48496020547`）** + **`ubuntu-latest` CLI/Python 预言机/Apache-2.0 §4(d) 门禁** + **特定历史样本 `warcio`/`wacz`/`cdxj-indexer` 互操作** + **四轮红队与多 Agent P0/P1 对抗加固** + **浏览器离线工作台 & 三后端性能竞技场（0 `innerHTML`）** |

### 三大杀手级创新支柱
1. **支柱一 · FineWeb 级 AI 语料清洗与动态最优 LSH 去重引擎（`corpus/`）**：
   面向 Common Crawl / WARC 大模型预训练数据清洗场景，纯 MoonBit 实现线性 `O(N)` HTML5 RCDATA/非空自闭合防护/栈式跳过/短注释/UTF-8 BOM & Win-1252/UTF-8 边界加固清洗器、流式有界 HTTP `Content-Encoding: gzip`/`deflate`（`inflate_raw_prefix` + RFC 1950 Adler-32 验真）、Unicode 脚本语种识别与窗口化 MATTR 质量评分；采用纯 `UInt64` **可选 64-bit Charikar SimHash（4-Band 16-bit 鸽巢 LSH，`max_hamming <= 3` 零漏报）** + **动态自动调参 64-置换 MinHash LSH**（低阈值回退精确扫描规避 `r=1` 退化分桶），统一支持拉丁词与 CJK 表意文字切分，四端指纹比特级一致。
2. **支柱二 · 密码学验签的 Sans-IO HTTP `206 Partial Content` 远程 `.wacz` 时光机（`zip/range_plan.mbt` + `pipeline/wacz_remote.mbt`）**：
   无需下载整包 `.wacz`，通过纯 Sans-IO 状态机规划尾部 EOCD/ZIP64、Central Directory、Manifest 与单条 `.warc.gz` 成员的 `Range: bytes=s-e` 请求；回放阶段强制单成员非分段单记录、执行 `RemoteSessionLimits` 累计清单与线字节限流、自动重试 ZIP64 LFH，并对字节长度、`WARC-Block-Digest`（截断及非空 `revisit` 必验）、去分块 `WARC-Payload-Digest`、CDXJ `digest`、SURT/URL、时间戳与 `WARC-Type` 进行 fail-closed 数据绑定校验（非发布者签名认证），线上 GitHub Pages 合成 `56,112 B` 样本（内含 `48 KiB` 不可压缩二进制资产）实测回放 HTML 快照在**归档响应正文范围**（不含 HTTP 头/TLS/页面静态资源）可**节省 `88.3%–88.6%` 归档传输字节**（默认自动回放 `zh/guide.html` 省 `88.3%`，`index.html` 省 `88.5%` / `88.6%`；常规含少数大资产样本约为 `~2.1%`）。
3. **支柱三 · 浏览器真机三后端零导入实时性能竞技场（`WasmGC` vs `Wasm 1.0` vs `JS`）**：
   直观展现 MoonBit **“一套零依赖源码、多端极致编译”**的语言级优势：同一份 `moon-warc` 核心编译为零导入 **`moon_warc_arena_gc.wasm`（`318.5 KB` / `326,162 B`；`zlib gz9` `128,295 B`、GNU `gzip 1.13` `129,595 B`；原始体积较 JS 缩小 `6.85×`，传输 `gz9` 缩小 `2.12×` / GNU `2.10×`）**、零导入 **`moon_warc_arena_wasm.wasm`（`405.8 KB` / `415,522 B`；`zlib gz9` `184,893 B`、GNU `gzip 1.13` `185,482 B`；原始体积较 JS 缩小 `5.37×`）** 与零拷贝 `Uint8Array` **`moon_warc_web.js`（`2,180.4 KB` / `2,232,689 B`；`zlib gz9` `272,087 B`、GNU `gzip 1.13` `272,235 B`）**，在浏览器 [`docs/index.html`](https://xinorigin.github.io/moon-warc/) Tab 8 同台竞速 5 组标准协议负载及任意用户拖入的 `.warc`/`.warc.gz`/`.wacz` 文件，经 Node 实测全部 **7/7 负载 `parity=BIT_EXACT`**。

---

## 二、《章程 5.1 阶段三》9/9 硬指标验收证据表

截至 `v0.8.6`，本项目已 **9/9（100%）** 满足 MoonBit 2026 开源大赛（十二月新项目赛道重报与验收基准）全部硬指标，每一项均对应公开可核验实证：

| # | 《章程 5.1 阶段三》硬指标 | 达标状态 | 可点击实证链接与实测数据 |
| :-: | --- | :-: | --- |
| **1** | **公开开源仓库、原创实现与合规协议** | ✅ 已就绪 | [`XinOrigin/moon-warc`](https://github.com/XinOrigin/moon-warc) · [`LICENSE`](https://github.com/XinOrigin/moon-warc/blob/main/LICENSE)（`Apache-2.0`）· [`NOTICE`](https://github.com/XinOrigin/moon-warc/blob/main/NOTICE) · [`moon.mod`](https://github.com/XinOrigin/moon-warc/blob/main/moon.mod) 零外部 `[deps]`，核心源码独立编写（见 [`PROJECT_PROPOSAL.md`](https://github.com/XinOrigin/moon-warc/blob/main/PROJECT_PROPOSAL.md)） |
| **2** | **`mooncakes.io` 正式发版且构建洁净** | ✅ 已就绪 | [`mooncakes.io/docs/XinOrigin/moon_warc`](https://mooncakes.io/docs/XinOrigin/moon_warc)（随 `v0.8.6` tag + `moon publish` 同步）；[`.moonignore`](https://github.com/XinOrigin/moon-warc/blob/main/.moonignore) + CI `moon package --list` 断言零非包文件泄漏 |
| **3** | **语义化正式版本与完整变更日志** | ✅ 已就绪 | 对应 `v0.8.6`（[`moon.mod`](https://github.com/XinOrigin/moon-warc/blob/main/moon.mod)），[`CHANGELOG.md`](https://github.com/XinOrigin/moon-warc/blob/main/CHANGELOG.md) 完整记录 `v0.1.0` → `v0.8.6` 全部 20 个迭代版本 |
| **4** | **严格静态检查、格式规范与 `.mbti` 公共接口契约** | ✅ 已就绪 | `moon check --warn-list '@a' --target all` **0 错误 0 告警**；`moon fmt --check` 与 `moon info` 校验全部 14 个包 `pkg.generated.mbti` 零漂移；双兼容 `moonc v0.10.22` 与 `v1.0.0-rc1`/`rc2` |
| **5** | **全目标自动化测试与可执行文档测试** | ✅ 已就绪 | `moon test --warn-list '@a' --target all` 在 **`wasm` / `wasm-gc` / `js` / `native`** 全部四端本地 **354/354 通过**（覆盖 14 个包，含 [`README.mbt.md`](https://github.com/XinOrigin/moon-warc/blob/main/README.mbt.md) 中 3 项 `` ```moonbit check `` 文档测试） |
| **6** | **多平台自动化 CI 全绿** | ✅ 已就绪 | [`.github/workflows/ci.yml`](https://github.com/XinOrigin/moon-warc/blob/main/.github/workflows/ci.yml) 已升级 `--warn-list '@a'`、`docs/index.html` 版本一致校验、fail-closed 制品/NOTICE 字节等价门禁、Windows 安全 Python 探测及 Apache-2.0 §4(d) 检查；`v0.8.6` 代码/制品 `main` 基线在 **`ubuntu-latest`、`macos-latest`、`windows-latest`** 三系统 `moon check`/`test --target all` 全绿（[`Actions Run #48496020547`](https://github.com/XinOrigin/moon-warc/actions/runs/48496020547)，CLI/Oracle/打包与 `NOTICE` 门禁在 `ubuntu-latest` 运行） |
| **7** | **端到端可运行示例、CLI 与跨语言差分预言机** | ✅ 已达成 | [`cmd/main`](https://github.com/XinOrigin/moon-warc/tree/main/cmd/main) 与 [`examples/crawler_to_rag`](https://github.com/XinOrigin/moon-warc/tree/main/examples/crawler_to_rag) 在 `native`/`js` 逐字节一致；[`scripts/verify_oracle.py`](https://github.com/XinOrigin/moon-warc/blob/main/scripts/verify_oracle.py) 对拍 Python `gzip`/`hashlib`/`zipfile.testzip()`/3-RTT&4-RTT 206/`P0-01` 篡改拒收全绿；[`scripts/verify_all.sh`](https://github.com/XinOrigin/moon-warc/blob/main/scripts/verify_all.sh) 一键复现 |
| **8** | **量化性能基准与在线可交互实测演示** | ✅ 已达成 | **10/10** 原生 `@bench.T` 基准（[`moon_warc_bench_test.mbt`](https://github.com/XinOrigin/moon-warc/blob/main/moon_warc_bench_test.mbt)）+ 92.37 MiB 四端与 CPython 基线报告（[`docs/BENCHMARKS.md`](https://github.com/XinOrigin/moon-warc/blob/main/docs/BENCHMARKS.md)）；在线工作台与三后端竞技场 [`https://xinorigin.github.io/moon-warc/`](https://xinorigin.github.io/moon-warc/)（Pages Run [`#47279001161`](https://github.com/XinOrigin/moon-warc/actions/runs/47279001161)） |
| **9** | **完整工程文档与 AI 使用透明披露** | ✅ 已达成 | 齐备 [`README.mbt.md`](https://github.com/XinOrigin/moon-warc/blob/main/README.mbt.md)、[`docs/ARCHITECTURE.md`](https://github.com/XinOrigin/moon-warc/blob/main/docs/ARCHITECTURE.md)、[`docs/BENCHMARKS.md`](https://github.com/XinOrigin/moon-warc/blob/main/docs/BENCHMARKS.md)、[`docs/FAQ.md`](https://github.com/XinOrigin/moon-warc/blob/main/docs/FAQ.md) 与详实披露 Harness 拦错记录的 [`AI_USAGE.md`](https://github.com/XinOrigin/moon-warc/blob/main/AI_USAGE.md) |

---

## 三、评委 3 分钟在线实操演示剧本（零安装）

无需配置本地工具链，请评委直接在现代浏览器（支持 WasmGC 的 Chrome / Edge / Firefox / Safari）中打开：
👉 **[`https://xinorigin.github.io/moon-warc/`](https://xinorigin.github.io/moon-warc/)**

> 页面全程 **100% 浏览器本地零拷贝运行、零服务器上传、0 处 `innerHTML`**；打开页面即可先看到默认加载的 ISO 28500 `.warc.gz` 巡检台与 SURT / `lookup_closest` 检索栏。以下 3 步可在 **3 分钟内完整验真三大核心支柱**：

### 第 1 分钟：FineWeb 级 AI 语料清洗与 SimHash / MinHash 去重
1. **操作**：点击页面顶部操作栏 **`加载 AI 语料样例 .warc.gz`** 按钮，再点击下方选项卡 **`AI 语料清洗与去重 (FineWeb)`**（并可点击 **`执行语料清洗`**）。
2. **评委可观察到的实测现象**：
   - 该样例包含 **7 条 WARC 记录**（1 条 `warcinfo` + 1 条 `Content-Encoding: gzip` 英文长文 + 1 条中文长文 + 1 条改写日期并注入广告侧栏的英文镜像 + 1 条更换导航/页脚壳的中文完全镜像 + 1 条符号密集低质垃圾页 + 1 条 HTTP 404 错误页）。
   - 在默认 **`hybrid (Exact+SimHash+MinHash)`** 模式下，面板统计卡片即时给出分流结果：**保留 2 篇中英高质量文档**（`Kept`）、**精确去重 1 篇**（中文镜像剥壳后 SHA-256 命中 `Exact Dup`）、**近似去重 1 篇**（英文改写镜像命中 `Near Dup`）、**低质与 HTTP 404 自动过滤**（`Filtered`）。
   - 点击保留文档行查看右侧 **`清洗正文预览 / Clean Text`**：`<script>` 内的伪 `<title>Script Trap</title>`、`<style>`、`<nav>`、`<footer>` 已彻底剥离，`&mdash;` / `&#x1F680;` 实体正确解码，`Content-Encoding: gzip` 响应已透明解压。
   - **加分交互**：切换 **`去重模式 (dedup_mode)`** 为 `exact` / `simhash` / `minhash` 或调整 `语种过滤`（`en` / `zh`），再次点击 **`执行语料清洗`**，即可即时看到去重命中数变化，并可一键 **`下载 FineWeb JSONL`**。

### 第 2 分钟：真实 HTTPS HTTP `206 Partial Content` 远程 `.wacz` 时光机
1. **操作**：点击选项卡 **`HTTP 206 远程 .wacz 时光机`**，保持默认 URL `./sample-timemachine.wacz`（对应线上真实托管的 [`https://xinorigin.github.io/moon-warc/sample-timemachine.wacz`](https://xinorigin.github.io/moon-warc/sample-timemachine.wacz)，总大小 **`56,112 B`**，`gzip -9` `54,505 B`，服务端开启 `accept-ranges: bytes`），点击 **`真实 HTTP 206 远程拉取`**。
2. **评委可观察到的实测现象**：
   - 状态机在浏览器中向 GitHub Pages 发起真实 HTTP `Range: bytes=s-e` 分片请求（可同时打开浏览器 DevTools Network 面板验证全部为 `206 Partial Content`），依次完成尾部 EOCD 探测、WACZ 1.1.1 双层 SHA-256 清单验真与 CDXJ 索引构建，左侧列出 4 条归档快照（含 2026-10-01 与 2026-12-04 两个历史版本的英文主页、中文指南页及一条 `48 KiB` 不可压缩二进制资产 `dataset.bin`）。
   - 点击左侧任意一条 HTML 快照（例如 **`https://moonbit-archive.org/index.html`** 的 `2026-10-01` 或 `2026-12-04` 快照，或中文快照 **`https://moonbit-archive.org/zh/guide.html`**），触发**单条成员按需 206 回放**。
   - 观察上方统计卡与底部 **`HTTP 206 Range 实时请求轨迹`**：完整跳过包内 `48 KiB`（`49,152 B`）二进制资产，索引就绪后默认自动回放中文快照 `zh/guide.html`（`6,588 / 56,112 B`）显示节省带宽 **`88.3%`**，点击 `index.html`（`2026-12-04` `6,425 / 56,112 B` 或 `2026-10-01` `6,404 / 56,112 B`）分别显示节省 **`88.5%`** / **`88.6%`**；同时通过 `P0-01` 密码学 CDXJ/WARC 摘要与元数据绑定校验，并在下方 **`<iframe sandbox="">` + 严格 CSP（`default-src 'none'`）安全沙箱**中离线渲染原始历史页面。

### 第 3 分钟：浏览器三后端零导入实时性能竞技场（`WasmGC` vs `Wasm 1.0` vs `JS`）
1. **操作**：点击顶部按钮 **`三后端性能竞技场`**（或切换至 Tab 8 **`三后端性能竞技场 (WasmGC vs Wasm vs JS)`**），保持默认 **`全部 5 项基准连测`** 与 **`标准 200×`**（追求极速可选 **`快速 50×`**），点击 **`开始三后端同场竞技`**。
2. **评委可观察到的实测现象**：
   - 顶部四张状态卡直接展示三个 MoonBit `--release` 真实编译产物的体积与导入属性：
     - **`WasmGC` (`moon_warc_arena_gc.wasm`)**：**`318.5 KB`**（`326,162 B`；`zlib gz9` `128,295 B`、GNU `gzip 1.13` `129,595 B`），**零导入 (`IMPORTS: []`)**，原始体积仅为 JS 的 **`1/6.85`**（传输 `gz9` **`1/2.12`**）；
     - **`Wasm 1.0` (`moon_warc_arena_wasm.wasm`)**：**`405.8 KB`**（`415,522 B`；`zlib gz9` `184,893 B`、GNU `gzip 1.13` `185,482 B`），**零导入 (`IMPORTS: []`)**，原始体积仅为 JS 的 **`1/5.37`**；
     - **`JS` (`moon_warc_web.js`)**：**`2,180.4 KB`**（`2,232,689 B`，`gzip -9` `272,087 B`），零拷贝 `Uint8Array`。
   - 5 组标准协议负载（`0 · WARC/1.1 解析`、`1 · .warc.gz Dynamic Huffman 解压`、`2 · 64B 分片流式 WarcGzReader`、`3 · PKWARE STORE .wacz 打包+零拷贝验真`、`4 · FineWeb AI 语料+SimHash/MinHash`）在评委本机浏览器实时跑完，逐项绘出 **`µs/iter` & `MiB/s` 对比柱状图**，且 **`一致性校验 (Bit-Exact)`** 全线绿标显示 **`BIT_EXACT`**（三后端输出校验和 100% 比特级一致）。
   - **加分交互**：也可把任意本地 `.warc` / `.warc.gz` / `.wacz` 拖入顶部虚线框，在竞技场下拉菜单中选择 **`当前已加载文件实时对拍`** 进行真实用户文件三后端同场验真。

---

## 四、架构创新、性能实测与安全工程纵深

### 4.1 14 包严格无环 Sans-IO 分层架构

全仓库由 **14 个零外部依赖包**组成严格自底向上无环依赖图（DAG），所有底层协议与算子彻底剥离文件系统与网络套接字 I/O，确保在浏览器、WasmGC、Node/JS 与 Native 服务端零条件编译一致运行：

```mermaid
flowchart TD
  CMD["cmd/main (CLI Showcase)"] --> ROOT["moon_warc (Root Facade API)"]
  EX["examples/crawler_to_rag (End-to-End RAG Example)"] --> ROOT
  EX --> PIPE
  ROOT --> CODEC["codec (Sans-IO WarcReader / WarcGzReader / Limits)"]
  ROOT --> CDXJ["cdxj (Private Sorted Index & Binary Search)"]
  ROOT --> VAL["validate (34 Diagnostic Codes & Revisit Resolver)"]
  ROOT --> PIPE["pipeline (Sec 9 / Filter / CDX-11 / WACZ 1.1.1 / Remote 206 / JSONL)"]
  ROOT --> CORPUS["corpus (FineWeb HTML5 Cleaner / Lang & MATTR / SimHash & MinHash LSH)"]
  ROOT --> HDR["header (ISO 28500 WARC 1.0/1.1 Headers & UTC Date)"]
  ROOT --> DIG["digest (RFC 1321 MD5 / FIPS 180-4 SHA-1/256/384/512 & Base32/64/Hex)"]

  CORPUS --> CODEC
  CORPUS --> GZIP
  CORPUS --> HTTP
  CORPUS --> DIG
  CORPUS --> SURT
  CORPUS --> HDR

  PIPE --> CODEC
  PIPE --> ZIP["zip (Zero-Copy BytesView PKWARE STORE/ZIP64 & Remote 206 Range Plan)"]
  PIPE --> GZIP
  PIPE --> HTTP["http_payload (Binary-Safe HTTP/1.x, RFC 9112 Chunked & Content-Length)"]
  PIPE --> SURT["surt (RFC 3986/5952 URI Parser & Lexical SURT Canonicalizer)"]
  PIPE --> CDXJ
  PIPE --> DIG
  PIPE --> HDR

  VAL --> CODEC
  VAL --> DIG
  VAL --> HTTP
  VAL --> HDR
  VAL --> SURT

  CDXJ --> CODEC
  CDXJ --> SURT
  CDXJ --> HTTP
  CDXJ --> HDR

  CODEC --> GZIP["gzip (Dynamic Huffman BTYPE=2 / 32 KiB InflateStream / GzipMemberStream / CRC-32)"]
  CODEC --> DIG
  CODEC --> HTTP
  CODEC --> HDR

  ZIP --> GZIP
  GZIP --> CORE["moonbitlang/core (Zero External Dependencies)"]
  DIG --> CORE
  SURT --> CORE
  HTTP --> CORE
  HDR --> CORE
```

**关键 MoonBit 工程设计要点**：
- **显式 `String::lexical_compare` 规避 shortlex 陷阱**：MoonBit 标准库 `String::compare` 采用先长度后字典序，本项目在 `surt/`、`cdxj/`、`pipeline/` 全部显式使用 `String::lexical_compare` 并由 Python `sorted()` 差分锁死。
- **零冗余拷贝热路径（`v0.8.0`）**：`ZipArchive` 内部切换为零拷贝 `BytesView` 存储（`extract_view` / `read_range_view`），使 `verify_wacz` 在 `STORE` 归档下峰值内存由 **2×–4× 降至 ~1×**；`WarcGzReader` 借助 `WarcReader::reset(base_offset~)` 在 `.warc.gz` 成员间复用缓冲；`export_cdx11` 与 `export_jsonl` 重写为单遍 / 单次 HTTP 解析单 `StringBuilder`（输出逐字节一致）。
- **无符号定点算术跨端一致性**：`digest/`（SHA-1/256）与 `corpus/`（SimHash/MinHash LSH）全部使用 `UInt32` / `UInt64` 位运算，彻底规避 JS 53-bit 浮点精度截断及有符号右移跨后端偏差。

---

### 4.2 性能实测：四端吞吐、10 项原生微基准与三后端产物体积

#### (1) 四编译目标 92.37 MiB 端到端流水线稳态吞吐（CNB `16C32G` Linux `x86_64` 基线）
*测试基线：`v0.5.0` Dynamic Huffman (`BTYPE=2`)，腾讯云 CNB `16 vCPU / 32 GiB` (`AMD EPYC 9754`, `Linux x86_64`, `moonc v1.0.0-rc1`, `--release`)，240 条 ISO 28500 记录 × 150 轮（含明文解析 + SHA-256 + 批量 `.warc.gz` 解码 + 流式 `scan_archive_gz` + 150 次 CDXJ 重建与 7,500 次二分查询，合计 `92.37 MiB`）：*

| 编译目标 / 外部对照基线 | 稳态耗时 | 端到端稳态吞吐 | 240 条 `.warc.gz` 压缩体积 | 关键结论 |
| --- | ---: | ---: | ---: | --- |
| **`native`**（纯 MoonBit，零 C FFI） | `1.211 s` | **`76.26 MiB/s`** | **`118,906 B` (`73.7%`)** | 含 72k 成员解压（语料构建与压缩在计时循环外执行一次），纯源码零外部依赖 |
| **`wasm-gc`**（纯 MoonBit → WasmGC） | `1.350 s` | **`68.42 MiB/s`** | **`118,906 B` (`73.7%`)** | 达原生 **`89.7%`** 吞吐，压缩产物与 `native` 比特一致 |
| **`js`**（纯 MoonBit → JS） | `2.111 s` | **`43.76 MiB/s`** | **`118,906 B` (`73.7%`)** | 原生运行于浏览器与 Node.js |
| **`wasm`**（纯 MoonBit → Wasm 1.0） | `2.910 s` | **`31.74 MiB/s`** | **`118,906 B` (`73.7%`)** | 通用线性内存 Wasm 沙箱 |
| *外部基线*：CPython (`zlib`+`hashlib` C 扩展) | `0.501 s` | `184.19 MiB/s` | `118,547 B` (`73.4%`) | `moon-warc` Dynamic Huffman 压缩体积距 C `gzip -6` 仅差 **`359 B` (`0.3%`)** |

#### (2) 10/10 原生 `@bench.T` 微基准实测矩阵（`moon bench --release --target native`）
*注：严格区分两组历史实测基线——本地 Apple M4 `Darwin arm64`（`v0.8.5` 全套 `10/10` 实测，`v0.8.6` 未改动解析/压缩/编解码内核）与腾讯云 CNB `16C32G` Linux `x86_64`（`v0.5.0` 核心 5 项基线）：*

| # | `@bench.T` 微基准用例（`moon_warc_bench_test.mbt`） | Apple M4 `Darwin arm64`（`v0.8.5` 实测） | CNB `16C32G` Linux `x86_64`（`v0.5.0` 基线） |
| :-: | --- | ---: | ---: |
| 1 | `parse_archive` plain WARC/1.1 | **`33.05 µs ± 2.68 µs`** | `10.65 µs ± 17.27 ns` |
| 2 | `encode_archive_gz + parse_archive_gz` (Dynamic Huffman) | **`558.75 µs ± 57.50 µs`** | `139.98 µs ± 165.49 ns` |
| 3 | `scan_archive_gz` streaming (`InflateScratch`) | **`330.41 µs ± 77.66 µs`** | `64.05 µs ± 146.46 ns` |
| 4 | `sha256` FIPS 180-4 digest | **`41.42 µs ± 2.36 µs`** | `13.36 µs ± 6.34 ns` |
| 5 | `build_cdxj_index + lookup_closest` | **`19.27 µs ± 4.74 µs`** | `5.65 µs ± 9.59 ns` |
| 6 | `WarcGzReader` incremental `64B` chunked streaming | **`241.66 µs ± 38.45 µs`** | *`v0.6.0` 新增* |
| 7 | `package_wacz + verify_wacz` (`PKWARE STORE` + Range) | **`475.46 µs ± 81.73 µs`** | *`v0.6.0` 新增* |
| 8 | `build_corpus` (FineWeb HTML5 + SimHash/MinHash LSH) | **`1.18 ms ± 109.82 µs`** | *`v0.7.0` 新增* |
| 9 | `simulate_remote_wacz_replay` (HTTP `206` Range, >65% 省流) | **`174.10 µs ± 17.45 µs`** | *`v0.7.0` 新增* |
| 10 | `export_cdx11 + export_jsonl` (single-pass `v0.8.0`) | **`59.25 µs ± 5.16 µs`** | *`v0.8.0` 新增* |

#### (3) 浏览器三后端发布产物体积与一致性对比（`v0.8.6` `moonc v0.10.22+124d61d05` 重编实测）

| 线上静态产物（`https://xinorigin.github.io/moon-warc/`） | 编译目标 | 真实字节大小 | 相对 JS 体积优势 | Wasm 宿主导入 / 校验一致性 |
| --- | --- | ---: | ---: | --- |
| `moon_warc_arena_gc.wasm` | `--target wasm-gc --release` | **`326,162 B` (`318.5 KB` · `zlib gz9` `128,295 B` / GNU `129,595 B`)** | **原始 `6.85×` / 传输 `2.12×`** | `application/wasm` · **`IMPORTS: []`（零导入）** · 7/7 负载 `BIT_EXACT` |
| `moon_warc_arena_wasm.wasm` | `--target wasm --release` | **`415,522 B` (`405.8 KB` · `zlib gz9` `184,893 B` / GNU `185,482 B`)** | **原始 `5.37×` / 传输 `1.47×`** | `application/wasm` · **`IMPORTS: []`（零导入）** · 7/7 负载 `BIT_EXACT` |
| `moon_warc_web.js` | `--target js --release` | **`2,232,689 B` (`2,180.4 KB` · `zlib gz9` `272,087 B` / GNU `272,235 B`)** | `1.0×` 基线 | 零拷贝 `Uint8Array` UMD · 0 `innerHTML` · 7/7 负载 `BIT_EXACT` |

---

### 4.3 安全工程纵深：两轮 8 路红队对抗审查与差分预言机

本项目将网页归档解析器视为**面向不可信互联网恶意载荷的安全边界**，除早期 `v0.5.0`/`v0.5.1` 清理多成员 Gzip 聚合炸弹、CRLF 头走私与 `Int32` 加法溢出外，在冲刺阶段连续完成了**两轮全覆盖 4 路并发对抗红队交叉审计（共 8 路）**及 `v0.8.0` 遗留项彻底清零：

| 安全审计轮次 | 闭环修复规模 | 核心高危漏洞与工程加固成果 |
| --- | :---: | --- |
| **第一轮 4 路红队审计**（`v0.6.0` → `v0.6.1`） | **4 P0 + 15 P1** | 彻底消除浏览器工作台 DOM XSS（全量替换 `innerHTML` 为安全 DOM API + `BigInt` 偏移渲染）；在 `zip/` 与 `pipeline/wacz.mbt` 拒绝重复 ZIP 项、路径穿越与未清单化走私项；加固 `max_compressed_bytes` 跨状态限流、10..15-bit 动态哈夫曼 EOB 零余量输出、CRC-32/ISIZE 优先报错及 LFH/CDFH 交叉验真 |
| **第二轮 4 路红队审计**（`v0.7.0` → `v0.7.1`） | **3 P0 + 23 P1** | **`P0-01`**：HTTP `206` 远程回放强制验签字节长度、`WARC-Block-Digest`、去分块 `WARC-Payload-Digest`、CDXJ `digest`、SURT/URL、时间戳与 `WARC-Type` 绑定，阻断等长篡改切片伪造历史快照；**`P0-02`**：强制单成员单记录、引入 `RemoteSessionLimits` 全维度配额并拒绝重叠 ZIP 项；**`P0-03`**：HTTP `Content-Encoding` 有界前缀流式解压、编码链深度上限及 RFC 1950 zlib Adler-32 验真与 `FDICT` 拒收；`P1-01`..`P1-23` 加固动态最优 MinHash LSH 分桶、可选 `UInt64?` SimHash 防空文本零值碰撞、窗口化 MATTR、HTML5 RCDATA/栈式跳过/短注释/UTF-8 边界、`py-wacz` 兼容与 LFH 重试、前端 `<iframe sandbox="" srcdoc>` 严格 CSP + `AbortController` |
| **`v0.8.0` 深度收官加固** | **`P2-01`..`P2-07` + `P3-02`** | 落实 RFC 1951 §3.2.2 完整/空动态哈夫曼树校验与空距离表零挂起立即拒收（`P2-01`）；消除 `WarcReader`/`WarcGzReader` 2 GiB 缓冲溢出 `abort()`（`LimitExceeded` 锁存 `sticky_err`，`P2-03`）；`Crc32Hasher::update_fixed_array` 越界与 `Int32` 溢出防护（`P2-04`）；零拷贝 `BytesView` ZIP/WACZ 与单遍导出（`P2-06`/`P2-07`）；`GzipMemberStream::reset` 限流覆写（`P3-02`） |
| **跨平台 Python 差分预言机**（`scripts/verify_oracle.py`） | **双后端全绿** | 在 `native` 与 `js` 双探针下对照 CPython `hashlib`、`base64`、`zlib.crc32`、`gzip -9`、`zipfile.testzip()`、`json`，独立校验 `@corpus`（`SimHash(3)`/`MinHash(0.8)`/`ExactOnly` + 模板剥离）、远程 `206` 3-RTT/4-RTT `AwaitCd` 单成员解压及 **`P0-01` 等长篡改切片拒收负例** |

---

## 五、版本演进里程碑（`v0.1.0` → `v0.8.6`）

项目在高密度迭代中保持清晰语义化发版与全量门禁零回退，累计交付 **20 个语义化版本**（`v0.1.0` → `v0.8.6`）：

| 版本 | 日期 | 核心交付与工程跃迁 |
| --- | --- | --- |
| **`v0.1.0`** | 2026-11-25 | 奠定 `digest`、`surt`、`http_payload`、`header`、`codec`、`cdxj`、`validate` 7 大核心包、根门面、CLI 与 Python 差分预言机 |
| **`v0.2.0`** | 2026-11-25 | 新增 `pipeline` 包：ISO 28500 §9 分片重组、`ArchiveFilter` 子集提取、11 列 CDX 与 RFC 8259 JSONL 导出 |
| **`v0.2.1`** | 2026-11-26 | `WarcReader` 均摊 `O(n)` 压缩、公历秒差 `lookup_closest`、HTTP `obs-fold` 与多头 `Transfer-Encoding`，通过 `173/173` 四端验证 |
| **`v0.3.0`** | 2026-11-26 | 纯 MoonBit 多成员 `.warc.gz`（`gzip/`）、`Int64` >2 GiB 偏移与 `ReaderLimits`、可执行文档测试、首版浏览器离线巡检台与多目标基准 |
| **`v0.3.1`** | 2026-11-26 | 9-bit 哈夫曼快查表、零拷贝 `BytesView` 解析与零分配头比较，实现四端 **10×–200×** 流水线吞吐跃升 |
| **`v0.4.0`** | 2026-11-27 | 恒定成员内存 `WarcGzReader` 流式解码、`record_http_exchange_gz` 爬虫直录接口、文档测试 #3、CPython 外部基线对照（`194/194` 测试） |
| **`v0.5.0`** | 2026-11-28 | 零分配 **Dynamic Huffman (`BTYPE=2`)**（压缩率 `73.7%` 逼近 C `gzip -6`）与 `InflateScratch` 复用、WACZ 1.1.1 清单、`examples/crawler_to_rag`、5 项原生 `moon bench`、`moonc v1.0.0-rc1` 零告警适配（`200/200` 测试） |
| **`v0.5.1` / `v0.5.2`** | 2026-11-28 | 多成员 Gzip 聚合炸弹与头走私 6 P0 加固（`211/211` 测试）；上线 **3-OS GitHub Actions CI** 与 **`mooncakes.io`** 正式发布 |
| **`v0.6.0` / `v0.6.1`** | 2026-12-04 | 恒定 32 KiB 滑窗无栈 `InflateStream` / `GzipMemberStream` 驱动线性 `O(M)` `WarcGzReader`；独立 **`zip/`** PKWARE `STORE`/ZIP64 与二进制 **WACZ 1.1.1** `package_wacz`/`verify_wacz`；零拷贝 `Uint8Array` 前端工作台；完成**首轮 4 路红队审计（4 P0 + 15 P1）**全量清零 |
| **`v0.7.0` / `v0.7.1`** | 2026-12-04 | 推出独立 **`corpus/`** FineWeb 级 AI 语料清洗与 SimHash/MinHash LSH 引擎，以及 **Sans-IO HTTP `206` 远程 `.wacz` 时光机**与线上 GitHub Pages 206 演示；完成**第二轮 4 路对抗审计（3 P0 + 23 P1）**闭环加固 |
| **`v0.8.0`** | 2026-12-04 | 上线 **浏览器三后端零导入实时性能竞技场（`WasmGC` vs `Wasm 1.0` vs `JS`，7/7 `BIT_EXACT`）**；完成 `P2-01`..`P2-07` / `P3-02` 零拷贝 `ZipArchive`/`verify_wacz`（~1× 峰值内存）、`WarcReader::reset` 复用、RFC 1951 §3.2.2 完整哈夫曼校验与单遍导出；达成 **14 包、四端 300/300 测试、10/10 基准、3-OS CI & `mooncakes.io@0.8.0` 全绿收官** |
| **`v0.8.1–v0.8.3`** | 2026-12-04 | 针对十一月验收反馈定向修复载荷摘要误报与 §9 末段完整性拦截（[`REMEDIATION_v0.8.2.md`](REMEDIATION_v0.8.2.md)）；深度红队清零 `6 P0 + 5 P1 + 3 P2`；完成与 WebRecorder 官方 **`warcio==1.8.2`、`wacz==0.6.0`（`wacz validate exit 0`）、`cdxj-indexer==1.5.0`** 双向实战互操作及本地/远程 ZIP64 APPNOTE §4.5.3 + LFH 重叠（Z-OVL2）与严格 Chunked 尾标/EOF（H1/H2）加固 |
| **`v0.8.4`** | 2026-12-07 | **29 份对抗 PoC 高危/中危缺陷闭环清零**：新增纯 MoonBit RFC 1321 **`MD5`** 与 FIPS 180-4 **`SHA-384` / `SHA-512`** 增量/多编码校验；全面封死 `reassemble_segments` 与 `WaczRemoteSession` 中 `InvalidAlgorithm => Ok(())` 完整性校验绕过（fail-closed 阻断 `sha999:` 类降级篡改）；补齐 RFC 9112 §6.3 `Content-Length` 截断/冲突拦截与无体状态码防护；新增 **RFC 3986 §6.2.2/§6.2.3 URI 等价归一化**服务 `revisit` 与 §9 分片校验；四端增至 **325/325 全绿** |
| **`v0.8.5`** | 2026-12-07 | **多 Agent P0/P1 安全/规范/Arena 全量收口**：修复 RFC 1951 len `258` sym `285`、打通 `scan_all_gz` `max_compressed_bytes` 实时限流；严格 RFC 7230 字段名解析与序列化洗脱一致性/裸 CR-LF/TE 走私与 RFC 5952 IPv6 规范化；补齐孤立 §9 分片链与 `revisit` 环路/无摘要目标实体验签（**34** 诊断码）、`export_jsonl` 未知 `Content-Encoding` fail-closed + 有界流式前缀解压、`verify_wacz` 128 MiB 累计索引上限、ZIP64 LFH/Bit-3 兼容与远端 `WARC-Truncated`/线字节/清单限额/分段拒收；加固 HTML5 非空与外部 `<svg/>`/`<math/>` 自闭合、>64 KiB 属性线性扫描、RFC 1950 zlib 16K–1M Adler-32 尾校验/多成员空 gzip 防护与 `r>=2` LSH 护栏；重编三后端 Arena 并刷新 M4 10/10 基准，升级 `--warn-list '@a'` CI，四端达 **354/354 全绿**（PR #19 Run `#47992960415`） |
| **`v0.8.6`** | 2026-12-10 | **20 路审计证据/门禁/合规工程收口**：`scripts/build_web_demo.py` fail-closed 上游 `NOTICE` 解析与预检暂存原子替换（绑定 `moonc v0.10.22+124d61d05` 与完整 157 行 `core/NOTICE` 重编全部 `docs/*` 浏览器产物，同步 `docs/index.html` 至 `v0.8.6`）；`scripts/verify_all.sh` 与 CI 强制 CLI/示例/预言机文件存在、逐字节比对 `NOTICE`/`LICENSE`/JS 头部归属、`docs/index.html` 版本一致性及 Node 0 导入 Wasm 验证（`main` 三系统核心测试 CI 全绿 [Run `#48496020547`](https://github.com/XinOrigin/moon-warc/actions/runs/48496020547)）；将 `README.mbt.md` 指向 `.moonignore` 排除文档的相对链接转为 canonical GitHub URL 修复 `mooncakes.io` 404 并同步 `README.md`；明确区分 11 月 `v0.5.2` 基线与 12 月 `v0.6.0–v0.8.6` 增量、统一原始/gzip 压缩比与历史基准口径 |

---

## 六、飞书 12 月重报 / 验收申报表可直接复制文案

### 6.1 项目一句话/200 字精简简介（170 字，严格 ≤ 200 字，可直接填入限 200 字表单项）

```text
moon-warc(v0.8.6)纯MoonBit零依赖网页归档与AI语料库：含WARC 1.0/1.1、32KiB流式Dynamic Huffman .warc.gz、5算法验真、零拷贝WACZ 1.1.1、HTTP 206时光机及FineWeb去重。354项四端测试与10项原生基准通过，兼容warcio/wacz，已上线三后端竞技场。
```

### 6.2 项目技术亮点与创新说明（474 字，严格 ≤ 500 字，可直接填入 500 字表单项）

```text
moon-warc(v0.8.6)纯MoonBit零依赖网页归档与AI语料库(12月重报核心增量为v0.6.0-v0.8.6)：
1）全栈Sans-IO：14包覆盖WARC 1.0/1.1、32KiB流式Dynamic Huffman(73.7%)、5算法fail-closed验真、RFC 3986/5952与零拷贝WACZ 1.1.1(过wacz validate)；92.37MiB基线native 76.26、wasm-gc 68.42 MiB/s。
2）FineWeb语料：O(N) HTML5清洗、流式gzip/deflate、Win1252解码与UInt64 SimHash/MinHash LSH去重。
3）HTTP 206远程.wacz时光机：免整包按需回放并强校验摘要，兼容py-wacz，48KiB资产样本HTML省流88.3%-88.6%。
4）竞技场与安全：零导入WasmGC(318.5KB)/Wasm/JS 7/7负载BIT_EXACT；354项四端测试、10项基准、warcio互操作、预言机与NOTICE校验全绿。
```

### 6.3 核心指标与验收链接速查清单（可直接粘贴至附件/补充说明栏）

- **项目名称 / 包名**：`moon-warc` / `XinOrigin/moon_warc@0.8.6`（`Apache-2.0`，核心源码独立编写，零外部 `[deps]`）
- **GitHub 仓库**：`https://github.com/XinOrigin/moon-warc`
- **GitHub Release**：`https://github.com/XinOrigin/moon-warc/releases`
- **`mooncakes.io` 包页面**：`https://mooncakes.io/docs/XinOrigin/moon_warc`
- **3-OS GitHub Actions CI 记录**：`https://github.com/XinOrigin/moon-warc/actions`（`v0.8.6` 代码/制品 `main` 基线在 `ubuntu-latest` / `macos-latest` / `windows-latest` `moon check`/`test --target all` 全绿：[Run `#48496020547`](https://github.com/XinOrigin/moon-warc/actions/runs/48496020547)，CLI/Oracle/打包/`NOTICE` 门禁运行于 `ubuntu-latest`）
- **在线零安装演示 & 三后端实时性能竞技场**：`https://xinorigin.github.io/moon-warc/`
- **线上真实 HTTP 206 远程 `.wacz` 样本**：`https://xinorigin.github.io/moon-warc/sample-timemachine.wacz`（`56,112 B`，`zlib gz9` `54,505 B`，`accept-ranges: bytes`，默认自动回放 `zh/guide.html` 响应正文节省 `88.3%` 归档传输字节，点击 `index.html` 节省 `88.5%` / `88.6%`）
- **核心量化指标**：
  - 代码架构：**14 个零外部 `[deps]` 包**（严格无环 Sans-IO）
  - 自动化验证：四编译目标（`wasm` / `wasm-gc` / `js` / `native`）**354/354 测试通过（`--warn-list '@a'`, 0 告警；`v0.8.6` 代码/制品 `main` 三系统核心 CI 全绿 [Run `#48496020547`](https://github.com/XinOrigin/moon-warc/actions/runs/48496020547)）** + **10/10 原生 `@bench.T` 基准** + 跨平台 Python 差分预言机 + 指定历史样本 `warcio`/`py-wacz`/`cdxj-indexer` 互操作全绿 + `NOTICE`/产物 SHA-256 校验全绿
  - 浏览器三后端产物（`moonc v0.10.22+124d61d05` + `core/NOTICE` 157 行编译）：`WasmGC` **`318.5 KB`**（`326,162 B`, `zlib gz9` `128,295 B` / GNU `129,595 B`, `IMPORTS: []`, 原始体积 `6.85×` / `zlib gz9` `2.12×` 小于 JS）/ `Wasm 1.0` **`405.8 KB`**（`415,522 B`, `zlib gz9` `184,893 B` / GNU `185,482 B`, `IMPORTS: []`, 原始 `5.37×` 小于 JS）/ `JS` **`2,180.4 KB`**（`2,232,689 B`, `zlib gz9` `272,087 B` / GNU `272,235 B`），实测 **7/7 负载 `BIT_EXACT`**，全程 **0 `innerHTML`**
  - 吞吐性能（CNB `16C32G` Linux `x86_64`, `92.37 MiB`）：`native` **`76.26 MiB/s`** / `wasm-gc` **`68.42 MiB/s`** / `js` **`43.76 MiB/s`** / `wasm` **`31.74 MiB/s`**；Dynamic Huffman 压缩率 **`73.7%`**（距 C `gzip -6` 仅差 `359 B`）
  - 安全纵深：四轮对抗红队审查闭环（`v0.6.1`: 4 P0 + 15 P1；`v0.7.1`: 3 P0 + 23 P1；`v0.8.2–v0.8.3`: 6 P0 + 5 P1 + 3 P2；`v0.8.4–v0.8.5`: 29-PoC 5 算法 fail-closed + 10-Agent P0 协议/容器/语料全量加固）+ `v0.8.0` 零拷贝加固
- **关键文档**：
  - 架构设计：`https://github.com/XinOrigin/moon-warc/blob/main/docs/ARCHITECTURE.md`
  - 基准报告：`https://github.com/XinOrigin/moon-warc/blob/main/docs/BENCHMARKS.md`
  - 设计问答：`https://github.com/XinOrigin/moon-warc/blob/main/docs/FAQ.md`
  - 变更日志：`https://github.com/XinOrigin/moon-warc/blob/main/CHANGELOG.md`
  - AI 使用透明披露：`https://github.com/XinOrigin/moon-warc/blob/main/AI_USAGE.md`
