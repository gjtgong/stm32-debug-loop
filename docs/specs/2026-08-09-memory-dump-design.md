# stm32-debug-loop — memory_dump 内存快照证据门

**日期**: 2026-08-09
**状态**: 设计定稿，待实现
**许可证**: Apache-2.0

## 1. 背景与问题

现有证据门 `register_read` 只能读**单个字**（`run_debug_loop.ps1` step 8 调 `stlink_debug.ps1 -Action ReadMemory -Count 1`），
无法验证一段内存区域的内容；`stlink_debug.ps1` 的 `ReadMemory` 虽支持 `-Count`（上限 1MB），但结果只留在日志文本里，**不落盘成二进制快照**，
也没有指纹、没有判定语义。

**目标**：新增 `memory_dump` 证据门——每轮把指定内存区域 dump 成 `.bin` 文件留档（带 SHA256 指纹），
可选携带期望断言参与 pass/fail；同时天然获得"失败轮现场自动保留"（post-mortem）与"轮间 diff 的原始素材"。

## 2. 范围

### 做
- `evidence_check` 新增 `memory_dump` 类型：
  - `region` 数组（可多个连续区域），每项 `{ start, length, width, expect? }`。
  - **每 region 可自带 `expect`**（32 位小端字级断言）→ 任一 region 带 expect，该 region 参与判定；
    不带 expect 的 region = 纯留档。门 pass 要求"所有带 expect 的 region 全部通过"。
- 两条读取路径（C：混合，复刻 `register_read` 现有分叉）：
  - 配了 `project.steady_state` → gdb 在停点 `dump binary memory`，`.bin` 直接写盘。
  - 没配 → gdb server 停掉后（step 7 之后），ST-Link 读 post-run/pre-reset 现场，文本转二进制写 `.bin`。
- 每 region 一个 `.bin`，记录 SHA256 + size 进 `iteration.json` / `result.json`（复刻 `serial.raw` 指纹机制）。
- 无条件 dump：判定失败也落盘（post-mortem 免费获得）。
- 纯函数抽到模块可单测；新增无硬件单测文件。
- 文档同步：`config.example.psd1` / `usage-guide.zh-CN.md` / 本文档。

### 不做
- 不改 `register_read` / `serial_regex` / `file_check` 语义。
- 不做轮间 diff 对比（本设计只保证 `.bin` 落盘可复用；diff 作为后续功能）。
- 不做 `.bin` 之外的 hex 文本转储（`.bin` + 指纹即可事后重建 hex）。
- 不支持 `width` 为非 8/16/32、`expect` 非 32 位（YAGNI）。
- 不改 gdb 模板的 load/run 语义（steady_state 停点行为照旧）。

## 3. 配置

```powershell
evidence_check = @(
    @{ type = 'memory_dump'
       label  = 'DMA 缓冲区'
       region = @(
           @{ start = '0x24000000'; length = 0x1000; width = 32
              # 可选期望：带它该 region 参与判定；不带 = 纯留档
              expect = @(
                  @{ offset = 0x0000; value = 0xDEADBEEF; mask = 0xFFFFFFFF }   # 区域首字 == 0xDEADBEEF
                  @{ offset = 0x0004; value = 0x000;      mask = 0xFF }         # 偏移 4 处字节低 8 位 == 0
              )
           }
           @{ start = '0x42000000'; length = 0x100; width = 32 }   # 外设区，纯留档
       )
    }
)
```

- `region.start`：必须 `0x` 十六进制地址（同 `register_read.address` 校验风格）。
- `region.length`：正整数字节数，**上限 1,048,576（1MB）**，对齐 `stlink_debug.ps1` 的 `-Count` 上限。
- `region.width`：8/16/32，默认 32。仅 ST-Link 路径用；gdb `dump binary memory` 天然字节级，忽略。
- `region.expect`（可选）：`{ offset, value, mask? }` 数组。读**本 region 的 `.bin`** 起始 + `offset`
  处的 32 位小端字，`(读值 -band mask) == value`。mask 缺省 0xFFFFFFFF。offset 超出 region.length → 断言 fail。
- `timeout_sec`（门级可选，默认 30）：ST-Link 路径读取大区域时的超时秒数，透传
  `stlink_debug.ps1 -TimeoutSec`。仅 ST-Link 路径生效。
- 门 pass 语义：**每个带 expect 的 region 全部断言通过**；不带 expect 的 region 只留档不参与判定。

