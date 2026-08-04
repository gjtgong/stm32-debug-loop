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
Assert-Contains $text 'C:/Users' 'elf path forward-slashed'
Assert-True ($text -notmatch [regex]::Escape('\\')) 'no backslashes in gdb script'
Assert-True ($text -notmatch '\{\{') 'no leftover placeholders'
Remove-Item -LiteralPath $out -Force
Complete-Test 'TEST-GDBSCRIPT'
