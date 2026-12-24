# Whinset v3.0.0-beta.1 实机 GUI 观察记录（UIAutomation 驱动）

- **日期**：2026-12-25
- **环境**：真实 Windows 11（`10.0.26300`，build 26300）开发机；WPF GUI 以当前普通账户权限运行（未提权常驻），窗口逻辑尺寸 1120×740（200% DPI，截图物理像素 2240×1480）。
- **驱动方式**：PowerShell + `System.Windows.Automation`（UIAutomation）查找命名控件并 Invoke / 读取文本与启用状态；PowerShell 5.1 下使用显式 `[System.Windows.Automation.ControlType]` 参数构造 `PropertyCondition`。
- **隐私**：观察记录与截图均已检查，不含主机名、用户名或个人凭据；本文不记录机器名或用户目录绝对路径。

## 实机观察到的行为（全部真实观察）

1. **启动与四阶段布局**：默认进入 `Select`（四阶段标签顺序：选择 Select → 审阅 Review → 执行 Execute → 结果 Result；另有 Overview、Storage、Settings 辅助页）。状态栏显示启动就绪与毫秒耗时。命名互斥体 `Whinset.Gui.SingleInstance` 生效。
2. **默认选择与筛选**：目录 34 项软件，默认勾选 6 项（`Notepad3`、`SevenZip`、`Git`、`GitHubCLI`、`fnm`、`uv`），状态栏计数为 `Selected 已选 6 / 34 (showing ...)`。计划生成前：`Default 默认六项` 筛选显示 6，`Installed 已安装` 显示 0，`NotInstalled` 显示 34（筛选基于上次计划快照，非实时 WinGet 查询）。搜索无匹配文本时显示空状态提示 `No matching packages 没有匹配当前筛选或搜索条件的软件…`。
3. **真实生成计划（Generate plan）**：点击后调用 `whinset.ps1 plan -Package ... -Json` 成功返回：
   - `PlanHash = 3126140697785f3700e6ceef5b21a3c477fb8f008ecc82eb15746282cf704164`
   - `Catalog = 3.0.0-beta.1`，`Elevation required = False`
   - `Selected = 6`，`Missing = 0`，`Already installed = 6`，`Unknown = 0`
   - 共 10 项操作（含 `package` 安装/复用操作及 `config-fnm`、`config-uv` 等配置操作），安装位置显示在非 C 盘（`D:\apps\...`）。
   - 警告区如实显示挂起重启（PendingRestart）提示与 PS 5.1 兼容模式提示，无 Blockers。
4. **发现并修复真实缺陷（状态覆盖）**：联调中发现生成计划后 `Installed` 筛选只显示 4 项（与计划 `Already installed = 6` 不一致）。根因：`config-fnm`、`config-uv*` 等配置操作的 `PackageKey` 与包键 `fnm`、`uv` 相同，且回退状态为 `Unknown`，在 Review 回填循环中覆盖了包状态。修复：模型 `Convert-WhinsetGuiPlan` 增加 `Kind` 投影，GUI 循环仅当 `$op.Kind -eq 'package'` 时更新包状态。修复后实机复测：`Installed` 筛选显示 **6** 项，`NotInstalled` 显示 **28** 项（6 + 28 = 34，一致）。修复后 `Run-GuiTests.ps1` 在 PS 5.1 与 PS 7 上均为 26 通过 / 0 失败 / 0 跳过。
5. **审阅-执行门禁（Start 启用与禁用）**：未审阅前 `Start` 不可用；计划无 Blockers 后切到 Execute 页 `StartBtn.IsEnabled = True`；取消勾选任意一项后 `StartBtn.IsEnabled` 变为 `False`（已选计数同步变为 5）；恢复勾选后重新为 `True`（已选计数恢复 6）。`apply` 始终绑定审阅时集合。
6. **结果页初始态与导出拒绝**：切到 Result 页，横幅如实显示 `尚未执行任何运行 Not run in this session`。点击 `Export result`（UIA Invoke）时：由于本次会话尚无契约结果，**未创建任何结果文件、未弹模态对话框**，状态栏显示 `Export refused: no contract result yet 尚无结果，拒绝导出`，详情区说明未生成原因。（联调中同时发现原模态 `MessageBox` 在该 WPF 事件路径下既未弹出也未阻塞，已改为非阻断状态栏与详情文本提示，更利于自动化观察与用户操作。）
7. **只读恢复检查**：点击 `Recover inspect 恢复检查（只读）` 后实际执行 `recover -Json` 子进程（退出码 0），状态栏与详情框显示只读恢复查询结果；GUI 从不传 `-Retry`。`Open run folder` 在无运行目录时如实更新状态提示。
8. **只读页**：Storage 页显示 10 个角色根目录与固定磁盘容量（只读，不在 GUI 内编辑布局）；Settings 页显示当前 `settings.json` 路径与内容；Overview 页自动运行 `doctor -Json` 展示检查项（非阻断 WARN 如实标注）。

## 明确未做的操作（NOT RUN 边界）

- **实机 UIA 会话中从未点击 `Start` 执行真实安装**：没有触发真实 `apply` 下载/安装软件，**没有弹出 UAC 授权/拒绝对话框**，没有验证重启续跑或断网恢复。
- 截图文件（`docs/assets/`，2240×1480 物理像素，真实窗口截取）：`gui-beta-select.png`、`gui-beta-empty.png`、`gui-beta-review.png`、`gui-beta-execute.png`、`gui-beta-result.png`，以及刷新后的 `gui-overview.png`、`gui-storage.png`、`gui-settings.png`（另将 `gui-beta-select.png` / `gui-beta-review.png` 同步复制为 `gui-select.png` / `gui-review.png` 保持旧链接有效）。
