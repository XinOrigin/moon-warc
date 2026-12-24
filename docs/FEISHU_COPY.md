# 飞书 12 月复审文案（200 / 500 字）

口径：问题 → 方案 → 证据 → 生态；所有数字均可在 `docs/EVIDENCE.md` 找到命令/夹具/机器。字符数按 Python `len()` 统计（含标点与换行）。

## 200 字精简版（196 字符，≤200）

```text
moon-warc：纯 MoonBit 零依赖网页归档与语料库。补齐 WARC/.warc.gz 解析验真、WACZ 1.1.1、HTTP 206 回放与 HTML 清洗去重。14 包、5 算法摘要、38 诊断码、真实 CLI、24 个互操作夹具；397 项四端测试、10 项基准、warcio/wacz/cdxj-indexer 对照通过。支持四端，已发布 mooncakes 与在线演示。
```

## 500 字技术亮点版（495 字符，≤500）

```text
moon-warc（v0.8.6）纯 MoonBit 零依赖网页归档与语料库：
1）问题：MoonBit 缺少 WARC/.warc.gz、摘要验真、WACZ、HTTP 206 与语料清洗的实现；既有 xiaojing012/moon-warc@0.1.0 不做 HTTP 解析、摘要、.warc.gz、CDXJ、WACZ。
2）方案：14 包 Sans-IO，覆盖 WARC 1.0/1.1、32 KiB 流式 Dynamic Huffman .warc.gz、5 算法摘要（严格入口 fail-closed）、HTTP Chunked、SURT/CDXJ/CDX-11、WACZ 1.1.1、HTTP 206 .wacz、FineWeb-inspired 清洗/SimHash/MinHash 去重、真实 CLI。
3）证据：397 项四端测试、10 项基准、24 互操作夹具+3 反向、差分预言机；strict/compat 双轨校验。
4）生态：支持四端，已发布 mooncakes/在线演示；边界/证据见 docs/LIMITATIONS.md、docs/EVIDENCE.md。
```

## 口径说明（评委可能追问）

- **397 项四端测试**：main `8c1a6f3`（含 #27/#28/#30/#31）；#28 合并时为 391 项。命令 `moon test --warn-list '@a' --target all`。
- **5 算法摘要**：MD5 / SHA-1 / SHA-256 / SHA-384 / SHA-512；严格入口（`reassemble_segments`、`WaczRemoteSession`、`export_jsonl`）fail-closed，`validate_archive` 对语法合法但未内置的扩展算法报 Warning。
- **24 互操作夹具 + 3 反向**：`python3 scripts/verify_interop.py`；warcio 1.8.2 / wacz 0.6.0 / cdxj-indexer 1.5.0；已知差异（raw-chunked 摘要、WARC/0.17、CDXJ 字段/SURT）记录在 `docs/INTEROP.md`。
- **10 项基准**：`moon bench --release --target native`（rc3 10/10）；rc3 92.37 MiB 吞吐 native 61.09 / wasm-gc 56.66 / js 16.41 / wasm 27.48 MiB/s（CPython raw 180.18）；v0.5.0 CNB 历史基线 76.26/68.42/43.76/31.74。真实 WARC 上慢于 warcio/FastWARC，卖点是纯 MoonBit 零 FFI 四端可移植。
- **在线演示**：<https://xinorigin.github.io/moon-warc/>；远程 206 省流 88.3%–88.6% 为 fresh-session 单快照口径（不含 HTTP 头/TLS/静态资源；同会话累计 86.42%/84.62%；二进制样本约 2.1%）。
- **FineWeb-inspired**：指启发式规则参考 Gopher/C4/FineWeb，并非 FineWeb 管线复刻或质量等价声明。
- **不宣称满分**：生态/社区指标（stars/forks/外部贡献者）仍弱；边界见 `docs/LIMITATIONS.md`。
