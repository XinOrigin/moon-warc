# 并发 / 异步协议模型检查（`verification/concurrency/`）

本目录只新增验证文件，不修改任何现有包。目标是对 `moon-warc` 中与并发、异步、流式状态机相关的协议做可执行的模型检查：用 Python 穷举交错/分块/变异，检查关键不变量，并给出模型与 MoonBit 代码的对应关系。

基线：`main` head `987ffbd`（2026-12-24）。所有检查确定性、仅用 Python 标准库、总耗时约 0.1 秒。

## 运行

```bash
python3 verification/concurrency/check_all.py
```

单独运行：

```bash
python3 verification/concurrency/check_wacz_remote.py
python3 verification/concurrency/check_segment_reassembly.py
python3 verification/concurrency/check_gzip_stream.py
python3 verification/concurrency/check_code_anchors.py
```

`check_all.py` 退出码 0 表示全部通过；任一检查失败返回 1。脚本不依赖网络、不写文件、不依赖随机种子（分块采样使用固定 LCG 种子）。

## 1. 并发面审计与真实并发语义

### 1.1 MoonBit `core/async` 运行时语义

结论：**单线程协作式多任务（single-threaded cooperative multitasking），不是可并行执行用户代码的多线程模型**。

依据（本机 MoonBit 0.1.20261218 / moonc rc3 自带 `moonbitlang/core/async`）：

- `~/.moon/lib/core/async/README.md`：`Currently, moonbitlang/core/async features a single-threaded, cooperative multitasking model.` 没有挂起点的代码可视为原子；只有异步 I/O 或 `@async.pause` 才会让出调度；`although internally moonbitlang/core/async may use OS threads to perform some IO job, user code can only utilize one hardware processor`。
- `~/.moon/lib/core/async/AGENTS.md`：`This library implements a single threaded asynchronous model, with structured concurrency API for managing asynchronous tasks.` 事件循环用 `epoll`/`kqueue`/`IOCP`；阻塞文件 I/O 派发到线程池，但 MoonBit 用户代码仍在主线程执行。
- 取消是协作式的：只在挂起点（异步 I/O、`@async.pause`）收到取消信号；`with_task_group` 负责结构化并发，退出时取消并等待所有子任务。

因此，`moon-warc` 中不存在数据竞争意义上的并行共享内存；需要建模的是**单线程下多个异步任务/调用方交错调用同一状态机**，以及**调用方并发发出多个 range 请求后乱序/重复/失败返回**的协议安全性。

### 1.2 各模块审计

| 位置 | 并发/异步角色 | 实际语义 | 对应模型 |
| --- | --- | --- | --- |
| `cmd/moon-warc/main.mbt` | `async fn main` → `run_cli` → dispatch → command | 单一顶层任务，顺序 `await`；无 `with_task_group`、无 `spawn`、无 `TaskGroup` | 审计 + `check_code_anchors.py` 负向锚点 |
| `cmd/moon-warc/io_fs.mbt` | `async fn stream_file` / `read_file_bytes` / `write_file_bytes` / `path_kind` / `list_dir` | native/wasm 用 `core/async/fs`；`stream_file` 以 64 KiB 块顺序读，回调返回 `false` 提前停止；无共享可变状态 | 审计 |
| `cmd/moon-warc/io_js.mbt` | 同名 async I/O 的 JS 实现 | 同步 Node `fs` 调用前执行 `@async.pause()` 让出事件循环；无共享状态 | 审计 |
| `cmd/moon-warc/batch.mbt` | `collect_archives_in_dir` / `expand_inputs` / `is_batch_inputs` | 递归目录扫描、顺序循环；无并行 | 审计 |
| `cmd/moon-warc/replay.mbt` | `http_range_get` / `fetch_range_slice` / `fetch_remote_wacz_replay` / `cmd_replay` | 顺序驱动 `WaczRemoteSession`：每轮 `next_step()` 取一批 range，逐个 `fetch_range_slice` 后 `supply_range`；重定向最多 6 跳；会话驱动最多 64 步；任一 HTTP/长度/编码错误立即抛错中止；无并发 fetch、无超时/重试调度 | 模型 1（会话协议）+ 审计 |
| `pipeline/wacz_remote.mbt` | Sans-IO HTTP 206 range 会话状态机 | `next_step()` 返回 `NeedRanges(Array[RemoteRangeRequest])`；调用方可以并发/乱序获取并 `supply_range`；`supply_range` 本身无 `await`，单线程下每次调用原子；replay 单飞（`pending_replay`），支持 `cancel_pending_replay`；LFH 截断可重试一次 | **模型 1** |
| `pipeline/segment.mbt` | ISO 28500 §9 分段重组 + `WARC-Concurrent-To` 并发请求分类 | 不是运行时并发；是 WARC 协议层的“并发请求”关系：根据 request 的 `WARC-Concurrent-To` 与 response 的 `WARC-Concurrent-To` 判断 HEAD/CONNECT/带体请求，用于空 chunked 响应是否可视为显式无体；分段重组要求 origin 先于 continuation、continuation 按 2..N 顺序出现 | **模型 2** |
| `gzip/gzip_stream.mbt` | 增量 RFC 1952 多成员 gzip 流式状态机 | 单线程可恢复状态机；任意输入分块、任意输出缓冲容量；每成员校验 FHCRC16/CRC-32/ISIZE，限制 `max_member_output_bytes` 与 `max_compressed_bytes`；错误后 `Errored` 粘滞 | **模型 3** |
| `zip/range_plan.mbt` | range 规划（`plan_tail_probe` / `plan_entry_fetch` / `plan_lfh_header_probe` / `plan_store_member_range` 等） | 纯函数；模型 1 的 range 边界不变量对应这些函数的 `0 <= start <= end < total_size` 约束 | 模型 1 边界不变量 + 锚点 |

