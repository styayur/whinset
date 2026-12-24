# Whinset 图形界面指南（v3.0.0-alpha.1 预发布）

> 适用版本：`v3.0.0-alpha.1`（Prerelease）。稳定版仍是 `v2.6.0`（[Latest Release](https://github.com/styayur/whinset/releases/latest)）。`Run.bat` 菜单入口与 `whinset.ps1` 命令行入口继续保留，与图形界面并存。

Whinset 图形界面（GUI）定位为 **Windows Workspace Provisioning System** 的原生桌面入口：用极简浅色界面完成环境概览、软件选择、计划审阅、存储查看、配置导入导出与单次执行监控。GUI 基于 Windows 自带 WPF（PowerShell + XAML），**不使用第三方打包器、不内嵌混淆程序集、不替换现有 CLI**。

## 启动方式

解压完整发布 ZIP 到长期保留目录后，任选其一：

1. 双击根目录 `Whinset-GUI.cmd`（内部调用 `%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe -NoLogo -NoProfile -STA -ExecutionPolicy Bypass -File ui\Whinset.Gui.ps1`）。
2. 命令行启动：
   ```powershell
   powershell -NoLogo -NoProfile -STA -ExecutionPolicy Bypass -File .\ui\Whinset.Gui.ps1
   ```

前置要求与 CLI 一致：Windows 11、Windows PowerShell 5.1、WinGet 1.8+、可用的非系统 NTFS 卷（默认 `D:`）。GUI 启动会获取命名互斥体 `Whinset.Gui.SingleInstance`，重复双击只提示已有实例在运行并直接退出，不会打开多个并行窗口。

## 架构与权限边界

- `ui/Whinset.Gui.xaml`：纯视图布局（无 `x:Class`、无内联 `Click=` 事件属性），浅色视觉（`#F5F6F8` 背景、白色卡片、细边框）。
- `ui/Whinset.Gui.ps1`：视图与事件处理器。**从不 `Import-Module` Whinset 模块**，所有业务动作都以子进程方式调用同目录 `whinset.ps1`（`doctor -Json`、`plan -Package ... -Json`、`apply ... -Json -EventsPath ...`、`cancel -Json`、`version -Json`）。
- `ui/Whinset.Gui.Model.ps1`：纯数据整形函数（目录读取、配置校验/导入/导出、JSON 解析、事件增量读取、磁盘信息），不依赖 WPF、不启动子进程。
- GUI 进程始终以**当前普通用户权限**运行；需要管理员权限的操作沿用 CLI 既有的同账户一次 UAC 工作进程与 nonce 校验，GUI 本身不常驻提权。
- 子进程输出编码在包装命令中固定为 UTF-8，GUI 读取重定向文件时也显式使用 UTF-8，避免中文系统代码页（GBK）破坏中文路径与 JSON。
- GUI 不写后台服务、计划任务、自启动项，不上传遥测数据。

## 六个标签页

### 1. Overview（概览）
品牌定位说明与 `doctor -Json` 环境检查结果（检查项、PASS/WARN 状态、说明）。右上角 `Environment ready 环境就绪` 表示核心环境检查通过（允许存在非阻断 WARN）。窗口渲染后自动执行一次检查；检查期间状态栏会提示正在检查。

![概览](https://github.com/styayur/whinset/blob/main/docs/assets/gui-overview.png)

### 2. Select（选择）
- 软件列表来自 `config/packages.json`（Schema 2，当前共 34 项），GUI **只能勾选目录内软件**，不接受任意包名输入。
- 启动默认勾选六项：`Notepad3`、`SevenZip`、`Git`、`GitHubCLI`、`fnm`、`uv`。
- `Default selection 默认选择（6）` 恢复默认六项；`Clear 清空` 清空选择。
- `Search 搜索` 按 `Name` 或 `Key` 大小写不敏感过滤（匹配索引 `>= 0` 即命中）。
- 右上角计数同时显示已选总数与当前可见行数，例如 `Selected 已选 6 / 34 (showing 34)`。搜索过滤不会丢失已勾选状态。
- 状态列在生成计划后回填检测状态（如 `Installed`、`Missing`）。

![选择](https://github.com/styayur/whinset/blob/main/docs/assets/gui-select.png)

### 3. Review（审阅）
点击 `Generate plan 生成计划` 调用 `plan -Package <逗号分隔键> -Json`：
- 显示 `Plan hash`、`Catalog` 版本、是否需要提权（`Elevation required`）以及 `Selected / Missing / Already installed / Unknown` 计数。
- 表格列出每一项操作的计划动作、当前状态、版本（安装包版本优先取操作 `Version`，为空时回退到 `Observation.Version`）与计划安装位置（如 `D:\apps\Git`）。
- `Blockers` 或 `Warnings` 显示在下方红字区域。存在 Blockers 时 `Start` 保持禁用。
- 计划同步生成，执行期间界面短暂等待（按钮在完成后恢复可用）。

![审阅](https://github.com/styayur/whinset/blob/main/docs/assets/gui-review.png)

### 4. Storage（存储）
显示当前计划（未生成计划前为初始摘要）的 `Layout`（如 `SplitRoots`）与 10 个角色根目录路径，以及本机固定磁盘列表（盘符、文件系统、容量 GB、剩余 GB、剩余百分比）。`Refresh 刷新` 重新读取磁盘信息。

**alpha.1 中存储页为只读展示**：GUI 内不能直接修改 `Storage.Layout` 或卷绑定路径；如需调整布局请先修改 `settings.json`（见 [configuration.md](configuration.md)）后重新导入或重启 GUI。GUI 不做“盘符不存在就静默退回 C 盘”的替换。

### 5. Settings（设置）
显示当前 `settings.json` 路径与格式化内容（路径解析顺序：`WHINSET_STORAGE_CONFIG` → `WHINSET_STATE_ROOT\settings.json` → `WHINSET_DATA_ROOT\whinset\settings.json` → `%LOCALAPPDATA%\Whinset\v2\settings.json`）。

- `Import 导入配置`：
  1. 先以纯 JSON 解析并校验，**从不执行配置文件**（即便字符串字段内含有 PowerShell 语法也只作为惰性字符串原样复制）。
  2. 校验规则：`SchemaVersion` 必须为 `1`；`Selection.Packages` 为非空数组且每项为非空白字符串、不含控制字符；若提供 `Storage`，`Layout` 只能是 `SplitRoots` 或 `LegacyDataRoot`，`Roots` 必须存在且各角色值为非空白字符串；若提供 `ArtifactSources`，每项必须是含非空白 `Path` 的对象。
  3. 校验失败弹出错误原因且不改动现有配置；校验通过后弹出确认对话框。
  4. 目标已存在时先复制备份为 `<settings路径>.pre-gui-import`，再做字节级复制覆盖。
- `Export 导出配置`：校验当前配置后写出 UTF-8（无 BOM）文件，目标文件名必须为 `settings.json`（选择其他文件名会被拒绝并提示原因）。
- 底部状态栏 `Settings file 打开配置` 用系统默认程序打开现有配置文件（仅查看/编辑文本，不执行）。导入后请回到 Review 重新生成计划。

### 6. Run（执行）
- `Start 开始执行` 的启用条件全部满足才可点击：已生成计划、无 Blockers、当前勾选集合与审阅时的集合完全一致、无正在运行的任务。**审阅后若修改勾选，必须先重新生成计划**，GUI 不会悄悄执行与审阅不同的软件集合（`apply` 仍以 `-Package <审阅时的集合>` 调用）。
- 执行时 GUI 在 `%TEMP%\Whinset-Gui\gui-<时间戳>-<随机>\` 下启动隐藏子进程 `apply -Package <审阅集合> -Json -EventsPath <目录>\events.jsonl`，stdout/stderr 分别写入 `stdout.txt` 与 `stderr.txt`。
- GUI 每 500 ms 增量读取 `events.jsonl`（跳过空行与暂未完成/格式错误的行），按到达顺序显示事件；列表最多保留 600 行防止长时间运行占用无限内存。
- 子进程退出后，从 JSON 结果解析 `Contract.Items` 填入上方结果表，分别显示 `State`（契约十状态，如 `Verified`、`InstalledUnverified`、`InstallFailed`）、实际 `Location` 与 `FailureReason`，并在状态栏显示最终退出码与状态。**安装器退出码为 0 不等于已验证通过**，未通过验证的项会显示为 `InstalledUnverified`。
- `Cancel run 取消运行` 调用 `whinset.ps1 cancel -Json` 写入协作式取消标记 `cancellation.json`。**不强制结束正在运行的安装器进程**；运行在下一个调度检查点停止并以退出码 3（`Canceled`）结束。重复点击幂等（返回 `AlreadyRequested=true`）。
- 直接关闭窗口不会强杀正在运行的 CLI 子进程；如需取消请先点击 `Cancel run`。

## 实机截图与测试证据

- 截图目录：仓库 `docs/assets/gui-overview.png`、`gui-select.png`、`gui-review.png`、`gui-storage.png`、`gui-settings.png`（真实 Windows 11 窗口 2000×1360 截取，未使用设计稿冒充）。
- 自动化测试：`tests/Run-GuiTests.ps1`（21 项，覆盖脚本解析、模型隔离、XAML 无内联事件与控件完整性、目录 Schema 校验、配置导入导出安全与格式、JSON/契约/事件模型映射、增量事件读取、磁盘报告、真实 CLI 与 GUI 模型一致性）。已接入 `test.yml`（PS 5.1 与 PS 7）和 `release.yml`。
- 实机验收矩阵与未运行项见 `docs/acceptance/windows-v3.0.0-alpha.1.json` 与 [验证记录](../VALIDATION.md)。

## alpha.1 已知限制

1. 存储页为只读展示，不能在 GUI 内修改存储布局或卷绑定。
2. `doctor` 与 `plan` 在 UI 线程同步执行（生成计划约数十秒，取决于 WinGet 查询），期间窗口短暂繁忙，状态栏有提示；执行阶段（`apply`）为后台进程 + 事件流轮询，界面保持可响应。
3. 选择页按 `Name` / `Key` 搜索，暂不提供分组下拉筛选或已安装/待安装过滤按钮；`Status` 状态在生成计划后回填。
4. 未实现 GUI 内恢复向导（`recover`）与 Foundation/Genesis 材料页；相关操作仍使用 CLI 或 `Run.bat`。
5. GUI 内真实安装（`apply`）、真实同账户 UAC 弹窗接受/拒绝、干净 Windows 11 上的端到端安装与重启续跑在 alpha.1 验收矩阵中标记为 **NOT RUN**（预发布如实披露，见验收矩阵）。
