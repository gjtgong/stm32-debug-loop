# Consecutive-Fail Stop + serial.raw Fingerprint 实现计划

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** 把 SOP 的"连续 3 次失败停止"铁律下沉为脚本强制(可配置 `loop.max_consecutive_fail`),并给 `iteration.json` 记录 `serial.raw` 的 SHA-256 指纹。

**Architecture:** 在 `scripts/lib/debug-loop.psm1` 增加两个纯函数 helper(`Get-TrailingConsecutiveCount`、`Get-SerialEvidenceMeta`),接入 `scripts/run_debug_loop.ps1`:解析新配置键、用共享 helper 替换内联连续计数、失败兜底 break、`result.json` 输出 `stop_reason`、`iteration.json` 输出指纹。同步文档。

**Tech Stack:** Windows PowerShell 5.1(配置文件为 PowerShell Data File),无第三方依赖。

**参考设计文档:** `docs/specs/2026-08-05-consecutive-fail-stop-design.md`

---

## 文件结构

| 文件 | 动作 | 职责 |
|---|---|---|
| `scripts/lib/debug-loop.psm1` | Modify | 新增 2 个纯函数并导出 |
| `scripts/tests/test-loop-control.ps1` | Create | 2 个 helper 的单元测试(无硬件) |
| `scripts/run_debug_loop.ps1` | Modify | 配置解析、计数、兜底、stop_reason、指纹 |
| `scripts/tests/test-loop.ps1` | Modify | DryRun 回归 + 非法值测试 |
| `config.example.psd1` | Modify | 文档化 `max_consecutive_fail` |
| `docs/usage-guide.zh-CN.md` | Modify | 配置表新增一行 |
| `docs/ai-agent-sop.zh-CN.md` | Modify | §4 注明规则现由脚本强制 |

---

### Task 1: 纯函数 helper + 单元测试

**Files:**
- Create: `scripts/tests/test-loop-control.ps1`
- Modify: `scripts/lib/debug-loop.psm1`

- [ ] **Step 1: 写失败测试**

创建 `scripts/tests/test-loop-control.ps1`:

```powershell
# SPDX-License-Identifier: Apache-2.0
# Unit tests for loop-control helpers (consecutive counting, serial.raw fingerprint).
. "$PSScriptRoot/_test-common.ps1"
Import-Module (Join-Path $PSScriptRoot '..\lib\debug-loop.psm1') -Force

function New-Round([bool]$q) { [ordered]@{ qualified = $q } }

# Get-TrailingConsecutiveCount: trailing rounds matching $Qualified
Assert-True ((Get-TrailingConsecutiveCount @() $false) -eq 0) 'empty -> 0 fail'
Assert-True ((Get-TrailingConsecutiveCount @() $true) -eq 0) 'empty -> 0 pass'
Assert-True ((Get-TrailingConsecutiveCount @((New-Round $true)) $true) -eq 1) 'single pass -> 1 pass'
Assert-True ((Get-TrailingConsecutiveCount @((New-Round $false)) $false) -eq 1) 'single fail -> 1 fail'
Assert-True ((Get-TrailingConsecutiveCount @((New-Round $true),(New-Round $false),(New-Round $false)) $false) -eq 2) '[pass,fail,fail] -> 2 fail'
Assert-True ((Get-TrailingConsecutiveCount @((New-Round $true),(New-Round $false),(New-Round $false)) $true) -eq 0) '[pass,fail,fail] -> 0 pass'
Assert-True ((Get-TrailingConsecutiveCount @((New-Round $false),(New-Round $true)) $true) -eq 1) '[fail,pass] -> 1 pass'
Assert-True ((Get-TrailingConsecutiveCount @((New-Round $false),(New-Round $true)) $false) -eq 0) '[fail,pass] -> 0 fail'
Assert-True ((Get-TrailingConsecutiveCount @((New-Round $false),(New-Round $false),(New-Round $false)) $false) -eq 3) '3 fails -> 3'

# Get-SerialEvidenceMeta: sha256 + size fingerprint; $null when missing
$tmpRaw = Join-Path $PSScriptRoot 'tmp-raw.bin'
[System.IO.File]::WriteAllBytes($tmpRaw, [byte[]](1, 2, 3, 4, 5))
$meta = Get-SerialEvidenceMeta $tmpRaw
Assert-True ($meta.size -eq 5) 'raw size 5 bytes'
Assert-True ($meta.sha256 -eq (Get-FileHash -LiteralPath $tmpRaw -Algorithm SHA256).Hash) 'raw sha256 matches'
Assert-True ($null -eq (Get-SerialEvidenceMeta (Join-Path $PSScriptRoot 'tmp-missing.bin'))) 'missing raw -> null'
Remove-Item -LiteralPath $tmpRaw -Force

Complete-Test 'TEST-LOOP-CONTROL'
```

