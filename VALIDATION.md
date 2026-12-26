# Topology · v3.1.0-beta.1

[双引擎、真实临时目录、WPF 与官网验证](docs/acceptance/evidence/3.1.0-beta.1/verification.md) · [验收矩阵](docs/acceptance/windows-v3.1.0-beta.1.json)

本次为未签名 Beta，StableEligible=false。真实软件部署、UAC 等延期项仍见 #44。以下保留此前版本的历史记录。

# Habitation · v3.0.0-rc.1

[双引擎回归与原生窗口验证](docs/acceptance/evidence/3.0.0-rc.1/verification.md) · [验收矩阵](docs/acceptance/windows-v3.0.0-rc.1.json) · [延期项 #44](https://github.com/styayur/whinset/issues/44)

重新开启 3.x 开发。仅候选预发布，StableEligible=false。下文保留原周期的历史记录。

# Whinset 3.0.0-beta.2 验证记录（Prerelease — Consolidation）

> **3.0 开发周期收口（2026-12-26）**：`v3.0.0-beta.2` 是 3.0 路线**最后一个公开预发布**；稳定推荐版本仍为 `v2.6.0`（Latest），本项目进入低频维护阶段，不再规划新预发布或短期功能版本。收口提交在本机 Windows 11（10.0.26300）对全部 12 个测试套件在 Windows PowerShell 5.1 与 PowerShell 7 双引擎复跑通过（结果见 [3.0 周期收口复核](#30-周期收口复核2026-12-26)）；验收矩阵中 8 项 NOT RUN 实机验收（W1–W8）归并至长期维护 Issue [#44](https://github.com/styayur/whinset/issues/44)，本文件下方各节继续作为 beta.2 发行时的完整验证证据保留。

本版是 3.0 路线的第四个公开预发布，基于 `v2.6.0`（稳定 Latest）与 `v3.0.0-beta.1`（Orchestration）完成 GUI 整合巩固：全部 CLI 调用改为后台子进程异步引擎、Storage 页升级为可编辑并安全保存、新增独立恢复页，并定向整改 beta.1 安装可靠性剩余限制。既有 CLI、`Run.bat`、计划 schema 3、状态 schema 1、执行契约 `ContractVersion 1` 与事件协议 `EventProtocolVersion 1` 保持不变；新增 `whinset storage` 只读/写入动词沿用同一 JSON 信封约定。稳定版验证记录见 [v2.6.0 标签](https://github.com/styayur/whinset/blob/v2.6.0/VALIDATION.md)，上一预发布记录见 [v3.0.0-beta.1 标签](https://github.com/styayur/whinset/blob/v3.0.0-beta.1/VALIDATION.md)。

## 源码、版本与权限边界检查

- 版本常量 `WhinsetVersion = 3.0.0-beta.2`；模块清单 `ModuleVersion = '3.0.0'`（`System.Version` 不带预发布后缀）；软件目录 `CatalogVersion`、Foundation `Version` 与两处下载 UserAgent 同步为 `3.0.0-beta.2`。
- GUI 权限与隔离（与 beta.1 相同）：`ui/Whinset.Gui.ps1` 不 `Import-Module` Whinset 模块，仅以当前普通用户权限调用 `whinset.ps1` 子进程；XAML 无 `Click=`/`x:Class` 后置钩子；命名互斥体防多开。beta.2 起所有动词（doctor/plan/status/cancel/recover/storage 四类）经 `Start-WhinsetGuiOperation` 后台引擎执行：按类去重、按类超时、陈旧结果丢弃；**超时路径无条件走 `Complete-WhinsetGuiOperation` 完成清理**（子进程即使拒绝终止，按钮恢复、临时目录删除与结果回调仍必定发生，绝不静默丢弃），由 `Run-GuiTests` 静态契约断言锁定。
- 存储编辑安全：GUI 草稿与 `plan`/`apply` 使用同源路径形状与实时 `MSFT_Volume` 卷身份校验；不存在卷直接拒绝，**绝不静默回退 C 盘**；`Save` 需确认对话框，仅替换生效文件 `Storage` 段（`Selection`/`ArtifactSources` 从生效文件重读，陈旧草稿无法覆盖已保存选择），原子写入保留 `.bak`；旧 `LegacyDataRoot` 布局只读展示；保存后当前计划自动作废。
- 恢复页门控：`Re-detect` 严格只读（`recover -Json`，不传 `-Retry`）；`Retry safe recovery` 仅在存在可恢复运行且无进行中任务时启用，弹确认后经与 `apply` 相同的后台运行 + 事件流通道执行；跨版本计划不兼容给出重新 `plan` 指引，不自动迁移或降级重放。
- 审阅-执行绑定不变：计划作废或勾选变化即禁用 `Start`；Blockers 禁止进入执行；无契约结果时拒绝导出。
- 提权链不变：UAC nonce 32 位小写十六进制、`-30 < age <= 600` 秒窗口、原子消费标记；Worker 按 `-ManifestSha256` 校验冻结快照清单。beta.2 补充：`apply` 在 UAC 被拒绝/提权通道失败时无条件向 `events.jsonl` 追加 `elevation.denied` / `elevation.failed`。
- 脱敏收口：旧引擎新增 `Protect-SetupNewPCLogText`，`Invoke-Winget` 回显前脱敏，`Stop-Transcript` 后对 transcript 文件执行 UTF-8/UTF-16 识别的原地脱敏重写（重写失败仅告警不中断；重写期间的残留窗口见 `docs/security-model.md` 边界说明）。
- 可靠性整改：官方下载逐跳手动跟随重定向（每跳 HTTPS 且在批准主机白名单、≤10 跳）；`Content-Range` 边界核对不符即删 `.partial` 与边车；成功路径清理 `.meta.json` 残留；PATH/环境变量按注册表原始值往返（保留 `%VAR%` 与 `REG_EXPAND_SZ`，超 32767 字符拒绝）；卷身份缓存命中时重读实时卷 ID 防热插拔换盘误判。
- 引导脚本 URL 钉住：`Get-WhinsetBootstrapManifest` 仅接受精确基址加可选安全后缀；`-AssetSuffix '-windows'` 生成的 `beatwin.txt` 指向 `Whinset-v3.0.0-beta.2-windows.zip`。

## 本次实跑检查（2026-12-25，Windows 11 10.0.26300 本机，双引擎均退出码 0）

| 套件 | Windows PowerShell 5.1 | PowerShell 7.7.0 |
| --- | --- | --- |
| `tests/Run-Tests.ps1` | 30 通过 / 0 失败 | 30 通过 / 0 失败 |
| `tests/Run-WhinsetTests.ps1` | 29 通过 / 0 失败 / 0 跳过 | 29 通过 / 0 失败 / 0 跳过 |
| `tests/Run-ContractTests.ps1` | 15 通过 / 0 失败 / 0 跳过 | 15 通过 / 0 失败 / 0 跳过 |
| `tests/Run-HardeningTests.ps1` | 27 通过 / 0 失败 / 0 未运行 | 27 通过 / 0 失败 / 0 未运行 |
| `tests/Run-ShellTests.ps1` | 13 通过 / 0 失败 | 13 通过 / 0 失败 |
| `tests/Run-GuiTests.ps1` | 33 通过 / 0 失败 / 0 跳过 | 33 通过 / 0 失败 / 0 跳过 |
| `tests/Run-GenesisSecurityTests.ps1` | 20 项检查通过 / 0 失败 | 20 项检查通过 / 0 失败 |
| `tests/Run-ExecutionRegressionTests.ps1` | 18 通过 / 0 失败 | 18 通过 / 0 失败 |
| `tests/Run-PackageRulesTests.ps1` | 14 通过 / 0 失败 | 14 通过 / 0 失败 |
| `tests/Run-GenesisStorageTests.ps1` | 42 通过 / 0 失败 | 42 通过 / 0 失败 |
| `tests/Run-BetaSecurityTests.ps1` | 23 通过 / 0 失败 | 23 通过 / 0 失败 |
| `tests/Run-BetaReliabilityTests.ps1` | 18 通过 / 0 失败 | 18 通过 / 0 失败 |

- 机器可读记录：`docs/acceptance/evidence/3.0.0-beta.2/test-results.json`。Gui 套件自 beta.1 的 26 项增至 33 项（新增异步引擎结构与"超时必完成"断言、storage 动词端到端、恢复报告模型）；BetaReliability 自 16 项增至 18 项（transcript 脱敏规则集、原始环境项往返与超长拒绝）。
- 静态与元数据门禁：PSScriptAnalyzer **1.25.0** `-Severity Error` **0 发现**；PowerShell 解析错误 0；软件目录依赖环 0；`version -Json` 与 `doctor -Json` 退出码 0。
- `tests/Run-DisposablePackageTest.ps1` 要求 GitHub-hosted 一次性运行器环境，本地未运行，由 CI `disposable-integration.yml` 执行。

## 实机 GUI 观察（已脱敏，未点击 Start，沙箱存储目标）

详见 `docs/acceptance/evidence/3.0.0-beta.2/live-gui-beta.md`（规范会话 19/19 步通过）：

- 窗口秒开且全程响应：`Ready 就绪 (startup 4520 ms; checks run in background)`，doctor/plan/recover/storage 均在后台子进程完成。
- Storage 页真实编辑闭环：草稿指向不存在卷 `Q:` 时被实时 `MSFT_Volume` 查询拒绝（无 C 盘回退）；`Discard` 回退基线；合法草稿校验通过后 `Save` 弹确认框（WPF 原生 `#32770`，经 Win32 `BM_CLICK` 真实点击"是"），沙箱设置文件原子写入并保留 `.bak`。
- 保存即作废：`Plan invalidated 计划已作废: Storage settings saved`，`StartBtn.IsEnabled = False`，须重新审阅。
- 后台真实计划生成：`PlanHash fa9fa9c016a41e84ea484066edb86d52f1ab14322418ce5d3ac293083abdb09b`，Catalog `3.0.0-beta.2`，Selected 6 / Missing 0 / Already installed 6。
- Recovery 页只读重测显示本机真实挂起重启横幅（Reboot required），未点击重试、未重启宿主机。
- 宿主机日常生效 `settings.json` SHA-256 前后一致（逐哈希证明未被 GUI 改动）。
- 实机截图位于 `docs/assets/gui-beta2-*.png`（7 张，2240×1480 物理像素）。

## 发布可复现性与资产完整性

`release.yml` 在标签发布前于 Windows 运行器上以 `-Version v3.0.0-beta.2 -AssetSuffix '-windows' -WriteBootstrap -VerifyBootstrap` 连续构建两次并要求 `ArchiveSha256` 完全一致；发布的 4 个资产为 `Whinset-v3.0.0-beta.2-windows.zip`、`beatwin.txt`、`SHA256SUMS.txt`、`acceptance-matrix.json`，并设 `draft: false`、`prerelease: true`、`make_latest: false`，绝不覆盖 `v2.6.0` 的 Latest 指针。

## Windows 实机验收状态（诚实边界，NOT RUN）

完整矩阵见 `docs/acceptance/windows-v3.0.0-beta.2.json`（本预发布 `StableEligible=false`）。以下项目保持 **NOT RUN**，不将缺失证据记为 PASS：

- 从 GUI 点击 `Start` 发起真实软件下载与安装（`apply` 实际执行）。
- 通过 GUI 触发的真实同账户 UAC 授权/拒绝弹窗点击（含 beta.2 新增 `elevation.denied` 无条件事件的端到端链路）。
- 干净无开发环境 Windows 11 机器上的端到端首次部署。
- 把 GUI 保存的存储设置应用到日常生效配置（本轮仅验证沙箱 `WHINSET_STORAGE_CONFIG` 目标）。
- 真实 3010 重启续跑、断网恢复与安装器中断恢复（宿主机存在挂起重启，未执行）。
- Authenticode 代码签名（脚本与 ZIP 未签名）。
- 物理卷热插拔/换盘后的实时重验。
- 逐跳重定向拒绝与 `Content-Range` 边界拒绝的可复现网络测试（不为测试在生产代码开注入缝；最终文件仍由固定 SHA-256 兜底）。

其他已知限制：beta.1/alpha.1 保存的计划不能在 beta.2 重放（版本门，需重新 `plan`）；瞬时状态文本可被后续后台读取覆盖（持久证据以计划状态与落盘文件为准）。安装可靠性剩余限制见 `docs/install-reliability.md`。

## 3.0 周期收口复核（2026-12-26）

3.0 开发周期于 2026-12-26 收口：`v3.0.0-beta.2` 确认为本周期最后一个公开预发布，不再新增预发布或短期功能版本；稳定推荐版本保持 `v2.6.0`（Latest 指针不变）。收口变更仅涉及文档与清理（README 双语、本文件、`CHANGELOG.md`、`index.html`、`START-HERE.zh-CN.txt` 版本引用修正、`release-staging/` 构建残留删除），不改动任何 `src/`、`ui/`、`config/`、`scripts/` 或测试代码；8 项 NOT RUN 实机验收（W1–W8）归并至长期维护 Issue #44。

收口提交在本机 Windows 11（10.0.26300）对全部 12 个测试套件在双引擎复跑，均退出码 0，与 beta.2 发行记录逐项一致：

| 套件 | Windows PowerShell 5.1 | PowerShell 7.7.0 |
| --- | --- | --- |
| `tests/Run-Tests.ps1` | 30 通过 / 0 失败 | 30 通过 / 0 失败 |
| `tests/Run-WhinsetTests.ps1` | 29 通过 / 0 失败 / 0 跳过 | 29 通过 / 0 失败 / 0 跳过 |
| `tests/Run-ContractTests.ps1` | 15 通过 / 0 失败 / 0 跳过 | 15 通过 / 0 失败 / 0 跳过 |
| `tests/Run-HardeningTests.ps1` | 27 通过 / 0 失败 / 0 未运行 | 27 通过 / 0 失败 / 0 未运行 |
| `tests/Run-ShellTests.ps1` | 13 通过 / 0 失败 | 13 通过 / 0 失败 |
| `tests/Run-GuiTests.ps1` | 33 通过 / 0 失败 / 0 跳过 | 33 通过 / 0 失败 / 0 跳过 |
| `tests/Run-GenesisSecurityTests.ps1` | 20 项检查通过 / 退出码 0 | 20 项检查通过 / 退出码 0 |
| `tests/Run-ExecutionRegressionTests.ps1` | 18 通过 / 0 失败 | 18 通过 / 0 失败 |
| `tests/Run-PackageRulesTests.ps1` | 14 通过 / 0 失败 | 14 通过 / 0 失败 |
| `tests/Run-GenesisStorageTests.ps1` | 42 通过 / 0 失败 | 42 通过 / 0 失败 |
| `tests/Run-BetaSecurityTests.ps1` | 23 通过 / 0 失败 | 23 通过 / 0 失败 |
| `tests/Run-BetaReliabilityTests.ps1` | 18 通过 / 0 失败 | 18 通过 / 0 失败 |

`Run-DisposablePackageTest.ps1` 本地不运行，由 CI `disposable-integration.yml` 验证。实机 NOT RUN 项不因收口而改变状态。

<!-- Native auto-merge validation, 2026-12-18. -->
