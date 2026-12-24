# moon-warc 核心算法形式化模型与模型检查

本目录为 `XinOrigin/moon-warc` 的核心算法提供**可执行形式化模型**、**可复现的穷举/有界模型检查**、**反例搜索**与**变异自测**。全部检查只依赖 Python 3 标准库（可选 `z3` CLI 做无界整数证明），离线、确定性、默认全套约 6 秒。

```bash
bash verification/formal/run.sh          # 默认：约 6 秒
bash verification/formal/run.sh --full   # 额外穷举全部 3 字节块头输入：约 8 秒
```

单独运行：

```bash
python3 verification/formal/inflate_model.py            # DEFLATE inflate 状态机
python3 verification/formal/inflate_model.py --full     # 追加 3 字节块头全量差分
python3 verification/formal/inflate_model.py --search-hex 73044200
python3 verification/formal/zip_range_model.py          # ZIP Range planner
python3 verification/formal/cdxj_model.py               # CDXJ 时间戳与 lookup
python3 verification/formal/cdxj_model.py --search-timestamp 20240229120000
python3 verification/formal/wacz_model.py               # WACZ 1.1.1 校验流程
python3 verification/formal/mutation_check.py           # 10 个注入缺陷的反例自测
python3 verification/formal/zip_range_smt.py            # z3 无界 Int64 证明（无 z3 时 SKIP）
```

## 1. 工具与环境

- 本机可用：`python3` 3.12.3、`z3` CLI 4.8.12；无 `java`，因此未使用 TLA+/Alloy，也不需要联网下载工具。
- 主检查器全部为纯 Python 3 标准库实现，不依赖 z3；`zip_range_smt.py` 检测到 `z3` 时运行，否则打印 `SKIP` 并以 0 退出。
- 所有检查无随机数、无时间/环境依赖；同一输入输出稳定。

## 2. 模型与源码对应关系

| 模型文件 | 对应源码 | 建模内容 |
|---|---|---|
| `inflate_model.py` | `gzip/inflate.mbt` | `BitReader`（14-82）、`ByteSink`（85-176）、`HuffmanTable`/`build_huffman_into`/`decode_huffman`（225-392）、`read_dynamic_tables`（505-627）、`inflate_huffman_block`（630-699）、`inflate_raw_with_scratch`/`inflate_raw`（702-804） |
| `zip_range_model.py` | `zip/range_plan.mbt` | `checked_add_nonneg`（5-11）、`ByteRange`（16-47）、`plan_tail_probe`（65-86）、`parse_remote_eocd` 最终边界/范围算术（283-307）、`validate_data_offset_bounds`（595-629）、`plan_entry_fetch`（635-698）、`extract_from_lfh_window` 边界检查（923-966）、`plan_lfh_header_probe`（1017-1046）、`plan_store_member_range`（1069-1112） |
| `cdxj_model.py` | `cdxj/cdxj.mbt`、`header/date.mbt` | `parse_digits_slice`/`is_leap_year`/`days_in_month`/`timestamp_to_epoch_seconds`（97-176）、`is_valid_cdxj_timestamp`（367-378）与 `WarcDate::parse_cdxj_timestamp`（`header/date.mbt:171-205`）、`compare_entries`（454-481）、`lower_bound_surt`/`lookup_exact`/`lookup_prefix`/`lookup_closest`（522-605） |
| `wacz_model.py` | `pipeline/wacz.mbt` | `wacz_hash_matches`（201-213）、`parse_decimal_i64`（762-780）、`is_safe_wacz_resource_path`（783-808）、`is_safe_bare_filename`（811-822）、`starts_with_warc_magic`（825-832）、`cdxj_status_valid`（835-844）、`validate_wacz_warc_slice`（847-875，抽象为布尔结果）、`verify_wacz`（885-1459）的资源记账/CDXJ Range 状态机 |
| `zip_range_smt.py` | `zip/range_plan.mbt` | 对 `ByteRange::new`、`plan_tail_probe`、`plan_lfh_header_probe`、`plan_entry_fetch`、`plan_store_member_range`、`validate_data_offset_bounds` 的 Int64 算术做 z3 无界证明 |
| `mutation_check.py` | 上述四个模型 | 向每个模型注入 10 个真实风格的缺陷（off-by-one、漏检查、错误闰年规则等），断言检查器能给出具体反例 |

