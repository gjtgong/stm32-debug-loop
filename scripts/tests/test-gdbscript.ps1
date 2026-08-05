# SPDX-License-Identifier: Apache-2.0
. "$PSScriptRoot/_test-common.ps1"
Import-Module (Join-Path $PSScriptRoot '..\lib\debug-loop.psm1') -Force
$profile = Join-Path $PSScriptRoot '..\..\profiles\atk-cnn647b.config.psd1'
$cfg = Read-BoardConfig $profile
$out = Join-Path $PSScriptRoot 'tmp-load.gdb'
New-GdbLoadScript -Config $cfg -TemplatePath (Join-Path $PSScriptRoot '..\gdb_load.gdb.tmpl') -OutputPath $out
$text = Get-Content -Raw -LiteralPath $out
Assert-Contains $text '05_Serial_Appli.elf' 'elf path substituted'
Assert-Contains $text 'localhost:61234' 'port substituted'
Assert-Contains $text '0x34000400' 'vector base substituted'
Assert-Contains $text '(0x34000400+4)' 'vector+4 expression'
Assert-Contains $text 'C:/path/to' 'elf path forward-slashed'
Assert-True ($text -notmatch [regex]::Escape('\\')) 'no backslashes in gdb script'
Assert-True ($text -notmatch '\{\{') 'no leftover placeholders'

# steady-state mode: steady break + register reads injected
$ssOut = Join-Path $PSScriptRoot 'tmp-load-ss.gdb'
New-GdbLoadScript -Config $cfg -TemplatePath (Join-Path $PSScriptRoot '..\gdb_load.gdb.tmpl') -OutputPath $ssOut `
    -SteadyState 'app_ready' -RegisterGates @(@{type='register_read';address='0x42000000';width=32;mask=0x400;expect=0x400})
$ssText = Get-Content -Raw -LiteralPath $ssOut
Assert-Contains $ssText 'break app_ready' 'steady-state break injected'
Assert-Contains $ssText 'x/wx 0x42000000' '32-bit register read -> x/wx'
Assert-True ($text -notmatch 'x/wx') 'no register reads without gates'
Remove-Item -LiteralPath $ssOut -Force

# width variants -> x/hx / x/bx
$ssOut2 = Join-Path $PSScriptRoot 'tmp-load-ss2.gdb'
New-GdbLoadScript -Config $cfg -TemplatePath (Join-Path $PSScriptRoot '..\gdb_load.gdb.tmpl') -OutputPath $ssOut2 `
    -SteadyState 's' -RegisterGates @(
        @{type='register_read';address='0x42000000';width=16;mask=0xFF;expect=0x400},
        @{type='register_read';address='0x42000004';width=8})
$ssText2 = Get-Content -Raw -LiteralPath $ssOut2
Assert-Contains $ssText2 'x/hx 0x42000000' '16-bit register read -> x/hx'
Assert-Contains $ssText2 'x/bx 0x42000004' '8-bit register read -> x/bx'
Remove-Item -LiteralPath $ssOut2 -Force

Remove-Item -LiteralPath $out -Force
Complete-Test 'TEST-GDBSCRIPT'