**关键结论**：`cmd/moon-warc` 没有启动任何子任务，所有 async 调用都是顺序 `await`；因此 CLI 内部不存在任务交错。真正需要并发模型检查的是 `WaczRemoteSession` 的 Sans-IO 调用契约（调用方可以并发获取一批 range 并以任意顺序回填），以及分段重组和 gzip 流式状态机在乱序/分块输入下的安全性。

## 2. 模型 1：`WaczRemoteSession` range 会话状态机

文件：`check_wacz_remote.py`

### 2.1 模型

抽象状态：

- `phase ∈ {AwaitTail, AwaitCd, AwaitManifests, Ready, Failed}`；`Failed` 粘滞。
- 3 个 manifest 标签：`file:datapackage.json`（可重试，初始 range `0..1`，重试 range `0..2`）、`file:pages/pages.jsonl`（`2..3`）、`file:indexes/index.cdxj`（`4..5`）。
- 归档总长 16；tail `12..15`（4 B）；CD `8..11`（4 B）；replay `6..7`（2 B）。
- 限制：`max_cd_bytes=4`、`max_manifest_bytes=4`、`max_manifest_requests=4`、`max_total_index_bytes=8`、`max_replay_compressed_bytes=4`、`max_replay_uncompressed_bytes=8`、`max_http_gzip_bytes=8`；`max_total_manifest_bytes = 4 * max_manifest_bytes = 16`。
- 计数器：`planned_request_count`、`planned_wire_bytes`、`fetched_wire_bytes`、`fetched_manifest_bytes`、`fetched_bytes`、`request_count`、`round_trips`、`manifest_retry_round_counted`、`pending_replay`、`replay_attempts/done/cancelled/errors`。

环境动作（穷举 BFS，状态去重）：

- 对当前 pending 的 tail/cd/manifest range 回填：正确、截断（仅可重试标签首次触发 LFH retry）、提取失败、错误 start、错误长度、retry 后旧 range 的迟到响应。
- 在 `Ready` 后：`request_replay`、`cancel_pending_replay`、`supply_replay_range`（正确长度、错误长度、超限长度）。
- 每个状态额外探测拒绝路径：未知 tag、重复回填、错误阶段回填、无 pending 时 supply replay、非 Ready 时 request replay、pending 时再次 request replay、取消后 supply、达到模型尝试上限后 request replay；断言这些调用返回错误且**不改变状态**。

### 2.2 检查的不变量

