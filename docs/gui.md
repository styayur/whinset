# Whinset 图形界面指南（v3.0.0-beta.2 预发布）

> 适用版本：`v3.0.0-beta.2 — Consolidation`（GitHub Prerelease）。稳定正式版仍是 `v2.6.0`（[Latest Release](https://github.com/styayur/whinset/releases/latest)）；上一预发布为 `v3.0.0-beta.1 — Orchestration`。`Run.bat` 菜单入口与 `whinset.ps1` 命令行入口继续保留，与图形界面并存。

Whinset（**Windows Workspace Provisioning System**）的原生图形界面以四阶段工作流组织：**1 选择 Select → 2 审阅 Review → 3 执行 Execute → 4 结果 Result**，外加可操作的 **5 恢复 Recovery** 页与三个辅助页：**Overview 概览**、**Storage 存储**、**Settings 设置**。GUI 基于 Windows 自带 WPF（PowerShell + XAML），浅色极简视觉，**不使用第三方打包器、不替换现有 CLI**。

本版相对 beta.1 的 GUI 核心变化：**所有阻塞调用改为后台子进程（窗口全程响应）**、**存储页可编辑（校验后确认保存）**、**恢复页可操作（只读检测 + 确认式安全重试）**。

## 启动方式

解压完整发布 ZIP（`Whinset-v3.0.0-beta.2-windows.zip`）到长期保留的非系统目录后，任选其一：

1. 双击根目录 `Whinset-GUI.cmd`（内部调用 `%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe -NoLogo -NoProfile -STA -ExecutionPolicy Bypass -File ui\Whinset.Gui.ps1`）。
2. 命令行启动：
   ```powershell
   powershell -NoLogo -NoProfile -STA -ExecutionPolicy Bypass -File .\ui\Whinset.Gui.ps1
   ```

前置要求与 CLI 一致：Windows 11、Windows PowerShell 5.1、WinGet 1.8+、可用的非系统 NTFS 卷（默认 `D:`）。GUI 启动会获取命名互斥体 `Whinset.Gui.SingleInstance`，重复双击只提示已有实例在运行并直接退出。GUI 启动时会尝试调用 Win32 `SetProcessDPIAware` 避免高 DPI 模糊；窗口渲染完成后，状态栏显示 `Ready 就绪 (startup <毫秒> ms)`，同时把启动耗时写入版本号区域的工具提示（悬停可见），并将键盘焦点放到搜索框 `SearchBox` 方便直接输入。

## 架构与权限边界

- `ui/Whinset.Gui.xaml`：纯视图布局（无 `x:Class`、无内联 `Click=`/`TextChanged=` 事件属性）。
- `ui/Whinset.Gui.ps1`：视图与事件处理器。**从不 `Import-Module` Whinset 模块**，所有业务动作都以子进程调用同目录 `whinset.ps1`（`doctor -Json`、`plan -Package ... -Json`、`apply ... -Json -EventsPath ...`、`status -Json`、`recover -Json` / `recover -Retry`、`storage inspect|validate|save|defaults -Json`、`cancel -Json`、`version -Json`）。
- `ui/Whinset.Gui.Model.ps1`：纯数据函数（目录读取、配置与预设校验、存储草稿 JSON 构造与报告解析、筛选/事件进度/契约汇总模型），不依赖 WPF、不启动子进程。
- **后台操作引擎（beta.2 起）**：窗口内所有 CLI 调用（含 `doctor`、`plan`、`status`、`recover` 检查与 `storage` 四类操作）都通过统一的异步操作引擎执行——每个操作是一个隐藏子进程，stdout/stderr 写入 `%TEMP%\Whinset-Gui\ops\` 下的独立目录，由 400 ms `DispatcherTimer` 轮询完成状态；窗口全程保持响应，**UI 线程不再同步等待任何 CLI**。引擎规则：
  - **同类去重**：同一 `Kind`（如 `plan`、`storage-validate`）已有未完成操作时重复点击被忽略并提示，不排队堆积。
  - **超时终止**：每类操作有超时上限（`version` 60s、`status`/`recover` 检查 120s、`storage` 120–180s、`plan` 300s 等）；超时后终止子进程并如实显示超时，**绝不把缺少证据的输出推断为成功**。
  - **陈旧结果作废**：修改选择、导入配置或再次编辑草稿会使旧的同类在途结果标记为 Stale 并丢弃，不会回填过期状态。
  - **按钮忙碌态**：操作期间对应按钮禁用，完成后恢复；`Cancel` 按钮仅在有真实运行时可用。
- GUI 进程始终以**当前普通用户权限**运行，从不常驻管理员权限。需要管理员权限的安装操作沿用 CLI 既有的**同账户一次 UAC**、32 位十六进制 nonce 防重放（时间窗 `-30 < age <= 600` 秒）与执行引擎快照清单哈希（`-ManifestSha256`）校验。
- GUI 子进程的标准输出/错误输出写入临时文件并显式按 UTF-8 读取，子进程内 `[Console]::OutputEncoding` 固定为无 BOM UTF-8，避免中文代码页（GBK）误解码路径或 JSON。
- GUI 不写后台服务、计划任务、自启动项，不上传遥测数据，不自动卸载任何软件。日志与事件文本中的令牌、密码、密钥类字段会经脱敏处理（边界见 [security-model.md](security-model.md)）。

## 1. 选择 Select

![选择](https://github.com/styayur/whinset/blob/v3.0.0-beta.2/docs/assets/gui-beta2-select.png)

- 软件来自 `config/packages.json`（Schema 2，当前 34 项）；GUI **只能勾选目录内软件**，Key 选择器经正则校验，拒绝前导 `-`、路径分隔符或遍历。
- 默认勾选六项：`Notepad3`、`SevenZip`、`Git`、`GitHubCLI`、`fnm`、`uv`。
- `Default selection 默认（6）` 恢复默认六项；`Clear 清空` 清空勾选。
- `Search 搜索` 按 `Name` 或 `Key` 大小写不敏感过滤。
- `Filter 筛选` 下拉框提供四种视图（**筛选与搜索只改变可见行，从不改变已勾选集合**）：
  - `All 全部软件`：全部 34 项。
  - `Default 默认六项`：目录的默认六项。
  - `Installed 已安装（计划检测）`：最近一次生成计划回填为 `Installed / AlreadyInstalled / Verified / Reused` 的软件。
  - `NotInstalled 未安装/未确认`：其余软件。**注意：未生成计划前状态未知，全部软件都会落入“未安装/未确认”；该筛选是“上次计划检测状态”快照，不是实时 WinGet 查询。**
- 无匹配项时，表格上方显示空状态提示，已选计数仍显示总勾选数与 `showing 0`。
- 计数格式：`Selected 已选 <勾选数> / 34 (showing <可见数>)`。
- `Export preset 导出预设`：弹出保存对话框，将当前勾选导出为**纯数据**预设 JSON（文件名必须以 `.json` 结尾，UTF-8 无 BOM，仅含 Genesis 允许的 `SchemaVersion`、`Storage`、`Selection`、可选 `ArtifactSources` 键）。**GUI 导出预设后绝不执行它**；跨机使用方式见下文“可复现预设”。
- `Next: Review 下一步：审阅` 切换到审阅页。

![空状态](https://github.com/styayur/whinset/blob/v3.0.0-beta.1/docs/assets/gui-beta-empty.png)

## 2. 审阅 Review

![审阅](https://github.com/styayur/whinset/blob/v3.0.0-beta.2/docs/assets/gui-beta2-review.png)

- `Generate plan 生成计划` 在**后台子进程**执行 `plan -Package <逗号分隔键> -Json`（beta.2 起不再阻塞窗口；WinGet 检测可能耗时数十秒，期间按钮禁用、状态栏提示进行中）。`-Package` 以**逗号连接的单个参数**传给子进程（如 `SevenZip,Git`），避免被当作多个位置参数拆散。
- 显示 `Plan hash 计划哈希`、`Catalog` 版本（beta.2 为 `3.0.0-beta.2`）、`Elevation required` 及 `Selected / Missing / Already installed / Unknown` 计数。
- 表格列出每项操作的 `Planned action`（如 `none`、`install`、`configure`）、`Status`（`Observation.Status` → `InventoryStatus` → `Kind` 回退）、`Version` 与 `Install location`。表格下方的警告区显示 Blockers/Warnings；**存在 Blockers 时禁止进入执行**。
- **计划作废规则（beta.2 扩展）**：审阅后任何勾选变更、配置导入或**存储设置保存**都会使当前计划作废——`PlanInfoText` 显示 `Plan invalidated 计划已作废: <原因>` 并提示回到本页重新生成，`Next: Execute` 与 `Start` 同步禁用。
- 顶部工作流横幅固定提示：`选择或存储配置变更后须重新审阅才能开始执行`。

## 3. 执行 Execute

![执行就绪](https://github.com/styayur/whinset/blob/v3.0.0-beta.2/docs/assets/gui-beta2-execute.png)

- `Start 开始执行` 必须同时满足才可点击：已生成无 Blockers 的计划、当前勾选集合签名与审阅时完全一致、无正在运行的任务。
- `apply` 始终以审阅时记录的选择集合调用；勾选变更即禁用 `Start`（500 ms 界面计时器同步 DataGrid 勾选状态），必须重新生成计划。
- 点击开始后，GUI 在 `%TEMP%\Whinset-Gui\gui-<时间戳>-<随机>\` 启动隐藏子进程执行 `apply -Package <审阅集合> -Json -EventsPath <目录>\events.jsonl`，stdout/stderr 分别重定向到 `stdout.txt` 与 `stderr.txt`。
- 执行中显示不确定进度条（`IsIndeterminate=True`）：事件流不提供可信整体百分比时**绝不伪造百分比**；事件列表按增量读取 `events.jsonl`（跳过半行/坏行），上方摘要统计已启动/已完成/失败事件，提示横幅展示 UAC 请求/拒绝等关键状态。
- `Cancel run 取消运行` 在后台调用 `whinset.ps1 cancel -Json` 写入协作式取消标记 `cancellation.json`，**不强杀安装器进程**；运行在下个调度检查点停止并以退出码 3（Canceled）结束。
- `Open run folder 打开运行目录` 在资源管理器打开本次运行目录（未运行时状态栏如实提示尚无运行目录）。直接关闭窗口不会强杀正在运行的 CLI 子进程；如需取消请先点 `Cancel run`。

## 4. 结果 Result

![结果初始态](https://github.com/styayur/whinset/blob/v3.0.0-beta.2/docs/assets/gui-beta2-result.png)

- 未执行任何运行时，横幅如实显示 `尚未执行任何运行 Not run in this session`，绝不预填成功或伪造计数。
- 子进程结束后，GUI 解析 stdout 中的契约 JSON 结果（自动跳过会话日志行，定位 JSON 起点），汇总 10 种契约状态计数（`Verified`、`Reused`、`InstalledUnverified`、`InstallFailed` 等）填入结果表与汇总文本，并自动切换到 Result 页。**若退出码非 0 或输出不可解析，横幅明确显示失败/未返回可解析契约 JSON，并附 stderr/stdout 片段，绝不把缺失证据判为成功。**安装器退出码 0 也不等于验证通过（`InstalledUnverified`）。
- `Status 状态查询（只读）` 在后台运行 `status -Json` 并显示输出；`Export result 导出结果` 仅在本次运行返回了可解析的契约汇总时弹出保存对话框（`.json`，UTF-8 无 BOM），**无契约结果时拒绝导出且不创建文件**；`Open run folder` 打开本次运行目录。恢复相关操作集中在「5 恢复」页。

## 5. 恢复 Recovery（beta.2 新增）

![恢复检测](https://github.com/styayur/whinset/blob/v3.0.0-beta.2/docs/assets/gui-beta2-recovery.png)

- `Re-detect 重新检测（只读）` 在后台执行 `whinset recover -Json`（**绝不传 `-Retry`**），完成后：
  - 待恢复表格列出每个 pending 操作的 Key、状态、失败原因与重启要求；
  - 横幅按结果区分三种真实状态：`需要重启后继续（Reboot required）`（提示先重启，同一启动周期内重试仍返回 3010）、`检测到 N 个待恢复操作（Run <id>）`、`最近运行状态无需恢复重试`；
  - 详情区显示 RunId、RebootRequired/SameBoot、`RetryCommand`、运行目录与截断后的原始 JSON。
- `Retry safe recovery 安全重试（recover -Retry）` 仅当检测确认存在可恢复的最近运行、且当前无进行中任务时启用；点击弹出**确认对话框**（列出待恢复项数量、说明按已保存且哈希校验的计划继续、可能需要一次 UAC、不强杀正在运行的安装器）。确认后以 `recover -Retry` 走与 `apply` 相同的后台运行 + 事件流通道，结果照常汇入「4 结果」页。
- **跨版本不兼容**：旧版（如 `v3.0.0-alpha.1`）保存的可信计划无法在新版重放时，横幅与详情如实显示拒绝原因，并提示用当前选择或 `preset.json` 重新生成计划（正则识别 schema/version/plan hash/卷身份等关键词给出中文指引），**不做任何自动迁移或降级重放**。
- 初始未检测时横幅显示 `尚未检测 Not checked`，重试按钮禁用。

## 辅助页：Overview、Storage、Settings

### Overview 概览

![概览](https://github.com/styayur/whinset/blob/v3.0.0-beta.2/docs/assets/gui-beta2-overview.png)

展示 `doctor -Json` 环境检查项、状态与说明；右上角 `Environment ready 环境就绪` 表示核心环境检查通过（允许非阻断 WARN）。窗口启动后自动在后台执行一次，期间窗口可正常操作。

### Storage 存储（beta.2 起可编辑）

![存储编辑](https://github.com/styayur/whinset/blob/v3.0.0-beta.2/docs/assets/gui-beta2-storage.png)

页面顶部显示**生效设置文件**路径与其来源（`WHINSET_STORAGE_CONFIG` 环境变量，或状态目录 `settings.json`）、是否已存在、`Layout`、卷身份校验结果与可编辑性。所有读写都通过 `whinset storage` CLI 动词完成（`inspect` / `validate` / `save` / `defaults`），**GUI 层不重复实现路径校验、卷绑定或写文件逻辑**，与 `plan`/`apply` 使用完全相同的规则集。

- `Reload 重新读取（只读）`：后台执行 `storage inspect -Json`，刷新草稿基线。
- 编辑方式（都只改**草稿**，保存前不落盘）：
  - 选择角色（Apps/Runtime/Tools/Data/Cache/Temp/Projects/State/Artifacts/Cli 共 10 项）→ 编辑路径 → `Apply path 应用路径`：先做形状校验（盘符、绝对路径、无首尾空白、拒绝系统盘根与 UNC），失败即时显示原因；
  - `Re-root 整盘改用`：从**非系统盘**下拉（自动排除系统盘符，展示文件系统与剩余空间）选择整盘，批量重写 10 个角色根；
  - `Defaults 载入默认草稿`：后台 `storage defaults -Json` 载入出厂默认布局为草稿。
- `Validate 校验草稿`：后台 `storage validate -SettingsPath <临时草稿>`，按 plan/apply 相同规则做路径与**实时卷身份**校验；卷不存在、身份不符或回退 C 盘企图都会列出问题并拒绝。
- `Save 保存到生效配置`：仅在校验通过且草稿有改动时启用；弹出**确认对话框**（显示目标文件、说明不会创建/迁移/删除任何软件与用户数据、保存后计划作废）。保存语义由 CLI 保证：**只替换 Storage 段**，`Selection` 与 `ArtifactSources` 一律从生效文件重新读取（陈旧草稿不会覆盖已保存选择）；原子写入并保留 `.bak` 备份。保存成功后自动重新 inspect，并使当前计划作废。
- `Discard 放弃修改`：丢弃未保存草稿，回到最近一次读取/保存的基线。
- **兼容与边界**：旧版 `settings.json`（含 `LegacyDataRoot` 布局）可正常读取展示，但该布局在本页**只读**（`Editable=false`，Save/Validate 禁用）；绝不静默回退 C 盘；本页从不迁移或删除任何已有数据。

### Settings 设置

显示当前 `settings.json` 路径与内容（路径解析顺序：`WHINSET_STORAGE_CONFIG` → `WHINSET_STATE_ROOT\settings.json` → `WHINSET_DATA_ROOT\whinset\settings.json` → 默认状态目录）。

- `Import 导入配置`：纯 JSON 解析与字段校验（**从不执行**配置字符串），校验 `SchemaVersion`、选择器格式、存储布局与根角色、绑定字段等；失败则不改动原配置，通过后确认再写入，已有文件先备份为 `<settings路径>.pre-gui-import`。导入只做**字节级复制**（字符串里的 PowerShell 代码也仅作惰性文本保存）。导入成功后当前计划作废。
- `Export 导出配置`：校验后写出 UTF-8（无 BOM）文件，文件名必须为 `settings.json`。
- 底部状态栏 `Settings file 打开配置` 用系统默认编辑器打开文本文件。导入后请回到 Review 重新生成计划。

## 可复现预设（Reproducible presets）

预设解决“同一份软件与布局选择在不同机器间迁移”的问题，与运行记录（`RunId`/`PlanHash` 绑定的单次计划）不同：

1. 在源机器用 GUI `Export preset`（或手写符合 `config/settings.schema.json` 的 JSON）保存 `preset.json`。建议外部记录来源 `CatalogVersion`（本版 `3.0.0-beta.2`）以及预设文件的 SHA-256。
2. 把 `preset.json` 复制到目标机器，核对其中 `Storage.Roots` 的非 C 盘路径、`ProtectedPaths` 与 `Bindings` 是否适用于目标机（若卷唯一标识不匹配，运行时会明确报错，不会静默换盘）。
3. 在目标机器先生成新计划审阅：
   `.\whinset.ps1 plan -SettingsPath D:\path\preset.json -Json`
4. 审阅无 Blockers 后再执行 `apply`（或在 GUI「Storage 存储」页校验并保存该布局后走四阶段流程）。
5. **版本门提示**：Whinset 的可信计划重放门 `Get-WhinsetTrustedPlan` 要求 `WhinsetVersion` 精确匹配。`v3.0.0-alpha.1` / `v3.0.0-beta.1` 生成的保存计划**不能**在 `v3.0.0-beta.2` 上重放；请用预设或当前选择重新生成新计划。

## 测试与验收证据

- 自动化测试：`tests/Run-GuiTests.ps1`（**33 项**，在 PS 5.1 与 PS 7 上均为 33 通过 / 0 失败 / 0 跳过），覆盖解析与 BOM、禁止 `Import-Module`、XAML 完整性与控件清单、五阶段标签顺序（Select/Review/Execute/Result/Recovery）、**异步引擎结构断言**（视图层不得出现同步 `Invoke-WhinsetCliSync`/`Start-Process -Wait`，必须存在操作引擎与超时终止/陈旧作废路径）、存储路径形状校验与整盘改写、草稿 JSON 完整 Selection 规范化、两型 JSON 信封解析（报告信封与 CLI 错误信封）、恢复报告与不兼容指引模型、以及**真实 `whinset storage` 动词端到端**（inspect/defaults/validate 拒绝缺失卷/非法输入退出码）。
- 另有 `tests/Run-BetaSecurityTests.ps1`（23 项）与 `tests/Run-BetaReliabilityTests.ps1`（18 项）覆盖权限/路径/脱敏与可靠性边界。
- 实机 Windows 11 验收：UIAutomation 驱动完整流程（窗口响应 → 存储草稿校验拒绝不存在的卷 → 放弃修改 → 恢复只读检测 → 后台生成真实计划 → 合法草稿校验通过 → 确认保存 → 计划作废 → `Start` 保持禁用），全程**未点击 `Start`、未触发 UAC、未安装任何软件**；驱动日志与截图见 `docs/acceptance/evidence/3.0.0-beta.2/`。
- 验收矩阵：`docs/acceptance/windows-v3.0.0-beta.2.json`。

## beta.2 已知限制与 NOT RUN

1. GUI 的 `recover -Retry` 仍要求存在哈希校验的已保存计划；跨版本计划不兼容时只能重新 `plan`。
2. `LegacyDataRoot` 旧布局在存储页只读（可读取展示，不可编辑保存），需按文档手工迁移布局。
3. 以下项目在 beta.2 验收矩阵中如实标记为 **NOT RUN**（未执行，不声称通过）：
   - 从 GUI 发起真实软件安装（点击 `Start` 完成真实 `apply` 下载安装）。
   - 通过 GUI 触发真实同账户 UAC 弹窗并实际点击“是/否”（接受/拒绝流程）。
   - 干净无开发环境的 Windows 11 机器上 GUI 端到端首次部署。
   - GUI 存储保存后的真实 `apply` 落盘位置端到端验证（本轮验收仅只读动词 + 沙盒指针文件保存）。
   - 真实重启续跑（GUI `RecoverRetryBtn` 路径）、安装中途断网恢复以及 Authenticode 代码签名（发布脚本与 ZIP 未做代码签名）。
