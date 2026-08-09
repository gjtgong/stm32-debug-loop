# memory_dump 内存快照证据门 Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** 新增 `memory_dump` 证据门：每轮把指定内存区域 dump 成 `.bin` 留档（SHA256 指纹），可选 per-region `expect` 断言参与 pass/fail，支持 gdb steady-state 与 ST-Link 两条读取路径。

**Architecture:** 纯逻辑全部落在 `scripts/lib/debug-loop.psm1`（可无硬件单测）；`run_debug_loop.ps1` step 8 证据门循环新增 `memory_dump` 分支复用现有 `$gatesAllPass` 汇总；`New-GdbLoadScript` 在 steady-state 停点注入 `dump binary memory`，ST-Link 路径复用 `stlink_debug.ps1 -Action ReadMemory`（文本转小端字节）。文件命名统一走 `New-MemoryDumpFilePath`，两路径产物同名，下游指纹/断言共用。

**Tech Stack:** PowerShell 5.1（Windows）、STM32_Programmer_CLI、arm-none-eabi-gdb、现有 test harness（`scripts/tests/_test-common.ps1`：`Assert-True` / `Assert-Contains` / `Complete-Test`）。

**设计依据:** `docs/specs/2026-08-09-memory-dump-design.md`（§3-§8 为实现依据）。

**重要实现约束:**
- config 里的 `start` / `length` / `offset` / `value` / `mask` 可能是 `'0x1000'` 十六进制字符串——**所有数值转换必须用模块里已有的 `ConvertTo-HexValue`**，`[long]'0x1000'` 在 PS 5.1 会抛异常。
- 测试用 `powershell -NoProfile -ExecutionPolicy Bypass -File scripts/tests/<file>.ps1` 跑，成功输出 `TEST_OK` + exit 0。
- `debug-loop.psm1` 改动后测试内 `Import-Module ... -Force` 会重载。

---

## 文件结构

| 文件 | 责任 |
|---|---|
| `scripts/lib/debug-loop.psm1` | 新增 7 个纯函数 + 扩展 `New-GdbLoadScript` + 更新 `Export-ModuleMember` |
| `scripts/run_debug_loop.ps1` | `$memoryDumpGates` 提取、`$useSteadyState` 修复、step 3 传 dump 参数、step 8 `memory_dump` 分支 |
| `scripts/tests/test-memory-dump.ps1` | 新建：纯函数无硬件单测 |
| `scripts/tests/test-gdbscript.ps1` | 扩展：dump 命令生成断言 |
| `scripts/tests/test-loop.ps1` | 扩展：memory_dump config DryRun 回归 |
| `config.example.psd1` | `evidence_check` 段加 memory_dump 示例 |
| `docs/usage-guide.zh-CN.md` | 证据门表 + 示例 |

---

### Task 1: `ConvertTo-Stm32BinaryDump` + `Read-WordAtOffset`（二进制转换原语）

**Files:**
- Create: `scripts/tests/test-memory-dump.ps1`
- Modify: `scripts/lib/debug-loop.psm1`（文件末尾、`Export-ModuleMember` 行之前追加函数）

- [ ] **Step 1: 写首个测试文件（含 Task 1 的测试段）**

创建 `scripts/tests/test-memory-dump.ps1`，内容：

```powershell
# SPDX-License-Identifier: Apache-2.0
# Unit tests for the memory_dump evidence-gate helpers in debug-loop.psm1 (no hardware).
. "$PSScriptRoot/_test-common.ps1"
Import-Module (Join-Path $PSScriptRoot '..\lib\debug-loop.psm1') -Force

# --- ConvertTo-Stm32BinaryDump ---
# one line, width 32: 0xDEADBEEF 0x11223344 -> EF BE AD DE | 44 33 22 11 (little-endian)
$dump1 = ConvertTo-Stm32BinaryDump -Text '0x24000000 : DEADBEEF 11223344' -StartAddress 0x24000000 -Length 8 -Width 32
Assert-True ($null -ne $dump1) 'width-32 dump parsed'
Assert-True ($dump1.Length -eq 8) 'width-32 dump length 8'
Assert-True (($dump1[0] -eq 0xEF) -and ($dump1[1] -eq 0xBE) -and ($dump1[2] -eq 0xAD) -and ($dump1[3] -eq 0xDE)) '0xDEADBEEF -> EF BE AD DE'
Assert-True (($dump1[4] -eq 0x44) -and ($dump1[5] -eq 0x33) -and ($dump1[6] -eq 0x22) -and ($dump1[7] -eq 0x11)) '0x11223344 -> 44 33 22 11'

# multi-line continuation (addresses increment by Width/8 per value)
$dump2 = ConvertTo-Stm32BinaryDump -Text "0x24000000 : DEADBEEF`n0x24000004 : 11223344" -StartAddress 0x24000000 -Length 8 -Width 32
Assert-True ($null -ne $dump2) 'multi-line dump parsed'
Assert-True (($dump2[4] -eq 0x44) -and ($dump2[7] -eq 0x11)) 'multi-line bytes concatenated in order'

# duplicate address -> later value overwrites (treated as normal continuation)
$dump3 = ConvertTo-Stm32BinaryDump -Text "0x24000000 : DEADBEEF`n0x24000000 : 00000000" -StartAddress 0x24000000 -Length 4 -Width 32
Assert-True (($dump3[0] -eq 0x00) -and ($dump3[3] -eq 0x00)) 'duplicate address -> last write wins'

# width 16 / width 8
$dump16 = ConvertTo-Stm32BinaryDump -Text '0x24000000 : 1234 5678' -StartAddress 0x24000000 -Length 4 -Width 16
Assert-True (($dump16[0] -eq 0x34) -and ($dump16[1] -eq 0x12) -and ($dump16[2] -eq 0x78) -and ($dump16[3] -eq 0x56)) 'width-16 little-endian halves'
$dump8 = ConvertTo-Stm32BinaryDump -Text '0x24000000 : AA BB CC DD' -StartAddress 0x24000000 -Length 4 -Width 8
Assert-True (($dump8[0] -eq 0xAA) -and ($dump8[3] -eq 0xDD)) 'width-8 byte passthrough'

# Length not a multiple of width bytes -> returns exactly Length bytes (truncate padding)
$dumpTrunc = ConvertTo-Stm32BinaryDump -Text '0x24000000 : DEADBEEF 11223344' -StartAddress 0x24000000 -Length 6 -Width 32
Assert-True ($null -ne $dumpTrunc) 'truncated length still parses'
Assert-True ($dumpTrunc.Length -eq 6) 'truncated length returns 6 bytes'
Assert-True ($dumpTrunc[5] -eq 0x33) 'truncated last byte correct'

