# Agent 与自动化集成指南（v3.0.0-beta.1）

> 适用版本：`v3.0.0-beta.1`（Prerelease）。Whinset 面向脚本与编码 Agent 提供纯命令行接口：**不需要 MCP 服务器、不需要常驻守护进程、不监听网络端口**。Agent 只需调用 `whinset.ps1` 并解析 JSON / JSONL 即可。

核心原则：

1. **不要解析人类可读输出**（控制台菜单、颜色文本、进度横幅）；始终传 `-Json` 或读取 `events.jsonl`。
2. **退出码与契约状态分开读**：进程退出码 `$LASTEXITCODE` 表示整体结果；逐项安装与验证结论读 `Contract.Items[].State`。
3. **先审阅后执行**：先 `plan -Json` 检查 `PlanHash` 与 `Blockers`，再执行 `apply`；GUI 与 Agent 都不应在未审阅计划的情况下静默安装。
4. **重定向标准输出时固定 UTF-8 读取**：Whinset 在入口将 `[Console]::OutputEncoding` 固定为无 BOM UTF-8。在 Windows PowerShell 5.1 外层若用 `>` 重定向，PowerShell 默认会把字符串按 UTF-16LE 写文件——请优先用 `[IO.File]` / `Out-File -Encoding utf8` 或原生子进程重定向（见下方示例）。

## 1. 帮助主题与发现

入口：`whinset.ps1 [Command] [-Topic <名称>]`，或位置参数 `whinset.ps1 help <主题>`；任意命令支持 `-Help`（别名 `-?`）。

- 主帮助页脚列出的全部主题（`src/Whinset/09-Help.ps1`）：
  `plan`、`apply`、`status`、`doctor`、`resolve`、`recover`、`install-cli`、`version`、`foundation`、`update`、`genesis`、`migration`、`security`、`cancel`、`contract`、`events`、`exit-codes`、`automation`。
- 机器可读自描述：
  - `whinset.ps1 version -Json` 输出版本信息（`Name`、`Version`（如 `3.0.0-beta.1`）、`PowerShell`、`Edition`、`RepositoryRoot`）。
  - `whinset.ps1 contract -Json` 输出完整契约元数据：`ContractVersion`（=1）、`EventProtocolVersion`（=1）、`WhinsetVersion`、`Commands`、`EventNames`（13 个）、`ItemStates`（10 个）、`ExitCodes`、`EventSinkName`（`events.jsonl`）和 `EventFile` 说明。
- 未知帮助主题会抛出输入错误，进程退出码为 **2**（`InvalidInput`）。例如 `whinset.ps1 help nonexistent-topic` 退出码为 2。

```powershell
.\whinset.ps1 help automation
.\whinset.ps1 version -Json
.\whinset.ps1 contract
```

## 2. 命令与 JSON 结果契约

常用命令：`plan`、`apply`、`status`、`doctor`、`resolve`、`recover`、`cancel`、`version`、`contract`、`help`。

### `apply -Json` 顶层 JSON 信封

`src/Whinset/10-Cli.ps1` 输出单个 JSON 对象，关键字段如下（深度序列化上限 60，避免日志噪声截断契约）：

| 字段 | 说明 |
| --- | --- |
| `Ok` | 布尔值，仅当 `ExitCode -eq 0` 时为 `true` |
| `ExitCode` | 整数退出码（见第 5 节） |
| `Status` | 人类可读状态类别（如完成/失败/取消/需重启等） |
| `StopAll` | 是否因全局中止条件停止后续操作 |
| `RunId` | 本次运行标识（可能为空字符串，如输入校验失败未建运行） |
| `PlanHash` | 计划哈希；重放/恢复绑定依据 |
| `RunDirectory` | 运行状态目录；`events.jsonl` 与 `state.json`/`operations.jsonl` 在其中或受管状态目录内 |
| `LogPath` | 日志/事件路径提示字段（如本次无路径则为空） |
| `Contract` | 统一执行契约对象（见下） |
| `State` / `Results` | 内部运行状态与逐项结果摘要（自动化优先使用 `Contract.Items`） |
| `Error` / `ErrorDetails` | 已做凭据脱敏的错误摘要与结构化详情 |

