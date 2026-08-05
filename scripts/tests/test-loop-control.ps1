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
