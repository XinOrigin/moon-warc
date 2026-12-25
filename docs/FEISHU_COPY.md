# 飞书 12 月复审文案（200 / 500 字）

口径：问题 → 方案 → 证据 → 生态；所有数字均可在 `docs/EVIDENCE.md` 找到命令/夹具/机器。字符数按 Python `len()` 统计（含标点与换行）。

## 200 字精简版（197 字符，≤200）

```text
moon-warc v0.9.0 纯 MoonBit 零依赖归档与语料库。WARC 1.0/1.1+0.17、.warc.gz、5 摘要、WACZ 1.1.1、HTTP 206、CLI v0.9、FineWeb 启发清洗去重；24 互操作夹具、771 项四端、40,649 行、10 基准、MCP-first v0.9（12 工具/stdio+HTTP/30/30）；已发 mooncakes。
```

## 500 字技术亮点版（498 字符，≤500）

```text
moon-warc v0.9.0 纯 MoonBit 零依赖归档与语料库：
1）问题：MoonBit 缺少 WARC/.warc.gz、摘要、WACZ、HTTP 206 与语料清洗；xiaojing012/moon-warc@0.1.0 不做 HTTP、摘要、.warc.gz、CDXJ、WACZ。
2）方案：14 包，覆盖 WARC 1.0/1.1+0.17、32 KiB .warc.gz、5 摘要、HTTP Chunked、SURT/CDXJ/CDX-11、WACZ 1.1.1、HTTP 206 .wacz、FineWeb-inspired 清洗去重、CLI（replay/批处理/--compat 等）。
3）证据：771 项四端（wasm-gc 694）、40,649 行（−50.3%）、10 基准、24 互操作夹具+3 反向、40 诊断码、MCP v0.9 12 工具/stdio+HTTP/30/30。
4）生态：四端，已发 mooncakes/演示；MCP-first v0.9 已交付，G2 已通过（3 个独立宿主）；边界见 docs/LIMITATIONS.md/EVIDENCE.md。
```

## 口径说明（评委可能追问）

- **四端测试**：main `b8c61dc`（v0.9.0 发布准备）：wasm/native **771/771**、js **768**、wasm-gc **694/694**（771 项四端测试），0 失败；较 v0.8.7 的 549/521 新增 162/154 项 bug→属性测试（#57 核心包 +60、#62 pipeline/validate/corpus/cmd +102），v0.9 再增 60/19；命令 `moon test --warn-list '@a' --target all`；CI run [51760391318](https://github.com/XinOrigin/moon-warc/actions/runs/51760391318)（5/5：3 OS + interop + mcp）。
- **瘦身 50.3%**：全项目 `.mbt` + `scripts/*`（不含新增 `bug_property` 测试）**40,649** 行（基线 81,801）；zip 3,458、validate 3,167、pipeline 9,742（wacz_remote 4,354 + 其余 5,388）、corpus 5,049、cmd 2,629、gzip 3,436、codec 2,392、root+examples 1,078、scripts 3,357、header/http_payload/surt/cdxj/digest 6,341；公共 API/行为/测试名不变（`moon info` 无 `.mbti` 漂移）。
- **验证模型**：`verification/formal/`（inflate/ZIP Range/CDXJ/WACZ 可执行模型、穷举/有界检查、z3 SMT 证明、10 个注入缺陷变异自测）、`verification/concurrency/`（远程 206 会话 743 状态/1254 迁移 BFS、分片重组 865 用例、gzip 流 977 次运行）、`verification/invariants/{core,pipeline}/`（核心 8 包与 pipeline/validate/corpus/CLI 隐式不变量模型 + z3 证明）。这些是 Python 可执行模型，不是 MoonBit 实现的机器证明；反例均记录 witness。
- **自动化门禁**：`tools/gates/`（`check_docs.py` 文档预算/链接/数字一致性、`check_notice.py`、`check_package.py`、`check_bench.py` 10 项回归、`mutation_spot_check.py`、pre-commit）、`.github/CODEOWNERS`、`.github/workflows/nightly.yml`（nightly 工具链 + `docs-actual` + mutation）。
- **MCP-first v0.9**：`docs/mcp/` 契约 + `mcp/` 实现：12 工具（stdio + Streamable HTTP）、SQLite、Job/Artifact、bearer auth 与 3-agent 隔离、202/202 测试、30/30 stdio 验收（HTTP 30/30 证据已提交）；G16/G17/G13/G7 证据在 `mcp/acceptance/`；G2 已通过（3 个独立宿主，要求至少 2 个），G8–G12 和 G15 均已通过。
- **5 算法摘要**：MD5 / SHA-1 / SHA-256 / SHA-384 / SHA-512；严格入口（`reassemble_segments`、`WaczRemoteSession`、`export_jsonl`）fail-closed，`validate_archive` 对语法合法但未内置的扩展算法报 Warning。
- **24 互操作夹具 + 3 反向**：`python3 scripts/verify_interop.py`；warcio 1.8.2 / wacz 0.6.0 / cdxj-indexer 1.5.0；已支持 WARC/0.17（IA 样本）、WACZ MD5 清单、CDX-11 去前缀摘要、SURT 非 ASCII 百分号编码、CC WET `conversion` 跨文件 `WARC-Refers-To`、ArchiveWeb.page 兼容诊断；已知差异（raw-chunked 摘要、CDXJ 字段/SURT/长度）记录在 `docs/INTEROP.md`。
- **10 项基准**：`moon bench --release --target native`（rc3 10/10）；rc3 92.37 MiB 吞吐 native 61.09 / wasm-gc 56.66 / js 16.41 / wasm 27.48 MiB/s（CPython raw 180.18）；v0.5.0 CNB 历史基线 76.26/68.42/43.76/31.74。真实 WARC 上慢于 warcio/FastWARC，卖点是纯 MoonBit 零 FFI 四端可移植。
- **在线演示**：<https://xinorigin.github.io/moon-warc/>；远程 206 省流 88.3%–88.6% 为 fresh-session 单快照口径（56,113 B 样本；CLI `replay --tail-bytes 2048` 实测 7 Range / 3 RTT / 6,425 B / 88.5%；不含 HTTP 头/TLS/静态资源；同会话累计 86.42%/84.61%；二进制样本约 2.1%）。
- **语料抽取评估**：300 页 WebMainBench 上 moon-warc F1 0.685 / 1.87 ms/页 vs trafilatura 2.4.0 F1 0.810 / 26.16 ms/页（14× 更快，非质量等价声明），见 `docs/CORPUS_EVAL.md`。
- **FineWeb-inspired**：指启发式规则参考 Gopher/C4/FineWeb，并非 FineWeb 管线复刻或质量等价声明。
- **不宣称满分**：生态/社区指标（stars/forks/外部贡献者）仍弱；边界见 `docs/LIMITATIONS.md`。
