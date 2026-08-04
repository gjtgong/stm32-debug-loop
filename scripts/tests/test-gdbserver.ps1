# SPDX-License-Identifier: Apache-2.0
. "$PSScriptRoot/_test-common.ps1"
$profile = Join-Path $PSScriptRoot '..\..\profiles\atk-cnn647b.config.psd1'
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
Complete-Test 'TEST-GDBSERVER'
