# stm32-debug-loop 实现计划

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** 构建通用 STM32 自主调试循环工具 `stm32-debug-loop`——config 驱动，任何 ST-Link + GDB server 的 STM32 板都能跑"检查 BOOT → 编译 → GDB server → gdb load/run → 串口正则判定 → 复位 → 循环"，每阶段收集可核验证据。

**Architecture:** 单文件夹自包含。PowerShell 模块 `lib/debug-loop.psm1` 提供 config 解析/校验/工具定位/gdb 脚本生成；`gdb_server.ps1` 管理 ST-LINK_gdbserver 后台起停与就绪探测；`run_debug_loop.ps1` 驱动循环并逐轮产出 `logs/iteration-<n>/` 证据目录。复用（vendored）`serial_capture.ps1` / `stlink_debug.ps1` / `debug_session.ps1`。全部命令支持 `-DryRun`。

**Tech Stack:** Windows PowerShell 5.1+/7、ST-LINK_gdbserver（v7.x）、STM32_Programmer_CLI（`-cp`）、arm-none-eabi-gdb、CubeIDE headless build（可选）、Apache-2.0。

**基础目录:** `C:\Users\17764\Desktop\stm32-debug-loop`（下文所有相对路径基于此）

---

## 任务分解

### Task 1: 工程脚手架 + git init + LICENSE + .gitignore

**Files:**
- Create: `LICENSE`、`.gitignore`、`logs/.gitkeep`、`README.md`（骨架）

- [ ] **Step 1: git init + 目录骨架**

```bash
cd "C:/Users/17764/Desktop/stm32-debug-loop"
git init
mkdir -p docs/specs docs/superpowers/plans scripts/lib scripts/tests profiles logs
```
注：`docs/specs` 已有设计文档；`docs/superpowers/plans` 已含本计划。

- [ ] **Step 2: 复制 Apache-2.0 LICENSE**

```bash
cp "C:/Users/17764/Desktop/contest2026_135_yongwangzhiqian-feat-bk7258-ap-smp/tools/windows-hardware-debug/LICENSE" LICENSE
```
Expected: `LICENSE` 文件生成（Apache-2.0 全文）。

- [ ] **Step 3: 写 .gitignore**

```gitignore
logs/*
!logs/.gitkeep
*.log
*.raw
*.pid
```
Expected: 证据/日志不进入 git。

- [ ] **Step 4: 写 README 骨架（后续 Task 9 补全）**

```markdown
# stm32-debug-loop

通用 STM32 自主调试循环工具（Apache-2.0）。任何 ST-Link + GDB server 的
STM32 板都可运行：检查 BOOT → 编译 → GDB server → gdb load/run → 串口正则判定
→ 复位 → 循环，每阶段收集可核验证据。

> 状态：开发中，详见 `docs/specs/2026-08-04-stm32-debug-loop-design.md`
```

- [ ] **Step 5: 提交**

```bash
cd "C:/Users/17764/Desktop/stm32-debug-loop"
git add -A
git -c user.name="stm32-debug-loop" -c user.email="dev@localhost" commit -m "chore: scaffold stm32-debug-loop (LICENSE, gitignore, README skeleton)"
```
Expected: commit 成功，`git log --oneline` 显示 1 条。

---

### Task 2: vendor 基础脚本 + 出处声明

**Files:**
- Create: `scripts/serial_capture.ps1`、`scripts/stlink_debug.ps1`、`scripts/debug_session.ps1`、`scripts/README-vendored.md`

- [ ] **Step 1: 复制脚本**

```bash
SRC="C:/Users/17764/Desktop/contest2026_135_yongwangzhiqian-feat-bk7258-ap-smp/tools/windows-hardware-debug/scripts"
cp "$SRC/serial_capture.ps1" "$SRC/stlink_debug.ps1" "$SRC/debug_session.ps1" scripts/
ls -la scripts/
```
Expected: 3 个文件原样复制（保留 SPDX Apache-2.0 头）。

- [ ] **Step 2: 写 vendored 出处声明**

`scripts/README-vendored.md`：
```markdown
# Vendored scripts

以下脚本原样复制自 `tools/windows-hardware-debug/scripts/`（Apache-2.0）：
- `serial_capture.ps1` — 串口原始字节采集（serial.raw / serial.json）
- `stlink_debug.ps1` — ST-Link 只读诊断 + 复位（-DryRun / -AllowTargetControl）
- `debug_session.ps1` — 复位同步串口采集（ExpectedRegex/FailRegex）

保持与上游一致，不在此修改；如上游更新，整文件替换。
```

