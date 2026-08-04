# stm32-debug-loop

通用 STM32 自主调试循环工具（Apache-2.0）。任何 ST-Link + GDB server 的
STM32 板都可运行：检查 BOOT → 编译 → GDB server → gdb load/run → 串口正则判定
→ 复位 → 循环，每阶段收集可核验证据。

> 状态：开发中，详见 `docs/specs/2026-08-04-stm32-debug-loop-design.md`
