# stm32-debug-loop — 防跑偏铁律下沉到脚本 + serial.raw 证据指纹

**日期**: 2026-08-05
**状态**: 设计定稿，待实现
**许可证**: Apache-2.0

## 1. 背景与问题

`docs/ai-agent-sop.zh-CN.md` 的防跑偏铁律规定"连续 3 次失败停止并报告，不盲目重试"，
但这条规则**只存在于文档**，`run_debug_loop.ps1` 没有任何强制机制：

- 循环只按 `-Iterations N` 跑满（`run_debug_loop.ps1:77`），`loop.stop_when` 只支持
  success 类条件（`first_pass` / `consecutive_pass:N` / `iterations`，`:44-54`）。
- AI 传 `-Iterations 10` 就会跑满 10 次失败迭代，"3 次即停"靠 AI 自觉。

另一个问题：`serial.raw` 被 SOP 规定为"不可改写的原始证据"，但同样只是约定——
没有指纹落地，改写无法被察觉。

**目标**：把软规则变成脚本强制/可校验，让 AI 读到的是确定性的停止信号，而不是靠自律。

## 2. 范围

### 做
- `loop.max_consecutive_fail` 配置：连续非合格轮数达到阈值即停止，缺省 3，`0`=禁用。
- 失败计数统一语义：judge fail / evidence gate 失败 / error 异常轮都算失败。
- 独立于 `loop.stop_when` 的安全兜底，作用于所有 stop_when 模式。
- `result.json` 新增 `stop_reason`，区分停止原因。
- `iteration.json` 新增 `serial_raw_sha256` + `serial_raw_size`（serial.raw 证据指纹）。
- 计数逻辑抽成模块纯函数，可单测。
- 文档同步：`config.example.psd1` / `usage-guide.zh-CN.md` / `ai-agent-sop.zh-CN.md` / 本文档。

### 不做
- 不改变 `stop_when` 的 success 语义（`consecutive_pass` 等照旧）。
- 不做 `serial.raw` 的写入侧哈希校验（脚本写它时天然是原始字节；哈希用于事后核验）。
- 不改 error 轮的记录结构（`iteration.json` error 分支照旧，只是也计入失败计数）。

## 3. 配置

```powershell
loop = @{
    stop_when = 'consecutive_pass:2'   # first_pass | consecutive_pass:<N> | iterations
    max_consecutive_fail = 3           # 新增：连续失败停止阈值；0=禁用；缺省=3
}
```

- **缺省 3**：与 SOP 铁律一致，既有 config 无需改动自动获得保护。
- **0 = 禁用**：需要观察 >3 次连续失败时显式关闭。
- **校验**：负值 / 非整数 → 脚本 throw（与 `stop_when` 非法值同风格，见 `run_debug_loop.ps1:44-54`）。

## 4. 循环逻辑（`run_debug_loop.ps1`）

1. 循环前解析 `loop.max_consecutive_fail`，缺省 3。
2. 每轮结束后（现有 `$rounds += $round` 之后，`:365`），用
   `Get-TrailingConsecutiveCount` 计算尾部连续失败轮数。
3. 若 `maxConsecutiveFail -gt 0` 且失败轮数 ≥ 阈值：
   - 控制台输出 `STOP consecutive_fail=<N> reached (max_consecutive_fail=<M>)`。
   - `$stopReason = "max_consecutive_fail:<M>"`，`break`。
4. 失败定义：`$round.qualified = $false` 即失败（含 error 轮，其 qualified 恒为 false）。
5. DryRun 不受影响：DryRun 分支在硬件段前 `continue`（`:99-101`），计数代码在 `continue` 之后，
   天然不执行。

**停止优先级**：success 条件（taskHit）先判——若本轮已达成成功标准，仍报 `TASK_SUCCESS`；
否则再看失败兜底。

## 5. 输出信号

`result.json` 新增字段：