### 校验规则（gate 求值时校验 → 门 fail，同 `register_read` 缺 key 风格，见 `run_debug_loop.ps1:233-238`）
| 条件 | 处理 |
|---|---|
| 缺 `region` / `region` 为空数组 | 门 fail（"memory_dump missing required key: region"） |
| region 缺 `start` / `length` | 门 fail |
| `start` 非 `0x` 十六进制 | 门 fail |
| `length` 非正整数 / > 1MB | 门 fail |
| `width` 非 8/16/32 | 门 fail |
| region.expect 缺 `offset` / `value` | 门 fail（单门粒度，不炸整轮） |
| region.expect.offset ≥ region.length | 门 fail（越界断言） |
| `timeout_sec` 若存在但非正整数 | 门 fail |
| 同类门重复（多 gate） | 允许，各自独立 dump + 判定 |

## 4. 两条读取路径（C：混合）

### 4.1 steady-state 路径（确定性）
- `New-GdbLoadScript` 扩展：当存在 `memory_dump` gate 且 `useSteadyState` 为真时，
  在 gdb 脚本的 `{{REG_READS}}` 之后追加每条 region 的 **examine 命令**：
  ```
  x/1024wx 0x24000000        # region { start=0x24000000; length=0x1000; width=32 }
  ```
  `x/<N><sz>x <start>`：N = `Get-Stm32ReadCount -Length length -Width width` ÷ (width/8) 个单元，
  sz 按 width 映射（w/h/b）。gdb 在停点把内存以 `0x<addr> <symbol>?:\t<values>` 文本打印到 stdout，
  由循环捕获进 `gdb-load.log`。
- ⚠️ **为什么不用 `dump binary memory`**：GNU Arm Embedded Toolchain 10.1 的 gdb 在 Windows 上
  `dump` 命令**无法创建输出文件**（`Failed to open ...: Invalid argument.`，EINVAL，真机验证；
  同版本 `set logging` 写文件正常）。改用 `x/` + 主机端转换可跨平台工作。
- **主机端转换**：step 8 的 steady-state 分支读取 `gdb-load.log`，用 `ConvertTo-Stm32BinaryDump`
  转成小端二进制写 `.bin`（该函数正则已兼容 gdb 的 `<symbol>` 注释行）。与 ST-Link 路径共用同一转换。
- 读取发生在 gdb 仍持有目标、停在停点的时刻 → 确定、无 ST-Link 竞争。

### 4.2 ST-Link 路径（post-run/pre-reset）
- 复用 step 7 已停 server 的时机（`run_debug_loop.ps1:206-208`），在 step 8 的 gate 循环内，
  对每个 region 调：
  ```
  stlink_debug.ps1 -Action ReadMemory -Address <start> -Count <Get-Stm32ReadCount -Length length -Width width> -Width <width> -OutputLog <iterDir>/evidence-<label>-<n>.log
  ```
- ⚠️ **`-Count` 的单位是字节，不是字数**（真机验证：`-r32 <addr> 1024` 只读 1024 字节）。必须用模块纯函数
  `Get-Stm32ReadCount -Length <bytes> -Width <w>` 计算——它返回按 width 粒度向上取整的**字节数**
  （如 length=6,width=32 → 8；length=4096,width=32 → 4096），保证 `ConvertTo-Stm32BinaryDump`
  能覆盖全部字节。
- 解析文本（复用 `ConvertFrom-Stm32ReadOutput` 的正则）→ 每值按小端转字节 → **截断到正好 `length` 字节**
  写 `.bin`（`length` 非 width 整数倍时丢弃末尾 padding）。
- `-TimeoutSec` 覆盖大区域（>256KB 建议显式调大，见 §9）；解析缺行/错行 → 门 fail，保留原始 `.log` 可查。

## 5. 产出与指纹

- 文件：`logs\iteration-<n>\memory-<label>.bin`；多 region → `memory-<label>-<n>.bin`（n 从 0）。
  label 清洗成安全文件名（非 `[A-Za-z0-9_-]` 替换为 `-`）；label 缺省用 `region-<n>`。
- 每个 `.bin` 计算 `Get-FileHash -Algorithm SHA256` + size（复用 `Get-SerialEvidenceMeta` 思路）。
- gate 对象新增可选 `dump_files` 数组记录：`@{ file; sha256; size }`，随 `$gates` 进
  `iteration.json`（`ConvertTo-Json -Depth 6` 够用）与 `result.json`。
