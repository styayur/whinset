<div align="center">

# Whinset

**面向 Windows 11 的装机与环境整理工具：解压、双击、回车，保留已有软件，只补缺项。**

[![Latest release](https://img.shields.io/github/v/release/styayur/whinset?display_name=release&label=release)](https://github.com/styayur/whinset/releases/latest)
[![License: MIT](https://img.shields.io/badge/license-MIT-blue.svg)](LICENSE)
[![Platform](https://img.shields.io/badge/platform-Windows%2011-0078D6?logo=windows&logoColor=white)](#系统要求)
[![PowerShell](https://img.shields.io/badge/PowerShell-5.1%2B-5391FE?logo=powershell&logoColor=white)](#系统要求)
[![PowerShell regression tests](https://github.com/styayur/whinset/actions/workflows/test.yml/badge.svg)](https://github.com/styayur/whinset/actions/workflows/test.yml)

[快速开始](#快速开始) · [功能特性](#功能特性) · [工作原理](#工作原理) · [存储模型](#存储模型) · [软件目录](#软件目录) · [验证状态](#验证状态) · [风险与边界](#风险与边界) · [版本发布](#版本发布) · [文档](#文档)

</div>

> **English:** Whinset is a deterministic Windows 11 provisioning tool. Extract the full ZIP, double-click `Run.bat`, press Enter. It keeps software that is already installed, installs only what is missing, prefers `D:` for everything that supports a custom location, and writes structured logs you can actually read. See [Releases](https://github.com/styayur/whinset/releases) for the download bundle.

---

> [!IMPORTANT]
> **仓库与版本状态**
>
> 当前 `main` 分支源码基线为 `v2.0.0-rc.2`。`v2.1.0-reinstall.1` 至 `v2.5.3` 是本轮本地交付形成的开发线，以 [Releases](https://github.com/styayur/whinset/releases) 中的完整 ZIP 为交付物；各版本变化、验证范围与未运行项目见 [docs/releases](docs/releases) 和包内 `VALIDATION.md`。静态检查、回归测试与 Windows 实机验收在文档中严格区分，未执行的项目不会标为通过。

## 为什么是 Whinset

装机脚本通常把“下载一堆软件”当成目标，Whinset 关心的是**装机之后能不能长期维持**：

- **保留已有环境。** 已安装且可验证的软件直接复用，不因为上一次某个验证阶段失败就重装整个软件。
- **精确软件身份。** 每个条目使用稳定 Key 和精确的 WinGet `Source/ID`，不靠显示名称模糊匹配。
- **能放 D 盘就放 D 盘。** 支持自定义位置的软件、运行时、缓存、项目与状态全部落到 D 盘；不支持自定义位置的软件使用厂商正常安装方式，不伪称路径已迁移。
- **单项失败不拖垮全局。** 独立软件失败后继续处理其他项目；依赖失败才阻断下游任务。
- **失败必须可观察。** 启动即建日志，记录阶段、命令、退出码、错误详情和恢复信息。
- **不绕过安全校验。** WinGet 哈希失配或 Authenticode 签名无效时，不会以关闭校验的方式强行安装。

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

1. 从 [最新 Release](https://github.com/styayur/whinset/releases/latest) 下载完整 ZIP，例如 `Whinset-v2.5.3.zip`，解压到一个**会长期保留**的目录，如 `D:\setup\whinset-2.5.3`。
2. 双击 `Run.bat`。
3. 按提示操作：按回车安装 / 整理当前选择；输入 `2` 自选软件；输入 `3` 查看日志；输入 `Q` 退出。需要机器级权限时，按 Windows 的 UAC 提示授权。

主界面示例：

```text
Whinset 2.5.3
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

遇到问题时，把本次运行的 `session.log` 和 `result.json` 一并提供。

## 功能特性

| 能力 | 说明 |
| --- | --- |
| 单一入口 | `Run.bat` 负责选择 Windows PowerShell 5.1、转发参数、保持窗口并返回退出码；内部仍保持模块化 PowerShell 内核 |
| 软件选择 | 稳定 Key、Profile 与 Group 组合；默认六项为 Notepad3、7-Zip、Git、GitHub CLI、fnm、uv |
| 已有软件复用 | 通过 WinGet 身份、注册信息或已知可执行文件确认已有程序，不自动升级或卸载 |
| 存储整理 | SplitRoots：软件、运行时、工具、数据、缓存、临时文件、项目、状态分别落到 D 盘 |
| 安装后验证 | 区分“安装器成功”“软件已存在”“路径符合策略”“命令运行通过”，不合并成单一成功布尔值 |
| 受控提权 | 需要时通过 Windows UAC 启动受控 Elevated Worker，绑定 RunId、PlanHash、用户 SID、机器身份和一次性 nonce |
| 特殊软件适配 | Sysinternals、OpenJDK 21、Miniforge、Rustup、Go、uv/Python、fnm/Node 使用专门部署与验证逻辑 |
| 网络恢复 | Sysinternals 使用 .NET HTTP 流式下载、Range 续传、ETag/Last-Modified 一致性与 ZIP 完整性检查 |
| 可观察失败 | 启动早期建立日志；错误详情写入 `result.json` 与 `session.log`，控制台只显示必要信息 |

## 工作原理

```mermaid
flowchart TD
    A[用户双击 Run.bat] --> B[Start-Whinset.ps1]
    B --> C[Session-Log.ps1：立即初始化日志]
    C --> D[Start-GenesisWizard.ps1：菜单与选择]
    D --> E[Whinset 模块 / Invoke-Whinset]
    E --> F[读取设置与软件目录]
    F --> G[发现已有软件和环境]
    G --> H[检查存储、系统和 WinGet]
    H --> I[生成并验证操作计划]
    I --> J[用户权限操作]
    I --> K[必要时请求 UAC]
    K --> L[受控 Elevated Worker]
    J --> M[安装后验证与环境配置]
    L --> M
    M --> N[session.log + result.json]
```

`Run.bat` 只是稳定、低复杂度的启动层，实际安装、发现、配置和状态处理由 `src/Whinset/` 下的模块完成。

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

## 软件目录

`config/packages.json` 当前包含 **34 个唯一软件 Key**。一个软件可以属于多个组，各组数量不能相加当作唯一软件数量。

| 分组 | 软件 |
| --- | --- |
| Core | Notepad3、7-Zip |
| Developer | PowerShell 7、Git、GitHub CLI、uv、Windows Terminal、fnm |
| AI | ChatGPT Desktop、OpenAI Codex CLI |
| Engineering | R、RStudio、FreeCAD、Miniforge |
| Personal | Clash Verge Rev、HiBit Uninstaller、Chrome、PixPin、LibreHardwareMonitor、CrystalDiskInfo、CrystalDiskMark、Sysinternals Suite、Process Explorer、Steam、PotPlayer、Thorium |
| Optional | Postman、OpenJDK 21、Go、Rustup、MinGW-w64 GCC、R、RStudio、FreeCAD、Zed、Miniforge、Git LFS |
| Foundation | Clash Verge Rev、PowerShell 7、Bitwarden |

常用 Profile：

| Profile | 组 | 用途 |
| --- | --- | --- |
| `custom` | 空 | 仅安装明确选择的软件 / 组 |
| `minimal` | Core | Notepad3 + 7-Zip |
| `developer` | Core + Developer | 基础编辑、压缩、Git、GitHub CLI、fnm、uv、PowerShell 7、Windows Terminal |
| `ai` | Core + AI | 基础软件与 AI 桌面 / CLI |
| `engineering` | Core + Engineering | 工程与科学计算软件 |
| `foundation` | Foundation | PowerShell 7、Clash Verge、Bitwarden |
| `full` | 所有组 | 完整目录，必须主动选择 |

依赖关系是真实依赖（例如 Git LFS 需要 Git、RStudio 需要 R），与预设打包是两件不同的事。依赖循环、未知 Key 和冲突会在执行前被拒绝。

### 特殊环境适配

| 能力 | 关键边界 |
| --- | --- |
| Python / uv | uv 管理 Python 版本与依赖，缓存固定到 D 盘；受管 `uv`/`uvx` 入口检查缓存与临时路径 |
| Node.js / fnm | fnm 管理 Node 版本，运行前验证 Node/npm 的真实路径与会话 PATH |
| Miniforge / Conda | 优先使用安装根目录 `python.exe -m conda` 或 `Scripts\conda.exe`，不从 `pkgs` 缓存目录挑选临时启动器 |
| Go | 验证 `go version`，配置 GOPATH、GOMODCACHE、GOCACHE 等 D 盘路径 |
| Rust | Rustup 使用受管 `CARGO_HOME` / `RUSTUP_HOME`，验证 `rustc` 与 `cargo` |
| OpenJDK 21 | 只有 `D:\apps\OpenJDK21` 中的 Java 21 通过验证才满足分目录目标；C 盘旧 JDK 保留，不作为活动 `JAVA_HOME` |
| Sysinternals Suite | 微软官方 ZIP；流式下载、Range 续传、ETag/Last-Modified、ZIP 完整性与 Authenticode 签名验证 |
| WUTNet | 固定版本脚本能力，不是 WinGet 包；校园网账号登录与认证按独立流程处理 |

## 验证状态

文档严格区分三类证据：**实现事实**（源码 / 配置可直接确认）、**自动化检查**（解析、回归、ZIP 校验）、**实机验收**（真实 Windows 环境执行）。

| 版本 | 自动化检查 | Windows 实机 |
| --- | --- | --- |
| 2.2.0 | 39 项静态 ZIP / 配置检查通过 | 未运行 |
| 2.3.0 | 378 项回归通过；Windows 专属 22 项未运行 | 首次运行被 `D:\apps` 上级目录 ACL 检查阻断 |
| 2.4.0 | 429 项通过，0 失败，3 跳过，22 未运行 | 未运行 |
| 2.4.1 | 508 项通过，0 失败，3 跳过，22 未运行；63 个 PowerShell 文件解析通过 | 未运行 |
| 2.4.2 | 新用例未执行（构建容器无 PowerShell） | 未运行 |
| 2.4.3 | 回归与语法解析通过 | 未运行；后续实机日志暴露 Conda、Rustup、Sysinternals 问题 |
| 2.5.0 | 617 项回归通过（Linux PowerShell 7.5.4） | 未运行 |
| 2.5.1 | 640 项回归通过 | 未运行 |
| 2.5.2 | 22 项最终包检查通过；47 文件用户包 | 发现 Sysinternals HTTP EOF 与 Java C/D 盘判断问题 |
| 2.5.3 | 20/20 源码级检查通过；47 文件 ZIP 的 CRC、路径与回读检查通过 | 用户侧验收通过：Sysinternals 部署与签名、D 盘 OpenJDK 21 运行、`JAVA_HOME` 指向 D 盘且 C 盘旧 JDK 保留 |

2.5.3 的三项实机证据来自交付后单独执行的验收脚本：

- `D:\apps\SysinternalsSuite` 存在，扫描到 151 个 EXE / 151 个二进制文件，Microsoft Authenticode 签名异常数为 0；原始 ZIP 可读取，约 357.3 MiB、164 个条目。
- `D:\apps\OpenJDK21\release` 显示 `JAVA_VERSION=21.0.13.1`，`java.exe -version` 与 `javac.exe -version` 成功。
- Machine、User 和当前 Process 的 `JAVA_HOME` 均为 `D:\apps\OpenJDK21`，PATH 实际解析到 D 盘副本；`C:\Program Files\Microsoft\jdk-21.0.13.103-hotspot` 仍存在并可用。

**这不等同于全部软件、完整 UAC、WinGet 与重启流程已在所有 Windows 11 版本完成端到端认证。** 仍待验收的项目见 [开发文档 §10.3](Whinset-Development-Document.zh-CN.md) 与各版本 `VALIDATION.md`。

## 风险与边界

- 仅从软件厂商或 WinGet 官方源获取安装材料；下载校验不匹配时不会关闭哈希或签名验证。
- 不自动卸载已有软件，不自动删除用户文件，不对整个共享目录递归重设 ACL。
- 不承诺所有安装器都服从指定安装目录；不支持自定义位置的软件使用厂商正常方式，路径可能记录为 `Unknown` 或 `OutsidePolicy`。
- 不自动重启 Windows；需要重启的项目会记录并等待用户完成重启。
- 不承诺通用自动回滚；第三方安装器可能改变服务、注册表、PATH、启动项等系统状态，恢复需按具体软件处理。
- 需要管理员权限时只使用 Windows 原生 UAC，不收集或保存管理员密码，不支持不同用户凭据执行原用户任务。
- 安装阶段准备与桌面接续能力不等于完整的 WinPE/OOBE 自动装机认证。

## 版本发布

| 版本 | 日期 | 主题 | 状态 |
| --- | --- | --- | --- |
| [v2.5.3](https://github.com/styayur/whinset/releases/tag/v2.5.3) | 2026-12-08 | Sysinternals 流式下载与续传；OpenJDK C/D 盘分离 | 最新版本 |
| [v2.5.2](https://github.com/styayur/whinset/releases/tag/v2.5.2) | 2026-12-08 | Miniforge 启动器、Sysinternals/OpenJDK 官方 ZIP；47 文件用户包 | |
| [v2.5.1](https://github.com/styayur/whinset/releases/tag/v2.5.1) | 2026-12-08 | Conda 变量冲突、Rustup 定向发现、WinGet 哈希失配重试 | |
| [v2.5.0](https://github.com/styayur/whinset/releases/tag/v2.5.0) | 2026-12-08 | 统一 `Run.bat`、设置与执行流程 | |
| [v2.4.3](https://github.com/styayur/whinset/releases/tag/v2.4.3) | 2026-12-08 | fnm/uv 目录链接修复 | |
| [v2.4.2](https://github.com/styayur/whinset/releases/tag/v2.4.2) | 2026-12-08 | 不支持自定义目录的软件改用厂商原生安装 | |
| [v2.4.1](https://github.com/styayur/whinset/releases/tag/v2.4.1) | 2026-12-08 | Notepad3 识别、uv 参数、日志编码与堆栈修复 | |
| [v2.4.0](https://github.com/styayur/whinset/releases/tag/v2.4.0) | 2026-12-08 | 轻量减法：移除 APPLY 口令与过度权限门禁 | |
| [v2.3.0](https://github.com/styayur/whinset/releases/tag/v2.3.0) | 2026-12-08 | Genesis：SplitRoots 存储与卷身份 | 预发布 |
| [v2.2.0](https://github.com/styayur/whinset/releases/tag/v2.2.0) | 2026-12-08 | Foundation：基础软件与开发环境整合 | 预发布 |
| [v2.1.0-reinstall.1](https://github.com/styayur/whinset/releases/tag/v2.1.0-reinstall.1) | 2026-12-07 | 重装向导与非 C 盘存储整理 | 预发布 |

完整变更记录见 [CHANGELOG.md](CHANGELOG.md)。

## 开发与贡献

```powershell
# 运行测试（需要 PowerShell 7）
pwsh -NoProfile -File .\tests\Run-Tests.ps1

# 构建本地交付包
pwsh -NoProfile -File .\scripts\Build-Release.ps1 -Version v2.5.3 -LocalBundle -OutputDirectory .\dist
```

- 新增软件：在 `config/packages.json` 增加唯一稳定 Key、精确 `Source/Id`、发现规则、部署位置和验证条件，并在 PowerShell 5.1 与 7 下验证安装、复用与重复运行。
- 新增运行环境：使用专用配置器区分“软件已安装”和“开发环境已可用”，并在新进程 / 新终端中验证。
- 新增官方便携材料：限定官方 HTTPS 主机，使用 `.partial` 暂存与续传身份校验，完成长度 / 摘要 / 签名验证后再部署。
- 修改存储、提权、下载器或状态模型时，必须同步更新 README、版本说明、验证记录与开发文档。

贡献前请阅读 [CONTRIBUTING.md](CONTRIBUTING.md) 与 [SECURITY.md](SECURITY.md)。

## 文档

- [开发文档（中文）](Whinset-Development-Document.zh-CN.md)：架构、存储模型、安装机制、验证与验收记录
- [版本说明](docs/releases)：各版本变化、验证范围与未运行项目
- [变更日志](CHANGELOG.md)
- [安全模型](docs/security-model.md)
- [CLI 参考](docs/cli.md)
- [配置参考](docs/configuration.md)

## 许可证

[MIT](LICENSE) © 2026 styayur。第三方软件仍受其各自许可证约束；本仓库不分发第三方安装包。