- [ ] **Step 3: 冒烟测试（无硬件）**

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File scripts/stlink_debug.ps1 -Action ReadMemory -Address 0x20000000 -Count 4 -Width 32 -DryRun
powershell -NoProfile -ExecutionPolicy Bypass -File scripts/serial_capture.ps1 -ListPorts
```
Expected: 第一条输出 `STLINK_DRY_RUN command_line='-c port=SWD mode=HOTPLUG freq=1000 -r32 0x20000000 4'`；第二条列出当前 COM 口（可能为空，不算失败）。

- [ ] **Step 4: 提交**

```bash
git add scripts/
git -c user.name="stm32-debug-loop" -c user.email="dev@localhost" commit -m "feat: vendor serial_capture/stlink_debug/debug_session from windows-hardware-debug"
```

---

### Task 3: config 模块 `lib/debug-loop.psm1` + 测试

**Files:**
- Create: `scripts/lib/debug-loop.psm1`
- Test: `scripts/tests/test-config.ps1`、`scripts/tests/_test-common.ps1`

- [ ] **Step 1: 写失败测试**

`scripts/tests/_test-common.ps1`：
```powershell
$script:failures = 0
function Assert-True([bool]$cond, [string]$msg) { if (-not $cond) { Write-Host "FAIL: $msg"; $script:failures++ } }
function Assert-Contains([string]$haystack, [string]$needle, [string]$msg) {
    if ($null -eq $haystack -or $haystack -notmatch [regex]::Escape($needle)) {
        Write-Host "FAIL: $msg (missing '$needle')"; $script:failures++ }
}
function Complete-Test([string]$name) {
    if ($script:failures -gt 0) { Write-Host "$name TEST_FAILED ($($script:failures) failures)"; exit 1 }
    Write-Host "$name TEST_OK"; exit 0
}
```

`scripts/tests/test-config.ps1`：
```powershell
# SPDX-License-Identifier: Apache-2.0
. "$PSScriptRoot/_test-common.ps1"
Import-Module (Join-Path $PSScriptRoot '..\lib\debug-loop.psm1') -Force

# 临时 config
$tmp = Join-Path $PSScriptRoot 'tmp-config.psd1'
@'
@{
    target = @{ device='T'; apid=1; gdb_port=61234; serial='' }
    cube_programmer = 'C:\ST\bin'
    project = @{ elf='E:\a.elf'; vector_table_address='0x34000400' }
    judgment = @{ expected_regex=''; fail_regex='HardFault'; capture_sec=15 }
    reset = @{ method='stlink_hard_reset' }
}
'@ | Set-Content -LiteralPath $tmp -Encoding UTF8

$cfg = Read-BoardConfig $tmp
Assert-True ($cfg.project.vector_table_address -eq '0x34000400') 'config parse vector_table_address'
$errs = Test-BoardConfig $cfg
Assert-True ($errs.Count -eq 0) "valid config has no errors: $($errs -join ';')"

$bad = @{ target=@{} }
$errs2 = Test-BoardConfig $bad
Assert-True ($errs2.Count -gt 0) 'invalid config reports errors'

Remove-Item -LiteralPath $tmp -Force
Complete-Test 'TEST-CONFIG'
```

- [ ] **Step 2: 运行确认失败**

Run: `powershell -NoProfile -ExecutionPolicy Bypass -File scripts/tests/test-config.ps1`
Expected: FAIL（模块不存在，Import-Module 报错）。

- [ ] **Step 3: 实现模块**

`scripts/lib/debug-loop.psm1`：
```powershell
# SPDX-License-Identifier: Apache-2.0
Set-StrictMode -Version 2.0

function Read-BoardConfig {
    [CmdletBinding()]
    param([Parameter(Mandatory=$true)][string]$Path)
    if (-not (Test-Path -LiteralPath $Path)) { throw "Config not found: $Path" }
    return (Import-PowerShellDataFile -LiteralPath $Path)
}

function Test-BoardConfig {
    [CmdletBinding()]
    param([Parameter(Mandatory=$true)][hashtable]$Config)
    $errors = [System.Collections.Generic.List[string]]::new()
    if (-not $Config.ContainsKey('target')) { $errors.Add('missing [target]') }
    else {
        if (-not $Config.target.ContainsKey('apid')) { $errors.Add('missing target.apid') }
        if (-not $Config.target.ContainsKey('gdb_port')) { $errors.Add('missing target.gdb_port') }
    }
    if (-not $Config.ContainsKey('cube_programmer')) { $errors.Add('missing cube_programmer') }
    if (-not $Config.ContainsKey('project')) { $errors.Add('missing [project]') }
    else {
        if (-not $Config.project.ContainsKey('elf')) { $errors.Add('missing project.elf') }
        if (-not $Config.project.ContainsKey('vector_table_address')) { $errors.Add('missing project.vector_table_address') }
    }
    if (-not $Config.ContainsKey('judgment')) { $errors.Add('missing [judgment]') }
    return $errors
}

function Resolve-GdbServerExe {
    [CmdletBinding()]
    param([hashtable]$Config)
    if ($Config.ContainsKey('gdb_server_exe') -and (Test-Path -LiteralPath $Config.gdb_server_exe)) {
        return $Config.gdb_server_exe
    }
    foreach ($root in @('C:\ST', 'C:\Program Files\STMicroelectronics')) {
        if (Test-Path -LiteralPath $root) {
            $hit = Get-ChildItem -Path $root -Recurse -Filter 'ST-LINK_gdbserver.exe' -ErrorAction SilentlyContinue |
                Select-Object -First 1
            if ($null -ne $hit) { return $hit.FullName }
        }
    }
    throw 'ST-LINK_gdbserver.exe not found. Set gdb_server_exe in config or install STM32CubeIDE.'
}

function Resolve-GdbExe {
    [CmdletBinding()]
    param([hashtable]$Config)
    if ($Config.ContainsKey('gdb_exe') -and (Test-Path -LiteralPath $Config.gdb_exe)) {
        return $Config.gdb_exe
    }
    $candidates = @(
        'C:\Program Files (x86)\GNU Arm Embedded Toolchain\10 2021.10\bin\arm-none-eabi-gdb.exe',
        'C:\Program Files\GNU Arm Embedded Toolchain\10 2021.10\bin\arm-none-eabi-gdb.exe'
    )
    foreach ($c in $candidates) {
        if (Test-Path -LiteralPath $c) { return $c }
    }
    throw 'arm-none-eabi-gdb.exe not found. Set gdb_exe in config.'
}

