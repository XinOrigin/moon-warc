# 飞书 12 月复审文案（200 / 500 字）

口径：问题 → 方案 → 证据 → 生态；所有数字均可在 `docs/EVIDENCE.md` 找到命令/夹具/机器。字符数按 Python `len()` 统计（含标点与换行）。

## 200 字精简版（200 字符，≤200）

```text
moon-warc v0.8.7 纯 MoonBit 零依赖归档与语料库。WARC 1.0/1.1+0.17、.warc.gz、5 摘要、WACZ 1.1.1、HTTP 206 回放、CLI replay/批处理/compat、FineWeb-inspired 清洗去重；24 互操作夹具、549 项四端、10 基准、warcio/wacz/cdxj-indexer 对照；已发 mooncakes。
```

## 500 字技术亮点版（500 字符，≤500）

```text
moon-warc v0.8.7 纯 MoonBit 零依赖网页归档与语料库：
1）问题：MoonBit 缺少 WARC/.warc.gz、摘要验真、WACZ、HTTP 206 与语料清洗；既有 xiaojing012/moon-warc@0.1.0 不做 HTTP 解析、摘要、.warc.gz、CDXJ、WACZ。
2）方案：14 包 Sans-IO，覆盖 WARC 1.0/1.1+0.17、32 KiB 流式 .warc.gz、5 算法摘要（fail-closed）、HTTP Chunked、SURT/CDXJ/CDX-11、WACZ 1.1.1（SHA-256/MD5）、HTTP 206 远程 .wacz、FineWeb-inspired 清洗/去重、真实 CLI（replay/批处理/--compat）。
3）证据：549 项四端测试、10 基准、24 互操作夹具+3 反向、差分预言机、300 页语料抽取对比、strict/compat。
4）生态：支持四端，已发布 mooncakes/在线演示；边界见 docs/LIMITATIONS.md、docs/EVIDENCE.md。
```

## 口径说明（评委可能追问）

- **四端测试**：main `987ffbd`（#23–#39 全部合并）：wasm/js/native **549/549/549**、wasm-gc **521/521**，0 失败；命令 `moon test --warn-list '@a' --target all`；CI run [51576943658](https://github.com/XinOrigin/moon-warc/actions/runs/51576943658)（3 OS + interop）。
- **5 算法摘要**：MD5 / SHA-1 / SHA-256 / SHA-384 / SHA-512；严格入口（`reassemble_segments`、`WaczRemoteSession`、`export_jsonl`）fail-closed，`validate_archive` 对语法合法但未内置的扩展算法报 Warning。
- **24 互操作夹具 + 3 反向**：`python3 scripts/verify_interop.py`；warcio 1.8.2 / wacz 0.6.0 / cdxj-indexer 1.5.0；已支持 WARC/0.17（IA 样本）、WACZ MD5 清单、CDX-11 去前缀摘要、SURT 非 ASCII 百分号编码、CC WET `conversion` 跨文件 `WARC-Refers-To`、ArchiveWeb.page 兼容诊断；已知差异（raw-chunked 摘要、CDXJ 字段/SURT/长度）记录在 `docs/INTEROP.md`。
- **10 项基准**：`moon bench --release --target native`（rc3 10/10）；rc3 92.37 MiB 吞吐 native 61.09 / wasm-gc 56.66 / js 16.41 / wasm 27.48 MiB/s（CPython raw 180.18）；v0.5.0 CNB 历史基线 76.26/68.42/43.76/31.74。真实 WARC 上慢于 warcio/FastWARC，卖点是纯 MoonBit 零 FFI 四端可移植。
- **在线演示**：<https://xinorigin.github.io/moon-warc/>；远程 206 省流 88.3%–88.6% 为 fresh-session 单快照口径（56,115 B 样本；CLI `replay --tail-bytes 2048` 实测 7 Range / 3 RTT / 6,424 B / 88.6%；不含 HTTP 头/TLS/静态资源；同会话累计 86.42%/84.62%；二进制样本约 2.1%）。
- **语料抽取评估**：300 页 WebMainBench 上 moon-warc F1 0.685 / 1.87 ms/页 vs trafilatura 2.4.0 F1 0.810 / 26.16 ms/页（14× 更快，非质量等价声明），见 `docs/CORPUS_EVAL.md`。
- **FineWeb-inspired**：指启发式规则参考 Gopher/C4/FineWeb，并非 FineWeb 管线复刻或质量等价声明。
- **不宣称满分**：生态/社区指标（stars/forks/外部贡献者）仍弱；边界见 `docs/LIMITATIONS.md`。