- **无条件 dump**：期望失败 / judge 失败都不影响 `.bin` 已落盘 → 故障现场 + diff 素材。

## 6. 判定语义（step 8 gate 循环）

- 逐 region 落盘后：对该 region 的 `.bin` 若带 `expect`，逐条断言（`Test-MemoryExpectGate`）。
- **门 pass**：**每个带 expect 的 region 全部断言通过**（纯留档 region 跳过）。任一 region 断言不过 →
  门 fail，`detail` 写明哪条、实际值（`0x<实际> == 0x<期望>`）。
- **全 region 都不带 expect**：门恒 pass，`detail = "dumped (N files, total <bytes> bytes, sha256=<前 12 位>)"`。
- **读取失败**：ST-Link 返回非零 / 文本解析不到地址 / `.bin` 未写出 / 断言异常 → 门 fail，
  `detail` 写明原因。汇总进现有 `$gatesAllPass`，整轮 `qualified` 判定不变。

## 7. 模块纯函数（`scripts/lib/debug-loop.psm1`）

```powershell
# ST-Link 读输出文本 -> 小端字节数组（按 Width 拆分值、LSB 优先）
# 只取从 $StartAddress 起、落在 [StartAddress, StartAddress+Length) 内的连续区域。
function ConvertTo-Stm32BinaryDump {
    param([Parameter(Mandatory=$true)][string]$Text,
          [Parameter(Mandatory=$true)][long]$StartAddress,
          [Parameter(Mandatory=$true)][long]$Length,
          [int]$Width = 32)
}

# 从字节数组按小端读一个无符号字（Offset 相对数组头）；Offset+Width/8 越界 -> 返回 $null
function Read-WordAtOffset {
    param([Parameter(Mandatory=$true)][byte[]]$Bytes,
          [Parameter(Mandatory=$true)][int]$Offset,
          [int]$Width = 32)
}

# 逐条断言：全过 -> @{pass=$true; detail=...}；否则 pass=$false + 第一条失败明细
function Test-MemoryExpectGate {
    param([Parameter(Mandatory=$true)][byte[]]$Bytes,
          [object[]]$Expect)
}

# gate 求值时的校验：region/start/length/width/expect 合法性
# 返回 [ordered]@{ valid=$bool; detail=$string }；invalid 时 gate 分支直接门 fail
function Test-MemoryDumpConfig {
    param([Parameter(Mandatory=$true)][hashtable]$Gate)
}

# ST-Link -r<width> 的 count 是字节数（真机验证），按 width 粒度向上取整到完整字/半字
function Get-Stm32ReadCount {
    param([Parameter(Mandatory=$true)][long]$Length, [Parameter(Mandatory=$true)][int]$Width)
}
```

- `ConvertTo-Stm32BinaryDump`：复用 `ConvertFrom-Stm32ReadOutput` 的正则（`stlink_debug.ps1:140`）。
  对每个 `0x<addr> : <vals>` 行，第 i 个值的地址 = `addr + i*Width/8`，按 `Width` 转小端字节追加，
  只接受落在 `[StartAddress, StartAddress+Length)` 内的字节；接受多行续读（地址递增连续）。
  **返回语义定死**：解析到的字节数 < `Length`（缺行/错行/地址不连续/值缺失）→ 返回 `$null`，
  由调用方判门 fail；解析完整 → 返回 `[byte[]]`（正好 `Length` 字节）。
  重复地址（同一字节两次读到）→ 后者覆盖前者，视为正常续读。
- 全部导出（`Export-ModuleMember` 追加函数名）。

## 8. 数据流（`run_debug_loop.ps1` step 8）

1. 循环前：`$memoryDumpGates = @($evidenceCheck | Where type -eq 'memory_dump')`。
2. **修 `$useSteadyState`（现状只统计 register_read，见 `:80-81`）**：改为
   `steady_state 非空 AND (registerGates.Count -gt 0 OR memoryDumpGates.Count -gt 0)`。
   这样只有 memory_dump gate 的 config 也能走 gdb 确定性路径。
3. 若 `$useSteadyState`：`New-GdbLoadScript -RegisterGates $registerGates -DumpGates $memoryDumpGates -DumpDir $iterDir`，
   生成含 `dump binary memory` 的脚本。
