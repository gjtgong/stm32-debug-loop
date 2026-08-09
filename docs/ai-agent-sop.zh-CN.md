# stm32-debug-loop AI 操作规范（Claude / Codex）

约束 AI 自主驱动本工具时的行为，防止上下文压缩导致状态丢失、闭环调试跑偏。

## 1. 证据即状态
- AI 不以对话记忆为准。每次动作前重读 `logs/iteration-<n>/iteration.json`、`serial.raw` 和本文档。
- `iteration.json` 是上一轮的唯一权威结论；`serial.raw` 是不可改写的原始证据。

## 1.1 COM 口不固定
串口 COM 口会随 USB 重插改变（如 COM8 → COM11）。**每次运行前向使用者确认当前 COM 口**，
用 `-ConsolePort` 传给 `run_debug_loop.ps1`，不要依赖 profile 里的默认值；无法确认时不要猜。

## 1.2 任务完成判定（如何知道做完了）
1. **先定完成标准**：任务含糊时先向使用者澄清"什么叫完成"（串口有特征输出？连续几轮稳定？某个寄存器/GPIO 状态？），不许猜。
2. **翻译成证据门**：把标准映射到 config 的 `evidence_check`（`serial_regex` 串口特征 / `register_read` ST-Link 读寄存器 / `memory_dump` 内存快照（`.bin` + SHA256 指纹，可带 per-region 期望断言）/ `file_check` 主机侧文件）与 `loop.stop_when`（如 `consecutive_pass:2`）。
3. **逐条对照证据评估**：一轮 `qualified` = 主判定 pass **且所有证据门通过**；连续 K 轮合格（每轮间有复位）才 `TASK_SUCCESS`。
4. **如实报告**：`TASK_SUCCESS` 必须附 `logs/result.json` 与每轮证据路径；未达标报 `TASK_FAIL` + 诊断；`completed_unverified` 不得写成成功。
- 工具给出的确定性完成信号：`TASK_SUCCESS` / `TASK_FAIL` + `result.json`（含每轮命中的证据门）。AI 不在此之外虚报完成。

## 2. 上下文压缩/交接前的状态快照
任何会话压缩、切换、交接前，必须在 `logs/handoff.md` 写一段快照：
```text
板子/BOOT/工具: <profile 名> | <下载/运行模式> | <工具版本>
配置: <config 绝对路径>
进度: 第 N 轮 pass/fail（附 iteration.json 路径）
下一步: <明确动作，如 "重跑第 4 轮，检查 gdb-load.log">
假设/风险: <当前假设或已踩的坑>
```
压缩恢复后：先读 `logs/handoff.md` 与最新 `iteration.json`，再动作。

## 3. 板级事实不靠记忆
BOOT1/BOOT0 状态表、0x400 向量表偏移、`freq` 擦除坑、server 无持久模式等，
一律以 `docs/stm32n6-n647-sop.zh-CN.md` 为准；禁止从旧会话记忆推断。

## 4. 防跑偏铁律
- 不修改 config 里的板级事实（向量表地址 / 串口 / loader / 正则）。
- 不扩大授权范围：flash/erase/任意 `-CliArgs` 需用户显式批准。
- 每个循环周期结束写一次状态快照到 `logs/handoff.md`。
- 失败回到证据，不猜；连续 3 次失败停止并报告，不盲目重试（现由脚本强制：`loop.max_consecutive_fail` 缺省 3，`result.json` 的 `stop_reason` 会区分停止原因）。

## 5. 授权矩阵
| 类别 | 动作 | 处理 |
|---|---|---|
| 主机只读 | 列 COM、`-DryRun`、读证据日志 | 可直接执行 |
| 目标诊断 | load/run、串口采集、寄存器读、内存快照读（memory_dump：ST-Link / gdb 读内存写 `.bin`） | 循环脚本范围内可执行 |
| 目标控制 | 复位（-hardRst） | config 声明方法内可执行 |
| 破坏性 | flash/erase/任意 CLI 参数 | 需用户显式批准 |