1. **状态合法**：`phase` 只在 5 个合法值；`Failed` 有原因且不再迁移；`Ready` 时 `remaining == 0`、`received == 全部标签`、无未完成 manifest。
2. **无重复/丢失 range**：`next_step()` 的 `NeedRanges` 批次非空、tag 唯一、恰好等于“未收到”的 pending 标签；已收到标签不再发出；`pending_reqs` 标签唯一；`remaining == 未收到标签数`。
3. **无越界 range**：所有 pending/重试/replay range 满足 `0 <= start <= end < total_size`；manifest 单请求长度 `<= max_manifest_bytes`；replay 长度 `<= max_replay_compressed_bytes`。
4. **重试安全**：每个标签最多重试一次；重试只发生在截断响应之后；重试 range 严格扩展且仍在边界内；重试后旧 range 的迟到响应导致 fail-closed（`Failed`），不会被误接收；重试也受请求数/单请求字节/累计字节限制。
5. **取消/单飞安全**：`pending_replay` 最多一个且只在 `Ready`；`request_replay` 在非 Ready 或已有 pending 时拒绝且不改状态；`cancel_pending_replay` 清空 pending 且幂等；取消后 `supply_replay_range` 被拒绝；`supply_replay_range` 恰好消费一次 pending（无论成功或长度错误），重复 supply 被拒绝。
6. **资源上限不被绕过**：`planned_request_count <= max_manifest_requests`；`planned_wire_bytes <= 4*max_manifest_bytes`；`fetched_wire_bytes <= 4*max_manifest_bytes`；`fetched_manifest_bytes <= min(max_total_index_bytes, 4*max_manifest_bytes)`；所有计数器非负且 `fetched_bytes == accepted_bytes`、`request_count == accepted_supplies`；`replay_done + replay_cancelled + replay_errors <= replay_attempts`。
7. **统计一致**：`fetched_bytes`/`request_count`/`round_trips` 只增不减；成功回填才计入 `accepted_*`；被拒绝的重复/未知/错误阶段调用不改变统计。
8. **公平交付活性**：对 3 个 manifest 标签的 3 种交付顺序 × 2 种 `cd_in_tail` 配置 × 2 种重试时机（先截断/后截断），共 12 条公平路径，全部在 64 步内到达 `Ready`，且 `received` 完整、`retried` 恰好包含可重试标签；随后 replay 成功、重复 supply 被拒绝、cancel 后 supply 被拒绝、重新 request 后再次成功。
9. **超时/放弃语义**：代码没有内置超时器或 manifest 取消接口；模型确认不存在隐藏的超时迁移——未回填的 pending 批次在重复 `next_step()` 下保持不变（幂等），`cancel_pending_replay` 不影响 manifest 阶段，放弃一个 pending 标签后它仍留在后续批次中，不会静默丢失或进入 `Ready`。13 项放弃/幂等检查通过。

### 2.3 配置与结果

| 配置 | 目的 | 状态数 | 迁移数 | 结果 |
| --- | --- | ---: | ---: | --- |
| `default-cd-after-tail` | tail → CD → manifests | 150 | 258 | Ready/Failed/retry/replay/cancel 均可达 |
| `cd-in-tail` | tail 内直接解析 CD | 146 | 253 | 同上 |
| `verify-fails` | manifest 收齐但索引校验失败 | 92 | 158 | Ready 不可达，Failed 可达 |
| `retry-request-limit` | `max_manifest_requests=3` 阻止重试 | 81 | 132 | 不重试可达 Ready；重试路径 fail-closed |
| `retry-range-limit` | `max_manifest_bytes=2` 阻止重试 range | 81 | 132 | 同上 |
| `index-bytes-limit` | `max_total_index_bytes=5` 阻止规划 | 96 | 158 | Ready 不可达，Failed 可达 |
| `cd-bytes-limit` | `max_cd_bytes=3` 阻止 CD | 5 | 5 | 仅 tail 后 Failed |
| `replay-compressed-limit` | `max_replay_compressed_bytes=1` 阻止 replay | 92 | 158 | Ready 可达但 replay 请求被拒绝 |

合计 743 个状态、1254 条迁移、12 条公平交付路径；未发现不变量违反。

### 2.4 模型与代码对应

