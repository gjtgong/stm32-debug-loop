# SPDX-License-Identifier: Apache-2.0
<#
.SYNOPSIS
Run preflight checks before the debug loop: config, ELF, ST-Link probe, COM port,
target connect probe.
.DESCRIPTION
Prints each check as "PREFLIGHT <name> PASS|FAIL|WARN <detail>". Any hard FAIL
ends with PREFLIGHT_FAIL (exit 1); otherwise PREFLIGHT_OK (exit 0).
-DryRun runs the config and ELF checks fully and reports checks 3-5 as WARN
(dry-run, skipped) so the flow can be validated without touching hardware.
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory=$true)][string]$Config,
    [string]$ConsolePort = '',
    [int]$Baud = 0,
    [switch]$DryRun
)
Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'

Import-Module (Join-Path $PSScriptRoot 'lib\debug-loop.psm1') -Force

$hardFail = $false
$cfg = $null

function Write-Preflight([string]$Name, [string]$Status, [string]$Detail) {
    Write-Output "PREFLIGHT $Name $Status $Detail"
}

# 1) config (mandatory)
try {
    $cfg = Read-BoardConfig $Config
    $errs = Test-BoardConfig $cfg
    if ($errs.Count -gt 0) {
        Write-Preflight 'config' 'FAIL' "invalid config: $($errs -join '; ')"
        $hardFail = $true
    }
    else {
        Write-Preflight 'config' 'PASS' "config ok: $Config"
    }
}
catch {
    Write-Preflight 'config' 'FAIL' $_.Exception.Message
    $hardFail = $true
}

# 2) ELF exists (mandatory)
if ($null -eq $cfg) {
    Write-Preflight 'elf' 'FAIL' 'config not parsed; cannot check ELF'
    $hardFail = $true
}
else {
    $elf = [string]$cfg.project.elf
    if (Test-Path -LiteralPath $elf) {
        Write-Preflight 'elf' 'PASS' $elf
    }
    else {
        Write-Preflight 'elf' 'FAIL' "ELF not found: $elf"
        $hardFail = $true
    }
}

if ($DryRun) {
    Write-Preflight 'stlink' 'WARN' 'dry-run, skipped'
    Write-Preflight 'com' 'WARN' 'dry-run, skipped'
    Write-Preflight 'connect' 'WARN' 'dry-run, skipped'
}
else {
    # 3) ST-Link probe via STM32_Programmer_CLI -l
    if ($null -eq $cfg) {
        Write-Preflight 'stlink' 'FAIL' 'config not parsed; cannot check ST-Link'
        $hardFail = $true
    }
    else {
        try {
            # Linux binary has no .exe suffix; try both names under cube_programmer.
            $cliCandidates = @(
                (Join-Path ([string]$cfg.cube_programmer) 'STM32_Programmer_CLI'),
                (Join-Path ([string]$cfg.cube_programmer) 'STM32_Programmer_CLI.exe')
            )
            $cli = $cliCandidates | Where-Object { Test-Path -LiteralPath $_ } | Select-Object -First 1
            if ($null -eq $cli) {
                Write-Preflight 'stlink' 'FAIL' "STM32_Programmer_CLI not found under: $($cfg.cube_programmer)"
                $hardFail = $true
            }
            else {
                $out = & $cli -l 2>&1
                $outText = $out -join "`n"
                if ($outText -match '(?i)ST-?LINK') {
                    Write-Preflight 'stlink' 'PASS' 'ST-LINK probe enumerated'
                }
                else {
                    Write-Preflight 'stlink' 'FAIL' 'no ST-LINK probe enumerated (STM32_Programmer_CLI -l)'
                    $hardFail = $true
                }
            }
        }
        catch {
            Write-Preflight 'stlink' 'FAIL' $_.Exception.Message
            $hardFail = $true
        }
    }

    # 4) COM port (hard fail if configured but absent; WARN if none configured;
    #    WARN when config is unparseable so check 1's FAIL stays decisive)
    if ($null -eq $cfg) {
        Write-Preflight 'com' 'WARN' 'config unparseable'
    }
    else {
        $effectivePort = if ($ConsolePort) { $ConsolePort } else { [string]$cfg.serial.console_port }
        if ([string]::IsNullOrWhiteSpace($effectivePort)) {
            Write-Preflight 'com' 'WARN' 'no console port configured'
        }
        else {
            $ports = @([System.IO.Ports.SerialPort]::GetPortNames())
            if ($ports -contains $effectivePort) {
                Write-Preflight 'com' 'PASS' "port $effectivePort present"
            }
            else {
                Write-Preflight 'com' 'FAIL' "port $effectivePort not found (available: $($ports -join ','))"
                $hardFail = $true
            }
        }
    }

    # 5) target connect probe. Use -Action Registers: it reads the SCB fault
    #    block at 0xE000ED28, always mapped/readable while the debug port is
    #    attached (0x20000000 is not a readable SRAM base on STM32N647).
    try {
        $connectOut = & (Join-Path $PSScriptRoot 'stlink_debug.ps1') -Action Registers 2>&1
        if ($LASTEXITCODE -eq 0) {
            Write-Preflight 'connect' 'PASS' 'target responded to connect+SCB registers read'
        }
        else {
            $txt = $connectOut -join "`n"
            if ($txt -match 'Cannot connect to access port 0') {
                Write-Preflight 'connect' 'FAIL' 'Cannot connect to access port 0; 可能运行模式被 TrustZone 锁，需下载模式 BOOT1=1/BOOT0=0'
                $hardFail = $true
            }
            else {
                Write-Preflight 'connect' 'FAIL' "ST-Link 无法连接目标: $txt"
                $hardFail = $true
            }
        }
    }
    catch {
        Write-Preflight 'connect' 'FAIL' "ST-Link 无法连接目标: $($_.Exception.Message)"
        $hardFail = $true
    }
}

if ($hardFail) {
    Write-Output 'PREFLIGHT_FAIL'
    exit 1
}
Write-Output 'PREFLIGHT_OK'
exit 0