模型是**逐行移植的可执行 Python 模型**，不是从 MoonBit 机械提取的；对应关系由源码行号、差分测试（inflate vs zlib）、合成 ZIP/WACZ 字节级测试与变异测试共同约束。

## 3. 已检查/已证明的不变量

### 3.1 DEFLATE inflate（`inflate_model.py`）

不变量（模型每次执行时检查，违反即抛出 `InvariantViolation` 并给出输入）：

- **I1** `max_output_bytes >= 0` 时输出长度永不超过上限。
- **I2** 匹配距离始终满足 `1 <= dist <= 当前输出长度`（不会越界读历史）。
- **I3** 匹配长度始终满足 `3 <= match_len <= 258`。
- **I4** `BitReader` 不读过输入末尾；`bit_cnt` 始终在 `[0, 31]`，`bit_buf` 始终是 32 位值。
- **I5** stored block 必须满足 `LEN == NLEN ^ 0xffff`。
- **I6** 块类型 3 被拒绝；只有 `bfinal == 1` 才正常结束。
- **I7** `end_pos` 在 `[start, len(data)]` 内，且等于最终块按字节对齐后的偏移。

检查方式与结果：

- **全量差分**：对全部 0、1、2 字节输入（65,793 个）以及 `--full` 下全部首字节为块头（`bfinal∈{0,1}`、`btype∈{0,1,2,3}`）的 3 字节输入（524,288 个）与 Python `zlib` 原始 inflate 对比：接受/拒绝一致、输出字节一致、`end_pos` 一致。默认 73,248 例 / 74,016 断言；`--full` 597,536 例 / 631,104 断言。
- **结构化流**：stored/fixed/dynamic 块、zlib 生成的真实流（level 0/1/6/9）、非法距离、非法长度符号 286、保留块类型 3、坏 NLEN、截断前缀、尾随字节；对每个成功流检查 `max_output_bytes` 边界（`len-1` 必须 `LimitExceeded`，`len` 必须成功且输出不变）、所有真前缀必须被拒绝、尾随字节不改变输出与 `end_pos`。
- **反例搜索**：`--search-hex <hex>` 打印模型与 zlib 的结果并返回 `MATCH/MISMATCH`。

### 3.2 ZIP Range planner（`zip_range_model.py` + `zip_range_smt.py`）

不变量：

- **R1** 返回的 `ByteRange` 满足 `0 <= start <= end_inclusive < Int64::MAX`，长度 `end - start + 1 >= 1`。
- **R2** `plan_tail_probe` 返回 `[max(0, total_size - tail_bytes), total_size - 1]`，长度 `min(total_size, tail_bytes) >= 22`；`total_size < 22` 或 `tail_bytes < 22` 时拒绝。
- **R3** `plan_lfh_header_probe` 返回 `[lfh_offset, lfh_offset + 30 + name_len - 1]`，不越过 `total_size`。
- **R4** `plan_entry_fetch` 从 `lfh_offset` 开始，终点不超过 `max_end`（`cd_offset >= 0` 时为 `cd_offset - 1`，否则 `total_size - 1`）；当 LFH+name+extra+compressed payload 能放下时覆盖完整 span，否则钳制到 `max_end`；`cd_offset >= 0` 时压缩载荷结束不超过 `cd_offset`。
- **R5** `plan_store_member_range` 返回 `[verified_data_offset + member_offset, + member_length - 1]`，长度等于 `member_length`，不越过 `compressed_size`，`cd_offset >= 0` 时不越过 `cd_offset - 1`。
- **R6** `validate_data_offset_bounds` 只接受 `verified_data_offset >= lfh_offset + 30 + name_len`、与 `entry.data_offset` 一致（若已解析）、且压缩载荷在 `cd_offset` 之前结束的输入。
- **R7** `parse_remote_eocd` 最终计划满足 `cd_range == [cd_offset, cd_offset + cd_size - 1]`、`cd_offset + cd_size <= cd_upper_bound <= total_size`，且 `cd_in_tail` 当且仅当整个 CD 位于 `[tail_start, total_size]`。
- **R8** `extract_from_lfh_window` 的边界检查只在窗口覆盖 LFH 与完整压缩载荷、STORE 大小一致、数据偏移合法时成功。