- [ ] **Step 2: 运行测试确认失败**

Run: `powershell -NoProfile -ExecutionPolicy Bypass -File scripts/tests/test-loop-control.ps1`
Expected: FAIL — `Get-TrailingConsecutiveCount` / `Get-SerialEvidenceMeta` 命令不存在,结尾 `TEST-LOOP-CONTROL TEST_FAILED`。

- [ ] **Step 3: 在模块中实现 helper**

在 `scripts/lib/debug-loop.psm1` 的 `Test-FileCheckGate` 函数之后(`:283` 后)追加两个函数:

```powershell
function Get-TrailingConsecutiveCount {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory=$true)][object[]]$Rounds,
        [Parameter(Mandatory=$true)][bool]$Qualified
    )
    # Trailing rounds in $Rounds whose .qualified equals $Qualified.
    # $Qualified=$true counts consecutive passes (success criterion),
    # $false counts consecutive fails (SOP backstop).
    $count = 0
    for ($i = $Rounds.Count - 1; $i -ge 0; $i--) {
        if ([bool]$Rounds[$i].qualified -eq $Qualified) { $count++ }
        else { break }
    }
    return $count
}

function Get-SerialEvidenceMeta {
    [CmdletBinding()]
    param([Parameter(Mandatory=$true)][string]$RawPath)
    # Returns [ordered]@{ sha256; size } for a captured serial.raw so iteration.json
    # can record a fingerprint that makes later tampering detectable. $null if missing.
    if (-not (Test-Path -LiteralPath $RawPath)) { return $null }
    $hash = (Get-FileHash -LiteralPath $RawPath -Algorithm SHA256).Hash
    $size = (Get-Item -LiteralPath $RawPath).Length
    return [ordered]@{ sha256 = $hash; size = $size }
}
```

把 `Export-ModuleMember` 行(`:285`)改为:

```powershell
Export-ModuleMember -Function Read-BoardConfig, Test-BoardConfig, Resolve-GdbServerExe, Resolve-GdbExe, New-GdbLoadScript, Invoke-GdbLoad, ConvertTo-HexValue, Get-Stm32ReadValue, Test-MaskGate, Test-RangeGate, Test-FileCheckGate, Get-TrailingConsecutiveCount, Get-SerialEvidenceMeta
```

- [ ] **Step 4: 运行测试确认通过**

Run: `powershell -NoProfile -ExecutionPolicy Bypass -File scripts/tests/test-loop-control.ps1`
Expected: `TEST-LOOP-CONTROL TEST_OK`,exit 0。

- [ ] **Step 5: 提交**

```bash
git add scripts/tests/test-loop-control.ps1 scripts/lib/debug-loop.psm1
git commit -m "feat: loop-control helpers (consecutive counting, serial.raw fingerprint)"
```

---

### Task 2: 连续失败兜底接入 run_debug_loop.ps1

**Files:**
- Modify: `scripts/tests/test-loop.ps1`
- Modify: `scripts/run_debug_loop.ps1`

- [ ] **Step 1: 先加测试(非法值测试当前会失败)**

在 `scripts/tests/test-loop.ps1` 的 `Complete-Test 'TEST-LOOP'` 之前追加:

```powershell
# A config with loop.max_consecutive_fail must parse and DryRun cleanly (regression)
$tmpCfgF = Join-Path $PSScriptRoot 'tmp-loop-maxfail.psd1'
@'
@{
    target = @{ device='T'; apid=1; gdb_port=61234; serial='' }
    cube_programmer = 'C:\ST\bin'
    project = @{ elf='E:\a.elf'; vector_table_address='0x34000400' }
    serial = @{ console_port='COM3'; baud=115200 }
    judgment = @{ expected_regex='boot'; fail_regex='HardFault'; capture_sec=5 }
    reset = @{ method='none' }
    loop = @{ stop_when='iterations'; max_consecutive_fail=2 }
}
'@ | Set-Content -LiteralPath $tmpCfgF -Encoding ASCII
$out3 = & powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $PSScriptRoot '..\run_debug_loop.ps1') `
    -Config $tmpCfgF -Iterations 2 -DryRun -OutputDir "$PSScriptRoot\tmp-loop-mf"
