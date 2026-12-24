# Whinset 图形界面指南（v3.0.0-beta.1 预发布）

> 适用版本：`v3.0.0-beta.1 — Orchestration`（GitHub Prerelease）。稳定正式版仍是 `v2.6.0`（[Latest Release](https://github.com/styayur/whinset/releases/latest)）；上一预发布为 `v3.0.0-alpha.1 — Manifestation`。`Run.bat` 菜单入口与 `whinset.ps1` 命令行入口继续保留，与图形界面并存。

Whinset（**Windows Workspace Provisioning System**）的原生图形界面以四阶段工作流组织：**1 选择 Select → 2 审阅 Review → 3 执行 Execute → 4 结果 Result**，外加三个辅助页：**Overview 概览**、**Storage 存储**、**Settings 设置**。GUI 基于 Windows 自带 WPF（PowerShell + XAML），浅色极简视觉，**不使用第三方打包器、不替换现有 CLI**。

## 启动方式

解压完整发布 ZIP（`Whinset-v3.0.0-beta.1-windows.zip`）到长期保留的非系统目录后，任选其一：

1. 双击根目录 `Whinset-GUI.cmd`（内部调用 `%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe -NoLogo -NoProfile -STA -ExecutionPolicy Bypass -File ui\Whinset.Gui.ps1`）。
2. 命令行启动：
   ```powershell
   powershell -NoLogo -NoProfile -STA -ExecutionPolicy Bypass -File .\ui\Whinset.Gui.ps1
   ```

前置要求与 CLI 一致：Windows 11、Windows PowerShell 5.1、WinGet 1.8+、可用的非系统 NTFS 卷（默认 `D:`）。GUI 启动会获取命名互斥体 `Whinset.Gui.SingleInstance`，重复双击只提示已有实例在运行并直接退出。GUI 启动时会尝试调用 Win32 `SetProcessDPIAware` 避免高 DPI 模糊；窗口渲染完成后，状态栏显示 `Ready 就绪 (startup <毫秒> ms)`，同时把启动耗时写入版本号区域的工具提示（悬停可见），并将键盘焦点放到搜索框 `SearchBox` 方便直接输入。

## 架构与权限边界

- `ui/Whinset.Gui.xaml`：纯视图布局（无 `x:Class`、无内联 `Click=`/`TextChanged=` 事件属性）。
- `ui/Whinset.Gui.ps1`：视图与事件处理器。**从不 `Import-Module` Whinset 模块**，所有业务动作都以子进程调用同目录 `whinset.ps1`（`doctor -Json`、`plan -Package ... -Json`、`apply ... -Json -EventsPath ...`、`status -Json`、`recover -Json`、`cancel -Json`、`version -Json`）。
- `ui/Whinset.Gui.Model.ps1`：纯数据函数（目录读取、配置与预设校验、筛选/事件进度/契约汇总模型），不依赖 WPF、不启动子进程。
- GUI 进程始终以**当前普通用户权限**运行，从不常驻管理员权限。需要管理员权限的安装操作沿用 CLI 既有的**同账户一次 UAC**、32 位十六进制 nonce 防重放（时间窗 `-30 < age <= 600` 秒）与执行引擎快照清单哈希（`-ManifestSha256`）校验。
- GUI 子进程的标准输出/错误输出写入临时文件并显式按 UTF-8 读取，子进程内 `[Console]::OutputEncoding` 固定为无 BOM UTF-8，避免中文代码页（GBK）误解码路径或 JSON。
- GUI 不写后台服务、计划任务、自启动项，不上传遥测数据，不自动卸载任何软件。日志与事件文本中的令牌、密码、密钥类字段会经脱敏处理（边界见 [security-model.md](security-model.md)）。

## 1. 选择 Select

![选择](https://github.com/styayur/whinset/blob/v3.0.0-beta.1/docs/assets/gui-beta-select.png)

- 软件来自 `config/packages.json`（Schema 2，当前 34 项）；GUI **只能勾选目录内软件**，Key 选择器经正则校验，拒绝前导 `-`、路径分隔符或遍历。
- 默认勾选六项：`Notepad3`、`SevenZip`、`Git`、`GitHubCLI`、`fnm`、`uv`。
- `Default selection 默认（6）` 恢复默认六项；`Clear 清空` 清空勾选。
- `Search 搜索` 按 `Name` 或 `Key` 大小写不敏感过滤。
- `Filter 筛选` 下拉框提供四种视图（**筛选与搜索只改变可见行，从不改变已勾选集合**）：
  - `All 全部软件`：全部 34 项。
  - `Default 默认六项`：目录的默认六项。
  - `Installed 已安装（计划检测）`：最近一次生成计划回填为 `Installed / AlreadyInstalled / Verified / Reused` 的软件。
  - `NotInstalled 未安装/未确认`：其余软件。**注意：未生成计划前状态未知，全部软件都会落入“未安装/未确认”；该筛选是“上次计划检测状态”快照，不是实时 WinGet 查询。**
  - 实测细节（beta.1 已修复）：计划同时包含软件包操作（`Kind=package`）与 `config-fnm`、`config-uv` 等后续配置操作；早期代码让后续配置操作的 `Unknown` 状态覆盖了包状态，现仅取 `Kind=package` 的操作状态更新列表状态列。
- 无匹配项时，表格上方显示空状态提示 `No matching packages 没有匹配当前筛选或搜索条件的软件…`（见下方截图），已选计数仍显示总勾选数与 `showing 0`。
- 计数格式：`Selected 已选 <勾选数> / 34 (showing <可见数>)`。
- `Export preset 导出预设`：弹出保存对话框，将当前勾选导出为**纯数据**预设 JSON（文件名必须以 `.json` 结尾，UTF-8 无 BOM，仅含 Genesis 允许的 `SchemaVersion`、`Storage`、`Selection`、可选 `ArtifactSources` 键）。**GUI 导出预设后绝不执行它**；跨机使用方式见下文“可复现预设”。
- `Next: Review 下一步：审阅` 切换到审阅页。

![空状态](https://github.com/styayur/whinset/blob/v3.0.0-beta.1/docs/assets/gui-beta-empty.png)

## 2. 审阅 Review

![审阅](https://github.com/styayur/whinset/blob/v3.0.0-beta.1/docs/assets/gui-review.png)

- `Generate plan 生成计划` 调用 `plan -Package <逗号分隔键> -Json`（同步执行，WinGet 检测可能耗时数十秒，期间界面短暂繁忙）。`-Package` 以**逗号连接的单个参数**传给子进程（如 `SevenZip,Git`），避免被当作多个位置参数拆散。
- 显示 `Plan hash 计划哈希`、`Catalog` 版本（beta.1 为 `3.0.0-beta.1`）、`Elevation required` 及 `Selected / Missing / Already installed / Unknown` 计数。
- 表格列出每项操作的 `Planned action`（如 `none`、`install`、`configure`）、`Status`（`Observation.Status` → `InventoryStatus` → `Kind` 回退）、`Version` 与 `Install location`。表格下方的警告区显示 Blockers/Warnings（如系统存在挂起重启 PendingRestart 提示或 PS 5.1 兼容模式提示）；**存在 Blockers 时禁止进入执行**。
- 计划无 Blockers 时 `Next: Execute 下一步：执行` 变为可用；点击后切换到执行页并允许 `Start`。
- 顶部工作流横幅固定提示：`选择变更后须重新审阅才能开始执行`。

## 3. 执行 Execute

![执行就绪](https://github.com/styayur/whinset/blob/v3.0.0-beta.1/docs/assets/gui-beta-execute.png)

- `Start 开始执行` 必须同时满足才可点击：已生成无 Blockers 的计划、当前勾选集合签名与审阅时完全一致、无正在运行的任务。
- **审阅后任何勾选变更都会立即禁用 `Start`**（通过 500 ms 界面计时器同步 DataGrid 勾选框状态到 `$script:PackageRows`），必须回到 Review 重新生成计划才能再次开始。`apply` 始终以审阅时记录的选择集合调用。
- 点击开始后，GUI 在 `%TEMP%\Whinset-Gui\gui-<时间戳>-<随机>\` 启动隐藏子进程执行 `apply -Package <审阅集合> -Json -EventsPath <目录>\events.jsonl`，stdout/stderr 分别重定向到 `stdout.txt` 与 `stderr.txt`。
- 执行中显示不确定进度条（`IsIndeterminate=True`）：事件流不提供可信整体百分比时**绝不伪造百分比**；事件列表按增量读取 `events.jsonl`（跳过半行/坏行），上方摘要统计已启动/已完成/失败事件，提示横幅展示 UAC 请求等关键状态。
- `Cancel run 取消运行` 调用 `whinset.ps1 cancel -Json` 写入协作式取消标记 `cancellation.json`，**不强杀安装器进程**；运行在下个调度检查点停止并以退出码 3（Canceled）结束。
- `Open run folder 打开运行目录` 在资源管理器打开本次运行目录（未运行时状态栏如实提示尚无运行目录）。直接关闭窗口不会强杀正在运行的 CLI 子进程；如需取消请先点 `Cancel run`。

## 4. 结果 Result

![结果初始态](https://github.com/styayur/whinset/blob/v3.0.0-beta.1/docs/assets/gui-beta-result.png)

- 未执行任何运行时，横幅如实显示 `尚未执行任何运行 Not run in this session`，绝不预填成功或伪造计数。
- 子进程结束后，GUI 解析 stdout 中的契约 JSON 结果（自动跳过会话日志行，定位 JSON 起点），汇总 10 种契约状态计数（`Verified`、`Reused`、`InstalledUnverified`、`InstallFailed` 等）填入结果表与汇总文本，并自动切换到 Result 页。**若退出码非 0 或输出不可解析，横幅明确显示失败/未返回可解析契约 JSON，并附 stderr/stdout 片段，绝不把缺失证据判为成功。**安装器退出码 0 也不等于验证通过（`InstalledUnverified`）。
- 四个按钮的行为边界：
  - `Status 状态查询（只读）`：运行只读 `status -Json` 并把输出显示在详情框。
  - `Recover inspect 恢复检查（只读）`：**只**运行 `recover -Json`，绝不传 `-Retry`。需要恢复重试或重启后续跑时，请人工确认输出后通过 CLI 执行 `whinset.ps1 recover -Retry`（可加 `-RunId` / `-StateDirectory`）。
  - `Export result 导出结果`：仅在本次运行返回了可解析的契约汇总时弹出保存对话框（`.json`，UTF-8 无 BOM，结构为 SchemaVersion 1 的状态计数/项目/标志汇总）。**若尚无契约结果，拒绝导出且不创建文件**（状态栏显示 `Export refused: no contract result yet 尚无结果，拒绝导出`）。
  - `Open run folder 运行目录`：打开本次运行目录。

## 辅助页：Overview、Storage、Settings

### Overview 概览
展示 `doctor -Json` 环境检查项、状态与说明；右上角 `Environment ready 环境就绪` 表示核心环境检查通过（允许非阻断 WARN）。窗口启动后自动执行一次。

### Storage 存储
显示 `Layout`、10 个角色根目录路径与固定磁盘列表（盘符、文件系统、容量 GB、剩余 GB、剩余百分比）。`Refresh 刷新` 重新读取磁盘信息。

**beta.1 中存储页仍为只读展示**：GUI 内不能直接编辑 `Storage.Layout` 或卷绑定路径；修改存储布局请先编辑 `settings.json`（见 [configuration.md](configuration.md)）后重新导入或重启 GUI。GUI 绝不因目标盘不存在而静默退回 C 盘。

### Settings 设置
显示当前 `settings.json` 路径与内容（路径解析顺序：`WHINSET_STORAGE_CONFIG` → `WHINSET_STATE_ROOT\settings.json` → `WHINSET_DATA_ROOT\whinset\settings.json` → 默认状态目录）。

- `Import 导入配置`：纯 JSON 解析与字段校验（**从不执行**配置字符串），校验 `SchemaVersion`、选择器格式、存储布局与根角色、绑定字段等；失败则不改动原配置，通过后确认再写入，已有文件先备份为 `<settings路径>.pre-gui-import`。导入只做**字节级复制**（字符串里的 PowerShell 代码也仅作惰性文本保存）。
- `Export 导出配置`：校验后写出 UTF-8（无 BOM）文件，文件名必须为 `settings.json`。
- 底部状态栏 `Settings file 打开配置` 用系统默认编辑器打开文本文件。导入后请回到 Review 重新生成计划。

## 可复现预设（Reproducible presets）

预设解决“同一份软件与布局选择在不同机器间迁移”的问题，与运行记录（`RunId`/`PlanHash` 绑定的单次计划）不同：

1. 在源机器用 GUI `Export preset`（或手写符合 `config/settings.schema.json` 的 JSON）保存 `preset.json`。建议外部记录来源 `CatalogVersion`（本版 `3.0.0-beta.1`）以及预设文件的 SHA-256。
2. 把 `preset.json` 复制到目标机器，核对其中 `Storage.Roots` 的非 C 盘路径、`ProtectedPaths` 与 `Bindings` 是否适用于目标机（若卷唯一标识不匹配，运行时会明确报错，不会静默换盘）。
3. 在目标机器先生成新计划审阅：
   `.\whinset.ps1 plan -SettingsPath D:\path\preset.json -Json`
4. 审阅无 Blockers 后再执行 `apply`（或让 GUI 导入配置后走四阶段流程）。
5. **版本门提示**：Whinset 的可信计划重放门 `Get-WhinsetTrustedPlan` 要求 `WhinsetVersion` 精确匹配。`v3.0.0-alpha.1` 生成的保存计划**不能**在 `v3.0.0-beta.1` 上重放；请用预设或当前选择重新生成新计划。

## 测试与验收证据

- 自动化测试：`tests/Run-GuiTests.ps1`（**26 项**，在 PS 5.1 与 PS 7 上均为 26 通过 / 0 失败 / 0 跳过），覆盖解析与 BOM、禁止 `Import-Module`、XAML 完整性与控件清单、四阶段标签顺序（Select/Review/Execute/Result）与 Result 页 `ContractGrid`、筛选模型（All/Default/Installed/NotInstalled/文本）不丢勾选、选择器注入防护、事件进度模型与契约汇总/结果导出模型、配置导入导出安全、增量 JSONL 读取、真实 CLI 与 GUI 计划模型一致性。
- 另有 `tests/Run-BetaSecurityTests.ps1`（23 项）与 `tests/Run-BetaReliabilityTests.ps1`（16 项）覆盖权限/路径/脱敏与可靠性边界。
- 实机 Windows 11 截图（UIAutomation 驱动截取，2240×1480 物理像素，200% DPI 下窗口逻辑尺寸 1120×740）：`docs/assets/gui-beta-select.png`、`gui-beta-empty.png`、`gui-beta-review.png`、`gui-beta-execute.png`、`gui-beta-result.png`、`gui-overview.png`、`gui-storage.png`、`gui-settings.png`。
- 实机观察记录：`docs/acceptance/evidence/3.0.0-beta.1/live-gui-beta.md`；验收矩阵：`docs/acceptance/windows-v3.0.0-beta.1.json`。

## beta.1 已知限制与 NOT RUN

1. 存储页仍为只读，GUI 内不编辑存储布局或卷绑定。
2. GUI 的恢复检查只读；`recover -Retry` 必须人工在 CLI 确认执行。GUI 不提供跨版本计划重放。
3. `doctor` 与 `plan` 在 UI 线程同步执行（生成计划约数十秒），期间窗口短暂繁忙；`apply` 在后台子进程运行并通过事件流观察。
4. 以下项目在 beta.1 验收矩阵中如实标记为 **NOT RUN**（未执行，不声称通过）：
   - 从 GUI 发起真实软件安装（点击 `Start` 完成真实 `apply` 下载安装）。
   - 通过 GUI 触发真实同账户 UAC 弹窗并实际点击“是/否”（接受/拒绝流程）。
   - 干净无开发环境的 Windows 11 机器上 GUI 端到端首次部署。
   - GUI 导入配置后真实安装生效的端到端验收。
   - 真实重启续跑、安装中途断网恢复以及 Authenticode 代码签名（发布脚本与 ZIP 未做代码签名）。