# incomplete / discontinuous -> $null (semantics fixed in spec §7)
Assert-True ($null -eq (ConvertTo-Stm32BinaryDump -Text '0x24000000 : DEADBEEF' -StartAddress 0x24000000 -Length 8 -Width 32)) 'missing bytes -> null'
Assert-True ($null -eq (ConvertTo-Stm32BinaryDump -Text '0x24000008 : DEADBEEF' -StartAddress 0x24000000 -Length 8 -Width 32)) 'discontinuous address -> null'
Assert-True ($null -eq (ConvertTo-Stm32BinaryDump -Text 'garbage' -StartAddress 0x24000000 -Length 4 -Width 32)) 'no parseable lines -> null'

# 1MB boundary: big Length must not crash (returns null because input is too small)
Assert-True ($null -eq (ConvertTo-Stm32BinaryDump -Text '0x24000000 : DEADBEEF' -StartAddress 0x24000000 -Length 1048576 -Width 32)) '1MB length does not crash'

# --- Read-WordAtOffset ---
$le = [byte[]]@(0xEF, 0xBE, 0xAD, 0xDE)
Assert-True ((Read-WordAtOffset -Bytes $le -Offset 0 -Width 32) -eq 0xDEADBEEF) 'read 32-bit little-endian word'
Assert-True ((Read-WordAtOffset -Bytes $le -Offset 0 -Width 16) -eq 0xBEEF) 'read 16-bit word'
Assert-True ((Read-WordAtOffset -Bytes $le -Offset 2 -Width 16) -eq 0xDEAD) 'read 16-bit word at offset 2'
Assert-True ((Read-WordAtOffset -Bytes $le -Offset 0 -Width 8) -eq 0xEF) 'read 8-bit byte'
Assert-True ($null -eq (Read-WordAtOffset -Bytes $le -Offset 3 -Width 32)) 'out-of-bounds -> null'
Assert-True ($null -eq (Read-WordAtOffset -Bytes $le -Offset -1 -Width 8)) 'negative offset -> null'

Complete-Test 'TEST-MEMORY-DUMP'
```

- [ ] **Step 2: 运行，确认失败**

Run: `powershell -NoProfile -ExecutionPolicy Bypass -File scripts/tests/test-memory-dump.ps1`
Expected: FAIL——`ConvertTo-Stm32BinaryDump` 未定义（CommandNotFoundException）或 exit 非 0。

- [ ] **Step 3: 实现两个函数**

在 `scripts/lib/debug-loop.psm1` 的 `Get-SerialEvidenceMeta` 函数之后（`Export-ModuleMember` 之前）追加：

```powershell
function ConvertTo-Stm32BinaryDump {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory=$true)][string]$Text,
        [Parameter(Mandatory=$true)][long]$StartAddress,
        [Parameter(Mandatory=$true)][long]$Length,
        [int]$Width = 32
    )
    if ($Length -lt 1) { return $null }
    $widthBytes = [int]($Width / 8)
    $bytes = New-Object byte[] $Length
    $covered = New-Object bool[] $Length
    foreach ($line in ($Text -split "`r?`n")) {
        if ($line -match '^\s*(0x[0-9A-Fa-f]+)\s*:\s*((?:(?:0x)?[0-9A-Fa-f]+[\s,]*)+)') {
            $base = [Convert]::ToInt64($matches[1], 16)
            $values = @($matches[2] -split '[\s,]+' | Where-Object { $_ -ne '' })
            for ($i = 0; $i -lt $values.Count; $i++) {
                $valAddr = $base + ($i * $widthBytes)
                $value = [Convert]::ToUInt32(($values[$i] -replace '^0x', ''), 16)
                # little-endian expansion (LSB first), Width = 8/16/32
                for ($b = 0; $b -lt $widthBytes; $b++) {
                    $off = $valAddr + $b - $StartAddress
                    if ($off -ge 0 -and $off -lt $Length) {
                        $bytes[$off] = [byte](($value -shr ($b * 8)) -band 0xFF)
                        $covered[$off] = $true
                    }
                }
            }
        }
    }
    for ($k = 0; $k -lt $Length; $k++) {
        if (-not $covered[$k]) { return $null }
    }
    return $bytes
}

