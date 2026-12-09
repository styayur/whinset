# Whinset 2.5.1 使用指南

## 日常安装

完整解压到 D 盘后，用平时的 Windows 账户双击 `Run.bat`。原 `Start-Whinset.cmd` 继续兼容。

| 选择 | 操作 |
| --- | --- |
| 回车或 `1` | 安装 / 整理当前选择；首次为 Notepad3、7-Zip、Git、GitHub CLI、fnm、uv |
| `2` | 显示软件列表，输入编号、完整显示名称或软件键，逗号分隔 |
| `3` | 打开实际日志目录 |
| `Q` | 退出 |

例如自选 `Chrome，Bitwarden，ClashVerge，PowerShell7`。选择结束后直接执行；窗口显示当前步骤、逐项结果和日志位置。需要管理员权限时由 Windows 显示 UAC（管理员授权弹窗）。日常安装无需阅读计划或编辑配置。

支持指定安装位置的软件使用 `D:\apps`；其他软件采用厂商原生安装位置，缓存使用 `D:\cache`，Whinset 设置和记录使用 `D:\data\whinset`。已有 apps 内容和 user、driver 目录保留。完整路径与风险说明见 [README](../README.md)。

首次使用包内 `config/genesis.json`；之后以保存的 `settings.json` 为准，显式 `-SettingsPath` 优先。只有旧 `storage.json`、`development.json` 时自动读取，在执行时保存为完整设置，旧文件不改写。目录与卷身份仍在执行前检查。

## 查看结果与再次运行

先看窗口显示的 `session.log`，默认位于 `D:\data\whinset\logs\<时间-编号>`。同目录 `result.json` 保存最终退出码和逐项 `Results`，包含普通软件、WUTNet 和配置保存结果。菜单打不开时执行：

```powershell
.\Run.bat -Mode logs
```

普通单项失败保留错误并继续其他独立项；取消、拒绝 UAC、等待重启或安装进程超时会停止后续操作。修正普通失败的原因后，再次运行主入口即可重新检查当前环境，保留可用版本并补齐缺项。提示需要重启或安装超时时，先重启 Windows，再运行本版。

跨版本升级使用本版主入口。高级 `Run.bat -Mode recover` 仅接续同版本任务，按明确任务编号恢复见 [CLI 指南](cli.md)。

WinGet 未就绪时会自动请求 Microsoft App Installer 注册并复查；仍不可用时，窗口给出官方商店链接和下一步操作。

## 开发终端

完成部署后双击 `Open-DevShell.cmd`。它与受管 uv 命令读取同一份保存的设置，也兼容旧存储配置。常用检查：

```powershell
Get-Command uv, uvx, fnm
uv cache dir
uv python dir
fnm list
node --version
npm config get cache
```

uv 缓存默认在 `D:\cache\uv`，Python 在 `D:\apps\runtimes\Python`，Node.js 在 `D:\apps\runtimes\Node`，npm 缓存在 `D:\cache\npm`。项目原有锁文件和版本选择保留；2.4.3 对正常 fnm/uv 版本链接的目标检查继续保留。

已配置 fnm 和 Node.js 后，如需 pnpm，可运行：

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\scripts\Enable-Pnpm.ps1 -ConfigPath D:\data\whinset\settings.json
```

## 可选材料准备与接续

以下用于已有材料或安装阶段准备。普通桌面安装直接运行 `Run.bat`。

`Prepare-Whinset.cmd` 默认检查当前环境。需要准备固定 WUTNet 材料时执行：

```powershell
.\Prepare-Whinset.cmd -Mode prepare -Package WUTNet
```

从 E 盘复制已经备好的材料：

```powershell
.\whinset.ps1 genesis prepare -Package WUTNet -ArtifactDirectory E:\setup\whinset -Offline
```

桌面准备使用本机材料目录；OOBE（Windows 首次设置流程）使用独立的 `D:\Whinset-Prepare\genesis-<编号>`。完成后会报告 `handoff.json` 的实际路径。进入桌面后运行：

```powershell
.\Run.bat -HandoffPath "D:\Whinset-Prepare\genesis-实际编号\handoff.json"
```

将示例路径换成准备结果中的路径。接续保留原选择，重新检查当前环境和材料；显式传入新的 `-SettingsPath` 才替换其配置。复制并部署后可拔出 E 盘。更多材料操作见 [Foundation](FOUNDATION.zh-CN.md)。

## 高级入口与旧布局

`Run.bat -Mode plan` 查看当前选择的计划；`-Mode apply` 直接执行当前保存的选择（首次为默认六项）。

`-Mode inspect` 和 `-Mode prepare` 使用 `-SettingsPath` 指定的文件；省略时使用随包的 `config/genesis.json`，不读取已保存的桌面偏好。

`Run.bat -Legacy` 保留旧向导。CLI 显式 `-DataRoot D:\OldWhinset` 保持旧目录展开方式；只读迁移查看命令如下：

```powershell
.\whinset.ps1 migration plan -DataRoot D:\OldWhinset -SettingsPath .\config\genesis.json
```

用实际旧目录替换示例路径。命令列出目录对应关系和历史记录。配置、执行与验证边界以 [README](../README.md) 和 [VALIDATION](../VALIDATION.md) 为准。
