# stm32-debug-loop Ubuntu 交付说明

## (a) 交付内容 / 概述

stm32-debug-loop 是一个跨平台 STM32 自主调试循环工具（Apache-2.0）。本目录已在 **Windows 上真机验证**；代码已做跨平台加固（`Get-Command` PATH 解析 + Linux 回退路径 + `Start-Process` 无 `WindowStyle`），可尝试在**原生 Ubuntu + PowerShell 7 (pwsh)** 下运行。

## (b) Ubuntu 前提

- **PowerShell 7 (pwsh)**：需要 .NET 6+；Windows PowerShell 5.1 不适用。
- **STM32CubeProgrammer Linux 版**：内含 `STM32_Programmer_CLI`。
- **ST-LINK_gdbserver（Linux 版）**：可从 STM32CubeProgrammer / STM32CubeIDE 的 Linux 安装包中获取。
- **arm-none-eabi-gdb**：`apt install gcc-arm-none-eabi`，或 ARM 官方工具链。

## (c) 安装命令示例

```bash
# PowerShell 7（snap 或官方 .deb）
sudo snap install powershell --classic
# 或：从 https://github.com/PowerShell/PowerShell/releases 下载 .deb 后 dpkg -i

# ARM 工具链（gdb）
sudo apt update
sudo apt install -y gcc-arm-none-eabi

# STM32CubeProgrammer Linux（含 STM32_Programmer_CLI）——从 ST 官网下载 .deb 安装
# 安装后 CLI 通常在 /opt/ST/STM32CubeProgrammer/bin

# ST-Link udev 规则（ST-Link 访问权限，重插后生效）
sudo /opt/ST/STM32CubeProgrammer/Drivers/rules/install_udev_rules.sh

# PATH（把 CLI 放进 PATH，可走 Get-Command 自动解析）
export PATH="/opt/ST/STM32CubeProgrammer/bin:$PATH"
```

## (d) 建 Ubuntu profile

复制 `config.example.psd1` 为 `profiles/ubuntu-n647.example.psd1`（或你的板子名），把 Windows 路径改成 Linux：

| 字段 | Ubuntu 填什么 |
|---|---|
| project.elf | Linux 绝对路径，如 `/home/<user>/.../05_Serial_Appli.elf` |
| cube_programmer | `/opt/ST/STM32CubeProgrammer/bin`（`STM32_Programmer_CLI` 所在目录） |
| gdb_server_exe / gdb_exe | 填 Linux 路径，或**留空**走 `Get-Command` / Linux 回退路径 |
| serial.console_port | `/dev/ttyUSB0` 或类似（每次运行用 `-ConsolePort` 确认当前口） |
| serial.baud | 115200 |
| vector_table_address | `0x34000400`（N6 Debug） |
| judgment.expected_regex / evidence_check / loop.stop_when | 照抄 Windows profile |

> ⚠️ `profiles/ubuntu-n647.example.psd1` 是**占位符示例**，路径需按实际环境填写；psd1 必须保存为 **UTF-8 with BOM**（`Import-PowerShellDataFile` 解析非 ASCII 需要）。

## (e) 验证（不碰硬件）

```bash
pwsh -NoProfile -Command "Import-Module 'scripts/lib/debug-loop.psm1' -Force; \$c=Read-BoardConfig 'profiles/ubuntu-n647.example.psd1'; (Test-BoardConfig \$c).Count"

# 循环 DryRun
pwsh -NoProfile -ExecutionPolicy Bypass -File scripts/run_debug_loop.ps1 -Config profiles/ubuntu-n647.example.psd1 -Iterations 2 -DryRun

# preflight DryRun（跳过硬件检查）
pwsh -NoProfile -ExecutionPolicy Bypass -File scripts/preflight.ps1 -Config profiles/ubuntu-n647.example.psd1 -ConsolePort /dev/ttyUSB0 -DryRun
```

## (f) 真机运行（含 preflight）

```bash
pwsh -NoProfile -ExecutionPolicy Bypass -File scripts/run_debug_loop.ps1 -Config profiles/ubuntu-n647.example.psd1 -Iterations 3 -ConsolePort /dev/ttyUSB0
```

真机运行会先自动跑 **preflight**（config / ELF / ST-Link 探头 / COM 口 / 目标连接），任一硬性检查失败即 `PREFLIGHT_FAIL` 退出，避免空跑。

## (g) 排障

| 现象 | 处理 |
|---|---|
| psd1 中文乱码 / expected_regex 不匹配 | 确保 psd1 为 **UTF-8 with BOM** |
| `/dev/ttyUSB0` 权限拒绝 | `sudo usermod -aG dialout $USER`，重新登录 |
| `No device found on target` | 运行 STM32CubeProgrammer 的 `install_udev_rules.sh`；确认 ST-Link 已连接 |
| server / CLI / gdb 找不到 | 把 `ST-LINK_gdbserver` / `STM32_Programmer_CLI` / `arm-none-eabi-gdb` 放进 PATH，或在 profile 里填绝对路径 |
| 串口号变化 | `/dev/ttyUSB*` 会随重插改变，每次用 `-ConsolePort` 传当前端口 |

## (h) 验证边界（必须在真实 Ubuntu 上验证一次）

Windows 上已真机验证。Ubuntu 侧的加固是**保守的**（不改变 Windows 行为），以下必须在一台真实 Ubuntu + STM32N647 上验证一次：

1. `Resolve-GdbServerExe` / `Resolve-GdbExe` / `Resolve-ProgrammerCli` 能否在 Ubuntu 上解析到工具（PATH / Linux 回退路径）；
2. `gdb_server.ps1` 的 `Start-Process` 在 pwsh/Linux 上能否正确拉起 `ST-LINK_gdbserver`（`-ArgumentList` 单字符串的引号/argv 拼接需要实测）；
3. `serial_capture.ps1` 的 `System.IO.Ports.SerialPort` 在 Linux 上能否打开 `/dev/ttyUSB0`；
4. gdb 经 TCP `localhost` 连接 `ST-LINK_gdbserver` 的完整 load/run/寄存器读流程。
