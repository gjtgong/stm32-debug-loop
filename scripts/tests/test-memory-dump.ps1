# SPDX-License-Identifier: Apache-2.0
# Unit tests for the memory_dump evidence-gate helpers in debug-loop.psm1 (no hardware).
. "$PSScriptRoot/_test-common.ps1"
Import-Module (Join-Path $PSScriptRoot '..\lib\debug-loop.psm1') -Force

# --- ConvertTo-Stm32BinaryDump ---
# one line, width 32: 0xDEADBEEF 0x11223344 -> EF BE AD DE | 44 33 22 11 (little-endian)
$dump1 = ConvertTo-Stm32BinaryDump -Text '0x24000000 : DEADBEEF 11223344' -StartAddress 0x24000000 -Length 8 -Width 32
Assert-True ($null -ne $dump1) 'width-32 dump parsed'
Assert-True ($dump1.Length -eq 8) 'width-32 dump length 8'
Assert-True (($dump1[0] -eq 0xEF) -and ($dump1[1] -eq 0xBE) -and ($dump1[2] -eq 0xAD) -and ($dump1[3] -eq 0xDE)) '0xDEADBEEF -> EF BE AD DE'
Assert-True (($dump1[4] -eq 0x44) -and ($dump1[5] -eq 0x33) -and ($dump1[6] -eq 0x22) -and ($dump1[7] -eq 0x11)) '0x11223344 -> 44 33 22 11'

# multi-line continuation (addresses increment by Width/8 per value)
$dump2 = ConvertTo-Stm32BinaryDump -Text "0x24000000 : DEADBEEF`n0x24000004 : 11223344" -StartAddress 0x24000000 -Length 8 -Width 32
Assert-True ($null -ne $dump2) 'multi-line dump parsed'
Assert-True (($dump2[4] -eq 0x44) -and ($dump2[7] -eq 0x11)) 'multi-line bytes concatenated in order'

# duplicate address -> later value overwrites (treated as normal continuation)
$dump3 = ConvertTo-Stm32BinaryDump -Text "0x24000000 : DEADBEEF`n0x24000000 : 00000000" -StartAddress 0x24000000 -Length 4 -Width 32
Assert-True (($dump3[0] -eq 0x00) -and ($dump3[3] -eq 0x00)) 'duplicate address -> last write wins'

# width 16 / width 8
$dump16 = ConvertTo-Stm32BinaryDump -Text '0x24000000 : 1234 5678' -StartAddress 0x24000000 -Length 4 -Width 16
Assert-True (($dump16[0] -eq 0x34) -and ($dump16[1] -eq 0x12) -and ($dump16[2] -eq 0x78) -and ($dump16[3] -eq 0x56)) 'width-16 little-endian halves'
$dump8 = ConvertTo-Stm32BinaryDump -Text '0x24000000 : AA BB CC DD' -StartAddress 0x24000000 -Length 4 -Width 8
Assert-True (($dump8[0] -eq 0xAA) -and ($dump8[3] -eq 0xDD)) 'width-8 byte passthrough'

# Length not a multiple of width bytes -> returns exactly Length bytes (truncate padding)
$dumpTrunc = ConvertTo-Stm32BinaryDump -Text '0x24000000 : DEADBEEF 11223344' -StartAddress 0x24000000 -Length 6 -Width 32
Assert-True ($null -ne $dumpTrunc) 'truncated length still parses'
Assert-True ($dumpTrunc.Length -eq 6) 'truncated length returns 6 bytes'
Assert-True ($dumpTrunc[5] -eq 0x33) 'truncated last byte correct'

# incomplete / discontinuous -> $null (semantics fixed in spec §7)
Assert-True ($null -eq (ConvertTo-Stm32BinaryDump -Text '0x24000000 : DEADBEEF' -StartAddress 0x24000000 -Length 8 -Width 32)) 'missing bytes -> null'
Assert-True ($null -eq (ConvertTo-Stm32BinaryDump -Text '0x24000008 : DEADBEEF' -StartAddress 0x24000000 -Length 8 -Width 32)) 'discontinuous address -> null'
Assert-True ($null -eq (ConvertTo-Stm32BinaryDump -Text 'garbage' -StartAddress 0x24000000 -Length 4 -Width 32)) 'no parseable lines -> null'

# 1MB boundary: big Length must not crash (returns null because input is too small)
Assert-True ($null -eq (ConvertTo-Stm32BinaryDump -Text '0x24000000 : DEADBEEF' -StartAddress 0x24000000 -Length 1048576 -Width 32)) '1MB length does not crash'

# --- Read-WordAtOffset ---
$le = [byte[]]@(0xEF, 0xBE, 0xAD, 0xDE)
Assert-True ((Read-WordAtOffset -Bytes $le -Offset 0 -Width 32) -eq 0xDEADBEEFL) 'read 32-bit little-endian word'
Assert-True ((Read-WordAtOffset -Bytes $le -Offset 0 -Width 16) -eq 0xBEEF) 'read 16-bit word'
Assert-True ((Read-WordAtOffset -Bytes $le -Offset 2 -Width 16) -eq 0xDEAD) 'read 16-bit word at offset 2'
Assert-True ((Read-WordAtOffset -Bytes $le -Offset 0 -Width 8) -eq 0xEF) 'read 8-bit byte'
Assert-True ($null -eq (Read-WordAtOffset -Bytes $le -Offset 3 -Width 32)) 'out-of-bounds -> null'
Assert-True ($null -eq (Read-WordAtOffset -Bytes $le -Offset -1 -Width 8)) 'negative offset -> null'

Complete-Test 'TEST-MEMORY-DUMP'
