# stm32-debug-loop — 调试仪表盘（report.html 可视化）

**日期**: 2026-08-13
**状态**: 设计定稿，待实现
**许可证**: Apache-2.0

## 1. 背景与问题

调试循环目前是**纯 CLI**：每轮证据落在 `logs/iteration-<n>/`（`iteration.json`、`serial.raw/txt/json`、
`gdb-load.log` 等），结束时 `result.json` 汇总。要看"板子状态 / 调试进度 / 还剩什么任务"，得手动翻 JSON、
读 `handoff.md`，不直观；跑多轮时也没有一个能边跑边盯进度的视图。

**目标**：加一个**图形化仪表盘**，用一个自包含 `report.html`（双击在浏览器打开）展示三块：
① 板子状态、② 调试进度、③ 待办任务（成功标准+待过门 / 手动清单 / 流程流水线）。
**零服务器、零第三方依赖**，贴合项目"单文件夹、克隆即用"原则。

## 2. 范围

### 做
- 新增 `scripts/build_report.ps1`：读 `logs/` 证据 + config profile + `tasks.json` → 生成自包含 `report.html`。
- 纯函数抽到模块 `scripts/lib/debug-loop.psm1` 可单测；新增无硬件单测。
- `report.html` 内放 `<meta http-equiv="refresh" content="3">` 自动刷新（跑时盯进度，无需常驻服务）。
- `run_debug_loop.ps1` 每轮结束后自动调一次 `build_report.ps1`（`try/catch` 包裹，失败不影响循环）。
- 文档同步：`README.md` / `usage-guide.zh-CN.md` / `config.example.psd1`（如有需要）。

### 不做（守范围）
- **不做常驻 HTTP 服务器**、不做浏览器内直接编辑/持久化（勾选手动清单 = 要写回磁盘，需要后端，与零依赖冲突）。
  手动清单只读展示，勾选态由用户在 `tasks.json` 里改。
- 不做 Electron/Tauri 桌面应用、不做 WPF/WinForms 原生窗口。
- 不做 `.bin` 内存快照的可视化渲染 / hex 查看器（留档文件只给路径 + SHA256，可事后用外部工具看）。
- 不替代 `logs/handoff.md`（那是 AI 上下文压缩快照）；仪表盘面向**人**，不参与 AI 判定。
- 不做历史多轮 `serial.txt` 全文内嵌（只展示每轮判定结论与证据路径）。

## 3. 新增文件

| 文件 | 作用 | 是否提交 |
|---|---|---|
| `scripts/build_report.ps1` | 读证据 → 生成 `report.html`（纯文件读写，不碰硬件） | 提交 |
| `scripts/report-template.html` | HTML/CSS/JS 外壳，含 `__DASHBOARD_DATA__` 占位符 | 提交 |
| `tasks.json`（仓库根） | 用户手动维护的调试清单（只读展示） | 提交（含示例内容） |
| `scripts/tests/test-build-report.ps1` | 无硬件单测 | 提交 |
| `logs/report.html` | 生成物（`.gitignore` 已忽略 `logs/*`） | 不提交 |

## 4. 架构与数据流

### 4.1 生成管线（client-side render）

`report-template.html` 是一份完整的 HTML/CSS/JS，内部 `__DASHBOARD_DATA__` 是唯一占位符。
`build_report.ps1` 只做三件事：**读数据模型 → 转 JSON → 替换占位符 → 写 `report.html`**。
JS 在浏览器加载时从内嵌 JSON 渲染全部面板。这样 PowerShell 侧几乎无 HTML 拼接，模板可独立调试。

```
config.psd1 ─┐
logs/*.json ─┼─> Get-DashboardData ─> [数据模型] ─> ConvertTo-Json ─┐
tasks.json ──┘                                                     ├─> report-template.html ─> report.html
                                                                   ┘  (替换 __DASHBOARD_DATA__)
```

### 4.2 文件 → 面板映射

| 面板 | 数据来源 |
|---|---|
| 状态徽章 / 更新时间 | `result.json` 是否存在 + 生成时间 |
| 板子状态 | config profile（`target.*` / `serial.*` / `project.*` / `loop.*`）；COM 口取 config `serial.console_port` |
| 流程流水线 | 最新一轮 `iteration.json` 的 `build` / `load` / `judge` / `qualified` / `reset_exit` |
| 调试进度（逐轮列表 + 进度条） | 各 `iteration-<n>/iteration.json`（逐轮）；`result.json`（总状态 / `iterations_run` / `stop_reason`） |
| 成功标准 + 待过门 | config `loop.stop_when` + `evidence_check[]`；各门最近一轮通过态取自最新 `iteration.json` 的 `gates[]` |
| 手动清单 | `tasks.json` |

