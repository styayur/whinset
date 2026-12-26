# Whinset 执行与权限（含 3.0.0-beta.1 预发布 GUI）

本页说明实现结构。风险披露和信任边界统一见 [README](../README.md#风险与适用边界)；安全报告入口见 [SECURITY.md](../SECURITY.md)。

## 正常执行

选择软件或显式执行命令后开始部署。用户级操作在原账户进程运行；需要管理员权限的操作由正常同一账户 UAC（管理员授权弹窗）启动工作进程。拒绝 UAC 返回退出码 4。

工作进程校验请求、计划、账户和本次操作标识，从当前目录清单重建允许的操作；提权请求使用 nonce（一次性随机标识）避免重复消费。计划不提供任意 PowerShell 脚本文本作为执行内容。


## 图形界面边界（3.0.0-beta.1 预发布）

GUI（`ui/Whinset.Gui.ps1`）以当前普通账户运行，自身不申请常驻管理员权限；需要提权的步骤仍由 `whinset.ps1` 既有的同账户一次 UAC 与 nonce 工作进程模型处理。GUI 只从 `config/packages.json` 目录提供勾选项（Key 经正则白名单校验），配置导入在写入前做字段校验且只做字节复制（字符串字段中的命令文本绝不执行），导入覆盖前备份原配置；预设导出只写纯数据 JSON，GUI 从不自动执行预设。子进程参数中开关与包键与路径分别安全转义（`-Package` 为单个逗号分隔参数），标准输出按 UTF-8 读取。取消运行沿用协作式标记，不强制结束安装器进程；GUI 的恢复检查严格只读（`recover -Json`，从不传 `-Retry`），`Export result` 在无契约结果时拒绝生成文件。

## 提权 Worker 与执行快照完整性（3.0.0-beta.1）

- 提权请求 nonce 必须为 32 位小写十六进制（`^[a-f0-9]{32}$`），创建时间与 UTC 当前时间差必须满足 `-30 < age <= 600` 秒，并核对 `PlanHash`、`RunId`、原始用户 SID 与当前机器身份。校验全部通过后才以原子方式（`CreateNew`）创建消费标记 `elevation-consumed-<nonce>` 并执行；重放同一请求会被拒绝。请求文件本身若已被同账户本地进程篡改，不构成本模型之外的跨用户边界。
- 父进程在 `07-Apply.ps1` 中冻结 `src`、`config`、`scripts` 引擎快照并生成 `engine-manifest.json`，将其 SHA-256 作为 `-ManifestSha256` 传给 `src/Whinset.ElevatedWorker.ps1`。
- Worker 在 `Import-Module Whinset.psd1` **之前**调用 `Assert-WhinsetWorkerSnapshotIntegrity`：核对清单文件哈希、64 位小写 SHA-256 格式、逐文件哈希、无路径遍历/盘符/重解析点/重复条目（不区分大小写去重），以及 `src`/`config`/`scripts` 内无未列入清单的多余文件。任何一项不符即中止提权执行。

## 日志与事件脱敏（3.0.0-beta.1）

以下路径在写入前调用 `Protect-WhinsetLogText`（文本正则）或 `Protect-WhinsetLogField`/`Protect-WhinsetLogValue`（按键名与嵌套结构）：

- JSONL 事件汇 `events.jsonl` 的 `Message`、`FailureReason` 及 `Data` 展平字段；`state`/`operations.jsonl` 事件与运行记录 `Detail`/`Error`/`ErrorDetails`。
- 会话错误条目 `Session-Log.ps1` 的消息、栈、位置、参数与输出字段，`result.json` 摘要文本，以及关闭转录后追加的 `--- Error details ---` 区块。

脱敏规则：

- 文本模式：Authorization 头、`Bearer` 令牌、JSON 键值中的凭据键、`token|password|passwd|secret|api_key|access_token|refresh_token|client_secret`（支持连字符/下划线形式）键值、GitHub `github_pat_`/`gh[opsur]_` 令牌、`sk-` 密钥、`AKIA` 后接 16 位字符的 AWS 风格标识，以及 JWT 形态字符串。命中的凭据值统一替换为字面量 `[REDACTED]`（保留键名或 `Authorization:` / `Bearer` 前缀以便定位）。
- 结构化键名：`token`、`password`、`passwd`、`secret`、`api_key`/`apikey`/`api-key`、`access_token`、`refresh_token`、`client_secret`、`authorization`（大小写不敏感）对应的整个值替换为 `[REDACTED]`，并递归处理嵌套字典与对象（默认最大深度 8）。

**诚实披露的边界**：

1. 脱敏针对显式写入日志/事件/结果文件的字段与追加的错误区块；PowerShell `Start-Transcript` 直接捕获的原始控制台主机输出（例如第三方安装器把令牌直接打印到控制台且未经过错误对象路径）**不会**被正则钩子实时拦截。3.0.0-beta.2 起补充事后边界：旧引擎 `Invoke-Winget` 回显前先经 `Protect-SetupNewPCLogText`（与 `Protect-WhinsetLogText` 同规则集）脱敏，`Stop-Transcript` 结束后对 transcript 文件按 UTF-8/UTF-16 识别做**原地脱敏重写**（重写失败仅告警，不中断运行）；重写窗口期内文件短暂含原文，同账户进程读取风险仍在下方第 2 条边界内。
2. 同一登录用户下的恶意本地进程原则上能读取该用户可读的临时文件或删除消费标记文件；nonce 防重放与快照校验用于防止跨进程意外重放和快照篡改，不声称防御已完全控制同账户会话的攻击者。
3. 脱敏是缓解措施而非分享日志前免除人工审阅的理由；公开分享 `session.log` 前仍应人工检查个人路径与软件账户信息。

## 路径与事件汇防护补充（3.0.0-beta.1）

- `Resolve-WhinsetDataRoot` 在规范化之前即拒绝带前导/尾随空白的整个路径字符串，防止 `D:\apps\evil ` 之类组件在规范化后绕过检查；继续拒绝 C 盘、UNC、盘根、`..`、ADS 冒号、Windows 保留名与尾随 `.`。
- `-EventsPath` 叶子名区分大小写必须精确为 `events.jsonl`，已存在的目标文件不得是符号链接/重解析点；事件写入失败只记 Verbose，不影响运行安全门禁。

## 文件与目录

2.4.1 起，Whinset 使用当前账户对普通目录的实际访问能力，接受常规解压目录与 Windows 继承权限。共享父目录和源代码树不再经过所有者及权限扫描门禁，也不递归改写已有目录权限。

仍检查目标范围、目录跳转、受保护路径、卷身份，以及固定材料的大小和 SHA-256（文件内容摘要）。提权前复制执行所需源文件，并检查副本的文件清单与冻结摘要；执行记录绑定当前请求和计划。

## 结果与接续

启动日志先于模块和配置读取建立，执行状态另存于 `runs`。独立项普通失败后继续，依赖项按状态跳过；取消、UAC 拒绝、重启要求或必须停止整次运行的错误结束后续步骤。

`handoff.json` 只保存材料和配置数据。桌面接续重新验证材料和当前环境；恢复任务重新检查当前前提。相关接口见 [CLI](cli.md)。

## 取消与事件通道（2.6.0）

取消是协作式的：`whinset cancel` 只写运行目录内的 `cancellation.json` 标记文件，不结束任何安装器进程、不执行任何命令。事件通道（`-EventsPath <目录>\events.jsonl`）只向调用方明确指定的路径追加 JSON 行；文件名必须为 `events.jsonl`，写入失败不影响运行。事件是观察数据，不是控制指令，Whinset 不解析或执行事件文件中的任何内容。

## Workspace directory boundary

Blueprint data is validated against a field allowlist. A live volume and disk identity digest, path components, protected roots and every existing ancestor are checked before creation. A new consent digest is required after changes. Win32 directory handles use OPEN_REPARSE_POINT with no delete sharing and absolute volume GUID paths. A failed step may leave created parents in place. Inspect before retrying. No privileged worker is used. Snapshot paths and software lists are private even after filtering. See [workspace](workspace.md).