`Contract` 对象字段：`ContractVersion`、`EventProtocolVersion`、`GeneratedAt`、`Ok`、`ExitCode`、`Status`、`RestartRequired`、`Cancelled`、`ElevationDenied`、`EnvironmentBlocked`、`FailureReason`、`RunId`、`PlanHash`、`LogPath`、`Summary`（10 状态计数）、`Items`（数组）。

`Contract.Items[]` 每项含包/操作标识、`State`、`Location`、`FailureReason` 等。10 种 `State`：

- `Pending`、`Running`（终态前状态）
- `Verified`（已安装且验证通过）、`Reused`（本次复用已满足项）
- `InstalledUnverified`（安装器报告已安装/退出 0，但安装后版本或身份验证未通过——**绝不能当作成功**）
- `InstallFailed`（安装失败或退出 0 但未检测到已安装）、`Skipped`、`Blocked`
- `AwaitingRestart`（需重启后继续，通常对应退出码 3010）、`Cancelled`

当命令在生成结果前因参数/配置错误失败时，CLI 输出的错误 JSON 信封较精简：`{ "Ok": false, "Command": "...", "ExitCode": 2, "Error": "...", "ErrorDetails": { ... } }`（此时不一定包含 `Contract` 字段；解析方应先检查 `$LASTEXITCODE` 与 `Error` 字段存在性）。

### `status -Json` 与 `recover -Json` / `recover -Retry -Json`

- `status -Json`：只读查询最近或 `-RunId` 指定任务的状态；不安装、不改状态。
- `recover -Json`：只读检查可恢复性，输出恢复计划/建议（不执行重试）。默认从默认 State 根查找；若使用了自定义状态目录，显式传 `-StateDirectory`。
- `recover -RunId <id> -Retry -Json`：实际执行同版本任务恢复重试。**跨版本任务（例如 alpha.1 生成的计划放到 beta.1）不可重放**，因为可信计划门（`Get-WhinsetTrustedPlan`）绑定 `WhinsetVersion`；升级后请重新 `plan` 生成新计划。
- 重启后接续：3010 重启完成后执行 `recover -Retry`（或重新运行已审阅的 `apply` 命令，重新识别已安装软件）。

## 3. JSONL 实时事件协议（`-EventsPath`）

在 `apply`（或支持事件汇的执行路径）上传 `-EventsPath <目录>\events.jsonl`：

- 文件名叶子必须**区分大小写精确等于** `events.jsonl`（Windows 上 `Events.JSONL` 也会被拒绝），控制字符会被拒绝，目标文件不能是符号链接/重解析点。父目录不存在时自动创建。
- 文件编码为 **UTF-8 无 BOM**，一行一个 JSON 对象。事件是**只读观察事实**，Whinset 从不把事件文件中的内容当指令执行。
- 写入失败绝不中断安装运行（仅 `Verbose` 输出提示）。

每行固定字段：`SchemaVersion`（=1）、`Event`、`RunId`、`Timestamp`（ISO 8601）、`Phase`、`Severity`（`debug`/`info`/`warning`/`error`）、`Message`（已脱敏）、`Progress`，以及按键排序展平到顶层的 `Data` 键值（若键名属于敏感凭据键则其值为 `"[REDACTED]"`）。

13 个事件名（顺序即 `version -Json` 中的 `EventNames`）：

