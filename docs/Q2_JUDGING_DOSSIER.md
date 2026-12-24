# moon-warc — MoonBit 2026 开源大赛 12 月复审导览

> **仓库**：[`XinOrigin/moon-warc`](https://github.com/XinOrigin/moon-warc)（Apache-2.0，核心源码原创，零外部 `[deps]`）
> **注册中心**：[`XinOrigin/moon_warc`](https://mooncakes.io/docs/XinOrigin/moon_warc) · **在线演示**：[`https://xinorigin.github.io/moon-warc/`](https://xinorigin.github.io/moon-warc/)
> **版本**：当前发布 `v0.8.7`（见 [CHANGELOG](https://github.com/XinOrigin/moon-warc/blob/main/CHANGELOG.md)）：真实文件 CLI（含 `replay`/目录批处理/`--compat`）、24 个真实互操作夹具、strict/compat 双轨、WARC/0.17、WACZ MD5、CDX-11 与 SURT 非 ASCII 互操作。
> **工具链**：`moon 0.1.20261218` / `moonc v1.0.0-rc3+59b6157b9`（最低支持 rc3；旧 `v0.10.22`/`rc1`/`rc2` 未验证）。

## 一句话定位

纯 MoonBit、零第三方依赖的网页归档与语料工具库：ISO 28500 WARC 1.0/1.1 与 WARC/0.17、多成员 `.warc.gz`、5 算法摘要、HTTP/1.x Chunked、SURT/CDXJ/CDX-11、WACZ 1.1.1（SHA-256/MD5）、Sans-IO HTTP 206 远程 `.wacz`、FineWeb-inspired 清洗与 SimHash/MinHash 去重，以及真实文件 CLI（`replay`/批处理/`--compat`）；一套源码编译到 `wasm` / `wasm-gc` / `js` / `native`。

**为什么 MoonBit 需要它**：`mooncakes.io` 既有 `xiaojing012/moon-warc@0.1.0` 只做基础 WARC/1.1 流式读写/索引/校验/分片，其 `docs/limitations.md` 明确不做 HTTP 解析、摘要、`.warc.gz`、CDXJ 与 WACZ。本项目补齐从压缩、验真、索引、打包、按需回放到语料清洗的端到端链路，并用 24 个真实夹具与 `warcio 1.8.2` / `wacz 0.6.0` / `cdxj-indexer 1.5.0` 对照。

## 《章程 5.1 阶段三》指标证据表（指标 → 证据 → 复现命令）

> 不宣称满分：下表逐项给出证据与复现命令；生态/社区指标仍弱，边界见 [LIMITATIONS.md](LIMITATIONS.md)。

| # | 指标 | 证据链接 | 复现命令 |
| :-: | --- | --- | --- |
| 1 | 公开开源仓库、原创实现与合规协议 | [LICENSE](https://github.com/XinOrigin/moon-warc/blob/main/LICENSE) · [NOTICE](https://github.com/XinOrigin/moon-warc/blob/main/NOTICE) · [moon.mod](https://github.com/XinOrigin/moon-warc/blob/main/moon.mod) · [PROJECT_PROPOSAL.md](https://github.com/XinOrigin/moon-warc/blob/main/PROJECT_PROPOSAL.md) | `cat moon.mod; sha256sum NOTICE LICENSE` |
| 2 | `mooncakes.io` 正式发版且构建洁净 | [mooncakes.io](https://mooncakes.io/docs/XinOrigin/moon_warc) · [.moonignore](https://github.com/XinOrigin/moon-warc/blob/main/.moonignore) · CI `moon package --list` | `moon package --list` |
| 3 | 语义化版本与完整变更日志 | [CHANGELOG.md](https://github.com/XinOrigin/moon-warc/blob/main/CHANGELOG.md)（21 个已发布版本 `0.1.0`–`0.8.7`；20 个 git tag `v0.2.0`–`v0.8.7`；`v0.1.0` 为打 tag 前初始原型；18 个 GitHub Release） | `git tag --list \| wc -l; grep -c '^## \[' CHANGELOG.md` |
| 4 | 严格静态检查、格式规范与 `.mbti` 契约 | [.github/workflows/ci.yml](https://github.com/XinOrigin/moon-warc/blob/main/.github/workflows/ci.yml)（`--warn-list '@a'`、`moon fmt --check`、`moon info`） | `moon check --warn-list '@a' --target all && moon fmt --check && moon info && git diff --exit-code -- '*.mbti'` |
| 5 | 全目标自动化测试与可执行文档测试 | [README.mbt.md](https://github.com/XinOrigin/moon-warc/blob/main/README.mbt.md)（3 个 `moonbit check` 文档测试）· [EVIDENCE.md](EVIDENCE.md) | `moon test --warn-list '@a' --target all`（549 项；wasm-gc 521，main `987ffbd`） |
| 6 | 多平台自动化 CI 全绿 | [Actions](https://github.com/XinOrigin/moon-warc/actions/workflows/ci.yml) · main `987ffbd` [run 51576943658](https://github.com/XinOrigin/moon-warc/actions/runs/51576943658)（3 OS + interop）· PR #27 [run 51547095487](https://github.com/XinOrigin/moon-warc/actions/runs/51547095487) · PR #28 [run 51547607509](https://github.com/XinOrigin/moon-warc/actions/runs/51547607509) | `gh run list --workflow ci.yml --limit 5` |
| 7 | 端到端示例、CLI 与跨语言差分预言机 | [cmd/moon-warc](https://github.com/XinOrigin/moon-warc/tree/main/cmd/moon-warc)（`inspect`/`validate`/`index`/`pack`/`verify`/`clean`/`replay`，批处理与 `--compat`）· [examples/crawler_to_rag](https://github.com/XinOrigin/moon-warc/tree/main/examples/crawler_to_rag) · [examples/corpus_to_jsonl](https://github.com/XinOrigin/moon-warc/tree/main/examples/corpus_to_jsonl) · [scripts/verify_cli.sh](https://github.com/XinOrigin/moon-warc/blob/main/scripts/verify_cli.sh) · [scripts/verify_oracle.py](https://github.com/XinOrigin/moon-warc/blob/main/scripts/verify_oracle.py) · [scripts/verify_interop.py](https://github.com/XinOrigin/moon-warc/blob/main/scripts/verify_interop.py) | `bash scripts/verify_cli.sh && python3 scripts/verify_oracle.py && python3 scripts/verify_interop.py` |
| 8 | 量化性能基准与在线可交互演示 | [docs/BENCHMARKS.md](BENCHMARKS.md) · [moon_warc_bench_test.mbt](https://github.com/XinOrigin/moon-warc/blob/main/moon_warc_bench_test.mbt) · [在线演示](https://xinorigin.github.io/moon-warc/)（Pages run [51576941241](https://github.com/XinOrigin/moon-warc/actions/runs/51576941241)） | `moon bench --release --target native; python3 scripts/run_benchmarks.py` |
| 9 | 完整工程文档与 AI 使用透明披露 | [README.md](https://github.com/XinOrigin/moon-warc/blob/main/README.md) · [ARCHITECTURE.md](ARCHITECTURE.md) · [FAQ.md](FAQ.md) · [EVIDENCE.md](EVIDENCE.md) · [LIMITATIONS.md](LIMITATIONS.md) · [QUICKSTART.md](QUICKSTART.md) · [INTEROP.md](INTEROP.md) · [CORPUS_EVAL.md](CORPUS_EVAL.md) · [AI_USAGE.md](https://github.com/XinOrigin/moon-warc/blob/main/AI_USAGE.md) | `ls docs/; wc -c README.md docs/Q2_JUDGING_DOSSIER.md` |

## 3 分钟在线演示（零安装）

打开 <https://xinorigin.github.io/moon-warc/>（100% 浏览器本地运行，0 `innerHTML`）：

1. **语料清洗**：点击「加载 AI 语料样例 .warc.gz」→「AI 语料清洗与去重」→「执行语料清洗」。7 条记录分流为保留 2、精确去重 1、近似去重 1、低质/404 过滤；可切换 `exact`/`simhash`/`minhash` 并下载 JSONL。
2. **HTTP 206 远程 `.wacz`**：切到「HTTP 206 远程 .wacz 时光机」，点击「真实 HTTP 206 远程拉取」。DevTools 可见全部为 `206 Partial Content`；默认回放 `zh/guide.html` 显示 fresh-session 节省 88.3%，`index.html` 两个快照均约 88.6%（同会话累计 86.42% / 84.62%；二进制样本约 2.1%）。CLI `replay --tail-bytes 2048` 实测 7 Range / 3 RTT / 6,424 of 56,115 B（88.6%）。
3. **三后端竞技场**：切到 Tab 8，点击「开始三后端同场竞技」。零导入 WasmGC 349,333 B / Wasm 368,837 B / JS 2,401,246 B；5 组标准负载 + 自定义文件，`µs/iter`、`MiB/s` 与 `BIT_EXACT` 校验。

## 真实互操作与 strict/compat

- **24 个夹具 + 3 个反向检查**：`fixtures/interop/`（warcio 12、py-wacz 4、ReplayWeb.page 2、Common Crawl 1、Internet Archive 1、cdxj-indexer 4 输出），来源/许可证/SHA-256/预期结果见 `fixtures/interop/MANIFEST.json`，矩阵与已知差异见 [INTEROP.md](INTEROP.md)。
- **strict/compat 双轨**：`ValidationMode::{Strict,Compat}`、`ValidationOptions`、`validate_archive_with_options`、`validate_archive_compat`、`parse_archive_lenient` / `parse_archive_gz_lenient`。默认 strict 不放宽任何检查；compat 把 `PAYLOAD_DIGEST_MATCHES_RAW_CHUNKED`、`PAYLOAD_DIGEST_MATCHES_RAW_BODY`、`HTTP_REQUEST_LINE_WITHOUT_VERSION`、重复 `warcinfo`/wget 元数据 ID 降级为 Warning，结构性损坏仍为 error；截断归档返回 `TRUNCATED_ARCHIVE` 且 `complete=false`，绝不静默当完整。
- **真实样本互操作**：WARC/0.17（IA blackbook 822 条）支持；WACZ MD5 清单支持；CDX-11 去摘要前缀；SURT 非 ASCII 百分号编码；CC WET `conversion` 跨文件 `WARC-Refers-To` 不再误报（38 个 CC 样本 / 86,901 条记录 0 error / 0 warning）；ArchiveWeb.page 兼容诊断。
- **已知边界**：raw-chunked 摘要差异；CDXJ 字段/SURT/长度差异；WACZ 发布者签名不验证（仅数据完整性）；FineWeb-inspired 指启发式规则参考 Gopher/C4/FineWeb，并非 FineWeb 管线复刻或质量等价声明。详见 [INTEROP.md](INTEROP.md) 与 [LIMITATIONS.md](LIMITATIONS.md)。

## 性能与验证摘要

- **测试**：549 项四端测试（main `987ffbd`；wasm-gc 521；`--warn-list '@a'`，0 告警）；3 个可执行文档测试；40 个诊断码。
- **基准（rc3，2026-12-24）**：10/10 `moon bench --release --target native`；92.37 MiB 四端吞吐 native 61.09 / wasm-gc 56.66 / js 16.41 / wasm 27.48 MiB/s（steady 62.16/58.52/17.12/27.98；CPython raw 180.18）；v0.5.0 CNB 历史基线 76.26/68.42/43.76/31.74（CPython 184.19，是 C zlib+hashlib 而非 warcio）。真实 WARC（CC-MAIN-2025-38 31.57 MB 前缀，11,668 记录）：moon-warc inspect 1.066 s / validate 2.307 s / index 1.126 s；warcio check 1.071 s / scan 0.751 s；FastWARC scan 0.209 s / block-digest 0.299 s——真实 WARC 上 moon-warc 慢于 C 后端，卖点是纯 MoonBit 零 FFI 四端可移植。详见 [BENCHMARKS.md](BENCHMARKS.md)。
- **压缩**：合成 240 条 L6 118,906 B vs CPython per-record 118,547 B（+0.30%）；真实 400 条子集 L6 376,424 B vs 372,531 B（+1.04%，vs L9 +1.73%）。
- **浏览器产物**：WasmGC 349,333 B（GNU gzip 137,705 B / zlib 137,700 B）、Wasm 368,837 B（GNU 155,813 B / zlib 155,051 B）、JS 2,401,246 B（GNU 290,358 B / zlib 290,171 B）；`sample-timemachine.wacz` 56,115 B（GNU 54,572 B / zlib 54,502 B）；zlib wrapper 比 gzip wrapper 小 5–762 B（随文件而异）。
- **CI**：main `987ffbd` 4/4 绿（3 OS + interop，run 51576943658）；Pages run 51576941241；PR #27 4/4 绿（run 51547095487）；PR #28 4/4 绿（run 51547607509）；PR #36（rc3 基准）4/4 绿（run 51556023913）。
- **语料抽取对比**：300 页 WebMainBench 上 moon-warc F1 0.685 / 1.87 ms/页 vs trafilatura 2.4.0 F1 0.810 / 26.16 ms/页（14× 更快、recall 0.993、precision 0.582；非质量等价声明），详见 [CORPUS_EVAL.md](CORPUS_EVAL.md)。

## 飞书文案与链接

- 200 / 500 字文案与口径说明：[FEISHU_COPY.md](FEISHU_COPY.md)。
- 完整「主张 → 命令 → 夹具/机器/工具链」：[EVIDENCE.md](EVIDENCE.md)。
- 明确不做什么：[LIMITATIONS.md](LIMITATIONS.md)。
- 30 秒真实文件 CLI：[QUICKSTART.md](QUICKSTART.md)。
- 英文版：[README.en.md](https://github.com/XinOrigin/moon-warc/blob/main/README.en.md)。
