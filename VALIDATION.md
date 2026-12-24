# Whinset 2.6.0 验证记录

本版从 2.5.3 源码继续，实现统一执行契约（`Contract`）、版本化 JSONL 实时事件协议（`-EventsPath`）、协作式取消（`whinset cancel`）与契约查询（`whinset contract`），并新增正式协议文档 `docs/interface-contract.md`。

## 源码级检查

- 版本常量、PowerShell 模块清单、Foundation 清单、软件目录版本和入口补全统一为 2.6.0。
- 事件协议只允许 13 种事件名与 4 级严重度；事件文件必须是 `events.jsonl`；路径含控制字符时拒绝；写入失败只记录诊断信息，不中断运行。
- 契约逐项状态只允许十种取值；安装器成功与验证失败分别保留，`InstalledUnverified` 与 `Verified` 明确区分。
- 取消只写运行目录内 `cancellation.json` 标记；调度前检查；不结束任何安装器进程；重复请求幂等。
- 不修改既有 `-Json` 字段、`operations.jsonl`、计划 schema 3、状态 schema 1、退出码规则与一次 UAC 编排。

## 本次可执行检查（2026-12-24，真实 Windows 11 10.0.26300 开发机）

| 套件 | Windows PowerShell 5.1 | PowerShell 7.7.0 |
| --- | --- | --- |
| `tests/Run-Tests.ps1` | 30 通过 / 0 失败 | 30 通过 / 0 失败 |
| `tests/Run-WhinsetTests.ps1` | 29 通过 / 0 失败 | 29 通过 / 0 失败 |
| `tests/Run-ContractTests.ps1` | 15 通过 / 0 失败 | 15 通过 / 0 失败 |
| `tests/Run-HardeningTests.ps1` | 27 通过 / 0 失败 / 0 未运行 | 27 通过 / 0 失败 / 0 未运行 |
| `tests/Run-ShellTests.ps1`（PS 5.1 / PS 7 / CMD / Git Bash × 4 用例） | 13 通过 / 0 失败（PowerShell 7 驱动） | 同左 |

证据文件：`docs/acceptance/evidence/2.6.0/test-results.json`。契约测试覆盖：事件协议字段与 UTF-8 无 BOM、数据键排序、无 BOM 事件流、无 sink 时不落盘、未知事件名/严重度拒绝、非原始值字符串化、契约状态映射（含"安装成功但验证失败"分支）、取消标记幂等与定位、`session.started` / `session.completed` 配对与 plan 事件顺序、`cancel` / `contract` 命令行为。

## 实机 CLI 观察（已脱敏）

- `version`、`contract -Json`、`plan -Package Git -Json -EventsPath <dir>\events.jsonl`、`cancel -Json` 在本机真实执行：退出码、事件顺序、WinGet 检测与取消标记行为符合协议；重复 `cancel` 返回 `AlreadyRequested=true`。
- 观察记录：`docs/acceptance/evidence/2.6.0/live-cli.md`。未调用真实安装器，未产生 UAC 提示。

## Windows 实机验收状态

以下项保持 **NOT RUN**（见 `docs/acceptance/windows-v2.6.0.json`）：

- 干净 Windows 11 上的真实 WinGet 安装流程。
- 真实同账户 UAC 授权/拒绝与管理员 worker。
- 重启续跑、安装器中断与恢复。
- 完整干净系统安装验收矩阵。

不得将本次可执行检查或实机 CLI 观察描述为上述实机验收已通过。

<!-- Native auto-merge validation, 2026-12-18. -->
