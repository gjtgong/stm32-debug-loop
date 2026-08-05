# SPDX-License-Identifier: Apache-2.0
<#
.SYNOPSIS
Runs a logged ST-Link / STM32_Programmer_CLI debug action on an STM32 target.

.DESCRIPTION
Builds and runs a single STM32_Programmer_CLI invocation for a guarded read or
reset diagnostic. ReadMemory and Registers are the conservative read-only
actions. Reset requires -AllowTargetControl. Arbitrary CLI arguments require
-AllowUnsafeCommands.

.EXAMPLE
.\stlink_debug.ps1 -Action ReadMemory -Address 0x20000000 -Count 16 -Width 32 -DryRun

.EXAMPLE
.\stlink_debug.ps1 -Action Reset -ResetType 2 -AllowTargetControl -OutputLog .\logs\reset.log

.EXAMPLE
.\stlink_debug.ps1 -CliArgs '-r32 0x08000000 32' -AllowUnsafeCommands -DryRun
#>

[CmdletBinding()]
param(
    [ValidateSet('ReadMemory', 'Registers', 'Reset', 'CommandFile')]
    [string]$Action,

    [ValidateSet('SWD', 'JTAG')]
    [string]$Interface = 'SWD',

    [ValidateRange(1, 50000)]
    [int]$Speed = 1000,

    [ValidateSet('HOTPLUG', 'UR', 'NORMAL', 'POWERDOWN')]
    [string]$ConnectMode = 'HOTPLUG',

    [string]$StLinkSerial,

    [string]$ProgrammerCli,

    [ValidateRange(1, 600)]
    [int]$TimeoutSec = 30,

    [string]$Address,

    [ValidateRange(1, 1048576)]
    [int]$Count = 1,

    [ValidateSet(8, 16, 32)]
    [int]$Width = 32,

    [ValidateRange(-1, 255)]
    [int]$ResetType = -1,

    [string]$CliArgs,

    [switch]$AllowTargetControl,

    [switch]$AllowUnsafeCommands,

    [string]$OutputLog = ("stlink-{0}.log" -f (Get-Date -Format 'yyyyMMdd-HHmmss')),

    [string]$GeneratedCommandFile,

    [string]$SummaryFile,

    [switch]$DryRun
)

[Console]::OutputEncoding = [Text.UTF8Encoding]::new($false)
Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'
$exitCode = 0
$errorMessage = $null
$startedUtc = [DateTime]::UtcNow
$endedUtc = $null
$resolvedCli = $null
$outputPath = $null
$generatedPath = $null
$summaryPath = $null
$commandLine = $null
$processExitCode = $null
$process = $null
$timedOut = $false
$actionResult = $null

function New-ParentDirectory([string]$Path) {
    $parent = [IO.Path]::GetDirectoryName($Path)
    if (-not [string]::IsNullOrEmpty($parent)) {
        [IO.Directory]::CreateDirectory($parent) | Out-Null
    }
}

function Resolve-ProgrammerCli {
    if (-not [string]::IsNullOrWhiteSpace($ProgrammerCli)) {
        $candidate = [IO.Path]::GetFullPath($ProgrammerCli)
        if (-not [IO.File]::Exists($candidate)) {
            throw "STM32_Programmer_CLI executable not found: $candidate"
        }
        return $candidate
    }
    # PATH lookup first (covers Linux + Windows when the CLI is on PATH).
    $cmd = Get-Command 'STM32_Programmer_CLI' -ErrorAction SilentlyContinue
    if ($null -ne $cmd -and $cmd.CommandType -eq 'Application' -and -not [string]::IsNullOrWhiteSpace($cmd.Source)) {
        return [IO.Path]::GetFullPath($cmd.Source)
    }
    $candidates = New-Object System.Collections.Generic.List[string]
    foreach ($pf in @(
        [Environment]::GetEnvironmentVariable('ProgramFiles'),
        [Environment]::GetEnvironmentVariable('ProgramFiles(x86)')
    )) {
        if (-not [string]::IsNullOrWhiteSpace($pf)) {
            $candidates.Add((Join-Path $pf 'STMicroelectronics\STM32Cube\STM32CubeProgrammer\bin\STM32_Programmer_CLI.exe'))
        }
    }
    # STM32CubeIDE bundles its own STM32CubeProgrammer (commonly under C:\ST).
    foreach ($root in @('C:\ST', 'C:\Program Files\STMicroelectronics')) {
        if ([IO.Directory]::Exists($root)) {
            $bundled = Get-ChildItem -Path $root -Recurse -Filter 'STM32_Programmer_CLI.exe' `
                -ErrorAction SilentlyContinue | Select-Object -First 1
            if ($null -ne $bundled) {
                $candidates.Add($bundled.FullName)
            }
        }
    }
    # Linux fallback paths (native binary has no .exe suffix). Mirrors the search in
    # debug-loop.psm1's Resolve-GdbServerExe plus the common CubeProgrammer install dirs.
    if ([Environment]::OSVersion.Platform -ne [PlatformID]::Win32NT) {
        foreach ($root in @('/opt/ST', '/usr/local/bin', '/usr/bin')) {
            if ([IO.Directory]::Exists($root)) {
                $hit = Get-ChildItem -Path $root -Recurse -Include 'STM32_Programmer_CLI', 'STM32_Programmer_CLI.exe' `
                    -ErrorAction SilentlyContinue | Where-Object { -not $_.PSIsContainer } | Select-Object -First 1
                if ($null -ne $hit) { $candidates.Add($hit.FullName) }
            }
        }
        foreach ($h in @(
            (Join-Path $HOME 'STM32CubeProgrammer/bin/STM32_Programmer_CLI'),
            (Join-Path $HOME 'STMicroelectronics/STM32Cube/STM32CubeProgrammer/bin/STM32_Programmer_CLI'),
            '/opt/ST/STM32CubeProgrammer/bin/STM32_Programmer_CLI'
        )) {
            if ([IO.File]::Exists($h)) { $candidates.Add($h) }
        }
    }
    foreach ($candidate in $candidates) {
        if ([IO.File]::Exists($candidate)) {
            return [IO.Path]::GetFullPath($candidate)
        }
    }
    throw 'STM32_Programmer_CLI.exe was not found. Install STM32CubeProgrammer or pass -ProgrammerCli.'
}