| 模型 | MoonBit 代码（`pipeline/wacz_remote.mbt`） |
| --- | --- |
| `next_step` / `NeedRanges` / `IndexReady` / `Failed` | `WaczRemoteSession::next_step`（`RemoteStep`） |
| `supply_range` 各阶段分支 | `WaczRemoteSession::supply_range`（`AwaitTail`/`AwaitCd`/`AwaitManifests`/`Ready`/`FailedState`） |
| `enter_manifests` 规划与限制 | `on_central_directory_ready` → `queue_manifest_file_fetch` → `add_manifest_request` |
| 截断重试与 `retried`/`pending_reqs` 更新 | `supply_range` 中 `Err(@zip.TruncatedEntry(_)) if !self.retried_manifest_tags.contains(tag)` 分支 |
| `remaining`/`received`/`verify_ok` | `received_manifest_tags`、`remaining_manifests`、`verify_and_build_index` |
| `request_replay` / `request_replay_entry` | `WaczRemoteSession::request_replay` / `request_replay_entry`（`pending_replay` 单飞、`max_replay_compressed_bytes`） |
| `cancel_replay` / `supply_replay` | `cancel_pending_replay` / `supply_replay_range`（先取走 pending 再校验长度/限制） |
| range 边界 | `zip/range_plan.mbt` 的 `ByteRange::new`、`plan_tail_probe`、`plan_entry_fetch`、`plan_lfh_header_probe`、`plan_store_member_range` |

`check_code_anchors.py` 对这些公开 API、限制字段、阶段名和测试断言的错误子串做锚点检查。

## 3. 模型 2：分段重组与并发请求分类

文件：`check_segment_reassembly.py`

### 3.1 模型

- 记录模型 `Rec`：`record_id`、`warc_type`、`payload`、`origin_id`、`seg_num`、`total_length`、`truncated`、`concurrent_to`、`target_uri`、`payload_digest`、`block_digest`、`content_length`、`content_type`、`dup_header`。
- `reassemble(records)` 逐段对应 `pipeline/segment.mbt` 的 `reassemble_segments`：
  1. 第一遍：重复 singleton 头检查、`record_by_id`、continuation 的 origin/seg_num/record_id 校验、`seen_record_ids`、`before_origin`、`cont_by_origin`。
  2. 第二遍：对 segmented Request 按 seg_num 排序拼接，更新 `record_by_id`（供并发请求分类使用）。
  3. 第三遍：解析 Request（segmented 用重组后的 payload），按 `WARC-Concurrent-To` 建立 `head_response_ids`/`connect_response_ids`/`body_req_response_ids`。
  4. 第四遍：按输入顺序输出；对 segmented origin 校验截断、Content-Length、continuation 存在、block digest、seg_num 连续 2..N、Target-URI 一致、非末段不得带 `WARC-Segment-Total-Length`/`WARC-Truncated`、末段必须有 total length 且等于实际总长、2 GiB 上限、重建头、校验 payload digest（HTTP response/request 走实体体与并发请求分类；truncated/revisit 只校验摘要格式；continuation 自带 payload digest 也校验）。
- `segment_record(record, max_segment_bytes)` 对应分段函数，用于往返测试。
- HTTP 解析模型支持 `Content-Length`/空 chunked 响应、HEAD/CONNECT/GET/POST 请求；`is_explicit_bodiless = !has_body_req && (is_head || (is_connect && 2xx))`。

### 3.2 检查的不变量与用例