function Read-WordAtOffset {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory=$true)][byte[]]$Bytes,
        [Parameter(Mandatory=$true)][int]$Offset,
        [int]$Width = 32
    )
    $widthBytes = [int]($Width / 8)
    if ($Offset -lt 0 -or ($Offset + $widthBytes) -gt $Bytes.Length) { return $null }
    $result = [long]0
    for ($i = $widthBytes - 1; $i -ge 0; $i--) {
        $result = ($result -shl 8) -bor [long]$Bytes[$Offset + $i]
    }
    return $result
}
```

- [ ] **Step 4: 更新 Export-ModuleMember**

把 `debug-loop.psm1` 末尾的 `Export-ModuleMember` 行替换为（新增函数名追加在 `Get-SerialEvidenceMeta` 之后）：

```powershell
Export-ModuleMember -Function Read-BoardConfig, Test-BoardConfig, Resolve-GdbServerExe, Resolve-GdbExe, New-GdbLoadScript, Invoke-GdbLoad, ConvertTo-HexValue, Get-Stm32ReadValue, Test-MaskGate, Test-RangeGate, Test-FileCheckGate, Get-TrailingConsecutiveCount, Get-SerialEvidenceMeta, ConvertTo-Stm32BinaryDump, Read-WordAtOffset
```

- [ ] **Step 5: 运行，确认通过**

Run: `powershell -NoProfile -ExecutionPolicy Bypass -File scripts/tests/test-memory-dump.ps1`
Expected: `TEST-MEMORY-DUMP TEST_OK`，exit 0。

- [ ] **Step 6: 提交**

```bash
git add scripts/lib/debug-loop.psm1 scripts/tests/test-memory-dump.ps1
git commit -m "feat: memory-dump binary conversion primitives (ST-Link text -> LE bytes, word-at-offset read)"
```

---

### Task 2: `Test-MemoryExpectGate`（区域断言）

**Files:**
- Modify: `scripts/tests/test-memory-dump.ps1`（`Complete-Test` 前插入断言）
- Modify: `scripts/lib/debug-loop.psm1`

- [ ] **Step 1: 追加失败测试**

在 `test-memory-dump.ps1` 的 `Complete-Test 'TEST-MEMORY-DUMP'` **之前**插入：

```powershell
# --- Test-MemoryExpectGate ---
$gateBytes = [byte[]]@(0xEF, 0xBE, 0xAD, 0xDE, 0x44, 0x33, 0x22, 0x11)
$eg1 = Test-MemoryExpectGate -Bytes $gateBytes -Expect @( @{ offset = 0x0; value = 0xDEADBEEF } )
Assert-True $eg1.pass 'expect single word match passes'
$eg2 = Test-MemoryExpectGate -Bytes $gateBytes -Expect @( @{ offset = 0x4; value = 0x11223344 } )
Assert-True $eg2.pass 'expect offset-4 word match passes'
$eg3 = Test-MemoryExpectGate -Bytes $gateBytes -Expect @( @{ offset = 0x4; value = 0x11223300; mask = 0xFFFFFF00 } )
Assert-True $eg3.pass 'masked expect passes'
$eg4 = Test-MemoryExpectGate -Bytes $gateBytes -Expect @( @{ offset = 0x4; value = 0x99999999 } )
Assert-True (-not $eg4.pass) 'mismatch fails'
Assert-Contains $eg4.detail '0x11223344' 'mismatch detail carries actual value'
$eg5 = Test-MemoryExpectGate -Bytes $gateBytes -Expect @( @{ offset = 100; value = 0x1 } )
Assert-True (-not $eg5.pass) 'out-of-range offset fails'
$eg6 = Test-MemoryExpectGate -Bytes $gateBytes -Expect @( @{ offset = 0x0; value = 0xDEADBEEF }, @{ offset = 0x4; value = 0x11223344 } )
Assert-True $eg6.pass 'multiple expectations all pass'
$eg7 = Test-MemoryExpectGate -Bytes $gateBytes -Expect @()
Assert-True $eg7.pass 'empty expect always passes'
```

- [ ] **Step 2: 运行，确认失败**

Run: `powershell -NoProfile -ExecutionPolicy Bypass -File scripts/tests/test-memory-dump.ps1`
Expected: FAIL——`Test-MemoryExpectGate` CommandNotFoundException。

- [ ] **Step 3: 实现函数**

在 `debug-loop.psm1` 的 `Read-WordAtOffset` 之后追加：

```powershell
function Test-MemoryExpectGate {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory=$true)][byte[]]$Bytes,
        [object[]]$Expect
    )
    if ($null -eq $Expect -or @($Expect).Count -eq 0) {
        return [ordered]@{ pass = $true; detail = 'no expectations' }
    }
    foreach ($e in @($Expect)) {
        if (-not $e.ContainsKey('offset') -or -not $e.ContainsKey('value')) {
            return [ordered]@{ pass = $false; detail = 'expect missing offset/value' }
        }
        $offset = [int](ConvertTo-HexValue $e.offset)
        $expected = ConvertTo-HexValue $e.value
        $mask = if ($e.ContainsKey('mask')) { ConvertTo-HexValue $e.mask } else { 0xFFFFFFFF }
        $actual = Read-WordAtOffset -Bytes $Bytes -Offset $offset -Width 32
        if ($null -eq $actual) {
            return [ordered]@{ pass = $false; detail = ('offset 0x{0:X} out of range' -f $offset) }
        }
        $masked = $actual -band $mask
        if ($masked -ne $expected) {
            return [ordered]@{ pass = $false; detail = ('0x{0:X} (mask 0x{1:X}) != 0x{2:X}' -f $actual, $mask, $expected) }
        }
    }
    return [ordered]@{ pass = $true; detail = 'all expectations matched' }
}
```

- [ ] **Step 4: 更新 Export-ModuleMember**

把 `Export-ModuleMember` 行末尾的 `Read-WordAtOffset` 之后追加 `, Test-MemoryExpectGate`。

- [ ] **Step 5: 运行，确认通过**

Run: `powershell -NoProfile -ExecutionPolicy Bypass -File scripts/tests/test-memory-dump.ps1`
Expected: `TEST-MEMORY-DUMP TEST_OK`，exit 0。

- [ ] **Step 6: 提交**

```bash
git add scripts/lib/debug-loop.psm1 scripts/tests/test-memory-dump.ps1
git commit -m "feat: memory-dump expect gate (32-bit LE word assertions with optional mask)"
```

---

### Task 3: `Test-MemoryDumpConfig` + `Test-SteadyStateEnabled` + `ConvertTo-FileSafeName` + `New-MemoryDumpFilePath`（配置校验与命名）

**Files:**
- Modify: `scripts/tests/test-memory-dump.ps1`
- Modify: `scripts/lib/debug-loop.psm1`

- [ ] **Step 1: 追加失败测试**

在 `test-memory-dump.ps1` 的 `Complete-Test` 之前插入：

```powershell
# --- Test-MemoryDumpConfig ---
$validGate = @{ type = 'memory_dump'; label = 'buf'; region = @( @{ start = '0x24000000'; length = 0x1000; width = 32 } ) }
Assert-True (Test-MemoryDumpConfig $validGate).valid 'valid gate passes validation'
$tGate = @{ type = 'memory_dump'; label = 'buf'; region = @( @{ start = '0x24000000'; length = 0x1000 } ) ; timeout_sec = 60 }
Assert-True (Test-MemoryDumpConfig $tGate).valid 'timeout_sec honored'
$noRegion = @{ type = 'memory_dump' }
Assert-True (-not (Test-MemoryDumpConfig $noRegion).valid) 'missing region -> invalid'
$noStart = @{ type = 'memory_dump'; region = @( @{ length = 0x100 } ) }
Assert-True (-not (Test-MemoryDumpConfig $noStart).valid) 'region missing start -> invalid'
$badStart = @{ type = 'memory_dump'; region = @( @{ start = '24000000'; length = 0x100 } ) }
Assert-True (-not (Test-MemoryDumpConfig $badStart).valid) 'start not 0x-prefixed -> invalid'
$badLen = @{ type = 'memory_dump'; region = @( @{ start = '0x24000000'; length = 0 } ) }
Assert-True (-not (Test-MemoryDumpConfig $badLen).valid) 'zero length -> invalid'
$hugeLen = @{ type = 'memory_dump'; region = @( @{ start = '0x24000000'; length = 0x200000 } ) }
Assert-True (-not (Test-MemoryDumpConfig $hugeLen).valid) 'length over 1MB -> invalid'
$badWidth = @{ type = 'memory_dump'; region = @( @{ start = '0x24000000'; length = 0x100; width = 64 } ) }
Assert-True (-not (Test-MemoryDumpConfig $badWidth).valid) 'width 64 -> invalid'
$badExpect = @{ type = 'memory_dump'; region = @( @{ start = '0x24000000'; length = 0x100; expect = @( @{ offset = 0; } ) } ) }
Assert-True (-not (Test-MemoryDumpConfig $badExpect).valid) 'expect missing value -> invalid'
$oobExpect = @{ type = 'memory_dump'; region = @( @{ start = '0x24000000'; length = 0x10; expect = @( @{ offset = 0x20; value = 0x1 } ) } ) }
Assert-True (-not (Test-MemoryDumpConfig $oobExpect).valid) 'expect offset >= length -> invalid'
$badTimeout = @{ type = 'memory_dump'; region = @( @{ start = '0x24000000'; length = 0x10 } ); timeout_sec = 0 }
Assert-True (-not (Test-MemoryDumpConfig $badTimeout).valid) 'timeout_sec 0 -> invalid'
$expectHex = @{ type = 'memory_dump'; region = @( @{ start = '0x24000000'; length = '0x1000'; expect = @( @{ offset = '0x4'; value = '0xDEADBEEF' } ) } ) }
Assert-True (Test-MemoryDumpConfig $expectHex).valid 'hex-string length/offset/value accepted'

