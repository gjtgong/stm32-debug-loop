# SPDX-License-Identifier: Apache-2.0
# Unit tests for the dashboard helpers (Get-DashboardData).
# No hardware; builds a fixture logs/ tree under a temp dir.
. "$PSScriptRoot/_test-common.ps1"
Import-Module (Join-Path $PSScriptRoot '..\lib\debug-loop.psm1') -Force

$tmp = Join-Path $PSScriptRoot 'tmp-dashboard'
if (Test-Path -LiteralPath $tmp) { Remove-Item -LiteralPath $tmp -Recurse -Force }
$logs = Join-Path $tmp 'logs'
New-Item -ItemType Directory -Force -Path (Join-Path $logs 'iteration-1'), (Join-Path $logs 'iteration-2') | Out-Null

$cfg = @{
    target  = @{ device='STM32N647'; core='cortex-m55'; apid=1; interface='SWD'; gdb_port=61234 }
    serial  = @{ console_port='COM11'; baud=115200 }
    project = @{ elf='C:\app.elf'; vector_table_address='0x34000400'; steady_state='' }
    loop    = @{ stop_when='consecutive_pass:2'; max_consecutive_fail=3 }
}

$itJson = @'
{"iteration":1,"build":"skipped","load":"main-hit","judge":{"status":"pass","reason":"regex check passed"},"gates":[{"type":"serial_regex","label":"串口打印确认","pass":true,"detail":"matched"}],"qualified":true,"reset":"stlink_hard_reset","reset_exit":0,"status":"pass"}
'@
[IO.File]::WriteAllText((Join-Path $logs 'iteration-1\iteration.json'), $itJson)
[IO.File]::WriteAllText((Join-Path $logs 'iteration-2\iteration.json'), $itJson.Replace('"iteration":1','"iteration":2'))
[IO.File]::WriteAllText((Join-Path $logs 'iteration-1\serial.json'), '{"port":"COM8"}')
[IO.File]::WriteAllText((Join-Path $logs 'iteration-2\serial.json'), '{"port":"COM7"}')
[IO.File]::WriteAllText((Join-Path $logs 'result.json'),
    '{"tool":"stm32-debug-loop","task_status":"success","criterion":"consecutive_pass:2","stop_reason":"success","iterations_run":2,"rounds":[]}')

$tasksPath = Join-Path $tmp 'tasks.json'
[IO.File]::WriteAllText($tasksPath, '{"tasks":[{"id":"a","title":"检查 BOOT","done":true},{"id":"b","title":"核对 COM 口","done":false}]}')

# --- success state ---
$d = Get-DashboardData -Config $cfg -LogsDir $logs -TasksPath $tasksPath -ProfileName 'atk-cnn647b'
Assert-True ($d.status -eq 'success') 'status success when result.json task_status=success'
Assert-True ($d.rounds.Count -eq 2) 'rounds count = 2'
Assert-True ($d.criterion -eq '连续 2 轮合格') 'criterion translated'
Assert-True ($d.board.device -eq 'STM32N647') 'board.device populated'
Assert-True ($d.board.console_port -eq 'COM7') 'board.console_port from latest serial.json'
Assert-True ($d.consecutive_pass -eq 2) 'consecutive_pass = 2'
Assert-True ($d.pipeline.Count -eq 5) 'pipeline has 5 stages'
Assert-True ($d.pipeline[1].state -eq 'done') 'load main-hit -> done'
Assert-True ($d.gates_summary.Count -eq 1) 'gates_summary from latest round'
Assert-True ($d.tasks.Count -eq 2) 'tasks parsed'
Assert-True ($d.tasks[0].done -eq $true) 'task done flag parsed'
Assert-True ($d.warnings.Count -eq 0) 'no warnings in clean fixture'

# --- running state (no result.json) ---
Remove-Item -LiteralPath (Join-Path $logs 'result.json') -Force
$d2 = Get-DashboardData -Config $cfg -LogsDir $logs -TasksPath $tasksPath
Assert-True ($d2.status -eq 'running') 'running when no result.json but iterations exist'
Assert-True ($d2.iterations_run -eq 2) 'iterations_run = 2 when running'

# --- current_stage from state.json while running ---
[IO.File]::WriteAllText((Join-Path $logs 'state.json'), '{"iteration":1,"stage":"judge"}')
$dState = Get-DashboardData -Config $cfg -LogsDir $logs -TasksPath $tasksPath
Assert-True ($dState.current_stage -eq '串口判定') 'current_stage mapped from state.json'

# --- not_run state (empty logs) ---
$emptyLogs = Join-Path $tmp 'logs-empty'
New-Item -ItemType Directory -Force -Path $emptyLogs | Out-Null
$d3 = Get-DashboardData -Config $cfg -LogsDir $emptyLogs -TasksPath $tasksPath
Assert-True ($d3.status -eq 'not_run') 'not_run when empty logs'
Assert-True ($d3.rounds.Count -eq 0) 'no rounds when empty'
Assert-True ($d3.board.console_port -eq 'COM11') 'console_port falls back to config when no serial.json'

# --- missing iteration.json in a dir -> unknown round + warning ---
New-Item -ItemType Directory -Force -Path (Join-Path $logs 'iteration-3') | Out-Null
$d4 = Get-DashboardData -Config $cfg -LogsDir $logs -TasksPath $tasksPath
Assert-True ($d4.rounds.Count -eq 3) 'missing iteration.json still yields a round'
Assert-True (@($d4.rounds | Where-Object { $_.status -eq 'unknown' }).Count -eq 1) 'missing iteration.json -> unknown round'
Assert-True ($d4.warnings.Count -ge 1) 'warning recorded for missing iteration.json'