- **有效排列**：对 2/3/6 段记录枚举全部排列（共 728 个）。只有“origin 在前且 continuation 按 2..N 顺序”的规范排列被接受，输出 payload 等于按段号顺序拼接、`Content-Length`/`WARC-Block-Digest` 重建正确、无残留 segment 头；其余排列全部以 `OutOfOrderSegment` 拒绝。**不存在错序重组**。
- **变异拒绝**（27 个）：丢 origin/中间段/末段、重复 continuation、重复段号、重复 origin、孤儿 continuation、total length 错误/缺失/出现在非末段、origin 或非末段带 `WARC-Truncated`、continuation 在 origin 前、与非分段记录重复 record ID、非 continuation 带 seg_num 2、continuation 带 seg_num 1、缺 origin id/seg_num、block/payload digest 错误、Content-Length 错误、Target-URI 不一致、origin 带 origin-id/total-length、重复 singleton 头、continuation payload digest 错误；全部 fail-closed，且不返回部分输出。
- **段号语义**：段号决定拼接顺序；交换段号但保持合法连续编号与 total length 的记录会被接受，输出按新段号顺序拼接（文档明确：重组信任 `WARC-Segment-Number`，摘要用于发现篡改）。
- **分段往返**（42 个）：payload 长度 0..8 × `max_segment_bytes` 1..4；段数、每段长度上限、拼接还原、段号 1..N、origin/continuation 关系、末段 total length、record ID 唯一性、重组后 payload/Content-Length/Block-Digest/Payload-Digest 全部一致；truncated 记录只在末段保留 `WARC-Truncated` 且跳过摘要；`max_segment_bytes <= 0`、continuation 输入、已分段输入、缺少 `<...>` record ID 均拒绝。
- **并发请求分类**（62 个）：空 chunked 响应 + HEAD 链接（显式无体，空体摘要通过）；错误摘要仍 fail-closed；CONNECT 200 通过、CONNECT 403 失败；GET/POST 链接失败；HEAD+GET 同时链接失败；segmented HEAD 请求重组后仍分类为 HEAD（响应在前/请求在前均通过）；segmented GET 请求分类为带体请求；3 种方法全部 8 个子集与集合语义参考实现一致；`is_explicit_bodiless` 真值表 40 组一致。
- **顺序无关性**：并发请求分类只依赖请求集合与链接关系，不依赖记录到达顺序（在满足 origin 先于 continuation 的前提下）。
- **2 GiB 上限算术**（6 个）：用抽象长度镜像 `total_i64 > 2147483647L` 的累加检查，覆盖恰好等于上限、超 1 字节、多段累加越界等边界（不实际分配 2 GiB）。

合计 865 个用例；未发现不变量违反。

### 3.3 模型与代码对应

| 模型 | MoonBit 代码（`pipeline/segment.mbt`） |
| --- | --- |
| `reassemble` 第一遍 | `reassemble_segments` 的 `record_by_id`/`seen_record_ids`/`origin_ids`/`cont_by_origin`/`before_origin` 循环 |
| 第二遍 Request 拼接 | `request_full_payloads` 循环（按 seg_num 排序） |
| 第三遍并发分类 | `head_response_ids`/`connect_response_ids`/`body_req_response_ids` 构建 |
| 第四遍校验与重建 | `verify_segment_content_length`、`verify_segment_block_digest`、`verify_reassembled_payload_digest`、`verify_single_logical_payload_digest`、`classify_seg_concurrent_requests` |
| `segment_record` | `segment_record`、`derive_continuation_id`、`next_segment_end`、`compute_logical_payload_digest` |
| 错误类别 | `PipelineError` 的 `InvalidSegmentSize`/`MissingOriginRecord`/`MissingSegmentNumber`/`OutOfOrderSegment`/`TotalLengthMismatch`/`PayloadDigestMismatch` |

## 4. 模型 3：gzip 流式状态机

文件：`check_gzip_stream.py`

### 4.1 模型

- 忠实移植 `GzipMemberStream` 的 RFC 1952 帧状态机：`Idle → HeaderFixed → HeaderXlen → HeaderExtra → HeaderName → HeaderComment → HeaderCrc16 → Deflate → Trailer → Idle / Errored`；包含 `flg` 位、FHCRC16、CRC-32、ISIZE、`max_member_output_bytes`、`max_compressed_bytes`、`check_comp_limit`、`check_comp_limit_with_trailer`、`take_trailing_byte` 预取字节记账。
- DEFLATE 内部用抽象引擎代替：按 `deflate_len` 消耗压缩字节、按 `out_bytes` 产生解压字节，支持 `prefetch`（0/1/2/4/8）模拟 `InflateStream` 在 `StreamEnd` 前预读 trailer 字节到 bit buffer 的行为；支持 `produce_per_step` 模拟输出分块。
- 输入分块：长度 ≤10 的流枚举全部 2^(n-1) 种切分；更长的流使用固定采样（1..8 常量块、所有两段切分、单块、固定 LCG 24 组随机切分）。输出缓冲容量取 1/2/3/7/64。

