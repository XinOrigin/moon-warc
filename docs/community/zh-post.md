# 中文社区帖草稿（可发布）

> 发布状态：v0.9.0 预发布候选；mooncakes.io 线上仍为 0.8.8，待合入发布。发布前请核对最新数字与链接。

## 标题

用纯 MoonBit 写一个能跑在浏览器里的 WARC / WACZ 工具链：moon-warc v0.9.0 预发布候选

## 正文

网页归档和 Common Crawl 数据一直是 Python / Java / C++ 工具链的天下：`warcio`、`py-wacz`、`cdxj-indexer`、Heritrix……如果你在用 MoonBit，想读一个 `.warc.gz`、校验摘要、生成 CDXJ，或者把抓取结果打包成能直接回放的 `.wacz`，过去基本没有现成选择。

`moon-warc`（<https://github.com/XinOrigin/moon-warc>）就是为这个场景写的：**纯 MoonBit、零第三方依赖**，只依赖 `moonbitlang/core`，同一套代码可以编译到 `wasm`、`wasm-gc`、`js` 和 `native` 四个目标。

### 它能做什么

- **ISO 28500 WARC 1.0 / 1.1** 解析与写入，多成员 `.warc.gz` 流式解码（32 KiB 滑窗 `InflateStream`，常量内存）
- **5 种摘要**（MD5 / SHA-1 / SHA-256 / SHA-384 / SHA-512）fail-closed 校验，支持 `WARC-Block-Digest` 与 `WARC-Payload-Digest`（穿透 HTTP 头与 chunked 编码）
- **HTTP/1.x 载荷解析**：chunked、`Content-Length`、gzip/deflate 实体提取
- **RFC 3986/5952 URI 归一化、SURT、CDXJ、CDX-11** 索引
- **WACZ 1.1.1** 打包与验真（PKWARE STORE，零拷贝 `BytesView`），以及 Sans-IO 的 **HTTP 206 Range 远程回放**状态机
- **FineWeb-inspired 语料清洗**：HTML 正文抽取、质量/语种过滤、SimHash + MinHash LSH 近似去重，导出 RFC 8259 JSONL
- **CLI**：`inspect` / `validate` / `index` / `pack` / `verify` / `clean` / `replay`，支持 `--json`、`--strict` / `--compat`、目录批处理与远程 HTTP 206 回放
- **浏览器工作台**：<https://xinorigin.github.io/moon-warc/>，零上传、本地 `Uint8Array` 解析，三后端（WasmGC / Wasm 1.0 / JS）同场竞技

### 30 秒验证一个真实 Common Crawl 段

不用先下载 1 GB 的主抓取段，拿 `CC-MAIN-2025-38` 的 robotstxt 段（1.9 MB，1,759 条记录）就能跑通：

```bash
curl -fsSL -o cc-robotstxt.warc.gz https://data.commoncrawl.org/crawl-data/CC-MAIN-2025-38/segments/1757047532641.17/robotstxt/CC-MAIN-20250905112101-20250905142101-00000.warc.gz
moon run cmd/moon-warc --target native -- inspect cc-robotstxt.warc.gz
moon run cmd/moon-warc --target native -- validate cc-robotstxt.warc.gz --json
```

实测结果：1,759 条记录（1 条 warcinfo、879 条 request、879 条 response），strict 模式 `valid: true`，0 error、0 warning。再 `pack` 成 WACZ 1.1.1 后，`verify` 报告 879 条 CDXJ、879 条 range-verified 记录。

### 真的能在 ReplayWeb.page 里回放

不是“理论上兼容”：仓库里用 `moon-warc pack` 生成的 WACZ，已经用 ReplayWeb.page 官方 `<replay-web-page>` 组件在 Chromium、Firefox、WebKit 三个浏览器里实际回放，包括：

- `docs/sample-timemachine.wacz`（3 个 HTML 快照 + 48 KiB 二进制资产）
- `examples/replayweb/sample-cli.wacz`（CLI 样本）
- 真实 Common Crawl robotstxt 段打包出的 WACZ（回放 `hmw.ag/robots.txt`）

步骤、截图和复现脚本在 [`docs/REPLAYWEB.md`](https://github.com/XinOrigin/moon-warc/blob/main/docs/REPLAYWEB.md)，本地回放页在 [`docs/replayweb.html`](https://xinorigin.github.io/moon-warc/replayweb.html)。

### 互操作不是自说自话

仓库里有一套可复现的互操作矩阵（`scripts/verify_interop.py`），用 `warcio 1.8.2`、`py-wacz 0.6.0`、`cdxj-indexer 1.5.0` 做双向对照：24 个真实/参考夹具，覆盖 WARC、WARC.GZ、WACZ、CDXJ，以及 strict / compat / lenient 三种校验口径。已知的生产者怪癖（例如 raw-chunked 摘要）在 strict 下报错、在 `--compat` 下降级为 warning，不会悄悄放过结构错误。

### 在自己的项目里用

```bash
moon new my-warc-app
cd my-warc-app
moon add XinOrigin/moon_warc
```

然后在 `cmd/main/moon.pkg` 里 `import { "XinOrigin/moon_warc" @warc }` 即可。完整的最小示例和实测输出见 [`docs/CONSUMER.md`](https://github.com/XinOrigin/moon-warc/blob/main/docs/CONSUMER.md)。

### 边界与限制

- 它不是爬虫，也不打算替代 Heritrix / wget；它负责“拿到归档之后”的解析、校验、索引、打包、回放和语料清洗。
- 支持 WARC/0.17（Internet Archive 预 ISO 草案）；ARC 不在支持范围。lenient 解析会明确返回 `PARSE_ERROR`，不会假装截断归档完整。
- 严格模式与兼容模式是两套明确口径：strict 默认拒绝 raw-chunked 摘要等生产者怪癖，`--compat` 只降级已记录的怪癖。
- 浏览器演示完全在本地运行，不上传文件；GitHub Pages 目前对 Range 请求返回 200，大 WACZ 建议放在支持 Range 的对象存储上。
- 项目公开了 `AI_USAGE.md` 与可复现验证脚本；所有性能/互操作数字都尽量给出命令和夹具，欢迎复测。

### 链接

- GitHub：<https://github.com/XinOrigin/moon-warc>
- mooncakes：<https://mooncakes.io/docs/XinOrigin/moon_warc>
- 浏览器工作台：<https://xinorigin.github.io/moon-warc/>
- 生态与集成入口：<https://github.com/XinOrigin/moon-warc/blob/main/docs/ECOSYSTEM.md>
- 互操作说明：<https://github.com/XinOrigin/moon-warc/blob/main/docs/INTEROP.md>

如果你也在用 MoonBit 做数据管线、WebAssembly 工具或归档相关的东西，欢迎试用、提 issue，或者拿一个真实 WARC 来“砸场”——我们尤其想收集更多真实生产者的边角案例。

#MoonBit #WARC #WACZ #CommonCrawl #WebArchiving #LLM