检查方式与结果：

- **有界穷举**：对 `ByteRange::new`、`plan_tail_probe`、`parse_remote_eocd` 算术、`validate_data_offset_bounds`、`plan_entry_fetch`、`plan_lfh_header_probe`、`plan_store_member_range`、`extract_from_lfh_window` 的小整数域做穷举（含 Int64 溢出边界用例），共 1,674,289 例 / 4,584,308 断言；每个检查都断言至少接受过 1 个合法用例，避免“空检查”。
- **合成 ZIP 字节级往返**：用 Python 构造含 STORE/DEFLATE/空文件/4 KiB 随机载荷的最小 ZIP，按 `plan_tail_probe` → EOCD 计划 → CD 遍历 → `plan_entry_fetch`/`plan_lfh_header_probe` → `validate_data_offset_bounds` → inflate/CRC 的路径验证每个 Range 覆盖真实字节并还原载荷。
- **z3 无界证明**（`zip_range_smt.py`，15 条全部 `unsat`）：对任意 Int64 输入证明 R1–R6 的算术部分，包括 `plan_entry_fetch` 的 `end <= max_end`、`cd_offset >= 0 ⇒ end <= cd_offset - 1`、载荷结束 `<= cd_offset`、覆盖/钳制公式，以及 `plan_store_member_range` 的精确端点与边界。

### 3.3 CDXJ 时间戳与 lookup（`cdxj_model.py`）

不变量：

- **C1** `timestamp_to_epoch_seconds` 与 Python 前推格里高利历一致：穷举完整 400 年格里高利周期（公元 1–400 年，146,097 天）+ 1900–2100 + 9998–9999（算法按 400 年 era 周期，覆盖所有闰年/世纪模式），并拒绝所有非法月/日/时/分/秒、非数字、错误长度。
- **C2** 日步长严格单调（相邻日 +86400 秒）；对 1970-01-01 与 2000-02-29 穷举一天内全部 86,400 秒，验证时/分/秒线性叠加。
- **C3** `is_valid_cdxj_timestamp` 当且仅当长度为 14–17 的 ASCII 数字串且前 14 位是合法日历时间戳；对上述日期域全量验证，并穷举 15–17 位后缀（1970–2100 全日期 + 1000 个后缀）、每个位置的非数字字符、非法日期。
- **C4** `compare_entries` 是全序（自反、反对称、传递、不同条目非零），且与 `(surt, timestamp, offset, warc_type, url, digest)`（`None < Some`）字典序一致。
- **C5** `lower_bound_surt` 返回第一个 `surt >= target` 的下标。
- **C6** `lookup_exact`/`lookup_prefix` 返回与线性过滤完全相同的条目，且连续、按索引顺序、从 `lower_bound` 开始。
- **C7** `lookup_closest` 返回与目标时间差最小的匹配条目；差值相等时保留排序靠前者；目标时间非法时返回第一个匹配；无匹配返回 `None`。

检查方式与结果：共 1,048,057 例 / 557,707 断言。C5/C6 对长度 0–4、字母表 `{a,b,c}` 的全部有序数组与 9 个查询穷举；C7 对长度 1–4、6 个时间戳的全部序列（1,554 条）× 9 个目标（含平局、非法目标）穷举。`--search-timestamp <ts>` 可单独对比模型与 `datetime` 参考值。

### 3.4 WACZ 1.1.1 校验流程（`wacz_model.py`）

不变量（每个被接受的模型状态都检查）：

