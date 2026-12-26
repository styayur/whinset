# Whinset

新装或重装 Windows 11 后，用 Whinset 找回熟悉的软件、开发环境和工作目录。它先检测已有软件，保留能复用的安装。支持自定义位置的软件优先使用非系统盘。

[稳定版下载](https://github.com/styayur/whinset/releases/latest) · [English](README.md) · [官网](https://styayur.github.io/whinset/)

## 从新电脑开始

1. 完成 Windows 初始设置，准备 Windows PowerShell 5.1、WinGet 1.8 或更高版本、网络和一块长期可用的非系统 NTFS 卷。先备份重要数据。
2. 日常使用推荐稳定版 **v2.6.0**。下载完整的 `Whinset-v2.6.0.zip`，解压到保留目录。双击 `Run.bat`，按 **2** 自选软件，按 **Q** 退出。
3. 核对选择再按回车部署。机器级操作按提示使用同一账户批准 UAC。按 **3** 查看日志。安装器返回成功后仍需验证实际结果。

## 用图形界面恢复工作环境

以下两版是**公开预发布**。下载对应完整包，使用 `Get-FileHash` 对照 `SHA256SUMS.txt`。单独解压，双击 `Whinset-GUI.cmd`。这两个版本尚未签名，真实部署验收[仍在延期](https://github.com/styayur/whinset/issues/44)。

| 版本 | 使用场景 | ZIP |
| --- | --- | --- |
| [Habitation · v3.0.0-rc.1](https://github.com/styayur/whinset/releases/tag/v3.0.0-rc.1) | 选择软件并审阅部署计划 | `Whinset-v3.0.0-rc.1.zip` |
| [Topology · v3.1.0-beta.1](https://github.com/styayur/whinset/releases/tag/v3.1.0-beta.1) | 包含上述功能，另有目录蓝图与环境快照 | `Whinset-v3.1.0-beta.1-windows.zip` |

叠加基础、开发、AI 或工程环境，手动调整勾选。使用“保存为我的环境”记住选择，或导出纯软件预设带到下一台机器。导入只改变勾选。进入审阅页后自动生成计划，核对操作、路径和权限，确认后再部署。结果页可查看失败原因、打开日志或复制脱敏统计。

## 初始化非系统盘目录

Topology 中打开 **设置 → 工作空间**。选择磁盘和用途，添加布局，双击路径修改名称或取消勾选。预览操作，确认后仅创建缺少的目录和父目录。可以单独初始化，无需选择软件。目录冲突或磁盘身份变化时，请重新检查蓝图。不会自动迁移文件、重定向 Windows 用户目录或改动分区。[目录示例与 CLI](docs/workspace.md)

## 存储模型

默认应用目录为 `D:\apps`，状态目录为 `D:\data\whinset`，缓存位于 `D:\cache`。D 盘仅为示例。软件部署以经过验证的存储配置为准。可选归档盘可以离线。工作空间蓝图与软件存储设置分开管理。

## 风险与边界

第三方安装器可能改动服务、启动项、注册表和 PATH，也可能写入系统盘。没有通用自动回滚。Whinset 不自动卸载软件、清除用户文件或强制重启。分享日志或快照前请检查个人路径与软件清单。升级请保留旧目录，解压到新目录，重新审阅计划。旧版运行需要恢复时使用原版本。

[图形界面](docs/gui.md) · [命令行](docs/cli.md) · [配置](docs/configuration.md) · [诊断与恢复](docs/recovery.md) · [架构](docs/script-boundaries.md) · [Agent](docs/agent-automation.md) · [安全模型](docs/security-model.md) · [验证](VALIDATION.md) · [变更记录](CHANGELOG.md)

[MIT](LICENSE) © 2026 styayur。第三方软件保留各自许可证，发行包不分发第三方安装器。
