# 重试与日志

双击 `Run.bat` 后输入 **3** 打开日志目录。先看最近一次的 `session.log`；同目录 `result.json` 的 `Results` 包含软件和配置保存的逐项结果。菜单打不开时运行：

```powershell
.\Run.bat -Mode logs
```

## 普通失败后

修正实际错误，例如恢复网络，然后重新双击本版 `Run.bat`。每次正常运行会重新识别已有软件，并检查所选环境，保留可用版本，处理剩余事项。历史任务中写过“失败”不代表现在尚未安装，不必据此先卸载。

2.4.1 起修复的 Notepad3 路径识别、Python 参数冲突与已有运行环境整理继续保留；2.4.3 的 fnm/uv 正常版本链接修复也保留。2.5.1 读取已有设置并只维护完整的 `settings.json`，旧配置和旧任务记录留在原处。

## 重启、超时和授权

提示需要重启，或真实安装进程超时尚无法确认结束时，先保存工作并重启 Windows，再运行主入口。同一次 Windows 启动期间重复点击不会绕过该要求，也不会叠加新的安装进程。普通验证或配置失败不会仅因错误文字含有“超时”就被当作安装器超时。

Windows 管理员授权被取消时返回 `4`，重新运行会再次请求正常 UAC（管理员授权弹窗）。若管理员进程结果缺失，先查看本次错误和实际安装器状态；最终结果不会把缺失的执行证据计为成功。

软件安装服务仍不可用时，按结果显示的官方 Microsoft Store 链接安装或更新“应用安装程序”，完成后重新运行。

## 同版本任务接续

需要接续指定历史任务时使用：

```powershell
.\whinset.ps1 recover
.\whinset.ps1 recover -RunId "实际任务编号" -Retry
```

用 `status` 查询实际任务编号。此入口保留给同版本任务；升级到 2.5.1 后，正常使用本版 `Run.bat` 或 `apply`，依据当前环境生成新记录。旧 `Start-Whinset.cmd` 和显式 `-DataRoot` 接口继续兼容。

目录实际无法读写、完整设置损坏或磁盘绑定不匹配时，按日志中的具体路径处理。无需为正常已有 `D:\apps` 手工接管共享父目录权限。涉及卸载、系统改动和恢复范围的说明集中在 [README](../README.md#风险与适用边界)。

## 只读检查、恢复重试与重启（3.0.0-beta.1）

- `whinset.ps1 recover -Json` 是**只读**恢复检查：返回是否可恢复与建议，不修改状态、不启动安装。自定义状态目录需同时传 `-StateDirectory <路径>`。GUI 结果页的 `Recover inspect 恢复检查（只读）` 按钮严格调用这一模式，**绝不**从 GUI 自动触发恢复重试。
- 确认输出无误后由人工在 CLI 执行 `whinset.ps1 recover -RunId "<RunId>" -Retry`（必要时加 `-StateDirectory`）。如果上次运行以 `3010`（需要重启）结束，先保存工作并重启 Windows，再运行 `recover -Retry` 或重新执行已审阅的 `apply`（`apply` 每次都会重新识别已装软件，已验证项不会盲目重装）。
- 跨版本任务不重放：可信计划门（`Get-WhinsetTrustedPlan`）要求计划中的 `WhinsetVersion` 与当前版本一致。`v3.0.0-alpha.1` 生成的计划不能在 `3.0.0-beta.1` 下恢复或重放，请升级后重新生成计划。
- Whinset 不创建开机自启任务或计划任务来自动续跑安装；所有恢复步骤都在用户显式调用后发生。

## 可复现预设（Preset）与恢复的区别

预设（`preset.json` 或完整 `settings.json`）描述**期望的软件选择与目录布局**，是跨机器、跨版本迁移的正确载体；而 `recover` 面向**同一版本、同一台机器、同一账户**的未完成任务接续。

使用预设重建环境（详见 [GUI 指南](gui.md#可复现预设reproducible-presets) 与 [Agent 自动化指南](agent-automation.md)）：

1. 在源机器导出 `preset.json`（GUI `Export preset` 或手写符合 `config/settings.schema.json` 的文件），并在外部记录其 SHA-256 与来源 `CatalogVersion`（例如 `3.0.0-beta.1`）。
2. 在目标机器核对非 C 盘路径、`ProtectedPaths` 与卷绑定 `Bindings`（卷身份不匹配会明确报错，不会静默改盘）。
3. 先生成新计划审阅：`whinset.ps1 plan -SettingsPath D:\path\preset.json -Json`。
4. 审阅无 Blockers 后再执行 `apply -SettingsPath ...` 或导入 GUI 走四阶段流程。

