# `moon-warc` v0.8.1 / v0.8.2 核心验真与分片重组整改说明及验证报告

> **针对 MoonBit 开源大赛十一月黑客松正式验收反馈的定向修复与 ISO 28500:2017 / RFC 9112 深度红队加固**  
> **版本演进：** `v0.8.0`（验收基线） → `v0.8.1`（定向修复两项验收缺陷，commit `18a972b`） → `v0.8.2`（全核心红队审计 6 P0 + 5 P1 + 3 P2 加固与 `warcio` 双向互操作实测）  
> **仓库 / 注册表 / CI：** [GitHub Releases (`v0.8.2`)](https://github.com/XinOrigin/moon-warc/releases/tag/v0.8.2) · [mooncakes.io (`XinOrigin/moon_warc`)](https://mooncakes.io/docs/XinOrigin/moon_warc) · [3-OS GitHub Actions CI](https://github.com/XinOrigin/moon-warc/actions/workflows/ci.yml)

---

## 1. 验收反馈逐条映射与根因定位

十一月黑客松组委会正式验收反馈原文：

> 「归档巡检会误报合法载荷摘要，还会把缺失末段的归档当成完整内容返回，核心验真和重组结果不可靠。」

| 验收缺陷项 | `v0.8.0` 缺陷根因与最小复现 | `v0.8.1` + `v0.8.2` 修复位置与行为 | 对应回归测试 & 预言机探针 |
| :--- | :--- | :--- | :--- |
| **问题 1：归档巡检会误报合法载荷摘要** | 1. `validate_archive` 仅对 `response` 解析 HTTP 载荷，未对 `application/http; msgtype=request` 解析请求体，而是直接对包含请求头的整块 `rec.payload` 计算摘要，导致合法 HTTP `request`（含 `GET`/`POST`/Chunked）全量误报 `PAYLOAD_DIGEST_MISMATCH`。<br>2. 非 HTTP `response`（如 Heritrix / Common Crawl `Content-Type: text/dns`）被强制送入 `parse_http_response`，误报 `INVALID_HTTP_PAYLOAD`。<br>3. `WARC-Truncated` 截断记录按完整载荷比对摘要，导致截断前合法 `WARC-Payload-Digest` 或半截 chunk 误报失败。<br>4. `continuation` 分片携带 ISO 28500 §5.10 逻辑整包 `WARC-Payload-Digest` 时被拿单段字节哈希比对，必然误报。<br>5. 未跳过 RFC 9110 `1xx`（`100 Continue`）中间响应、未兼容 RFC 9112 无响应体 `204`/`304`/`HEAD`/`CONNECT 2xx` 携带 `Transfer-Encoding: chunked`。<br>6. 未支持 RFC 4648 Base64、`sha-1:`/`sha-256:` 连字符算法名，且将 ISO 28500 §5.9/§5.10 允许的合法非 SHA-1/SHA-256 算法（如 `sha512:`、`md5:`）误判为 `Error`。 | - `validate/validate.mbt`：按 `Content-Type` (`application/http`) 精确分流 HTTP `request` / HTTP `response` / 非 HTTP 记录；`WARC-Truncated` 继续严格校验 `WARC-Block-Digest` 并对 `WARC-Payload-Digest` 做语法校验不误报；`continuation` 仅在整链重组完成后核验逻辑 `WARC-Payload-Digest`；支持 `HEAD` & `CONNECT 2xx` 并发/独立无体 chunked 响应；合法但未内置的算法（`sha512:`、`md5:`）降级为 `Warning("UNSUPPORTED_DIGEST_ALGORITHM")` 而非 `Error`。<br>- `http_payload/http_payload.mbt`：跳过 `1xx`（非 `101`）中间响应、支持 `204`/`304` 无体 chunked、新增 `HttpRequest::is_chunked` / `extract_request_entity_body`、按 RFC 9112 §6.3 仅检查末尾 `Transfer-Encoding` token 为 `chunked`。<br>- `digest/base32.mbt` & `digest/warc_digest.mbt`：新增严格 RFC 4648 `base64_decode`、`sha-1:`/`sha-256:` 归一化与 RFC 7230 算法 token 校验。<br>- `codec/writer.mbt` & `pipeline/wacz_remote.mbt`：同步对齐 `Content-Type`、`WARC-Truncated` 与空体 chunked 摘要逻辑。 | - `validate/validate_test.mbt`（HTTP POST/GET request、`text/dns`、`100 Continue`、`204`/`304`/`HEAD`/`CONNECT 2xx`、`WARC-Truncated`、Base64/连字符摘要、分片逻辑摘要、分片 `revisit`）<br>- `validate/negative_test.mbt`（合法 `md5:`/`sha512:` 仅 Warn，篡改请求/DNS/并发 `GET` 仍严格报 Error）<br>- `digest/digest_test.mbt`<br>- `scripts/verify_oracle.py` (`V082_CONF`) |
| **问题 2：把缺失末段的归档当成完整内容返回** | 1. `pipeline/segment.mbt` 中 `reassemble_segments` 将末段 `WARC-Segment-Total-Length` 视为可选：当缺失末段（例如 3 段仅剩前 2 段且均无 `WARC-Segment-Total-Length`）且未带 `WARC-Payload-Digest` 时，`reassemble_segments` 竟返回 `Ok([truncated_record])`，将残缺内容当作完整记录返回。<br>2. `validate_archive` 未执行跨记录 ISO 28500 §9 分片链完整性巡检，仅做单记录语法检查，对孤立 `WARC-Segment-Number: 1` 或缺失末段返回 `is_valid() == true`。 | - `pipeline/segment.mbt`：`reassemble_segments` 强制要求末段 `continuation` 必须携带合法且唯一的 `WARC-Segment-Total-Length`（缺失直接返回 `Err(TotalLengthMismatch(...))`）；禁止在首段或非末段出现 `WARC-Segment-Total-Length`；校验每段 `Content-Length` 与 `WARC-Block-Digest`；禁止在首段/中间段出现 `WARC-Truncated`，并在重组时按 ISO 28500 §9 继承末段 `WARC-Truncated`；全链校验首段与各 `continuation` 的逻辑 `WARC-Payload-Digest`。<br>- `validate/validate.mbt`：新增跨记录 §9 分片链巡检，显式报错 `INCOMPLETE_SEGMENTED_RECORD`、`OUT_OF_ORDER_SEGMENT`、`INVALID_SEGMENT_TOTAL_LENGTH`、`SEGMENT_TOTAL_LENGTH_MISMATCH`、`INVALID_SEGMENT_TRUNCATION`、`SEGMENT_TARGET_URI_MISMATCH`，并对完整链路重组后核验逻辑 `WARC-Payload-Digest`。 | - `pipeline/pipeline_test.mbt`（缺失末段 / 孤立首段 / 非末段总长 / 首段或中间段非法截断 / URI 不匹配均返回 `Err`）<br>- `validate/negative_test.mbt`（孤立首段、缺失末段、总长不匹配、重组后逻辑摘要篡改、非法分片截断均报 `Error`）<br>- `scripts/verify_oracle.py` (`V082_MISS_FINAL`) |

---

## 2. `v0.8.2` 深度 ISO 28500:2017 / RFC 9112 红队加固汇总

在 `v0.8.1` 修复上述两项验收缺陷后，针对全部核心包（`header/`、`digest/`、`http_payload/`、`codec/`、`validate/`、`pipeline/`、`cdxj/`）开展独立红队合规审计，并一次性修复 **6 项 P0 + 5 项 P1 + 3 项 P2**：

| 编号 | 级别 | 修复内容 | 涉及模块 |
| :--- | :--- | :--- | :--- |
| `P0-1` | **P0** | 拦截重复单值 WARC 头走私与摘要绕过：`parse_content_length` 拒绝重复 `Content-Length`（线级 `parse_all`/`WarcReader` 即刻失败）；`validate_archive` 对除 `WARC-Concurrent-To` 外全部 ISO 28500 §5 重复字段报 `DUPLICATE_HEADER`；`reassemble_segments` 拒绝分片重复单值头。 | `header/`, `validate/`, `pipeline/` |
| `P0-2` | **P0** | 消除非 SHA-1/SHA-256 合法摘要（`sha512:`、`sha384:`、`md5:`）在 `validate_archive` 与 `reassemble_segments` 中的误报（降级为 `Warning("UNSUPPORTED_DIGEST_ALGORITHM")`），同时严格校验 `parse_warc_digest` 的 RFC 7230 算法 token 与摘要编码字符。 | `digest/`, `validate/`, `pipeline/` |
| `P0-3` | **P0** | 兼容 ISO 28500:2009 (`WARC/1.0`) 与 GNU `wget --warc-file` 的尖括号 `WARC-Target-URI: <http://...>`（在 `target_uri()` / `refers_to_target_uri()` 自动剥离尖括号，保留原始 `fields` 字节无损往返），防止 CDXJ / CDX-11 / WACZ / SURT 过滤丢弃全部 WARC/1.0 记录。 | `header/`, `cdxj/`, `pipeline/` |
| `P0-4` | **P0** | 全面修复分片记录上的 `WARC-Truncated` 语义：`segment_record` 将 `WARC-Truncated` 从首段移至仅末段 `continuation`；`validate_archive` 与 `reassemble_segments` 拒绝首段及中间段的非法 `WARC-Truncated`（`INVALID_SEGMENT_TRUNCATION`），防止借首段截断绕过摘要验真。 | `pipeline/segment.mbt`, `validate/` |
| `P0-5` | **P0** | 加固 `segment_record` 输入边界：拒绝 `continuation` 记录、已分片源记录及非 `<...>` 格式 `WARC-Record-ID`，禁止为无摘要 `revisit` 伪造 `WARC-Payload-Digest`。 | `pipeline/segment.mbt` |
| `P0-6` | **P0** | 扩展无体 chunked HTTP 响应兼容至 `CONNECT 2xx`、无并发 `request` 的独立 `HEAD` 响应（如 Common Crawl 仅响应归档，同时在存在并发 `GET` 或摘要不匹配 `b""` 时仍严格报错）、分片 `HEAD`/`CONNECT` 及 `encode_record(auto_digest=true)`。 | `validate/`, `pipeline/`, `codec/writer.mbt` |
| `P1-1` | **P1** | 补齐 §6.9 / §5.19 / §9 分片链完整性校验：跨段 `WARC-Target-URI` 一致性（`SEGMENT_TARGET_URI_MISMATCH`）、非 `continuation` 禁止 `WARC-Segment-Origin-ID`（`INVALID_SEGMENT_ORIGIN_ID`）、分片唯一 `<...>` ID 与 `Content-Length` 核验、豁免分片 `revisit` 的原始载荷摘要误报。 | `validate/`, `pipeline/segment.mbt` |
| `P1-2` | **P1** | `cdxj::from_record` 对携带 HTTP 响应头的 `revisit` 记录固定输出 `"mime": "warc/revisit"`（同时保留 HTTP `status`），对齐 `pywb` / `ReplayWeb.page` / `cdxj-indexer` 生态约定。 | `cdxj/cdxj.mbt` |
| `P1-3` | **P1** | `resolve_revisits` 按规范化摘要跨编码匹配（Base32 / Base64 / Hex / 连字符）、优先使用 `WARC-Refers-To-Target-URI`、禁止空摘要误配，并将 `ByRecordId` 目标限定为载荷承载型原始记录（杜绝循环 `revisit` 与指向 `request`/`warcinfo`）。 | `validate/revisit.mbt` |
| `P1-5` | **P1** | `validate_archive` 严格校验 `WARC-Refers-To` 与 `WARC-Concurrent-To` 的 `<uri>` 语法，畸形值升级为 `Error("INVALID_REFERS_TO")` / `Error("INVALID_CONCURRENT_TO")`。 | `validate/validate.mbt` |
| `P1-6` | **P1** | 修复 `export_jsonl` 与 `export_cdx11` 在 RFC 9110 `100 Continue` / `103 Early Hints` 响应上过早截断至首个 `\r\n\r\n` 导致状态码与 `Location` 丢失的问题。 | `pipeline/export.mbt` |
| `P2-2/3` | **P2** | `http_payload` 严格要求 3 位 HTTP 状态码（拒绝 `00200`）、传播 `1xx` 后续畸形最终响应错误、按 RFC 9112 §6.3 检查最后一个 `Transfer-Encoding` token；`WarcDate::parse` 按 ISO 28500:2017 §5.4 限制小数秒 1..9 位，`validate_archive` 对 `WARC/1.0` 小数秒报 `Warning("WARC10_FRACTIONAL_DATE")`。 | `http_payload/`, `header/date.mbt`, `validate/` |

---

## 3. 自动化测试、差分预言机与第三方互操作验证清单

### 3.1 四目标严格测试与全门禁 (`scripts/verify_all.sh`)

- `moon fmt --check` & `moon info` (`.mbti` 零漂移)：**通过**
- `moon check --deny-warn --target all`：**0 warnings / 0 errors**
- `moon test --deny-warn --target <t>`：
  - `native`：**312 / 312 passed**
  - `js`：**312 / 312 passed**
  - `wasm`：**312 / 312 passed**
  - `wasm-gc`：**312 / 312 passed**
- `python3 scripts/verify_oracle.py`（`native` 与 `js` 输出逐字节一致）：**PASSED**（含 `V082_CONF`、`V082_MISS_FINAL`、`V082_DUP_CL` 独立 Python 构造探针）
- `python3 scripts/build_web_demo.py`：**`WEB_BUNDLE_OK`** + **`ARENA_3BACKEND_OK parity=BIT_EXACT`**
- `moon package --list`：**零非包文件泄漏**

### 3.2 外部标准实现 `warcio==1.8.2` 双向互操作实测

在独立 Python 虚拟环境中安装 WebRecorder 官方 `warcio==1.8.2` 执行双向验证：

1. **正向 (`warcio.WARCWriter` → `moon-warc`)**：
   - 使用 `warcio` 生成 7 条记录的真实 WARC/1.1 多成员 `.warc.gz`（含 `warcinfo`、HTTP GET `request`、HTTP POST `request`、HTTP 200 `response`、HTTP 200 `Transfer-Encoding: chunked` `response`、Heritrix 风格 `text/dns` `response`、`revisit`）及 WARC/1.0 `304`/`204` 归档。
   - `moon-warc` (`parse_archive_gz` / `parse_archive` + `validate_archive` + `resolve_revisits` + `build_cdxj_index`) 全部解析通过、**`error_count == 0`（零误报）**，并准确溯源 `revisit`。
2. **反向 (`moon-warc` → `warcio.ArchiveIterator(check_digests=True)`)**：
   - `moon_warc_corpus.warc.gz` 全部 **7/7** 记录在 `warcio` `check_digests=True` 下均为 `passed=True, problems=[]`。
   - `moon_warc_sample.warc.gz` 中全部非 chunked 记录（`warcinfo`、`request`、`metadata`、`resource`、`revisit`）均通过 `warcio` 验真；仅 `#2`（`Transfer-Encoding: chunked`）呈现已知规范差异：`moon-warc` 严格遵循 **ISO 28500:2017 §5.10** 对去块化后的 HTTP `entity-body` 计算 `WARC-Payload-Digest`，而 `warcio.DigestVerifyingReader` 按未去块原始线字节计算。

### 3.3 全新独立工程公共注册表消费端实测

在仓库外部全新临时目录通过公开注册表 `moon add XinOrigin/moon_warc@0.8.3` 安装并编写黑盒消费端测试，覆盖 `warcio` 真实归档解析验真、完整分片重组、缺失末段双重拦截（`INCOMPLETE_SEGMENTED_RECORD` + `Err(TotalLengthMismatch)`）及二进制 `.wacz` 打包验真，4 个目标（`native`、`js`、`wasm`、`wasm-gc`）全部通过。

---

## 4. `v0.8.3` 第三方工具链实战对标补充加固（`wacz==0.6.0` / `cdxj-indexer==1.5.0`）

在 `v0.8.2` 基础上，进一步引入 WebRecorder 官方 **`wacz==0.6.0`**（含 Frictionless 校验）与 **`cdxj-indexer==1.5.0`** 开展全链路双向实战验证，发现并修复以下 5 项互操作与边界问题（总测试提升至四端 **`315/315`**）：

1. **修复 `wacz validate` 校验 `pages/pages.jsonl` 的 Frictionless `blank-row` 失败 (`pipeline/wacz.mbt`)**：`build_wacz_pages_jsonl` 对无 `<title>` HTML 页面统一回退输出 URL 作为 `"title"`（并支持解压 `Content-Encoding: gzip` HTTP 响应体提取 `<title>`），使 `sample.wacz` 与 `sample-timemachine.wacz` 均通过官方 `wacz validate`（`exit 0`）。
2. **补齐 `py-wacz` / `cdxj-indexer` 省略 `"warc-type"` 与裸 Base32 摘要的远程 HTTP 206 回放兼容 (`cdxj/cdxj.mbt`, `pipeline/wacz_remote.mbt`)**：`cdxj::parse_line` 根据 `"mime": "warc/revisit"` 自动推断 `"revisit"`；`WaczRemoteSession` 兼容 `cdxj-indexer` 无 `"warc-type"`/`"status"` 的 `resource` 记录、无前缀 Base32/Hex 摘要、大小写敏感 Base64 非 SHA 摘要、`WARC-Truncated` / 无体 chunked 响应及合法 `sha512:`/`md5:` 摘要。
3. **压缩索引解压上限与溢出边界防护 (`pipeline/wacz.mbt`)**：为 `verify_wacz` 中 `.cdx.gz`/`.cdxj.gz` 解压加入 128 MiB `max_output_bytes` 上限、溢出安全的 `off > full_len || len > full_len - off` 切片校验及多空格 CDXJ 行解析。
4. **残余 ISO 28500 头字段与校验一致性加固 (`header/header.mbt`, `validate/validate.mbt`)**：统一对 `record_id()` / `refers_to()` / `concurrent_to()` / `segment_origin_id()` 去首尾空白，拒绝空值或非法 RFC 7230 token 的 `WARC-Type`（`Error("INVALID_WARC_TYPE")`），并在分片链未闭合时也保留 `Warning("UNSUPPORTED_DIGEST_ALGORITHM")` 告警。
5. **双向互操作实测通过**：`wacz validate` 对 `sample.wacz` 与 `sample-timemachine.wacz` 均返回 `Validation succeeded (exit 0)`；官方 `py-wacz 0.6.0` 生成的完整 `.wacz`（含 `index.cdx.gz`、`index.idx`、`pages.jsonl`）被 `moon-warc` 验真通过；`cdxj-indexer 1.5.0` 对 `moon_warc_sample.warc.gz` 的索引偏移/长度/MIME 与 `moon-warc` 完全一致。

---

## 5. `v0.8.4–v0.8.8` 后续演进：5 算法全闭环验真与明确边界（Non-Goals）

在 `v0.8.2–v0.8.3` 基础上，`v0.8.4–v0.8.8` 进一步在严格校验入口（`reassemble_segments`、`WaczRemoteSession`、`export_jsonl` 等，区分于对未知扩展算法报 Warning 的 `validate_archive`）升级为 **fail-closed** 实现（四端全量测试由 `315` 提升至 **`711/711 passed`**（main `309858d`；wasm-gc 675）；main `309858d` 3-OS CI 全绿（run 51627342805，见 [`docs/EVIDENCE.md`](EVIDENCE.md)）；v0.8.8 另完成 −50.3% 瘦身、形式化/并发/不变量模型与自动化门禁：

1. **5 算法纯 MoonBit 增量/多编码验真与 fail-closed 阻断（`digest/`, `pipeline/segment.mbt`, `pipeline/wacz_remote.mbt`, `validate/`）**：
   - 新增纯 MoonBit RFC 1321 **`MD5`**（`Md5Hasher` / `md5`）与 FIPS 180-4 **`SHA-384` / `SHA-512`**（`Sha384Hasher` / `Sha512Hasher`），覆盖 Base32（含 32 位 Hex MD5 与 `======` Base32 歧义消解）、标准/URL-safe Base64、Hex 及连字符算法名（`sha-1:` / `sha-256:` / `sha-384:` / `sha-512:`）。
   - `reassemble_segments` 与 `WaczRemoteSession` 彻底移除 `Err(@digest.InvalidAlgorithm(_)) => Ok(())` 降级放行，对未知或伪造算法（如 `sha999:`）在正常、截断及 `revisit` 路径一律 fail-closed 拒收；`validate_archive` 则继续按 ISO 28500 对语法合法但未内置的扩展算法输出 `Warning("UNSUPPORTED_DIGEST_ALGORITHM")`，对畸形或失配摘要报 `Error`。
2. **协议与容器纵深补齐（`v0.8.4–v0.8.5`）**：
   - 补齐 RFC 3986 §6.2.2/§6.2.3 & RFC 5952 URI/IPv6 等价归一化服务 `revisit` 与 §9 分片校验、孤立 `continuation` 分片链巡检、`revisit` 环路与非载荷目标拦截、RFC 9112 §6.3 `Content-Length` 截断/冲突与 `Transfer-Encoding` 走私拦截、WARC/HTTP RFC 7230 字段名与裸 CR/LF 拒绝、`verify_wacz` 128 MiB 累计索引上限与单成员 Range 切片校验，以及 `WaczRemoteSession` 累计清单字节上限、ZIP64 `0xffffffffU` LFH 自动重试和分段/未验块摘要截断/带体 `revisit` 回放拒收。
3. **明确范围与非目标（Honest Non-Goals）**：
   - **字符集解码（`corpus/`）**：支持 UTF-8（含 BOM 剥离）及显式声明的 `ISO-8859-1` / `Windows-1252`（`latin1` / `cp1252`）`Content-Type` 字符集；**不包含**任意遗留区域编码转码（如 `GBK`、`Big5`、`Shift_JIS`、`EUC-KR` 等回退为 lossy UTF-8 解码）。
   - **HTTP `Content-Encoding`**：支持有界流式 `gzip`（`x-gzip`）与 `deflate`（RFC 1950 zlib + raw RFC 1951 回退）；**不包含** `br`（Brotli）或 `zstd` 解码（`CorpusPipeline::unsupported_encoding_counts()` 会单独计数并丢弃）。
   - **远程 HTTP `206` `.wacz` 回放（`WaczRemoteSession`）**：面向 `PKWARE STORE` `.wacz` 归档提供单 WARC 成员、单条非分段记录的按需 `Range` 回放与密码学验真；**不包含**跨多个 HTTP `206` 分片的 §9 分段重组，也不支持直接对 `DEFLATE` 压缩态 `archive/*.warc.gz` ZIP 条目做单记录局部 `Range` 解压。
