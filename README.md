# stm32-debug-loop

[![License: Apache-2.0](https://img.shields.io/badge/License-Apache_2.0-blue.svg)](LICENSE)

通用 STM32 自主调试循环工具（[Apache-2.0](LICENSE)）。任何 ST-Link + GDB server 的 STM32 板都能跑通：
**检查 BOOT → 编译 → GDB server → gdb load/run → 证据门判定 → 复位 → 循环**，每阶段收集可核验证据。
证据门支持：串口正则（`serial_regex`）、ST-Link 读寄存器（`register_read`）、**内存快照（`memory_dump`，
把 SRAM/外设区 dump 成 `.bin` + SHA256 指纹，可带 per-region 期望断言）**、主机侧文件检查（`file_check`）。

> 完整使用说明与换板子指南见 [docs/usage-guide.zh-CN.md](docs/usage-guide.zh-CN.md)。

## 快速开始

```powershell
# 1. 复制 config 模板并填写你的板子事实（.psd1 必须 UTF-8 with BOM，见下）
Copy-Item config.example.psd1 myboard.config.psd1

# 2. 运行单元测试（无硬件）
powershell -NoProfile -ExecutionPolicy Bypass -File scripts/tests/test-config.ps1
powershell -NoProfile -ExecutionPolicy Bypass -File scripts/tests/test-loop.ps1

# 3. Dry-run（不碰硬件，检查命令生成）
powershell -NoProfile -ExecutionPolicy Bypass -File scripts/run_debug_loop.ps1 -Config profiles/atk-cnn647b.config.psd1 -Iterations 2 -DryRun

# 4. 真机跑 3 轮（板子需在下载模式 BOOT1=1/BOOT0=0；-ConsolePort 传当前 COM 口，COM 口不固定）
powershell -NoProfile -ExecutionPolicy Bypass -File scripts/run_debug_loop.ps1 -Config profiles/atk-cnn647b.config.psd1 -Iterations 3 -ConsolePort COM11
```

## 适配你自己的 STM32 板

1. 复制 `config.example.psd1` 为 `myboard.config.psd1`，填：`target.apid`（多核板选 core）、
   `target.gdb_port`、`cube_programmer`、`project.elf`、`project.vector_table_address`
   （`.isr_vector` 的 LMA，可先用 `gdb load` 输出确认）、`serial.console_port`
   （无串口留空=视觉兜底）、`judgment.expected_regex/fail_regex`、`reset.method`。
2. 外部 flash 板型加 `external_loader` 路径；SRAM Debug 构建留空。
3. **`.psd1` 必须保存为 UTF-8 with BOM**（PS 5.1 的 `Import-PowerShellDataFile` 解析非 ASCII
   需要 BOM；否则中文 expected_regex 变乱码、静默不匹配）。
4. 用 `-DryRun` 校验，再上真机。

### memory_dump 换板说明（机制通用，区域要改）

`memory_dump` 内存快照**与板子型号无关**——任何 ST-Link + gdb server 的 STM32 都能用
（ST-Link 读内存 / gdb `x/` 读内存是通用能力，真机验证过）。换板只需改 config 里的
`region.start`：填这颗 MCU 的**可读内存地址**（SRAM 基址每颗芯片不同，如 N6 是 `0x34000000`、
普通 F1/F4 是 `0x20000000` 起；不确定就先 `stlink_debug.ps1 -Action ReadMemory` 探一下）。
`length` ≤ 1MB，`width` 8/16/32。详见 `docs/usage-guide.zh-CN.md` §二。

## AI 自主运行规范

由 Claude/Codex 自主驱动循环时，必须遵守 `docs/ai-agent-sop.zh-CN.md`：证据即状态、
上下文压缩前写 `logs/handoff.md` 状态快照、板级事实不靠记忆、防跑偏铁律（连续 3 次失败停止）。

## 证据与输出

每轮 `logs/iteration-<n>/`：build.log / gdb-server.log / gdb-load.log / serial.raw /
serial.txt / serial.json / iteration.json / reset.log；配置了 `memory_dump` 门时另有
`memory-<label>.bin` 内存快照（带 SHA256 指纹，记录在 iteration.json 的 `dump_files`）。
`serial.raw` 与 `memory-*.bin` 都是不可改写的原始证据。规则见 `docs/stm32n6-n647-sop.zh-CN.md`。

## 可视化仪表盘

调试过程会生成一个自包含的 `logs/report.html`，双击即可在浏览器查看：板子状态 / 调试进度（逐轮 pass/fail）/
待办任务（成功标准+待过门 / 手动清单 / 流程流水线）。

![仪表盘示例](docs/dashboard-example.png)

**实时看进度**（跑循环时盯着流水线逐段变绿、逐轮推进，不用手动刷新）——起一个小本地服务器：

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File scripts\serve_dashboard.ps1 -Config profiles\atk-cnn647b.config.psd1 -LogsDir logs
```

然后浏览器打开 `http://localhost:8765/`，页面每 2 秒自动拉取最新数据、原地刷新。

静态文件（双击 `logs/report.html`）也可用；`run_debug_loop.ps1` 每轮结束会自动重写它。手动刷新：

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File scripts\build_report.ps1 -Config profiles\atk-cnn647b.config.psd1 -LogsDir logs
```

手动任务清单在仓库根 `tasks.json` 里维护（`title` 必填、`done` 可选、`note` 可选），仪表盘只读展示。

## Vendored 脚本

`serial_capture.ps1` / `stlink_debug.ps1` / `debug_session.ps1` 原样复制自
`tools/windows-hardware-debug`（Apache-2.0），见 `scripts/README-vendored.md`。

## 反馈与贡献

**发现 bug？有问题？想提改进？非常欢迎！**

- 提 **Issue**（bug / 疑问 / 功能建议）：<https://github.com/gjtgong/stm32-debug-loop/issues>
- 直接发 **Pull Request**：fork 后提交改进
- 其他板子的使用经验、踩坑记录、文档补充，都欢迎反馈

有 bug 请指出，我们一起把它修好、做得更好。

## 许可

[Apache-2.0](LICENSE)。