| 事件名 | 含义 | 常见读取要点 |
| --- | --- | --- |
| `session.started` | 会话/运行开始 | 运行起点标记 |
| `environment.checked` | 环境检查完成 | 记录环境摘要 |
| `plan.generated` | 计划已生成 | 可核对 PlanHash |
| `package.detected` | 检测到包当前安装状态 | 区分 Installed / Missing / Unknown |
| `package.started` | 开始安装某操作 | 用 `OperationId`（或载荷中的操作标识）配对完成事件 |
| `package.progress` | 安装进度 | `Progress` 为 `{"Indeterminate":true}` 表示进度未知 |
| `package.completed` | 操作完成（不等于已验证！） | 仍需看 `package.failed` 或最终 `Contract.Items[].State` |
| `package.failed` | 操作失败 | 含失败原因字段（已脱敏） |
| `elevation.required` | 即将请求提权/UAC | 提示用户准备一次同账户 UAC |
| `elevation.denied` | 提权被拒绝/取消 | 配置事件汇时记录；随后通常退出码 4 |
| `restart.required` | 需要重启 | 随后整体通常以 3010 结束 |
| `cancellation.requested` | 收到协作取消请求 | 对应 `cancel` 写入标记 |
| `session.completed` | 会话结束 | 流结束边界信号之一，但仍应以子进程退出和 JSON 信封为准 |

**绝不伪造百分比**：当进度百分比未知时，协议明确写 `Progress = {"Indeterminate":true}`；只有拿到真实整数百分比才写 `{"Indeterminate":false,"Percent":N}`。消费方不得把 `Indeterminate` 事件折算成假百分比。

## 4. 配置 Schema 与可复现预设（Preset）

- JSON Schema 路径：`config/settings.schema.json`（Draft 2020-12，`additionalProperties: false`）。
- 结构要点：
  - 顶层必填 `SchemaVersion`（常量 `1`）、`Storage`、`Selection`；可选 `ArtifactSources`；**不允许其他顶层字段**。
  - `Storage.Layout` 枚举：`SplitRoots` 或 `LegacyDataRoot`（大小写敏感）；`Roots` 必填 10 个角色（`Apps`、`Runtime`、`Tools`、`Data`、`Cache`、`Temp`、`Projects`、`State`、`Artifacts`、`Cli`），可选 `Policy`（`SystemInstallExceptions`、`ProtectedPaths`、`UvLinkMode` 枚举 `auto`/`copy`）与 `Bindings`（`DriveLetter` 单字母 + `VolumeUniqueId` 等）。
  - `Selection` 必填四项：`Packages`（非空、去重、键名正则 `^[A-Za-z0-9][A-Za-z0-9._+-]*$`）、`PythonVersion`（`^3\.[0-9]+(?:\.[0-9]+)?$`）、`ConfigureEnvironment`（布尔）、`SkipCondaInit`（布尔）。
  - `ArtifactSources` 若提供，每项含 `Path` 与 `RequiredForDailyUse`（常量 `false`）。
- **Schema 与运行时校验的关系**：JSON Schema 只描述结构与基本模式；运行时还会额外强制：非 C 系统盘路径、拒绝 UNC/盘根目录/`..`/ADS 冒号/保留设备名/尾随点或空格/首尾空白、角色目录嵌套白名单、`ProtectedPaths` 与角色根目录不重叠、`Bindings` 卷身份与当前实际卷匹配、包 Key 必须存在于受信任目录。通过 Schema 不等于通过运行时校验；反之 Whinset 以运行时校验器（`ConvertTo-WhinsetGenesisSettings`）为最终权威。
- 校验方式：
  - PowerShell 7：`Get-Content -Raw .\config\genesis.json | Test-Json -Schema (Get-Content -Raw .\config\settings.schema.json)`（注意 `Test-Json` 在 Windows PowerShell 5.1 中不可用；5.1 直接使用 Whinset 运行时校验或 CLI `plan -SettingsPath ...`）。
  - 命令行验证预设：`.\whinset.ps1 plan -SettingsPath .\preset.json -Json`——验证配置并输出计划，不执行安装。

### 从 GUI 导出的预设（`preset.json`）

