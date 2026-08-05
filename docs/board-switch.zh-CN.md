# 换一块 STM32 板子怎么用

**核心思想：工具本身与板子无关，板子差异全在 config（.psd1）文件。换板 = 新建一个 profile。**

## 步骤总览

1. 复制模板 → 建 profile
2. 逐项填写"板级事实"
3. 确定 `vector_table_address`（最关键）
4. 校验 + DryRun
5. 真机跑

---

## 1. 复制模板

```powershell
# Windows
Copy-Item config.example.psd1 profiles\myboard.config.psd1

# Ubuntu
cp config.example.psd1 profiles/myboard.config.psd1
```

> ⚠️ 保存为 **UTF-8 with BOM**（`Import-PowerShellDataFile` 解析非 ASCII 需要；否则中文
> `expected_regex` 变乱码、静默不匹配）。VS Code 需"另存为 UTF-8 with BOM"。

## 2. 逐项填板级事实

| 字段 | 填什么 | 示例 |
|---|---|---|
| `target.device` | 型号（仅作标识） | STM32F103ZET6 / STM32N647 |
| `target.core` | 内核 | `cortex-m3`（F1） / `cortex-m55`（N6） |
| `target.apid` | GDB server `-m` 访问端口 ID | 单核 **0**；多核板按板子（N6 用 1） |
| `target.interface` | 调试接口（固定 SWD） | SWD |
| `target.gdb_port` | GDB 端口 | 61234 |
| `target.serial` | ST-Link SN（单探头可留空） | `''` |
| `cube_programmer` | `STM32_Programmer_CLI` 所在目录 | Windows: `C:\ST\...\tools\bin`；Ubuntu: `/opt/ST/STM32CubeProgrammer/bin` |
| `gdb_server_exe` | ST-LINK_gdbserver 路径（留空自动搜） | Ubuntu: `/opt/ST/.../ST-LINK_gdbserver` |
| `gdb_exe` | gdb 路径（留空走 PATH） | **Ubuntu 务必指到 ST 自带 gdb 15.2**（见下方坑） |
| `external_loader` | 仅外部 NOR flash 才填；SRAM Debug 构建留空 | `C:\...\*.stldr` |
| `serial.console_port` | 兜底值；每次运行用 `-ConsolePort` 传当前口 | `/dev/ttyUSB0` / `COM11` |
| `serial.baud` | 波特率 | 115200 |
| `project.elf` | app 的 ELF 路径 | `/home/.../app.elf` |
| `project.vector_table_address` | **`.isr_vector` 实际 LMA**（见下） | 0x08000000（F1）/ 0x34000400（N6 Debug） |
| `project.steady_state` | 可选：确定性寄存器读的停点 | 留空 |
| `project.build_cmd` | 可选：headless 编译；空 = 不编译 | 留空 |
| `judgment.expected_regex` | app 打印的**特征字符串**（命中=通过） | `'boot complete\|main'` |
| `judgment.fail_regex` | 出现即失败 | `'HardFault\|ASSERT'` |
| `judgment.capture_sec` | 串口采集秒数 | 15 |
| `reset.method` | 复位方式 | `stlink_hard_reset` / `none` |
| `evidence_check` | 证据门数组（可选），全过才合格 | 见 usage-guide |
| `loop.stop_when` | 成功标准 | `consecutive_pass:2` |

## 3. 确定 vector_table_address（最重要）

```bash
arm-none-eabi-readelf -S app.elf | grep -i isr_vector   # 输出里的地址就是 LMA
```

- 普通 STM32（内部 flash 启动）：通常 `0x08000000`
- STM32N6 Debug 构建在内部 SRAM：段基址 0x34000000，向量表 **0x34000400**
- 不确定就先用 `gdb load` 跑一次，输出里的 `.isr_vector ... lma` 就是它
- **填错会把 SP/PC 设成 0 → CPU LOCKUP**（现象：gdb `load` 后 `Remote communication error` / 目标断开）

## 4. 校验 + DryRun

```bash
# 校验 config 解析
pwsh -NoProfile -Command "Import-Module 'scripts/lib/debug-loop.psm1' -Force; \$c=Read-BoardConfig 'profiles/myboard.config.psd1'; (Test-BoardConfig \$c).Count"

# DryRun（不碰硬件）
pwsh -NoProfile -ExecutionPolicy Bypass -File scripts/run_debug_loop.ps1 -Config profiles/myboard.config.psd1 -Iterations 2 -DryRun
```

## 5. 真机跑

```bash
# Ubuntu
pwsh -NoProfile -ExecutionPolicy Bypass -File scripts/run_debug_loop.ps1 -Config profiles/myboard.config.psd1 -Iterations 3 -ConsolePort /dev/ttyUSB0
```

---

## Ubuntu 特有注意事项

1. **gdb 版本坑（必看）**：Ubuntu 系统 `apt` 装的自带 `arm-none-eabi-gdb`（12.1）与 ST-LINK gdbserver
   不兼容（连上后报 `Truncated register 18 in remote 'g' packet` / `Architecture rejected target-supplied description`）。
   **必须用 ST 自带的 gdb 15.2**（从 STM32CubeIDE Linux 包内提取），在 profile `gdb_exe` 填它的绝对路径。
2. **psd1 必须 UTF-8 with BOM**。
3. 串口权限：`sudo usermod -aG dialout $USER` 后重新登录，才能打开 `/dev/ttyUSB0`。
4. ST-Link 免 root：运行 STM32CubeProgrammer 的 `install_udev_rules.sh`（详见 st-tools 安装文档）。

## 示例：从 STM32N647 换到 STM32F103ZET6

| 字段 | N647（多核） | F103ZET6（单核） |
|---|---|---|
| `core` | `cortex-m55` | `cortex-m3` |
| `apid` | 1 | **0** |
| `vector_table_address` | `0x34000400`（SRAM Debug） | `0x08000000`（内部 flash） |
| `external_loader` | 外部 NOR flash 时填 | 留空 |
| `expected_regex` | 按 app 打印 | 按 app 打印 |
| `gdb_exe` | ST 自带 gdb 15.2 | 同左 |

> F103 类单核 M3 走 SWD 直接烧内部 flash，**无需拨 BOOT 引脚**；N6 类带 TrustZone 的板在
> 运行模式下会被锁，需按板子 SOP 切下载模式。
