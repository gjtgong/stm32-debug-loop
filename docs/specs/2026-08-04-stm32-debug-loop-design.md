# stm32-debug-loop — 通用 STM32 自主调试循环工具

**日期**: 2026-08-04
**状态**: 设计定稿，待实现
**许可证**: Apache-2.0

## 1. 目标

让任何使用 **ST-Link + GDB server** 的 STM32 板都能跑通完整的自主调试循环：

```
检查 BOOT 状态 → 编译 → 启动 GDB server → gdb 烧录/load + 运行
  → 串口/日志抓取 → 正则判定现象 → 复位 → 循环
```

- **通用 STM32**：板级差异全部由 config 文件驱动，工具本身不绑定具体板子。
- **参考 profile**：预置 ATK-CNN647B / STM32N647（已验证可跑）。
- **开源可复用**：单文件夹自包含（依赖的脚本 vendored 进来），零硬编码，克隆即用。

## 2. 范围

### 做
- 通用 STM32 Cortex-M（N6/N647 为参考 profile）的调试循环驱动。
- 全流程 CLI + 逐次迭代的证据日志（复用 `serial.raw` / `session.json` / `STLINK_OK` 体系）。
- GDB server 的后台起停与就绪探测。
- gdb `load` + 从向量表设 SP/PC + `continue` 的模板化闭环（已验证）。

### 不做（守范围）
- GUI、pyocd、量产烧录器 UI。
- 通用 flash/erase/擦写管理（保持只做"调试循环"这一件事）。
- 外部 flash 量产镜像的构建/打包逻辑（Debug 构建跑 SRAM；量产镜像用户自理）。

## 3. 目录结构

```
stm32-debug-loop/
├── LICENSE                      # Apache-2.0
├── README.md                    # 安装、用法、"怎么适配你自己的板子"
├── config.example.psd1          # 配置模板（含全部字段注释）
├── profiles/
│   └── atk-cnn647b.config.psd1  # N647 参考 profile（板级事实 + 坑）
├── scripts/
│   ├── gdb_server.ps1           # ST-LINK_gdbserver 后台起/停/就绪探测
│   ├── run_debug_loop.ps1       # 循环驱动器（一次迭代的主逻辑）
│   ├── gdb_load.gdb.tmpl        # gdb 命令模板（load + 向量表 SP/PC + continue）
│   ├── serial_capture.ps1       # vendored：串口原始字节采集
│   ├── stlink_debug.ps1         # vendored：ST-Link 只读诊断 + 复位
│   └── debug_session.ps1        # vendored：复位同步采集（ExpectedRegex/FailRegex）
├── docs/
│   ├── stm32n6-n647-sop.zh-CN.md   # 板子 SOP：BOOT 状态表、接线、loader、TrustZone 坑、调试阶段证据收集规范
│   ├── ai-agent-sop.zh-CN.md       # AI 操作规范：授权矩阵 + 上下文压缩/防跑偏（证据即状态）
│   └── specs/
│       └── 2026-08-04-stm32-debug-loop-design.md  # 本文档
└── logs/                        # 每次迭代的证据输出目录（自动创建）
```

**Vendoring 说明**：`serial_capture.ps1` / `stlink_debug.ps1` / `debug_session.ps1` 从
`tools/windows-hardware-debug/scripts/` 原样复制（Apache-2.0 允许），README 中声明来源。
目标：单文件夹 = 全套，无外部依赖。

## 4. 配置模式（`board.config.psd1`）

PowerShell 数据文件（无第三方依赖），全部板级事实参数化：

