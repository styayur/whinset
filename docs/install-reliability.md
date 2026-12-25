# 安装可靠性审计（v3.0.0-beta.1 起，含 beta.2 定向整改）

> 适用版本：`v3.0.0-beta.2`（Prerelease）。本页记录 Orchestration 阶段（beta.1）对安装链路 12 个领域的代码审计结果与修复，以及 Consolidation 阶段（beta.2）对 beta.1 剩余限制的定向整改与当前仍保留的限制、未运行（`NOT RUN`）项。稳定版仍是 `v2.6.0`。

本审计不以“安装器退出码为 0”作为成功结论。契约层（`src/Whinset/02-Contract.ps1`）将安装事实与验证事实分开，10 种契约项状态为：`Pending`、`Running`、`Verified`、`Reused`、`InstalledUnverified`、`InstallFailed`、`Skipped`、`Blocked`、`AwaitingRestart`、`Cancelled`。

## 安全基线（未放宽）

- 从不传递 `--ignore-security-hash` 或 `--force` 绕过 WinGet 哈希校验；哈希不匹配（退出码 `-1978335215`）最多执行一次 `winget source update --name winget --disable-interactivity` 后按剩余尝试次数重试一次。
- 包标识严格来自 `config/packages.json` 的 `Source:Id` 精确匹配，键名通过 `^[A-Za-z0-9][A-Za-z0-9._+-]*$` 校验，拒绝以 `-` 开头的参数注入。
- 原生参数通过 `ConvertTo-NativeArgument` 按 Windows MS C 运行时规则转义；不经 `cmd /c` 拼接任意命令文本（少数需要 `--custom` 的受控参数如 Miniforge 固定字符串例外，不接受用户自由文本）。
- 保留固定材料的 SHA-256 校验、安装后 Authenticode 签名与产品标识/版本探测；未签名的便携 ZIP 自身 Authenticode 状态如实披露为未签名。

## 12 领域审计结果

| # | 领域 | 代码位置 | 审计发现 | beta.1 处理与现状 |
| --- | --- | --- | --- | --- |
| 1 | WinGet 参数与版本/作用域/架构约束 | `src/Whinset/06-Runner.ps1` `Get-WhinsetWingetInstallArguments` | 基础参数固定 `--id <Id> --exact --source <Source> --accept-source-agreements --accept-package-agreements --silent --disable-interactivity --no-upgrade`；scope/architecture 白名单校验 | 已验证矩阵；`--scope` 仅 `user`/`machine`，`--architecture` 仅 `x64`/`arm64`，Rustup 省略 `--location`；Miniforge 附加受控 `--custom '/RegisterPython=0 /AddToPath=0'` |
| 2 | 下载重试与哈希刷新 | `06-Runner.ps1` 重试循环（约 424–603 行） | 启动器抛异常（如网络瞬时失败）在 catch 分支直接 return，跳过了重试退避；哈希刷新后若再次异常会重复尝试 | 修复：catch 中若已执行过 source refresh 则 `break`，否则按 `min(10, attempt*3)` 秒退避并 `continue`，不绕过哈希校验；单元测试注入模拟异常（不访问真实网络）验证 |
| 3 | 安装后验证与“退出码 0 未验证” | `06-Runner.ps1` 结果构造、`02-Contract.ps1` 状态映射 | 需要区分“安装器退出 0 但版本/可执行探测失败”和“确认未安装” | 已验证：退出 0 但探测未通过时返回 `Status='Failed'`、`Phase='Verification'`，若探测到已安装则 `InstallationStatus='Installed'` → 契约 `InstalledUnverified`；否则 `Unknown` → `InstallFailed` |
| 4 | 需要重启（Reboot）语义 | `06-Runner.ps1`、`02-Contract.ps1`、`10-Cli.ps1` | 重启码与普通失败混淆会导致后续项误执行或重复安装 | 已验证：重启码映射 `Status='AwaitingReboot'`、`RebootRequired=$true` → 契约 `AwaitingRestart` → CLI 退出码 `3010`，提示重启后执行 `whinset recover -Retry` |
| 5 | OpenJDK 环境变量与 PATH | `06-Runner.ps1` Java PATH 合并逻辑 | 原逻辑更新 Machine PATH 时未同步合并新的 JDK bin 到 User PATH，导致用户会话仍解析到旧 JDK | 修复：Machine 与 User 两个作用域均调用 `Merge-WhinsetJavaBinPathEntries` 去重并移除旧 JDK bin；单元测试验证两作用域合并幂等 |
| 6 | Go 运行时版本验证 | `06-Runner.ps1` Go 探测 | `go version` 执行失败或返回异常时可能被误判为成功 | 修复：Go 版本探测失败返回 `Failed`（Phase `Verification`），不再标记 Succeeded；测试通过临时目录中的占位 `go.exe` 注入失败 |
| 7 | Sysinternals 等签名发布者校验 | `06-Runner.ps1` `Test-WhinsetMicrosoftSignerSubject` | 旧的未锚定正则可能匹配证书字段值中恰好包含子串的文本 | 修复：正则锚定为 `(?i)(?:^|,\s*)(?:CN|O)=Microsoft Corporation(?:,|$)`，仅匹配完整的 CN 或 O 主题字段 |
| 8 | WinGet 自身版本探测 | `src/Whinset/03-Environment.ps1` `Get-WhinsetWingetVersion` | 取第一个版本号子串会误匹配 winget 横幅或版权行中的数字 | 修复：优先匹配行首锚定的版本行正则，找不到再回退；测试覆盖带横幅数字的输出 |
| 9 | 环境变更通知（PATH 刷新） | `06-Runner.ps1` `Send-WhinsetEnvironmentChangeBroadcast` | 仅写注册表/进程 PATH 后，已运行的资源管理器/终端不知道环境已变更 | 修复：在 PATH 修改后发送 `WM_SETTINGCHANGE`（`Environment`）广播；广播类型解析用 `-as [type]` 与判空保护，非 Windows 或未定义时不报错 |
| 10 | 离线/本地安装包与归档安全 | `04-Security.ps1`、`01-Utilities.ps1` 及归档解压路径 | 恶意 zip-slip、`..` 穿越、符号链接/重解析点、超量或超大归档 | 已有防护并测试：拒绝绝对路径/盘符/`..` 段、重解析点与重复条目，限制条目数与总大小；`Resolve-WhinsetDataRoot` 新增拒绝首尾空白路径组件 |
| 11 | 提权 Worker 代码完整性 | `src/Whinset/07-Apply.ps1`、`src/Whinset/04-Security.ps1`、`src/Whinset.ElevatedWorker.ps1` | 快照在运行期间若被写入额外脚本或篡改文件，提权进程可能加载非预期代码 | 修复：快照生成 `engine-manifest.json`，父进程计算其 SHA-256 并以 `-ManifestSha256` 传给 `Whinset.ElevatedWorker.ps1`；Worker 在 `Import-Module Whinset.psd1` **之前**校验清单哈希、逐文件 SHA-256、无重解析点、无未列入清单文件（限 `src`/`config`/`scripts`） |
| 12 | 协作式取消与超时/断网后状态 | `src/Whinset/02-Contract.ps1`、`06-Runner.ps1` | 强杀安装器会破坏包数据库一致性 | 保持 `cancel` 只写 `cancellation.json` 协作标记，在调度检查点停止并以退出码 3 结束；真实断网恢复、超时后恢复属于 `NOT RUN`（见下） |