function New-GdbLoadScript {
    [CmdletBinding()]
    param(
        [hashtable]$Config,
        [Parameter(Mandatory=$true)][string]$TemplatePath,
        [Parameter(Mandatory=$true)][string]$OutputPath
    )
    $template = Get-Content -Raw -LiteralPath $TemplatePath
    $script = $template.
        Replace('{{ELF}}', $Config.project.elf).
        Replace('{{PORT}}', [string]$Config.target.gdb_port).
        Replace('{{VECTOR}}', $Config.project.vector_table_address)
    Set-Content -LiteralPath $OutputPath -Value $script -Encoding UTF8
    return $OutputPath
}

function Invoke-GdbLoad {
    [CmdletBinding()]
    param(
        [hashtable]$Config,
        [Parameter(Mandatory=$true)][string]$ScriptPath,
        [Parameter(Mandatory=$true)][string]$LogPath
    )
    $gdb = Resolve-GdbExe $Config
    $output = & $gdb -batch -x $ScriptPath 2>&1
    $text = $output -join "`n"
    Set-Content -LiteralPath $LogPath -Value $text -Encoding UTF8
    return $text
}

Export-ModuleMember -Function Read-BoardConfig, Test-BoardConfig, Resolve-GdbServerExe, Resolve-GdbExe, New-GdbLoadScript, Invoke-GdbLoad
```

- [ ] **Step 4: 运行确认通过**

Run: `powershell -NoProfile -ExecutionPolicy Bypass -File scripts/tests/test-config.ps1`
Expected: `TEST-CONFIG TEST_OK`

- [ ] **Step 5: 提交**

```bash
git add scripts/lib scripts/tests
git -c user.name="stm32-debug-loop" -c user.email="dev@localhost" commit -m "feat: debug-loop config module (read/validate/resolve/gdb-script) + tests"
```

---

### Task 4: config 模板 + 参考 profile

**Files:**
- Create: `config.example.psd1`、`profiles/atk-cnn647b.config.psd1`

- [ ] **Step 1: 写 config 模板（带全字段注释）**

`config.example.psd1`：
```powershell
# stm32-debug-loop 板级配置模板 —— 复制为你的板子 profile 并填真实值
@{
    target = @{
        device    = 'STM32N647'                 # 仅作标识
        core      = 'cortex-m55'
        apid      = 1                            # GDB server -m：access_port_id
        interface = 'SWD'                        # -d 固定 SWD
        gdb_port  = 61234
        serial    = ''                           # ST-LINK SN；单探头可留空
    }
    cube_programmer = 'C:\ST\...\tools\bin'      # STM32_Programmer_CLI 所在目录（server -cp）
    gdb_server_exe  = ''                         # 留空自动搜 C:\ST 下的 ST-LINK_gdbserver.exe
    gdb_exe         = ''                         # 留空用 GNU Arm Embedded Toolchain 默认路径
    external_loader = ''                         # 外部 NOR flash 才需要；SRAM Debug 构建留空

    serial = @{
        console_port = ''                        # 如 COM11；空 = 视觉兜底（无自动判定）
        baud         = 115200
    }

    project = @{
        elf                  = 'C:\path\to\app.elf'
        vector_table_address = '0x00000000'      # .isr_vector 实际 LMA（N6 Debug 是段基址+0x400）
        build_cmd            = ''                # 可选：headless 编译命令；空 = 不编译
    }

    judgment = @{
        expected_regex = 'boot complete|main'    # 命中=通过；空 = 只看 fail_regex
        fail_regex     = 'HardFault|ASSERT'
        capture_sec    = 15
    }

    reset = @{
        method = 'stlink_hard_reset'             # stlink_hard_reset | server_reset | none
    }
}
```

- [ ] **Step 2: 写参考 profile**

`profiles/atk-cnn647b.config.psd1`（注意单引号内保留反斜杠路径）：
```powershell
@{
    target = @{
        device    = 'STM32N647'
        core      = 'cortex-m55'
        apid      = 1
        interface = 'SWD'
        gdb_port  = 61234
        serial    = '52FF65067180544931500287'
    }
    cube_programmer = 'C:\ST\STM32CubeIDE_2.1.1\STM32CubeIDE\plugins\com.st.stm32cube.ide.mcu.externaltools.cubeprogrammer.win32_2.2.400.202601091506\tools\bin'
    gdb_server_exe  = 'C:\ST\STM32CubeIDE_2.1.1\STM32CubeIDE\plugins\com.st.stm32cube.ide.mcu.externaltools.stlink-gdb-server.win32_2.2.400.202601091506\tools\bin\ST-LINK_gdbserver.exe'
    gdb_exe         = 'C:\Program Files (x86)\GNU Arm Embedded Toolchain\10 2021.10\bin\arm-none-eabi-gdb.exe'
    external_loader = 'C:\Users\17764\Desktop\xmm\Software_Package\External_Loader\MX25UM25645G_ATK-CNN647B\Binary\MX25UM25645G_ATK-CNN647B_ExtMemLoader.stldr'

    serial = @{
        console_port = ''
        baud         = 115200
    }

    project = @{
        elf                  = 'C:\Users\17764\Desktop\xmm\Software_Package\Projects\01_LED\STM32CubeIDE\Appli\Debug\01_LED_Appli.elf'
        vector_table_address = '0x34000400'
        build_cmd            = 'C:\ST\STM32CubeIDE_2.1.1\STM32CubeIDE\stm32cubeidec.exe --launcher.suppressErrors -nosplash -application org.eclipse.cdt.managedbuilder.core.headlessbuild -data C:\Users\17764\STM32CubeIDE\workspace_01led_build -import C:\Users\17764\Desktop\xmm\Software_Package\Projects\01_LED\STM32CubeIDE -import C:\Users\17764\Desktop\xmm\Software_Package\Projects\01_LED\STM32CubeIDE\Appli -cleanBuild 01_LED_Appli/Debug'
    }

    judgment = @{
        expected_regex = ''                      # 01_LED 纯点灯无串口输出 → 视觉兜底
        fail_regex     = 'HardFault|ASSERT'
        capture_sec    = 15
    }

    reset = @{
        method = 'stlink_hard_reset'
    }
}
```

- [ ] **Step 3: 校验两个 config 都能解析且通过校验**

```powershell
powershell -NoProfile -Command "Import-Module 'C:\Users\17764\Desktop\stm32-debug-loop\scripts\lib\debug-loop.psm1' -Force; $c=Read-BoardConfig 'C:\Users\17764\Desktop\stm32-debug-loop\profiles\atk-cnn647b.config.psd1'; $e=Test-BoardConfig $c; if($e.Count){$e}else{'PROFILE_OK'}"
```
Expected: `PROFILE_OK`

- [ ] **Step 4: 提交**

```bash
git add config.example.psd1 profiles/
git -c user.name="stm32-debug-loop" -c user.email="dev@localhost" commit -m "feat: config template + atk-cnn647b reference profile"
```

---

### Task 5: `gdb_server.ps1`（后台起/停/就绪）+ DryRun 测试

**Files:**
- Create: `scripts/gdb_server.ps1`
- Test: `scripts/tests/test-gdbserver.ps1`

- [ ] **Step 1: 写失败测试**

`scripts/tests/test-gdbserver.ps1`：
```powershell
# SPDX-License-Identifier: Apache-2.0
. "$PSScriptRoot/_test-common.ps1"
$profile = Join-Path $PSScriptRoot '..\..\profiles\atk-cnn647b.config.psd1'
$out = & powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $PSScriptRoot '..\gdb_server.ps1') `
    -Config $profile -DryRun -LogFile "$PSScriptRoot\tmp-gdb.log"
$outText = $out -join "`n"
Assert-Contains $outText 'GDBSERVER_DRY_RUN' 'dry run marker'
Assert-Contains $outText '-p 61234' 'port arg'
Assert-Contains $outText '-d -k -m 1' 'swd + under-reset + apid args'
Assert-Contains $outText '-cp "' 'cubeprogrammer arg'
Complete-Test 'TEST-GDBSERVER'
```

- [ ] **Step 2: 运行确认失败**

Run: `powershell -NoProfile -ExecutionPolicy Bypass -File scripts/tests/test-gdbserver.ps1`
Expected: FAIL（gdb_server.ps1 不存在）。

- [ ] **Step 3: 实现**

`scripts/gdb_server.ps1`：
```powershell
# SPDX-License-Identifier: Apache-2.0
<#
.SYNOPSIS
Start or stop the ST-LINK GDB server for a board config, waiting for readiness.
.DESCRIPTION
Action Start launches ST-LINK_gdbserver.exe in the background and polls the log
until "ST-LINK device initialization OK". Action Stop kills the tracked PID.
.DRYRUN
-DryRun prints the exact command line without touching hardware.
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory=$true)][string]$Config,
    [ValidateSet('Start','Stop')][string]$Action = 'Start',
    [switch]$DryRun,
    [string]$LogFile,
    [int]$ReadyTimeoutSec = 30,
    [string]$StateFile = 'logs/gdbserver.pid'
)
Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'

