# moon-warc

[![License: Apache-2.0](https://img.shields.io/badge/License-Apache--2.0-blue.svg)](https://github.com/XinOrigin/moon-warc/blob/main/LICENSE)
[![CI](https://github.com/XinOrigin/moon-warc/actions/workflows/ci.yml/badge.svg)](https://github.com/XinOrigin/moon-warc/actions/workflows/ci.yml)
[![mooncakes.io](https://img.shields.io/badge/mooncakes.io-XinOrigin%2Fmoon__warc-blue)](https://mooncakes.io/docs/XinOrigin/moon_warc)
[![Version: v0.8.6](https://img.shields.io/badge/Version-v0.8.6-green.svg)](https://github.com/XinOrigin/moon-warc/blob/main/CHANGELOG.md)

**纯 MoonBit、零第三方依赖的网页归档与语料工具库**：ISO 28500 WARC 1.0/1.1、多成员 `.warc.gz`（RFC 1951/1952）、MD5/SHA-1/256/384/512 验真、HTTP/1.x 与 Chunked、SURT/CDXJ/CDX-11、WACZ 1.1.1 打包/验真、Sans-IO HTTP `206` 远程 `.wacz` 回放、FineWeb-inspired HTML 清洗与 SimHash/MinHash 去重，以及真实文件 CLI。一套源码编译到 `wasm`、`wasm-gc`、`js`、`native`。

> English: zero-dependency pure-MoonBit WARC/WACZ/HTTP-206/corpus library with a real-file CLI. See [README.en.md].

> 当前发布 `v0.8.6`；`v0.8.7`（见 [CHANGELOG]）新增真实文件 CLI、24 个互操作夹具与 strict/compat 双轨校验。工具链：`moonc v1.0.0-rc3+59b6157b9`（最低 rc3）。

## 为什么 MoonBit 需要它

- **生态空白**：`mooncakes.io` 既有 `xiaojing012/moon-warc@0.1.0` 只做基础 WARC/1.1 流式读写/索引/校验/分片；其 `docs/limitations.md` 明确不做 HTTP 解析、摘要计算、`.warc.gz`、CDXJ 与 WACZ。本项目补齐压缩、验真、索引、打包、按需回放到语料清洗的端到端链路。
- **真实标准与真实文件**：ISO 28500 WARC 1.0/1.1、RFC 1951/1952、RFC 9112、RFC 3986/5952、PKWARE ZIP、WACZ 1.1.1；24 个真实互操作夹具（warcio / py-wacz / ReplayWeb.page / Common Crawl / Internet Archive）与 `warcio 1.8.2`、`wacz 0.6.0`、`cdxj-indexer 1.5.0` 对照，差异见 [docs/INTEROP.md]。
- **四端一致**：同一套 Sans-IO 源码在 `wasm` / `wasm-gc` / `js` / `native` 上运行，零外部 `[deps]`；浏览器端有离线工作台与三后端竞技场。

## 30 秒 Quickstart（真实文件 CLI）

```bash
# 0) 在消费工程中安装（仓库内可直接 moon run cmd/moon-warc）
moon add XinOrigin/moon_warc

# 1) 识别格式、记录数、类型分布与偏移
moon run cmd/moon-warc --target native -- inspect docs/sample-cli.warc.gz

# 2) 校验 ISO 28500（默认 --strict；--compat 兼容已知怪癖；退出码 0/1/2）
moon run cmd/moon-warc --target native -- validate docs/sample-cli.warc.gz --json

# 3) 打包 WACZ 1.1.1 并验真
moon run cmd/moon-warc --target native -- pack docs/sample-cli.warc.gz -o /tmp/sample-cli.wacz
moon run cmd/moon-warc --target native -- verify /tmp/sample-cli.wacz
```

其他子命令：`index`、`clean`、`--help`、`--version`；示例见 [docs/QUICKSTART.md](https://github.com/XinOrigin/moon-warc/blob/main/docs/QUICKSTART.md)。

## 证据表（主张 → 命令 / CI / 夹具）

| 主张 | 复现命令 | 证据 / 夹具 |
| --- | --- | --- |
| 四端测试通过（391 项，main `d43b4f3`） | `moon test --warn-list '@a' --target all` | CI `Check and Test`（3 OS）；[docs/EVIDENCE.md] |
| 真实互操作 24 夹具 + 3 反向 | `python3 scripts/verify_interop.py` | `fixtures/interop/`、[docs/INTEROP.md] |
| 真实文件 CLI（native & js） | `bash scripts/verify_cli.sh` | `docs/sample-cli.warc(.gz)`、`docs/sample-timemachine.wacz` |
| 10 项原生微基准 | `moon bench --release --target native` | `moon_warc_bench_test.mbt`；机器/日期见 [BENCHMARKS](https://github.com/XinOrigin/moon-warc/blob/main/docs/BENCHMARKS.md) |
| 92.37 MiB 四端吞吐（v0.5.0 CNB 基线） | `python3 scripts/run_benchmarks.py` | native 76.26 / wasm-gc 68.42 / js 43.76 / wasm 31.74 MiB/s；rc3 刷新见 BENCHMARKS |
| 差分预言机 | `python3 scripts/verify_oracle.py` | Python `hashlib`/`zlib`/`zipfile`/`json` 对照；native & js |
| 浏览器三后端竞技场 | [在线演示](https://xinorigin.github.io/moon-warc/) Tab 8 | 零导入 WasmGC 326,162 B / Wasm 415,522 B / JS 2,232,689 B；7/7 `BIT_EXACT` |
| 远程 206 省流（fresh-session） | `moon run cmd/moon-warc --target native -- inspect docs/sample-timemachine.wacz --json` | 56,112 B 合成样本：HTML 单快照 88.3%–88.6%（不含 HTTP 头/TLS/静态资源；同会话 86.42%/84.62%；二进制约 2.1%） |
| 合规与打包门禁 | `bash scripts/verify_all.sh` | `NOTICE`/`LICENSE` 逐字节、0 导入 Wasm、`moon package --list` 零泄漏 |

## 可执行文档测试

以下 3 个示例由 `moon test` 编译执行：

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

- 仅 ISO 28500 WARC 1.0/1.1；不支持 WARC/0.17、ARC。
- 仅 gzip/DEFLATE；不支持 Zstd/LZ4/Brotli；WACZ 打包为 PKWARE STORE，远程 206 仅单成员、非分段、STORE。
- 不验证 WACZ 发布者数字签名（仅数据完整性：SHA-256 清单 + CDXJ/WARC 摘要绑定）；不做加密。
- 不做分布式/集群、网络 I/O（Sans-IO，调用方驱动 HTTP 206）、磁盘持久化（CLI 除外）。
- `corpus/` 是 FineWeb-inspired 启发式（HTML 清洗、语种、MATTR、SimHash/MinHash），非 FineWeb 管线复刻或质量等价声明；不支持 GBK/Big5/Shift_JIS/EUC-KR 与 `br`/`zstd` Content-Encoding。
- 性能数字依赖机器与工具链；v0.5.0 CNB 基线不是当前硬件保证。详见 [docs/LIMITATIONS.md]。

## 生态与文档

- 对比 `xiaojing012/moon-warc@0.1.0`：补齐 `.warc.gz` 多成员流式编解码、5 算法摘要、HTTP/1.x Chunked、SURT/CDXJ/CDX-11、WACZ 1.1.1、远程 206、`corpus/` 清洗去重与真实 CLI；边界见 [docs/FAQ.md]。
- 文档：[ARCHITECTURE](https://github.com/XinOrigin/moon-warc/blob/main/docs/ARCHITECTURE.md) · [FAQ](https://github.com/XinOrigin/moon-warc/blob/main/docs/FAQ.md) · [EVIDENCE](https://github.com/XinOrigin/moon-warc/blob/main/docs/EVIDENCE.md) · [LIMITATIONS](https://github.com/XinOrigin/moon-warc/blob/main/docs/LIMITATIONS.md) · [QUICKSTART](https://github.com/XinOrigin/moon-warc/blob/main/docs/QUICKSTART.md) · [INTEROP](https://github.com/XinOrigin/moon-warc/blob/main/docs/INTEROP.md) · [BENCHMARKS](https://github.com/XinOrigin/moon-warc/blob/main/docs/BENCHMARKS.md) · [Q2_JUDGING_DOSSIER](https://github.com/XinOrigin/moon-warc/blob/main/docs/Q2_JUDGING_DOSSIER.md) · [CHANGELOG] · [AI_USAGE](https://github.com/XinOrigin/moon-warc/blob/main/AI_USAGE.md) · [PROJECT_PROPOSAL](https://github.com/XinOrigin/moon-warc/blob/main/PROJECT_PROPOSAL.md) · [README.en.md]
- 在线演示：<https://xinorigin.github.io/moon-warc/> · 协议：[Apache-2.0](https://github.com/XinOrigin/moon-warc/blob/main/LICENSE) · 归属：[NOTICE](https://github.com/XinOrigin/moon-warc/blob/main/NOTICE) / [docs/NOTICE](https://github.com/XinOrigin/moon-warc/blob/main/docs/NOTICE)

[docs/EVIDENCE.md]: https://github.com/XinOrigin/moon-warc/blob/main/docs/EVIDENCE.md
[docs/INTEROP.md]: https://github.com/XinOrigin/moon-warc/blob/main/docs/INTEROP.md
[docs/BENCHMARKS.md]: https://github.com/XinOrigin/moon-warc/blob/main/docs/BENCHMARKS.md
[docs/LIMITATIONS.md]: https://github.com/XinOrigin/moon-warc/blob/main/docs/LIMITATIONS.md
[docs/FAQ.md]: https://github.com/XinOrigin/moon-warc/blob/main/docs/FAQ.md
[CHANGELOG]: https://github.com/XinOrigin/moon-warc/blob/main/CHANGELOG.md
[README.en.md]: https://github.com/XinOrigin/moon-warc/blob/main/README.en.md
