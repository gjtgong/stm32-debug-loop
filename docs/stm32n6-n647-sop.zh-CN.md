# ATK-CNN647B / STM32N647 板子 SOP

## 1. BOOT 状态判断（N647 铁律）

| BOOT1 | BOOT0 | 模式 | 允许的动作 |
|---|---|---|---|
| 1 | 0 | 下载模式（ROM bootloader） | 烧录 / 复位 / ST-Link 调试 **必须在此模式** |
| 0 | 任意 | 运行模式（启动外部 flash app） | 只能跑 app；ST-Link 复位/调试被 TrustZone 卡 |

运行模式下的典型失败：
- ST-Link HOTPLUG：`Cannot connect to access port 0`
- 软件复位 `-rst`：`Unable to run MCU! Error code: 32`
- 硬件复位 `-hardRst`：可能偶尔能通

**操作顺序**：烧录/调试前先把板子切到 BOOT1=1/BOOT0=0；跑 app 再切回 BOOT1=0 并复位。

## 2. 接线与工具

- ST-Link SWD（SN 52FF00000000000000000000，FW V2J47S7），电压 ~3.28V。
- 串口 console：**COM11**（CH340 USB 转串口），**115200/8N1**。USART1 引脚 **PE5=TX, PE6=RX**（注意：拔插后端口可能改变，以设备管理器为准）。
- 工具：ST-LINK_gdbserver.exe（v7.x）、CubeIDE 内置 STM32CubeProgrammer、arm-none-eabi-gdb。

## 3. 镜像与地址

- 量产 app：外部 NOR flash MX25UM25645G @**0x7010xxxx**（XIP），烧录必须带外部 loader `MX25UM25645G_ATK-CNN647B_ExtMemLoader.stldr`。
- Debug 构建：链接到内部 SRAM **0x34000000**，向量表实际 LMA **0x34000400**（0x400 偏移）。gdb `load` 不会设 PC——必须从向量表手动设 SP/PC（`set $sp=*(0x34000400); set $pc=*(0x34000404)`）。
- 参考 demo：**05_Serial**（USART1 @115200，每 2s 打印 `请输入数据，以回车键结束`）→ expected_regex = `请输入数据|回车键结束`。
- 符号：用 ELF 符号解析（`_estack`/`Reset_Handler`/`main`），不硬编码。

## 4. 调试阶段：数据与证据收集（强制）

每一轮迭代在 `logs/iteration-<n>/` 收集：

| 阶段 | 证据 | 判定要点 |
|---|---|---|
| 编译 | build.log + elf 哈希 | 0 error（匹配 `error:`/`make: ***`） |
| server | gdb-server.log | 必须含 `ST-LINK device initialization OK` |
| 烧录/运行 | gdb-load.log | `Breakpoint 1, main` = 加载+启动成功 |
| 串口 | serial.raw（原始，不可改）+ serial.txt | expected/fail 正则 |
| 复位 | reset.log | 复位命令输出 |

规则：`serial.raw` 不可改写；空日志默认失败；`passed` 只代表配置的检查通过；`completed_unverified` 不得写成成功；失败不用破坏性手段探测。

## 5. 已知坑

1. **向量表偏移 0x400**：从段基址 0x34000000 读会把 SP/PC 设成 0 → CPU LOCKUP → gdb `Remote communication error`。
2. **gdb 脚本路径必须正斜杠**：`file "C:\Users\..."` 的反斜杠会被 gdb 当转义符吞掉（路径损坏）。模块已自动转正斜杠。
3. **CLI 烧外部 flash 不能加 `freq=`**：会 `Error: failed to erase memory`；用默认 SWD 频率。
4. **GDB server 无持久模式**：gdb 断开即退出，每次会话需重启。
5. **server 连不上**：先查 BOOT 状态（下载模式）和 TrustZone 锁定。
6. **`.psd1` profile 必须 UTF-8 with BOM**：PS5.1 `Import-PowerShellDataFile` 解析非 ASCII 需要 BOM，否则中文 expected_regex 变乱码静默不匹配。
