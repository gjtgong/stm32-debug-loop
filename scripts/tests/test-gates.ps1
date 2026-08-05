# SPDX-License-Identifier: Apache-2.0
# Unit tests for the pure evidence-gate helpers in debug-loop.psm1 (no hardware).
. "$PSScriptRoot/_test-common.ps1"
Import-Module (Join-Path $PSScriptRoot '..\lib\debug-loop.psm1') -Force

# ConvertTo-HexValue: numeric / 0x-prefixed string / bare hex string
Assert-True ((ConvertTo-HexValue 0x400) -eq 1024) 'numeric 0x400 -> 1024'
Assert-True ((ConvertTo-HexValue '0x400') -eq 1024) "string '0x400' -> 1024"
Assert-True ((ConvertTo-HexValue '400') -eq 1024) "bare string '400' -> 1024"

# Get-Stm32ReadValue: parses STM32_Programmer_CLI "addr : value" lines
Assert-True ((Get-Stm32ReadValue '0x42000000 : 0x00000400' '0x42000000') -eq 1024) 'prefixed hex value parsed'
Assert-True ((Get-Stm32ReadValue '0x42000000 : 00000400' '0x42000000') -eq 1024) 'bare hex value parsed'
Assert-True ((Get-Stm32ReadValue "0x42000000:`t0x00000400" '0x42000000') -eq 1024) 'gdb x/wx tab-separated output parsed'
Assert-True ($null -eq (Get-Stm32ReadValue '0x20000000 : 0x00000400' '0x42000000')) 'needle absent -> null'

# Test-MaskGate: ((value -band mask) -eq expect)
Assert-True (Test-MaskGate 0x400 0x400 0x400) 'mask gate pass (0x400 & 0x400 == 0x400)'
Assert-True (-not (Test-MaskGate 0 0x400 0x400)) 'mask gate fail (0 & 0x400 != 0x400)'

# Test-RangeGate: value in [min, max] (inclusive)
Assert-True (Test-RangeGate 0x500 0x000 0x0FFF) 'range gate in-range (0x500 in [0x000, 0xFFF])'
Assert-True (-not (Test-RangeGate 0x2000 0x000 0x0FFF)) 'range gate out-of-range (0x2000 > 0xFFF)'
Assert-True (Test-RangeGate 0x000 0x000 0x0FFF) 'range gate lower bound inclusive'
Assert-True (Test-RangeGate 0x0FFF 0x000 0x0FFF) 'range gate upper bound inclusive'

# Test-FileCheckGate: host-side, no hardware
$tmpGateFile = Join-Path $PSScriptRoot 'tmp-gate-file.txt'
Set-Content -LiteralPath $tmpGateFile -Value 'hello evidence' -Encoding ASCII
$fcExists = Test-FileCheckGate -Gate @{ type = 'file_check'; path = $tmpGateFile }
Assert-True $fcExists.pass 'file_check existing file passes'
$fcMin = Test-FileCheckGate -Gate @{ type = 'file_check'; path = $tmpGateFile; min_size = 1 }
Assert-True $fcMin.pass 'file_check min_size satisfied passes'
$fcMinFail = Test-FileCheckGate -Gate @{ type = 'file_check'; path = $tmpGateFile; min_size = 999999 }
Assert-True (-not $fcMinFail.pass) 'file_check min_size too large fails'
$fcMissing = Test-FileCheckGate -Gate @{ type = 'file_check'; path = (Join-Path $PSScriptRoot 'tmp-does-not-exist.txt') }
Assert-True (-not $fcMissing.pass) 'file_check missing path fails'
$fcHash = Test-FileCheckGate -Gate @{ type = 'file_check'; path = $tmpGateFile; sha256 = (Get-FileHash -LiteralPath $tmpGateFile -Algorithm SHA256).Hash }
Assert-True $fcHash.pass 'file_check sha256 match passes'
$fcHashBad = Test-FileCheckGate -Gate @{ type = 'file_check'; path = $tmpGateFile; sha256 = ('0' * 64) }
Assert-True (-not $fcHashBad.pass) 'file_check sha256 mismatch fails'
Remove-Item -LiteralPath $tmpGateFile -Force

Complete-Test 'TEST-GATES'
