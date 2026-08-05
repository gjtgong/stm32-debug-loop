# SPDX-License-Identifier: Apache-2.0
. "$PSScriptRoot/_test-common.ps1"
$profile = Join-Path $PSScriptRoot '..\..\profiles\atk-cnn647b.config.psd1'
$out = & powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $PSScriptRoot '..\preflight.ps1') `
    -Config $profile -DryRun
$outText = $out -join "`n"
Assert-Contains $outText 'PREFLIGHT config PASS' 'config check pass'
Assert-Contains $outText 'PREFLIGHT elf PASS' 'elf check pass'
Assert-Contains $outText 'PREFLIGHT_OK' 'preflight ok marker'

# bad config: missing ELF -> hard fail on check 2 even in dry-run
$tmpCfg = Join-Path $PSScriptRoot 'tmp-preflight-bad.psd1'
@'
@{
    target = @{ device='T'; apid=1; gdb_port=61234; serial='' }
    cube_programmer = 'C:\ST\bin'
    project = @{ elf='C:\Windows\System32\no-such-file-xyz.elf'; vector_table_address='0x34000400' }
    serial = @{ console_port=''; baud=115200 }
    judgment = @{ expected_regex=''; fail_regex=''; capture_sec=5 }
    reset = @{ method='none' }
}
'@ | Set-Content -LiteralPath $tmpCfg -Encoding ASCII
$out2 = & powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $PSScriptRoot '..\preflight.ps1') `
    -Config $tmpCfg -DryRun
$out2Text = $out2 -join "`n"
Assert-Contains $out2Text 'PREFLIGHT elf FAIL' 'elf check fail on missing ELF'
Assert-Contains $out2Text 'PREFLIGHT_FAIL' 'preflight fail marker'
Remove-Item -LiteralPath $tmpCfg -Force

# broken (unparseable) config -> clean failure path, no crash in the checks after config
$badCfg = Join-Path $PSScriptRoot 'tmp-preflight-broken.psd1'
'this is not a psd1 {' | Set-Content -LiteralPath $badCfg -Encoding ASCII
$out3 = & powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $PSScriptRoot '..\preflight.ps1') `
    -Config $badCfg -DryRun
$out3Text = $out3 -join "`n"
Assert-Contains $out3Text 'PREFLIGHT config FAIL' 'broken config reports config fail'
Assert-Contains $out3Text 'PREFLIGHT_FAIL' 'broken config preflight fail marker'
Assert-True ($out3Text -notmatch 'PropertyNotFoundException') 'no strict-mode crash on broken config'
Remove-Item -LiteralPath $badCfg -Force
Complete-Test 'TEST-PREFLIGHT'