### 4.2 检查的不变量与用例

- **分块等价性**（800 次运行）：单成员、带 FEXTRA/FNAME/FCOMMENT/FHCRC 成员、3 成员流、`base_offset=100` 流；所有分块 × 输出容量下，`MemberEnd(offset, length, crc)` 序列与期望完全一致，输出字节拼接一致，`bytes_consumed() == len(stream)`，`current_member_offset() == base_offset + len(stream)`，成员偏移连续。
- **预取记账**（90 次运行）：`prefetch ∈ {0,1,2,4,8}` × 6 种分块 × 3 种输出容量；成员边界/长度/CRC 与输出完全一致，验证 trailer 预读字节不会导致 `member_compressed_bytes` 少计或重复计。
- **资源上限**（45 次运行）：`max_compressed_bytes` 等于成员长度通过、减 1 或 0 失败（`LimitExceeded`，不产生 `MemberEnd`）；`max_member_output_bytes` 等于解压长度通过、减 1 或 0 失败；多成员流中上限等于较大成员通过、低于较小成员失败且不产生失败成员的 `MemberEnd`；`-1` 表示禁用压缩上限。
- **错误 fail-closed**（39 次运行）：magic/CM/保留 flag 错误 → `InvalidHeader`；FHCRC/CRC 错误 → `ChecksumMismatch`；ISIZE 错误 → `SizeMismatch`；错误后 `Errored` 粘滞（后续 `step` 返回 `Failed` 且 consumed/produced 为 0）；`reset()` 回到 `Idle`；空输入是合法空流；非空截断在每个切点都不会产生 `MemberEnd` 或成功；第二成员损坏时第一成员正常完成、第二成员失败。
- **reset 与零输出容量**（3 次运行）：`reset(base_offset=50, ...)` 后偏移从 50 开始、限制更新；成员中途 reset 丢弃部分状态并可重新解码；`dst_len=0` 时不产生输出、不产生 `MemberEnd`（调用方必须提供非零输出容量，见局限）。

合计 977 次运行；未发现不变量违反。

### 4.3 模型与代码对应

| 模型 | MoonBit 代码（`gzip/gzip_stream.mbt`） |
| --- | --- |
| 阶段与转移 | `GzipPhase`、`GzipMemberStream::step` 的 `match self.phase` |
| 头解析与 FHCRC | `HeaderFixed`/`HeaderXlen`/`HeaderExtra`/`HeaderName`/`HeaderComment`/`HeaderCrc16` 分支、`advance_after_*` |
| 压缩上限 | `check_comp_limit`、`check_comp_limit_with_trailer`、`Deflate` 的 `step_end` 截断 |
| 输出上限 | `InflateStream::new/reset(max_output_bytes=...)`（模型抽象为 `max_member_output_bytes`） |
| trailer 预取 | `InflateStream::trailing_bytes_count`、`take_trailing_byte`、`Trailer` 分支 |
| 成员结束/重置 | `MemberEnd` 返回、`member_start_offset`/`member_compressed_bytes`/`member_out_bytes` 重置、`reset` |
| 错误粘滞 | `fail`、`Errored` 分支、`failed_err` |

## 5. 模型与代码的漂移防护

`check_code_anchors.py` 检查 9 个源文件中的 91 个硬锚点：

- 公开 API 名称（`.mbti` 不变，瘦身线程不能改）：`WaczRemoteSession::*`、`simulate_remote_wacz_replay`、`segment_record`、`reassemble_segments`、`GzipMemberStream::*`、`ByteRange::new`、`plan_*` 等。
- 公开枚举/结构字段：`RemoteSessionLimits` 的 7 个限制字段、`PipelineError` 变体、`RemoteStep` 变体、`GzipStreamStatus` 变体。
- 测试断言的错误子串：`already in flight`、`max_replay_compressed_bytes`、`max_manifest_requests`、`compressed member limit`。
- WARC 头字面量：`WARC-Segment-Number`、`WARC-Segment-Origin-ID`、`WARC-Segment-Total-Length`、`WARC-Truncated`、`WARC-Payload-Digest`、`WARC-Block-Digest`。
- CLI 异步面：`async fn` 名称、`while hops < 6`、`while steps < 64`、`@async.pause`；并负向检查 `cmd/moon-warc` 非测试代码中不存在 `with_task_group`/`TaskGroup`/`.spawn(`。