- **W1/W9** 每个非目录 ZIP 条目都在 `datapackage.json` 资源中记账（或为合法空目录），不存在未记账文件走私。
- **W2** 记账集合 == `{datapackage.json, datapackage-digest.json} ∪ 资源路径`；资源路径唯一、安全（无绝对路径/`..`/空段/反斜杠/控制字符/盘符前缀），且不把两个清单文件列为资源。
- **W3** 至少有一个 `archive/` 资源、至少一个带可解码文本的 `indexes/` 资源、且存在 `pages/pages.jsonl`。
- **W4** 累计未压缩索引字节数 `<= 134217728`。
- **W5** 每个 archive/index/pages 资源都成功提取且字节长度与哈希匹配；每个 archive 路径都在 `verified_archive_paths` 中。
- **W6** 每条 CDXJ 行引用已验证 archive、安全裸文件名、`offset >= 0`、`length > 0`、范围在 archive 内，且切片通过 gzip magic/单成员解压/WARC magic/WARC 解析校验（或为已校验切片的缓存重复）。
- **W7** `range_verified_records <= cdxj_entry_count`；每个缓存切片键至少被校验过一次。
- **W8** `pages/pages.jsonl` 首条非空行 `format == "json-pages-1.0"`，后续非空行有非空 `url`/`ts`，`page_count == 非空行数 - 1`。
- **W10** 对 deflated archive 的 CDXJ 范围满足 `off + len <= full_len`（无溢出）。

检查方式与结果：共 125,043 例 / 108,005 断言。

