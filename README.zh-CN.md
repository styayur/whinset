# Whinset

**Whinset — Windows Workspace Provisioning System（Windows 工作区供应系统）**：确定性 Windows 11 部署计划、精确软件包标识与同账户一次 UAC 协同执行。复用已验证的软件，补齐缺项——不是包管理器前端，也不是系统“优化器”。

[下载完整 ZIP](https://github.com/styayur/whinset/releases/latest) · [English](README.md)

## 快速开始

### 系统要求

| 项目 | 要求 |
| --- | --- |
| 操作系统 | Windows 11（桌面环境，完成 OOBE 后运行） |
| PowerShell | Windows 自带 PowerShell 5.1，无需要求 PowerShell 7 |
| 包管理器 | WinGet 1.8+；缺失时可自动准备 Microsoft App Installer，或按提示从 Microsoft Store 安装 |
| 存储 | 持久数据使用非系统 NTFS 卷（默认 `D:`） |
| 网络 | 安装时在线访问软件源；E 盘离线材料为可选来源 |

### 三步运行

1. 从 [最新 Release](https://github.com/styayur/whinset/releases/latest) 下载完整 ZIP，例如 `Whinset-v2.6.0.zip`，解压到一个**会长期保留**的目录，如 `D:\setup\whinset-2.6.0`。
2. 双击 `Run.bat`。
3. 按提示操作：按回车安装 / 整理当前选择；输入 `2` 自选软件；输入 `3` 查看日志；输入 `Q` 退出。需要机器级权限时，按 Windows 的 UAC 提示授权。

### 稳定版与预发布版本

- **稳定版 Latest —— `v2.6.0`（推荐日常使用）**：从 [最新 Release](https://github.com/styayur/whinset/releases/latest) 下载 `Whinset-v2.6.0.zip`，解压后双击 `Run.bat`。
- **预发布 Beta —— `v3.0.0-beta.2`（Consolidation）**：GitHub 公开 **Prerelease**，**不会**把 `Latest` 从 `v2.6.0` 抢走。从[标签发布页](https://github.com/styayur/whinset/releases/tag/v3.0.0-beta.2)下载 `Whinset-v3.0.0-beta.2-windows.zip`（并用随附 `SHA256SUMS.txt` 核对哈希），解压到非系统目录后双击 `Whinset-GUI.cmd`。原生 WPF 界面把全部 CLI 调用（doctor/plan/status/cancel/recover/storage）改为后台子进程异步引擎（不阻塞窗口、按类去重、超时如实终止并显示、计划随配置/选择变更自动作废），Storage 页可编辑草稿并按与 `plan`/`apply` 完全相同的规则校验路径与实时卷身份（绝不静默回退 C 盘；确认后仅替换 `Storage` 段、原子写入保留 `.bak`、保存后计划作废），新增独立 **恢复 Recovery** 页（只读重测、确认后同版本 `recover -Retry`），主流程为 **选择 Select → 审阅 Review → 执行 Execute → 结果 Result → 恢复 Recovery** 五阶段。脚本与压缩包**未做 Authenticode 代码签名**；GUI 内真实安装、真实 UAC 弹窗点击、干净机端到端安装、把存储设置保存到日常生效配置、卷热插拔重验与重启续跑在[验收矩阵](docs/acceptance/windows-v3.0.0-beta.2.json)中如实标为 **NOT RUN**。
- 上一预发布 `v3.0.0-beta.1`（Orchestration，资产名 `Whinset-v3.0.0-beta.1-windows.zip`）引入四阶段界面、12 领域可靠性审计与 Agent 自动化文档；更早的 `v3.0.0-alpha.1`（Manifestation，资产名 `Whinset-v3.0.0-alpha.1.zip`）首次引入六标签 WPF 界面。由于可信计划的版本门校验，beta.1/alpha.1 保存的计划不能在 beta.2 上直接重放（请重新 `plan` 或使用预设）。GUI 与 `Run.bat`、CLI 并存，不执行导入的配置文件，也不强制结束正在运行的安装器。详见 [GUI 指南](docs/gui.md)、[安装可靠性审计](docs/install-reliability.md)与 [Agent 自动化指南](docs/agent-automation.md)。

- **项目状态（2026-12-26）**：3.0 开发周期已收口。`v3.0.0-beta.2` 是本周期**最后一个公开预发布**，项目进入低频维护阶段，不再规划 Alpha/Beta/RC 或短期功能版本。验收矩阵中 8 项 NOT RUN 实机验收（真实安装、UAC 点击、干净机端到端、重启续跑、热插拔换卷、代码签名、网络分支测试）归并至长期维护 Issue [#44](https://github.com/styayur/whinset/issues/44) 集中跟踪。

主界面示例：

```text
Whinset 2.6.0
软件：D:\apps    缓存：D:\cache
当前选择：Notepad3, SevenZip, Git, GitHubCLI, fnm, uv
  1  安装 / 整理当前选择（回车）    2  自选软件    3  查看日志    Q  退出
保留已有软件，补齐缺项。
```

再次运行不是机械重放旧命令，而是重新检查当前机器状态：已安装且可验证的软件保留，缺失的才安排安装。

### 日志

每次运行使用独立时间戳目录：

```text
D:\data\whinset\logs\20261208-232144-0ef37ca0\
    session.log    # 人类可读：启动、菜单、进度、安装器输出、错误详情
    result.json    # 结构化：总体状态、退出码、逐项结果、阶段、恢复信息
```

遇到问题时，先移除个人信息，再把本次运行的 `session.log` 和 `result.json` 一并提供。

## 存储模型

默认 `config/genesis.json` 使用 SplitRoots 布局：

| 角色 | 默认路径 | 用途 |
| --- | --- | --- |
| Apps | `D:\apps` | 普通软件本体 |
| Runtime | `D:\apps\runtimes` | Python、Node 等受管运行环境 |
| Tools | `D:\apps\tools` | 开发工具、命令入口 |
| Data | `D:\data` | 应用长期数据 |
| State | `D:\data\whinset` | 配置、状态、日志与报告 |
| Cache | `D:\cache` | uv、pip、npm、Conda 等缓存 |
| Artifacts | `D:\cache\whinset\artifacts` | 下载与离线安装材料 |
| Temp | `D:\temp\whinset` | 任务临时文件 |
| Projects | `D:\work` | 用户项目工作区 |
| Cli | `D:\apps\whinset` | 可选的 Whinset CLI 入口 |

边界说明：

- 软件目录与 Whinset 状态目录分离；把状态写入 `D:\data\whinset` 不会把软件装进该目录。
- `D:\apps` 可以已有 Clash Verge、Geek 等软件；`D:\user`、`D:\driver` 在 `ProtectedPaths` 中受保护。
- 不对共享父目录递归设置权限，不删除未知内容；重解析点 / 符号链接等路径重定向会被拒绝。
- 分目录模式不仅保存盘符，还绑定卷身份；D 盘缺失或被替换时相关操作停止，不静默回退到 C 盘。
- E 盘只作为可断开的安装材料、备份与归档来源（`RequiredForDailyUse=false`），日常软件、代理、项目、运行环境和日志不依赖 E 盘常连。
- C 盘策略是“可控路径尽量不用 C”，不是整机零写入；Windows、WinGet 元数据和不支持迁移厂商组件仍可能写入系统盘。

## 风险与边界

- 仅从软件厂商或 WinGet 官方源获取安装材料；下载校验不匹配时不会关闭哈希或签名验证。
- 不自动卸载已有软件，不自动删除用户文件，不对整个共享目录递归重设 ACL。
- 不承诺所有安装器都服从指定安装目录；不支持自定义位置的软件使用厂商正常方式，路径可能记录为 `Unknown` 或 `OutsidePolicy`。
- 不自动重启 Windows；需要重启的项目会记录并等待用户完成重启。
- 不承诺通用自动回滚；第三方安装器可能改变服务、注册表、PATH、启动项等系统状态，恢复需按具体软件处理。
- 需要管理员权限时只使用 Windows 原生 UAC，不收集或保存管理员密码，不支持不同用户凭据执行原用户任务。
- 安装阶段准备与桌面接续能力不等于完整的 WinPE/OOBE 自动装机认证。

## 文档

- [验证记录](VALIDATION.md)

- [开发文档（中文）](Whinset-Development-Document.zh-CN.md)：架构、存储模型、安装机制、验证与验收记录
- [版本说明](docs/releases)：各版本变化、验证范围与未运行项目
- [变更日志](CHANGELOG.md)
- [安全模型](docs/security-model.md)
- [CLI 参考](docs/cli.md)
- [配置参考](docs/configuration.md)
- [GUI 指南](docs/gui.md) · [安装可靠性审计](docs/install-reliability.md) · [Agent 与自动化集成](docs/agent-automation.md)

## 许可证

[MIT](LICENSE) © 2026 styayur。第三方软件仍受其各自许可证约束；本仓库不分发第三方安装包。
