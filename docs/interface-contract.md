# Whinset 接口契约与实时事件协议 — 2.6.0

本页是 GUI、自动化脚本与外部 Agent 的正式接口说明。CLI 与 GUI 消费同一契约；命令行用法见 [cli.md](cli.md)，运行记录见 [operations.md](operations.md)。

> 3.0.0-beta.1 补充：契约版本仍为 1。为防凭据泄漏，事件与结果中的 `Message`、`FailureReason` 及 `Data` 展平字段中的敏感键值会经脱敏（替换为 `[REDACTED]`）。`-EventsPath` 文件名必须精确为 `events.jsonl`（区分大小写）且目标不能是重解析点。完整的 Agent 解析、预设和重定向示例见 [Agent 与自动化集成指南](agent-automation.md)。

## 契约版本

- 接口契约版本：`ContractVersion = 1`
- 事件协议版本：`EventProtocolVersion = 1`
- 用 `whinset contract -Json` 查询当前版本、全部命令、事件名、逐项状态和退出码。

## JSON 结果契约

`apply -Json`（及 `status`、`recover` 等命令的 `-Json`）输出一个 JSON 文档。2.6.0 在该文档中新增 `Contract` 对象，作为统一结果契约；原有字段（`Ok`、`ExitCode`、`Status`、`StopAll`、`RunId`、`PlanHash`、`RunDirectory`、`LogPath`、`State`、`Recovery`、`Results`、`Error`、`ErrorDetails`）保持不变。

`Contract` 字段：

| 字段 | 含义 |
| --- | --- |
| `ContractVersion` / `EventProtocolVersion` | 契约与事件协议版本 |
| `GeneratedAt` | 结果生成时间（UTC ISO-8601） |
| `Ok` | 退出码是否为 0 |
| `ExitCode` | 退出码（见下表） |
| `Status` | 运行状态：`Complete`、`CompletedWithFailures`、`Incomplete`、`Canceled`、`ElevationDenied`、`AwaitingReboot` 等 |
| `RestartRequired` | 是否要求重启（退出码 3010） |
| `Cancelled` | 是否由用户取消 |
| `ElevationDenied` | UAC 是否被拒绝（退出码 4） |
| `EnvironmentBlocked` | 环境未就绪（退出码 5） |
| `FailureReason` | 顶层失败原因（无失败时为空） |
| `RunId` / `PlanHash` / `LogPath` | 运行编号、计划哈希、运行目录日志路径 |
| `Summary` | 各逐项状态的计数 |
| `Items` | 逐项结果数组（见下） |

逐项状态只使用以下十种取值（`ItemStates`）：

`Pending`、`Running`、`Verified`、`Reused`、`InstalledUnverified`、`InstallFailed`、`Skipped`、`Blocked`、`AwaitingRestart`、`Cancelled`

逐项字段：

| 字段 | 含义 |
| --- | --- |
| `Id` / `Name` / `Kind` | 操作标识、名称、类型 |
| `State` | 上表十种之一 |
| `InstallationStatus` | 安装事实（安装器观察到的结果） |
| `VerificationStatus` | 验证结果（安装后检查） |
| `Phase` | 当前阶段（如 `Dependency`、`Installation`、`Verification`） |
| `Location` | 实际安装/部署位置（来自计划） |
| `FailureReason` | 失败原因（成功时为空） |
| `RestartRequired` | 该操作是否要求重启 |

判定原则：安装器退出成功不等于已验证。`Succeeded`/`Warning` 且验证失败时报告 `InstalledUnverified`，而不是 `Verified`。

映射规则（内部 `Status` → 契约 `State`）：

| 内部状态 | 契约状态 |
| --- | --- |
| `AlreadyInstalled` | `Reused` |
| `Succeeded` / `Warning`（验证通过） | `Verified` |
| `Succeeded` / `Warning`（验证失败） | `InstalledUnverified` |
| `AwaitingReboot` | `AwaitingRestart` |
| `Skipped` | `Skipped` |
| `Failed`（安装事实为 Installed/Existing） | `InstalledUnverified` |
| `Failed`（其他） | `InstallFailed` |
| `Blocked` | `Blocked`（运行被取消时为 `Cancelled`） |
| `Pending` / `Running`（运行被取消时） | `Cancelled` |

### recover 与 storage 信封（3.0.0-beta.2 补充）