function ConvertFrom-Stm32ReadOutput([string]$Text) {
    $result = @{}
    if ([string]::IsNullOrEmpty($Text)) {
        return $result
    }
    # Values may appear as bare hex ("40AEA3C7") or 0x-prefixed ("0x40AEA3C7").
    foreach ($line in $Text -split "`r?`n") {
        if ($line -match '^\s*(0x[0-9A-Fa-f]+)\s*:\s*((?:(?:0x)?[0-9A-Fa-f]+[\s,]*)+)') {
            $address = $matches[1]
            $values = @($matches[2] -split '[\s,]+' | Where-Object { $_ -ne '' })
            $result[$address.ToLowerInvariant()] = $values
        }
    }
    return $result
}

function Write-StlinkSummary {
    if ([string]::IsNullOrWhiteSpace($summaryPath)) {
        return
    }
    try {
        New-ParentDirectory $summaryPath
        $summary = [ordered]@{
            format                 = 1
            tool                   = 'stlink_debug'
            status                 = $(if ($exitCode -eq 0) { 'ok' } else { 'error' })
            error                  = $errorMessage
            action                 = $Action
            interface              = $Interface
            connect_mode           = $ConnectMode
            speed_khz              = $Speed
            serial                 = $StLinkSerial
            timeout_sec            = $TimeoutSec
            programmer_cli         = $resolvedCli
            output_log             = $outputPath
            generated_command_file = $generatedPath
            process_exit_code      = $processExitCode
            dry_run                = [bool]$DryRun
            started_utc            = $startedUtc.ToString('o')
            ended_utc              = $endedUtc.ToString('o')
            action_result          = $actionResult
        }
        $utf8 = [Text.UTF8Encoding]::new($false)
        [IO.File]::WriteAllText(
            $summaryPath,
            ($summary | ConvertTo-Json -Depth 5) + [Environment]::NewLine,
            $utf8
        )
    }
    catch {
        if ($exitCode -eq 0) {
            $exitCode = 1
            [Console]::Error.WriteLine("ERROR: Failed to write ST-Link summary: $($_.Exception.Message)")
        }
    }
}