```json
{
  "tool": "stm32-debug-loop",
  "task_status": "fail",
  "criterion": "iterations",
  "stop_reason": "max_consecutive_fail:3",
  "iterations_run": 3,
  "rounds": []
}
```

- `stop_reason` 取值：`success`（提前成功）| `max_consecutive_fail:<N>`（兜底触发）| `iterations_completed`（跑满）。
- 控制台：`STOP consecutive_fail=3 reached` 之后接 `TASK_FAIL` + `LOOP_DONE`。

## 6. 模块纯函数（`scripts/lib/debug-loop.psm1`）

```powershell
# 尾部连续满足/不满足 qualified 的轮数；$Qualified=$true 数成功，$false 数失败。
function Get-TrailingConsecutiveCount {
    param([Parameter(Mandatory=$true)][object[]]$Rounds, [Parameter(Mandatory=$true)][bool]$Qualified)
}
```

- 替代现有内联 `$consecutiveQualified = if ($round -and $round.qualified) {...} else {0}`（`:366`），
  成功计数与失败计数共用同一函数，DRY。
- 语义等价：`[pass, fail, pass]` → 成功 1 / 失败 0；`[fail, fail]` → 成功 0 / 失败 2。

```powershell
# serial.raw 证据元数据；文件缺失返回 $null。
function Get-SerialEvidenceMeta {
    param([Parameter(Mandatory=$true)][string]$RawPath)
}
```

- 返回 `[ordered]@{ sha256; size }`，供 `iteration.json` 记录。

## 7. serial.raw 证据指纹

- 串口采集完成后（`run_debug_loop.ps1` 判定段，`:180-192` 之后），对 `serial.raw` 计算 SHA-256。
- `iteration.json` 新增：

```json
{
  "iteration": 1,
  "serial_raw_sha256": "9f2a1c...",
  "serial_raw_size": 2048,
  ...
}
```

- 事后核验：重新 `Get-FileHash serial.raw` 与记录值比对，不一致即证据被改。
- 先例：设计文档已记载 `elf.sha256` 记录构建哈希（`2026-08-04-stm32-debug-loop-design.md`），
  `Test-FileCheckGate` 已支持 sha256 校验。

## 8. 错误处理

| 症状 | 处理 |
|---|---|
| `max_consecutive_fail` 为负 / 非整数 | 解析时 throw，非零退出（同 `stop_when` 非法值） |
| `max_consecutive_fail = 0` | 禁用兜底，跑满 `-Iterations`（显式选择） |
| error 轮（server 崩 / 异常） | 计入失败计数，触发兜底即停 |
| serial.raw 缺失 | `Get-SerialEvidenceMeta` 返回 `$null`，iteration.json 对应字段记 `null`/`0`，不抛错 |

## 9. 测试与验证（TDD）

新增 `scripts/tests/test-loop-control.ps1`：

- `Get-TrailingConsecutiveCount`：空表→0；全通过→0/全失败→N；`[pass,fail,fail]`→成功0/失败2；
  `[fail,pass]`→成功1/失败0；单轮 pass / 单轮 fail。
- `Get-SerialEvidenceMeta`：临时文件 sha256+size 正确；缺失→`$null`。

扩展现有测试：

- `test-loop.ps1`：带 `loop.max_consecutive_fail` 的 config 走 DryRun 正常（回归：DryRun 不受影响）；
  非法值（负值）→ 脚本非零退出。

回归：`test-config.ps1` / `test-gates.ps1` / `test-gdbscript.ps1` / `test-gdbserver.ps1` / `test-preflight.ps1`
全部通过。

## 10. 文档更新

- `config.example.psd1`：`loop` 段注释新增 `max_consecutive_fail`。
- `usage-guide.zh-CN.md`：配置表新增一行说明。
- `ai-agent-sop.zh-CN.md` §4：注明"连续 3 次失败停止"现由脚本强制（`loop.max_consecutive_fail`，缺省 3）。
- 本文档（§4-§7 为实现依据）。
