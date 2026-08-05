# SPDX-License-Identifier: Apache-2.0
. "$PSScriptRoot/_test-common.ps1"
$isWin = [Environment]::OSVersion.Platform -eq [PlatformID]::Win32NT
if ($isWin) {
    $profile = Join-Path $PSScriptRoot '..\..\profiles\atk-cnn647b.config.psd1'
}
else {
    # Linux: the resolver needs a gdbserver binary that exists on disk, so stub one in a temp dir.
    $tmpGs = Join-Path $PSScriptRoot 'tmp-gdbserver'
    New-Item -ItemType Directory -Force -Path $tmpGs | Out-Null
    Copy-Item '/bin/true' (Join-Path $tmpGs 'ST-LINK_gdbserver') -Force
    $profile = Join-Path $tmpGs 'cfg.psd1'
    @"
@{
    target = @{ device='STM32N647'; core='cortex-m55'; apid=1; interface='SWD'; gdb_port=61234; serial='52FF00000000000000000000' }
    cube_programmer = '$PSScriptRoot'
    gdb_server_exe  = '$(Join-Path $tmpGs 'ST-LINK_gdbserver')'
    gdb_exe = ''
    external_loader = '/tmp/fake-loader.stldr'
    serial = @{ console_port=''; baud=115200 }
    project = @{ elf=''; vector_table_address='0x34000400' }
    judgment = @{ expected_regex='x'; fail_regex='y'; capture_sec=5 }
    reset = @{ method='none' }
}
"@ | Set-Content -LiteralPath $profile -Encoding ASCII
}
$out = & powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $PSScriptRoot '..\gdb_server.ps1') `
    -Config $profile -DryRun -LogFile "$PSScriptRoot\tmp-gdb.log"
$outText = $out -join "`n"
Assert-Contains $outText 'GDBSERVER_DRY_RUN' 'dry run marker'
Assert-Contains $outText '-p 61234' 'port arg'
Assert-Contains $outText '-d -k -m 1' 'swd + under-reset + apid args'
Assert-Contains $outText '-cp "' 'cubeprogrammer arg'
Assert-Contains $outText '-i 52FF' 'serial arg'
Assert-Contains $outText '-el "' 'el arg'
Assert-Contains $outText '-f "' 'log file arg'
if (-not $isWin) { Remove-Item -LiteralPath $tmpGs -Recurse -Force }
Complete-Test 'TEST-GDBSERVER'