另有 50 个软锚点（私有阶段名、私有辅助函数、内部字段），缺失只告警不失败，以容忍瘦身线程对私有实现的重命名/内联。

## 6. 局限

1. **抽象层次**：模型 1 抽象了 ZIP EOCD/CD 解析、LFH 提取、datapackage/CDXJ 校验和 replay 解码，只保留协议状态、range 边界、重试、取消、限制与统计；模型 2 用简化 HTTP 解析器（支持本检查用到的响应/请求形态），不覆盖 chunked 编码的所有畸形边界；模型 3 用抽象 DEFLATE 引擎，不验证 Huffman/窗口/距离解码本身（那部分由现有 `gzip` fuzz/property 测试覆盖）。
2. **有界参数**：模型 1 使用 3 个 manifest 标签、16 字节归档、replay 尝试上限 3（模型为有限状态搜索引入的界，代码本身没有 replay 次数上限）；模型 2 枚举小段数（最多 6 段）与小 payload，2 GiB 上限只做算术边界检查；模型 3 枚举小成员/小流。结论是“在这些有界参数下穷举无违反”，不是对任意大小输入的完全证明。
3. **无 TLA+/TLC**：本机未安装 TLA+ 工具链，采用 Python 显式状态机 + BFS 穷举交错；模型是代码的抽象镜像，不是从 MoonBit 自动提取的。
4. **无运行时差分**：检查器不执行 MoonBit 二进制，也不把模型 trace 与真实 `WaczRemoteSession`/`reassemble_segments`/`GzipMemberStream` 逐步对比；对应关系靠人工映射 + `check_code_anchors.py` 符号锚点 + 现有 MoonBit 测试（`pipeline/wacz_remote_test.mbt`、`pipeline/pipeline_test.mbt`、`gzip/gzip_stream_test.mbt` 等）共同保证。
5. **单线程假设**：模型假设 MoonBit `core/async` 的单线程协作语义。如果未来运行时引入用户代码并行，或调用方在多个 OS 线程共享同一个 `WaczRemoteSession`/`GzipMemberStream` 实例，则会出现数据竞争，本模型不覆盖（当前代码也没有锁）。
6. **超时/网络重试**：`WaczRemoteSession` 本身没有超时调度，也没有取消 manifest range 的接口；CLI 对 HTTP 失败直接中止，只有 LFH `TruncatedEntry` 有协议级重试。模型覆盖“重试/取消/迟到响应/放弃 pending 的幂等性”的协议安全，不覆盖网络超时器或指数退避调度；若调用方需要超时，应在会话之外丢弃整个 session 并重建。
7. **CI 未接入**：本任务只允许新增 `verification/concurrency/` 文件，不能修改 `.github/workflows/`；因此 CI 的 4 个 job 不会自动运行这些脚本。建议后续由自动化门禁线程把 `python3 verification/concurrency/check_all.py` 加入 CI。
8. **瘦身漂移**：其他线程正在并行瘦身 `.mbt` 文件；硬锚点基于公开 API/测试断言/头字面量，预期稳定；若私有实现被大幅重构，软锚点会告警，需要人工复核模型映射。

## 7. 结论

- 在建模范围内，三个协议均**未发现不变量违反**：
  - `WaczRemoteSession`：无重复/丢失 range、无越界 range、重试/取消/迟到响应 fail-closed、资源上限不可绕过、公平交付可达 `Ready` 且 replay 单飞安全。
  - `reassemble_segments`：无错序重组、无重复/丢失段、非法状态/长度/摘要全部拒绝、并发请求分类顺序无关且 segmented 请求先重组再分类。
  - `GzipMemberStream`：任意分块/输出容量/预取下成员边界与输出一致、CRC/ISIZE/FHCRC fail-closed、压缩/输出上限不可绕过、错误状态粘滞、reset 可恢复。
- 审计确认 `cmd/moon-warc` 没有任务派生，MoonBit async 为单线程协作式；CLI 的 replay 是顺序驱动，Sans-IO 会话才是并发/乱序回填的协议边界。
