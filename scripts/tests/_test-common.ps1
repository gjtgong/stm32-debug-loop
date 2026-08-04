$script:failures = 0
function Assert-True([bool]$cond, [string]$msg) { if (-not $cond) { Write-Host "FAIL: $msg"; $script:failures++ } }
function Assert-Contains([string]$haystack, [string]$needle, [string]$msg) {
    if ($null -eq $haystack -or $haystack -notmatch [regex]::Escape($needle)) {
        Write-Host "FAIL: $msg (missing '$needle')"; $script:failures++ }
}
function Complete-Test([string]$name) {
    if ($script:failures -gt 0) { Write-Host "$name TEST_FAILED ($($script:failures) failures)"; exit 1 }
    Write-Host "$name TEST_OK"; exit 0
}