4. gate 循环遇 `memory_dump`：
   - 校验 gate（`Test-MemoryDumpConfig`）→ 不合法直接门 fail。
   - steady-state 路径：直接读已落盘 `.bin`（gdb 已写），算指纹。
   - ST-Link 路径：现场调 `stlink_debug.ps1 -Action ReadMemory` → `ConvertTo-Stm32BinaryDump` → 截断写 `.bin`。
   - 逐 region：算指纹 → 若该 region 带 `expect` 则 `Test-MemoryExpectGate`，汇总 pass/fail。
   - 把 `dump_files` 挂到 `$g`（`$g.dump_files = @(...)`）。
5. `$g.pass` 参与 `$gatesAllPass`（现有逻辑）。

**注意**：ST-Link 路径依赖 server 已停（step 7 已保证，`run_debug_loop.ps1:206`）。
多 region / 多 memory_dump gate 会产生多次 ST-Link 调用，各自独立 `.log`。

## 9. 错误处理

| 症状 | 处理 |
|---|---|
| gate 校验失败（见 §3） | 门 fail（gate 求值时，同 register_read 缺 key 风格），不炸整轮 |
| ST-Link 读失败 / 超时 | 门 fail，detail 带原始 `.log` 路径 |
| 文本解析不到目标地址 / 字节数不足 | `ConvertTo-Stm32BinaryDump` 返回 `$null` → 门 fail |
| `.bin` 未写出 / 大小为 0 | 门 fail |
| 某 region expect 断言失败 | 门 fail，detail 含 region 序号 + 实际值；**其他 region 照常落盘** |
| steady-state 停点未达（app 跑不到） | gdb 超时 → 本轮 error（现有行为，文档注明） |
| 大区域 ST-Link 读超时（>256KB） | 建议配置 `evidence_check` 门级 `timeout_sec` 显式调大（gate 可选字段，默认走 stlink_debug 默认 30s） |
| 多 region 部分成功 | 逐 region 独立记录到 `dump_files`；带 expect 的 region 各判各的 |

## 10. 测试与验证（TDD）

新增 `scripts/tests/test-memory-dump.ps1`（无硬件）：

- `ConvertTo-Stm32BinaryDump`：
  - 构造 ST-Link 风格文本（`0x24000000 : 89AB CDEF 1122 3344`）→ 断言字节序列小端正确
    （`0xDEADBEEF` → `EF BE AD DE`）。
  - 多行续读（地址递增跨两行）→ 字节拼接正确；同一字节重复读到 → 后者覆盖。
  - `Width=16` / `Width=8` 分字正确；`Length` 非 width 整数倍 → 返回完整 `Length` 字节（调用方截断）。
  - 行地址不连续 / 缺行 / 值缺失 → **返回 `$null`**（语义定死）。
  - 超长 Length 边界（1MB）不崩。
- `Read-WordAtOffset`：字节数组小端读 32/16/8 位；**越界 → 返回 `$null`**（断言按 fail 处理）。
- `Test-MemoryExpectGate`：全过 / 单条 mask 命中 / 单条不中（含实际值）/ 空 expect / 断言越界。
- `Test-MemoryDumpConfig`：合法 / 缺 region / start 非法 / length 越界 / width 非法 / region.expect 缺 value。
- gdb 脚本生成：`New-GdbLoadScript -DumpGates` → 脚本含 `dump binary memory "<file>" <start> <end>`，
  路径正斜杠 + 双引号；不带 dump gate 时行为不变（回归 `test-gdbscript.ps1`）。

扩展现有测试：

- `test-loop.ps1`：带 `memory_dump` gate 的 config 走 DryRun 正常（回归：DryRun 分支不执行硬件段）；
  只有 memory_dump gate 时 `$useSteadyState` 因 steady_state 配置而为真（模块级逻辑）。

回归：`test-config.ps1` / `test-gates.ps1` / `test-gdbscript.ps1` / `test-gdbserver.ps1` / `test-loop.ps1` /
`test-loop-control.ps1` / `test-preflight.ps1` 全部通过。

> 注：`memory_dump` 的 config 校验在 **gate 求值时**（`Test-MemoryDumpConfig`），不走
> `Test-BoardConfig` / `test-config.ps1`——与 `register_read` 缺 key 的处理一致（`run_debug_loop.ps1:233-238`）。

## 11. 文档更新

- `config.example.psd1`：`evidence_check` 段加 `memory_dump` 示例与注释。
- `usage-guide.zh-CN.md`：证据门表加 `memory_dump` 行 + 示例 + steady_state 停点提示。
- 本文档（§3-§8 为实现依据）。