$out3Text = $out3 -join "`n"
Assert-Contains $out3Text 'ITER 1 DRY_RUN' 'max_consecutive_fail config iter 1 marker'
Assert-Contains $out3Text 'ITER 2 DRY_RUN' 'max_consecutive_fail config iter 2 marker'
Assert-Contains $out3Text 'LOOP_DONE' 'max_consecutive_fail config loop done marker'
Remove-Item -LiteralPath $tmpCfgF -Force
Remove-Item -LiteralPath "$PSScriptRoot\tmp-loop-mf" -Recurse -Force -ErrorAction SilentlyContinue

# A config with a negative max_consecutive_fail must be rejected (non-zero exit)
$tmpCfgBad = Join-Path $PSScriptRoot 'tmp-loop-badfail.psd1'
@'
@{
    target = @{ device='T'; apid=1; gdb_port=61234; serial='' }
    cube_programmer = 'C:\ST\bin'
    project = @{ elf='E:\a.elf'; vector_table_address='0x34000400' }
    serial = @{ console_port='COM3'; baud=115200 }
    judgment = @{ expected_regex='boot'; fail_regex='HardFault'; capture_sec=5 }
    reset = @{ method='none' }
    loop = @{ stop_when='iterations'; max_consecutive_fail=-1 }
}
'@ | Set-Content -LiteralPath $tmpCfgBad -Encoding ASCII
$badOut = & powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $PSScriptRoot '..\run_debug_loop.ps1') `
    -Config $tmpCfgBad -Iterations 1 -DryRun -OutputDir "$PSScriptRoot\tmp-loop-bad" 2>&1
Assert-True ($LASTEXITCODE -ne 0) 'negative max_consecutive_fail rejected'
Remove-Item -LiteralPath $tmpCfgBad -Force
Remove-Item -LiteralPath "$PSScriptRoot\tmp-loop-bad" -Recurse -Force -ErrorAction SilentlyContinue
```

- [ ] **Step 2: 运行测试确认非法值测试失败**

Run: `powershell -NoProfile -ExecutionPolicy Bypass -File scripts/tests/test-loop.ps1`
Expected: `FAIL: negative max_consecutive_fail rejected`(当前脚本忽略该键,退出码 0),结尾 `TEST-LOOP TEST_FAILED`。

- [ ] **Step 3: 修改 run_debug_loop.ps1**

**3a. 配置解析** — 在 `stop_when` 解析块之后(`:54` 后)插入:

```powershell
# Failure backstop: stop after N consecutive non-qualified rounds (SOP iron rule,
# enforced in code, independent of stop_when). 0 = disabled. Default 3.
$maxConsecutiveFail = 3
if ($cfg.ContainsKey('loop') -and $cfg.loop.ContainsKey('max_consecutive_fail')) {
    $maxConsecutiveFail = [int]$cfg.loop.max_consecutive_fail
    if ($maxConsecutiveFail -lt 0) {
        throw "loop.max_consecutive_fail must be >= 0 (0 = disabled): '$($cfg.loop.max_consecutive_fail)'"
    }
}
```

**3b. 循环前状态** — 把(`:73-75`):

```powershell
$rounds = @()
$consecutiveQualified = 0
$earlySuccess = $false
```

改为:

```powershell
$rounds = @()
$earlySuccess = $false
$stopReason = 'iterations_completed'   # default; overridden on early success or fail backstop
```

**3c. 每轮声明 serialRawMeta** — 在 `$resetExit = 0` 行(`:114`)后加:

```powershell
$serialRawMeta = $null
```

**3d. 串口块计算指纹** — 在 `[IO.File]::WriteAllText((Join-Path $iterDir 'serial.txt'), $text)` 行(`:183`)后加:

```powershell
$serialRawMeta = Get-SerialEvidenceMeta $rawFile
```

**3e. iteration.json 增加指纹字段** — 在 `$iteration` 有序字典(`:311-322`)中,`evidence` 行后加:

```powershell
    serial_raw_sha256 = if ($null -ne $serialRawMeta) { $serialRawMeta.sha256 } else { $null }
    serial_raw_size   = if ($null -ne $serialRawMeta) { $serialRawMeta.size } else { 0 }
```

**3f. 兜底逻辑** — 把(`:365-371`):

```powershell
    if ($null -ne $round) { $rounds += $round }
    $consecutiveQualified = if ($round -and $round.qualified) { $consecutiveQualified + 1 } else { 0 }
    $taskHit = $false
    if ($stopWhenKind -eq 'first_pass') { $taskHit = [bool]$round.qualified }
    elseif ($stopWhenKind -eq 'consecutive_pass') { $taskHit = ($consecutiveQualified -ge $stopWhenN) }
    if ($taskHit) { $earlySuccess = $true; break }
```

改为:

```powershell
    if ($null -ne $round) { $rounds += $round }
    $consecutiveQualified = Get-TrailingConsecutiveCount $rounds $true
    $consecutiveFailed = Get-TrailingConsecutiveCount $rounds $false
    $taskHit = $false
    if ($stopWhenKind -eq 'first_pass') { $taskHit = [bool]$round.qualified }
    elseif ($stopWhenKind -eq 'consecutive_pass') { $taskHit = ($consecutiveQualified -ge $stopWhenN) }
    if ($taskHit) { $earlySuccess = $true; $stopReason = 'success'; break }
    # SOP iron rule, now enforced in code: stop after N consecutive non-qualified rounds.
    if ($maxConsecutiveFail -gt 0 -and $consecutiveFailed -ge $maxConsecutiveFail) {
        Write-Output "STOP consecutive_fail=$consecutiveFailed reached (max_consecutive_fail=$maxConsecutiveFail)"
        $stopReason = "max_consecutive_fail:$maxConsecutiveFail"
        break
    }
```

**3g. result.json 增加 stop_reason** — 在 `$result` 有序字典(`:382-388`)中,`criterion` 行后加:

```powershell
        stop_reason     = $stopReason
```

- [ ] **Step 4: 运行测试确认通过**

Run: `powershell -NoProfile -ExecutionPolicy Bypass -File scripts/tests/test-loop.ps1`
Expected: `TEST-LOOP TEST_OK`(三个 marker 断言 + 非法值断言全过)。

- [ ] **Step 5: 全量回归**

Run:
```bash
cd /c/Users/17764/Desktop/stm32-debug-loop
for t in test-config test-gates test-gdbscript test-gdbserver test-preflight test-loop test-loop-control; do
  powershell -NoProfile -ExecutionPolicy Bypass -File scripts/tests/$t.ps1 || echo "FAILED: $t"
done
```
Expected: 每个 `* TEST_OK`。

- [ ] **Step 6: 提交**

```bash
git add scripts/tests/test-loop.ps1 scripts/run_debug_loop.ps1
git commit -m "feat: enforce max_consecutive_fail stop backstop in loop driver"
```

---

### Task 3: 文档同步

**Files:**
- Modify: `config.example.psd1`
- Modify: `docs/usage-guide.zh-CN.md`
- Modify: `docs/ai-agent-sop.zh-CN.md`

- [ ] **Step 1: config.example.psd1**

把 `loop` 段(`:49-51`)改为:

```powershell
    loop = @{
        stop_when = 'consecutive_pass:2'   # first_pass | consecutive_pass:<N> | iterations
        max_consecutive_fail = 3           # 连续失败自动停止阈值（judge fail / gate 失败 / error 都算）；0=禁用；缺省 3
    }
```

- [ ] **Step 2: usage-guide.zh-CN.md**

在配置表 `loop.stop_when` 行(`:87`)后加一行:

```markdown
| loop.max_consecutive_fail | **失败兜底**：连续非合格轮数达到即停止（judge fail / gate 失败 / error 都算）；`0`=禁用，缺省 `3` | 3 |
```

- [ ] **Step 3: ai-agent-sop.zh-CN.md**

把 §4 防跑偏铁律的 `- 失败回到证据，不猜；连续 3 次失败停止并报告，不盲目重试。`(`:39`)
改为:

```markdown
- 失败回到证据，不猜；连续 3 次失败停止并报告，不盲目重试（现由脚本强制：`loop.max_consecutive_fail` 缺省 3，`result.json` 的 `stop_reason` 会区分停止原因）。
```

- [ ] **Step 4: 全量回归**

重复 Task 2 Step 5 的全部测试命令,确认全 `TEST_OK`。

- [ ] **Step 5: 提交**

```bash
git add config.example.psd1 docs/usage-guide.zh-CN.md docs/ai-agent-sop.zh-CN.md
git commit -m "docs: document max_consecutive_fail and serial.raw fingerprint"
```

---

### Task 4: 推送到 GitHub

- [ ] **Step 1: 检查 remote**

Run: `git remote -v`
Expected: 有指向 `github.com/gjtgong/stm32-debug-loop` 的 `origin`(无则先与用户确认 remote 地址)。

- [ ] **Step 2: 确认工作区干净 + 全测试通过**

Run: `git status`(预期 clean)+ 重复 Task 2 Step 5 全量测试(预期全 `TEST_OK`)。

- [ ] **Step 3: 推送**

```bash
git push origin master
```

- [ ] **Step 4: 报告**

向用户报告:commit 列表、测试结果、`result.json` 的 `stop_reason` 与 `iteration.json` 的 `serial_raw_sha256` 字段说明。

---
