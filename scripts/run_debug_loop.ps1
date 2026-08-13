# SPDX-License-Identifier: Apache-2.0
<#
.SYNOPSIS
Drive the STM32 debug loop: build -> gdb server -> load/run -> serial judge -> reset.
.DESCRIPTION
Each iteration writes an isolated evidence directory logs/iteration-<n>/ with
build.log, gdb-server.log, gdb-load.log, serial.raw/.txt, iteration.json, reset.log.
Serial capture runs IN PARALLEL with the gdb run (the app must be running while
capturing). gdb runs under a timeout because the template's double-continue blocks.
Success is evidence-gated: a round is "qualified" only when judge=pass AND every
optional evidence_check gate passes (serial_regex and/or register_read over ST-Link).
loop.stop_when decides when the whole run succeeds (first_pass | consecutive_pass:N | iterations).
Use -DryRun to validate the flow without touching hardware.
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory=$true)][string]$Config,
    [int]$Iterations = 1,
    [switch]$Build,
    [switch]$DryRun,
    [string]$OutputDir = 'logs',
    [string]$ResetMethod = '',
    [string]$ConsolePort = '',          # 覆盖 config 的串口（COM 口不固定，使用者每次告知）
    [int]$Baud = 0,                     # 覆盖 config 的波特率
    [int]$GdbTimeoutSec = 15
)
Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'

Import-Module (Join-Path $PSScriptRoot 'lib\debug-loop.psm1') -Force
$cfg = Read-BoardConfig $Config
$errors = Test-BoardConfig $cfg
if ($errors.Count -gt 0) { throw "Config invalid: $($errors -join '; ')" }
if (-not $ResetMethod) { $ResetMethod = $cfg.reset.method }
$captureSec = $cfg.judgment.capture_sec
$gdbTmpl = Join-Path $PSScriptRoot 'gdb_load.gdb.tmpl'

