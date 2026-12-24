# 入口与模块

2.5.1 的普通桌面操作和 CLI `apply` 都调用 `Invoke-WhinsetSetup`，接收同一个结果对象。入口负责输入和展示，核心负责准备安装服务、执行所选任务及保存设置。正常使用不需要了解内部计划或恢复状态。

| 路径 | 职责 |
| --- | --- |
| `Run.bat` | 双击入口，选择系统 PowerShell，传递参数并显示退出码 |
| `Start-Whinset.cmd` | 将旧入口和参数转交 `Run.bat` |
| `scripts/Start-Whinset.ps1` | 先开始日志，再加载桌面入口，捕获启动错误 |
| `scripts/Session-Log.ps1` | 启动日志、统一逐项结果和最终退出状态 |
| `scripts/Start-GenesisWizard.ps1` | 选择软件，直接调用共同执行核心并展示结果 |
| `whinset.ps1`、`src/Whinset/10-Cli.ps1` | 命令参数、兼容接口与可选 JSON 输出 |
| `src/Whinset/09-Setup.ps1` | 共同执行入口，汇总普通软件、WUTNet、配置保存为 `Results` |
| `src/Whinset/03-Readiness.ps1` | 检查 WinGet，请求 App Installer 注册并复查 |
| `src/Whinset/03-Reconcile.ps1` | 读取、兼容迁移和保存唯一权威 `settings.json` |
| `Whinset-GUI.cmd`、`ui/Whinset.Gui.ps1`、`ui/Whinset.Gui.xaml`（3.0.0-alpha.1 预发布） | WPF 图形界面入口与视图：以普通权限通过子进程调用 `whinset.ps1`，从不导入 Whinset 模块，从不执行导入的配置 |
| `ui/Whinset.Gui.Model.ps1`（3.0.0-alpha.1 预发布） | GUI 纯数据模型：目录读取、配置 Schema 校验与字节复制导入/导出、JSON/契约/事件解析，无 WPF 与子进程副作用 |
| `src/Whinset/02-Contract.ps1` | 接口契约：JSON 结果契约、JSONL 事件协议、协作式取消 |
| `src/Whinset/02-PackageRules.ps1` | 读取并校验目录中的 `Deployment` 软件规则 |
| `config/packages.json` | 精确软件身份，以及安装目录、已有安装识别、EXE 检查规则 |
| `src/Whinset/03-Storage.ps1` | 目录映射、卷绑定、按需初始化与环境路径 |
| `src/Whinset/03-Discovery.ps1` | 依据软件规则识别当前安装 |
| `src/Whinset/06-Runtimes.ps1` | Node.js / Python 已有运行环境整理与验证 |
| `src/Whinset/04-State.ps1` | 本次执行记录、历史状态与兼容恢复 |
| `src/Whinset/05-Plan.ps1` | 按依赖生成任务顺序，供执行和管理员任务复核 |
| `src/Whinset/06-Runner.ps1` | 逐项执行、验证和进度显示 |
| `src/Whinset/07-Apply.ps1` | 当前状态重查、重启/超时拦截、用户与管理员阶段衔接 |
| `src/Whinset.ElevatedWorker.ps1` | 正常同账户 UAC 后复核并执行管理员任务 |
| `src/Whinset.psm1` | 加载这些模块 |
| `scripts/Build-Release.ps1` | 构建 ZIP 安装包 |

普通执行使用 `FreshRun` 创建本次记录，依据当前状态判断软件是否已安装。重启要求和真实安装超时作为跨运行的必要事实保留；高级 `recover` 和显式旧 `-DataRoot` 继续兼容。

配置保存只维护 `settings.json`。`storage.json` 与 `development.json` 留作旧输入，不再重复写入或相互要求一致。软件目录维持 schema 2（结构版本），`Deployment` 和只读识别清单是可选扩展。

`Results` 是普通安装的统一逐项结果。桌面入口直接使用对象，CLI 仅在外部请求 `-Json` 时序列化输出；计划、状态与日志继续服务于诊断和兼容恢复。`prepare`、`-Legacy`、旧 SetupNewPC、Reinstall、Foundation 入口保留兼容。相关信任与平台验证边界见 [README](../README.md#风险与适用边界)。