# --- Test-SteadyStateEnabled ---
Assert-True (Test-SteadyStateEnabled -SteadyState 's' -RegisterGateCount 1) 'steady + register gate -> true'
Assert-True (Test-SteadyStateEnabled -SteadyState 's' -MemoryDumpGateCount 1) 'steady + dump gate -> true'
Assert-True (-not (Test-SteadyStateEnabled -SteadyState '' -MemoryDumpGateCount 1)) 'no steady state -> false'
Assert-True (-not (Test-SteadyStateEnabled -SteadyState 's')) 'steady but no gates -> false'

# --- ConvertTo-FileSafeName / New-MemoryDumpFilePath ---
Assert-True ((ConvertTo-FileSafeName 'dma_buf-1') -eq 'dma_buf-1') 'safe name unchanged'
Assert-True ((ConvertTo-FileSafeName 'DMA 缓冲区') -match '^DMA-') 'unsafe label sanitized'
Assert-True ((ConvertTo-FileSafeName '') -eq 'region') 'empty label -> fallback'
$mdDir = Join-Path $PSScriptRoot 'tmp-md-dir'
New-Item -ItemType Directory -Force -Path $mdDir | Out-Null
Assert-True ((New-MemoryDumpFilePath -Dir $mdDir -Gate $validGate -RegionIndex 0 -RegionCount 1) -match 'memory-buf\.bin$') 'single region -> memory-<label>.bin'
$multiGate = @{ type = 'memory_dump'; label = 'buf'; region = @( @{ start = '0x24000000'; length = 0x10 }, @{ start = '0x24000010'; length = 0x10 } ) }
Assert-True ((New-MemoryDumpFilePath -Dir $mdDir -Gate $multiGate -RegionIndex 1 -RegionCount 2) -match 'memory-buf-1\.bin$') 'multi region -> memory-<label>-<n>.bin'
Remove-Item -LiteralPath $mdDir -Recurse -Force
```

- [ ] **Step 2: 运行，确认失败**

Run: `powershell -NoProfile -ExecutionPolicy Bypass -File scripts/tests/test-memory-dump.ps1`
Expected: FAIL——`Test-MemoryDumpConfig` 等 CommandNotFoundException。

- [ ] **Step 3: 实现四个函数**

在 `debug-loop.psm1` 的 `Test-MemoryExpectGate` 之后追加：

```powershell
function Test-MemoryDumpConfig {
    [CmdletBinding()]
    param([Parameter(Mandatory=$true)][hashtable]$Gate)
    $result = [ordered]@{ valid = $true; detail = '' }
    if (-not $Gate.ContainsKey('region') -or @($Gate.region).Count -eq 0) {
        $result.valid = $false; $result.detail = 'memory_dump missing required key: region'
        return $result
    }
    foreach ($r in @($Gate.region)) {
        if ($null -eq $r -or -not $r.ContainsKey('start') -or -not $r.ContainsKey('length')) {
            $result.valid = $false; $result.detail = 'region missing required key: start/length'
            return $result
        }
        if (([string]$r.start).Trim() -notmatch '^0[xX][0-9a-fA-F]+$') {
            $result.valid = $false; $result.detail = "region.start not hex: '$($r.start)'"
            return $result
        }
        $len = ConvertTo-HexValue $r.length
        if ($len -lt 1 -or $len -gt 1048576) {
            $result.valid = $false; $result.detail = "region.length out of range [1, 1048576]: $len"
            return $result
        }
        $width = if ($r.ContainsKey('width')) { [int]$r.width } else { 32 }
        if ($width -notin @(8, 16, 32)) {
            $result.valid = $false; $result.detail = "region.width not 8/16/32: $width"
            return $result
        }
        if ($r.ContainsKey('expect')) {
            foreach ($e in @($r.expect)) {
                if (-not $e.ContainsKey('offset') -or -not $e.ContainsKey('value')) {
                    $result.valid = $false; $result.detail = 'region.expect missing offset/value'
                    return $result
                }
                $off = ConvertTo-HexValue $e.offset
                if ($off -lt 0 -or $off -ge $len) {
                    $result.valid = $false; $result.detail = 'region.expect.offset out of [0, length)'
                    return $result
                }
            }
        }
    }
    if ($Gate.ContainsKey('timeout_sec')) {
        $t = [int]$Gate.timeout_sec
        if ($t -lt 1) {
            $result.valid = $false; $result.detail = "timeout_sec must be >= 1: $t"
            return $result
        }
    }
    return $result
}

function Test-SteadyStateEnabled {
    [CmdletBinding()]
    param(
        [string]$SteadyState,
        [int]$RegisterGateCount = 0,
        [int]$MemoryDumpGateCount = 0
    )
    return (-not [string]::IsNullOrWhiteSpace($SteadyState)) -and (($RegisterGateCount -gt 0) -or ($MemoryDumpGateCount -gt 0))
}

function ConvertTo-FileSafeName {
    [CmdletBinding()]
    param([Parameter(Mandatory=$true)][string]$Name, [string]$Fallback = 'region')
    $safe = ($Name -replace '[^A-Za-z0-9_-]', '-')
    if ([string]::IsNullOrWhiteSpace($safe)) { return $Fallback }
    return $safe
}