### 4.3 布局（已与用户确认）

- **顶部状态条**（全宽）：板子名 · 状态徽章（运行中/成功/失败/尚未运行）· 更新时间 · 第 N/M 轮。
- **全宽流水线**：5 段横向步骤条（编译 → 烧录/运行 → 串口判定 → 证据门 → 复位），done 绿 / pending 灰 / fail 红。
- **三列**：
  - 左（窄）**板子状态**：静态事实键值对。
  - 中（最宽）**调试进度**：进度条 + 逐轮列表（每轮：轮次 + judge 胶囊 + 各证据门胶囊 + 状态）。
  - 右（窄）**待办任务**：成功标准 + 待过门（各门最近一轮通过态）+ 手动清单（勾选框）。

## 5. 数据模型（`Get-DashboardData` 返回 `[ordered]`）

```powershell
[ordered]@{
  generated_utc  = '...'                     # 生成时刻（模板内显示"更新于"）
  status         = 'not_run'|'running'|'success'|'fail'|'error'   # 见 §6
  stop_reason    = '...'                     # result.json.stop_reason，无则空
  criterion      = '连续 2 轮合格'           # 由 loop.stop_when 翻译（first_pass/consecutive_pass:N/iterations）
  iterations_run = 0                         # 已跑轮数
  consecutive_pass = 0                       # 当前连续合格轮数（进度条分子）
  board          = @{ profile; device; core; apid; interface; gdb_port; console_port;
                      vector_table_address; steady_state; stop_when; max_consecutive_fail; elf }
  rounds         = @( @{ iteration; judge; qualified; status; gates=@(...); reset; evidence; build; load } )
  pipeline       = @( @{ stage; state } )    # stage ∈ 编译/烧录运行/串口判定/证据门/复位；state ∈ done|pending|fail|skipped
  gates_summary  = @( @{ type; label; pass; detail } )   # 最近一轮各证据门通过态（成功标准+待过门）
  tasks          = @( @{ id; title; done; note } )
  warnings       = @( '...' )                # 读取中遇到的非致命问题（缺文件/坏 JSON 等）
}
```

- 所有文件读取都**非致命**：缺文件/坏 JSON 只影响对应面板（置空 + 记入 `warnings`），绝不让整页崩。

## 6. 运行状态判定

| 条件 | `status` | 徽章 |
|---|---|---|
| `result.json` 存在且 `task_status == 'success'` | `success` | 成功（绿） |
| `result.json` 存在且 `task_status != 'success'` | `fail` | 失败（红） |
| 无 `result.json`，但存在 ≥1 个含 `iteration.json` 的 `iteration-*` 目录 | `running` | 运行中（蓝） |
| `result.json` 存在但坏 JSON（无法解析） | `error` | 读取异常（红） |
| 两者皆无 | `not_run` | 尚未运行（灰） |

## 7. 流程流水线（5 段，全部来自 `iteration.json`）

| 段 | 依据字段 | done 判据 |
|---|---|---|
| 编译 | `build` | `ok`（`skipped` → skipped/灰） |
| 烧录/运行 | `load` | `main-hit` |
| 串口判定 | `judge.status` | `pass` |
| 证据门 | `qualified` | `true` |
| 复位 | `reset_exit` | `== 0`（`reset.method == 'none'` → skipped） |

取**最新一轮** `iteration.json` 渲染；该段之后尚未走到的段标 `pending`。BOOT 模式在板子状态面板以静态事实展示
（config 声明，不在逐轮流水线里）。

## 8. 手动清单格式（`tasks.json`）

```json
{ "tasks": [
  { "id": "boot-check", "title": "检查 BOOT 拨码", "done": true,  "note": "BOOT1=1/BOOT0=0" },
  { "id": "com-check",  "title": "核对 COM 口",   "done": false }
]}
```

- 字段：`id`（唯一，非必填）、`title`（必填）、`done`（bool，缺省 false）、`note`（可选）。
- 只读展示；缺文件或坏 JSON → 清单区显示"在 `tasks.json` 里添加任务"提示（非致命）。

## 9. 模块纯函数（`scripts/lib/debug-loop.psm1`）

