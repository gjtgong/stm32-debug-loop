# SPDX-License-Identifier: Apache-2.0
<#
.SYNOPSIS
Drive the STM32 debug loop: build -> gdb server -> load/run -> serial judge -> reset.
.DESCRIPTION
Each iteration writes an isolated evidence directory logs/iteration-<n>/ with
build.log, gdb-server.log, gdb-load.log, serial.raw/.txt, iteration.json, reset.log.
Serial capture runs IN PARALLEL with the gdb run (the app must be running while
capturing). gdb runs under a timeout because the template's double-continue blocks.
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

for ($i = 1; $i -le $Iterations; $i++) {
    $iterDir = Join-Path $OutputDir ("iteration-{0}" -f $i)
    New-Item -ItemType Directory -Force -Path $iterDir | Out-Null

    # 1) build (optional)
    # Note: named $buildResult because $build would collide with the [switch]$Build
    # parameter (PowerShell variable names are case-insensitive).
    $buildResult = 'skipped'
    if ($Build -and $cfg.project.build_cmd) {
        $buildLog = Join-Path $iterDir 'build.log'
        $buildOut = Invoke-Expression $cfg.project.build_cmd 2>&1
        $buildOut | Set-Content -LiteralPath $buildLog -Encoding UTF8
        $buildResult = 'done'
        if (($buildOut -join "`n") -match '(?i)error') { $buildResult = "failed (see $buildLog)" }
    }

    if ($DryRun) {
        Write-Output "ITER $i DRY_RUN build=$buildResult reset=$ResetMethod out=$iterDir"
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

    # 3) generate gdb script
    $gdbScript = Join-Path $iterDir 'gdb_load.gdb'
    $gdbLog = Join-Path $iterDir 'gdb-load.log'
    New-GdbLoadScript -Config $cfg -TemplatePath $gdbTmpl -OutputPath $gdbScript | Out-Null

    # 4) serial capture in background (parallel with gdb run)
    $serialJob = $null
    $rawFile = Join-Path $iterDir 'serial.raw'
    $summary = Join-Path $iterDir 'serial.json'
    if ($cfg.serial.console_port) {
        $serialJob = Start-Job -ScriptBlock {
            param($cap, $port, $baud, $dur, $raw, $sum)
            & $cap -Port $port -Baud $baud -DurationSec $dur -OutputFile $raw -SummaryFile $sum 2>&1 | Out-Null
        } -ArgumentList (Join-Path $PSScriptRoot 'serial_capture.ps1'), $cfg.serial.console_port, $cfg.serial.baud, $captureSec, $rawFile, $summary
    }

    # 5) gdb load + run (app runs during capture); killed by timeout
    $gdbOut = Invoke-GdbLoad -Config $cfg -ScriptPath $gdbScript -LogPath $gdbLog -TimeoutSec $GdbTimeoutSec
    if ($gdbOut -match 'Breakpoint 1, main') { $load = 'main-hit' }
    elseif ($gdbOut -match 'Remote communication error|Target disconnected') { $load = 'disconnected' }
    else { $load = 'loaded-unknown' }

    # 6) wait for serial capture + judge
    $judge = [ordered]@{ status = 'visual-fallback'; reason = 'no console_port configured' }
    if ($cfg.serial.console_port) {
        if ($null -ne $serialJob) {
            Wait-Job $serialJob -Timeout ($captureSec + 30) | Out-Null
            Remove-Job $serialJob -Force
        }
        if (Test-Path -LiteralPath $rawFile) {
            $bytes = [IO.File]::ReadAllBytes($rawFile)
            $text = [Text.Encoding]::UTF8.GetString($bytes)
            [IO.File]::WriteAllText((Join-Path $iterDir 'serial.txt'), $text)
            $expected = $cfg.judgment.expected_regex
            $fail = $cfg.judgment.fail_regex
            if ($expected -and $text -notmatch $expected) { $judge.status='fail'; $judge.reason="expected '$expected' not matched" }
            elseif ($fail -and $text -match $fail) { $judge.status='fail'; $judge.reason="fail regex '$fail' matched" }
            else { $judge.status='pass'; $judge.reason='regex check passed' }
        } else {
            $judge.status = 'fail'; $judge.reason = "serial.raw not produced: $rawFile"
        }
    }

    # 7) reset
    $reset = 'none'
    switch ($ResetMethod) {
        'stlink_hard_reset' {
            & (Join-Path $PSScriptRoot 'stlink_debug.ps1') -Action Reset -ResetType 2 -AllowTargetControl `
                -OutputLog (Join-Path $iterDir 'reset.log') | Out-Null
            $reset = 'stlink_hard_reset'
        }
        'none' { $reset = 'none' }
        default { $reset = "unsupported:$ResetMethod" }
    }

    # 8) stop server + iteration.json
    & (Join-Path $PSScriptRoot 'gdb_server.ps1') -Config $Config -Action Stop -StateFile $serverState | Out-Null
    $iteration = [ordered]@{
        iteration = $i
        build     = $buildResult
        load      = $load
        judge     = $judge
        reset     = $reset
        evidence  = $iterDir
        status    = if ($judge.status -eq 'fail') { 'fail' } else { 'pass' }
    }
    ($iteration | ConvertTo-Json -Depth 4) | Set-Content -LiteralPath (Join-Path $iterDir 'iteration.json') -Encoding UTF8
    Write-Output "ITER $i load=$load judge=$($judge.status) status=$($iteration.status)"
}
Write-Output 'LOOP_DONE'