## 验证证据

- 新增套件 `tests/Run-BetaReliabilityTests.ps1`（beta.1 为 16 项；beta.2 增至 18 项，加入 transcript 脱敏与原始环境项回归）与 `tests/Run-BetaSecurityTests.ps1`（23 项）在 Windows PowerShell 5.1 与 PowerShell 7 上本地运行通过；测试使用模拟探测、临时占位可执行文件和受控函数覆盖，**从不执行真实软件安装，也不发起真实外网下载**。
- 现有回归套件（`Run-Tests`、`Run-WhinsetTests`、`Run-ContractTests`、`Run-HardeningTests`、`Run-ShellTests`、`Run-GuiTests`、`Run-GenesisSecurityTests`、`Run-ExecutionRegressionTests`、`Run-PackageRulesTests`、`Run-GenesisStorageTests`）在两种引擎上保持全绿；精确计数见 `docs/acceptance/evidence/3.0.0-beta.1/test-results.json`。

## beta.2 定向整改（对应 beta.1 剩余限制 1/2/3/7/8/9 与脱敏边界）

| beta.1 限制 | beta.2 处理 | 代码位置 | 验证方式 |
| --- | --- | --- | --- |
| 1 重定向链未逐跳校验 | 官方下载改为手动逐跳跟随（`AllowAutoRedirect=false`）：每一跳必须 HTTPS 且在批准主机白名单（`aka.ms`、`download.sysinternals.com`、`download.microsoft.com`、`download.visualstudio.microsoft.com`、`downsys.microsoft.com`），超过 10 跳或非法 `Location` 即失败并丢弃部分文件；Foundation 抓取新增 `Invoke-WhinsetFoundationRedirectCheckedGet`（白名单另含 GitHub 资产 CDN） | `06-Runner.ps1`、`08-Foundation.ps1` | 代码路径审阅 + 既有下载/材料回归套件保持全绿；无逐跳行为的自动化网络测试（需真实重定向链或测试专用白名单注入缝，为不放宽生产白名单而跳过） |
| 2 `Content-Range` 边界未核对 | 校验 `end == start + 响应体长度 - 1` 且 `total > end`；不符即删除 `.partial` 与边车元数据并失败，绝不带病拼接 | `06-Runner.ps1` | 同上（无本地 HTTP 服务器注入测试；整文件 SHA-256 兜底不变） |
| 3 边车 `.meta.json` 残留 | 两条成功路径（正常完成与保留部分文件完成）均删除边车元数据 | `06-Runner.ps1` | 代码审阅；下载目录清理行为由既有套件回归覆盖 |
| 7 PATH 写入展开 `%VAR%` 且不查长度 | 新增 `Get-WhinsetRawEnvironmentEntry` / `Set-WhinsetRawEnvironmentEntry`：以 `DoNotExpandEnvironmentNames` 读取原始值、保留 `REG_SZ`/`REG_EXPAND_SZ` 类型回写、超过 32767 字符直接拒绝且不改注册表；应用于用户 PATH 追加、JAVA_HOME 双作用域合并与 `install-cli` PATH 写入（旧引擎 `SetupNewPC.Core.ps1` 同步镜像） | `01-Utilities.ps1`、`06-Runner.ps1`、`08-Format.ps1`、`src/SetupNewPC.Core.ps1` | `Run-BetaReliabilityTests.ps1` 新增用例：`%USERPROFILE%` 原样回读、值类型保留、超长拒绝（HKCU 自清理，不触碰 PATH） |
| 8 卷身份进程内缓存热插拔滞后 | `Assert-WhinsetStoragePath` 命中缓存盘符时重读实时 `Get-Volume` 唯一 ID；身份变化则刷新缓存重验，仍不符即抛错（不回退 C 盘、不做盘符替换） | `03-Storage.ps1` | 代码路径审阅；真实热插拔换卷验收为 `NOT RUN`（需要物理拔插磁盘，不在日常宿主机执行） |
| 9 `elevation.denied` 仅在配置事件汇时记录 | 提权拒绝时无条件向运行目录 `events.jsonl` 追加 `elevation.denied`（含原因与待执行提权操作数）；提权通道本身失败追加 `elevation.failed` | `07-Apply.ps1` | 代码审阅 + 契约事件既有断言；真实 UAC 拒绝点击仍为 `NOT RUN` |
| 原始 transcript 边界（安全模型披露项） | 旧引擎新增 `Protect-SetupNewPCLogText`（与 `Protect-WhinsetLogText` 同规则集）：`Invoke-Winget` 回显前脱敏；`Stop-Transcript` 后对 transcript 文件做 UTF-8/UTF-16 识别的原地脱敏重写（失败仅告警不中断） | `src/SetupNewPC.Core.ps1`、`SetupNewPC_Optimized.ps1` | `Run-BetaReliabilityTests.ps1` 新增用例：Authorization/Bearer/JWT/GitHub PAT/AKIA/sk- 样式全部命中 `[REDACTED]`，良性文本逐字不变 |

