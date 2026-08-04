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

Remove-Item -LiteralPath $tmp -Force
Complete-Test 'TEST-CONFIG'
