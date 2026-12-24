# 3.0.0-alpha.1 实机 GUI 观察记录（脱敏）

观察日期：2026-12-25  
系统：Windows 11 家庭中文版，Build 10.0.26300，Windows PowerShell 5.1（GUI 进程以 `-STA` 普通权限运行），WinGet 1.30.320。  
脱敏说明：未记录计算机名、用户名、个人账号、私钥或私有配置；本机 D 盘路径仅出现公开约定的 `D:\apps\...` 安装目录。观察期间**未点击 Start 执行真实安装、未触发 UAC**。

## 1. 启动与概览（Overview）

- 通过 `powershell.exe -NoLogo -NoProfile -STA -ExecutionPolicy Bypass -File ui\Whinset.Gui.ps1` 启动，窗口标题 `Whinset — Windows Workspace Provisioning`，左上角版本 `v3.0.0-alpha.1`（由 `version -Json` 实取）。
- 单实例互斥生效：`Whinset.Gui.SingleInstance` 已持有期间第二次启动输出提示并退出（exit 0）。
- 窗口渲染后调用 `doctor -Json`（子进程 UTF-8 编码），界面填充 11 个检查项，`EnvStatusText` 显示 `Environment ready 环境就绪`（`Ok=true`，非阻断 WARN 保留原样）。

## 2. 选择、搜索与持久勾选（Select）

通过 UIAutomation（`SelectionItemPattern`、`ValuePattern`、`TogglePattern`）操作真实窗口：

- 初始：`SelectCountText = Selected 已选 6 / 34 (showing 34)`，默认六项 `Notepad3`、`SevenZip`、`Git`、`GitHubCLI`、`fnm`、`uv` 处于勾选状态。
- 在 `SearchBox` 输入 `Git`：列表过滤为 3 行（包含键名以 `Git` 开头的项，验证修复后的 `IndexOf(...) -ge 0` 逻辑，起始位置为 0 也能命中），`SelectCountText` 显示 `Selected 已选 6 / 34 (showing 3)`。
- 清空 `SearchBox`：恢复 `showing 34`，已选仍为 6 —— 过滤不丢失已勾选状态。
- 在生成计划后点击（通过 UIA `Toggle()`）首行 CheckBox：已选计数实时由 `6` 变为 `7`（视觉 CheckBox 状态在 500 ms UI 定时器内同步回持久行模型，不受 DataGrid 行编辑提交时机影响）。

## 3. 计划审阅（Review）

点击 `Generate plan 生成计划`（调用 `plan -Package Notepad3,SevenZip,Git,GitHubCLI,fnm,uv -Json`）后：

- `Plan hash = 1d9d0826e908b684f7cafebf19b6cba877063114c62c34e2d05c6c2156fc90dd`（与单独运行 CLI `plan` 一致）。
- `Catalog = 3.0.0-alpha.1`，`Elevation required = False`，`Selected = 6`、`Missing = 0`、`Already installed = 6`、`Unknown = 0`。
- 共 10 项操作（6 个软件操作 + 非 C 盘存储配置、fnm 管理的 Node LTS、uv 存储守卫、uv 管理的 Python 等配置操作），安装位置正确显示为 `D:\apps\Git`、`D:\apps\GitHubCLI`、`D:\apps\Notepad3`、`D:\apps\SevenZip`、`D:\apps\fnm`、`D:\apps\uv`。
- 状态栏显示 `Plan ready 计划已生成（10 operations）`，Blockers 区域无阻断项时折叠。

## 4. 执行门禁（Run 页 Start 启用状态）

在 Run 标签页读取 `StartBtn.IsEnabled`（UIA `IsEnabled` 属性）：

- 生成计划后且选择未变：`StartBtn.IsEnabled = True`。
- 回到 Select 修改任一勾选（已选 6 → 7）后切回 Run：`StartBtn.IsEnabled = False`，必须重新生成计划才能再次启动，保证 GUI 执行集合与审阅集合一致。
- XAML 中未接线的 `OfflineToggle` 占位控件已在发布前移除（UIA 检查 `AutomationId = OfflineToggle` 不存在）。

## 5. 截图清单（2000×1360 PNG）

- `docs/assets/gui-overview.png`（环境检查表 + 品牌说明）
- `docs/assets/gui-select.png`（默认六项勾选、搜索框、已选计数）
- `docs/assets/gui-review.png`（Plan hash、目录版本、10 项操作表）
- `docs/assets/gui-storage.png`（角色根目录与磁盘容量）
- `docs/assets/gui-settings.png`（配置文件路径与 JSON 预览、导入/导出按钮）

## 6. 测试中发现并修复的真实缺陷（记录）

- PS 5.1 下父进程默认按 GBK 解码子进程 UTF-8 stdout，导致中文 OS Caption 乱码并破坏 JSON 解析；GUI 统一在包装命令中设置子进程 `[Console]::OutputEncoding = UTF8` 并以 UTF-8 读取重定向文件，测试中亦采用文件重定向 + UTF-8 读取。
- 模型函数在 `Set-StrictMode -Version Latest` 下直接读取可选属性（如 `Environment`）会在字段缺失时抛错；已改用安全属性读取并补充测试。
- WPF `DataGrid` 无 `.Rows` 属性（使用 `.Items`），CheckBox 绑定值在行提交前不写入源对象（已通过持久行模型 + 视觉 CheckBox 同步修复并经 UIA 实机验证）。
