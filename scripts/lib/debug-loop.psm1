# SPDX-License-Identifier: Apache-2.0
Set-StrictMode -Version 2.0

function Read-BoardConfig {
    [CmdletBinding()]
    param([Parameter(Mandatory=$true)][string]$Path)
    if (-not (Test-Path -LiteralPath $Path)) { throw "Config not found: $Path" }
    return (Import-PowerShellDataFile -LiteralPath $Path)
}

function Test-BoardConfig {
    [CmdletBinding()]
    [OutputType([string[]])]
    param([Parameter(Mandatory=$true)][hashtable]$Config)
    $errors = [System.Collections.Generic.List[string]]::new()
    if (-not $Config.ContainsKey('target')) { $errors.Add('missing [target]') }
    else {
        if (-not $Config.target.ContainsKey('apid')) { $errors.Add('missing target.apid') }
        if (-not $Config.target.ContainsKey('gdb_port')) { $errors.Add('missing target.gdb_port') }
    }
    if (-not $Config.ContainsKey('cube_programmer')) { $errors.Add('missing cube_programmer') }
    if (-not $Config.ContainsKey('project')) { $errors.Add('missing [project]') }
    else {
        if (-not $Config.project.ContainsKey('elf')) { $errors.Add('missing project.elf') }
        if (-not $Config.project.ContainsKey('vector_table_address')) { $errors.Add('missing project.vector_table_address') }
    }
    if (-not $Config.ContainsKey('serial')) { $errors.Add('missing [serial]') }
    else {
        if (-not $Config.serial.ContainsKey('console_port')) { $errors.Add('missing serial.console_port') }
        if (-not $Config.serial.ContainsKey('baud')) { $errors.Add('missing serial.baud') }
    }
    if (-not $Config.ContainsKey('reset')) { $errors.Add('missing [reset]') }
    else {
        if (-not $Config.reset.ContainsKey('method')) { $errors.Add('missing reset.method') }
    }
    if (-not $Config.ContainsKey('judgment')) { $errors.Add('missing [judgment]') }
    else {
        if (-not $Config.judgment.ContainsKey('expected_regex')) { $errors.Add('missing judgment.expected_regex') }
        if (-not $Config.judgment.ContainsKey('fail_regex')) { $errors.Add('missing judgment.fail_regex') }
        if (-not $Config.judgment.ContainsKey('capture_sec')) { $errors.Add('missing judgment.capture_sec') }
    }
    # Emit as a single array so callers always see a stable [string[]] contract
    # (even for a single error), regardless of pipeline enumeration.
    Write-Output -NoEnumerate @($errors)
}

function Resolve-GdbServerExe {
    [CmdletBinding()]
    param([hashtable]$Config)
    if ($Config.ContainsKey('gdb_server_exe') -and -not [string]::IsNullOrWhiteSpace([string]$Config.gdb_server_exe) -and (Test-Path -LiteralPath $Config.gdb_server_exe)) {
        return $Config.gdb_server_exe
    }
    # PATH lookup works on Windows and Linux (pwsh) when the tool is on PATH.
    $cmd = Get-Command 'ST-LINK_gdbserver' -ErrorAction SilentlyContinue
    if ($null -ne $cmd -and $cmd.CommandType -eq 'Application' -and -not [string]::IsNullOrWhiteSpace($cmd.Source)) { return $cmd.Source }
    # Windows fallback paths (unchanged)
    foreach ($root in @('C:\ST', 'C:\Program Files\STMicroelectronics')) {
        if (Test-Path -LiteralPath $root) {
            $hit = Get-ChildItem -Path $root -Recurse -Filter 'ST-LINK_gdbserver.exe' -ErrorAction SilentlyContinue |
                Select-Object -First 1
            if ($null -ne $hit) { return $hit.FullName }
        }
    }
    # Linux fallback paths (native binary has no .exe suffix)
    foreach ($root in @('/opt/ST', '/usr/local/bin', '/usr/bin')) {
        if (Test-Path -LiteralPath $root) {
            $hit = Get-ChildItem -Path $root -Recurse -Include 'ST-LINK_gdbserver', 'ST-LINK_gdbserver.exe' -ErrorAction SilentlyContinue |
                Where-Object { -not $_.PSIsContainer } | Select-Object -First 1
            if ($null -ne $hit) { return $hit.FullName }
        }
    }
    throw 'ST-LINK_gdbserver not found. Set gdb_server_exe in config or install STM32CubeIDE.'
}

