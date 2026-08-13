# stm32-debug-loop 使用说明

通用 STM32 自主调试循环工具：**检查 BOOT → 编译 → GDB server → load/run → 串口正则判定 → 复位 → 循环**，每阶段收集可核验证据。Apache-2.0。

## 一、快速开始

### 1. 准备（物理侧）
- 板子切到**下载模式**（BOOT1=1/BOOT0=0；以板子 SOP 为准）。
- ST-Link SWD 接好。
- 串口 console 接好（CH340 之类），**记下当前 COM 号**——COM 口不固定，重插会变。

### 2. 准备（工具侧）
- STM32CubeIDE（内含 ST-LINK_gdbserver.exe 与 STM32_Programmer_CLI）。
- GNU Arm Embedded Toolchain（arm-none-eabi-gdb）。
- 本工具目录完整可用；Windows PowerShell 5.1+ 或 7。

### 3. 跑起来

```powershell
cd <stm32-debug-loop 目录>

# 3a. Dry-run：不碰硬件，校验命令生成
powershell -NoProfile -ExecutionPolicy Bypass -File scripts/run_debug_loop.ps1 `
  -Config profiles\atk-cnn647b.config.psd1 -Iterations 2 -DryRun

# 3b. 真机跑 3 轮（-ConsolePort 每次传当前 COM 口）
powershell -NoProfile -ExecutionPolicy Bypass -File scripts/run_debug_loop.ps1 `
  -Config profiles\atk-cnn647b.config.psd1 -Iterations 3 -ConsolePort COM11
```

> **跑前自动检查（preflight）**：真机运行前先跑 `scripts/preflight.ps1`——检查 config、ELF、
> ST-Link 探头、COM 口、目标连接；任一硬性检查失败即 `PREFLIGHT_FAIL` 退出，避免空跑。
> 可单独预览：`powershell -NoProfile -ExecutionPolicy Bypass -File scripts/preflight.ps1 -Config profiles\atk-cnn647b.config.psd1 -ConsolePort COMx -DryRun`（dry-run 跳过硬件检查）。

### 4. 看结果

