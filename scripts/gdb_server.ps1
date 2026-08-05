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
if ($cfg.target.ContainsKey('serial') -and -not [string]::IsNullOrWhiteSpace($cfg.target.serial)) { $cmd += " -i $($cfg.target.serial)" }
# 注意：路径不能以反斜杠结尾，否则会吞掉引号（Windows 命令行规则）
if ($cfg.ContainsKey('external_loader') -and -not [string]::IsNullOrWhiteSpace($cfg.external_loader)) { $cmd += " -el `"$($cfg.external_loader)`"" }
$cmd += " -cp `"$($cfg.cube_programmer)`""
if (-not $LogFile) { $LogFile = Join-Path $PSScriptRoot '..\logs\gdb-server.log' }
$cmd += " -f `"$LogFile`" -v -l 31"

if ($DryRun) {
    Write-Output "GDBSERVER_DRY_RUN exe='$serverExe' args='$cmd'"
    exit 0
}

if (Test-Path -LiteralPath $LogFile) { Remove-Item -LiteralPath $LogFile -Force }
$logDir = Split-Path $LogFile -Parent
if ($logDir) { New-Item -ItemType Directory -Force -Path $logDir | Out-Null }
# -WindowStyle is Windows-only (pwsh on Linux rejects it), so add it conditionally.
# Robust cross-version check: PS 5.1 lacks $IsWindows, so use the OS platform enum.
# NB: must NOT be named $isWindows -- pwsh 7 defines $IsWindows as a read-only
# automatic variable and any assignment to it throws.
$isWin32 = [Environment]::OSVersion.Platform -eq [PlatformID]::Win32NT
$startParams = @{ FilePath = $serverExe; ArgumentList = $cmd; PassThru = $true }
if ($isWin32) { $startParams.WindowStyle = 'Hidden' }
$proc = Start-Process @startParams
Set-Content -LiteralPath $StateFile -Value $proc.Id -Encoding UTF8

$deadline = [DateTime]::UtcNow.AddSeconds($ReadyTimeoutSec)
$ready = $false
while ([DateTime]::UtcNow -lt $deadline) {
    Start-Sleep -Milliseconds 500
    if (Test-Path -LiteralPath $LogFile) {
        $content = Get-Content -Raw -LiteralPath $LogFile -ErrorAction SilentlyContinue
        if ($content -match 'ST-LINK device initialization OK') { $ready = $true; break }
        if ($content -match 'No device found on target') {
            Write-Output "GDBSERVER_FAILED pid=$($proc.Id) log=$LogFile"
            Stop-Process -Id $proc.Id -Force -ErrorAction SilentlyContinue
            Remove-Item -LiteralPath $StateFile -Force -ErrorAction SilentlyContinue
            exit 1
        }
    }
    if ($proc.HasExited) { break }
}
if (-not $ready) {
    Write-Output "GDBSERVER_TIMEOUT pid=$($proc.Id) log=$LogFile"
    Stop-Process -Id $proc.Id -Force -ErrorAction SilentlyContinue
    Remove-Item -LiteralPath $StateFile -Force -ErrorAction SilentlyContinue
    exit 1
}
Write-Output "GDBSERVER_READY pid=$($proc.Id) log=$LogFile"
exit 0