Import-Module (Join-Path $PSScriptRoot 'lib\debug-loop.psm1') -Force
$cfg = Read-BoardConfig $Config
$errors = Test-BoardConfig $cfg
if ($errors.Count -gt 0) { throw "Config invalid: $($errors -join '; ')" }

if ($Action -eq 'Stop') {
    if (Test-Path -LiteralPath $StateFile) {
        $pidStr = (Get-Content -LiteralPath $StateFile).Trim()
        if ($pidStr -match '^\d+$') { Stop-Process -Id ([int]$pidStr) -Force -ErrorAction SilentlyContinue }
        Remove-Item -LiteralPath $StateFile -Force
        Write-Output "GDBSERVER_STOPPED pid=$pidStr"
    } else { Write-Output 'GDBSERVER_NOT_RUNNING' }
    exit 0
}

$serverExe = Resolve-GdbServerExe $cfg
$cmd = "-p $($cfg.target.gdb_port) -d -k -m $($cfg.target.apid)"
if (-not [string]::IsNullOrWhiteSpace($cfg.target.serial)) { $cmd += " -i $($cfg.target.serial)" }
if (-not [string]::IsNullOrWhiteSpace($cfg.external_loader)) { $cmd += " -el `"$($cfg.external_loader)`"" }
$cmd += " -cp `"$($cfg.cube_programmer)`""
if (-not $LogFile) { $LogFile = Join-Path $PSScriptRoot '..\logs\gdb-server.log' }
$cmd += " -f `"$LogFile`" -v -l 31"

if ($DryRun) {
    Write-Output "GDBSERVER_DRY_RUN exe='$serverExe' args='$cmd'"
    exit 0
}

New-Item -ItemType Directory -Force -Path (Split-Path $LogFile -Parent) | Out-Null
$proc = Start-Process -FilePath $serverExe -ArgumentList $cmd -PassThru -WindowStyle Hidden
Set-Content -LiteralPath $StateFile -Value $proc.Id -Encoding UTF8

$deadline = [DateTime]::UtcNow.AddSeconds($ReadyTimeoutSec)
$ready = $false
while ([DateTime]::UtcNow -lt $deadline) {
    Start-Sleep -Milliseconds 500
    if ($proc.HasExited) { break }
    if (Test-Path -LiteralPath $LogFile) {
        $content = Get-Content -Raw -LiteralPath $LogFile -ErrorAction SilentlyContinue
        if ($content -match 'ST-LINK device initialization OK') { $ready = $true; break }
        if ($content -match 'No device found on target') {
            Write-Output "GDBSERVER_FAILED pid=$($proc.Id) log=$LogFile"
            Stop-Process -Id $proc.Id -Force -ErrorAction SilentlyContinue
            exit 1
        }
    }
}
if (-not $ready) {
    Write-Output "GDBSERVER_TIMEOUT pid=$($proc.Id) log=$LogFile"
    Stop-Process -Id $proc.Id -Force -ErrorAction SilentlyContinue
    exit 1
}
Write-Output "GDBSERVER_READY pid=$($proc.Id) log=$LogFile"
exit 0
```

- [ ] **Step 4: 运行确认通过**

Run: `powershell -NoProfile -ExecutionPolicy Bypass -File scripts/tests/test-gdbserver.ps1`
Expected: `TEST-GDBSERVER TEST_OK`

- [ ] **Step 5: 提交**

```bash
git add scripts/gdb_server.ps1 scripts/tests/test-gdbserver.ps1
git -c user.name="stm32-debug-loop" -c user.email="dev@localhost" commit -m "feat: gdb_server.ps1 start/stop/ready + dry-run test"
```

---

### Task 6: `gdb_load.gdb.tmpl` + 生成/执行函数测试

**Files:**
- Create: `scripts/gdb_load.gdb.tmpl`
- Test: `scripts/tests/test-gdbscript.ps1`

- [ ] **Step 1: 写模板**

`scripts/gdb_load.gdb.tmpl`：
```
set pagination off
set confirm off
file "{{ELF}}"
target remote localhost:{{PORT}}
load
break main
set $sp = *(unsigned int*){{VECTOR}}
set $pc = *(unsigned int*)({{VECTOR}}+4)
continue
```

- [ ] **Step 2: 写失败测试**

`scripts/tests/test-gdbscript.ps1`：
```powershell
# SPDX-License-Identifier: Apache-2.0
. "$PSScriptRoot/_test-common.ps1"
Import-Module (Join-Path $PSScriptRoot '..\lib\debug-loop.psm1') -Force
$profile = Join-Path $PSScriptRoot '..\..\profiles\atk-cnn647b.config.psd1'
$cfg = Read-BoardConfig $profile
$out = Join-Path $PSScriptRoot 'tmp-load.gdb'
New-GdbLoadScript -Config $cfg -TemplatePath (Join-Path $PSScriptRoot '..\gdb_load.gdb.tmpl') -OutputPath $out
$text = Get-Content -Raw -LiteralPath $out
Assert-Contains $text '01_LED_Appli.elf' 'elf path substituted'
Assert-Contains $text 'localhost:61234' 'port substituted'
Assert-Contains $text '0x34000400' 'vector base substituted'
Assert-Contains $text '(0x34000400+4)' 'vector+4 expression'
Remove-Item -LiteralPath $out -Force
Complete-Test 'TEST-GDBSCRIPT'
```

- [ ] **Step 3: 运行确认失败**

Run: `powershell -NoProfile -ExecutionPolicy Bypass -File scripts/tests/test-gdbscript.ps1`
Expected: FAIL（模板文件缺失）。

- [ ] **Step 4: 提交**

```bash
git add scripts/gdb_load.gdb.tmpl scripts/tests/test-gdbscript.ps1
git -c user.name="stm32-debug-loop" -c user.email="dev@localhost" commit -m "feat: gdb load template + generator test"
```

---

### Task 7: `run_debug_loop.ps1` 循环驱动 + DryRun 测试

**Files:**
- Create: `scripts/run_debug_loop.ps1`
- Test: `scripts/tests/test-loop.ps1`

- [ ] **Step 1: 写失败测试**

`scripts/tests/test-loop.ps1`：
```powershell
# SPDX-License-Identifier: Apache-2.0
. "$PSScriptRoot/_test-common.ps1"
$profile = Join-Path $PSScriptRoot '..\..\profiles\atk-cnn647b.config.psd1'
$out = & powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $PSScriptRoot '..\run_debug_loop.ps1') `
    -Config $profile -Iterations 2 -DryRun -OutputDir "$PSScriptRoot\tmp-loop"
$outText = $out -join "`n"
Assert-Contains $outText 'ITER 1 DRY_RUN' 'iter 1 marker'
Assert-Contains $outText 'ITER 2 DRY_RUN' 'iter 2 marker'
Complete-Test 'TEST-LOOP'
```

- [ ] **Step 2: 运行确认失败**

Run: `powershell -NoProfile -ExecutionPolicy Bypass -File scripts/tests/test-loop.ps1`
Expected: FAIL（run_debug_loop.ps1 不存在）。

- [ ] **Step 3: 实现**

`scripts/run_debug_loop.ps1`：
```powershell
# SPDX-License-Identifier: Apache-2.0
<#
.SYNOPSIS
Drive the STM32 debug loop: build -> gdb server -> load/run -> serial judge -> reset.
.DESCRIPTION
Each iteration writes an isolated evidence directory logs/iteration-<n>/ with
build.log, gdb-server.log, gdb-load.log, serial.raw/.txt, iteration.json, reset.log.
Use -DryRun to validate the flow without touching hardware.
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory=$true)][string]$Config,
    [int]$Iterations = 1,
    [switch]$Build,
    [switch]$DryRun,
    [string]$OutputDir = 'logs',
    [string]$ResetMethod = ''
)
Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'