function Resolve-GdbExe {
    [CmdletBinding()]
    param([hashtable]$Config)
    if ($Config.ContainsKey('gdb_exe') -and -not [string]::IsNullOrWhiteSpace([string]$Config.gdb_exe) -and (Test-Path -LiteralPath $Config.gdb_exe)) {
        return $Config.gdb_exe
    }
    # PATH lookup works on Windows and Linux (pwsh) when the tool is on PATH.
    $cmd = Get-Command 'arm-none-eabi-gdb' -ErrorAction SilentlyContinue
    if ($null -ne $cmd -and $cmd.CommandType -eq 'Application' -and -not [string]::IsNullOrWhiteSpace($cmd.Source)) { return $cmd.Source }
    # Windows fallback paths (unchanged)
    $candidates = @(
        'C:\Program Files (x86)\GNU Arm Embedded Toolchain\10 2021.10\bin\arm-none-eabi-gdb.exe',
        'C:\Program Files\GNU Arm Embedded Toolchain\10 2021.10\bin\arm-none-eabi-gdb.exe'
    )
    foreach ($c in $candidates) {
        if (Test-Path -LiteralPath $c) { return $c }
    }
    # Linux fallback paths
    $linuxCandidates = @(
        '/usr/bin/arm-none-eabi-gdb',
        '/usr/local/bin/arm-none-eabi-gdb',
        '/opt/gcc-arm-none-eabi/bin/arm-none-eabi-gdb',
        '/opt/arm-gnu-toolchain/bin/arm-none-eabi-gdb'
    )
    foreach ($c in $linuxCandidates) {
        if (Test-Path -LiteralPath $c) { return $c }
    }
    throw 'arm-none-eabi-gdb not found. Set gdb_exe in config.'
}

function New-GdbLoadScript {
    [CmdletBinding()]
    param(
        [hashtable]$Config,
        [Parameter(Mandatory=$true)][string]$TemplatePath,
        [Parameter(Mandatory=$true)][string]$OutputPath,
        [string]$SteadyState = '',
        [object[]]$RegisterGates = @(),
        [object[]]$DumpGates = @()
    )
    $template = Get-Content -Raw -LiteralPath $TemplatePath
    # gdb's command-line parser treats backslashes as escape sequences, so a
    # Windows path like C:\Users\... would be mangled to C:Users.... Normalize
    # to forward slashes for the file "..." line.
    $elf = $Config.project.elf -replace '\\', '/'

    # Steady-state block: when set, halt the app at a symbol/address after it
    # has reached the state we want to observe (deterministic register reads).
    $steadyBlock = ''
    if (-not [string]::IsNullOrWhiteSpace($SteadyState)) {
        $steadyBlock = "break $SteadyState"
    }
    # Register reads via gdb at the steady-state halt: one x/<sz>x per gate.
    $regReads = ''
    if ($steadyBlock -and $RegisterGates.Count -gt 0) {
        $lines = foreach ($g in $RegisterGates) {
            if ($g.ContainsKey('type') -and $g.type -eq 'register_read' -and $g.ContainsKey('address')) {
                $width = if ($g.ContainsKey('width')) { [int]$g.width } else { 32 }
                $sz = switch ($width) { 8 { 'b' } 16 { 'h' } default { 'w' } }
                # gdb examine: x/<size>x  (w=word, h=halfword, b=byte; trailing x = hex format)
                "x/${sz}x $($g.address)"
            }
        }
        $regReads = ($lines -join "`n")
    }
    # memory_dump via gdb: `dump binary memory` cannot create output files on GNU Arm
    # Embedded Toolchain 10.1 for Windows (fopen fails with EINVAL — real-HW verified).
    # Emit one `x/<N><w> <start>` per region instead: gdb prints the words to stdout,
    # which the loop captures and converts to a .bin on the host with
    # ConvertTo-Stm32BinaryDump (its regex handles gdb's "<symbol>" annotations).
    $dumpCmds = ''
    if ($steadyBlock -and $DumpGates.Count -gt 0) {
        $cmds = foreach ($g in $DumpGates) {
            if (-not ($g -is [hashtable]) -or -not $g.ContainsKey('type') -or $g.type -ne 'memory_dump' -or -not $g.ContainsKey('region')) { continue }
            $regions = @($g.region)
            for ($n = 0; $n -lt $regions.Count; $n++) {
                $r = $regions[$n]
                $start = ConvertTo-HexValue $r.start
                $len = ConvertTo-HexValue $r.length
                $width = if ($r.ContainsKey('width')) { [int]$r.width } else { 32 }
                $widthBytes = [int]($width / 8)
                $count = Get-Stm32ReadCount -Length $len -Width $width   # bytes, rounded to whole units
                $nwords = [long]($count / $widthBytes)
                $sz = switch ($width) { 8 { 'b' } 16 { 'h' } default { 'w' } }
                # gdb examine with count: x/<N><size>x <addr>
                "x/$nwords${sz}x 0x{0:X}" -f $start
            }
        }
        $dumpCmds = ($cmds -join "`n")
    }
    # reads and dumps share the halted steady-state window
    $readsAndDump = $regReads
    if (-not [string]::IsNullOrEmpty($dumpCmds)) {
        $readsAndDump = if ([string]::IsNullOrEmpty($regReads)) { $dumpCmds } else { $regReads + "`n" + $dumpCmds }
    }

    $script = $template.
        Replace('{{ELF}}', $elf).
        Replace('{{PORT}}', [string]$Config.target.gdb_port).
        Replace('{{VECTOR}}', $Config.project.vector_table_address).
        Replace('{{STEADY_STATE_BLOCK}}', $steadyBlock).
        Replace('{{REG_READS}}', $readsAndDump)
    # UTF-8 without BOM: Set-Content -Encoding UTF8 on Windows PowerShell 5.1
    # prepends a BOM, which makes gdb -batch -x <script> fail on line 1.
    [System.IO.File]::WriteAllText($OutputPath, $script)
    return $OutputPath
}

