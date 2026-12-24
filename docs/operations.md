# 运行记录

2.5.1 的桌面入口和普通 CLI `apply` 调用同一个 `Invoke-WhinsetSetup`，返回统一的逐项 `Results`。界面直接读取对象；仅在日志落盘或 CLI `-Json` 输出时序列化为 JSON（文本数据格式）。

2.6.0 起，`apply -Json` 的 `Contract` 对象把逐项结果收敛为十种契约状态（如 `Verified`、`Reused`、`InstalledUnverified`、`Cancelled`），并可通过 `-EventsPath <目录>\events.jsonl` 获得版本化实时事件流；定义见 [接口契约与事件协议](interface-contract.md)。

## 从哪里看

默认状态目录为 `D:\data\whinset`。每次启动先建立 `logs\<时间-编号>`：

| 文件 | 内容 |
| --- | --- |
| `session.log` | 控制台进度、错误和调用详情，排查时先看它 |
| `result.json` | 本次最终状态、退出码和统一 `Results` |

进入普通软件安装后，详细记录位于 `runs\<计划摘要>`：`plan.json` 保存本次任务，`state.json` 保存执行状态，`operations.jsonl` 按行记录事件，`report.json` 汇总核心安装报告。涉及管理员操作时另有提权请求和结果文件。实际路径以窗口或 `status` 输出为准。

`Results` 汇总普通软件、WUTNet 和配置保存的结果；旧 `State`、报告和恢复字段继续提供兼容信息。读取最终逐项结果时使用 `Results`，不用同时遍历 `State.Operations` 再重复计算一遍。

## 如何理解结果

| 状态或字段 | 含义 |
| --- | --- |
| `AlreadyInstalled` | 当前识别确认已有软件，保留它 |
| `Succeeded` | 本项安装或配置完成 |
| `Failed` | 本项未完成，查看错误与阶段 |
| `Blocked` | 依赖或执行条件未满足 |
| `AwaitingReboot` | 需要重启后继续，退出码为 `3010` |
| `Phase` | 发现、安装、验证或配置阶段 |
| `InstallationStatus` | 软件或解释器已存在、刚安装或尚不确定 |
| `VerificationStatus` | 检查是否完成、通过或失败 |
| `ErrorDetails` | 可取得的调用位置、错误类型、命令及输出 |

软件已安装但后续检查或配置失败时，安装事实仍保留，最终结果保持未完成。独立项目普通失败后继续其余项目；取消、拒绝 UAC、重启要求、安装超时及影响整次运行的错误会停止后续操作。

取消通过 `whinset cancel` 写入运行目录的 `cancellation.json` 标记：Whinset 在调度下一个操作前检查标记，停止调度并以退出码 `3` 结束；已运行的安装器进程保持到自然结束，不强制结束。

## 正常重跑与历史任务

正常 `Run.bat` 和普通 `apply` 每次使用新的运行记录，根据当前软件与环境判断工作，不继承旧成功或旧失败作为安装结论。内部 `FreshRun` 表示这条正常重跑路径。

历史记录中的重启要求与真实安装超时仍然有效：同一台电脑、同一账户、同一次 Windows 启动期间不叠加新的安装；重启后再检查当前状态。历史记录本身保留。

```powershell
.\whinset.ps1 status
.\whinset.ps1 recover
.\whinset.ps1 recover -Retry
```

`recover` 供查看和接续同版本任务，显式旧 `-DataRoot` 调用也保留兼容执行方式。普通使用直接重新打开本版入口即可。风险及验证范围见 [README](../README.md#风险与适用边界) 与 [VALIDATION](../VALIDATION.md)。
