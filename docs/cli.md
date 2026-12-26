# Whinset CLI

## Topology 工作空间

`workspace inspect|plan|validate|apply|export|import|snapshot` 支持 `-Json`。无参数仅列盘，指定 `-BlueprintPath` 默认预览，显式执行另需 `-ExpectedReviewHash` 和 `-ConfirmCreate`。[完整示例和状态](workspace.md)

## Habitation 审阅一致性

`plan -Json` 增加 `ReviewHash`。脚本可在人工审阅后对相同参数的 `apply` 添加 `-ExpectedReviewHash <ReviewHash> -AcceptAgreements`。只用于核心软件操作。执行重新取证，比较目录、选择、卷绑定、环境身份、观测、操作、摘要与警告，不含新会话随机编号。变化或阻断时退出 2，须重新审阅。不会用该值替代可信 PlanHash 或提权验证。CLI 原调用方式仍可用。

CLI 是命令行接口。以下命令在解压目录的 PowerShell 中运行；普通双击使用见 [README](../README.md)。

## 常用命令

```powershell
.\whinset.ps1 help
.\whinset.ps1 apply -Package "Chrome,Bitwarden,ClashVerge,PowerShell7"
.\whinset.ps1 apply -Package "Git,uv,WUTNet"
.\whinset.ps1 plan
.\whinset.ps1 status
.\whinset.ps1 doctor
.\whinset.ps1 install-cli
```

普通 `apply` 与桌面入口调用同一 `Invoke-WhinsetSetup`。直接执行即可；`plan` 留作可选查看。首次使用 `config/genesis.json` 的 D 盘布局与默认六项，之后以保存的 `settings.json` 为准。只有旧 `storage.json`、`development.json` 时自动兼容读取，执行时保存完整设置，旧文件保留。

显式 `-SettingsPath` 优先于自动发现的设置；不与 `-DataRoot` 或内联 `-Storage` 同用。旧 `-DataRoot` 与 `WHINSET_DATA_ROOT` 按兼容接口规则处理，具体来源顺序见 [配置说明](configuration.md)。

`-Package`、`-Profile`、`-Group` 可替换保存的选择。`-Package` 使用软件键或精确包 ID；经 CMD 传多项时使用一个逗号分隔字符串。`-ConfigureEnvironment:$false` 等显式 false 值会保留。默认六项仍为 Notepad3、SevenZip、Git、GitHubCLI、fnm、uv。

## 帮助主题、JSON Schema 与自动化（3.0.0-beta.1 补充）

`whinset.ps1 help` 或 `whinset.ps1 help <主题>` 支持的主题完整列表：

`plan`、`apply`、`status`、`doctor`、`resolve`、`recover`、`storage`、`workspace`、`install-cli`、`version`、`foundation`、`update`、`genesis`、`migration`、`security`、`cancel`、`contract`、`events`、`exit-codes`、`automation`。

任意命令也支持 `-Help`（别名 `-?`）。传入未知帮助主题（例如 `help nonexistent-topic`）会作为无效输入退出并返回退出码 **2**。

机器可读入口：`version -Json`（版本与运行时信息）、`contract -Json`（`ContractVersion`、`EventProtocolVersion`、`Commands`、`EventNames`、`ItemStates`、`ExitCodes`、`EventSinkName`）。注意 `version -Json` 的版本字段名是 `Version`，而契约元数据中的版本字段名是 `WhinsetVersion`。

