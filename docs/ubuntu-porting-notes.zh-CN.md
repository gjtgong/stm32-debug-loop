# Ubuntu 移植说明

本工具最初在 Windows 真机验证。本仓库在此基础上做了 **Ubuntu 22.04 + PowerShell 7 (pwsh)** 的
跨平台加固与真机验证。本文记录移植过程中发现并修复的问题，以及验证结论。

## 前置

Ubuntu 上运行需要（详见 `st-tools-ubuntu22.04-install.zh-CN.md`）：

- **PowerShell 7 (pwsh)**：需 .NET 6+；Windows PowerShell 5.1 不适用
- **STM32CubeProgrammer Linux**：提供 `STM32_Programmer_CLI`
- **ST-LINK_gdbserver (Linux)**：从 STM32CubeIDE Linux 安装包中获取
- **arm-none-eabi-gdb**：**必须用 ST 自带版本 15.2**（见下"关键坑"）

## 修复清单（4 处）

### 1. `stlink_debug.ps1`：STM32_Programmer_CLI Linux 路径解析

- **现象**：preflight 第 5 项（connect）报 `STM32_Programmer_CLI.exe was not found`。
- **根因**：`Resolve-ProgrammerCli` 只搜 PATH 和 Windows 候选路径（`C:\ST`、`C:\Program Files\...`），
  Linux 上找不到 `/home/<user>/STM32CubeProgrammer/bin/STM32_Programmer_CLI`。
- **修复**：在 `Resolve-ProgrammerCli` 增加 Linux 回退路径：
  - 递归搜 `/opt/ST`、`/usr/local/bin`、`/usr/bin`（含 `STM32_Programmer_CLI` 与 `.exe` 两种名字）
  - 检查 `$HOME/STM32CubeProgrammer/bin`、`$HOME/STMicroelectronics/STM32Cube/STM32CubeProgrammer/bin`、
    `/opt/ST/STM32CubeProgrammer/bin`

### 2. `gdb_server.ps1`：变量 `$isWindows` → `$isWin32`

- **现象**：每次迭代报 `Cannot overwrite variable IsWindows because it is read-only or constant.`
- **根因**：pwsh 7 把 `$IsWindows` 定义为**只读内置自动变量**，而脚本里 `$isWindows = ...`
  赋值与之撞名（PowerShell 变量名不区分大小写）。Windows PowerShell 5.1 无此内置变量，所以 Windows 上不报错。
- **修复**：改名 `$isWin32`，注释说明原因。

### 3. `scripts/tests/test-gdbserver.ps1`、`test-preflight.ps1`：跨平台

- **现象**：测试套件在 Linux 上 2 个用例失败。
- **根因**：两测试硬编码 Windows profile（`atk-cnn647b.config.psd1`，路径为 `C:\...`），
  Linux 上 ELF 不存在、CLI 解析器找不到 → 断言失败。
- **修复**：按平台分支——Windows 保持原行为（用 atk profile）；Linux 用临时 config
  （真实存在的临时 ELF / 伪 `ST-LINK_gdbserver` 二进制）走完整通过路径。

### 4. gdb 客户端必须用 ST 自带版本（文档 + 用法层面）

- **现象**：Ubuntu `apt` 的 `arm-none-eabi-gdb`（12.1）经 TCP 连 ST-LINK gdbserver 后，
  读寄存器报 `Truncated register 18 in remote 'g' packet`、`Architecture rejected target-supplied description`。
- **根因**：系统 gdb 12.1 与 ST-LINK gdbserver（2026 版）的寄存器描述/协议不匹配。
- **解决**：使用 STM32CubeIDE 包内自带的 `arm-none-eabi-gdb`（GNU Tools for STM32 14.3 → gdb 15.2），
  在 profile `gdb_exe` 填其绝对路径。实测寄存器/内存读取正常。

## 验证清单（在真实 Ubuntu 22.04 完成）

| 项 | 结果 |
|---|---|
| `Resolve-GdbServerExe` / `Resolve-GdbExe` / `Resolve-ProgrammerCli` Linux 解析 | ✅ 命中真实路径 |
| `gdb_server.ps1` 在 pwsh/Linux 启动 ST-LINK_gdbserver | ✅ 初始化 OK |
| `serial_capture.ps1` 打开 `/dev/ttyUSB0` | ✅ 正常采集 |
| gdb 经 TCP localhost 连 ST-LINK_gdbserver 的 load/run/寄存器读 | ✅ ST gdb 15.2 正常 |
| preflight 全部硬检查 | ✅ PASS |
| 闭环真机跑（F103ZET6，连续 2 轮合格） | ✅ TASK_SUCCESS |
| 单元测试 6/6 | ✅ 全过 |

## 关键坑速查

| 现象 | 处理 |
|---|---|
| `STM32_Programmer_CLI.exe was not found` | 已修复；或把 CLI 放进 PATH / 用 `-ProgrammerCli` 传绝对路径 |
| `Cannot overwrite variable IsWindows` | 已修复（`$isWin32`）；勿在 pwsh 7 里给 `$IsWindows` 赋值 |
| `Truncated register 18 in remote 'g' packet` | 用 ST 自带 gdb 15.2，勿用 Ubuntu 系统 gdb |
| psd1 中文乱码 / 正则不匹配 | 确保 UTF-8 with BOM |
| `/dev/ttyUSB0` 权限拒绝 | `sudo usermod -aG dialout $USER`，重新登录 |
| 串口号变化 | `/dev/ttyUSB*` 重插会变，每次用 `-ConsolePort` 传当前口 |
