# SPDX-License-Identifier: Apache-2.0
. "$PSScriptRoot/_test-common.ps1"
$profile = Join-Path $PSScriptRoot '..\..\profiles\atk-cnn647b.config.psd1'
$out = & powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $PSScriptRoot '..\run_debug_loop.ps1') `
    -Config $profile -Iterations 2 -DryRun -OutputDir "$PSScriptRoot\tmp-loop"
$outText = $out -join "`n"
Assert-Contains $outText 'ITER 1 DRY_RUN' 'iter 1 marker'
Assert-Contains $outText 'ITER 2 DRY_RUN' 'iter 2 marker'
Assert-Contains $outText 'LOOP_DONE' 'loop done marker'
Complete-Test 'TEST-LOOP'
