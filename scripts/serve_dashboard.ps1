# SPDX-License-Identifier: Apache-2.0
<#
.SYNOPSIS
Serve the live dashboard at http://localhost:<Port>/ (zero third-party deps,
uses .NET HttpListener). The page polls /data every 2s and re-renders in place,
so it shows real-time progress while run_debug_loop.ps1 writes new evidence.
Ctrl+C to stop.
#>
[CmdletBinding()]
param(
    [int]$Port = 8765,
    [Parameter(Mandatory=$true)][string]$Config,
    [string]$LogsDir = 'logs',
    [string]$Tasks = ''
)
Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'

Import-Module (Join-Path $PSScriptRoot 'lib\debug-loop.psm1') -Force
$cfg = Read-BoardConfig $Config

# Default tasks.json to the repo root (script is in scripts/), not the cwd.
if (-not $Tasks) { $Tasks = Join-Path (Split-Path $PSScriptRoot -Parent) 'tasks.json' }
$profileName = [IO.Path]::GetFileNameWithoutExtension($Config)
$templatePath = Join-Path $PSScriptRoot 'report-template.html'

$listener = [System.Net.HttpListener]::new()
$listener.Prefixes.Add("http://localhost:$Port/")
$listener.Start()
Write-Output "DASHBOARD_READY http://localhost:$Port/  (Ctrl+C to stop; LogsDir=$LogsDir)"

while ($listener.IsListening) {
    $ctx = $listener.GetContext()
    $req = $ctx.Request
    $res = $ctx.Response
    $body = ''
    try {
        # Never cache: the page and data are regenerated on every request.
        $res.Headers['Cache-Control'] = 'no-store'
        $path = $req.Url.AbsolutePath
        if ($path -eq '/data') {
            $data = Get-DashboardData -Config $cfg -LogsDir $LogsDir -TasksPath $Tasks -ProfileName $profileName
            $body = $data | ConvertTo-Json -Depth 8
            $res.ContentType = 'application/json; charset=utf-8'
        }
        elseif ($path -eq '/' -or $path -eq '/index.html') {
            $data = Get-DashboardData -Config $cfg -LogsDir $LogsDir -TasksPath $Tasks -ProfileName $profileName
            $body = ConvertTo-DashboardHtml -Data $data -TemplatePath $templatePath
            $res.ContentType = 'text/html; charset=utf-8'
        }
        else {
            $res.StatusCode = 404
            $body = 'Not Found'
            $res.ContentType = 'text/plain; charset=utf-8'
        }
        $bytes = [System.Text.Encoding]::UTF8.GetBytes($body)
        $res.ContentLength64 = $bytes.Length
        $res.OutputStream.Write($bytes, 0, $bytes.Length)
    }
    catch {
        try {
            $res.StatusCode = 500
            $err = [System.Text.Encoding]::UTF8.GetBytes("server error: $($_.Exception.Message)")
            $res.ContentLength64 = $err.Length
            $res.OutputStream.Write($err, 0, $err.Length)
        }
        catch { }
    }
    finally {
        $res.OutputStream.Close()
    }
}