function New-MemoryDumpFilePath {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory=$true)][string]$Dir,
        [Parameter(Mandatory=$true)][hashtable]$Gate,
        [Parameter(Mandatory=$true)][int]$RegionIndex,
        [Parameter(Mandatory=$true)][int]$RegionCount
    )
    $label = 'region'
    if ($Gate.ContainsKey('label') -and -not [string]::IsNullOrWhiteSpace([string]$Gate.label)) {
        $label = [string]$Gate.label
    }
    $safe = ConvertTo-FileSafeName $label
    $fileName = if ($RegionCount -eq 1) { "memory-$safe.bin" } else { "memory-$safe-$RegionIndex.bin" }
    return [IO.Path]::GetFullPath((Join-Path $Dir $fileName))
}
```

- [ ] **Step 4: 更新 Export-ModuleMember**

在 `Export-ModuleMember` 行末尾（Task 2 已追加 `Test-MemoryExpectGate`）继续追加
`, Test-MemoryDumpConfig, Test-SteadyStateEnabled, ConvertTo-FileSafeName, New-MemoryDumpFilePath`（合入同一行，不要重复 `Test-MemoryExpectGate`）。

- [ ] **Step 5: 运行，确认通过**

Run: `powershell -NoProfile -ExecutionPolicy Bypass -File scripts/tests/test-memory-dump.ps1`
Expected: `TEST-MEMORY-DUMP TEST_OK`，exit 0。

- [ ] **Step 6: 提交**

```bash
git add scripts/lib/debug-loop.psm1 scripts/tests/test-memory-dump.ps1
git commit -m "feat: memory-dump config validation, steady-state enablement, file-path naming"
```

---

### Task 4: `New-GdbLoadScript` 嵌入 `dump binary memory`

**Files:**
- Modify: `scripts/lib/debug-loop.psm1`（`New-GdbLoadScript` 函数体 + `Export-ModuleMember` 已含）
- Modify: `scripts/tests/test-gdbscript.ps1`

- [ ] **Step 1: 追加失败测试**

在 `test-gdbscript.ps1` 的 `Remove-Item -LiteralPath $out -Force` 之后、`Complete-Test` 之前插入：

```powershell
# memory_dump gates: dump binary memory commands injected at the steady-state halt
$dmOut = Join-Path $PSScriptRoot 'tmp-load-dump.gdb'
New-GdbLoadScript -Config $cfg -TemplatePath (Join-Path $PSScriptRoot '..\gdb_load.gdb.tmpl') -OutputPath $dmOut `
    -SteadyState 'app_ready' `
    -DumpGates @(@{type='memory_dump';label='dma';region=@(@{start='0x24000000';length=0x1000;width=32})}) `
    -DumpDir $PSScriptRoot
$dmText = Get-Content -Raw -LiteralPath $dmOut
Assert-Contains $dmText 'dump binary memory "C:/' 'dump binary memory emitted with forward-slash path'
Assert-Contains $dmText 'memory-dma.bin" 0x24000000 0x24001000' 'single region file + exclusive end address'
Assert-True ($dmText -notmatch [regex]::Escape('\\')) 'no backslashes in dump path'
Remove-Item -LiteralPath $dmOut -Force

# multi-region: numbered files, per-region ranges
$dmOut2 = Join-Path $PSScriptRoot 'tmp-load-dump2.gdb'
New-GdbLoadScript -Config $cfg -TemplatePath (Join-Path $PSScriptRoot '..\gdb_load.gdb.tmpl') -OutputPath $dmOut2 `
    -SteadyState 'app_ready' `
    -DumpGates @(@{type='memory_dump';label='dma';region=@(@{start='0x24000000';length=0x100;width=32},@{start='0x24000100';length=0x100;width=32})}) `
    -DumpDir $PSScriptRoot
