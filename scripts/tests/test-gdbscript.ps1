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

# memory_dump gates: dump binary memory commands injected at the steady-state halt
$dmOut = Join-Path $PSScriptRoot 'tmp-load-dump.gdb'
New-GdbLoadScript -Config $cfg -TemplatePath (Join-Path $PSScriptRoot '..\gdb_load.gdb.tmpl') -OutputPath $dmOut `
    -SteadyState 'app_ready' `
    -DumpGates @(@{type='memory_dump';label='dma';region=@(@{start='0x24000000';length=0x1000;width=32})}) `
    -DumpDir $PSScriptRoot
$dmText = Get-Content -Raw -LiteralPath $dmOut
Assert-Contains $dmText 'dump binary memory "' 'dump binary memory command emitted'
Assert-Contains $dmText 'memory-dma.bin" 0x24000000 0x24001000' 'single region file + exclusive end address'
Assert-True ($dmText -notmatch [regex]::Escape('\\')) 'no backslashes in dump path'
Remove-Item -LiteralPath $dmOut -Force

# multi-region: numbered files, per-region ranges
$dmOut2 = Join-Path $PSScriptRoot 'tmp-load-dump2.gdb'
New-GdbLoadScript -Config $cfg -TemplatePath (Join-Path $PSScriptRoot '..\gdb_load.gdb.tmpl') -OutputPath $dmOut2 `
    -SteadyState 'app_ready' `
    -DumpGates @(@{type='memory_dump';label='dma';region=@(@{start='0x24000000';length=0x100;width=32},@{start='0x24000100';length=0x100;width=32})}) `
    -DumpDir $PSScriptRoot
$dmText2 = Get-Content -Raw -LiteralPath $dmOut2
Assert-Contains $dmText2 'memory-dma-0.bin" 0x24000000 0x24000100' 'region 0 dump range'
Assert-Contains $dmText2 'memory-dma-1.bin" 0x24000100 0x24000200' 'region 1 dump range'
Remove-Item -LiteralPath $dmOut2 -Force

# combined register reads + memory dumps share the halted steady-state window
$dmOut3 = Join-Path $PSScriptRoot 'tmp-load-dump3.gdb'
New-GdbLoadScript -Config $cfg -TemplatePath (Join-Path $PSScriptRoot '..\gdb_load.gdb.tmpl') -OutputPath $dmOut3 `
    -SteadyState 'app_ready' `
    -RegisterGates @(@{type='register_read';address='0x42000000';width=32;mask=0x400;expect=0x400}) `
    -DumpGates @(@{type='memory_dump';label='dma';region=@(@{start='0x24000000';length=0x100;width=32})}) `
    -DumpDir $PSScriptRoot
$dmText3 = Get-Content -Raw -LiteralPath $dmOut3
Assert-Contains $dmText3 'x/wx 0x42000000' 'register read present in combined script'
Assert-Contains $dmText3 'memory-dma.bin" 0x24000000 0x24000100' 'dump present after register reads in combined script'
Remove-Item -LiteralPath $dmOut3 -Force

Complete-Test 'TEST-GDBSCRIPT'