Import-Module (Join-Path $PSScriptRoot 'lib\debug-loop.psm1') -Force
$cfg = Read-BoardConfig $Config
$errors = Test-BoardConfig $cfg
if ($errors.Count -gt 0) { throw "Config invalid: $($errors -join '; ')" }
if (-not $ResetMethod) { $ResetMethod = $cfg.reset.method }
$gdbTmpl = Join-Path $PSScriptRoot 'gdb_load.gdb.tmpl'

for ($i = 1; $i -le $Iterations; $i++) {
    $iterDir = Join-Path $OutputDir ("iteration-{0}" -f $i)
    New-Item -ItemType Directory -Force -Path $iterDir | Out-Null

    # 1) build (optional)
    $build = 'skipped'
    if ($Build -and $cfg.project.build_cmd) {
        $buildLog = Join-Path $iterDir 'build.log'
        $buildOut = Invoke-Expression $cfg.project.build_cmd 2>&1
        $buildOut | Set-Content -LiteralPath $buildLog -Encoding UTF8
        $build = 'done'
        if (($buildOut -join "`n") -match '(?i)error') { $build = "failed (see $buildLog)" }
    }

    if ($DryRun) {
        Write-Output "ITER $i DRY_RUN build=$build reset=$ResetMethod out=$iterDir"
        continue
    }

    # 2) gdb server
    $serverLog = Join-Path $iterDir 'gdb-server.log'
    $serverState = Join-Path $iterDir 'gdbserver.pid'
    & (Join-Path $PSScriptRoot 'gdb_server.ps1') -Config $Config -LogFile $serverLog -StateFile $serverState
    if ($LASTEXITCODE -ne 0) {
        Write-Output "ITER $i ERROR gdb-server failed (see $serverLog)"
        continue
    }

    # 3) gdb load + run
    $gdbScript = Join-Path $iterDir 'gdb_load.gdb'
    $gdbLog = Join-Path $iterDir 'gdb-load.log'
    New-GdbLoadScript -Config $cfg -TemplatePath $gdbTmpl -OutputPath $gdbScript | Out-Null
    $gdbOut = Invoke-GdbLoad -Config $cfg -ScriptPath $gdbScript -LogPath $gdbLog
    if ($gdbOut -match 'Breakpoint 1, main') { $load = 'main-hit' }
    elseif ($gdbOut -match 'Remote communication error|Target disconnected') { $load = 'disconnected' }
    else { $load = 'loaded-unknown' }
    Write-Output "ITER $i load=$load"

    # 4) serial capture + judge
    $judge = [ordered]@{ status = 'visual-fallback'; reason = 'no console_port configured' }
    if ($cfg.serial.console_port) {
        $rawFile = Join-Path $iterDir 'serial.raw'
        $summary = Join-Path $iterDir 'serial.json'
        & (Join-Path $PSScriptRoot 'serial_capture.ps1') -Port $cfg.serial.console_port `
            -Baud $cfg.serial.baud -DurationSec $cfg.judgment.capture_sec `
            -OutputFile $rawFile -SummaryFile $summary 2>&1 | Out-Null
        $bytes = [IO.File]::ReadAllBytes($rawFile)
        $text = [Text.Encoding]::UTF8.GetString($bytes)
        [IO.File]::WriteAllText((Join-Path $iterDir 'serial.txt'), $text)
        $expected = $cfg.judgment.expected_regex
        $fail = $cfg.judgment.fail_regex
        if ($expected -and $text -notmatch $expected) { $judge.status='fail'; $judge.reason="expected '$expected' not matched" }
        elseif ($fail -and $text -match $fail) { $judge.status='fail'; $judge.reason="fail regex '$fail' matched" }
        else { $judge.status='pass'; $judge.reason='regex check passed' }
    }
    Write-Output "ITER $i judge=$($judge.status)"

    # 5) reset
    switch ($ResetMethod) {
        'stlink_hard_reset' {
            & (Join-Path $PSScriptRoot 'stlink_debug.ps1') -Action Reset -ResetType 2 -AllowTargetControl `
                -OutputLog (Join-Path $iterDir 'reset.log') | Out-Null
            $reset = 'stlink_hard_reset'
        }
        'none' { $reset = 'none' }
        default { $reset = "unsupported:$ResetMethod" }
    }

    # 6) iteration.json
    & (Join-Path $PSScriptRoot 'gdb_server.ps1') -Config $Config -Action Stop -StateFile $serverState | Out-Null
    $iteration = [ordered]@{
        iteration = $i
        build     = $build
        load      = $load
        judge     = $judge
        reset     = $reset
        evidence  = $iterDir
        status    = if ($judge.status -eq 'fail') { 'fail' } else { 'pass' }
    }
    ($iteration | ConvertTo-Json -Depth 4) | Set-Content -LiteralPath (Join-Path $iterDir 'iteration.json') -Encoding UTF8
    Write-Output "ITER $i status=$($iteration.status)"
}
Write-Output 'LOOP_DONE'
```

- [ ] **Step 4: 运行确认通过**

Run: `powershell -NoProfile -ExecutionPolicy Bypass -File scripts/tests/test-loop.ps1`
Expected: `TEST-LOOP TEST_OK`

- [ ] **Step 5: 提交**

```bash
git add scripts/run_debug_loop.ps1 scripts/tests/test-loop.ps1
git -c user.name="stm32-debug-loop" -c user.email="dev@localhost" commit -m "feat: run_debug_loop driver with per-iteration evidence + dry-run test"
```

---

### Task 8: 板子 SOP 文档（含调试阶段证据收集规范）

**Files:**
- Create: `docs/stm32n6-n647-sop.zh-CN.md`

- [ ] **Step 1: 写 SOP**

`docs/stm32n6-n647-sop.zh-CN.md`：
```markdown
# ATK-CNN647B / STM32N647 板子 SOP

## 1. BOOT 状态判断（N647 铁律）

| BOOT1 | BOOT0 | 模式 | 允许的动作 |
|---|---|---|---|
| 1 | 0 | 下载模式（ROM bootloader） | 烧录 / 复位 / ST-Link 调试 **必须在此模式** |
| 0 | 任意 | 运行模式（启动外部 flash app） | 只能跑 app；ST-Link 复位/调试被 TrustZone 卡 |

运行模式下的典型失败：
- ST-Link HOTPLUG：`Cannot connect to access port 0`
- 软件复位 `-rst`：`Unable to run MCU! Error code: 32`
- 硬件复位 `-hardRst`：可能偶尔能通

**操作顺序**：烧录/调试前先把板子切到 BOOT1=1/BOOT0=0；跑 app 再切回 BOOT1=0 并复位。

## 2. 接线与工具

- ST-Link SWD（SN 52FF65067180544931500287，FW V2J47S7），电压 3.28V 正常。
- 串口 console：USB-UART 接 COM 口（未接时 `serial_capture -ListPorts` 为空）。
- GDB server 依赖 CubeIDE 内置 CubeProgrammer（`-cp`），及 ST-LINK_gdbserver.exe（v7.x）。

## 3. 镜像与地址

- 量产 app：外部 NOR flash MX25UM25645G @**0x7010xxxx**（XIP），烧录必须带外部 loader
  `MX25UM25645G_ATK-CNN647B_ExtMemLoader.stldr`。
- Debug 构建：链接到内部 SRAM **0x34000000**，向量表实际 LMA **0x34000400**（0x400 偏移）。
- 符号：`_estack`=0x34200000、`Reset_Handler`=0x34000de4、`main`=0x340007e4（用 ELF 符号解析，不硬编码）。

## 4. 调试阶段：数据与证据收集（强制）

每一轮迭代在 `logs/iteration-<n>/` 收集：

| 阶段 | 证据 | 判定要点 |
|---|---|---|
| 编译 | build.log + elf 哈希 | 0 error |
| server | gdb-server.log | 必须含 `ST-LINK device initialization OK` |
| 烧录/运行 | gdb-load.log | `Breakpoint 1, main` = 加载+启动成功 |
| 串口 | serial.raw（原始，不可改）+ serial.txt | expected/fail 正则 |
| 复位 | reset.log | 复位命令输出 |

规则：`serial.raw` 不可改写；空日志默认失败；`passed` 只代表配置的检查通过；
`completed_unverified` 不得写成成功；失败不用破坏性手段探测。

## 5. 已知坑

1. **向量表偏移 0x400**：从段基址 0x34000000 读会把 SP/PC 设成 0 → CPU LOCKUP → gdb `Remote communication error`。
2. **CLI 烧外部 flash 不能加 `freq=`**：加 `freq=1000` 会 `Error: failed to erase memory`；用默认 SWD 频率。
3. **GDB server 无持久模式**：gdb 断开即退出，每次会话需重启。
4. **server 连不上**：先查 BOOT 状态（下载模式）和 TrustZone 锁定。
```

- [ ] **Step 2: 提交**

```bash
git add docs/stm32n6-n647-sop.zh-CN.md
git -c user.name="stm32-debug-loop" -c user.email="dev@localhost" commit -m "docs: ATK-CNN647B board SOP with evidence-collection rules"
```

---

### Task 9: AI 操作规范 + 上下文压缩/防跑偏

**Files:**
- Create: `docs/ai-agent-sop.zh-CN.md`

- [ ] **Step 1: 写 AI 操作规范**

`docs/ai-agent-sop.zh-CN.md`：
````markdown
# stm32-debug-loop AI 操作规范（Claude / Codex）

约束 AI 自主驱动本工具时的行为，防止上下文压缩导致状态丢失、闭环调试跑偏。

## 1. 证据即状态
- AI 不以对话记忆为准。每次动作前重读 `logs/iteration-<n>/iteration.json`、`serial.raw` 和本文档。
- `iteration.json` 是上一轮的唯一权威结论；`serial.raw` 是不可改写的原始证据。

## 2. 上下文压缩/交接前的状态快照
任何会话压缩、切换、交接前，必须在 `logs/handoff.md` 写一段快照：
```text
板子/BOOT/工具: <profile 名> | <下载/运行模式> | <工具版本>
配置: <config 绝对路径>
进度: 第 N 轮 pass/fail（附 iteration.json 路径）
下一步: <明确动作，如 "重跑第 4 轮，检查 gdb-load.log">
假设/风险: <当前假设或已踩的坑>
```
压缩恢复后：先读 `logs/handoff.md` 与最新 `iteration.json`，再动作。

## 3. 板级事实不靠记忆
BOOT1/BOOT0 状态表、0x400 向量表偏移、`freq` 擦除坑、server 无持久模式等，
一律以 `docs/stm32n6-n647-sop.zh-CN.md` 为准；禁止从旧会话记忆推断。

## 4. 防跑偏铁律
- 不修改 config 里的板级事实（向量表地址 / 串口 / loader / 正则）。
- 不扩大授权范围：flash/erase/任意 `-CliArgs` 需用户显式批准。
- 每个循环周期结束写一次状态快照到 `logs/handoff.md`。
- 失败回到证据，不猜；连续 3 次失败停止并报告，不盲目重试。

## 5. 授权矩阵
| 类别 | 动作 | 处理 |
|---|---|---|
| 主机只读 | 列 COM、`-DryRun`、读证据日志 | 可直接执行 |
| 目标诊断 | load/run、串口采集、寄存器读 | 循环脚本范围内可执行 |
| 目标控制 | 复位（-hardRst） | config 声明方法内可执行 |
| 破坏性 | flash/erase/任意 CLI 参数 | 需用户显式批准 |
````

- [ ] **Step 2: 提交**

```bash
git add docs/ai-agent-sop.zh-CN.md
git -c user.name="stm32-debug-loop" -c user.email="dev@localhost" commit -m "docs: AI agent SOP with context-compression/anti-drift rules"
```

---

### Task 10: README 完整化

**Files:**
- Modify: `README.md`

- [ ] **Step 1: 写完整 README**

```markdown
# stm32-debug-loop

通用 STM32 自主调试循环工具（Apache-2.0）。任何 ST-Link + GDB server 的 STM32 板都能跑通：
**检查 BOOT → 编译 → GDB server → gdb load/run → 串口正则判定 → 复位 → 循环**，每阶段收集可核验证据。

## 快速开始

```powershell
# 1. 复制 config 模板并填写你的板子事实
Copy-Item config.example.psd1 myboard.config.psd1

# 2. 校验配置
powershell -NoProfile -ExecutionPolicy Bypass -File scripts/tests/test-config.ps1

# 3. Dry-run（不碰硬件，检查命令生成）
powershell -NoProfile -ExecutionPolicy Bypass -File scripts/run_debug_loop.ps1 -Config profiles/atk-cnn647b.config.psd1 -Iterations 2 -DryRun

# 4. 真机跑 3 轮
powershell -NoProfile -ExecutionPolicy Bypass -File scripts/run_debug_loop.ps1 -Config profiles/atk-cnn647b.config.psd1 -Iterations 3
```

## 适配你自己的 STM32 板

1. 复制 `config.example.psd1`，填：`target.apid`（多核板选 core）、`target.gdb_port`、
   `cube_programmer`、`project.elf`、`project.vector_table_address`（`.isr_vector` 的 LMA，
   可先用 `gdb load` 输出确认）、`serial.console_port`（无串口留空=视觉兜底）、
   `judgment.expected_regex/fail_regex`、`reset.method`。
2. 外部 flash 板型加 `external_loader` 路径；SRAM Debug 构建留空。
3. 用 `-DryRun` 校验，再上真机。

## 证据与输出

每轮 `logs/iteration-<n>/`：build.log / gdb-server.log / gdb-load.log / serial.raw /
serial.txt / session.json / iteration.json / reset.log。规则见 `docs/stm32n6-n647-sop.zh-CN.md`。

## Vendored 脚本

`serial_capture.ps1` / `stlink_debug.ps1` / `debug_session.ps1` 原样复制自
`tools/windows-hardware-debug`（Apache-2.0），见 `scripts/README-vendored.md`。

## 许可

Apache-2.0。详见 `LICENSE`。
```

- [ ] **Step 2: 提交**

```bash
git add README.md
git -c user.name="stm32-debug-loop" -c user.email="dev@localhost" commit -m "docs: full README with quickstart and board-adaptation guide"
```

---

### Task 11: 真机冒烟验证（ATK-CNN647B）

**Files:**
- 无新文件；验证产物写入 `logs/iteration-<n>/`

- [ ] **Step 1: 前置检查**

```bash
cd "C:/Users/17764/Desktop/stm32-debug-loop"
powershell -NoProfile -ExecutionPolicy Bypass -File scripts/serial_capture.ps1 -ListPorts   # 记录 COM 口
```
Expected: 列出当前 COM 口（若有串口则填入 profile 的 console_port 再做第 2 步）。

- [ ] **Step 2: 真机跑 2 轮**

```bash
powershell -NoProfile -ExecutionPolicy Bypass -File scripts/run_debug_loop.ps1 `
  -Config profiles/atk-cnn647b.config.psd1 -Iterations 2 -OutputDir logs
```
Expected 每轮输出：
- `gdb-server.log` 含 `ST-LINK device initialization OK`
- `gdb-load.log` 含 `Breakpoint 1, main`
- `iteration.json` status=pass（或 visual-fallback）
- 第二轮正常复位后重跑

- [ ] **Step 3: 核对证据完整性**

检查 `logs/iteration-1/` 含：gdb-server.log、gdb-load.log、gdb_load.gdb、iteration.json、
reset.log；每轮日志非空。

- [ ] **Step 4: 结果更新（如有偏差）**

若真机出现偏差（如向量表地址、server 就绪模式变化），回 Task 3-7 修正代码/测试并重新提交。

---

## 自审记录

- **Spec 覆盖**：§5 数据流 → Task 5/6/7；§6 证据收集 → Task 7 迭代证据目录 + Task 8 SOP §4；
  §4 配置 → Task 3/4；§7 测试 → Task 3-7 单测 + Task 11 真机；§8 板级事实 → Task 8 SOP；
  §10 AI 上下文压缩/防跑偏 → Task 9。
- **占位符**：所有代码步骤含完整代码；vendored 脚本为整文件复制命令。
- **类型一致性**：`Read-BoardConfig`/`Test-BoardConfig`/`New-GdbLoadScript`/`Invoke-GdbLoad`
  在 Task 3 定义，Task 5/6/7 调用签名一致。
