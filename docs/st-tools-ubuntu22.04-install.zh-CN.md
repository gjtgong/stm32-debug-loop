# ST 工具链 Ubuntu 22.04 安装指南

适用于 **Ubuntu 22.04 LTS**。包含：ST-Link 驱动（udev 规则）、STM32CubeProgrammer、
STM32CubeIDE、STM32CubeMX、arm-none-eabi-gdb。

> 前提：**myST 免费账号**（ST 官网所有下载都要登录）；`sudo` 权限；先 `sudo apt update`。

---

## 0. 概览

| 工具 | 用途 | 是否需要 |
|---|---|---|
| ST-Link 驱动（udev 规则） | 让 ST-Link 免 root 访问 | ✅ 必须 |
| STM32CubeProgrammer | `STM32_Programmer_CLI`（烧录/预检/枚举） | ✅ 必须 |
| STM32CubeIDE | **`ST-LINK_gdbserver`（只有它带）** + 集成 CubeMX + headless 编译 | ✅ 必须 |
| STM32CubeMX | 图形化配置/生成初始化代码 | ⭕ 可选（CubeIDE 已集成） |
| arm-none-eabi-gdb | 本工具的 gdb 客户端 | ✅ 必须 |

---

## 1. ST-Link 驱动（udev 规则）— 先做，让 ST-Link 免 root

**方式 A（推荐）**：装完 STM32CubeProgrammer 后，把它的规则复制到系统：
```bash
sudo cp ~/STMicroelectronics/STM32Cube/STM32CubeProgrammer/Drivers/rules/*.* /etc/udev/rules.d/
sudo udevadm control --reload
sudo udevadm trigger
# 拔插一次 ST-Link
```

**方式 B**：ST 的 stsw-link007 驱动包（Linux 无架构）：
```bash
sudo sh st-stlink-udev-rules-*-linux-noarch.sh   # 包内脚本，自动装规则
sudo udevadm control --reload
sudo udevadm trigger
```

**方式 C（手动，ST-Link V2）**：建 `/etc/udev/rules.d/49-stlinkv2.rules`：
```
SUBSYSTEMS=="usb", ATTRS{idVendor}=="0483", ATTRS{idProduct}=="3748", MODE="660", GROUP="plugdev", TAG+="uaccess"
```
再 `sudo udevadm control --reload && sudo udevadm trigger`，拔插 ST-Link。

> 如果之前已插着 ST-Link，装完规则后**必须拔插一次**才生效。

---

## 2. STM32CubeProgrammer（Linux）

1. 下载页：<https://www.st.com/en/development-tools/stm32cubeprog.html> → 选 **Linux** 的 zip（包名 `STM32CubeProg-Linux` 或 `SetupSTM32CubeProgrammer-<ver>.linux`）。
2. 解压并运行安装器：
```bash
unzip STM32CubeProg-Linux-*.zip
cd STM32CubeProg-Linux
./SetupSTM32CubeProgrammer-<ver>.linux      # 图形/文本安装器，装到 ~/STMicroelectronics/STM32Cube/STM32CubeProgrammer/
```
3. 依赖：
```bash
sudo apt install libusb-1.0.0-dev
```
4. 验证 CLI：
```bash
~/STMicroelectronics/STM32Cube/STM32CubeProgrammer/bin/STM32_Programmer_CLI -l   # 应列出 ST-Link
```

---

## 3. STM32CubeIDE（Debian/Ubuntu）

1. 下载页：<https://www.st.com/en/development-tools/stm32cubeide.html> → 选 **STM32CubeIDE-DEB**（Debian Linux Installer），文件形如 `st-stm32cubeide_<ver>_<build>_amd64`（`.sh` 自解压安装器；若拿到 `.deb` 则用 `sudo apt install ./en.stm32cubeide_..._amd64.deb`）。
2. 运行安装器（**过程中确认安装 ST-LINK 驱动选 yes**，选安装目录默认即可）：
```bash
sudo bash ./st-stm32cubeide_<ver>_<build>_amd64
```
3. 依赖（ST-Link 调试需要）：
```bash
sudo apt install libncurses5
```
4. 装到 `/opt/ST/STM32CubeIDE_<ver>`，内含：
   - **`ST-LINK_gdbserver`**（在 `plugins/.../com.st.stm32cube.ide.mcu.externaltools.stlink-gdb-server.../tools/bin/`）
   - `STM32_Programmer_CLI`（cubeprogrammer 插件里）
   - headless 编译 `stm32cubeidec`
