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
    if (-not $Config.ContainsKey('judgment')) { $errors.Add('missing [judgment]') }
    return $errors
}

function Resolve-GdbServerExe {
    [CmdletBinding()]
    param([hashtable]$Config)
    if ($Config.ContainsKey('gdb_server_exe') -and (Test-Path -LiteralPath $Config.gdb_server_exe)) {
        return $Config.gdb_server_exe
    }
    foreach ($root in @('C:\ST', 'C:\Program Files\STMicroelectronics')) {
        if (Test-Path -LiteralPath $root) {
            $hit = Get-ChildItem -Path $root -Recurse -Filter 'ST-LINK_gdbserver.exe' -ErrorAction SilentlyContinue |
                Select-Object -First 1
            if ($null -ne $hit) { return $hit.FullName }
        }
    }
    throw 'ST-LINK_gdbserver.exe not found. Set gdb_server_exe in config or install STM32CubeIDE.'
}

function Resolve-GdbExe {
    [CmdletBinding()]
    param([hashtable]$Config)
    if ($Config.ContainsKey('gdb_exe') -and (Test-Path -LiteralPath $Config.gdb_exe)) {
        return $Config.gdb_exe
    }
    $candidates = @(
        'C:\Program Files (x86)\GNU Arm Embedded Toolchain\10 2021.10\bin\arm-none-eabi-gdb.exe',
        'C:\Program Files\GNU Arm Embedded Toolchain\10 2021.10\bin\arm-none-eabi-gdb.exe'
    )
    foreach ($c in $candidates) {
        if (Test-Path -LiteralPath $c) { return $c }
    }
    throw 'arm-none-eabi-gdb.exe not found. Set gdb_exe in config.'
}

function New-GdbLoadScript {
    [CmdletBinding()]
    param(
        [hashtable]$Config,
        [Parameter(Mandatory=$true)][string]$TemplatePath,
        [Parameter(Mandatory=$true)][string]$OutputPath
    )
    $template = Get-Content -Raw -LiteralPath $TemplatePath
    $script = $template.
        Replace('{{ELF}}', $Config.project.elf).
        Replace('{{PORT}}', [string]$Config.target.gdb_port).
        Replace('{{VECTOR}}', $Config.project.vector_table_address)
    Set-Content -LiteralPath $OutputPath -Value $script -Encoding UTF8
    return $OutputPath
}

function Invoke-GdbLoad {
    [CmdletBinding()]
    param(
        [hashtable]$Config,
        [Parameter(Mandatory=$true)][string]$ScriptPath,
        [Parameter(Mandatory=$true)][string]$LogPath
    )
    $gdb = Resolve-GdbExe $Config
    $output = & $gdb -batch -x $ScriptPath 2>&1
    $text = $output -join "`n"
    Set-Content -LiteralPath $LogPath -Value $text -Encoding UTF8
    return $text
}

Export-ModuleMember -Function Read-BoardConfig, Test-BoardConfig, Resolve-GdbServerExe, Resolve-GdbExe, New-GdbLoadScript, Invoke-GdbLoad