```powershell
@{
    target = @{
        device     = 'STM32N647'          # 仅作标识/文档
        core       = 'cortex-m55'
        apid       = 1                    # GDB server -m：access_port_id
        interface  = 'SWD'                # -d
        gdb_port   = 61234
        serial     = '52FF00000000000000000000'   # 可空：单探头时可不填
    }
    cube_programmer = 'C:\ST\STM32CubeIDE_2.1.1\...\tools\bin'   # -cp
    external_loader = 'C:\...\MX25UM25645G_ATK-CNN647B_ExtMemLoader.stldr'  # 可空（SRAM app 不需要）

    serial = @{
        console_port = 'COM11'           # 可空：无串口时走视觉兜底
        baud         = 115200
    }

    project = @{
        elf                  = 'C:\...\01_LED_Appli.elf'
        vector_table_address = '0x34000400'   # 从向量表读 SP/PC（.isr_vector 实际 LMA）
        build_cmd            = 'C:\...\stm32cubeidec.exe --launcher.suppressErrors -nosplash ...'  # 可空：不编译
    }

    judgment = @{
        expected_regex = 'main|boot'      # 命中=通过
        fail_regex     = 'HardFault|ASSERT'
        capture_sec    = 20
    }

    reset = @{
        method = 'stlink_hard_reset'      # stlink_hard_reset | server_reset | serial_dtr_rts | none
    }
}
```

**通用性关键**：向量表地址、外部 loader、串口、正则全部由 config 决定——换一块 STM32 板只需
新建一个 profile，工具代码不动。

## 5. 一次迭代的数据流

1. **Preflight**：读取 config，输出本次迭代的板级事实清单；可先做一次 ST-Link `-DryRun`
   检查命令行与工具就绪。
2. **Build**（可选，`-Build` 开关）：按 `build_cmd` headless 编译，确认 ELF 时间戳更新。
3. **GDB server 起**：`gdb_server.ps1 -Config ...` 后台启动，轮询日志直到出现
   `ST-LINK device initialization OK`（超时则报"连接失败，检查 BOOT 状态/TrustZone 锁定"）。
4. **gdb 烧录 + 运行**：由模板生成 gdb 脚本 → `arm-none-eabi-gdb -batch` 执行：
   `file <elf>` → `target remote :<port>` → `load` → `break main` →
   `set $sp = *(uint*)vector_table_address` → `set $pc = *(uint*)(vector_table_address+4)` →
   `continue`。命中 `main` 视为"加载+启动成功"。
5. **现象判定**：`debug_session` / `serial_capture` 抓串口，按 `expected_regex`/`fail_regex` 判定；
   无串口（纯点灯）时记录"视觉兜底：请观察板载 LED"，不误报。
6. **记录结果**：每轮独立输出目录，包含 gdb/server 日志、`serial.raw`、`session.json`、
   `iteration.json`（通过/失败/证据）。
7. **复位**：按 `reset.method` 复位目标（`-hardRst` 优先，N6 已验证）。
8. **循环**：`-Iterations N` 或直到首次失败；每轮之间短暂间隔。

## 6. 证据与数据收集（调试阶段核心）

调试循环的**每一阶段都必须产出可核验的证据**，判定结论只能基于证据，不允许只报"命令成功"。

**每轮迭代的证据产物（独立输出目录 `logs/iteration-<n>/`）：**

| 阶段 | 证据文件 | 说明 |
|---|---|---|
| 编译 | `build.log` | headless build 原始输出；`elf.sha256` 记录构建哈希 |
| GDB server | `gdb-server.log` | server 原始日志（含 `ST-LINK device initialization OK`） |
| 烧录/运行 | `gdb-load.log` | gdb `-batch` 原始输出（`load` 结果、断点命中、寄存器值） |
| 串口采集 | `serial.raw` | **不可改写的原始字节**（权威证据） |
| 串口解码 | `serial.txt` | UTF-8 尽力解码；乱码不意味着原始数据损坏 |
| 判定 | `session.json` / `iteration.json` | ExpectedRegex/FailRegex 命中结果、各阶段退出码 |
| 复位 | `reset.log` | 复位命令与 ST-Link 输出 |

