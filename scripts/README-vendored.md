# Vendored scripts

以下脚本原样复制自 `tools/windows-hardware-debug/scripts/`（Apache-2.0）：
- `serial_capture.ps1` — 串口原始字节采集（serial.raw / serial.json）
- `stlink_debug.ps1` — ST-Link 只读诊断 + 复位（-DryRun / -AllowTargetControl）
- `debug_session.ps1` — 复位同步串口采集（ExpectedRegex/FailRegex）

保持与上游一致，不在此修改；如上游更新，整文件替换。