5. 首次打开后登录 myST（Help → STM32Cube updates → Connection to myST），否则插件/BSP 下载可能失败。

> **CubeIDE 已集成 CubeMX** —— 装它即可用 CubeMX 功能，无需单独装。

---

## 4. STM32CubeMX（仅当需要独立版）

1. 下载页：<https://www.st.com/en/development-tools/stm32cubemx.html> → Linux zip（`en.stm32cubemx-lin-v<ver>.zip`）。
2. 需要 Java：
```bash
sudo apt install openjdk-17-jre
```
3. 解压并运行：
```bash
unzip en.stm32cubemx-lin-v<ver>.zip
cd STM32CubeMX
./STM32CubeMX
```

---

## 5. arm-none-eabi-gdb（工具依赖）

```bash
sudo apt install gcc-arm-none-eabi
# 或下载 ARM 官方工具链：https://developer.arm.com/downloads/-/arm-gnu-toolchain-downloads
```

---

## 6. 验证 + 接入 stm32-debug-loop

1. 三项都验证通过：
```bash
STM32_Programmer_CLI -l                 # 列出 ST-Link
which arm-none-eabi-gdb                  # 找到 gdb
# ST-LINK_gdbserver：进 CubeIDE plugins 目录 ls 确认，或用 resolver 自动找
```
2. 按 [`docs/ubuntu-setup.zh-CN.md`](ubuntu-setup.zh-CN.md) 建 Ubuntu profile：
   - `cube_programmer` 指到 Linux 版 `STM32_Programmer_CLI` 的 `bin` 目录
   - `gdb_server_exe` / `gdb_exe` **留空**（模块 resolver 会先 `Get-Command`，再搜 `/opt/ST` 等 Linux 路径）
   - 串口 `serial.console_port` 填 `/dev/ttyUSB0`（CH340），加当前用户到 `dialout` 组：
     ```bash
     sudo usermod -aG dialout $USER    # 重新登录生效
     ```
   - 参考现成模板 `profiles/ubuntu-n647.example.psd1`
3. DryRun → 真机跑（见 ubuntu-setup 文档）。

---

## 7. 排障速查

| 现象 | 处理 |
|---|---|
| `STM32_Programmer_CLI -l` 看不到 ST-Link | udev 规则没装/没重载；拔插 ST-Link；`lsusb` 看 0483 设备 |
| 打开串口 `/dev/ttyUSB0` 权限拒绝 | `sudo usermod -aG dialout $USER` 后重新登录；或 `sudo chmod 666 /dev/ttyUSB0` |
| ST-Link 调试报 libncurses 错误 | `sudo apt install libncurses5` |
| STM32CubeProgrammer 图标灰色 | Ubuntu 20/22 默认限制：右键 → Allow Launching |
| 下载慢 | 在 Ubuntu 配 HTTP_PROXY/HTTPS_PROXY 指向你的代理 |

> 参考：[STM32CubeIDE 下载页](https://www.st.com/en/development-tools/stm32cubeide.html)、[STM32CubeProgrammer 下载页](https://www.st.com/en/development-tools/stm32cubeprog.html)、[STM32CubeMX 下载页](https://www.st.com/en/development-tools/stm32cubemx.html)、[Ubuntu 22.04 装 CubeIDE 教程](https://blog.csdn.net/2403_88453096/article/details/148482512)、[STM32CubeProgrammer 安装与 udev 规则](https://www.programmersought.com/article/69615742339/)、[ST-Link udev 规则设置](https://adg.csdn.net/69708689437a6b40336a8ad5.html)。