# Regenerate the visual dashboard after each iteration and once at the end.
# Best-effort: a report failure must never break the debug loop itself.
function Invoke-DashboardRefresh {
    try {
        & (Join-Path $PSScriptRoot 'build_report.ps1') `
            -Config $Config -LogsDir $OutputDir -Output (Join-Path $OutputDir 'report.html') 2>&1 | Out-Null
    }
    catch {
        Write-Output "WARNING dashboard refresh failed: $($_.Exception.Message)"
    }
}

# Write the current live stage to state.json so the dashboard can show "flow"
# (which pipeline stage is in progress right now). Best-effort.
function Set-RunState {
    param([int]$Iteration, [string]$Stage)
    try {
        $statePath = Join-Path $OutputDir 'state.json'
        (@{ iteration = $Iteration; stage = $Stage } | ConvertTo-Json -Compress) | Set-Content -LiteralPath $statePath -Encoding UTF8
    }
    catch { }
}

# Optional evidence gates + loop stop criterion (additive; absent = no gates, run all iterations)
$evidenceCheck = @()
if ($cfg.ContainsKey('evidence_check')) { $evidenceCheck = @($cfg.evidence_check) }
$stopWhen = 'iterations'
$stopWhenKind = 'iterations'
$stopWhenN = 0
if ($cfg.ContainsKey('loop') -and $cfg.loop.ContainsKey('stop_when')) {
    $stopWhen = [string]$cfg.loop.stop_when
    if ($stopWhen -eq 'first_pass') { $stopWhenKind = 'first_pass' }
    elseif ($stopWhen -match '^consecutive_pass:(\d+)$') {
        $stopWhenKind = 'consecutive_pass'
        $stopWhenN = [int]$Matches[1]
        if ($stopWhenN -lt 1) { throw "loop.stop_when 'consecutive_pass:N' requires N >= 1" }
    }
    elseif ($stopWhen -eq 'iterations') { $stopWhenKind = 'iterations' }
    else { throw "Unsupported loop.stop_when: '$stopWhen'" }
}

# Failure backstop: stop after N consecutive non-qualified rounds (SOP iron rule,
# enforced in code, independent of stop_when). 0 = disabled. Default 3.
$maxConsecutiveFail = 3
if ($cfg.ContainsKey('loop') -and $cfg.loop.ContainsKey('max_consecutive_fail')) {
    $maxConsecutiveFail = [int]$cfg.loop.max_consecutive_fail
    if ($maxConsecutiveFail -lt 0) {
        throw "loop.max_consecutive_fail must be >= 0 (0 = disabled): '$($cfg.loop.max_consecutive_fail)'"
    }
}

# Preflight: verify host/target prerequisites before touching the loop (non-DryRun)
if (-not $DryRun) {
    & (Join-Path $PSScriptRoot 'preflight.ps1') -Config $Config -ConsolePort $ConsolePort -Baud $Baud
    if ($LASTEXITCODE -ne 0) {
        Write-Output 'PREFLIGHT_FAIL'
        exit 1
    }
    # Fresh run: clear the previous run's evidence so the dashboard reflects THIS
    # run ("running" from the first iteration, not a stale "success").
    Clear-StaleEvidence -OutputDir $OutputDir
}

# Deterministic register reads: when project.steady_state is set AND there are
# register_read gates, gdb halts the app at the steady-state point and reads the
# registers via gdb (no post-detach ST-Link contention / nondeterminism).
$steadyState = ''
if ($cfg.project.ContainsKey('steady_state')) { $steadyState = [string]$cfg.project.steady_state }
$registerGates = @($evidenceCheck | Where-Object { $_ -is [hashtable] -and $_.ContainsKey('type') -and $_.type -eq 'register_read' })
$memoryDumpGates = @($evidenceCheck | Where-Object { $_ -is [hashtable] -and $_.ContainsKey('type') -and $_.type -eq 'memory_dump' })
$useSteadyState = Test-SteadyStateEnabled -SteadyState $steadyState -RegisterGateCount $registerGates.Count -MemoryDumpGateCount $memoryDumpGates.Count

$rounds = @()
$earlySuccess = $false
$stopReason = 'iterations_completed'   # default; overridden on early success or fail backstop

for ($i = 1; $i -le $Iterations; $i++) {
    $iterDir = Join-Path $OutputDir ("iteration-{0}" -f $i)
    New-Item -ItemType Directory -Force -Path $iterDir | Out-Null

    # 1) build (optional)
    # Note: named $buildResult because $build would collide with the [switch]$Build
    # parameter (PowerShell variable names are case-insensitive). ContainsKey guard
    # keeps StrictMode happy when a config omits build_cmd.
    $buildResult = 'skipped'
    if ($Build -and $cfg.project.ContainsKey('build_cmd') -and $cfg.project.build_cmd) {
        $buildLog = Join-Path $iterDir 'build.log'
        $buildOut = Invoke-Expression $cfg.project.build_cmd 2>&1
        $buildOut | Set-Content -LiteralPath $buildLog -Encoding UTF8
        $buildText = $buildOut -join "`n"
        $buildResult = 'done'
        # Match gcc "error:" lines and make "***" failures, but not the success
        # line "0 errors".
        if ($buildText -match '(?i)error:' -or $buildText -match 'make: \*\*\*') {
            $buildResult = "failed (see $buildLog)"
        }
    }

    if ($DryRun) {
        Write-Output "ITER $i DRY_RUN build=$buildResult reset=$ResetMethod out=$iterDir"
        continue
    }

    # 2-8) hardware section with error-path cleanup: server start, gdb script,
    # serial capture (parallel), gdb load, judge, evidence gates, reset, stop server.
    # try/catch/finally guarantees the server is stopped and the serial job is
    # cleaned up even on exception, and that an error iteration.json/round is
    # recorded whenever the normal completion marker was not reached.
    $serverStarted = $false
    $iterCompleted = $false
    $serialJob = $null
    $iterErrorMsg = $null
    $reset = 'none'
    $resetExit = 0
    $serialRawMeta = $null
    $serverState = ''
    $round = $null
    try {
        # effective serial port/baud: runtime overrides win, else config
        $port = if ($ConsolePort) { $ConsolePort } else { $cfg.serial.console_port }
        $baud = if ($Baud) { $Baud } else { $cfg.serial.baud }

        # 2) gdb server
        $serverLog = Join-Path $iterDir 'gdb-server.log'
        $serverState = Join-Path $iterDir 'gdbserver.pid'
        & (Join-Path $PSScriptRoot 'gdb_server.ps1') -Config $Config -LogFile $serverLog -StateFile $serverState
        if ($LASTEXITCODE -ne 0) {
            $iterErrorMsg = "gdb-server failed (see $serverLog)"
            Write-Output "ITER $i ERROR gdb-server failed (see $serverLog)"
        }
        else {
            $serverStarted = $true
            Set-RunState -Iteration $i -Stage 'load'

            # 3) generate gdb script (steady-state mode embeds break + x/ reads)
            $gdbScript = Join-Path $iterDir 'gdb_load.gdb'
            $gdbLog = Join-Path $iterDir 'gdb-load.log'
            if ($useSteadyState) {
                New-GdbLoadScript -Config $cfg -TemplatePath $gdbTmpl -OutputPath $gdbScript `
                    -SteadyState $steadyState -RegisterGates $registerGates -DumpGates $memoryDumpGates | Out-Null
            }
            else {
                New-GdbLoadScript -Config $cfg -TemplatePath $gdbTmpl -OutputPath $gdbScript | Out-Null
            }

            # 4) serial capture in background (parallel with gdb run). The capture
            # window spans the whole gdb run plus margin, and -ReadyFile signals that
            # the port is open before we boot the app via gdb.
            $rawFile = Join-Path $iterDir 'serial.raw'
            $summary = Join-Path $iterDir 'serial.json'
            $readyFile = Join-Path $iterDir 'serial.ready'
            $captureDur = $captureSec + $GdbTimeoutSec + 5
            if ($port) {
                $serialJob = Start-Job -ScriptBlock {
                    param($cap, $port, $baud, $dur, $raw, $sum, $ready)
                    & $cap -Port $port -Baud $baud -DurationSec $dur -OutputFile $raw -SummaryFile $sum -ReadyFile $ready 2>&1 | Out-Null
                } -ArgumentList (Join-Path $PSScriptRoot 'serial_capture.ps1'), $port, $baud, $captureDur, $rawFile, $summary, $readyFile

                # wait for the port to be open before running gdb
                $deadline = [DateTime]::UtcNow.AddSeconds(20)
                while (-not (Test-Path -LiteralPath $readyFile) -and [DateTime]::UtcNow -lt $deadline) {
                    Start-Sleep -Milliseconds 250
                }
                if (-not (Test-Path -LiteralPath $readyFile)) {
                    Write-Output "ITER $i WARNING serial ready file not seen: $readyFile"
                }
            }

            # 5) gdb load + run (app runs during capture); killed by timeout
            $gdbOut = Invoke-GdbLoad -Config $cfg -ScriptPath $gdbScript -LogPath $gdbLog -TimeoutSec $GdbTimeoutSec
            if ($gdbOut -match 'Breakpoint 1, main') { $load = 'main-hit' }
            elseif ($gdbOut -match 'Remote communication error|Target disconnected') { $load = 'disconnected' }
            else { $load = 'loaded-unknown' }
            Set-RunState -Iteration $i -Stage 'judge'

            # 6) wait for serial capture + judge (base serial gate)
            $judge = [ordered]@{ status = 'visual-fallback'; reason = 'no console_port configured' }
            if ($port) {
                if ($null -ne $serialJob) {
                    Wait-Job $serialJob -Timeout ($captureDur + 30) | Out-Null
                    Remove-Job $serialJob -Force
                    $serialJob = $null
                }
                if (Test-Path -LiteralPath $rawFile) {
                    $bytes = [IO.File]::ReadAllBytes($rawFile)
                    $text = [Text.Encoding]::UTF8.GetString($bytes)
                    [IO.File]::WriteAllText((Join-Path $iterDir 'serial.txt'), $text)
                    $serialRawMeta = Get-SerialEvidenceMeta $rawFile
                    $expected = $cfg.judgment.expected_regex
                    $fail = $cfg.judgment.fail_regex
                    if ($expected -and $text -notmatch $expected) { $judge.status='fail'; $judge.reason="expected '$expected' not matched" }
                    elseif ($fail -and $text -match $fail) { $judge.status='fail'; $judge.reason="fail regex '$fail' matched" }
                    else { $judge.status='pass'; $judge.reason='regex check passed' }
                } else {
                    $judge.status = 'fail'; $judge.reason = "serial.raw not produced: $rawFile"
                }
            }

            # 7) stop server (ST-Link must be free before register_read gates)
            & (Join-Path $PSScriptRoot 'gdb_server.ps1') -Config $Config -Action Stop -StateFile $serverState | Out-Null
            $serverStarted = $false
            Set-RunState -Iteration $i -Stage 'gates'

            # 8) evidence gates: a round is qualified only if judge=pass AND all gates pass.
            #    register_read reads the target in its post-run (pre-reset) state.
            $gates = @()
            $gatesAllPass = $true
            $serialTxtPath = Join-Path $iterDir 'serial.txt'
            $serialText = if (Test-Path -LiteralPath $serialTxtPath) { Get-Content -Raw -Encoding UTF8 -LiteralPath $serialTxtPath } else { $null }
            foreach ($gate in $evidenceCheck) {
                $label = if ($gate.ContainsKey('label')) { [string]$gate.label } else { [string]$gate.type }
                $g = [ordered]@{ type = $gate.type; label = $label; pass = $false; detail = '' }
                if ($gate.type -eq 'serial_regex') {
                    $exp = if ($gate.ContainsKey('expected')) { [string]$gate.expected } else { '' }
                    $freg = if ($gate.ContainsKey('fail')) { [string]$gate.fail } else { '' }
                    if ($null -eq $serialText) { $g.detail = 'serial.txt missing (no capture)' }
                    elseif ($exp -and $serialText -notmatch $exp) { $g.detail = "expected '$exp' not matched" }
                    elseif ($freg -and $serialText -match $freg) { $g.detail = "fail regex '$freg' matched" }
                    else { $g.pass = $true; $g.detail = 'matched' }
                }
                elseif ($gate.type -eq 'register_read') {
                    # address always required; then exactly one of mask+expect (exact)
                    # or min+max (range). Both pairs present or neither -> gate fails.
                    $hasAddr = $gate.ContainsKey('address')
                    $hasExact = $gate.ContainsKey('mask') -and $gate.ContainsKey('expect')
                    $hasRange = $gate.ContainsKey('min') -and $gate.ContainsKey('max')
                    if (-not $hasAddr) {
                        $g.detail = 'register_read missing required key: address'
                    }
                    elseif ($hasExact -eq $hasRange) {
                        $g.detail = 'register_read requires mask+expect or min+max'
                    }
                    else {
                        try {
                            $addr = [string]$gate.address
                            $value = $null
                            if ($useSteadyState) {
                                # deterministic: value captured by gdb at the steady-state halt
                                $gdbLogText = Get-Content -Raw -Encoding UTF8 -LiteralPath $gdbLog
                                $value = Get-Stm32ReadValue $gdbLogText $addr
                                if ($null -eq $value) { $g.detail = "address '$addr' not found in gdb output" }
                            }
                            else {
                                # legacy: ST-Link read after the gdb server is stopped
                                $width = if ($gate.ContainsKey('width')) { [int]$gate.width } else { 32 }
                                $evLog = Join-Path $iterDir ("evidence-{0}.log" -f $label)
                                $rrOut = & (Join-Path $PSScriptRoot 'stlink_debug.ps1') -Action ReadMemory -Address $addr -Count 1 -Width $width -OutputLog $evLog 2>&1
                                $rrText = $rrOut -join "`n"
                                $value = Get-Stm32ReadValue $rrText $addr
                                if ($null -eq $value) { $g.detail = "address '$addr' not found in ST-Link output" }
                            }
                            if ($null -ne $value) {
                                # optional mask applies before either comparison mode
                                if ($gate.ContainsKey('mask')) { $value = $value -band (ConvertTo-HexValue $gate.mask) }
                                if ($hasExact) {
                                    $expect = ConvertTo-HexValue $gate.expect
                                    if ($value -eq $expect) {
                                        $g.pass = $true
                                        $g.detail = ('0x{0:X} == 0x{1:X}' -f $value, $expect)
                                    }
                                    else {
                                        $g.detail = ('0x{0:X} != 0x{1:X}' -f $value, $expect)
                                    }
                                }
                                else {
                                    $min = ConvertTo-HexValue $gate.min
                                    $max = ConvertTo-HexValue $gate.max
                                    if (Test-RangeGate -Value $value -Min $min -Max $max) {
                                        $g.pass = $true
                                        $g.detail = ('0x{0:X} in [0x{1:X}, 0x{2:X}]' -f $value, $min, $max)
                                    }
                                    else {
                                        $g.detail = ('0x{0:X} not in [0x{1:X}, 0x{2:X}]' -f $value, $min, $max)
                                    }
                                }
                            }
                        }
                        catch {
                            $g.detail = "register_read failed: $($_.Exception.Message)"
                        }
                    }
                }
                elseif ($gate.type -eq 'file_check') {
                    # host-side, no target: path required; min_size / sha256 optional
                    $fc = Test-FileCheckGate -Gate $gate
                    $g.pass = $fc.pass
                    $g.detail = $fc.detail
                }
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
                                $start = ConvertTo-HexValue $r.start
                                $len = ConvertTo-HexValue $r.length
                                $width = if ($r.ContainsKey('width')) { [int]$r.width } else { 32 }
                                if ($useSteadyState) {
                                    # gdb printed the region via x/<N>wx at the steady-state halt;
                                    # convert the captured gdb-load.log into the .bin on the host
                                    # (gdb `dump binary memory` cannot create files on GNU 10.1 Windows).
                                    $gdbLogText = Get-Content -Raw -Encoding UTF8 -LiteralPath $gdbLog
                                    $bin = ConvertTo-Stm32BinaryDump -Text $gdbLogText -StartAddress $start -Length $len -Width $width
                                    if ($null -ne $bin) {
                                        [IO.File]::WriteAllBytes($binPath, $bin)
                                        $regionOk = $true
                                    }
                                    else {
                                        $regionErr = "gdb x/ output incomplete (see $gdbLog)"
                                    }
                                }
                                else {
                                    # ST-Link read of the post-run/pre-reset state (server already stopped)
                                    $count = Get-Stm32ReadCount -Length $len -Width $width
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
                                if (-not $gateFail) { $gateFail = "region ${n}: $regionErr" }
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
                else {
                    $g.detail = "unknown gate type '$($gate.type)'"
                }
                $gates += $g
                if (-not $g.pass) { $gatesAllPass = $false }
            }

            # 9) reset (prepare next round; the target state was already captured above)
            Set-RunState -Iteration $i -Stage 'reset'
            switch ($ResetMethod) {
                'stlink_hard_reset' {
                    & (Join-Path $PSScriptRoot 'stlink_debug.ps1') -Action Reset -ResetType 2 -AllowTargetControl `
                        -OutputLog (Join-Path $iterDir 'reset.log') | Out-Null
                    $resetExit = $LASTEXITCODE
                    $reset = if ($resetExit -ne 0) { "stlink_hard_reset(exit=$resetExit)" } else { 'stlink_hard_reset' }
                }
                'none' { $reset = 'none' }
                default { $reset = "unsupported:$ResetMethod" }
            }

            $qualified = ($judge.status -eq 'pass') -and $gatesAllPass
            $round = [ordered]@{
                iteration    = $i
                qualified    = $qualified
                judge_status = $judge.status
                gates        = $gates
                evidence     = $iterDir
                status       = if ($qualified) { 'pass' } else { 'fail' }
            }
            $iteration = [ordered]@{
                iteration = $i
                build     = $buildResult
                load      = $load
                judge     = $judge
                gates     = $gates
                qualified = $qualified
                reset     = $reset
                reset_exit = $resetExit
                serial_raw_sha256 = if ($null -ne $serialRawMeta) { $serialRawMeta.sha256 } else { $null }
                serial_raw_size   = if ($null -ne $serialRawMeta) { $serialRawMeta.size } else { 0 }
                evidence  = $iterDir
                status    = $round.status
            }
            ($iteration | ConvertTo-Json -Depth 6) | Set-Content -LiteralPath (Join-Path $iterDir 'iteration.json') -Encoding UTF8
            $iterCompleted = $true
            Write-Output "ITER $i load=$load judge=$($judge.status) qualified=$qualified status=$($round.status)"
        }
    }
    catch {
        $iterErrorMsg = "exception in iteration: $($_.Exception.Message)"
        Write-Output "ITER $i ERROR $iterErrorMsg"
    }
    finally {
        if ($serverStarted) {
            & (Join-Path $PSScriptRoot 'gdb_server.ps1') -Config $Config -Action Stop -StateFile $serverState | Out-Null
        }
        if ($null -ne $serialJob) {
            Remove-Job $serialJob -Force -ErrorAction SilentlyContinue
        }
        if (-not $iterCompleted) {
            $errReason = if ($iterErrorMsg) { $iterErrorMsg } else { 'iteration aborted' }
            $errIteration = @{
                iteration = $i
                build     = $buildResult
                load      = 'error'
                judge     = @{ status = 'error'; reason = $errReason }
                qualified = $false
                reset     = $reset
                reset_exit = $resetExit
                evidence  = $iterDir
                status    = 'error'
            }
            ($errIteration | ConvertTo-Json -Depth 6) | Set-Content -LiteralPath (Join-Path $iterDir 'iteration.json') -Encoding UTF8
            $round = [ordered]@{
                iteration    = $i
                qualified    = $false
                judge_status = 'error'
                gates        = @()
                evidence     = $iterDir
                status       = 'fail'
            }
        }
    }

    # 10) record round + success criterion (always runs after try/finally)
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
    Invoke-DashboardRefresh
}

# final task status: early success wins; 'iterations' mode succeeds on a qualified last round
$taskStatus = 'fail'
if ($earlySuccess) { $taskStatus = 'success' }
elseif ($stopWhenKind -eq 'iterations' -and $rounds.Count -gt 0 -and $rounds[-1].qualified) {
    $taskStatus = 'success'
}

if (-not $DryRun) {
    Write-Output ("TASK_" + $taskStatus.ToUpper())
    $result = [ordered]@{
        tool            = 'stm32-debug-loop'
        task_status     = $taskStatus
        criterion       = $stopWhen
        stop_reason     = $stopReason
        iterations_run  = $rounds.Count
        rounds          = $rounds
    }
    ($result | ConvertTo-Json -Depth 6) | Set-Content -LiteralPath (Join-Path $OutputDir 'result.json') -Encoding UTF8
    Invoke-DashboardRefresh
}
Write-Output 'LOOP_DONE'