- `recover -Retry -Json` 在既有信封（`Ok`、`ExitCode`、`Status`、`RunId`、`PlanHash`、`State`、`Recovery`、`RunDirectory`、`LogPath`）上补充 **`Contract`** 对象（与 `apply -Json` 同构的逐项契约状态）与 **`Error`** 字段；GUI 结果页与脚本可直接复用契约汇总。
- `storage inspect|validate|save|defaults -Json` 返回**报告信封**：`Version`、`Command`、`Action`、`Ok`、`ExitCode`、`TargetPath`、`TargetSource`（`Environment`/`StateRoot`）、`TargetExists`、`SavedReadable`、`Editable`、`Layout`、`Storage`（候选/生效布局对象）、`VolumesVerified`、`Issues`（字符串数组）、`Notes`。校验拒绝仍返回报告信封（`Ok=false`、`Issues` 列出原因）；无效输入走通用错误信封（`Ok=false`、`Command`、`ExitCode=2`、`Error`、`ErrorDetails`）。语义边界见 [CLI 文档](cli.md#存储设置动词-storage300-beta2-补充)。
- 提权拒绝时，运行目录 `events.jsonl`（运行记录，非 `-EventsPath` 协议汇）**自 beta.2 起无条件**追加 `elevation.denied`（含 `Reason` 与 `ElevatedOperationCount`）；提权通道本身失败追加 `elevation.failed`。二者是运行记录事件，不改变 `-EventsPath` 协议事件名集合（仍为 13 种）。

## 退出码

| 退出码 | 含义 |
| --- | --- |
| `0` | 完成 |
| `1` | 失败或未完成 |
| `2` | 输入或计划错误 |
| `3` | 取消 |
| `4` | UAC 被拒绝 |
| `5` | 环境未就绪 |
| `3010` | 需要重启 |

## JSONL 实时事件协议

通过 `-EventsPath <目录>\events.jsonl` 启用事件文件（文件名必须为 `events.jsonl`）。事件为 UTF-8 无 BOM 的 JSON Lines：每行一个完整 JSON 对象，追加写入。事件流是观察通道，不是控制通道；写入失败不影响运行本身。

每行公共字段：

| 字段 | 含义 |
| --- | --- |
| `SchemaVersion` | 事件协议版本（当前 `1`） |
| `Event` | 事件名（下表） |
| `RunId` | 运行编号；会话级事件在运行建立前为空 |
| `Timestamp` | UTC ISO-8601 |
| `Phase` | 阶段（如 `Session`、`Gate`、`Dependency`、`Installation`、`Verification`、`Final`） |
| `Severity` | `debug`、`info`、`warning`、`error` |
| `Message` | 人类可读说明 |
| `Progress` | 进度对象，或 `null` |
| 其余字段 | 事件特有数据，键名排序输出 |

进度规则：没有可信百分比时 `Progress` 为 `{"Indeterminate":true}`；有可信整数百分比时为 `{"Indeterminate":false,"Percent":N}`。Whinset 不输出编造的百分比。

事件名与含义（出现顺序即正常执行顺序，非排他）：

| 事件 | 说明 |
| --- | --- |
| `session.started` | 命令会话开始；含 `Command`、`WhinsetVersion`、`EventsPath` |
| `environment.checked` | 环境检查完成；含计算机名、WinGet 可用性/版本、待重启警告、阻断项 |
| `plan.generated` | 计划生成完成；含 `PlanHash`、操作数、需 UAC 次数 |
| `package.detected` | 单个软件检测结果；含 `PackageKey`、`Status`、`Reusable`、`Origin` |
| `package.started` | 单个软件操作开始；含 `OperationId`、`PackageKey`、`Source`、`Privilege` |
| `package.progress` | 阶段级进度；未知百分比时 `Progress.Indeterminate=true` |
| `package.completed` | 单个软件操作完成；含安装事实与验证结果 |
| `package.failed` | 单个软件失败或被依赖阻断；`Severity` 为 `warning`（依赖阻断）或 `error` |
| `elevation.required` | 需要管理员授权；`UacPrompt=true` 表示将出现 UAC 提示 |
| `elevation.denied` | UAC 被拒绝；`Severity=error`，运行以退出码 4 结束 |
| `restart.required` | 需要重启；含 `Reason` 与来源阶段 |
| `cancellation.requested` | 观察到取消请求；`Severity=warning`；不再调度新操作 |
| `session.completed` | 命令会话结束；含 `Command`、`ExitCode`；成功为 `info`，非零为 `error` |

消费建议：按行读取并容忍行尾不完整；用 `RunId` 关联同一运行的事件；用 `session.completed.ExitCode` 作为会话级最终判定，逐项判定以 `apply -Json` 的 `Contract` 为准。

## 取消语义

- `whinset cancel [-RunId <id>] [-StateDirectory <path>]` 在运行目录写入 `cancellation.json` 标记；对同一运行重复调用是幂等的（`AlreadyRequested=true`）。
- 取消是协作式的：Whinset 在每个操作调度前检查标记，停止调度新操作，以退出码 3（`Status=Canceled`）结束；正在运行的安装器进程保持到自然结束，Whinset 不强制结束安装器进程。
- 重启后重新运行 `plan`/`apply` 会重新检测已安装软件，已安装项进入 `Reused`，不会重复安装。

## 自动化与 Agent 用法

```powershell
# 仅查看，不执行
.\whinset.ps1 plan -Package "Git,uv" -Json

# 执行并订阅实时事件
.\whinset.ps1 apply -Package "Git,uv" -Json -EventsPath D:\data\whinset\events\events.jsonl

# 查询契约元数据
.\whinset.ps1 contract -Json

# 取消最近运行
.\whinset.ps1 cancel -Json
```

非交互自动化只需要：CLI（`-Json` 结果契约）、事件文件（`events.jsonl`）、退出码、配置 JSON。不需要 MCP、常驻服务或后台网络进程。

## Topology 增量接口

`workspace` 沿用 Ok、ExitCode、Error 与版本化会话事件。目录结果使用独立的 Items 和 ReviewHash，不进入软件执行契约。软件 plan -Json 从 Habitation 起另有 ReviewHash。PlanHash、ContractVersion 与 EventProtocolVersion 不变。参见[蓝图](workspace.md)。
