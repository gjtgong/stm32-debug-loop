# SPDX-License-Identifier: Apache-2.0
. "$PSScriptRoot/_test-common.ps1"
$profile = Join-Path $PSScriptRoot '..\..\profiles\atk-cnn647b.config.psd1'
$out = & powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $PSScriptRoot '..\run_debug_loop.ps1') `
    -Config $profile -Iterations 2 -DryRun -OutputDir "$PSScriptRoot\tmp-loop"
$outText = $out -join "`n"
Assert-Contains $outText 'ITER 1 DRY_RUN' 'iter 1 marker'
Assert-Contains $outText 'ITER 2 DRY_RUN' 'iter 2 marker'
Assert-Contains $outText 'LOOP_DONE' 'loop done marker'

# A config with evidence_check + loop.stop_when must parse and DryRun cleanly
# (ASCII-only psd1 to avoid BOM issues in the temp file).
$tmpCfg = Join-Path $PSScriptRoot 'tmp-loop-evidence.psd1'
@'
@{
    target = @{ device='T'; apid=1; gdb_port=61234; serial='' }
    cube_programmer = 'C:\ST\bin'
    project = @{ elf='E:\a.elf'; vector_table_address='0x34000400' }
    serial = @{ console_port='COM3'; baud=115200 }
    judgment = @{ expected_regex='boot'; fail_regex='HardFault'; capture_sec=5 }
    reset = @{ method='none' }
    evidence_check = @(
        @{ type='serial_regex'; expected='boot'; fail='HardFault'; label='booted' },
        @{ type='register_read'; address='0x42000000'; width=32; mask=0x400; expect=0x400; label='regtest' }
    )
    loop = @{ stop_when='consecutive_pass:2' }
}
'@ | Set-Content -LiteralPath $tmpCfg -Encoding ASCII
$out2 = & powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $PSScriptRoot '..\run_debug_loop.ps1') `
    -Config $tmpCfg -Iterations 2 -DryRun -OutputDir "$PSScriptRoot\tmp-loop-ev"
$out2Text = $out2 -join "`n"
Assert-Contains $out2Text 'ITER 1 DRY_RUN' 'evidence config iter 1 marker'
Assert-Contains $out2Text 'ITER 2 DRY_RUN' 'evidence config iter 2 marker'
Assert-Contains $out2Text 'LOOP_DONE' 'evidence config loop done marker'
Remove-Item -LiteralPath $tmpCfg -Force
Remove-Item -LiteralPath "$PSScriptRoot\tmp-loop-ev" -Recurse -Force -ErrorAction SilentlyContinue
Remove-Item -LiteralPath "$PSScriptRoot\tmp-loop" -Recurse -Force -ErrorAction SilentlyContinue

# A config with loop.max_consecutive_fail must parse and DryRun cleanly (regression)
$tmpCfgF = Join-Path $PSScriptRoot 'tmp-loop-maxfail.psd1'
@'
@{
    target = @{ device='T'; apid=1; gdb_port=61234; serial='' }
    cube_programmer = 'C:\ST\bin'
    project = @{ elf='E:\a.elf'; vector_table_address='0x34000400' }
    serial = @{ console_port='COM3'; baud=115200 }
    judgment = @{ expected_regex='boot'; fail_regex='HardFault'; capture_sec=5 }
    reset = @{ method='none' }
    loop = @{ stop_when='iterations'; max_consecutive_fail=2 }
}
'@ | Set-Content -LiteralPath $tmpCfgF -Encoding ASCII
$out3 = & powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $PSScriptRoot '..\run_debug_loop.ps1') `
    -Config $tmpCfgF -Iterations 2 -DryRun -OutputDir "$PSScriptRoot\tmp-loop-mf"
$out3Text = $out3 -join "`n"
Assert-Contains $out3Text 'ITER 1 DRY_RUN' 'max_consecutive_fail config iter 1 marker'
Assert-Contains $out3Text 'ITER 2 DRY_RUN' 'max_consecutive_fail config iter 2 marker'
Assert-Contains $out3Text 'LOOP_DONE' 'max_consecutive_fail config loop done marker'
Remove-Item -LiteralPath $tmpCfgF -Force
Remove-Item -LiteralPath "$PSScriptRoot\tmp-loop-mf" -Recurse -Force -ErrorAction SilentlyContinue

# A config with a negative max_consecutive_fail must be rejected (non-zero exit)
$tmpCfgBad = Join-Path $PSScriptRoot 'tmp-loop-badfail.psd1'
@'
@{
    target = @{ device='T'; apid=1; gdb_port=61234; serial='' }
    cube_programmer = 'C:\ST\bin'
    project = @{ elf='E:\a.elf'; vector_table_address='0x34000400' }
    serial = @{ console_port='COM3'; baud=115200 }
    judgment = @{ expected_regex='boot'; fail_regex='HardFault'; capture_sec=5 }
    reset = @{ method='none' }
    loop = @{ stop_when='iterations'; max_consecutive_fail=-1 }
}
'@ | Set-Content -LiteralPath $tmpCfgBad -Encoding ASCII
$badOut = & powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $PSScriptRoot '..\run_debug_loop.ps1') `
    -Config $tmpCfgBad -Iterations 1 -DryRun -OutputDir "$PSScriptRoot\tmp-loop-bad" 2>&1
Assert-True ($LASTEXITCODE -ne 0) 'negative max_consecutive_fail rejected'
Remove-Item -LiteralPath $tmpCfgBad -Force
Remove-Item -LiteralPath "$PSScriptRoot\tmp-loop-bad" -Recurse -Force -ErrorAction SilentlyContinue

# A config with a memory_dump evidence gate must parse and DryRun cleanly (regression)
$tmpCfgM = Join-Path $PSScriptRoot 'tmp-loop-memdump.psd1'
@'
@{
    target = @{ device='T'; apid=1; gdb_port=61234; serial='' }
    cube_programmer = 'C:\ST\bin'
    project = @{ elf='E:\a.elf'; vector_table_address='0x34000400' }
    serial = @{ console_port='COM3'; baud=115200 }
    judgment = @{ expected_regex='boot'; fail_regex='HardFault'; capture_sec=5 }
    reset = @{ method='none' }
    evidence_check = @(
        @{ type='memory_dump'; label='buf'; region=@( @{ start='0x24000000'; length=0x100; width=32 } ) }
    )
    loop = @{ stop_when='iterations' }
}
'@ | Set-Content -LiteralPath $tmpCfgM -Encoding ASCII
$outM = & powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $PSScriptRoot '..\run_debug_loop.ps1') `
    -Config $tmpCfgM -Iterations 2 -DryRun -OutputDir "$PSScriptRoot\tmp-loop-md"
$outMText = $outM -join "`n"
Assert-Contains $outMText 'ITER 1 DRY_RUN' 'memory_dump config iter 1 marker'
Assert-Contains $outMText 'ITER 2 DRY_RUN' 'memory_dump config iter 2 marker'
Assert-Contains $outMText 'LOOP_DONE' 'memory_dump config loop done marker'
Remove-Item -LiteralPath $tmpCfgM -Force
Remove-Item -LiteralPath "$PSScriptRoot\tmp-loop-md" -Recurse -Force -ErrorAction SilentlyContinue

Complete-Test 'TEST-LOOP'
