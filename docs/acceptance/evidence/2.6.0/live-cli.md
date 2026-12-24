# 2.6.0 实机 CLI 观察记录（已脱敏）

观察日期：2026-12-24。主机：Windows 11 10.0.26300 x64 开发者主机（主机名不记录）。以下是对实际执行结果的脱敏描述，不包含会话捕获原文。

- `whinset version` 返回 `Whinset 2.6.0`，退出码 0。
- `whinset contract -Json` 返回 ContractVersion 1、EventProtocolVersion 1、15 个命令、13 个事件名、10 种逐项状态与 7 个退出码，退出码 0。
- `whinset plan -Package Git -Json -EventsPath <临时目录>\events.jsonl` 退出码 0；事件文件按顺序包含 `session.started`、`environment.checked`（检测到本机 WinGet 1.30.320 与一次待重启警告）、`package.detected`、`plan.generated`、`session.completed`；每行均为合法 JSON，UTF-8 无 BOM。
- `whinset cancel -Json` 对当前状态根的最新运行写入 `cancellation.json`，返回 `Ok=true` 与标记路径，退出码 0；重复请求返回 `AlreadyRequested=true`。
- 未调用真实安装器；未产生 UAC 提示。

未运行（保持 NOT RUN）：真实 WinGet 安装流程、真实 UAC 授权/拒绝、重启续跑、干净系统安装。
