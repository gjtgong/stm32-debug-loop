# stm32-debug-loop

[![License: Apache-2.0](https://img.shields.io/badge/License-Apache_2.0-blue.svg)](LICENSE)

通用 **STM32 自主调试循环** 工具。任何 ST-Link + GDB server 的 STM32 板都能跑通：

**检查 BOOT → 编译 → GDB server → load/run → 串口正则判定 → 复位 → 循环**，
每阶段收集可核验证据（`serial.raw` 原始串口、`iteration.json` 判定、`gdb-load.log` 烧录结果等）。

已分别在 **Windows** 与 **Ubuntu 22.04** 真机上验证跑通。本仓库为 Ubuntu 实现版。

## 功能特性

- **闭环自动化**：烧录 → 运行 → 串口判定 → 证据门复核 → 复位 → 循环，直到连续 N 轮合格（`TASK_SUCCESS`）
- **证据即状态**：每轮写入 `logs/iteration-<n>/`，`serial.raw` 为不可改写原始证据
- **证据门**：可选 `serial_regex`（串口特征）/ `register_read`（ST-Link 读寄存器）/ `file_check`（产物检查），全部通过才判合格
- **跨平台**：Windows PowerShell 5.1+ 与 Ubuntu PowerShell 7 (pwsh) 均可运行
- **安全边界**：只做调试循环（load 到 RAM、串口采集、复位），不烧外部 flash、不擦除、不改安全位

## 快速开始

```powershell
# 1. 复制 config 模板并填写你的板子事实（.psd1 必须 UTF-8 with BOM）
Copy-Item config.example.psd1 myboard.config.psd1

# 2. 运行单元测试（无硬件）
pwsh -NoProfile -ExecutionPolicy Bypass -File scripts/tests/test-config.ps1
pwsh -NoProfile -ExecutionPolicy Bypass -File scripts/tests/test-loop.ps1

# 3. Dry-run（不碰硬件，检查命令生成）
pwsh -NoProfile -ExecutionPolicy Bypass -File scripts/run_debug_loop.ps1 -Config profiles/ubuntu-n647.example.psd1 -Iterations 2 -DryRun

# 4. 真机跑 3 轮（-ConsolePort 传当前串口；Ubuntu 上为 /dev/ttyUSB0 之类）
pwsh -NoProfile -ExecutionPolicy Bypass -File scripts/run_debug_loop.ps1 -Config profiles/ubuntu-n647.example.psd1 -Iterations 3 -ConsolePort /dev/ttyUSB0
```

## Ubuntu 实现说明

在原生 Ubuntu 上运行需要：**PowerShell 7 (pwsh)** + **STM32CubeProgrammer Linux**（含 `STM32_Programmer_CLI`）+
**ST-LINK_gdbserver**（取自 STM32CubeIDE Linux 安装包）+ **arm-none-eabi-gdb**（ST 自带版本，见下）。

本仓库对交付代码做了 4 处 Ubuntu 移植修复（详见 [`docs/ubuntu-porting-notes.zh-CN.md`](docs/ubuntu-porting-notes.zh-CN.md)）：

1. `stlink_debug.ps1`：`STM32_Programmer_CLI` 增加 Linux 路径解析（不再只找 `.exe`）
2. `gdb_server.ps1`：变量 `$isWindows` → `$isWin32`（pwsh 7 内置只读 `$IsWindows` 冲突）
3. `scripts/tests/test-gdbserver.ps1`、`test-preflight.ps1`：改为跨平台测试
4. **关键坑**：Ubuntu 系统自带 `arm-none-eabi-gdb` 12.1 与 ST-LINK gdbserver 寄存器描述不兼容，
   需在 profile 的 `gdb_exe` 指向 ST 自带 gdb 15.2（详见移植说明）

## 文档

| 文档 | 说明 |
|---|---|
| [`docs/usage-guide.zh-CN.md`](docs/usage-guide.zh-CN.md) | 使用说明（含换板子快速指南） |
| [`docs/ubuntu-setup.zh-CN.md`](docs/ubuntu-setup.zh-CN.md) | Ubuntu 环境搭建与运行 |
| [`docs/st-tools-ubuntu22.04-install.zh-CN.md`](docs/st-tools-ubuntu22.04-install.zh-CN.md) | ST 工具链 Ubuntu 22.04 安装 |
| [`docs/board-switch.zh-CN.md`](docs/board-switch.zh-CN.md) | **换一块 STM32 板子的完整说明** |
| [`docs/ubuntu-porting-notes.zh-CN.md`](docs/ubuntu-porting-notes.zh-CN.md) | Ubuntu 移植修复明细与验证清单 |
| [`docs/ai-agent-sop.zh-CN.md`](docs/ai-agent-sop.zh-CN.md) | AI 自主驱动本工具的操作规范 |
| [`docs/specs/`](docs/specs/) | 设计文档 |

## 目录结构

```
config.example.psd1        板级配置模板（复制后填写）
profiles/                  板级 profile 示例
scripts/                   PowerShell 源码（主循环/预处理/gdb/串口/测试）
docs/                      文档
logs/                      运行证据输出（.gitignore 已排除）
```

## 反馈与贡献

- 提 **Issue**（bug / 疑问 / 功能建议）：请在仓库开 Issue
- 直接发 **Pull Request**：fork 后提交改进
- 欢迎补充其他板子的使用经验、踩坑记录、文档

有 bug 请指出，我们一起把它修好、做得更好。

## 许可证

[Apache-2.0](LICENSE)。`scripts/serial_capture.ps1`、`stlink_debug.ps1`、`debug_session.ps1`
为 Vendored 代码（Apache-2.0），见 `scripts/README-vendored.md`。
