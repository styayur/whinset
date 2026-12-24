# Whinset 3.0.0-alpha.1 验证记录（Prerelease — Manifestation）

本版是 3.0 路线的第一个公开预发布，基于 `v2.6.0`（稳定 Latest）新增原生 WPF 图形界面（`Whinset-GUI.cmd`、`ui/Whinset.Gui.ps1`、`ui/Whinset.Gui.Model.ps1`、`ui/Whinset.Gui.xaml`），保持既有 CLI、`Run.bat`、计划 schema 3、状态 schema 1、执行契约 `ContractVersion 1` 与事件协议 `EventProtocolVersion 1` 不变。稳定版 `2.6.0` 的验证记录见 [v2.6.0 标签](https://github.com/styayur/whinset/blob/v2.6.0/VALIDATION.md)。

## 源码与架构边界检查

- 版本常量 `WhinsetVersion = 3.0.0-alpha.1`；模块清单 `ModuleVersion = '3.0.0'`（PowerShell 模块 `ModuleVersion` 为 `System.Version`，不能带预发布后缀，CI 已断言其等于版本号 `-` 前段）；软件目录 `CatalogVersion`、Foundation `Version`、User-Agent 同步为 `3.0.0-alpha.1`。
- 分层与权限：`ui/Whinset.Gui.ps1` 不 `Import-Module` Whinset 模块，只通过普通权限子进程调用 `whinset.ps1`；UAC 沿用同账户一次 UAC 与 nonce 模型。模型文件不含 WPF 依赖或子进程调用。
- XAML 不含 `Click=`、`TextChanged=`、`MouseDoubleClick=`、`x:Class` 等代码后置钩子，可由 `XamlReader::Load` 在无代码后置文件下加载；视图引用的 25 个命名控件全部存在。
- 单实例互斥 `Whinset.Gui.SingleInstance`；审阅后的选择一旦变化即禁用 `Start` 直至重新生成计划；有 Blockers 时禁止启动。
- 配置导入只做 Schema 校验与字节复制，绝不执行文件内容；覆盖前自动备份 `<settings路径>.pre-gui-import`。导出强制文件名 `settings.json` 且 UTF-8 无 BOM。
- 子进程 stdout 通过包装命令固定 UTF-8 输出并按 UTF-8 读取文件，避免中文 Windows 默认 GBK 解码造成 JSON 字符串损坏。

## 本次可执行检查（2026-12-25，真实 Windows 11 10.0.26300 开发机）

| 套件 | Windows PowerShell 5.1 | PowerShell 7.7.0 |
| --- | --- | --- |
| `tests/Run-Tests.ps1` | 30 通过 / 0 失败 | 30 通过 / 0 失败 |
| `tests/Run-WhinsetTests.ps1` | 29 通过 / 0 失败 / 0 跳过 | 29 通过 / 0 失败 / 0 跳过 |
| `tests/Run-ContractTests.ps1` | 15 通过 / 0 失败 / 0 跳过 | 15 通过 / 0 失败 / 0 跳过 |
| `tests/Run-HardeningTests.ps1` | 27 通过 / 0 失败 / 0 未运行 | 27 通过 / 0 失败 / 0 未运行 |
| `tests/Run-ShellTests.ps1` | 13 通过 / 0 失败 | 13 通过 / 0 失败 |
| `tests/Run-GuiTests.ps1` | 21 通过 / 0 失败 / 0 跳过 | 21 通过 / 0 失败 / 0 跳过 |

以上全部套件在本地以退出码 0 实跑通过（机器可读记录：`docs/acceptance/evidence/3.0.0-alpha.1/test-results.json`）。`Run-GuiTests.ps1` 在最终视图勾选同步调整后再次于双引擎复跑通过（21/21）。CI `test.yml` 的 `windows-powershell` 与 `powershell-core` 均执行 GUI 测试，`release.yml` 在标签发布前于 PS 5.1 与 PS 7 再次执行全部六套测试并做两次构建可复现性比对。

## 实机 GUI 观察（已脱敏）

- 启动、概览 11 项检查、默认六项、搜索 `Git`（3 行）过滤与清空后选择保持（已选 6 不变）均通过 UIAutomation 实测。
- `Review` 生成真实计划：Plan hash `1d9d0826e908b684f7cafebf19b6cba877063114c62c34e2d05c6c2156fc90dd`，Catalog `3.0.0-alpha.1`，Selected 6 / Already installed 6，10 项操作，安装位置正确显示于 `D:\apps\...`。
- 勾选一行后已选计数由 6 变 7，`Run` 页 `StartBtn.IsEnabled` 由 `True` 变 `False`（验证审阅门禁）；未点击 `Start` 发起真实安装。
- 真实窗口截图 5 张见 `docs/assets/gui-*.png`；观察详情见 `docs/acceptance/evidence/3.0.0-alpha.1/live-gui.md`。

## Windows 实机验收状态与诚实边界

以下项目保持 **NOT RUN**（完整矩阵见 `docs/acceptance/windows-v3.0.0-alpha.1.json`）：

- 从 GUI 发起真实软件安装（`apply` 实际下载安装新软件）及干净 Windows 11 上的端到端 GUI 安装。
- 由 GUI 触发的真实同账户 UAC 授权/拒绝弹窗流程。
- GUI 导入配置后的真实安装生效、重启续跑、安装器中断恢复。
- 代码签名（本预发布未签名，Windows 可能提示 SmartScreen/执行策略警告；脚本内容公开可审阅）。

其他已知 alpha.1 限制：Storage 页为只读展示；`doctor`/`plan` 在 UI 线程同步运行，计划生成期间界面短暂繁忙；无 GUI 内恢复向导。本预发布 `StableEligible=false`，不得作为稳定 Latest 发布，也不得将上述 `NOT RUN` 项描述为已通过。

<!-- Native auto-merge validation, 2026-12-18. -->