## 诚实披露的剩余限制

1. 官方下载重定向链逐跳校验与 `Content-Range` 边界核对为代码级整改，未编写需要真实/模拟重定向服务器的自动化网络测试（不为测试在生产代码开白名单注入缝）；最终文件仍由仓库钉住的 SHA-256（或固定材料摘要）兜底。
2. 断点续传响应的字节级一致性以 `Content-Range` 核对 + 整文件 SHA-256 双重把关；`Invoke-OfficialDownload` 本身仍没有独立进程级断网单测，重试逻辑通过注入模拟异常驱动。
3. 卷身份热插拔重验（beta.2 新增）未在真实拔盘场景验证，标记 `NOT RUN`；`runDirectory` 继承父目录 ACL，不声明本机多用户隔离。
4. Sysinternals 套件使用官方滚动归档 URL，仓库不钉死该压缩包整体 SHA-256（依赖 HTTPS 来源、逐跳白名单与解压后逐二进制 Authenticode 微软签名主题校验）；JDK 的 SHA 文件与安装包同源同 TLS。
5. Miniforge 安装后即使传入 `-SkipCondaInit` 仍会执行一次 `conda config --set auto_activate_base false`（用于防止 base 环境自动激活污染用户配置）；`fnm` 的 Node LTS 标签为浮动 LTS，且不写入 PowerShell profile hook（通过 `Open-DevShell` 提供环境）。
6. `PendingReboot` 在计划审阅页仅作警告提示，不阻断所有包。
7. 提权拒绝的 `elevation.denied` 运行目录事件自 beta.2 起无条件写入，但真实“点击 UAC 拒绝”的端到端链路仍未在实机验证（`NOT RUN`）。

## NOT RUN（未在真实设备安装链路验证）

- 干净 Windows 11 物理/虚拟机从零安装默认六项与其他类别的真实端到端安装（`NOT RUN`）。
- 安装中途真实网络断开并恢复后的续装表现（`NOT RUN`；重试退避仅做了注入异常测试）。
- 真实 3010 重启后继续执行的完整链路（`NOT RUN`）。
- 卷身份热插拔/换盘后的重验行为（`NOT RUN`；beta.2 已加入代码级重验，需物理拔插验证）。
- GUI 发起的真实安装（`NOT RUN`，见 [GUI 指南](gui.md) 与验收矩阵 `docs/acceptance/windows-v3.0.0-beta.2.json`）。
