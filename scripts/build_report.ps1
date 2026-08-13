# SPDX-License-Identifier: Apache-2.0
<#
.SYNOPSIS
Generate a self-contained dashboard (report.html) from logs/ evidence, board
config, and an optional manual task list. Pure file I/O — no hardware.
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory=$true)][string]$Config,
    [string]$LogsDir = 'logs',
    [string]$Tasks = '',
    [string]$Output = 'logs\report.html',
    [switch]$DryRun
)
Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'

Import-Module (Join-Path $PSScriptRoot 'lib\debug-loop.psm1') -Force
$cfg = Read-BoardConfig $Config

# Default tasks.json to the repo root (script is in scripts/), not the cwd.
if (-not $Tasks) { $Tasks = Join-Path (Split-Path $PSScriptRoot -Parent) 'tasks.json' }

$profileName = [IO.Path]::GetFileNameWithoutExtension($Config)
$data = Get-DashboardData -Config $cfg -LogsDir $LogsDir -TasksPath $Tasks -ProfileName $profileName

if ($DryRun) {
    Write-Output ("DRY_RUN status={0} rounds={1} output={2}" -f $data.status, $data.rounds.Count, $Output)
    exit 0
}

$outDir = Split-Path -Parent $Output
if ($outDir -and -not (Test-Path -LiteralPath $outDir)) { New-Item -ItemType Directory -Force -Path $outDir | Out-Null }

$templatePath = Join-Path $PSScriptRoot 'report-template.html'
$html = ConvertTo-DashboardHtml -Data $data -TemplatePath $templatePath
[System.IO.File]::WriteAllText($Output, $html)
Write-Output ("REPORT_OK status={0} output={1}" -f $data.status, $Output)
