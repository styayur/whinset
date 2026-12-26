# 变更日志

本文件记录 Whinset 公开仓库的版本演进。格式参考 [Keep a Changelog](https://keepachangelog.com/zh-CN/1.1.0/)，版本号遵循语义化版本思路；`2.x` 开发线以交付 ZIP 与各版本 `VALIDATION.md` 为准。

## [未发布]

## [3.1.0-beta.1] - 2026-12-26（Topology，预发布）

- 新增工作空间蓝图，支持六种用途、按目录编辑、多盘绑定、离线可选介质和只创建目录的显式确认流程。新增 workspace 命令及只读环境快照。
- 设置内新增工作空间目录树。启动原有界面状态刷新计时器，修改勾选或草稿后作废审阅。完整配置显示与存储检查返回的生效目标对齐。
- 双语官网、快速开始和蓝图指南。新增双引擎工作空间安全测试，保留原有发行和 CI 门禁。

## [3.0.0-rc.1] - 2026-12-26（Habitation，候选预发布）

- 重启 3.0 开发。原生 WPF 按系统语言显示中英文界面，设置集中管理概览、恢复、存储和完整配置。
- 软件检测在后台执行，预设可叠加，单独保存和导入选择。审阅自动生成计划，部署前再次检测并比较决策，变化即拒绝执行。支持仅复制统计摘要。
- Stable Latest 保留 v2.6.0，延期验收继续见 #44。

### 历史节点

- **3.0 开发周期收口（2026-12-26）**：3.0 路线以 `v3.0.0-beta.2` 为**最后一个公开预发布**完成收敛；稳定推荐版本仍为 `v2.6.0`（Latest）。项目进入低频维护阶段，不再规划 Alpha/Beta/RC 或短期功能版本。
- 清理过期构建残留（`release-staging/` 目录，含 v2.0.0-rc.2 时代旧 `SECURITY.md` 副本）；修正快速开始文案 `START-HERE.zh-CN.txt` 的过期 beta.1 版本引用。
- README（双语）、项目页 `index.html` 与验证记录同步“3.0 周期收口、低频维护”状态说明。
- 验收矩阵中 8 项 NOT RUN 实机验收（真实安装、UAC 点击、干净机、重启续跑、热插拔换卷、代码签名、网络分支测试）归并至长期维护 Issue [#44](https://github.com/styayur/whinset/issues/44) 集中跟踪。

## [3.0.0-beta.2] - 2026-12-25（Prerelease）

### 新增

- **GUI 全异步操作引擎（Consolidation）**：`doctor`、`plan`、`status`、`recover` 检查与存储四类操作全部改为后台子进程执行（400 ms 调度器轮询），窗口全程响应；同类操作重复提交被去重忽略、按类超时终止子进程并如实显示（即使子进程拒绝终止，操作也必定走完成路径：按钮恢复、临时目录清理、结果回调，绝不静默丢弃）、配置/选择变更后丢弃陈旧结果、按钮忙碌态自动禁用恢复；`tests/Run-GuiTests.ps1` 新增引擎结构断言（视图层禁止同步 CLI 调用路径）。
- **可编辑存储页与 `whinset storage` CLI 动词**：新增 `storage inspect|validate|save|defaults -Json`（帮助主题增至 19 个、Tab 补全与命令白名单同步）；GUI 存储页支持 10 个角色根目录逐项编辑、非系统盘整盘 Re-root、路径形状即时校验、`Validate 校验草稿`（与 plan/apply 同源的实时卷身份规则）、确认后 `Save` 写入生效配置（原子写 + `.bak`，只替换 `Storage` 段，`Selection`/`ArtifactSources` 一律从生效文件重读，陈旧草稿无法覆盖已保存选择）、`Discard` 回退基线与 `Defaults` 载入出厂草稿；`LegacyDataRoot` 旧布局只读展示，绝不静默回退 C 盘，保存后当前计划自动作废。
- **可操作恢复页（第 5 标签）**：`Re-detect 重新检测` 后台执行只读 `recover -Json`，展示待恢复操作表（Key/状态/失败原因/重启要求）、RunId、`RetryCommand` 与截断原始 JSON；横幅区分 需要重启 / N 个待恢复 / 无需恢复 三种真实状态；`Retry safe recovery` 仅在确认存在可恢复运行且无进行中任务时启用，弹确认框后经与 `apply` 相同的后台运行 + 事件流通道执行 `recover -Retry`；跨版本计划不兼容给出重新 `plan` 指引，不做自动迁移或降级重放。`recover -Retry -Json` 信封补充 `Contract` 与 `Error` 字段，与 `apply` 结果同构。
- **界面精修（P2）**：主操作按钮统一 `PrimaryBtn`/`WarnBtn` 层级（审阅/执行/保存/安全重试）、关键动作补齐中英工具提示、标签页标题重排为 `1 选择 Select … 5 恢复 Recovery` 与工作流横幅一致、窗口标题更新为 `Whinset — Windows Workspace Provisioning`、Re-root 下拉修复为显示盘符与容量说明（`DisplayMemberPath`）。

### 安装可靠性与安全整改（beta.1 剩余限制定向修复）

- 官方下载重定向改为**逐跳手动跟随**：每跳必须 HTTPS 且在批准主机白名单内、最多 10 跳，非法 `Location` 或越白名单即失败并丢弃部分文件；Foundation 材料抓取新增同规则的 `Invoke-WhinsetFoundationRedirectCheckedGet`（白名单另含 GitHub 资产 CDN）。
- 断点续传 `Content-Range` 边界核对：`end == start + 响应体长度 - 1` 且 `total > end`，不符即删除 `.partial` 与边车元数据并失败；两条下载成功路径均清理 `.meta.json` 边车残留。
- PATH 与环境变量写入改为注册表原始值往返（`DoNotExpandEnvironmentNames`）：保留 `%VAR%` 可展开字面量与 `REG_SZ`/`REG_EXPAND_SZ` 类型，超过 32767 字符直接拒绝且不改注册表；应用于用户 PATH 追加、JAVA_HOME 双作用域合并、`install-cli` 与旧引擎 `SetupNewPC.Core.ps1`。
- 卷身份热插拔防护：`Assert-WhinsetStoragePath` 命中进程内缓存盘符时重读实时 `Get-Volume` 唯一 ID，身份变化即刷新重验、仍不符则报错，不回退 C 盘不做盘符替换。
- 提权拒绝事件补全：`apply` 在 UAC 被拒绝时无条件向运行目录 `events.jsonl` 追加 `elevation.denied`（含原因与提权操作数），提权通道失败追加 `elevation.failed`。
- 原始 transcript 脱敏边界收口：旧引擎新增 `Protect-SetupNewPCLogText`（与 Whinset 侧同规则集），`Invoke-Winget` 回显前脱敏，`Stop-Transcript` 后对 transcript 文件执行 UTF-8/UTF-16 识别的原地脱敏重写。

### 测试与文档

- `tests/Run-GuiTests.ps1` 扩至 **33 项**（五阶段标签、异步引擎结构、存储路径形状/整盘改写/草稿 JSON 规范化、双信封解析、恢复报告与不兼容指引、真实 `storage` 动词端到端含缺失卷拒绝与非法输入退出码 2）；`tests/Run-BetaReliabilityTests.ps1` 扩至 **18 项**（transcript 脱敏、原始环境项往返与超长拒绝）。12 套件在 Windows PowerShell 5.1 与 PowerShell 7 双引擎全部通过。
- 实机 GUI 验收（本机 Windows 11，UIAutomation 驱动，沙盒 `WHINSET_STORAGE_CONFIG` 指针，全程未点击 `Start`、未触发 UAC、未安装软件、真实生效配置逐哈希证明未被改动）：窗口响应、存储草稿拒绝不存在卷、放弃修改、只读恢复检测、后台真实计划生成、合法草稿校验通过、确认保存、保存后计划作废与 `Start` 保持禁用共 19 步（一次连续规范会话全部通过）。
- 文档：更新 `docs/gui.md`（异步引擎/存储编辑/恢复页全量重写）、`docs/cli.md`（`storage` 动词与 `recover -Retry` 契约）、`docs/install-reliability.md`（整改表与剩余限制重排）、`docs/interface-contract.md`、`docs/security-model.md`、README 双语与 `index.html`；新增 `docs/releases/v3.0.0-beta.2.md` 与验收矩阵 `docs/acceptance/windows-v3.0.0-beta.2.json`。
- 版本标识：`WhinsetVersion`、UserAgent×2、`CatalogVersion`、Foundation `Version` 更新为 `3.0.0-beta.2`（模块清单 `ModuleVersion` 保持 `3.0.0`）；稳定版 Latest 仍为 `v2.6.0`，预发布 `StableEligible=false`；GUI 真实安装/UAC 点击/干净机/重启续跑/热插拔换卷等项如实标记 `NOT RUN`。

## [3.0.0-beta.1] - 2026-12-25（Prerelease）

### 新增

- **四阶段图形界面（Orchestration）**：原生 WPF GUI 主流程重组为 **选择 Select → 审阅 Review → 执行 Execute → 结果 Result**，保留 Overview、Storage（只读）、Settings 辅助页；新增 All/Default/Installed/NotInstalled 筛选（筛选与搜索不丢勾选）、无匹配空状态、纯数据 `Export preset`（绝不自动执行）、结果页只读 `recover -Json` 检查与无契约结果时拒绝导出。`Run-GuiTests.ps1` 扩充至 26 项。
- **可复现预设与 JSON Schema**：新增 `config/settings.schema.json`（Draft 2020-12，`additionalProperties: false`）约束 `SchemaVersion`/`Storage`/`Selection`/可选 `ArtifactSources`；文档明确 Schema 结构校验与运行时路径/卷身份校验的关系。
- **Agent 自动化支持**：补齐 `help` 18 个主题（未知主题退出码 2）、`version -Json` / `contract -Json` 自描述、JSONL 13 事件与 10 项状态文档；新增 `docs/agent-automation.md`（PS 5.1 / PS 7 / Git Bash 示例，无需 MCP 服务器）。
- **可靠性、安全与脱敏测试**：新增 `tests/Run-BetaReliabilityTests.ps1`（16 项）与 `tests/Run-BetaSecurityTests.ps1`（23 项），在 PS 5.1 与 PS 7 双引擎运行并纳入发布测试。
- **发布与项目页**：Beta 资产固定为 `Whinset-v3.0.0-beta.1-windows.zip`、`beatwin.txt`、`SHA256SUMS.txt`、`acceptance-matrix.json`（无独立 `.ps1` 资产）；新增极简浅色 `index.html`（Stable `v2.6.0` 与 Beta 分离展示，配真实截图），用于 GitHub Pages 根路径。

### 安装可靠性与安全修复

- 12 领域审计修复：WinGet 启动异常按 `min(10, attempt*3)` 秒退避重试（刷新源后不再重复刷新）、OpenJDK Machine/User 两作用域 PATH 合并去重、Go 版本探测失败判 `Failed`、Microsoft 签名者 CN/O 锚定匹配、winget 版本行首锚定解析、PATH 更新后发送 `WM_SETTINGCHANGE` 广播、数据根路径拒绝首尾空白组件。
- 提权 Worker 在 `Import-Module` 前校验 `-ManifestSha256` 与冻结快照 `engine-manifest.json`（逐文件哈希、无多余文件、无重解析点、防路径遍历）；nonce 32 位十六进制与 `-30 < age <= 600` 秒时间窗、原子消费标记防重放。
- 日志/事件/结果字段凭据脱敏（统一替换字面量 `[REDACTED]`），覆盖 `events.jsonl`、`operations.jsonl`、`Detail`/`Error` 与错误详情区块，并诚实披露未挂钩的 `Start-Transcript` 原始主机输出边界。
- 引导脚本支持资产后缀：`New-WhinsetBootstrapFile` 与 `Build-Release.ps1` 正确生成并验证指向 `Whinset-v3.0.0-beta.1-windows.zip` 的 `beatwin.txt`；`Get-WhinsetBootstrapManifest` 在钉住版本基址的前提下严格校验可选后缀（拒绝查询串、错误域名、尾部多余连字符等）。
- 实机联调修复：仅 `Kind=package` 的操作回填包状态，避免 `config-fnm`/`config-uv` 将 `fnm`/`uv` 的 Installed 状态覆盖为 Unknown；Result 页无契约结果时改为非阻断拒绝提示（替代不弹出的模态框），计划表“计划操作”列加宽。
- 文档与版本标识：产品定位统一为 `Whinset — Windows Workspace Provisioning System`，`WhinsetVersion`、目录 `CatalogVersion` 等更新为 `3.0.0-beta.1`（模块清单 `ModuleVersion` 保持 `3.0.0`）；可信计划版本门使 alpha.1 保存计划不在 beta.1 重放；稳定版 Latest 仍为 `v2.6.0`，预发布 `StableEligible=false` 且标记 GUI 真实安装/UAC/干净机/重启等项为 `NOT RUN`。

## [3.0.0-alpha.1] - 2026-12-25（Prerelease）

### 新增

- **原生 WPF 图形界面（Manifestation）**：`Whinset-GUI.cmd` 一键启动（Windows PowerShell 5.1 `-STA`，普通用户权限），基于纯 XAML（`ui/Whinset.Gui.xaml`）、视图事件层（`ui/Whinset.Gui.ps1`）与纯数据模型（`ui/Whinset.Gui.Model.ps1`）三层结构；不使用第三方打包器，不 `Import-Module` Whinset 模块，全部业务通过 `whinset.ps1` CLI 子进程执行。
- **六个标签页**：Overview（`doctor -Json` 环境检查）、Select（目录内 34 项软件，默认六项 Notepad3/SevenZip/Git/GitHubCLI/fnm/uv，支持搜索且过滤不丢已选状态）、Review（`plan -Json` 审阅 Plan hash、操作、安装位置、Blockers，存在阻断禁止执行）、Storage（只读展示 10 个角色根目录与固定磁盘容量，不静默退回 C 盘）、Settings（配置 Schema 校验后字节导入/导出，从不执行配置；导入前自动备份 `.pre-gui-import`；导出强制 `settings.json` 与 UTF-8 无 BOM）、Run（后台 `apply` 子进程 + 500 ms 增量尾随 `events.jsonl` 实时事件流，结果映射到统一 `Contract` 状态表，支持 `cancel` 协作式取消且不结束正在运行的安装器进程）。
- **审阅-执行一致性门禁**：审阅后修改勾选会自动禁用 `Start`（`StartBtn`），必须重新生成计划；执行使用审阅时的软件键集合。单实例互斥体 `Whinset.Gui.SingleInstance` 防止多开并发运行。
- 版本常量、模块清单数值版本（`3.0.0`）、软件目录 `CatalogVersion` 与 Foundation `Version` 更新为 `3.0.0-alpha.1` 对应值；发布包根目录新增 `Whinset-GUI.cmd`，目录新增 `ui/`，文档新增 `docs/gui.md`。

### 修复（GUI 实机联调发现）

- 修复搜索过滤 `IndexOf` 返回 `0`（首字符匹配）被当作假值而漏选的问题。
- 修复复选框勾选在 WPF DataGrid 行提交前未写回模型、以及搜索重建导致手动勾选丢失的问题（持久行模型 + 视觉 CheckBox 定时同步，UIA 实测验证）。
- 模型函数在 `Set-StrictMode` 下改为安全读取可选 JSON 属性；已安装包版本为空时回退显示 `Observation.Version`。

### 测试与发布流程

- 新增 `tests/Run-GuiTests.ps1`（21 项，PS 5.1 与 PS 7 全部通过），接入 `test.yml` 两个必检 job 与 `release.yml` 双引擎发布测试门禁。
- 发布工作流预发布改为公开发布（`draft: false`）并显式 `make_latest: false`，避免抢占稳定版 Latest 指针；稳定版逻辑不变。
- 文档：新增 `docs/gui.md`，更新 `docs/README.zh-CN.md`、`README.md`、`README.zh-CN.md`、`docs/script-boundaries.md`、`docs/security-model.md`、`VALIDATION.md` 与验收矩阵 `docs/acceptance/windows-v3.0.0-alpha.1.json`（预发布 `StableEligible=false`，真实 GUI 安装/UAC/干净机/重启项如实标为 `NOT RUN`）。

## [2.6.0] - 2026-12-24

### 新增

- **统一执行契约**：`apply -Json` 新增 `Contract` 对象（`ContractVersion 1`）。逐项结果收敛为十种契约状态（`Verified`、`Reused`、`InstalledUnverified`、`InstallFailed`、`Skipped`、`Blocked`、`AwaitingRestart`、`Cancelled`、`Pending`、`Running`），并携带阶段、实际位置、失败原因与重启要求；安装器成功不再等同验证通过。
- **版本化 JSONL 实时事件协议**（`EventProtocolVersion 1`）：任意命令支持 `-EventsPath <目录>\events.jsonl`，追加 13 种事件（`session.started`、`environment.checked`、`plan.generated`、`package.detected/started/progress/completed/failed`、`elevation.required/denied`、`restart.required`、`cancellation.requested`、`session.completed`）；无可信百分比时输出不确定进度，不输出编造百分比。
- **协作式取消**：`whinset cancel [-RunId <id>] [-StateDirectory <path>]` 写入运行目录 `cancellation.json` 标记；运行在调度下一个操作前检查标记，停止调度并以退出码 3 结束；已运行的安装器进程保持到自然结束，不强制结束；重复请求幂等。
- **`whinset contract`**：查询契约版本、全部命令、事件名、逐项状态与退出码（`-Json` 可供脚本与 Agent 消费）。
- **接口契约文档**：`docs/interface-contract.md`（JSON 结果契约、JSONL 事件协议、取消语义、自动化用法）。

### 测试与文档

- 新增 `tests/Run-ContractTests.ps1`（15 项，Windows PowerShell 5.1 与 PowerShell 7 均通过）：事件文件协议字段、UTF-8 无 BOM、键排序、取消标记幂等、契约状态映射、CLI 事件配对与顺序。
- 更新 [CLI 文档](docs/cli.md)、[运行记录](docs/operations.md)、[入口与模块](docs/script-boundaries.md)、[安全模型](docs/security-model.md) 与 [文档入口](docs/README.zh-CN.md)。

## [2.5.3] - 2026-12-08

### 修复

- **Sysinternals Suite**：改为 .NET HTTP 流式下载，读取 `Content-Length` / `Content-Range`，支持 HTTP Range 断点续传；保存 ETag / Last-Modified，远端对象变化时丢弃旧片段，避免跨版本拼接；最多尝试 5 次。
- **Sysinternals Suite**：接纳 ZIP 前检查中央目录，解压后验证核心工具及 EXE、DLL、SYS、CPL、OCX 的 Microsoft Authenticode 签名；失败时不绕过校验，只清理本次无效下载和本次创建的未验证目录。
- **OpenJDK 21**：修复“C 盘已注册 Java → 误判整个包已满足 → 跳过 D 盘部署 → `JAVA_HOME` 失败”的计划逻辑；只有 `D:\apps\OpenJDK21` 中的 Java 21 通过验证才算满足目标。
- **OpenJDK 21**：C 盘已有 JDK 保留，同时使用微软官方版本化 ZIP 与 SHA-256 sidecar 在 D 盘部署独立副本；`JAVA_HOME` 与活动 PATH 指向 D 盘。

### 验证

- 20/20 项源码级检查通过；47 文件 ZIP 的 CRC、路径安全、文件清单与解压回读通过。
- 用户侧实机验收：Sysinternals 151 个二进制签名异常数为 0；D 盘 OpenJDK 21.0.13.1 的 `java` / `javac` 成功；`JAVA_HOME` 指向 D 盘且 C 盘旧 JDK 保留。

## [2.5.2] - 2026-12-08

### 修复

- **Miniforge**：分目录模式优先使用安装根目录 `python.exe -m conda` 或 `Scripts\conda.exe`，不再从 `pkgs` 缓存挑选临时启动器。
- **Sysinternals Suite**：不再使用存在滚动下载哈希失配的 WinGet 清单，改用微软官方 HTTPS ZIP，检查路径安全与 Authenticode 签名，部署到 `D:\apps\SysinternalsSuite`。
- **OpenJDK 21**：使用微软官方 Windows ZIP 与同源 SHA-256 sidecar，验证后部署到 `D:\apps\OpenJDK21`；原 C 盘 JDK 保留、不卸载。
- **下载与解压**：使用 D 盘缓存 / 临时目录，检查 ZIP 路径穿越、重复路径、符号链接和解压大小。

### 变更

- 最终用户 ZIP 只保留入口、运行源码、7 个运行脚本、4 份配置、README、快速开始、验证说明与变更记录，共 47 个文件（2.5.1 为 169 个，减少约 72%）。

## [2.5.1] - 2026-12-08

### 修复

- **Conda 环境配置**：软件预设参数 `$Profile` 遮蔽自动变量 `$PROFILE` 导致读取失败；默认跳过终端初始化时不再读取该变量。
- **Rustup 安装后识别**：定向发现优先检查声明的实际目标（含 `D:\apps\tools\cargo`），接受官方带冒号的注册名称，避免大型目录扫描提前结束。
- **下载校验恢复**：WinGet 返回摘要失配 `-1978335215` 时，自动刷新一次软件源并重试一次；刷新失败或重试仍失败时只结束当前软件。

### 验证

- 640 项回归通过；原生 Windows 安装、UAC 和重启未在当前环境执行。

## [2.5.0] - 2026-12-08

### 变更

- **统一启动**：`Run.bat` 使用 Windows 自带 PowerShell 启动，原 `Start-Whinset.cmd` 转交新入口并保留参数。
- **统一执行**：桌面与普通 CLI `apply` 调用同一 `Invoke-WhinsetSetup`；普通软件、WUTNet 和配置保存统一进入 `Results`。
- **统一设置**：`settings.json` 保存目录、选择和开发环境选项，兼容读取 2.4.x 设置与旧 `storage.json` / `development.json`。
- **集中软件规则**：安装目录、已有软件识别与 EXE 检查收拢到 `config/packages.json` 的 `Deployment`。
- **安装服务准备**：WinGet 缺失或版本不足时自动请求 Microsoft App Installer 注册并复查。

### 验证

- 617 项回归通过（Linux PowerShell 7.5.4）；Windows 实机未运行。

## [2.4.3] - 2026-12-08

### 修复

- 修复 Node / Python 环境整理被正常目录链接阻断的问题：仅对受管运行时根目录内部的链接逐级解析，检查完整可执行文件路径。
- 已注册、使用厂商原生安装位置的软件发现多份副本时，保留已安装状态，不能确认的实际路径记录为未知，不再默选第一份副本。

## [2.4.2] - 2026-12-08

### 变更

- 不支持自定义安装目录的软件改用厂商正常安装方式；Chrome 等不再因没有 D 盘安装路径而被阻止。
- 核心方向从“强制所有软件进入 D 盘”调整为“能指定时优先 D 盘，否则按厂商方式安装”。

### 验证

- 构建容器无 PowerShell，新用例未执行；未声明实机成功。

## [2.4.1] - 2026-12-08

### 修复

- 修复 PowerShell `$Matches` 自动变量冲突、uv 参数互斥、日志中文编码和错误堆栈丢失。
- 改善重复运行时软件 / 运行环境复用；安装后验证失败单独记录。

### 验证

- 508 项通过、0 失败、3 跳过、22 未运行；63 个 PowerShell 文件解析通过。

## [2.4.0] - 2026-12-08

### 变更

- 轻量减法重构：移除运行时 `APPLY` 确认口令和过度权限门禁，软件选择即开始执行（保留 UAC）。
- 启动即记日志，覆盖此前“没有任何结果”的启动失败。
- 普通软件失败后继续其他独立项，并保留准确的最终结果。
- 修复共享目录权限检查过严、管理员进度回传和软件识别集合变量冲突。

### 验证

- 429 项通过、0 失败、3 跳过、22 未运行。

## [2.3.0] - 2026-12-08

### 新增

- **Genesis**：将软件、运行环境、工具、数据、缓存、临时文件、项目和状态拆分为独立路径。
- 增加卷身份绑定、已有软件识别、安装阶段准备和桌面接续。

### 验证

- 378 项回归通过；首次 Windows 实机执行被 `D:\apps` 上级目录 ACL 检查阻断，正式日志尚未初始化。

## [2.2.0] - 2026-12-08

### 新增

- **Foundation**：将基础软件、开发环境和重装向导整合；默认软件清单与基础工具选择成形。
- 采用单一 `DataRoot` 派生 `Programs/Runtime/Cache/Tools` 等目录。

### 说明

- Foundation 部分流程使用厂商默认位置，可能写入 C 盘。
- 39 项静态归档检查通过；PowerShell 执行与 Windows 实机验收未完成。

## [2.1.0-reinstall.1] - 2026-12-07

### 新增

- 基于 `v2.0.0-rc.2` 源码的重装向导：选择非 C 盘 NTFS 数据根目录，分目录管理程序、运行时、缓存、工具、项目与状态。
- 独立软件 / 组 / Profile 选择、真实依赖校验、计划摘要与受控 UAC。
- uv 受管入口与本地 uv/uvx 命令守护。

### 验证

- Linux PowerShell 7.7.0 下各测试套件通过（25 / 28 / 19 / 10 / 16 / 35 / 14 / 5 项），20 项 Windows 原生检查未运行。
- Windows 11 实机安装、UAC、NTFS 与重启验收未运行。

## [2.0.0-rc.2] - 2026-11-06

- 强化原用户身份边界、同用户 UAC、一次性 nonce、计划 / 状态校验、提权 worker 快照和中断恢复。

## [2.0.0-rc.1] - 2026-11-06

- 引入 Whinset PowerShell 模块和 CLI；软件目录采用稳定 Key 与精确 `Source/ID`。
- 引入依赖 DAG、计划摘要、UAC worker、可恢复状态和 JSONL 运行日志。

## [1.1.0] - 2026-09-21

- 调整默认 WinUtil 与安装器组合。

## [1.0.0] - 2026-09-21

- 形成 workstation provisioning system（工作站部署系统）。

[未发布]: https://github.com/styayur/whinset/compare/v3.0.0-beta.2...HEAD
[3.0.0-beta.1]: https://github.com/styayur/whinset/releases/tag/v3.0.0-beta.1
[3.0.0-alpha.1]: https://github.com/styayur/whinset/releases/tag/v3.0.0-alpha.1
[2.6.0]: https://github.com/styayur/whinset/releases/tag/v2.6.0
[2.5.3]: https://github.com/styayur/whinset/releases/tag/v2.5.3
[2.5.2]: https://github.com/styayur/whinset/releases/tag/v2.5.2
[2.5.1]: https://github.com/styayur/whinset/releases/tag/v2.5.1
[2.5.0]: https://github.com/styayur/whinset/releases/tag/v2.5.0
[2.4.3]: https://github.com/styayur/whinset/releases/tag/v2.4.3
[2.4.2]: https://github.com/styayur/whinset/releases/tag/v2.4.2
[2.4.1]: https://github.com/styayur/whinset/releases/tag/v2.4.1
[2.4.0]: https://github.com/styayur/whinset/releases/tag/v2.4.0
[2.3.0]: https://github.com/styayur/whinset/releases/tag/v2.3.0
[2.2.0]: https://github.com/styayur/whinset/releases/tag/v2.2.0
[2.1.0-reinstall.1]: https://github.com/styayur/whinset/releases/tag/v2.1.0-reinstall.1
[2.0.0-rc.2]: https://github.com/styayur/whinset/releases/tag/v2.0.0-rc.2
[2.0.0-rc.1]: https://github.com/styayur/whinset/releases/tag/v2.0.0-rc.1
[1.1.0]: https://github.com/styayur/whinset/releases/tag/v1.1.0
[1.0.0]: https://github.com/styayur/whinset/releases/tag/v1.0.0