GUI 的 `Export preset 导出预设` 生成**纯数据 JSON**（文件名强制 `.json`，UTF-8 无 BOM），仅包含 Genesis 允许的四个键（`SchemaVersion`、`Storage`、`Selection`、可选 `ArtifactSources`）。**GUI 导出后绝不自动执行预设**。跨机器使用时：

1. 在目标机器先检查卷盘符与卷绑定 `Bindings`（若源机器的卷身份不同，`plan`/`apply` 会按设计拒绝而不是静默改盘）。
2. 在目标机器用 `.\whinset.ps1 plan -SettingsPath D:\path\preset.json -Json` 审阅 `PlanHash`、操作与 `Blockers`。
3. 确认无误后再执行 `apply -SettingsPath D:\path\preset.json ...`（或按审阅选择 `-Package a,b`）。可复现归档建议在外部同时记录 `CatalogVersion`（本版为 `3.0.0-beta.1`）与预设文件自身的 SHA-256。

## 5. 退出码

| 退出码 | 名称 | 含义与 Agent 处置建议 |
| --- | --- | --- |
| 0 | `Success` | 完成或复用且验证通过；仍建议核对 `Contract.Items` 无意外项 |
| 1 | `OperationFailed` | 一个或多个操作失败或验证未通过（检查 `InstallFailed` vs `InstalledUnverified`） |
| 2 | `InvalidInput` | 参数错误、未知命令/帮助主题、配置或存储设置无效；不要重试同一错误命令 |
| 3 | `Canceled` | 在调度检查点观察到协作取消；确认状态后可决定是否重新发起 |
| 4 | `ElevationDenied` | 同账户 UAC 被拒绝或提权通道拒绝；需人工确认后再试 |
| 5 | `Unhealthy` | `doctor` 检测到环境阻断项（CI 门禁接受 0 或 5 并解析 JSON） |
| 3010 | `RebootRequired` | 需重启 Windows；重启后运行 `whinset recover -Retry` |

`$script:WhinsetExitCodes` 常量为唯一实现来源（`0, 1, 2, 3, 4, 5, 3010`）。

## 6. 可复制示例

### Windows PowerShell 5.1（子进程原样捕获 UTF-8 stdout）

外层 5.1 若直接 `$out = & powershell.exe ...` 再 `ConvertFrom-Json`，需确保管道编码不破坏 UTF-8；最稳妥的是用 `cmd` 重定向或 .NET `ProcessStartInfo` 读取字节/UTF-8 流，或运行后按 UTF-8 读文件：

```powershell
# 方案 A：原生子进程重定向到文件（不经过外层 5.1 的 UTF-16 管道解码）
$outFile = Join-Path $env:TEMP 'whinset-version.json'
$errFile = Join-Path $env:TEMP 'whinset-version.err.txt'
$cmd = "powershell.exe -NoLogo -NoProfile -ExecutionPolicy Bypass -File `"D:\tools\whinset\whinset.ps1`" version -Json 1>`"$outFile`" 2>`"$errFile`""
& cmd.exe /d /c $cmd
$code = $LASTEXITCODE
$text = [IO.File]::ReadAllText($outFile, (New-Object Text.UTF8Encoding($false)))
$version = $text | ConvertFrom-Json
Write-Host "exit=$code version=$($version.Version)"
```

生成计划与只读恢复检查：

```powershell
# -Package 以逗号分隔作为单个参数传入（避免空格拆成多个位置参数）
powershell.exe -NoLogo -NoProfile -ExecutionPolicy Bypass -File .\whinset.ps1 plan -Package SevenZip,Git,GitHubCLI -Json -SettingsPath D:\data\whinset\settings.json
powershell.exe -NoLogo -NoProfile -ExecutionPolicy Bypass -File .\whinset.ps1 status -Json
powershell.exe -NoLogo -NoProfile -ExecutionPolicy Bypass -File .\whinset.ps1 recover -Json
```

### PowerShell 7（pwsh，内置 UTF-8 无 BOM 管道）