$dmText2 = Get-Content -Raw -LiteralPath $dmOut2
Assert-Contains $dmText2 'memory-dma-0.bin" 0x24000000 0x24000100' 'region 0 dump range'
Assert-Contains $dmText2 'memory-dma-1.bin" 0x24000100 0x24000200' 'region 1 dump range'
Remove-Item -LiteralPath $dmOut2 -Force
```

- [ ] **Step 2: 运行，确认失败**

Run: `powershell -NoProfile -ExecutionPolicy Bypass -File scripts/tests/test-gdbscript.ps1`
Expected: FAIL——脚本里没有 `dump binary memory`（`Assert-Contains` 报 missing）。

> **真机修正（2026-08-09）**：`dump binary memory` 在 GNU Arm Embedded Toolchain 10.1 的
> Windows gdb 上无法创建输出文件（EINVAL，真机验证）。Step 3 实际实现改为：dump 段生成
> `x/<N><sz>x <start>` examine 命令（N 由 `Get-Stm32ReadCount` 换算成字数），去掉 `-DumpDir` 参数；
> step 8 steady-state 分支改为解析 `gdb-load.log` 文本 → `ConvertTo-Stm32BinaryDump` → 主机端写 `.bin`。
> 见 `docs/specs/2026-08-09-memory-dump-design.md` §4.1。

- [ ] **Step 3: 改造 `New-GdbLoadScript`**

把 `debug-loop.psm1` 里整个 `New-GdbLoadScript` 函数体替换为（新增 `-DumpGates`/`-DumpDir` 参数 + dump 命令生成 + 合并到 `{{REG_READS}}` 位置）：

```powershell
function New-GdbLoadScript {
    [CmdletBinding()]
    param(
        [hashtable]$Config,
        [Parameter(Mandatory=$true)][string]$TemplatePath,
        [Parameter(Mandatory=$true)][string]$OutputPath,
        [string]$SteadyState = '',
        [object[]]$RegisterGates = @(),
        [object[]]$DumpGates = @(),
        [string]$DumpDir = ''
    )
    $template = Get-Content -Raw -LiteralPath $TemplatePath
    # gdb's command-line parser treats backslashes as escape sequences, so a
    # Windows path like C:\Users\... would be mangled to C:Users.... Normalize
    # to forward slashes for the file "..." line.
    $elf = $Config.project.elf -replace '\\', '/'

    # Steady-state block: when set, halt the app at a symbol/address after it
    # has reached the state we want to observe (deterministic register reads).
    $steadyBlock = ''
    if (-not [string]::IsNullOrWhiteSpace($SteadyState)) {
        $steadyBlock = "break $SteadyState"
    }
    # Register reads via gdb at the steady-state halt: one x/<sz>x per gate.
    $regReads = ''
    if ($steadyBlock -and $RegisterGates.Count -gt 0) {
        $lines = foreach ($g in $RegisterGates) {
            if ($g.ContainsKey('type') -and $g.type -eq 'register_read' -and $g.ContainsKey('address')) {
                $width = if ($g.ContainsKey('width')) { [int]$g.width } else { 32 }
                $sz = switch ($width) { 8 { 'b' } 16 { 'h' } default { 'w' } }
                # gdb examine: x/<size>x  (w=word, h=halfword, b=byte; trailing x = hex format)
                "x/${sz}x $($g.address)"
            }
        }
        $regReads = ($lines -join "`n")
    }
    # memory_dump: one `dump binary memory` per region, executed at the same
    # steady-state halt (binary .bin written directly by gdb).
    $dumpCmds = ''
    if (-not [string]::IsNullOrWhiteSpace($DumpDir) -and $DumpGates.Count -gt 0) {
        $cmds = foreach ($g in $DumpGates) {
            if (-not ($g -is [hashtable]) -or -not $g.ContainsKey('type') -or $g.type -ne 'memory_dump' -or -not $g.ContainsKey('region')) { continue }
            $regions = @($g.region)
            for ($n = 0; $n -lt $regions.Count; $n++) {
                $r = $regions[$n]
                $start = ConvertTo-HexValue $r.start
                $end = $start + (ConvertTo-HexValue $r.length)
                $file = New-MemoryDumpFilePath -Dir $DumpDir -Gate $g -RegionIndex $n -RegionCount $regions.Count
                # gdb filename: forward slashes, double-quoted (spaces must parse);
                # embedded double quotes escaped.
                $posix = ($file -replace '\\', '/') -replace '"', '\"'
                "dump binary memory `"$posix`" 0x{0:X} 0x{1:X}" -f $start, $end
            }
        }
        $dumpCmds = ($cmds -join "`n")
    }
    # reads and dumps share the halted steady-state window
    $readsAndDump = $regReads
    if (-not [string]::IsNullOrEmpty($dumpCmds)) {
        $readsAndDump = if ([string]::IsNullOrEmpty($regReads)) { $dumpCmds } else { $regReads + "`n" + $dumpCmds }
    }

    $script = $template.
        Replace('{{ELF}}', $elf).
        Replace('{{PORT}}', [string]$Config.target.gdb_port).
        Replace('{{VECTOR}}', $Config.project.vector_table_address).
        Replace('{{STEADY_STATE_BLOCK}}', $steadyBlock).
        Replace('{{REG_READS}}', $readsAndDump)
    # UTF-8 without BOM: Set-Content -Encoding UTF8 on Windows PowerShell 5.1
    # prepends a BOM, which makes gdb -batch -x <script> fail on line 1.
    [System.IO.File]::WriteAllText($OutputPath, $script)
    return $OutputPath
}
```

- [ ] **Step 4: 运行，确认通过**

Run: `powershell -NoProfile -ExecutionPolicy Bypass -File scripts/tests/test-gdbscript.ps1`
Expected: `TEST-GDBSCRIPT TEST_OK`，exit 0。（原有 steady-state / x/wx 断言必须仍通过——回归。）

- [ ] **Step 5: 提交**

```bash
git add scripts/lib/debug-loop.psm1 scripts/tests/test-gdbscript.ps1
git commit -m "feat: gdb script embeds dump binary memory per region at steady-state halt"
```

---

### Task 5: `run_debug_loop.ps1` 接入 memory_dump 证据门

**Files:**
- Modify: `scripts/run_debug_loop.ps1`（`$useSteadyState` 附近 + step 3 + step 8）
- Modify: `scripts/tests/test-loop.ps1`

- [ ] **Step 1: 追加失败测试（DryRun 回归）**

在 `test-loop.ps1` 的 `Complete-Test 'TEST-LOOP'` **之前**插入：

```powershell
# A config with a memory_dump evidence gate must parse and DryRun cleanly (regression)
$tmpCfgM = Join-Path $PSScriptRoot 'tmp-loop-memdump.psd1'
@'
@{
    target = @{ device='T'; apid=1; gdb_port=61234; serial='' }
    cube_programmer = 'C:\ST\bin'
    project = @{ elf='E:\a.elf'; vector_table_address='0x34000400' }
    serial = @{ console_port='COM3'; baud=115200 }
    judgment = @{ expected_regex='boot'; fail_regex='HardFault'; capture_sec=5 }
    reset = @{ method='none' }
    evidence_check = @(
        @{ type='memory_dump'; label='buf'; region=@( @{ start='0x24000000'; length=0x100; width=32 } ) }
    )
    loop = @{ stop_when='iterations' }
}
'@ | Set-Content -LiteralPath $tmpCfgM -Encoding ASCII
$outM = & powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $PSScriptRoot '..\run_debug_loop.ps1') `
    -Config $tmpCfgM -Iterations 2 -DryRun -OutputDir "$PSScriptRoot\tmp-loop-md"
$outMText = $outM -join "`n"
Assert-Contains $outMText 'ITER 1 DRY_RUN' 'memory_dump config iter 1 marker'
Assert-Contains $outMText 'ITER 2 DRY_RUN' 'memory_dump config iter 2 marker'
Assert-Contains $outMText 'LOOP_DONE' 'memory_dump config loop done marker'
Remove-Item -LiteralPath $tmpCfgM -Force
Remove-Item -LiteralPath "$PSScriptRoot\tmp-loop-md" -Recurse -Force -ErrorAction SilentlyContinue
```

- [ ] **Step 2: 运行，确认失败**

Run: `powershell -NoProfile -ExecutionPolicy Bypass -File scripts/tests/test-loop.ps1`
Expected: 现状即可通过（DryRun 分支不执行硬件段，`memory_dump` gate 分支未写也不会炸）。**此测试是回归护栏**——真正的"失败"信号在 Step 4 后通过 DryRun 正常输出确认逻辑接入成功。

> 说明：DryRun 分支在硬件段前 `continue`（`run_debug_loop.ps1:109-111`），证据门求值不执行，
> 所以本测试只能验证 config 解析 + 循环不炸。读取路径的正确性由 Task 1-4 的纯函数单测 + 真机覆盖。

- [ ] **Step 3: 改 `run_debug_loop.ps1`**

**3a.** 把 `run_debug_loop.ps1:78-81` 这段：

```powershell
$steadyState = ''
if ($cfg.project.ContainsKey('steady_state')) { $steadyState = [string]$cfg.project.steady_state }
$registerGates = @($evidenceCheck | Where-Object { $_ -is [hashtable] -and $_.ContainsKey('type') -and $_.type -eq 'register_read' })
$useSteadyState = (-not [string]::IsNullOrWhiteSpace($steadyState)) -and ($registerGates.Count -gt 0)
```

替换为：

```powershell
$steadyState = ''
if ($cfg.project.ContainsKey('steady_state')) { $steadyState = [string]$cfg.project.steady_state }
$registerGates = @($evidenceCheck | Where-Object { $_ -is [hashtable] -and $_.ContainsKey('type') -and $_.type -eq 'register_read' })
$memoryDumpGates = @($evidenceCheck | Where-Object { $_ -is [hashtable] -and $_.ContainsKey('type') -and $_.type -eq 'memory_dump' })
$useSteadyState = Test-SteadyStateEnabled -SteadyState $steadyState -RegisterGateCount $registerGates.Count -MemoryDumpGateCount $memoryDumpGates.Count
```

**3b.** 把 step 3（`run_debug_loop.ps1:147-152`）这段：

```powershell
            if ($useSteadyState) {
                New-GdbLoadScript -Config $cfg -TemplatePath $gdbTmpl -OutputPath $gdbScript -SteadyState $steadyState -RegisterGates $registerGates | Out-Null
            }
            else {
                New-GdbLoadScript -Config $cfg -TemplatePath $gdbTmpl -OutputPath $gdbScript | Out-Null
            }
```

替换为：

```powershell
            if ($useSteadyState) {
                New-GdbLoadScript -Config $cfg -TemplatePath $gdbTmpl -OutputPath $gdbScript `
                    -SteadyState $steadyState -RegisterGates $registerGates -DumpGates $memoryDumpGates -DumpDir $iterDir | Out-Null
            }
            else {
                New-GdbLoadScript -Config $cfg -TemplatePath $gdbTmpl -OutputPath $gdbScript | Out-Null
            }
```

**3c.** 在 step 8 的 gate 循环里，`elseif ($gate.type -eq 'file_check') {...}` 分支之后、`else { $g.detail = "unknown gate type '$($gate.type)'" }` 之前，插入 `memory_dump` 分支（整块）：

```powershell
                elseif ($gate.type -eq 'memory_dump') {
                    $mdCheck = Test-MemoryDumpConfig $gate
                    if (-not $mdCheck.valid) {
                        $g.detail = $mdCheck.detail
                    }
                    else {
                        $regions = @($gate.region)
                        $dumpFiles = [System.Collections.Generic.List[object]]::new()
                        $gatePass = $true
                        $gateFail = ''
                        for ($n = 0; $n -lt $regions.Count; $n++) {
                            $r = $regions[$n]
                            $binPath = New-MemoryDumpFilePath -Dir $iterDir -Gate $gate -RegionIndex $n -RegionCount $regions.Count
                            $regionOk = $false
                            $regionErr = ''
                            try {
                                if ($useSteadyState) {
                                    # gdb already wrote the .bin at the steady-state halt
                                    $regionOk = (Test-Path -LiteralPath $binPath) -and
                                        ((Get-Item -LiteralPath $binPath).Length -eq (ConvertTo-HexValue $r.length))
                                    if (-not $regionOk) { $regionErr = "file missing/size mismatch: $binPath" }
                                }
                                else {
                                    # ST-Link read of the post-run/pre-reset state (server already stopped)
                                    $start = ConvertTo-HexValue $r.start
                                    $len = ConvertTo-HexValue $r.length
                                    $width = if ($r.ContainsKey('width')) { [int]$r.width } else { 32 }
                                    $count = Get-Stm32ReadCount -Length $len -Width $width   # bytes, not words (real-HW verified)
                                    $timeoutSec = if ($gate.ContainsKey('timeout_sec')) { [int]$gate.timeout_sec } else { 30 }
                                    $evLog = Join-Path $iterDir ("evidence-{0}-{1}.log" -f $g.label, $n)
                                    $rrOut = & (Join-Path $PSScriptRoot 'stlink_debug.ps1') -Action ReadMemory `
                                        -Address ('0x{0:X}' -f $start) -Count $count -Width $width -TimeoutSec $timeoutSec -OutputLog $evLog 2>&1
                                    $bin = ConvertTo-Stm32BinaryDump -Text ($rrOut -join "`n") -StartAddress $start -Length $len -Width $width
                                    if ($null -ne $bin) {
                                        [IO.File]::WriteAllBytes($binPath, $bin)
                                        $regionOk = $true
                                    }
                                    else {
                                        $regionErr = "ST-Link output incomplete (see $evLog)"
                                    }
                                }
                            }
                            catch {
                                $regionErr = $_.Exception.Message
                            }
                            if ($regionOk) {
                                $hash = (Get-FileHash -LiteralPath $binPath -Algorithm SHA256).Hash
                                $dumpFiles.Add([ordered]@{ file = $binPath; sha256 = $hash; size = (Get-Item -LiteralPath $binPath).Length })
                                if ($r.ContainsKey('expect') -and @($r.expect).Count -gt 0) {
                                    $eg = Test-MemoryExpectGate -Bytes ([IO.File]::ReadAllBytes($binPath)) -Expect @($r.expect)
                                    if (-not $eg.pass) {
                                        $gatePass = $false
                                        if (-not $gateFail) { $gateFail = "region $n expect: $($eg.detail)" }
                                    }
                                }
                            }
                            else {
                                $gatePass = $false
                                if (-not $gateFail) { $gateFail = "region $n: $regionErr" }
                            }
                        }
                        $g.dump_files = @($dumpFiles)
                        if ($gatePass) {
                            $g.pass = $true
                            $total = 0
                            foreach ($df in $dumpFiles) { $total += $df.size }
                            $hashPrefix = if ($dumpFiles.Count -gt 0) { $dumpFiles[0].sha256.Substring(0, 12) } else { 'none' }
                            $g.detail = "dumped ($($dumpFiles.Count) files, total $total bytes, sha256=$hashPrefix)"
                        }
                        else {
                            $g.detail = "memory_dump failed: $gateFail"
                        }
                    }
                }