function Invoke-GdbLoad {
    [CmdletBinding()]
    param(
        [hashtable]$Config,
        [Parameter(Mandatory=$true)][string]$ScriptPath,
        [Parameter(Mandatory=$true)][string]$LogPath,
        [int]$TimeoutSec = 60
    )
    $ErrorActionPreference = 'Continue'
    $gdb = Resolve-GdbExe $Config
    $psi = [System.Diagnostics.ProcessStartInfo]::new()
    $psi.FileName = $gdb
    $psi.Arguments = "-batch -x `"$ScriptPath`""
    $psi.UseShellExecute = $false
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $proc = [System.Diagnostics.Process]::new()
    $proc.StartInfo = $psi
    try {
        [void]$proc.Start()
        $stdoutTask = $proc.StandardOutput.ReadToEndAsync()
        $stderrTask = $proc.StandardError.ReadToEndAsync()
        if (-not $proc.WaitForExit($TimeoutSec * 1000)) {
            $proc.Kill()
            $proc.WaitForExit()
        }
        $text = $stdoutTask.Result + $stderrTask.Result
    }
    finally {
        $proc.Dispose()
    }
    [System.IO.File]::WriteAllText($LogPath, $text)
    return $text
}

function ConvertTo-HexValue {
    [CmdletBinding()]
    param([Parameter(Mandatory=$true)][object]$Val)
    if ($Val -is [string]) {
        $s = $Val.Trim()
        if ($s -match '^0[xX]') { $s = $s.Substring(2) }
        return [Convert]::ToInt64($s, 16)
    }
    return [long]$Val
}

function Get-Stm32ReadValue {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory=$true)][string]$Text,
        [Parameter(Mandatory=$true)][string]$Address
    )
    # Parses STM32_Programmer_CLI "0x<addr> : <values>" lines. Returns the first
    # value on the requested address only; $null if the address is absent.
    $needle = $Address.ToLowerInvariant()
    foreach ($line in ($Text -split "`r?`n")) {
        if ($line -match '^\s*(0x[0-9A-Fa-f]+)\s*:\s*((?:(?:0x)?[0-9A-Fa-f]+[\s,]*)+)') {
            if ($matches[1].ToLowerInvariant() -eq $needle) {
                $values = @($matches[2] -split '[\s,]+' | Where-Object { $_ -ne '' })
                if ($values.Count -gt 0) {
                    return [Convert]::ToInt64(($values[0] -replace '^0x', ''), 16)
                }
            }
        }
    }
    return $null
}

function Test-MaskGate {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory=$true)][object]$Value,
        [Parameter(Mandatory=$true)][object]$Mask,
        [Parameter(Mandatory=$true)][object]$Expect
    )
    $v = ConvertTo-HexValue $Value
    $m = ConvertTo-HexValue $Mask
    $e = ConvertTo-HexValue $Expect
    return (($v -band $m) -eq $e)
}

function Test-RangeGate {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory=$true)][object]$Value,
        [Parameter(Mandatory=$true)][object]$Min,
        [Parameter(Mandatory=$true)][object]$Max
    )
    $v = ConvertTo-HexValue $Value
    $lo = ConvertTo-HexValue $Min
    $hi = ConvertTo-HexValue $Max
    return ($v -ge $lo -and $v -le $hi)
}

function Test-FileCheckGate {
    [CmdletBinding()]
    param([Parameter(Mandatory=$true)][hashtable]$Gate)
    # Host-side evidence gate (no target): file must exist; min_size and sha256
    # are optional additional checks. Returns [ordered]@{ pass; detail }.
    $result = [ordered]@{ pass = $false; detail = '' }
    if (-not $Gate.ContainsKey('path')) {
        $result.detail = 'file_check missing required key: path'
        return $result
    }
    $path = [string]$Gate.path
    if (-not (Test-Path -LiteralPath $path)) {
        $result.detail = "file not found: $path"
        return $result
    }
    $item = Get-Item -LiteralPath $path
    if ($item -is [System.IO.DirectoryInfo]) {
        $result.detail = "path is not a file: $path"
        return $result
    }
    if ($Gate.ContainsKey('min_size') -and [long]$Gate.min_size -gt 0) {
        if ($item.Length -lt [long]$Gate.min_size) {
            $result.detail = "size $($item.Length) < min_size $($Gate.min_size)"
            return $result
        }
    }
    if ($Gate.ContainsKey('sha256') -and -not [string]::IsNullOrWhiteSpace([string]$Gate.sha256)) {
        $expected = ([string]$Gate.sha256).Trim().ToLowerInvariant()
        $actual = (Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash.ToLowerInvariant()
        if ($actual -ne $expected) {
            $result.detail = "sha256 mismatch (got $actual)"
            return $result
        }
    }
    $result.pass = $true
    $result.detail = 'ok'
    return $result
}

function Get-TrailingConsecutiveCount {
    [CmdletBinding()]
    param(
        [object[]]$Rounds,
        [Parameter(Mandatory=$true)][bool]$Qualified
    )
    # Trailing rounds in $Rounds whose .qualified equals $Qualified.
    # $Qualified=$true counts consecutive passes (success criterion),
    # $false counts consecutive fails (SOP backstop). Empty list -> 0.
    if ($null -eq $Rounds) { return 0 }
    $count = 0
    for ($i = $Rounds.Count - 1; $i -ge 0; $i--) {
        if ([bool]$Rounds[$i].qualified -eq $Qualified) { $count++ }
        else { break }
    }
    return $count
}

function Get-SerialEvidenceMeta {
    [CmdletBinding()]
    param([Parameter(Mandatory=$true)][string]$RawPath)
    # Returns [ordered]@{ sha256; size } for a captured serial.raw so iteration.json
    # can record a fingerprint that makes later tampering detectable. $null if missing.
    if (-not (Test-Path -LiteralPath $RawPath)) { return $null }
    $hash = (Get-FileHash -LiteralPath $RawPath -Algorithm SHA256).Hash
    $size = (Get-Item -LiteralPath $RawPath).Length
    return [ordered]@{ sha256 = $hash; size = $size }
}

function ConvertTo-Stm32BinaryDump {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory=$true)][string]$Text,
        [Parameter(Mandatory=$true)][long]$StartAddress,
        [Parameter(Mandatory=$true)][long]$Length,
        [int]$Width = 32
    )
    if ($Length -lt 1) { return $null }
    $widthBytes = [int]($Width / 8)
    $bytes = New-Object byte[] $Length
    $covered = New-Object bool[] $Length
    foreach ($line in ($Text -split "`r?`n")) {
        # Optional " <symbol>" annotation: gdb x/ prints "0x<addr> <sym+off>:" when the
        # address is a known symbol (STM32_Programmer_CLI lines never have it).
        if ($line -match '^\s*(0x[0-9A-Fa-f]+)(?:\s+<[^>]*>)?\s*:\s*((?:(?:0x)?[0-9A-Fa-f]+[\s,]*)+)') {
            $base = [Convert]::ToInt64($matches[1], 16)
            $values = @($matches[2] -split '[\s,]+' | Where-Object { $_ -ne '' })
            for ($i = 0; $i -lt $values.Count; $i++) {
                $valAddr = $base + ($i * $widthBytes)
                $value = [Convert]::ToUInt32(($values[$i] -replace '^0x', ''), 16)
                # little-endian expansion (LSB first), Width = 8/16/32
                for ($b = 0; $b -lt $widthBytes; $b++) {
                    $off = $valAddr + $b - $StartAddress
                    if ($off -ge 0 -and $off -lt $Length) {
                        $bytes[$off] = [byte](($value -shr ($b * 8)) -band 0xFF)
                        $covered[$off] = $true
                    }
                }
            }
        }
    }
    for ($k = 0; $k -lt $Length; $k++) {
        if (-not $covered[$k]) { return $null }
    }
    return $bytes
}

function Read-WordAtOffset {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory=$true)][byte[]]$Bytes,
        [Parameter(Mandatory=$true)][int]$Offset,
        [int]$Width = 32
    )
    $widthBytes = [int]($Width / 8)
    if ($Offset -lt 0 -or ($Offset + $widthBytes) -gt $Bytes.Length) { return $null }
    $result = [long]0
    for ($i = $widthBytes - 1; $i -ge 0; $i--) {
        $result = ($result -shl 8) -bor [long]$Bytes[$Offset + $i]
    }
    return $result
}

function Test-MemoryExpectGate {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory=$true)][byte[]]$Bytes,
        [object[]]$Expect
    )
    if ($null -eq $Expect -or @($Expect).Count -eq 0) {
        return [ordered]@{ pass = $true; detail = 'no expectations' }
    }
    foreach ($e in @($Expect)) {
        if (-not $e.ContainsKey('offset') -or -not $e.ContainsKey('value')) {
            return [ordered]@{ pass = $false; detail = 'expect missing offset/value' }
        }
        $offset = [int](ConvertTo-HexValue $e.offset)
        $expected = ConvertTo-HexValue $e.value
        $expected = $expected -band 0xFFFFFFFFL   # normalize: config hex literals may parse as negative Int32 on PS 5.1
        $mask = if ($e.ContainsKey('mask')) { ConvertTo-HexValue $e.mask } else { 0xFFFFFFFF }
        $actual = Read-WordAtOffset -Bytes $Bytes -Offset $offset -Width 32
        if ($null -eq $actual) {
            return [ordered]@{ pass = $false; detail = ('offset 0x{0:X} out of range' -f $offset) }
        }
        $masked = $actual -band $mask
        if ($masked -ne $expected) {
            return [ordered]@{ pass = $false; detail = ('0x{0:X} (mask 0x{1:X}) != 0x{2:X}' -f $actual, $mask, $expected) }
        }
    }
    return [ordered]@{ pass = $true; detail = 'all expectations matched' }
}

function Test-MemoryDumpConfig {
    [CmdletBinding()]
    param([Parameter(Mandatory=$true)][hashtable]$Gate)
    $result = [ordered]@{ valid = $true; detail = '' }
    if (-not $Gate.ContainsKey('region') -or @($Gate.region).Count -eq 0) {
        $result.valid = $false; $result.detail = 'memory_dump missing required key: region'
        return $result
    }
    foreach ($r in @($Gate.region)) {
        if ($null -eq $r -or -not $r.ContainsKey('start') -or -not $r.ContainsKey('length')) {
            $result.valid = $false; $result.detail = 'region missing required key: start/length'
            return $result
        }
        if (([string]$r.start).Trim() -notmatch '^0[xX][0-9a-fA-F]+$') {
            $result.valid = $false; $result.detail = "region.start not hex: '$($r.start)'"
            return $result
        }
        $len = ConvertTo-HexValue $r.length
        if ($len -lt 1 -or $len -gt 1048576) {
            $result.valid = $false; $result.detail = "region.length out of range [1, 1048576]: $len"
            return $result
        }
        $width = if ($r.ContainsKey('width')) { [int]$r.width } else { 32 }
        if ($width -notin @(8, 16, 32)) {
            $result.valid = $false; $result.detail = "region.width not 8/16/32: $width"
            return $result
        }
        if ($r.ContainsKey('expect')) {
            foreach ($e in @($r.expect)) {
                if (-not $e.ContainsKey('offset') -or -not $e.ContainsKey('value')) {
                    $result.valid = $false; $result.detail = 'region.expect missing offset/value'
                    return $result
                }
                $off = ConvertTo-HexValue $e.offset
                if ($off -lt 0 -or $off -ge $len) {
                    $result.valid = $false; $result.detail = 'region.expect.offset out of [0, length)'
                    return $result
                }
            }
        }
    }
    if ($Gate.ContainsKey('timeout_sec')) {
        $t = [int]$Gate.timeout_sec
        if ($t -lt 1) {
            $result.valid = $false; $result.detail = "timeout_sec must be >= 1: $t"
            return $result
        }
    }
    return $result
}

function Test-SteadyStateEnabled {
    [CmdletBinding()]
    param(
        [string]$SteadyState,
        [int]$RegisterGateCount = 0,
        [int]$MemoryDumpGateCount = 0
    )
    return (-not [string]::IsNullOrWhiteSpace($SteadyState)) -and (($RegisterGateCount -gt 0) -or ($MemoryDumpGateCount -gt 0))
}

function ConvertTo-FileSafeName {
    [CmdletBinding()]
    param([Parameter(Mandatory=$true)][AllowEmptyString()][string]$Name, [string]$Fallback = 'region')
    $safe = ($Name -replace '[^A-Za-z0-9_-]', '-')
    if ([string]::IsNullOrWhiteSpace($safe)) { return $Fallback }
    return $safe
}

function New-MemoryDumpFilePath {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory=$true)][string]$Dir,
        [Parameter(Mandatory=$true)][hashtable]$Gate,
        [Parameter(Mandatory=$true)][int]$RegionIndex,
        [Parameter(Mandatory=$true)][int]$RegionCount
    )
    $label = 'region'
    if ($Gate.ContainsKey('label') -and -not [string]::IsNullOrWhiteSpace([string]$Gate.label)) {
        $label = [string]$Gate.label
    }
    $safe = ConvertTo-FileSafeName $label
    $fileName = if ($RegionCount -eq 1) { "memory-$safe.bin" } else { "memory-$safe-$RegionIndex.bin" }
    return [IO.Path]::GetFullPath((Join-Path $Dir $fileName))
}

function Get-Stm32ReadCount {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory=$true)][long]$Length,
        [Parameter(Mandatory=$true)][int]$Width
    )
    # STM32_Programmer_CLI -r<width> <addr> <count> counts in BYTES (verified on real
    # hardware: -r32 addr 1024 reads 1024 bytes), read at width granularity. Return the
    # byte count rounded up to a whole width unit so ConvertTo-Stm32BinaryDump can cover
    # every byte of Length (a trailing partial word is read, then truncated by Length).
    $widthBytes = [int]($Width / 8)
    return [long]([Math]::Ceiling([double]$Length / $widthBytes) * $widthBytes)
}

function Get-Prop {
    [CmdletBinding()]
    param($Obj, [Parameter(Mandatory=$true)][string]$Name, $Default = $null)
    if ($null -eq $Obj) { return $Default }
    try {
        $v = $Obj.$Name
        if ($null -eq $v) { return $Default }
        return $v
    }
    catch { return $Default }
}

function Get-PipelineStates {
    [CmdletBinding()]
    param($Round)
    $stages = @('编译', '烧录/运行', '串口判定', '证据门', '复位')
    $states = @('pending', 'pending', 'pending', 'pending', 'pending')
    if ($null -ne $Round) {
        $b = [string](Get-Prop $Round 'build')
        $states[0] = if ($b -eq 'skipped') { 'skipped' } elseif ($b -match 'fail') { 'fail' } elseif ($b -eq 'done') { 'done' } else { 'pending' }
        $l = [string](Get-Prop $Round 'load')
        $states[1] = if ($l -eq 'main-hit') { 'done' } elseif ($l -in @('error', 'disconnected')) { 'fail' } elseif ($l -eq 'loaded-unknown') { 'done' } else { 'pending' }
        $j = [string](Get-Prop $Round 'judge')
        $states[2] = if ($j -eq 'pass') { 'done' } elseif ($j -eq 'fail') { 'fail' } elseif ($j -eq 'visual-fallback') { 'skipped' } else { 'pending' }
        $states[3] = if ([bool](Get-Prop $Round 'qualified' $false)) { 'done' } else { 'fail' }
        $r = [string](Get-Prop $Round 'reset')
        $re = [int](Get-Prop $Round 'reset_exit' 0)
        $states[4] = if ($r -eq 'none') { 'skipped' } elseif ($re -eq 0) { 'done' } else { 'fail' }
    }
    $out = @()
    for ($i = 0; $i -lt $stages.Count; $i++) {
        $out += [ordered]@{ stage = $stages[$i]; state = $states[$i] }
    }
    return ,$out
}

function Get-DashboardData {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory=$true)][hashtable]$Config,
        [Parameter(Mandatory=$true)][string]$LogsDir,
        [string]$TasksPath = 'tasks.json',
        [string]$ProfileName = ''
    )
    $warnings = [System.Collections.Generic.List[string]]::new()

    $target = if ($Config.ContainsKey('target')) { $Config.target } else { @{} }
    $serialCfg = if ($Config.ContainsKey('serial')) { $Config.serial } else { @{} }
    $project = if ($Config.ContainsKey('project')) { $Config.project } else { @{} }
    $loopCfg = if ($Config.ContainsKey('loop')) { $Config.loop } else { @{} }

    $stopWhen = if ($loopCfg.ContainsKey('stop_when')) { [string]$loopCfg.stop_when } else { 'iterations' }
    $maxConsecutiveFail = if ($loopCfg.ContainsKey('max_consecutive_fail')) { [int]$loopCfg.max_consecutive_fail } else { 3 }

    $criterion = '跑满轮次'
    if ($stopWhen -eq 'first_pass') { $criterion = '首次合格' }
    elseif ($stopWhen -match '^consecutive_pass:(\d+)$') { $criterion = "连续 $($Matches[1]) 轮合格" }

    $board = [ordered]@{
        profile       = $ProfileName
        device        = if ($target.ContainsKey('device')) { [string]$target.device } else { '' }
        core          = if ($target.ContainsKey('core')) { [string]$target.core } else { '' }
        apid          = if ($target.ContainsKey('apid')) { [string]$target.apid } else { '' }
        interface     = if ($target.ContainsKey('interface')) { [string]$target.interface } else { '' }
        gdb_port      = if ($target.ContainsKey('gdb_port')) { [string]$target.gdb_port } else { '' }
        console_port  = if ($serialCfg.ContainsKey('console_port')) { [string]$serialCfg.console_port } else { '' }
        vector_table_address = if ($project.ContainsKey('vector_table_address')) { [string]$project.vector_table_address } else { '' }
        steady_state  = if ($project.ContainsKey('steady_state')) { [string]$project.steady_state } else { '' }
        elf           = if ($project.ContainsKey('elf')) { [string]$project.elf } else { '' }
        stop_when     = $stopWhen
        max_consecutive_fail = $maxConsecutiveFail
    }

    $iterDirs = @()
    if (Test-Path -LiteralPath $LogsDir) {
        $iterDirs = @(Get-ChildItem -LiteralPath $LogsDir -Directory -Filter 'iteration-*' -ErrorAction SilentlyContinue |
            ForEach-Object {
                $n = if ($_.Name -match '^iteration-(\d+)$') { [int]$Matches[1] } else { 0 }
                [pscustomobject]@{ Dir = $_; N = $n }
            } | Sort-Object N)
    }

    $hasRealIteration = $false
    $serialPort = ''
    $roundsList = [System.Collections.Generic.List[object]]::new()
    foreach ($it in $iterDirs) {
        $itJson = Join-Path $it.Dir.FullName 'iteration.json'
        # Track the actual serial port from serial.json (config console_port is only a
        # fallback; the real port used each round is recorded in serial.json's "port").
        $sjPath = Join-Path $it.Dir.FullName 'serial.json'
        if (Test-Path -LiteralPath $sjPath) {
            try {
                $sj = Get-Content -Raw -Encoding UTF8 -LiteralPath $sjPath | ConvertFrom-Json
                $sp = Get-Prop $sj 'port' $null
                if ($null -ne $sp -and [string]$sp) { $serialPort = [string]$sp }
            }
            catch { }
        }
        $iteration = $it.N; $build = ''; $load = ''; $judge = 'unknown'; $qualified = $false
        $status = 'unknown'; $reset = ''; $resetExit = 0; $gates = @(); $evidence = $it.Dir.Name
        if (Test-Path -LiteralPath $itJson) {
            $hasRealIteration = $true
            try {
                $obj = Get-Content -Raw -Encoding UTF8 -LiteralPath $itJson | ConvertFrom-Json
                $iteration = [int](Get-Prop $obj 'iteration' $it.N)
                $build = [string](Get-Prop $obj 'build')
                $load = [string](Get-Prop $obj 'load')
                $judgeObj = Get-Prop $obj 'judge' $null
                if ($null -ne $judgeObj) { $judge = [string](Get-Prop $judgeObj 'status' 'unknown') }
                $qualified = [bool](Get-Prop $obj 'qualified' $false)
                $status = [string](Get-Prop $obj 'status' 'unknown')
                $reset = [string](Get-Prop $obj 'reset')
                $resetExit = [int](Get-Prop $obj 'reset_exit' 0)
                $evidence = [string](Get-Prop $obj 'evidence' $it.Dir.Name)
                $gObj = Get-Prop $obj 'gates' $null
                if ($null -ne $gObj) {
                    $gates = @($gObj | ForEach-Object {
                        [ordered]@{ type = [string](Get-Prop $_ 'type'); label = [string](Get-Prop $_ 'label'); pass = [bool](Get-Prop $_ 'pass' $false); detail = [string](Get-Prop $_ 'detail') }
                    })
                }
            }
            catch { $warnings.Add("iteration.json unreadable: $itJson") }
        }
        else { $warnings.Add("missing iteration.json: $($it.Dir.Name)") }
        $roundsList.Add([ordered]@{
            iteration = $iteration; build = $build; load = $load; judge = $judge
            qualified = $qualified; status = $status; reset = $reset; reset_exit = $resetExit
            gates = $gates; evidence = $evidence
        })
    }
    $rounds = @($roundsList)
    if ($serialPort) { $board.console_port = $serialPort }

    $resultJson = Join-Path $LogsDir 'result.json'
    $result = $null
    $resultError = $false
    if (Test-Path -LiteralPath $resultJson) {
        try { $result = Get-Content -Raw -Encoding UTF8 -LiteralPath $resultJson | ConvertFrom-Json }
        catch { $resultError = $true; $warnings.Add("result.json unreadable: $resultJson") }
    }
    $status = 'not_run'
    $stopReason = ''
    $iterationsRun = $rounds.Count
    if ($resultError) { $status = 'error' }
    elseif ($null -ne $result) {
        $status = if ([string](Get-Prop $result 'task_status') -eq 'success') { 'success' } else { 'fail' }
        $stopReason = [string](Get-Prop $result 'stop_reason')
        $iterationsRun = [int](Get-Prop $result 'iterations_run' $rounds.Count)
    }
    elseif ($hasRealIteration) { $status = 'running' }

    # Current stage during a live run (written by run_debug_loop.ps1 as it steps).
    $currentStage = ''
    if ($status -eq 'running') {
        $stateJson = Join-Path $LogsDir 'state.json'
        if (Test-Path -LiteralPath $stateJson) {
            try {
                $st = Get-Content -Raw -Encoding UTF8 -LiteralPath $stateJson | ConvertFrom-Json
                $stageKey = [string](Get-Prop $st 'stage' $null)
                $stageMap = @{ build = '编译'; load = '烧录/运行'; judge = '串口判定'; gates = '证据门'; reset = '复位' }
                if ($stageKey -and $stageMap.ContainsKey($stageKey)) { $currentStage = $stageMap[$stageKey] }
            }
            catch { }
        }
    }

    $consecutivePass = if ($rounds.Count -gt 0) { Get-TrailingConsecutiveCount $rounds $true } else { 0 }
    $latest = if ($rounds.Count -gt 0) { $rounds[-1] } else { $null }
    $gatesSummary = @(if ($null -ne $latest) { $latest.gates } else { @() })
    $pipeline = Get-PipelineStates -Round $latest

    $tasks = @()
    if ($TasksPath -and (Test-Path -LiteralPath $TasksPath)) {
        try {
            $tj = Get-Content -Raw -Encoding UTF8 -LiteralPath $TasksPath | ConvertFrom-Json
            if ($null -ne $tj -and $tj.PSObject.Properties['tasks']) {
                foreach ($t in @($tj.tasks)) {
                    if ($null -eq $t) { continue }
                    $tasks += [ordered]@{
                        id    = [string](Get-Prop $t 'id')
                        title = [string](Get-Prop $t 'title')
                        done  = [bool](Get-Prop $t 'done' $false)
                        note  = [string](Get-Prop $t 'note')
                    }
                }
            }
        }
        catch { $warnings.Add("tasks.json unreadable: $TasksPath") }
    }
    elseif ($TasksPath) { $warnings.Add("tasks.json not found: $TasksPath") }

    return [ordered]@{
        generated_utc    = [DateTime]::UtcNow.ToString('o')
        status           = $status
        stop_reason      = $stopReason
        current_stage    = $currentStage
        criterion        = $criterion
        iterations_run   = $iterationsRun
        consecutive_pass = $consecutivePass
        board            = $board
        rounds           = $rounds
        pipeline         = $pipeline
        gates_summary    = $gatesSummary
        tasks            = $tasks
        warnings         = @($warnings)
    }
}

function ConvertTo-DashboardHtml {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory=$true)][object]$Data,
        [Parameter(Mandatory=$true)][string]$TemplatePath
    )
    if (-not (Test-Path -LiteralPath $TemplatePath)) { throw "template not found: $TemplatePath" }
    $template = [System.IO.File]::ReadAllText($TemplatePath)
    if (-not $template.Contains('__DASHBOARD_DATA__')) { throw 'template missing __DASHBOARD_DATA__ placeholder' }
    $json = $Data | ConvertTo-Json -Depth 8
    # Prevent an injected "</script>" in data from closing the script tag.
    $json = $json.Replace('</', '<\/')
    return $template.Replace('__DASHBOARD_DATA__', $json)
}

function Clear-StaleEvidence {
    [CmdletBinding()]
    param([Parameter(Mandatory=$true)][string]$OutputDir)
    # Remove the previous run's summary + iteration dirs so the dashboard reflects
    # THIS run (shows "running", not a stale "success") from the first iteration on.
    Get-ChildItem -LiteralPath $OutputDir -Filter 'result.json' -File -ErrorAction SilentlyContinue | Remove-Item -Force
    Get-ChildItem -LiteralPath $OutputDir -Filter 'state.json' -File -ErrorAction SilentlyContinue | Remove-Item -Force
    Get-ChildItem -LiteralPath $OutputDir -Directory -Filter 'iteration-*' -ErrorAction SilentlyContinue | Remove-Item -Recurse -Force -ErrorAction SilentlyContinue
}

Export-ModuleMember -Function Read-BoardConfig, Test-BoardConfig, Resolve-GdbServerExe, Resolve-GdbExe, New-GdbLoadScript, Invoke-GdbLoad, ConvertTo-HexValue, Get-Stm32ReadValue, Test-MaskGate, Test-RangeGate, Test-FileCheckGate, Get-TrailingConsecutiveCount, Get-SerialEvidenceMeta, ConvertTo-Stm32BinaryDump, Read-WordAtOffset, Test-MemoryExpectGate, Test-MemoryDumpConfig, Test-SteadyStateEnabled, ConvertTo-FileSafeName, New-MemoryDumpFilePath, Get-Stm32ReadCount, Get-DashboardData, ConvertTo-DashboardHtml, Clear-StaleEvidence