```powershell
& pwsh -NoLogo -NoProfile -File ./whinset.ps1 plan -Package SevenZip,Git,Notepad3 -Json | Set-Content -Encoding utf8NoBOM ./plan.json
$plan = Get-Content ./plan.json -Raw -Encoding utf8 | ConvertFrom-Json
if ($plan.Blockers.Count -gt 0) { throw "Plan blocked: $($plan.Blockers -join '; ')" }

# 审阅后再执行并写 JSONL 事件汇（确认操作与状态目录由你显式指定）
& pwsh -NoLogo -NoProfile -File ./whinset.ps1 apply -Package SevenZip,Git,Notepad3 -AcceptAgreements -Json -EventsPath D:\whinset-runs\events.jsonl | Set-Content -Encoding utf8NoBOM ./apply.json
$code = $LASTEXITCODE
$result = Get-Content ./apply.json -Raw -Encoding utf8 | ConvertFrom-Json
if ($code -eq 3010) { Write-Host "Reboot required; after restart run recover -Retry" }
```

### 实时消费 `events.jsonl`（仅观察）

```powershell
# 在另一个终端读取追加的事件行；按事件名而非行顺序假设配对（部分事件可交错）
Get-Content -LiteralPath D:\whinset-runs\events.jsonl -Encoding UTF8 -Tail 0 -Wait | ForEach-Object {
    if ([string]::IsNullOrWhiteSpace($_)) { return }
    try {
        $ev = $_ | ConvertFrom-Json
        if ($ev.Event -eq 'package.failed' -or $ev.Severity -eq 'error') { Write-Warning "$($ev.Event): $($ev.Message)" }
    } catch { <# 忽略半行写入：写方一次追加一行，跨进程读取偶发半行可下一轮重读 #> }
}
```

### Git Bash 调用 Windows PowerShell

```bash
powershell.exe -NoLogo -NoProfile -ExecutionPolicy Bypass -File "D:/tools/whinset/whinset.ps1" doctor -Json > /tmp/whinset-doctor.json
rc=$?
echo "exit=$rc"
python -c "import json;print(json.load(open('/tmp/whinset-doctor.json',encoding='utf-8-sig'))['Ok'])"
```

注意：Git Bash 的 `>` 由 `powershell.exe` 子进程自身写句柄还是外层 shell 写文件取决于重定向对象——`>` 放在 Git Bash 里时由 bash 捕获原生子进程字节流写文件（保持 UTF-8 字节）；而放在 PowerShell 外层里则由 PowerShell 解码后重写编码。因此**始终明确写出重定向所在的 shell**，不要混用引号转义。

## 7. 取消与超时

- 协作取消：执行 `whinset.ps1 cancel -Json`（可加 `-RunId` / `-StateDirectory` 指向同一运行）。返回 JSON `Ok=true`，重复取消返回 `AlreadyRequested=true`。运行在下个调度检查点停止并以退出码 3 结束。
- **不要强杀安装器进程**（强杀可能留下半安装的 MSI/包状态）。超时控制建议先调用 `cancel`，若到截止期仍未退出再保留现场日志由人工处理。
- `InstallTimeoutSeconds`（默认 3600）控制单次安装超时上限；`MaxAttempts`（默认 2）控制单包安装尝试次数（受哈希刷新与安全规则约束）。

## 8. Agent 禁止假设的事项

- 不要假设 `package.completed` 或安装器退出码 0 就等于 `Verified`。
- 不要假设预设 `preset.json` 或历史计划 JSON 能在另一台机器或另一个 Whinset 版本直接重放。
- 不要假设 GUI 的 `Recover inspect` 会重试安装——它只执行只读 `recover -Json`，恢复重试必须显式走 CLI `recover -Retry`。
- 不要向 Whinset 传入未审阅的任意 PowerShell 命令字符串来“安装软件”；Whinset 不支持任意命令执行模式。