```powershell
# 读 config + logs + tasks -> 数据模型 [ordered]（见 §5）。所有读失败非致命，记入 warnings。
function Get-DashboardData {
    param([Parameter(Mandatory=$true)][hashtable]$Config,
          [Parameter(Mandatory=$true)][string]$LogsDir,
          [string]$TasksPath)
}

# 读 report-template.html，把 __DASHBOARD_DATA__ 替换为数据模型的 JSON，返回完整 HTML 字符串。
# 找不到模板 / 找不到占位符 -> throw（由 build_report.ps1 捕获后报非零退出码）。
function ConvertTo-DashboardHtml {
    param([Parameter(Mandatory=$true)][object]$Data,
          [Parameter(Mandatory=$true)][string]$TemplatePath)
}
```

- `Get-DashboardData` 用 `Get-ChildItem logs/iteration-*` 收集轮次，按 `iteration` 字段排序；缺
  `iteration.json` 的目录生成一条 `status='unknown'` 的占位轮并记 warning。
- 全部导出（`Export-ModuleMember` 追加函数名）。

## 10. build_report.ps1 接口

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File scripts\build_report.ps1 `
  -Config profiles\atk-cnn647b.config.psd1 `
  -LogsDir logs `
  -Tasks tasks.json `
  -Output logs\report.html
```

| 参数 | 缺省 | 说明 |
|---|---|---|
| `-Config` | （必填） | 板子 config（`Read-BoardConfig` 读） |
| `-LogsDir` | `logs` | 证据目录 |
| `-Tasks` | `tasks.json` | 手动清单路径；不存在不报错（空清单 + 提示） |
| `-Output` | `logs/report.html` | 输出 HTML |
| `-DryRun` | 开关 | 只读数据模型、打印将写出的路径与关键计数，不写文件 |

流程：`Read-BoardConfig` → `Get-DashboardData` → `ConvertTo-DashboardHtml` → `Set-Content -Encoding UTF8`
（HTML 用 UTF-8，`<meta charset="utf-8">`）。任何一步抛错 → 非零退出码 + stderr 信息，不生成半成品文件。

## 11. 错误处理

| 症状 | 处理 |
|---|---|
| `logs/` 不存在 / 无任何迭代 | `status=not_run`，页面显示"尚未运行，请先跑 `run_debug_loop.ps1`" |
| 某轮 `iteration.json` 缺失或坏 JSON | 该轮显示"—/unknown" + warning，不影响其他轮 |
| `result.json` 坏 JSON | `status=error`，warning 记录，其余面板照常 |
| `tasks.json` 缺失 / 坏 JSON | 清单区显示"在 tasks.json 里添加任务"提示 |
| `report-template.html` 缺失 / 无占位符 | `build_report.ps1` 报错退出，不写半成品 |
| 循环内调用报告失败 | `run_debug_loop.ps1` 的 `try/catch` 吞掉，记 warning，循环继续 |

## 12. 测试与验证（TDD）

新增 `scripts/tests/test-build-report.ps1`（无硬件，纯 fixture 文件）：

- `Get-DashboardData`：
  - 空 `logs/` → `status=not_run`。
  - 有 `result.json`（success）→ `status=success`、`rounds.Count` 正确、`criterion` 翻译正确。
  - 有 `result.json`（stop_reason=fail）→ `status=fail`。
  - 无 `result.json` + 有 `iteration-1` → `status=running`。
  - 某轮缺 `iteration.json` → 生成 `status=unknown` 占位轮 + warning。
  - `tasks.json` 缺失 → `tasks` 空 + warning；存在 → 正确解析 `done`。
  - config `stop_when=consecutive_pass:2` → `criterion='连续 2 轮合格'`。
  - 坏 JSON（某轮）→ 该轮 unknown，不 throw。
- `ConvertTo-DashboardHtml`：
  - 返回字符串含三块面板标题（`板子状态` / `调试进度` / `待办任务`）、状态徽章文本、轮次数。
  - 不含残留 `__DASHBOARD_DATA__`；内嵌 JSON 能被 `ConvertFrom-Json` 回读。
- `build_report.ps1` 端到端：喂 fixture logs + config → `-Output` 文件存在、含预期标记；`-DryRun` 不写文件。
- 回归：现有 `test-config.ps1` / `test-loop.ps1` 等全部通过；`run_debug_loop.ps1` 加"报告失败不中断循环"的
  DryRun 断言。

## 13. 文档更新

- `README.md`：加"可视化仪表盘"一段（`build_report.ps1` 用法 + 双击 `logs/report.html`）。
- `usage-guide.zh-CN.md`：加仪表盘小节，说明三块面板、`tasks.json`、运行状态判定。
- `config.example.psd1`：若需要，加 `loop.stop_when` 到 criterion 翻译的注释。