每轮证据在 `logs\iteration-<n>\`：

| 文件 | 说明 |
|---|---|
| iteration.json | 本轮判定：build / load / judge / reset / status |
| gdb-load.log | load 结果（`Breakpoint 1, main` = 加载+启动成功） |
| gdb-server.log | 必须含 `ST-LINK device initialization OK` |
| serial.raw / serial.txt | 串口原始字节（不可改写）/ 解码文本 |
| reset.log | 复位命令输出 |

`iteration.json` 的 `status`：`pass`（正则判定通过）/ `fail` / `error`（本轮异常）。

---

## 二、换一块板子怎么用

工具本身与板子无关，**板子差异全在 config（.psd1）文件**。换板 = 新建一个 profile。

### 换工程（同一块板子，只换 ELF） vs 换板子

- **换工程**（板子不变，只换 app/ELF）：改 3 处即可 ——
  1. `project.elf`：新 ELF 的绝对路径；
  2. `project.vector_table_address`：新 `.isr_vector` 的 LMA（**必须 `readelf` 确认，别猜**，见下方步骤 3）；
  3. `judgment.expected_regex` / `fail_regex` + 对应 `evidence_check`：新 app 的串口特征 / 证据门。
  `target.*` / `serial.*` / `cube_programmer` / `external_loader` 等板级项**不动**。

```powershell
# 换工程：复制现有 profile，只改 elf / vector_table_address / 正则
Copy-Item profiles\atk-cnn647b.config.psd1 profiles\my-new-app.config.psd1
```

- **换板子**：下面全字段都要填（复制 `config.example.psd1` 或现有 profile 从头填）。

### 步骤

**1. 复制模板**

```powershell
Copy-Item config.example.psd1 profiles\myboard.config.psd1
```

> ⚠️ 保存为 **UTF-8 with BOM**（PS 5.1 的 `Import-PowerShellDataFile` 解析非 ASCII 需要；否则中文 `expected_regex` 变乱码、静默不匹配）。VS Code 默认无 BOM，需"另存为 UTF-8 with BOM"。

**2. 逐项填板子事实**

| 字段 | 填什么 | 示例 |
|---|---|---|
| target.device / core | 型号（仅作标识） | STM32N647 / cortex-m55 |
| target.apid | 多核板的访问端口 ID（GDB server `-m`） | 1 |
| target.gdb_port | GDB 端口 | 61234 |
| target.serial | ST-Link SN（单探头可留空） | 52FF65067180544931500287 |
| cube_programmer | STM32_Programmer_CLI 所在目录（server `-cp`） | C:\ST\...\tools\bin |
| gdb_server_exe / gdb_exe | 留空自动搜（C:\ST / GNU 工具链默认路径） | |
| external_loader | **仅烧外部 NOR flash 才填**；SRAM Debug 构建留空 | C:\...\*.stldr |
| serial.console_port | **兜底值**；COM 口不固定，运行时用 `-ConsolePort` 传当前端口 | 留空即可 |
| serial.baud | 串口波特率 | 115200 |
| project.elf | app 的 ELF 路径 | C:\...\app.elf |
| project.vector_table_address | **`.isr_vector` 的实际 LMA**（见下） | 0x34000400 |
| project.steady_state | 可选：app 到达此符号/地址后 gdb 停住，`register_read` 读到确定状态（确定性寄存器读） | 留空即可 |
| project.build_cmd | 可选：headless 编译命令；留空 = 不编译 | |
| judgment.expected_regex | app 会打印的**特征字符串**（命中=通过） | '请输入数据\|回车键结束' |
| judgment.fail_regex | 出现即失败的模式 | 'HardFault\|ASSERT' |
| judgment.capture_sec | 串口采集秒数 | 15 |
| reset.method | 复位方式（现支持 `stlink_hard_reset` / `none`） | stlink_hard_reset |
| evidence_check | **证据门数组**（可选）：`serial_regex` 串口特征 / `register_read` ST-Link 读寄存器 / `file_check` 主机侧文件检查 / `memory_dump` 内存快照。全部通过该轮才算合格 pass | `@{ type='serial_regex'; expected='...'; fail='...' }` |
| loop.stop_when | **成功标准**：`first_pass` / `consecutive_pass:N` / `iterations` | consecutive_pass:2 |
| loop.max_consecutive_fail | **失败兜底**：连续非合格轮数达到即停止（judge fail / gate 失败 / error 都算）；`0`=禁用，缺省 `3` | 3 |

`register_read` 证据门示例（点灯等硬件现象的客观验证）：
```powershell
evidence_check = @(
    @{ type = 'serial_regex';  expected = 'LED ON'; fail = 'HardFault' }        # 软件路径
    @{ type = 'register_read'; address = '0x<GPIO 寄存器地址>'; width = 32; mask = 0x400; expect = 0x400; label = 'LED 引脚电平' }  # 硬件电平
)
loop = @{ stop_when = 'consecutive_pass:2' }
```
`memory_dump` 证据门示例（内存内容验证 + 快照留档）：
```powershell
evidence_check = @(
    @{ type = 'memory_dump'; label = 'DMA 缓冲区'
       region = @(
           @{ start = '0x24000000'; length = 0x1000; width = 32
              expect = @( @{ offset = 0x0000; value = 0xDEADBEEF } )   # 区域首字 == 0xDEADBEEF
           }
           @{ start = '0x42000000'; length = 0x100 }   # 纯留档，不参与判定
       )
    }
)
```
- 每轮无条件把 region dump 成 `logs\iteration-<n>\memory-<label>.bin`（多 region 为 `memory-<label>-<n>.bin`），
  记录 SHA256 指纹进 `iteration.json`——判定失败也留档（故障现场）。
- **带 `expect` 的 region 参与判定**：全部断言通过该轮才算合格；不带 = 纯留档。
- 配了 `project.steady_state` 时在 gdb 停点确定性 dump；没配则用 ST-Link 读运行后现场。
- **注意**：多个 `memory_dump` 门必须用不同的 `label`，否则 `.bin` 文件名会互相覆盖；`timeout_sec` 上限 600（stlink_debug 的 ValidateRange），超大会被拒绝。

**memory_dump 换板要点（真机验证，机制跨板通用）**：

- ✅ **与板子型号无关**：ST-Link 读内存 / gdb `x/` 读内存是通用能力，任何 ST-Link + gdb server 的
  STM32 都能跑。`-Count` 单位是字节、`x/` + 主机端转二进制方案，都是跨板通用行为（STM32_Programmer_CLI
  v2.22.0 / GNU gdb 10.1 实测）。
- ⚠️ **`region.start` 必须换成这颗 MCU 的可读地址**：SRAM 基址每颗芯片不同——N6 内部 SRAM 是
  `0x34000000`，普通 F1/F4 SRAM 是 `0x20000000` 起、内部 flash 是 `0x08000000` 起。不确定就先探：
  ```powershell
  powershell -NoProfile -ExecutionPolicy Bypass -File scripts\stlink_debug.ps1 `
    -Action ReadMemory -Address 0x20000000 -Count 16 -Width 32
  ```
  能读到再用。
- ⚠️ **选稳定、已初始化的区域做断言**：复位/未初始化状态下部分区域不可读（如 N6 在 reset 时 SRAM
  未时钟使能，gdb 读会 `Cannot access memory`，ST-Link CLI 在 HOTPLUG 下仍可读）。expect 值要选
  运行中不变的位置（如向量表 SP）；运行中会变的地方不适合。
- ⚠️ **gdb `dump binary memory` 在 GNU Arm Embedded Toolchain 10.1 的 Windows 上有 bug**
  （`Failed to open ... Invalid argument`），本工具已内置改用 `x/` + 主机端转换规避，跨平台通用；
  你在 Linux 用新版 gdb 时 `dump` 本可用，本工具的 `x/` 方案仍然有效，无需改 config。