try {
    $hasAction = -not [string]::IsNullOrWhiteSpace($Action)
    $hasCliArgs = -not [string]::IsNullOrWhiteSpace($CliArgs)
    if ($hasAction -and $hasCliArgs) {
        throw '-Action and -CliArgs are mutually exclusive; pass exactly one.'
    }
    if (-not $hasAction -and -not $hasCliArgs) {
        throw 'Specify -Action (ReadMemory, Registers, Reset) or -CliArgs.'
    }
    if ($hasCliArgs -and -not $AllowUnsafeCommands) {
        throw '-CliArgs requires the explicit -AllowUnsafeCommands switch; arbitrary CLI arguments can program or erase flash.'
    }
    if ($Action -eq 'Reset' -and -not $AllowTargetControl) {
        throw 'Reset requires the explicit -AllowTargetControl switch.'
    }
    if ($Action -eq 'CommandFile') {
        throw 'STM32_Programmer_CLI has no command-file mode; use -CliArgs with -AllowUnsafeCommands for custom operations.'
    }

    $actionArgs = ''
    if ($Action -eq 'ReadMemory') {
        if ([string]::IsNullOrWhiteSpace($Address) -or $Address -notmatch '^0[xX][0-9a-fA-F]+$') {
            throw 'ReadMemory requires -Address in hexadecimal form, for example 0x20000000.'
        }
        $actionArgs = "-r$Width $Address $Count"
    }
    elseif ($Action -eq 'Registers') {
        $actionArgs = '-r32 0xE000ED28 1 -r32 0xE000ED2C 1 -r32 0xE000ED34 1 -r32 0xE000ED38 1'
    }
    elseif ($Action -eq 'Reset') {
        if ($ResetType -eq 2) {
            $actionArgs = '-hardRst'
        }
        else {
            $actionArgs = '-rst'
        }
    }
    elseif ($hasCliArgs) {
        $actionArgs = $CliArgs
    }

    $connect = "-c port=$Interface mode=$ConnectMode freq=$Speed"
    if (-not [string]::IsNullOrWhiteSpace($StLinkSerial)) {
        $connect += " sn=$StLinkSerial"
    }
    $commandLine = "$connect $actionArgs"

    $outputPath = [IO.Path]::GetFullPath($OutputLog)
    if ([string]::IsNullOrWhiteSpace($GeneratedCommandFile)) {
        $generatedPath = [IO.Path]::ChangeExtension($outputPath, '.stlink.txt')
    }
    else {
        $generatedPath = [IO.Path]::GetFullPath($GeneratedCommandFile)
    }
    if (-not [string]::IsNullOrWhiteSpace($SummaryFile)) {
        $summaryPath = [IO.Path]::GetFullPath($SummaryFile)
    }
    New-ParentDirectory $outputPath
    New-ParentDirectory $generatedPath
    $utf8 = [Text.UTF8Encoding]::new($false)

    if ($DryRun) {
        [IO.File]::WriteAllText($generatedPath, $commandLine + [Environment]::NewLine, $utf8)
        [IO.File]::WriteAllText(
            $outputPath,
            "STLINK_DRY_RUN`r`nCOMMAND_LINE=$commandLine`r`n",
            $utf8
        )
        Write-Output "STLINK_DRY_RUN command_line='$commandLine'"
        $actionResult = [ordered]@{ dry_run_command = $commandLine }
    }
    else {
        $resolvedCli = Resolve-ProgrammerCli
        $startInfo = [Diagnostics.ProcessStartInfo]::new()
        $startInfo.FileName = $resolvedCli
        $startInfo.Arguments = $commandLine
        $startInfo.UseShellExecute = $false
        $startInfo.CreateNoWindow = $true
        $startInfo.RedirectStandardOutput = $true
        $startInfo.RedirectStandardError = $true
        $process = [Diagnostics.Process]::new()
        $process.StartInfo = $startInfo
        if (-not $process.Start()) {
            throw 'Failed to start STM32_Programmer_CLI.'
        }
        $stdoutTask = $process.StandardOutput.ReadToEndAsync()
        $stderrTask = $process.StandardError.ReadToEndAsync()
        if (-not $process.WaitForExit($TimeoutSec * 1000)) {
            $timedOut = $true
            $process.Kill()
            $process.WaitForExit()
        }
        $stdout = $stdoutTask.Result
        $stderr = $stderrTask.Result
        $processExitCode = $process.ExitCode
        $process.Dispose()
        $process = $null

        $logText = "COMMAND_LINE=$commandLine`r`n" + $stdout + $stderr
        [IO.File]::WriteAllText($outputPath, $logText, $utf8)
        [IO.File]::WriteAllText($generatedPath, $commandLine + [Environment]::NewLine, $utf8)
        Write-Output $stdout
        if (-not [string]::IsNullOrEmpty($stderr)) {
            [Console]::Error.Write($stderr)
        }
        if ($timedOut) {
            throw "STM32_Programmer_CLI did not complete within $TimeoutSec seconds."
        }
        if ($processExitCode -ne 0) {
            throw "STM32_Programmer_CLI exited with code $processExitCode."
        }
        if ($Action -eq 'Registers') {
            $parsed = ConvertFrom-Stm32ReadOutput $stdout
            $actionResult = [ordered]@{
                cfsr  = @($parsed['0xe000ed28'])[0]
                hfsr  = @($parsed['0xe000ed2c'])[0]
                mmfar = @($parsed['0xe000ed34'])[0]
                bfar  = @($parsed['0xe000ed38'])[0]
            }
        }
        elseif ($Action -eq 'ReadMemory') {
            $actionResult = [ordered]@{ parsed = (ConvertFrom-Stm32ReadOutput $stdout) }
        }
        else {
            $actionResult = [ordered]@{}
        }
        Write-Output "STLINK_OK action=$Action log='$outputPath'"
    }
}
catch {
    $exitCode = 1
    $errorMessage = $_.Exception.Message
    [Console]::Error.WriteLine("ERROR: ST-Link action failed: $errorMessage")
}
finally {
    if ($null -ne $process) {
        try {
            if (-not $process.HasExited) { $process.Kill() }
            $process.Dispose()
        }
        catch { }
    }
    $endedUtc = [DateTime]::UtcNow
    Write-StlinkSummary
}

exit $exitCode
