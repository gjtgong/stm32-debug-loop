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

# --- Test-MemoryExpectGate ---
$gateBytes = [byte[]]@(0xEF, 0xBE, 0xAD, 0xDE, 0x44, 0x33, 0x22, 0x11)
$eg0 = Test-MemoryExpectGate -Bytes $gateBytes -Expect @( @{ offset = 0x0; value = 0xDEADBEEF } )
Assert-True $eg0.pass 'negative-Int32 expected value (PS 5.1) normalized to 32-bit'
$eg1 = Test-MemoryExpectGate -Bytes $gateBytes -Expect @( @{ offset = 0x0; value = 0xDEADBEEFL } )
Assert-True $eg1.pass 'expect single word match passes'
$eg2 = Test-MemoryExpectGate -Bytes $gateBytes -Expect @( @{ offset = 0x4; value = 0x11223344 } )
Assert-True $eg2.pass 'expect offset-4 word match passes'
$eg3 = Test-MemoryExpectGate -Bytes $gateBytes -Expect @( @{ offset = 0x4; value = 0x11223300; mask = 0xFFFFFF00L } )
Assert-True $eg3.pass 'masked expect passes'
$eg4 = Test-MemoryExpectGate -Bytes $gateBytes -Expect @( @{ offset = 0x4; value = 0x99999999L } )
Assert-True (-not $eg4.pass) 'mismatch fails'
Assert-Contains $eg4.detail '0x11223344' 'mismatch detail carries actual value'
$eg5 = Test-MemoryExpectGate -Bytes $gateBytes -Expect @( @{ offset = 100; value = 0x1 } )
Assert-True (-not $eg5.pass) 'out-of-range offset fails'
$eg6 = Test-MemoryExpectGate -Bytes $gateBytes -Expect @( @{ offset = 0x0; value = 0xDEADBEEFL }, @{ offset = 0x4; value = 0x11223344 } )
Assert-True $eg6.pass 'multiple expectations all pass'
$eg7 = Test-MemoryExpectGate -Bytes $gateBytes -Expect @()
Assert-True $eg7.pass 'empty expect always passes'

# gdb x/ examine output with <symbol> annotations (real-HW format) must parse:
# gdb prints "0x<addr> <symbol+off>:\t<values>" on lines whose address is a known symbol.
$gdbAnno = "0x34000000: 0x03d09000 0x00000001 0x00000010 0x82443865`n0x34000010 <vec+16>: 0xdeadbeef 0x11223344 0x55667788 0x99aabbcc"
$gdbAnnoBin = ConvertTo-Stm32BinaryDump -Text $gdbAnno -StartAddress 0x34000000 -Length 0x20 -Width 32
Assert-True ($null -ne $gdbAnnoBin) 'gdb <symbol> annotation line parses (not skipped)'
Assert-True (($gdbAnnoBin[16] -eq 0xEF) -and ($gdbAnnoBin[17] -eq 0xBE) -and ($gdbAnnoBin[18] -eq 0xAD) -and ($gdbAnnoBin[19] -eq 0xDE)) 'annotated line 0xDEADBEEF -> EF BE AD DE'

# --- Get-Stm32ReadCount: STM32_Programmer_CLI -r<width> count is in BYTES (verified on real HW) ---
# width 32: 4096 bytes stays 4096 bytes; 6 bytes rounds up to a full 4-byte word (8)
Assert-True ((Get-Stm32ReadCount -Length 4096 -Width 32) -eq 4096) 'width-32 byte count is bytes'
Assert-True ((Get-Stm32ReadCount -Length 6 -Width 32) -eq 8) 'width-32 partial word rounds up to 8 bytes'
Assert-True ((Get-Stm32ReadCount -Length 1 -Width 32) -eq 4) 'width-32 minimum one word = 4 bytes'
Assert-True ((Get-Stm32ReadCount -Length 100 -Width 16) -eq 100) 'width-16 100 bytes is 50 halfwords = 100'
Assert-True ((Get-Stm32ReadCount -Length 3 -Width 16) -eq 4) 'width-16 partial halfword rounds up to 4 bytes'
Assert-True ((Get-Stm32ReadCount -Length 8 -Width 8) -eq 8) 'width-8 byte count is bytes'

