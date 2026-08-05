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
Assert-True ($null -eq (Get-Stm32ReadValue '0x20000000 : 0x00000400' '0x42000000')) 'needle absent -> null'

# Test-MaskGate: ((value -band mask) -eq expect)
Assert-True (Test-MaskGate 0x400 0x400 0x400) 'mask gate pass (0x400 & 0x400 == 0x400)'
Assert-True (-not (Test-MaskGate 0 0x400 0x400)) 'mask gate fail (0 & 0x400 != 0x400)'

Complete-Test 'TEST-GATES'