```

- [ ] **Step 4: 运行，确认通过**

Run: `powershell -NoProfile -ExecutionPolicy Bypass -File scripts/tests/test-loop.ps1`
Expected: `TEST-LOOP TEST_OK`，exit 0。（memory_dump config DryRun 两轮 marker + LOOP_DONE。）

- [ ] **Step 5: 手动冒烟——DryRun 下 memory_dump + steady_state 的 gdb 脚本**

Run:
```bash
powershell -NoProfile -ExecutionPolicy Bypass -File scripts/tests/test-memory-dump.ps1
powershell -NoProfile -ExecutionPolicy Bypass -File scripts/tests/test-gdbscript.ps1
```
Expected: 两者 `TEST_OK`。确认 gdb 脚本含 `dump binary memory`。

- [ ] **Step 6: 提交**

```bash
git add scripts/run_debug_loop.ps1 scripts/tests/test-loop.ps1
git commit -m "feat: wire memory_dump evidence gate into loop (useSteadyState incl. dump gates, step 8 ST-Link/gdb dump + expect)"
```

---

### Task 6: 文档同步

**Files:**
- Modify: `config.example.psd1`
- Modify: `docs/usage-guide.zh-CN.md`

- [ ] **Step 1: 更新 `config.example.psd1`**

把 `evidence_check = @(...)` 块里的第三个示例替换/追加为 memory_dump 示例：

```powershell
    # 证据门：全部通过该轮才算"合格 pass"（judge=pass 之外的可选硬件证据）
    # register_read 二选一：mask+expect（精确）或 min+max（范围，mask 可选）；
    # file_check 为主机侧检查（文件存在 / 大小 / SHA256），无需目标硬件；
    # memory_dump：把内存区域 dump 成 .bin（SHA256 指纹）；per-region expect 可作断言（不带 = 纯留档）。
    evidence_check = @(
        @{ type = 'register_read'; address = '0x42000000'; width = 32; mask = 0x400; expect = 0x400; label = '示例：精确比较' },
        @{ type = 'file_check'; path = 'C:\path\to\app.elf'; min_size = 1024; sha256 = ''; label = '示例：产物文件检查' },
        @{ type = 'memory_dump'; label = 'DMA 缓冲区'
           region = @(
               @{ start = '0x24000000'; length = 0x1000; width = 32
                  expect = @( @{ offset = 0x0000; value = 0xDEADBEEF; mask = 0xFFFFFFFF } )
               }
               @{ start = '0x42000000'; length = 0x100; width = 32 }   # 纯留档，不参与判定
           )
        }
    )
