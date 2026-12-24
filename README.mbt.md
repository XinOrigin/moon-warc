# moon-warc

[![License: Apache-2.0](https://img.shields.io/badge/License-Apache--2.0-blue.svg)](https://github.com/XinOrigin/moon-warc/blob/main/LICENSE)
[![CI](https://github.com/XinOrigin/moon-warc/actions/workflows/ci.yml/badge.svg)](https://github.com/XinOrigin/moon-warc/actions/workflows/ci.yml)
[![mooncakes.io](https://img.shields.io/badge/mooncakes.io-XinOrigin%2Fmoon__warc-blue)](https://mooncakes.io/docs/XinOrigin/moon_warc)
[![Version: v0.8.8](https://img.shields.io/badge/Version-v0.8.8-green.svg)](https://github.com/XinOrigin/moon-warc/blob/main/CHANGELOG.md)

**纯 MoonBit、零依赖的网页归档与语料库**：ISO 28500 WARC 1.0/1.1 与 WARC/0.17、多成员 `.warc.gz`、5 算法摘要、HTTP/1.x Chunked、SURT/CDXJ/CDX-11、WACZ 1.1.1（SHA-256/MD5）、Sans-IO HTTP `206` 远程 `.wacz`、FineWeb-inspired 清洗去重与真实文件 CLI。一套源码编译到 `wasm`/`wasm-gc`/`js`/`native`。

> English: see [README.en.md].

> 当前发布 `v0.8.8`：CLI、24 互操作夹具、strict/compat、WARC/0.17、WACZ MD5 与 CDX-11；**711** 项四端测试（wasm-gc 675）、**40,649** 行源码（−50.3%）、验证/门禁、MCP v0.9 冻结 + stdio Spike。工具链：`moonc v1.0.0-rc3+59b6157b9`。

## 为什么 MoonBit 需要它

- **生态空白**：`mooncakes.io` 既有 `xiaojing012/moon-warc@0.1.0` 只做基础 WARC/1.1 读写/索引/校验/分片，其 `docs/limitations.md` 不做 HTTP 解析、摘要、`.warc.gz`、CDXJ 与 WACZ；本项目补齐端到端链路。
- **真实标准与真实文件**：ISO 28500 WARC 1.0/1.1、WARC/0.17、RFC 1951/1952、RFC 9112、RFC 3986/5952、PKWARE ZIP、WACZ 1.1.1；24 个真实互操作夹具与 `warcio 1.8.2`、`wacz 0.6.0`、`cdxj-indexer 1.5.0` 对照，差异见 [docs/INTEROP.md]。
- **四端一致**：同一套 Sans-IO 源码运行于 `wasm`/`wasm-gc`/`js`/`native`，零外部 `[deps]`；浏览器端含工作台/竞技场。

## 30 秒 Quickstart

```bash
# 0) 安装（仓库内直接 moon run）
moon add XinOrigin/moon_warc

# 1) 识别 / 校验 / 打包验真（默认 --strict；退出码 0/1/2）
moon run cmd/moon-warc --target native -- inspect docs/sample-cli.warc.gz
moon run cmd/moon-warc --target native -- validate docs/sample-cli.warc.gz --json
moon run cmd/moon-warc --target native -- pack docs/sample-cli.warc.gz -o /tmp/sample-cli.wacz
moon run cmd/moon-warc --target native -- verify /tmp/sample-cli.wacz

# 2) 远程 HTTP 206 回放（7 Range / 3 RTT / 6,425 of 56,113 B，省 88.5%）
moon run cmd/moon-warc --target native -- replay https://xinorigin.github.io/moon-warc/sample-timemachine.wacz --tail-bytes 2048

# 3) 目录批处理（递归 .warc/.warc.gz/.wacz；JSON 带 summary）
moon run cmd/moon-warc --target native -- validate docs/ --compat --json
```

其他子命令：`index`、`clean`、`--help`/`--version`；`inspect`/`validate`/`clean` 支持多文件/目录；`validate --compat` 对齐库级 strict/compat（已知怪癖降级 warning，结构损坏仍 error，截断 `TRUNCATED_ARCHIVE`）。见 [docs/QUICKSTART.md]。

## 证据表（主张 → 命令 / 夹具）

| 主张 | 复现命令 | 证据 / 夹具 |
| --- | --- | --- |
| 四端测试（711 项；wasm-gc 675，main `309858d`） | `moon test --warn-list '@a' --target all` | CI 3 OS；[docs/EVIDENCE.md] |
| 真实互操作 24 夹具 + 3 反向 | `python3 scripts/verify_interop.py` | `fixtures/interop/`、[docs/INTEROP.md] |
| 真实文件 CLI（replay/批处理/compat） | `bash scripts/verify_cli.sh` | `docs/sample-cli.warc(.gz)`、`docs/sample-timemachine.wacz` |
| 10 项原生微基准 | `moon bench --release --target native` | `moon_warc_bench_test.mbt`；见 [BENCHMARKS] |
| 92.37 MiB 四端吞吐（rc3） | `python3 scripts/run_benchmarks.py` | native 61.09 / wasm-gc 56.66 / js 16.41 / wasm 27.48 MiB/s（CPython 180.18） |
| 浏览器三后端竞技场 | [在线演示](https://xinorigin.github.io/moon-warc/) Tab 8 | WasmGC 347,262 B / Wasm 373,370 B / JS 2,306,347 B；7/7 `BIT_EXACT` |
| 远程 206 省流（fresh-session） | `moon run cmd/moon-warc --target native -- replay <wacz-url> --tail-bytes 2048` | 56,113 B 样本：CLI 7 Range / 3 RTT / 6,425 B（88.5%）；HTML 单快照 88.3%–88.6%（同会话 86.42%/84.61%；二进制约 2.1%） |
| 语料抽取评估 | `python3 scripts/corpus_eval.py` | 300 页 WebMainBench：F1 0.685 / 1.87 ms vs trafilatura 2.4.0 F1 0.810 / 26.16 ms（14× 更快）；[docs/CORPUS_EVAL.md] |
| 预言机与门禁 | `python3 scripts/verify_oracle.py && bash scripts/verify_all.sh` | Python 对照；`NOTICE`/`LICENSE` 逐字节、0 导入 Wasm、包零泄漏 |

## 可执行文档测试

```moonbit check
///|
test "readme: parse, validate, index, export" {
  let wire = @moon_warc.sample_archive_bytes()
  let records = @moon_warc.parse_archive(wire).unwrap()
  let report = @moon_warc.validate_archive(records)
  assert_true(report.is_valid())
  assert_eq(report.record_count, 6)
  let index = @moon_warc.build_cdxj_index(records, filename="sample.warc")
  assert_eq(index.length(), 3)
  assert_eq(
    index.lookup_exact("https://example.org:443/index.html#top").length(),
    2,
  )
  assert_eq(@moon_warc.resolve_revisits(records).length(), 1)
  assert_eq(@moon_warc.encode_archive(records), wire)
  assert_true(@moon_warc.export_jsonl(records).contains("Hello WARC"))
}
```

```moonbit check
///|
test "readme: .warc.gz round-trip and compressed offsets" {
  let records = @moon_warc.parse_archive(@moon_warc.sample_archive_bytes()).unwrap()
  let gz = @moon_warc.encode_archive_gz(records)
  let gz_records = @moon_warc.parse_archive_gz(gz).unwrap()
  assert_eq(gz_records.length(), 6)
  assert_true(@moon_warc.validate_archive(gz_records).is_valid())
  let index = @moon_warc.build_cdxj_index(gz_records, filename="sample.warc.gz")
  assert_eq(index.get(0).map(e => e.offset), Some(gz_records[2].offset))
  assert_eq(index.get(0).map(e => e.length), Some(gz_records[2].record_length))
}
```

```moonbit check
///|
test "readme: streaming .warc.gz, HTTP capture, WACZ 1.1.1" {
  let gz = @moon_warc.record_http_exchange_gz(
    request_id="<urn:uuid:req-1>",
    response_id="<urn:uuid:resp-1>",
    date="2026-11-27T12:00:00Z",
    target_uri="https://crawl.example.org/post",
    request_bytes=b"GET /post HTTP/1.1\r\nHost: crawl.example.org\r\n\r\n",
    response_bytes=b"HTTP/1.1 200 OK\r\nContent-Type: text/html\r\n\r\n<h1>Captured</h1>",
  )
  let reader = @moon_warc.new_gz_reader()
  let out = []
  let mut pos = 0
  while pos < gz.length() {
    let end = if pos + 13 > gz.length() { gz.length() } else { pos + 13 }
    reader.feed(gz[pos:end])
    while true {
      match reader.next_record() {
        Ok(Some(r)) => out.push(r)
        Ok(None) => break
        Err(_) => fail("WarcGzReader failed")
      }
    }
    pos = end
  }
  assert_eq(reader.finish(), Ok(()))
  assert_eq(out.length(), 2)
  let pkg = @moon_warc.package_wacz(
    out,
    gz,
    warc_filename="crawl.warc.gz",
    title="Capture",
  ).unwrap()
  let insp = @moon_warc.verify_wacz(pkg.bytes).unwrap()
  assert_eq(insp.entry_count, 5)
  assert_eq(insp.range_verified_records, 1)
}
```

## Limitations（不做什么）

- 支持 ISO 28500 WARC 1.0/1.1 与 WARC/0.17（IA 预 ISO 草案）；不支持 ARC。
- 仅 gzip/DEFLATE（无 Zstd/LZ4/Brotli）；WACZ 为 PKWARE STORE，远程 206 仅单成员、非分段、STORE；不验证发布者签名（仅 SHA-256/MD5 清单 + CDXJ/WARC 摘要绑定），不做加密。
- 不做分布式/集群、网络 I/O（Sans-IO，调用方驱动 HTTP 206）、磁盘持久化（CLI 除外）。
- `corpus/` 是 FineWeb-inspired 启发式，非 FineWeb 管线复刻或质量等价声明；不支持 GBK/Big5/Shift_JIS/EUC-KR 与 `br`/`zstd`。
- 性能数字依赖机器/工具链；真实 WARC 上慢于 warcio/FastWARC，卖点是纯 MoonBit 零 FFI 四端可移植。见 [docs/LIMITATIONS.md]。

## 生态与文档

- 对比 `xiaojing012/moon-warc@0.1.0`：补齐 `.warc.gz`、5 摘要、HTTP Chunked、SURT/CDXJ/CDX-11、WACZ 1.1.1、远程 206、`corpus/` 与 CLI；边界见 [docs/FAQ.md]。
- **MCP-first v0.9**：`docs/mcp/` 冻结 12 工具/Job/Artifact/威胁模型；`mcp/` 为 TypeScript MCP SDK 1.32.3 stdio Spike（`inspect_archive`/`validate_archive`，27/27 测试）；核心纯 MoonBit，CLI 为第一阶段适配器。
- **验证与门禁**：`verification/{formal,concurrency,invariants}/` 可执行模型；`tools/gates/`（docs/notice/package/bench/mutation）与 nightly。
- 文档：[ARCHITECTURE](https://github.com/XinOrigin/moon-warc/blob/main/docs/ARCHITECTURE.md) · [FAQ](https://github.com/XinOrigin/moon-warc/blob/main/docs/FAQ.md) · [EVIDENCE](https://github.com/XinOrigin/moon-warc/blob/main/docs/EVIDENCE.md) · [LIMITATIONS](https://github.com/XinOrigin/moon-warc/blob/main/docs/LIMITATIONS.md) · [INTEROP](https://github.com/XinOrigin/moon-warc/blob/main/docs/INTEROP.md) · [BENCHMARKS](https://github.com/XinOrigin/moon-warc/blob/main/docs/BENCHMARKS.md) · [CORPUS_EVAL](https://github.com/XinOrigin/moon-warc/blob/main/docs/CORPUS_EVAL.md) · [Q2_JUDGING_DOSSIER](https://github.com/XinOrigin/moon-warc/blob/main/docs/Q2_JUDGING_DOSSIER.md) · [CHANGELOG] · [AI_USAGE](https://github.com/XinOrigin/moon-warc/blob/main/AI_USAGE.md)
- 在线演示：<https://xinorigin.github.io/moon-warc/> · [Apache-2.0](https://github.com/XinOrigin/moon-warc/blob/main/LICENSE) · [NOTICE](https://github.com/XinOrigin/moon-warc/blob/main/NOTICE) / [docs/NOTICE](https://github.com/XinOrigin/moon-warc/blob/main/docs/NOTICE)

[docs/EVIDENCE.md]: https://github.com/XinOrigin/moon-warc/blob/main/docs/EVIDENCE.md
[docs/INTEROP.md]: https://github.com/XinOrigin/moon-warc/blob/main/docs/INTEROP.md
[docs/BENCHMARKS.md]: https://github.com/XinOrigin/moon-warc/blob/main/docs/BENCHMARKS.md
[docs/LIMITATIONS.md]: https://github.com/XinOrigin/moon-warc/blob/main/docs/LIMITATIONS.md
[docs/FAQ.md]: https://github.com/XinOrigin/moon-warc/blob/main/docs/FAQ.md
[docs/CORPUS_EVAL.md]: https://github.com/XinOrigin/moon-warc/blob/main/docs/CORPUS_EVAL.md
[CHANGELOG]: https://github.com/XinOrigin/moon-warc/blob/main/CHANGELOG.md
[README.en.md]: https://github.com/XinOrigin/moon-warc/blob/main/README.en.md