# --- missing tasks.json -> warning ---
$d5 = Get-DashboardData -Config $cfg -LogsDir $logs -TasksPath (Join-Path $tmp 'nope.json')
Assert-True ($d5.tasks.Count -eq 0) 'missing tasks.json -> empty tasks'
Assert-True (($d5.warnings -join ' ') -match 'tasks.json not found') 'warning for missing tasks.json'

# --- corrupt iteration.json -> unknown round + warning (no throw) ---
$iCorrupt = Join-Path $logs 'iteration-4'
New-Item -ItemType Directory -Force -Path $iCorrupt | Out-Null
[IO.File]::WriteAllText((Join-Path $iCorrupt 'iteration.json'), '{ not valid json')
$dCorrupt = Get-DashboardData -Config $cfg -LogsDir $logs -TasksPath $tasksPath
Assert-True (@($dCorrupt.rounds | Where-Object { $_.status -eq 'unknown' }).Count -ge 2) 'corrupt iteration.json -> unknown round'
Assert-True (($dCorrupt.warnings -join ' ') -match 'iteration.json unreadable') 'warning for corrupt iteration.json'

# --- result.json task_status=fail -> status=fail ---
[IO.File]::WriteAllText((Join-Path $logs 'result.json'), '{"tool":"stm32-debug-loop","task_status":"fail","stop_reason":"max_consecutive_fail:3","iterations_run":2,"rounds":[]}')
$dFail = Get-DashboardData -Config $cfg -LogsDir $logs -TasksPath $tasksPath
Assert-True ($dFail.status -eq 'fail') 'result task_status=fail -> status=fail'
Assert-True ($dFail.stop_reason -eq 'max_consecutive_fail:3') 'stop_reason populated'

# --- corrupt result.json -> status=error ---
[IO.File]::WriteAllText((Join-Path $logs 'result.json'), '{ bad json')
$dErr = Get-DashboardData -Config $cfg -LogsDir $logs -TasksPath $tasksPath
Assert-True ($dErr.status -eq 'error') 'corrupt result.json -> status=error'

# --- Clear-StaleEvidence ---
$clearDir = Join-Path $tmp 'clear-test'
New-Item -ItemType Directory -Force -Path (Join-Path $clearDir 'iteration-1'), (Join-Path $clearDir 'iteration-2') | Out-Null
[IO.File]::WriteAllText((Join-Path $clearDir 'result.json'), '{}')
[IO.File]::WriteAllText((Join-Path $clearDir 'iteration-1\iteration.json'), '{}')
[IO.File]::WriteAllText((Join-Path $clearDir 'iteration-2\iteration.json'), '{}')
[IO.File]::WriteAllText((Join-Path $clearDir 'keep.raw'), 'x')
Clear-StaleEvidence -OutputDir $clearDir
Assert-True (-not (Test-Path -LiteralPath (Join-Path $clearDir 'result.json'))) 'result.json cleared'
Assert-True (-not (Test-Path -LiteralPath (Join-Path $clearDir 'iteration-1'))) 'iteration-1 cleared'
Assert-True (-not (Test-Path -LiteralPath (Join-Path $clearDir 'iteration-2'))) 'iteration-2 cleared'
Assert-True (Test-Path -LiteralPath (Join-Path $clearDir 'keep.raw')) 'non-iteration file preserved'

# --- ConvertTo-DashboardHtml ---
$template = Join-Path $PSScriptRoot '..\report-template.html'
$html = ConvertTo-DashboardHtml -Data $d -TemplatePath $template
Assert-Contains $html '板子状态' 'html contains 板子状态 panel title'
Assert-Contains $html '调试进度' 'html contains 调试进度 panel title'
Assert-Contains $html '待办任务' 'html contains 待办任务 panel title'
Assert-True ($html -notmatch '__DASHBOARD_DATA__') 'no leftover placeholder'
Assert-Contains $html "fetch('/data')" 'live polling present'
Assert-Contains $html '· 跳过' 'skipped stage rendered with label'
if ($html -match '<script type="application/json" id="data">([\s\S]*?)</script>') {
    $parsed = $matches[1] | ConvertFrom-Json
    Assert-True ($parsed.status -eq 'success') 'embedded JSON parses back to data model'
}
else { Assert-True $false 'embedded data JSON not found' }

# --- ConvertTo-DashboardHtml throw guards ---
$threw = $false
try { ConvertTo-DashboardHtml -Data $d -TemplatePath (Join-Path $tmp 'nope.html') | Out-Null } catch { $threw = $true }
Assert-True $threw 'missing template throws'

$noPlaceholder = Join-Path $tmp 'no-placeholder.html'
[IO.File]::WriteAllText($noPlaceholder, '<html><body>no placeholder</body></html>')
$threw = $false
try { ConvertTo-DashboardHtml -Data $d -TemplatePath $noPlaceholder | Out-Null } catch { $threw = $true }
Assert-True $threw 'missing placeholder throws'

# --- </script> in data is escaped and round-trips (no breakout) ---
$dScript = [ordered]@{ status = 'success'; evil = '</script>' }
$hScript = ConvertTo-DashboardHtml -Data $dScript -TemplatePath $template
if ($hScript -match '<script type="application/json" id="data">([\s\S]*?)</script>') {
    $parsedScript = $matches[1] | ConvertFrom-Json
    Assert-True ($parsedScript.evil -eq '</script>') 'escaped </script> round-trips (no breakout)'
}
else { Assert-True $false 'data script tag not found (breakout?)' }

Remove-Item -LiteralPath $tmp -Recurse -Force
Complete-Test 'TEST-BUILD-REPORT'