```

> ⚠️ `.psd1` 必须保持 **UTF-8 with BOM**——用编辑器"另存为 UTF-8 with BOM"，避免中文注释变乱码。

- [ ] **Step 2: 更新 `docs/usage-guide.zh-CN.md`**

**2a.** 证据门表（`usage-guide.zh-CN.md:86` 那行）的 `evidence_check` 行说明追加 memory_dump：

```
| evidence_check | **证据门数组**（可选）：`serial_regex` 串口特征 / `register_read` ST-Link 读寄存器 / `file_check` 主机侧文件检查 / `memory_dump` 内存快照。全部通过该轮才算合格 pass | `@{ type='serial_regex'; expected='...'; fail='...' }` |
```

**2b.** 在 `register_read` 证据门示例（`:90-97`）之后、`成功标准命中时循环停止...`（`:98`）之前，
追加一段新的 ```powershell 围栏代码块（与上方的 register_read 示例是**两个独立的围栏块**，直接接在
上一个 ``` 结束之后另起一段）：

```markdown
`memory_dump` 证据门示例（内存内容验证 + 快照留档）：
```powershell
evidence_check = @(
    @{ type = 'memory_dump'; label = 'DMA 缓冲区'
       region = @(
           @{ start = '0x24000000'; length = 0x1000; width = 32
              expect = @( @{ offset = 0x0000; value = 0xDEADBEEF } )   # 区域首字 == 0xDEADBEEF
           }
           @{ start = '0x42000000'; length = 0x100 }   # 纯留档，不参与判定
       )
    }
)
```
```
然后在这段 ``` 结束之后、`:98` 的正文之前插入说明文字（普通段落，不用代码块）：

```markdown
- 每轮无条件把 region dump 成 `logs\iteration-<n>\memory-<label>.bin`（多 region 为 `memory-<label>-<n>.bin`），
  记录 SHA256 指纹进 `iteration.json`——判定失败也留档（故障现场）。
- **带 `expect` 的 region 参与判定**：全部断言通过该轮才算合格；不带 = 纯留档。
- 配了 `project.steady_state` 时在 gdb 停点确定性 dump；没配则用 ST-Link 读运行后现场。
```
```

> 实现时注意：`usage-guide.zh-CN.md` 里最终要出现**三个独立的 ``` 围栏块**——原本的 register_read
> 示例块、新增的 memory_dump 示例块、加上本说明不要用代码块包住。若最终文件里出现
> 四个反引号 `````` 嵌套，说明做错了。

- [ ] **Step 3: 校验 `.psd1` 可解析**

Run: `powershell -NoProfile -Command "Import-PowerShellDataFile 'config.example.psd1' | Out-Null; 'CONFIG_PARSE_OK'"`
Expected: `CONFIG_PARSE_OK`。

- [ ] **Step 4: 提交**

```bash
git add config.example.psd1 docs/usage-guide.zh-CN.md
git commit -m "docs: memory_dump evidence gate config example + usage guide"
```

---

### Task 7: 全量回归

**Files:**（无改动）

- [ ] **Step 1: 跑全部单测**

Run:
```bash
for f in test-config test-gates test-gdbscript test-loop test-loop-control test-memory-dump test-preflight test-gdbserver; do
  powershell -NoProfile -ExecutionPolicy Bypass -File "scripts/tests/$f.ps1" || echo "FAILED: $f"
done
```
Expected: 每个输出 `TEST_OK`，exit 0，无 `FAILED:` 行。

- [ ] **Step 2: 清理测试临时产物**

Run: `git status --porcelain`
Expected: 无未跟踪的 `tmp-*` 文件残留（tests 目录里若有临时文件删除）。

- [ ] **Step 3: 提交（如有遗留）**

```bash
git add -A
git commit -m "test: memory_dump full regression pass" || echo "nothing to commit"
```

---

## 自审（已做）

- **Spec 覆盖**：`memory_dump` 配置/校验（Task 3）、两条读取路径（Task 4 gdb / Task 5 ST-Link）、每 region 一个 `.bin` + SHA256 指纹（Task 5）、per-region expect 判定（Task 5）、无条件 dump + post-mortem（Task 5 落盘逻辑）、`useSteadyState` 含 dump gate 修复（Task 5 3a）、gdb 路径双引号 + 正斜杠（Task 4）、ST-Link Count ceil + 截断（Task 5 内 `ConvertTo-Stm32BinaryDump` 的 Length 语义）、`timeout_sec` 门级字段（Task 3 校验 + Task 5 透传）、文档（Task 6）。全部有任务对应。
- **类型一致性**：`ConvertTo-HexValue` 用于所有十六进制 config 值；`New-MemoryDumpFilePath` 签名 `(Dir, Gate, RegionIndex, RegionCount)` 在 Task 3/4/5 三处调用一致；`Test-MemoryExpectGate -Bytes -Expect` 在 Task 2/5 一致；`Test-SteadyStateEnabled -SteadyState -RegisterGateCount -MemoryDumpGateCount` 在 Task 3/5 一致。
- **回归风险**：`New-GdbLoadScript` 新增可选参数向后兼容（现有调用位置参数/命名参数均不受影响，test-config/test-gdbscript 覆盖）；`Export-ModuleMember` 每 Task 累积追加。