# --- Test-MemoryDumpConfig ---
$validGate = @{ type = 'memory_dump'; label = 'buf'; region = @( @{ start = '0x24000000'; length = 0x1000; width = 32 } ) }
Assert-True (Test-MemoryDumpConfig $validGate).valid 'valid gate passes validation'
$tGate = @{ type = 'memory_dump'; label = 'buf'; region = @( @{ start = '0x24000000'; length = 0x1000 } ) ; timeout_sec = 60 }
Assert-True (Test-MemoryDumpConfig $tGate).valid 'timeout_sec honored'
$noRegion = @{ type = 'memory_dump' }
Assert-True (-not (Test-MemoryDumpConfig $noRegion).valid) 'missing region -> invalid'
$noStart = @{ type = 'memory_dump'; region = @( @{ length = 0x100 } ) }
Assert-True (-not (Test-MemoryDumpConfig $noStart).valid) 'region missing start -> invalid'
$badStart = @{ type = 'memory_dump'; region = @( @{ start = '24000000'; length = 0x100 } ) }
Assert-True (-not (Test-MemoryDumpConfig $badStart).valid) 'start not 0x-prefixed -> invalid'
$badLen = @{ type = 'memory_dump'; region = @( @{ start = '0x24000000'; length = 0 } ) }
Assert-True (-not (Test-MemoryDumpConfig $badLen).valid) 'zero length -> invalid'
$hugeLen = @{ type = 'memory_dump'; region = @( @{ start = '0x24000000'; length = 0x200000 } ) }
Assert-True (-not (Test-MemoryDumpConfig $hugeLen).valid) 'length over 1MB -> invalid'
$badWidth = @{ type = 'memory_dump'; region = @( @{ start = '0x24000000'; length = 0x100; width = 64 } ) }
Assert-True (-not (Test-MemoryDumpConfig $badWidth).valid) 'width 64 -> invalid'
$badExpect = @{ type = 'memory_dump'; region = @( @{ start = '0x24000000'; length = 0x100; expect = @( @{ offset = 0; } ) } ) }
Assert-True (-not (Test-MemoryDumpConfig $badExpect).valid) 'expect missing value -> invalid'
$oobExpect = @{ type = 'memory_dump'; region = @( @{ start = '0x24000000'; length = 0x10; expect = @( @{ offset = 0x20; value = 0x1 } ) } ) }
Assert-True (-not (Test-MemoryDumpConfig $oobExpect).valid) 'expect offset >= length -> invalid'
$badTimeout = @{ type = 'memory_dump'; region = @( @{ start = '0x24000000'; length = 0x10 } ); timeout_sec = 0 }
Assert-True (-not (Test-MemoryDumpConfig $badTimeout).valid) 'timeout_sec 0 -> invalid'
$expectHex = @{ type = 'memory_dump'; region = @( @{ start = '0x24000000'; length = '0x1000'; expect = @( @{ offset = '0x4'; value = '0xDEADBEEF' } ) } ) }
Assert-True (Test-MemoryDumpConfig $expectHex).valid 'hex-string length/offset/value accepted'

# --- Test-SteadyStateEnabled ---
Assert-True (Test-SteadyStateEnabled -SteadyState 's' -RegisterGateCount 1) 'steady + register gate -> true'
Assert-True (Test-SteadyStateEnabled -SteadyState 's' -MemoryDumpGateCount 1) 'steady + dump gate -> true'
Assert-True (-not (Test-SteadyStateEnabled -SteadyState '' -MemoryDumpGateCount 1)) 'no steady state -> false'
Assert-True (-not (Test-SteadyStateEnabled -SteadyState 's')) 'steady but no gates -> false'

# --- ConvertTo-FileSafeName / New-MemoryDumpFilePath ---
Assert-True ((ConvertTo-FileSafeName 'dma_buf-1') -eq 'dma_buf-1') 'safe name unchanged'
Assert-True ((ConvertTo-FileSafeName 'DMA BUF!') -match '^DMA-') 'unsafe label sanitized (space/! replaced)'
Assert-True ((ConvertTo-FileSafeName '') -eq 'region') 'empty label -> fallback'
$mdDir = Join-Path $PSScriptRoot 'tmp-md-dir'
New-Item -ItemType Directory -Force -Path $mdDir | Out-Null
Assert-True ((New-MemoryDumpFilePath -Dir $mdDir -Gate $validGate -RegionIndex 0 -RegionCount 1) -match 'memory-buf\.bin$') 'single region -> memory-<label>.bin'
$multiGate = @{ type = 'memory_dump'; label = 'buf'; region = @( @{ start = '0x24000000'; length = 0x10 }, @{ start = '0x24000010'; length = 0x10 } ) }
Assert-True ((New-MemoryDumpFilePath -Dir $mdDir -Gate $multiGate -RegionIndex 1 -RegionCount 2) -match 'memory-buf-1\.bin$') 'multi region -> memory-<label>-<n>.bin'
Remove-Item -LiteralPath $mdDir -Recurse -Force

Complete-Test 'TEST-MEMORY-DUMP'