**证据规则（沿用 windows-hardware-debug 的 AI_AGENT_SOP）：**
- `serial.raw` 不可改写；任何解码/筛选/脱敏必须生成新文件。
- 空日志默认失败；只有任务明确预期目标静默时才允许空采集，并说明依据。
- `passed` = 配置的正反向证据检查通过，不代表系统所有功能正确。
- `completed_unverified` 按"动作完成但目标结果未验证"报告，不得改写成成功。
- 串口打开失败不循环复位目标；ST-Link 连接失败不用擦除/解锁/写寄存器探测。

**循环结束时的报告模板：**
```
环境 / 动作 / 授权依据 / 命令 / 原始日志路径 / 结构化结果路径 /
目标端证据（命中的表达式/计数器/状态）/ 结论(passed|completed_unverified|error) / 未知项
```

## 7. 错误处理

| 症状 | 处理 |
|---|---|
| server 起不来 / `No device found` | 报"检查 BOOT1/BOOT0（烧录调试须下载模式）、TrustZone 是否锁定、ST-Link 是否占用" |
| gdb `load` 后 CPU LOCKUP / 目标断开 | 报"向量表地址可能不对（N6 是段基址+0x400），SP/PC 被设 0 导致" |
| CLI 烧外部 flash 擦除失败 | 报"不要加 `freq=`，用默认 SWD 频率" |
| 串口打开失败 / 空日志 | 判定失败；提示检查端口占用/波特率；不循环复位 |
| 迭代超时 | 记录为 error，终止循环 |

## 8. 测试与验证

- **无硬件**：`-DryRun` 生成全部命令（server/gdb/采集）并校验 config 解析，不连目标。
- **真机冒烟**：ATK-CNN647B + 01_LED Debug 构建，跑 `-Iterations 2`，确认每轮
  `load → main → 判定 → 复位` 闭环、证据日志完整。
- **回归**：vendored 脚本保留原单测（如 `test-stlink-debug.ps1`）。

## 10. AI 上下文压缩与防跑偏规范

闭环调试由 Claude/Codex 自主驱动时，上下文压缩（context compaction）会导致状态丢失、行为跑偏。规范要求：

- **证据即状态**：AI 不以对话记忆为准；每次动作前重读 `logs/iteration-<n>/iteration.json`、`serial.raw` 与 SOP。
  证据文件是唯一权威状态。
- **压缩/交接前写快照**：任何会话压缩或交接前，写一段"调试状态快照"到 `logs/handoff.md`：
  `[板子 profile][当前 BOOT 状态][config 路径][已完成迭代/结果][下一步动作][待验证假设][已知坑]`。
- **板级事实不靠记忆**：BOOT 状态表、0x400 向量表偏移、`freq` 擦除坑、server 无持久模式等，
  压缩后重新读 SOP 确认，禁止从旧会话记忆推断。
- **防跑偏铁律**：
  - 不修改 config 里的板级事实（向量表地址/串口/loader/正则）。
  - 不扩大授权范围（flash/erase/任意 `-CliArgs` 需用户显式批准）。
  - 每个循环周期结束写一次状态快照。
  - 失败回到证据，不猜；连续 3 次失败停止并报告，不盲目重试。

## 9. 已知板级事实（参考 profile，进 SOP 文档）

- **N647 铁律**：BOOT1=1/BOOT0=0（下载模式）才能烧录/复位/调试；BOOT1=0（运行模式）只能跑 app，
  ST-Link 被 TrustZone 卡（HOTPLUG `Cannot connect to access port 0`、`-rst` error 32）。
- Debug 构建链接到 **内部 SRAM 0x34000000**，向量表实际 LMA **0x34000400**（0x400 偏移）。
- 量产镜像在外部 NOR flash（MX25UM25645G）@0x7010xxxx，烧录必须带外部 loader。
- GDB server **无持久模式**：gdb 断开即退出，每次会话需重启。
- `_estack`/`Reset_Handler`/`main` 用 ELF 符号解析，不硬编码。