- 设置文件 JSON Schema：`config/settings.schema.json`（详见 [配置说明](configuration.md#机器可读-schema-与预设300-beta1)）。
- 面向脚本与外部 Agent 的完整 JSON/JSONL 字段、退出码、预设用法与 UTF-8 重定向示例见 [Agent 与自动化集成指南](agent-automation.md)。
- 跨版本计划边界：alpha.1 / beta.1 保存的可信计划因版本门不可在新版重放，请重新 `plan`。

## 行为与接口

| 接口 | 用途 |
| --- | --- |
| `plan` | 查看普通软件计划；`-Offline` 生成离线模板 |
| `apply` | 准备安装服务，检查当前环境并执行所选项目 |
| `status` / `recover` | 查看状态与恢复建议；`recover -Retry` 接续同版本任务 |
| `workspace` | 独立目录蓝图与观测快照 |
| `storage` | 读取、校验并保存受管存储设置（3.0.0-beta.2 起，见下文） |
| `cancel` | 协作式取消：写入取消标记，不再调度新操作；不强制结束安装器进程 |
| `contract` | 查询接口契约版本、命令、事件名、逐项状态与退出码 |
| `foundation` / `update` | 独立材料、WUTNet 与更新操作 |
| `genesis inspect` | 观察环境、已有软件、驱动资料和个人目录映射 |
| `genesis prepare` | 校验并准备材料，生成 `handoff.json` |
| `genesis resume` | 检查交接数据并返回当前配置 |
| `migration plan` | 查看旧布局到新布局的对应关系 |
| `install-cli` | 把工具副本放到配置的 Cli 目录 |

`apply` 支持 WUTNet 与普通软件混选，并统一报告结果。独立 WUTNet 材料操作继续使用 `foundation`；查看混合选择的计划可用桌面 `Run.bat -Mode plan`。材料准备和旧入口是可选功能。

```powershell
.\whinset.ps1 foundation apply -Package WUTNet
.\whinset.ps1 genesis inspect
.\whinset.ps1 genesis prepare -Package WUTNet -ArtifactDirectory E:\setup\whinset -Offline
```

显式执行安装或准备命令即可开始；`-AcceptAgreements` 继续接受以兼容旧脚本。`-Json` 输出一个 JSON 文档，启动日志单独落盘；普通软件 `apply -PlanOnly` / `-WhatIf` 转为计划查看，不执行安装。普通 WinGet 软件安装需要在线来源；已准备好的 WUTNet 材料可离线部署。

WinGet 不可用时共同入口自动请求 App Installer 注册并复查；仍不满足要求时返回环境未就绪结果，给出官方商店入口。

## 再次运行与恢复

正常再次 `apply` 使用新的运行记录，重新检查已装软件和环境。它不会因旧记录失败就重复安装已有软件；成功退出的安装器若随后检查失败，同一次执行也不会再次启动该安装器。

重启要求和真实安装超时会阻止同一次 Windows 启动期间叠加新的安装。先重启 Windows，再运行本版即可继续检查当前状态。

高级同版本恢复：

```powershell
.\whinset.ps1 recover
.\whinset.ps1 recover -RunId "实际任务编号" -Retry
```

从 `status` 取得实际编号。恢复重新检查当前账户、电脑、软件、存储和重启状态。跨版本升级使用本版 `apply` 或 `Run.bat`；旧任务供查看，不跨版本重放。显式旧 `-DataRoot` 调用保留原兼容执行方式。

任务记录默认在 `D:\data\whinset\runs`，启动日志默认在 `D:\data\whinset\logs`。

`recover -Retry -Json` 自 3.0.0-beta.2 起在既有信封上补充 `Contract` 对象（与 `apply -Json` 同构的逐项契约状态）与 `Error` 字段，脚本与 GUI 结果页可直接复用契约汇总。

## 存储设置动词 storage（3.0.0-beta.2 补充）

```powershell
.\whinset.ps1 storage inspect -Json            # 只读：生效设置文件、来源、布局与卷身份
.\whinset.ps1 storage defaults -Json           # 只读：出厂默认布局草稿（不写盘）
.\whinset.ps1 storage validate -SettingsPath draft.json -Json   # 按 plan/apply 相同规则校验草稿
.\whinset.ps1 storage save -SettingsPath draft.json -Json       # 校验通过后写入生效配置
```

- **生效目标**：`WHINSET_STORAGE_CONFIG` 指向的文件；未设置时为状态目录 `settings.json`（默认 `D:\data\whinset\settings.json`）。`-SettingsPath` 只提供**草稿文档**，不改变写入目标。
- **校验规则与 plan/apply 完全同源**：拒绝系统盘根目录、UNC、相对路径与首尾空白；逐卷读取实时卷身份（`Get-Volume` 唯一 ID），卷不存在或身份不符即拒绝，**绝不静默回退 C 盘**，不创建、迁移或删除任何软件与用户数据。
- **保存语义**：只替换文档的 `Storage` 段；`Selection` 与 `ArtifactSources` 一律从生效文件重新读取（陈旧草稿不会覆盖已保存选择）。原子写入并保留 `.bak` 备份。保存成功后此前生成的计划作废（GUI 同步显示 `Plan invalidated`）。
- **兼容边界**：`LegacyDataRoot` 旧布局可读取展示，但 `validate`/`save` 拒绝直接编辑（须按 [配置说明](configuration.md) 显式迁移为 `SplitRoots`）。
- **输出信封**：成功/拒绝均为报告信封（`Version`、`Command`、`Action`、`Ok`、`ExitCode`、`TargetPath`、`TargetSource`、`TargetExists`、`SavedReadable`、`Editable`、`Layout`、`Storage`、`VolumesVerified`、`Issues`、`Notes`）；无效输入走通用错误信封并退出 **2**（例如给 `storage` 传 `-Retry`/`-Package`，或使用未知动词）。

## 结果、退出码和数据格式

`apply -Json` 保留原有 `State`、`Recovery`、`RunId`、`PlanHash`、路径和退出码字段，并提供统一的 `Results` 数组。普通软件、WUTNet 及配置保存结果都在这里；桌面和 `result.json` 使用相同的逐项结果。软件阶段错误和配置保存错误分别保留，不用后者覆盖前者。2.6.0 起另提供 `Contract` 对象作为统一结果契约（契约版本、逐项十状态、`InstalledUnverified` 与 `Verified` 区分），完整定义见 [接口契约与事件协议](interface-contract.md)。

每项可包含 `Phase`（当前阶段）、`InstallationStatus`（安装事实）、`VerificationStatus`（检查结果）、`ErrorDetails`（原始错误详情）。`Status` 与非零退出码规则继续保留。

## 实时事件

任意命令可加 `-EventsPath <目录>\events.jsonl`，按版本化 JSONL 协议追加实时事件（`session.started`、`environment.checked`、`plan.generated`、`package.*`、`elevation.*`、`restart.required`、`cancellation.requested`、`session.completed`）。事件文件名必须为 `events.jsonl`；进度未知时输出不确定进度，不输出编造百分比。协议字段与消费建议见 [接口契约与事件协议](interface-contract.md)。

| 退出码 | 含义 |
| --- | --- |
| `0` | 完成 |
| `1` | 失败或未完成 |
| `2` | 输入或计划错误 |
| `3` | 取消 |
| `4` | UAC 被拒绝 |
| `5` | 环境未就绪 |
| `3010` | 需要重启 |

`-MaxAttempts` 范围为 1–5；`-InstallTimeoutSeconds` 为 30–14400 秒。计划数据版本为 3；存储布局、完整设置和状态数据版本为 1；uv 上下文数据版本为 2；软件目录仍为 schema 2。这些版本用于结构兼容检查。风险与执行边界见 [README](../README.md#风险与适用边界)，验证记录见 [VALIDATION](../VALIDATION.md)。
