# Whinset 3.0.0-beta.1 验证记录（Prerelease — Orchestration）

本版是 3.0 路线的第三个公开预发布，基于 `v2.6.0`（稳定 Latest）与 `v3.0.0-alpha.1`（原生 WPF GUI）推进四阶段工作流、安装可靠性审计修复、安全加固与 Agent 自动化契约。既有 CLI、`Run.bat`、计划 schema 3、状态 schema 1、执行契约 `ContractVersion 1` 与事件协议 `EventProtocolVersion 1` 保持不变。稳定版验证记录见 [v2.6.0 标签](https://github.com/styayur/whinset/blob/v2.6.0/VALIDATION.md)。

## 源码、版本与权限边界检查

- 版本常量 `WhinsetVersion = 3.0.0-beta.1`；模块清单 `ModuleVersion = '3.0.0'`（`System.Version` 不带预发布后缀，与 beta.1 去后缀主版本一致）；软件目录 `CatalogVersion` 与 Foundation `Version` 同步为 `3.0.0-beta.1`。
- GUI 权限与隔离：`ui/Whinset.Gui.ps1` 不 `Import-Module` Whinset 模块，仅以当前普通用户权限调用 `whinset.ps1` 子进程；XAML 无 `Click=`/`x:Class` 等后置钩子；命名互斥体 `Whinset.Gui.SingleInstance` 防多开。
- 审阅-执行绑定：审阅后勾选变化立即禁用 `Start`；计划存在 Blockers 禁止进入执行；Result 页 `Recover inspect` 严格只读（不传 `-Retry`）；无契约结果时 `Export result` 拒绝且不写文件。
- 配置与预设：导入仅做字段/Schema 校验和字节复制（先备份 `.pre-gui-import`），从不执行配置文本；`Export preset` 只写纯数据 JSON 且 GUI 从不自动执行。`config/settings.schema.json` 限制顶层与 Selection 字段（`additionalProperties: false`）。
- 提权链：UAC nonce 32 位小写十六进制、`-30 < age <= 600` 秒窗口、原子消费标记；Worker 在 `Import-Module` 前按 `-ManifestSha256` 校验冻结快照清单、逐文件哈希、无多余文件与重解析点。
- 脱敏与路径：日志/事件/结果字段中凭据模式与敏感键值替换为 `[REDACTED]`（`Start-Transcript` 原始主机直出不受该正则钩子覆盖，见 `docs/security-model.md`）；`-EventsPath` 叶子名区分大小写精确为 `events.jsonl` 且非重解析点；`Resolve-WhinsetDataRoot` 拒绝首尾空白组件。
- 引导脚本 URL 钉住：`Get-WhinsetBootstrapManifest` 仅接受精确基址 `.../releases/download/<ver>/Whinset-<ver>` 加可选安全后缀与 `.zip`，拒绝查询串、外部域名与非法后缀；`-AssetSuffix '-windows'` 生成的 `beatwin.txt` 指向 `Whinset-v3.0.0-beta.1-windows.zip`。

## 本次实跑检查（2026-12-25，Windows 11 10.0.26300 本机，双引擎均退出码 0）

| 套件 | Windows PowerShell 5.1 | PowerShell 7.7.0 |
| --- | --- | --- |
| `tests/Run-Tests.ps1` | 30 通过 / 0 失败 | 30 通过 / 0 失败 |
| `tests/Run-WhinsetTests.ps1` | 29 通过 / 0 失败 / 0 跳过 | 29 通过 / 0 失败 / 0 跳过 |
| `tests/Run-ContractTests.ps1` | 15 通过 / 0 失败 / 0 跳过 | 15 通过 / 0 失败 / 0 跳过 |
| `tests/Run-HardeningTests.ps1` | 27 通过 / 0 失败 / 0 未运行 | 27 通过 / 0 失败 / 0 未运行 |
| `tests/Run-ShellTests.ps1` | 13 通过 / 0 失败 | 13 通过 / 0 失败 |
| `tests/Run-GuiTests.ps1` | 26 通过 / 0 失败 / 0 跳过 | 26 通过 / 0 失败 / 0 跳过 |
| `tests/Run-GenesisSecurityTests.ps1` | 20 项检查通过 / 0 失败 | 20 项检查通过 / 0 失败 |
| `tests/Run-ExecutionRegressionTests.ps1` | 18 通过 / 0 失败 | 18 通过 / 0 失败 |
| `tests/Run-PackageRulesTests.ps1` | 14 通过 / 0 失败 | 14 通过 / 0 失败 |
| `tests/Run-GenesisStorageTests.ps1` | 42 通过 / 0 失败 | 42 通过 / 0 失败 |
| `tests/Run-BetaSecurityTests.ps1` | 23 通过 / 0 失败 | 23 通过 / 0 失败 |
| `tests/Run-BetaReliabilityTests.ps1` | 16 通过 / 0 失败 | 16 通过 / 0 失败 |

- 机器可读记录：`docs/acceptance/evidence/3.0.0-beta.1/test-results.json`。Bootstrap 资产后缀补丁合入后，`Run-WhinsetTests.ps1`（29/29）与 `Run-BetaReliabilityTests.ps1`（16/16）均已复跑确认；GUI 状态过滤修复后 `Run-GuiTests.ps1` 双引擎复跑 26/26。
- 静态与元数据门禁：PSScriptAnalyzer **1.25.0** `-Severity Error` **0 发现**；PowerShell 解析错误 0；软件目录依赖环 0；`version -Json` 退出码 0；`doctor -Json` 退出码 0。
- `tests/Run-DisposablePackageTest.ps1` 要求 GitHub-hosted 一次性运行器环境（`GITHUB_ACTIONS=true` 且 `RUNNER_ENVIRONMENT=github-hosted`），本地未运行，由 CI `disposable-integration.yml` 执行。

## 实机 GUI 观察（已脱敏，未点击 Start）

详见 `docs/acceptance/evidence/3.0.0-beta.1/live-gui-beta.md`：

- 默认六项（34 项目录），计划前筛选 Default 6 / Installed 0 / NotInstalled 34；无匹配搜索显示空状态提示。
- 真实 `Generate plan` 成功：`PlanHash 3126140697785f3700e6ceef5b21a3c477fb8f008ecc82eb15746282cf704164`，Catalog `3.0.0-beta.1`，`Elevation required=False`，Selected 6 / Missing 0 / Already installed 6，10 项操作，位置在非 C 盘；警告区显示 PendingRestart 与 PS5.1 兼容提示。
- 实机发现并修复 `config-fnm`/`config-uv` 覆盖包状态缺陷后，`Installed` 筛选显示 6、`NotInstalled` 显示 28。
- 审阅后修改勾选将 `Start` 由可用切为禁用（恢复勾选后恢复）；Result 页初始横幅为未运行；`Export result` 无结果时拒绝导出且未创建文件（状态栏显示拒绝原因）；`Recover inspect` 只读 `recover -Json` 退出码 0。
- 实机截图位于 `docs/assets/gui-beta-*.png` 与刷新后的 `gui-overview.png`、`gui-storage.png`、`gui-settings.png`（2240×1480 物理像素）。

## 发布可复现性与资产完整性

`release.yml` 在标签发布前于 Windows 运行器上以 `-Version v3.0.0-beta.1 -AssetSuffix '-windows' -WriteBootstrap -VerifyBootstrap` 连续构建两次并要求 `ArchiveSha256` 完全一致；发布的 4 个资产为 `Whinset-v3.0.0-beta.1-windows.zip`、`beatwin.txt`、`SHA256SUMS.txt`、`acceptance-matrix.json`，并设 `draft: false`、`prerelease: true`、`make_latest: false`，绝不覆盖 `v2.6.0` 的 Latest 指针。

## Windows 实机验收状态（诚实边界，NOT RUN）

完整矩阵见 `docs/acceptance/windows-v3.0.0-beta.1.json`（本预发布 `StableEligible=false`）。以下项目保持 **NOT RUN**，不将缺失证据记为 PASS：

- 从 GUI 点击 `Start` 发起真实软件安装（`apply` 实际下载安装）。
- 通过 GUI 触发的真实同账户 UAC 弹窗授权/拒绝点击流程。
- 干净无开发环境 Windows 11 机器上的端到端首次部署。
- GUI 导入配置或预设后的真实安装生效端到端验收。
- 真实 3010 重启续跑、安装中途断网恢复与安装器中断恢复。
- Authenticode 代码签名（本预发布脚本与 ZIP 未签名，Windows 可能提示 SmartScreen/执行策略警告）。

其他已知 beta.1 限制：Storage 页仍为只读；`doctor`/`plan` 在 UI 线程同步执行（计划生成数十秒内窗口短暂繁忙）；无跨版本计划重放（alpha.1 计划不可在 beta.1 `recover`）。安装可靠性的 9 项剩余限制见 `docs/install-reliability.md`。

<!-- Native auto-merge validation, 2026-12-18. -->
