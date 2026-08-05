# SPDX-License-Identifier: Apache-2.0
. "$PSScriptRoot/_test-common.ps1"
Import-Module (Join-Path $PSScriptRoot '..\lib\debug-loop.psm1') -Force

# 临时 config
$tmp = Join-Path $PSScriptRoot 'tmp-config.psd1'
@'
@{
    target = @{ device='T'; apid=1; gdb_port=61234; serial='' }
    cube_programmer = 'C:\ST\bin'
    project = @{ elf='E:\a.elf'; vector_table_address='0x34000400' }
    serial = @{ console_port='COM3'; baud=115200 }
    judgment = @{ expected_regex=''; fail_regex='HardFault'; capture_sec=15 }
    reset = @{ method='stlink_hard_reset' }
}
'@ | Set-Content -LiteralPath $tmp -Encoding UTF8

$cfg = Read-BoardConfig $tmp
Assert-True ($cfg.project.vector_table_address -eq '0x34000400') 'config parse vector_table_address'
$errs = Test-BoardConfig $cfg
Assert-True ($errs.Count -eq 0) "valid config has no errors: $($errs -join ';')"

$bad = @{ target=@{} }
$errs2 = Test-BoardConfig $bad
Assert-True ($errs2.Count -gt 0) 'invalid config reports errors'

# A config missing the required [reset] section must report an error.
$noReset = @{
    target = @{ apid=1; gdb_port=61234 }
    cube_programmer = 'C:\ST\bin'
    project = @{ elf='E:\a.elf'; vector_table_address='0x34000400' }
    serial = @{ console_port='COM3'; baud=115200 }
    judgment = @{ expected_regex=''; fail_regex='HardFault'; capture_sec=15 }
}
$errs3 = Test-BoardConfig $noReset
Assert-True ($errs3.Count -gt 0) 'config missing [reset] reports errors'

# New-GdbLoadScript must produce a BOM-free gdb script (a UTF-8 BOM breaks
# gdb -batch -x <script> on line 1).
$tpl = Join-Path $PSScriptRoot 'tmp-gdb.tpl'
@'
target remote :{{PORT}}
file {{ELF}}
set $vtable = {{VECTOR}}
load
'@ | Set-Content -LiteralPath $tpl -Encoding ASCII
$gdbOut = Join-Path $PSScriptRoot 'tmp-gdb.gdb'
$null = New-GdbLoadScript $cfg $tpl $gdbOut
$bytes = [System.IO.File]::ReadAllBytes($gdbOut)
$isBom = ($bytes.Length -ge 3 -and $bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF)
Assert-True (-not $isBom) 'gdb load script has no UTF-8 BOM'
Remove-Item -LiteralPath $tpl -Force
Remove-Item -LiteralPath $gdbOut -Force

Remove-Item -LiteralPath $tmp -Force
Complete-Test 'TEST-CONFIG'