- **路径谓词穷举**：字母表 13 个字符（含 `.`、`/`、`\`、`:`、控制字符、`\x80`、`\x9f`、空格）上长度 0–4 的全部 30,941 个字符串 × 2 个谓词，与声明式参考规范对比；另加典型路径用例。
- **标量辅助**：`cdxj_status_valid` 边界值（`None`、0、`2^31-1`、`2^31`、负数、浮点、NaN/Inf、字符串、布尔）、`parse_decimal_i64` 短数字串全量 + Int64 边界、`wacz_hash_matches` 的 sha256/md5/大小写/空白/不支持算法。
- **状态机穷举**：资源事件序列长度 0–3（8 个事件，含重复路径、不安全路径、坏哈希、坏字节、坏 pages/index 等）、ZIP 条目序列长度 0–3（8 个事件，含未记账文件、空目录/非空目录/非 STORE 目录）、CDXJ 行序列长度 0–3（21 个事件，含越界、缺 gzip magic、解压失败、尾随字节、无 WARC magic、解析失败、重复切片缓存等），以及 3 资源 × 2 ZIP × 2 CDXJ 的组合搜索；所有被接受状态检查 W1–W10。
- **合成 WACZ 字节级测试**：构造真实最小 WACZ（`datapackage.json`、`datapackage-digest.json`、`archive/a.warc.gz`、`indexes/a.cdxj`、`pages/pages.jsonl`），模型接受；对 10 种变异（坏资源哈希/字节数、重复资源、`../` 路径、清单列为资源、缺 pages/archive/index、坏 datapackage 摘要、未记账 ZIP 文件）全部拒绝。

### 3.5 变异自测（`mutation_check.py`）

向模型注入 10 个缺陷并断言检查器失败并打印具体反例（10/10 捕获）：

| 注入缺陷 | 捕获信息（摘要） |
|---|---|
| inflate 距离检查 off-by-one（允许 `dist == out.len + 1`） | `model accepted 73044200 but zlib rejected it` |
| inflate `max_output` 检查 off-by-one | `expected LimitExceeded at limit 0 for 730400` |
| `plan_tail_probe` 去掉 `max(0, ...)` 钳制 | `R2 unexpected Err for (22,23)` |
| `plan_entry_fetch` 忽略 `cd_offset` | `R4 end <= max_end` |
| `plan_store_member_range` 长度检查 off-by-one | `R5 range exceeds compressed_size` |
| `is_leap_year` 忘记世纪规则 | `C1 model accepted invalid calendar date 01000229000000` |
| `lookup_closest` 平局取后者（`<=`） | `C7 lookup_closest(...)` 返回错误条目 |
| WACZ 跳过未记账 ZIP 条目检查 | `W1 unlisted ZIP entry accepted: unlisted.txt` |
| WACZ 路径检查允许 `.`/`..` 段 | `resource path predicate '.': got True, want False` |
| `cdxj_status_valid` 恒真 | `cdxj_status_valid(2147483648): got True, want False` |

## 4. 复现输出

本机（Python 3.12.3、z3 4.8.12）默认运行：

```text
== moon-warc formal verification (python: Python 3.12.3) ==
PASS inflate: 74016 assertions, 73248 cases, 0.66s
PASS zip-range: 4584308 assertions, 1674289 cases, 0.74s
PASS cdxj: 557707 assertions, 1048057 cases, 2.35s
PASS wacz: 108005 assertions, 125043 cases, 1.09s
PASS mutations: 10/10 injected bugs caught with counterexamples
PASS zip-range-smt: all unbounded Int64 proofs discharged by z3
== all checks passed ==
```

`--full` 时 inflate 为 `631104 assertions, 597536 cases, 4.11s`，全套约 8 秒。

## 5. 局限与未覆盖范围

这些模型是**可执行模型检查**，不是对 MoonBit 源码本身的机器证明（没有做代码提取/精化证明）；模型与源码的一致性由逐行移植、源码行号映射、差分/合成测试和变异测试保证，仍存在移植偏差风险。具体未覆盖：

- **inflate**：未建模 gzip 头/尾（CRC32、ISIZE）、多成员 gzip 流、`gzip_stream.mbt`/`inflate_stream.mbt` 的流式状态机、scratch 复用并发语义、2 GiB 缓冲区真实分配行为（仅按逻辑容量建模）。默认只穷举到 2 字节输入；`--full` 覆盖 3 字节块头输入；更长的流用结构化/真实 zlib 流与不变量检查，不是无界证明。
- **ZIP Range planner**：`parse_remote_eocd` 只建模最终边界/范围算术，未建模 `find_eocd` 字节扫描、ZIP64 Locator/Record 字段解析、CDFH/LFH 字段解析与 ZIP64 extra field；未建模 `validate_entry_path`、CRC 校验、真实 HTTP 206 传输与 `wacz_remote.mbt` 的远程编排。合成 ZIP 只覆盖标准单盘 EOCD（无 ZIP64）。
- **CDXJ**：未建模 URL→SURT 归一化（`surt/surt.mbt`）、`parse_line`/`format_line` 的 JSON 解析与转义、重复 JSON 键、非 ASCII 字符串的 `lexical_compare` 细节、`from_record` 的 WARC 头提取、`CdxjIndex::build` 的排序实现（测试数组由 Python 排序构造，只验证有序数组上的查询不变量）。时间戳穷举覆盖 400 年周期 + 1900–2100 + 9998–9999，而非 1–9999 全部 365 万天（算法按 400 年 era 周期，模式等价）。
- **WACZ**：未建模完整 JSON 解析器语义（重复键拒绝、数字 repr）、完整 ZIP 解析（ZIP64、CRC、deflate）、完整 gzip 解压（单成员/尾随字节抽象为布尔标志）、完整 WARC 解析（`validate_wacz_warc_slice` 抽象为布尔结果，合成测试用近似检查）、`datapackage.json` 的 `title`/`mainPageUrl`/`mainPageDate` 类型细节、`wacz_remote.mbt` 的远程 Range 校验与精确错误消息。状态机穷举限制在长度 0–3 的事件序列与缩减事件集。
- **validate 规则状态机**：本轮未单独建模（`validate/validate.mbt` 的 §9 分段链、revisit 摘要链等留作后续工作）；WACZ 模型覆盖了 WACZ 校验流程。
- **CI**：按任务约束只新增 `verification/` 文件，未修改 `.github/workflows/ci.yml` 或 `.moonignore`；CI 的 4 个 job 不运行本目录检查，本地运行命令即上述 `bash verification/formal/run.sh`。`moon check`/`moon fmt --check`/`moon test` 不受非 `.mbt` 文件影响（已本地验证 `moon check --warn-list '@a' --target all` 与 `moon fmt --check` 通过）。