成功标准命中时循环停止并输出 **`TASK_SUCCESS`** + 写 `logs/result.json`（每轮命中的证据门、证据路径）；跑满未达标输出 `TASK_FAIL`。判定完全由 AI 通过证据门自验，无需人工目视。

**3. 怎么确定 `vector_table_address`（最重要）**

```bash
# readelf 看 .isr_vector 节的地址（就是向量表 LMA）
arm-none-eabi-readelf -S app.elf | grep -i isr_vector
```

- 普通 STM32（内部 flash 启动）通常 `0x08000000`。
- STM32N6 Debug 构建在内部 SRAM：段基址 0x34000000，向量表在 **0x34000400**（0x400 偏移）。
- 不确定就先用 `gdb load` 跑一次，输出里的 `.isr_vector ... lma` 就是它。
- 填错会把 SP/PC 设成 0 → CPU LOCKUP（见排障）。

**4. 校验 + Dry-run + 真机**

```powershell
# 校验 config 解析与字段
powershell -NoProfile -Command "Import-Module 'scripts\lib\debug-loop.psm1' -Force; $c=Read-BoardConfig 'profiles\myboard.config.psd1'; (Test-BoardConfig $c).Count"

# Dry-run（不碰硬件）
powershell -NoProfile -ExecutionPolicy Bypass -File scripts\run_debug_loop.ps1 -Config profiles\myboard.config.psd1 -Iterations 2 -DryRun

# 真机（COM 口填当前值）
powershell -NoProfile -ExecutionPolicy Bypass -File scripts\run_debug_loop.ps1 -Config profiles\myboard.config.psd1 -Iterations 3 -ConsolePort COMx
```

---

## 三、AI 自主运行（Claude / Codex）

对 AI 说一句话即可：

```
用 stm32-debug-loop 自主调试 <板子>：板子在下载模式，串口是 COMxx，跑 N 轮，直到日志通过。
```

AI 会遵守 `docs/ai-agent-sop.zh-CN.md`：证据即状态、运行前向使用者确认 COM 口（`-ConsolePort`）、上下文压缩前写 `logs/handoff.md` 状态快照、板级事实不靠记忆、连续 3 次失败停止报告。

---

## 四、排障

| 现象 | 原因 | 处理 |
|---|---|---|
| server 起不来 / `No device found on target` | 板子在运行模式（TrustZone 锁）或 ST-Link 被占 | 拨回 BOOT1=1/BOOT0=0；关掉占用 ST-Link 的程序 |
| gdb `load` 后 `Remote communication error` / 目标断开 | 向量表地址不对，SP/PC 被设 0 → LOCKUP | 核对 `vector_table_address` |
| 串口 `对端口 COMx 访问被拒绝` | 端口被别的程序占用 | 关串口终端；确认端口号 |
| 判定一直 fail（空 serial.raw） | COM 口不对 / 波特率错 / app 不打印 | `-ConsolePort` 传对端口；核对 `expected_regex` |
| 中文 expected_regex 匹配不上 | config 不是 UTF-8 with BOM | 另存为 UTF-8 with BOM |
| gdb `Undefined command: ""` | .gdb 脚本带 BOM（本工具已避免） | 用工具生成，不要手改脚本 |

---

## 五、安全边界

- 只做**调试循环**：load 到 RAM、串口采集、复位。
- **不**烧外部 flash、不擦除、不改 Option Byte / 安全状态（量产镜像烧录请用带 loader 的 STM32CubeProgrammer）。
- 复位等目标控制动作按 config 声明的方法执行；任意 CLI 参数需显式授权。

## 六、可视化仪表盘

`run_debug_loop.ps1` 每轮结束自动重生成 `logs/report.html`，双击打开看三块：

- **板子状态**：profile / 芯片 / 内核 / AP ID / 串口（取最新 `serial.json` 的实际端口，不再是 config 兜底）/ 向量表 / 成功标准等。
- **调试进度**：进度条 + 逐轮列表（judge / 各证据门 / 是否合格）。
- **待办任务**：成功标准+待过门（各门最近一轮通过态）+ 手动清单（`tasks.json`，只读）。

**实时查看**（跑循环时盯着进度推进，不用手动刷新）：起本地服务器
`powershell -NoProfile -ExecutionPolicy Bypass -File scripts\serve_dashboard.ps1 -Config profiles\myboard.config.psd1 -LogsDir logs`，
浏览器打开 `http://localhost:8765/`，页面每 2 秒自动拉取最新数据、原地重绘（不整页跳转）。

静态文件手动刷新：`powershell -NoProfile -ExecutionPolicy Bypass -File scripts\build_report.ps1 -Config profiles\myboard.config.psd1 -LogsDir logs`。
状态徽章：有 `result.json` → 成功/失败（坏 JSON → 读取异常）；无但有条 `iteration-*` → 运行中；都无 → 尚未运行。
每次新跑开始会自动清掉上一轮证据，仪表盘从"运行中"开始，不再显示旧的"成功"。
