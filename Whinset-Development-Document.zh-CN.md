# Whinset 开发文档

**文档版本：** 1.0\
**对应代码基线：** Whinset 2.5.3\
**编写日期：** 2026-12-08\
**文档定位：** 项目开发、架构维护、版本演进与验收记录\
**许可证：** MIT

------------------------------------------------------------------------

## 1. 文档范围与版本基线

本文记录 Whinset 从早期 Windows 装机脚本、2.2.0 Foundation 基线，到
2.5.3
的产品目标、架构演进、存储模型、软件安装机制、环境配置、错误恢复和实际验收情况。

本文以本次交付的 `Whinset-v2.5.3.zip` 为当前实现基线。该压缩包包含 47
个文件，其中 32 个 PowerShell 脚本、4 个 JSON 配置、3 个 CMD
启动/兼容文件、1 个 BAT 入口、1 个 TXT 快速开始文件、3 个 Markdown
文档，以及模块清单、模块入口和许可证。压缩包 SHA-256：

``` text
05ee43dd75c9a30654a0377e1c3a7169187d3661c044ede6c797a808fd3e46d6
```

**重要的版本同步说明：** 截至 2026-12-08，公开 GitHub 仓库
`styayur/whinset` 的 `main` 分支 README 仍标注其源代码版本为
`v2.0.0-rc.2`。本文记录的 2.2.0---2.5.3
是本轮交付包与本地实机迭代形成的开发线。现有材料不能证明 2.5.3
已同步提交到公开仓库、创建 Git tag 或发布 GitHub Release。因此，本文是
2.5.3 交付线的技术文档，不代表公开仓库默认分支已经达到 2.5.3。

本文区分三种证据：

-   **实现事实：** 可以在 2.5.3 源码、配置和交付说明中直接确认。
-   **自动化检查：** 由脚本解析、静态检查、回归测试或 ZIP
    校验得到；不自动等于 Windows 实机成功。
-   **实机验收：** 在真实 Windows
    环境中运行安装、命令、签名或路径检查得到。仅对实际执行过的项目作通过声明。

## 2. 产品定位与设计原则

Whinset 是面向 Windows 11
的装机与环境整理工具。其目标不是让用户管理一套复杂的部署框架，而是让用户以最少操作完成软件安装、已有软件复用、开发环境配置和失败后的再次整理。

### 2.1 用户体验原则

1.  **单一入口、点击即用。** 解压完整压缩包，双击
    `Run.bat`，按回车执行当前选择；输入 `2` 自选软件，输入 `3`
    查看日志。
2.  **风险集中披露。** 软件安装、系统盘例外、权限、网络与恢复边界写入
    README；运行时不反复要求用户理解内部计划、路径对象或权限模型。
3.  **无额外第三方硬依赖。** 普通桌面入口使用 Windows 自带的 Windows
    PowerShell 5.1；不要求用户预先安装 PowerShell 7、Git、Python 或
    Node.js。软件安装仍需要 Windows/WinGet
    能力、网络以及必要时的管理员授权。
4.  **保留已有环境。**
    已安装且可验证的软件优先复用；不因上次某个验证阶段失败就重复安装整个软件。
5.  **单项失败不拖垮无关任务。**
    独立软件安装或配置失败后，继续处理其他无依赖关系的项目；依赖项失败则阻断其下游任务。
6.  **失败必须可观察。**
    启动早期就创建日志；记录执行阶段、错误、命令、退出码和必要的调用位置。
7.  **存储路径优先使用 D 盘。**
    对支持自定义位置的软件、受管运行环境、缓存、项目和 Whinset 状态使用
    D 盘；不承诺 Windows 或所有厂商软件完全不写 C 盘。
8.  **E 盘可拔除。** E
    盘只作为安装材料、离线资料、备份和归档介质，不作为日常代理、开发环境、日志或启动的硬依赖。
9.  **尊重用户已有目录。** 不递归接管
    `D:\apps`、`D:\user`、`D:\driver`，不自动清理其中的未知文件或已有应用。
10. **不绕过软件安全校验。** WinGet 哈希失配、官方 SHA-256 不匹配或
    Authenticode 签名无效时，不以关闭校验的方式强行安装。

### 2.2 明确的非目标与边界

-   不保证整台 Windows 对 C 盘零写入。Windows 自身、WinGet
    元数据、系统组件和不支持自定义安装位置的厂商组件仍可能使用系统盘。
-   不自动卸载已有软件，不自动删除用户文件，不对整个共享目录递归重设
    ACL。
-   不承诺所有安装器都服从指定安装目录；不支持自定义位置的软件使用厂商正常安装方式，并如实记录实际路径或路径未知状态。
-   不自动重启 Windows。需要重启的项目应记录并等待用户完成重启。
-   不承诺通用自动回滚。第三方安装器可能改变服务、注册表、PATH、启动项或其他系统状态；README
    必须说明具体恢复边界。
-   安装阶段准备与桌面接续能力不等于完整的 WinPE/OOBE
    自动装机认证。真实安装阶段、UAC、重启和设备适配仍须逐项实机验收。

## 3. 历次开发与关键决策

### 3.1 公开仓库的早期版本线

公开仓库历史显示，项目由 Windows 新电脑初始化脚本逐步发展为 Whinset：

  ---------------------------------------------------------------------
  阶段                               主要变化
  ---------------------------------- ----------------------------------
  初始 Windows setup 脚本            建立 Windows
                                     新电脑软件与环境初始化基础。

  v1.0.0                             形成 workstation provisioning
                                     system（工作站部署系统）。

  v1.1.0                             调整默认 WinUtil 与安装器组合。

  v2.0.0-rc.1                        引入 Whinset PowerShell 模块和
                                     CLI；软件目录采用稳定 Key 与精确
                                     Source/ID；引入依赖
                                     DAG、计划摘要、UAC
                                     worker、可恢复状态和 JSONL
                                     运行日志。

  v2.0.0-rc.2                        强化原用户身份边界、同用户
                                     UAC、一次性
                                     nonce、计划/状态校验、提权 worker
                                     快照和中断恢复。真实
                                     UAC、特权安装与重启仍需 Windows
                                     验收。
  ---------------------------------------------------------------------

公开历史可参考：

-   初始脚本：<https://github.com/styayur/whinset/commit/b8e9ea3d0b2074e16dd9b52d135ebf9ee0309cef>
-   v1.0.0：<https://github.com/styayur/whinset/commit/49c6198edfb1cd77d299f91756d597d017ee52f7>
-   v1.1.0：<https://github.com/styayur/whinset/commit/bb4a25bd3c1ca99e0a76b62ad02dfc74c394f041>
-   v2.0.0-rc.1：<https://github.com/styayur/whinset/commit/fc506e5c86c7ce716902687e62b7231d1d28472e>
-   v2.0.0-rc.2
    安全修复：<https://github.com/styayur/whinset/commit/d9dc7c68b6ef952ab4a7c9b3be54a5db9b10edd9>

### 3.2 本轮 2.2.0---2.5.3 交付线

  ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------
  版本           开发重点                                                                                                                         暴露的问题或验收状态
  -------------- -------------------------------------------------------------------------------------------------------------------------------- ----------------------------------------------------------------------------------------------
  **2.2.0        将 Foundation、开发环境和重装向导整合；默认软件清单与基础工具选择成形。                                                          采用单一 `DataRoot` 派生 `Programs/Runtime/Cache/Tools` 等目录；Foundation
  Foundation**                                                                                                                                    部分流程使用厂商默认位置，可能写入 C 盘。39 项静态归档检查通过，但 PowerShell 执行与 Windows
                                                                                                                                                  实机验收未完成。

  **2.3.0        将软件、运行环境、工具、数据、缓存、临时文件、项目和状态拆分为独立路径；增加卷身份绑定、已有软件识别、安装阶段准备和桌面接续。   378 项回归通过，但首次 Windows 实机执行被 `D:\apps` 上级目录 ACL
  Genesis**                                                                                                                                       检查阻断，且正式日志尚未初始化。证明静态测试无法替代真实 Windows 运行。

  **2.4.0**      轻量减法重构：移除运行时 `APPLY` 确认口令和过度权限门禁；启动即记日志；单项失败继续处理其他独立软件。                            修复共享目录权限检查过严、启动早期无日志、管理员进度回传和软件识别集合变量冲突等问题。报告为
                                                                                                                                                  429 项通过；Windows 专属项目仍需实机验证。

  **2.4.1**      修复 PowerShell `$Matches` 自动变量冲突、uv 参数互斥、日志中文编码和错误堆栈丢失；改善重复运行时的软件/运行环境复用。            报告为 508 项通过、63 个 PowerShell 文件解析通过。实机日志随后仍发现 Miniforge 启动器路径与
                                                                                                                                                  Sysinternals WinGet 哈希问题。

  **2.4.2**      让不支持自定义目录的软件采用厂商正常安装方式；Chrome 等不再因没有 D 盘安装路径而被阻止。                                         核心方向从"强制所有软件进入 D 盘"调整为"能指定时优先 D 盘，否则按厂商方式安装"。

  **2.4.3**      作为 2.5.0 重构基线，继续整合软件选择、路径和环境配置。                                                                          实机日志暴露 Conda 配置变量冲突、Rustup 安装成功后身份/位置验证失败，以及 Sysinternals
                                                                                                                                                  下载哈希失配。

  **2.5.0**      统一 `Run.bat` 用户入口、设置来源、安装流程和结果判定；再次运行按当前机器状态重新整理。                                          报告为 617 项通过。完整 Windows 安装器、UAC 和重启验收仍未完成。

  **2.5.1**      修复 Conda 配置变量、Rustup 定向发现，并在 Sysinternals 哈希失配时刷新 WinGet 源后重试。                                         实机仍出现 Conda 调用 `pkgs` 内部临时 Python、Sysinternals 哈希持续不匹配等问题。

  **2.5.2**      Miniforge 优先使用安装根目录 Conda 启动器；Sysinternals 改用微软官方 ZIP 和签名验证；OpenJDK 21 计划部署到 D                     实机确认 Miniforge、Go、Rust 配置成功；Sysinternals 出现 HTTP EOF；C 盘已有 Java
                 盘；最终用户包精简到 47 个文件。                                                                                                 被误判为满足目标，导致 D 盘 Java 未部署。

  **2.5.3**      Sysinternals 改为 .NET HTTP 流式下载、HTTP Range 断点续传、ETag/Last-Modified 版本一致性检查、ZIP 完整性与 Authenticode          20/20 源码级检查通过，47 文件 ZIP 检查通过。随后用户在真实 Windows 上手动验证 Sysinternals、D
                 验证；修正 OpenJDK C/D 盘副本判断。                                                                                              盘 Java、JAVA_HOME 和 C 盘旧 JDK，三个验收目标全部通过。
  ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------

### 3.3 关键设计转变

历次故障推动了四个重要决策：

1.  **从单一根目录转向 SplitRoots。**
    软件、运行环境、工具、数据、缓存、临时文件、项目和状态分别设置，避免"状态目录等于软件安装目录"。
2.  **从强制路径转向能力适配。** 安装器支持自定义位置时优先使用 D
    盘；不支持时采用厂商原生安装方式，不把路径策略变成阻断所有安装的硬门禁。
3.  **从相信历史结果转向检查当前状态。**
    "安装器成功""软件已存在""实际路径符合策略""运行验证通过"是不同事实，不能合并成一个成功布尔值。
4.  **从静态通过转向实机证据。** Windows PowerShell
    5.1、WinGet、UAC、真实下载、签名验证和重启行为必须在真实 Windows
    环境中验证。

## 4. 总体架构

### 4.1 用户入口与内部实现

用户只需要一个日常入口 `Run.bat`。BAT 负责选择 Windows PowerShell
5.1、转发参数、保持窗口和返回退出码；实际安装、发现、配置和状态处理由
PowerShell 完成。

``` mermaid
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

这不是把所有代码塞进一个 BAT。BAT 是稳定、低复杂度的启动层；PowerShell
模块保留内部职责拆分，便于维护、测试和处理 Windows 原生行为。

### 4.2 运行时和兼容性

-   `Run.bat` 启动 Windows PowerShell 5.1。
-   `src/Whinset.psd1` 声明 `PowerShellVersion = 5.1`，兼容 Desktop 与
    Core。
-   PowerShell 7 可作为用户选择的软件安装，但不是运行 Whinset
    日常入口的前置条件。
-   软件安装通常依赖 WinGet
    和相应软件源；离线材料仅在对应流程支持时使用。
-   需要机器级权限时使用 Windows 原生 UAC，不收集或保存管理员密码。

### 4.3 核心模块职责

  ----------------------------------------------------------------------------------------
  模块                      主要职责
  ------------------------- --------------------------------------------------------------
  `00-Constants.ps1`        版本、Schema、命令白名单、组名与退出码。

  `01-Utilities.ps1`        JSON、SHA-256、原子写入、日志事件、错误详情、机器/用户身份。

  `02-Catalog.ps1`          软件目录读取、Key/ID 解析、Profile/Group 选择、依赖排序。

  `02-PackageRules.ps1`     软件安装位置与部署规则解析。

  `03-Discovery.ps1`        注册信息、文件、可执行文件和已有工具发现。

  `03-Environment.ps1`      Windows、PowerShell、WinGet、软件源和重启状态检查。

  `03-Readiness.ps1`        WinGet 版本与当前用户注册就绪检查。

  `03-Reconcile.ps1`        保存设置的读取、兼容迁移与统一。

  `03-Storage.ps1`          SplitRoots 路径、卷绑定、目录边界、环境变量和缓存策略。

  `04-Security.ps1`         同机器/同用户、提权请求、nonce、计划与状态身份验证。

  `04-State.ps1`            运行状态、逐项结果、事件记录和最近运行索引。

  `05-Plan.ps1`             构建操作计划、依赖关系、计划摘要和可信计划校验。

  `06-Runner.ps1`           WinGet 与官方材料安装、Sysinternals/JDK
                            专用部署、Conda/Go/Rust/WUTNet 等执行器。

  `06-Runtimes.ps1`         uv/Python 与 fnm/Node 运行环境、版本和命令入口管理。

  `07-Apply.ps1`            执行编排、UAC worker、进度回传、结果合并和恢复。

  `08-Format.ps1`           人类可读结果、JSON 输出、status/doctor/resolve 与命令补全。

  `08-Foundation.ps1`       Foundation 软件与 WUTNet 脚本能力。

  `09-Genesis.ps1`          Genesis 设置、材料暂存、交接与接续。

  `09-Migration.ps1`        旧目录与历史状态只读评估。

  `09-Setup.ps1`            Foundation、开发环境与组合安装任务编排。

  `10-Cli.ps1`              `Invoke-Whinset` 命令分发与参数校验。
  ----------------------------------------------------------------------------------------

`Whinset.psm1` 加载公共配置、兼容核心和 `src/Whinset`
下模块；`Whinset.ElevatedWorker.ps1` 是受控提权执行入口。

## 5. 安装与整理执行模型

### 5.1 默认用户流程

-   双击 `Run.bat`。
-   按回车：安装/整理已保存的软件选择。
-   输入 `2`：自选软件。
-   输入 `3`：打开日志。
-   输入 `Q`：退出。

运行时不要求用户输入 `APPLY`，也不要求阅读内部操作计划。README
负责风险披露；界面显示必要进度、系统授权和具体错误。

### 5.2 软件安装状态机

每个软件至少区分以下事实：

1.  **已发现：** 通过精确 WinGet
    身份、注册信息或已知可执行文件确认已有程序。
2.  **安装缺项：** 当前机器确实缺少所选软件，且安装条件满足。
3.  **安装成功：** 安装器返回成功或便携部署完成。
4.  **验证通过：**
    版本、可执行文件、实际路径或命令运行结果满足该软件要求。
5.  **已安装但验证未完成：**
    安装器成功，但后续身份/路径/命令检查失败；不能把它误报成"安装器失败"，也不能无条件重复安装。
6.  **失败/阻断/等待重启：** 记录失败阶段、依赖原因或重启门禁。

已安装软件默认保留，不自动升级或卸载。原生安装器不支持自定义路径时，使用厂商正常安装方式；此时路径可能是
`Unknown` 或 `OutsidePolicy`，不能伪称已落入 D 盘。

### 5.3 计划与依赖关系

软件目录使用稳定 Key，而不是依赖显示名称猜测。例如：

-   `Chrome` → `Google.Chrome`
-   `Notepad3` → `Rizonesoft.Notepad3`
-   `Git` → `Git.Git`
-   `SevenZip` → `7zip.7zip`

每个软件条目包含精确
ID、来源、架构、安装范围、版本策略、阶段、权限、依赖、冲突、部署位置、发现规则和恢复说明。计划引擎根据依赖生成有序操作图（DAG，Directed
Acyclic Graph，有向无环图），并对计划生成摘要。依赖循环、未知 Key
和冲突应在执行前被拒绝。

### 5.4 权限边界

-   用户级操作在原始用户会话执行。
-   需要机器级权限的操作通过 Windows UAC 启动受控 Elevated Worker。
-   提权请求绑定 RunId、PlanHash、原始用户
    SID、机器身份、计划路径和一次性 nonce。
-   Worker
    重新读取并验证计划、状态、机器和用户身份；不接受不同用户凭据来执行原用户任务。
-   提权执行使用源代码快照并核对文件摘要，避免运行期间源文件变化。
-   进度回传用于显示，不作为执行条件。
-   普通共享目录采用 Windows 正常继承权限，不递归接管
    `D:\apps`、`D:\user` 或
    `D:\driver`；重解析点/符号链接等路径重定向会被拒绝。

## 6. 存储模型

### 6.1 默认 SplitRoots

当前 `config/genesis.json` 使用以下布局：

  角色        默认路径                       用途
  ----------- ------------------------------ --------------------------------
  Apps        `D:\apps`                      普通软件本体
  Runtime     `D:\apps\runtimes`             Python、Node 等受管运行环境
  Tools       `D:\apps\tools`                开发工具、命令入口和工具目录
  Data        `D:\data`                      应用长期数据
  State       `D:\data\whinset`              Whinset 配置、状态、日志与报告
  Cache       `D:\cache`                     uv、pip、npm、Conda 等缓存
  Artifacts   `D:\cache\whinset\artifacts`   下载和离线安装材料
  Temp        `D:\temp\whinset`              任务临时文件
  Projects    `D:\work`                      用户项目工作区
  Cli         `D:\apps\whinset`              可选安装后的 Whinset CLI 入口

软件目录与 Whinset 状态目录分离。把 Whinset 状态写入 `D:\data\whinset`
不会导致软件自动安装在该目录下。

### 6.2 已有目录保护

-   `D:\apps` 可以已有 Clash Verge、Geek 等软件。
-   `D:\user` 和 `D:\driver` 在 `ProtectedPaths` 中受保护。
-   Whinset 只管理明确声明的目标子目录和自己创建的临时/状态目录。
-   不对共享父目录递归设置权限，不删除未知内容。
-   `SystemInstallExceptions` 使用精确软件 Key
    列表，不能用全局开关允许所有软件写入系统盘。
-   `UvLinkMode` 默认为 `auto`，跨卷时不强制硬链接。

### 6.3 C 与 E 的边界

C 盘策略是"可控路径尽量不使用
C"，不是整机零写入。Windows、WinGet、系统组件和不支持迁移的软件仍可能写入
C。Whinset 不应因此阻止 Chrome 等普通软件安装。

E 盘在 `ArtifactSources`
中配置为可选来源，`RequiredForDailyUse=false`。E 可保存
`setup/backup/archive/transfer`
等资料；日常软件、代理、项目、运行环境、状态和日志不依赖 E
始终连接。使用离线材料前仍须复制、校验并放入 D 盘受管暂存位置。

### 6.4 卷身份

分目录模式不仅保存盘符，还绑定实际卷身份。计划执行时重新检查卷是否仍为同一卷、文件系统和路径是否符合策略。D
盘缺失、替换或指向系统盘时，相关操作停止，不静默回退到 C 盘。

## 7. 软件目录与环境适配

### 7.1 2.5.3 软件分组

当前软件目录包含 34 个唯一软件
Key，分组如下。一个软件可以属于多个组，因此各组数量不能相加当作唯一软件数量。

  ----------------------------------------------------------------------------------------------------------------------
  分组               软件
  ------------------ ---------------------------------------------------------------------------------------------------
  Core               Notepad3、7-Zip

  Developer          PowerShell 7、Git、GitHub CLI、uv、Windows Terminal、fnm

  AI                 ChatGPT Desktop、OpenAI Codex CLI

  Engineering        R、RStudio、FreeCAD、Miniforge

  Personal           Clash Verge Rev、HiBit
                     Uninstaller、Chrome、PixPin、LibreHardwareMonitor、CrystalDiskInfo、CrystalDiskMark、Sysinternals
                     Suite、Process Explorer、Steam、PotPlayer、Thorium

  Optional           Postman、OpenJDK 21、Go、Rustup、MinGW-w64 GCC、R、RStudio、FreeCAD、Zed、Miniforge、Git LFS

  Foundation         Clash Verge Rev、PowerShell 7、Bitwarden
  ----------------------------------------------------------------------------------------------------------------------

`Geek` 是 `ExistingApplications` 中的已有应用识别项，不是当前 34 个
WinGet 软件条目之一。WUTNet 是单独的固定版本脚本能力，不是 WinGet 包。

### 7.2 Profiles

  -------------------------------------------------------------------------
  Profile               组                    用途
  --------------------- --------------------- -----------------------------
  `custom`              空                    仅安装明确选择的软件/组

  `minimal`             Core                  Notepad3 + 7-Zip

  `developer`           Core + Developer      基础编辑、压缩、Git、GitHub
                                              CLI、fnm、uv、PowerShell
                                              7、Windows Terminal

  `ai`                  Core + AI             基础软件与 AI 桌面/CLI

  `engineering`         Core + Engineering    工程与科学计算软件

  `full`                所有组                完整目录；必须主动选择

  `foundation`          Foundation            PowerShell 7、Clash
                                              Verge、Bitwarden；WUTNet 通过
                                              Foundation 专项入口处理
  -------------------------------------------------------------------------

当前 `config/genesis.json` 保存的默认软件选择为
Notepad3、7-Zip、Git、GitHub CLI、fnm、uv；Python 目标版本设置为
3.15，`ConfigureEnvironment=true`，`SkipCondaInit=true`。默认选择与
`minimal` Profile 不同：`minimal` 只含 Core 两项。

### 7.3 特殊环境适配

  ---------------------------------------------------------------------------------------------------
  能力                   管理方式与关键边界
  ---------------------- ----------------------------------------------------------------------------
  Python / uv            uv 负责 Python 版本与依赖；缓存固定到 D 盘。受管 `uv`/`uvx`
                         入口检查缓存与临时路径。

  Node.js / fnm          fnm 管理 Node 版本；运行前验证 Node/npm 的真实路径与会话 PATH。

  Miniforge / Conda      优先调用安装根目录的 `python.exe -m conda`，或根目录
                         `Scripts\conda.exe`；不得从 `pkgs` 缓存目录挑选临时包启动器。

  Go                     Go 安装/复用后验证 `go version`，并配置 GOPATH、GOMODCACHE、GOCACHE 等 D
                         盘路径。

  Rust                   Rustup 使用受管 `CARGO_HOME` / `RUSTUP_HOME`，验证 `rustc` 和
                         `cargo`，命令入口位于 D 盘工具目录。

  OpenJDK 21             只有 `D:\apps\OpenJDK21` 的 Java 21 通过验证才满足分目录目标；C 盘旧 JDK
                         保留，不作为活动 D 盘 `JAVA_HOME`。

  Sysinternals Suite     微软官方 ZIP；流式下载、Range 续传、ETag/Last-Modified、长度与 ZIP
                         中央目录检查；部署后验证核心工具和二进制 Authenticode 签名。

  WUTNet                 固定版本脚本材料放入 D
                         盘工具目录；校园网账号登录、安装与具体网络认证按独立流程处理，不把它伪装成
                         WinGet 软件。
  ---------------------------------------------------------------------------------------------------

## 8. 2.5.3 的重点实现

### 8.1 Sysinternals 下载与部署

2.5.2 实机日志出现下载 EOF。2.5.3 不再用单次
`Invoke-WebRequest -OutFile` 直接写最终 ZIP，而是：

1.  只接受约定的微软官方初始下载地址。
2.  使用 TLS 1.2、系统默认代理和 .NET HTTP 流式下载。
3.  下载写入 D 盘 `.partial` 文件。
4.  读取 `Content-Length`、`Content-Range`，支持 HTTP Range 断点续传。
5.  保存 ETag /
    Last-Modified，远端对象变化时丢弃旧片段，避免跨版本拼接。
6.  下载中断或意外 EOF 时保留可续传片段；最多尝试五次。
7.  接纳 ZIP 前检查中央目录；解压时检查路径安全。
8.  检查核心工具存在，并对 EXE、DLL、SYS、CPL、OCX 等二进制文件验证
    Microsoft Authenticode 签名。
9.  校验或签名失败时不绕过安全检查；清理本次无效下载和本次创建的未验证目录，不触碰已有有效目录。
10. 不使用 BITS，不创建额外系统级下载缓存。

### 8.2 OpenJDK 21 的 C/D 分离

2.5.2 曾将 C 盘注册的 JDK 误判为整个包已满足，跳过 D 盘部署，随后
`JAVA_HOME` 目标检查失败。2.5.3 将"外部已安装"和"配置目标已就绪"分开：

-   C 盘已有 JDK 只作为外部安装记录，保留原文件。
-   D 盘目标缺失时，仍部署微软官方版本化 ZIP。
-   官方 SHA-256 sidecar 必须匹配。
-   部署到 `D:\apps\OpenJDK21`。
-   通过 `release` 版本信息、`java.exe`、`javac.exe`
    实际运行检查后，才允许配置活动 `JAVA_HOME`。
-   `JAVA_HOME` 与活动 PATH 指向 D 盘副本。

## 9. 日志、状态和恢复

### 9.1 用户可直接查看的日志

默认日志目录：

``` text
D:\data\whinset\logs\
```

每次运行使用独立时间戳目录，例如：

``` text
D:\data\whinset\logs\20261208-232144-0ef37ca0\
    session.log
    result.json
```

-   `session.log`：人类可读的启动信息、PowerShell
    版本、菜单、执行进度、安装器输出和错误详情。
-   `result.json`：结构化结果，包含总体状态、退出码、日志位置、逐项结果、尝试次数、安装阶段、验证阶段、错误详情和恢复信息。

运行状态中的逐项字段包括
`Status`、`Attempts`、`ExitCode`、`Phase`、`InstallationStatus`、`VerificationStatus`、`ErrorDetails`、`RebootRequired`、`Recovery`
和 `RecoveryData`。

### 9.2 再次运行的语义

再次双击不是机械重放旧命令，而是重新检查当前机器状态：

-   已安装且可验证的软件保留。
-   缺失的软件才安排安装。
-   安装器成功但配置/验证失败的项目，优先补配置或验证，不盲目重装。
-   一个独立包失败后继续其他独立包。
-   依赖未完成的任务标记为 Blocked，不假装成功。
-   下载 `.partial` 文件在远端对象身份匹配时续传。
-   需要重启的操作记录等待状态；重启前不把依赖任务报告为完成。

### 9.3 不自动回滚

Whinset 会保存执行结果和必要恢复信息，但第三方安装器的副作用可能超出
Whinset
可控范围。恢复时应按具体软件、PATH、JAVA_HOME、服务和注册表状态处理。Whinset
不会因为一次失败就自动删除整个软件目录或用户文件。

## 10. 验证与实机验收记录

### 10.1 开发阶段自动化检查

  -----------------------------------------------------------------------------
  版本                 报告的检查结果                 证据边界
  -------------------- ------------------------------ -------------------------
  2.2.0                39 项静态 ZIP/配置检查通过     PowerShell 执行与 Windows
                                                      实机未运行

  2.3.0                378 项回归通过；56 个          测试在 Linux PowerShell
                       PowerShell 文件解析通过；51 项 7.7.0；22 项 Windows
                       ZIP 检查通过                   专属检查未运行

  2.4.0                429 项回归通过；42 项 ZIP      不等于完整 Windows
                       检查通过                       实机验收

  2.4.1                508 项回归通过；63 个          Windows
                       PowerShell 文件解析通过        安装器/UAC/重启仍需实机

  2.5.0                617 项回归通过                 构建环境为 Linux
                                                      PowerShell 7.5.4；Windows
                                                      实机未运行

  2.5.1                640 项回归通过                 后续真实日志仍发现
                                                      Conda/Sysinternals 问题

  2.5.2                22 项最终包检查通过；47        后续 Windows 实机发现
                       文件用户包                     Sysinternals EOF 与 Java
                                                      目标路径问题

  2.5.3                20/20 源码级检查通过；47 文件  构建环境未执行真实
                       ZIP、CRC、路径和回读检查通过   Windows 下载、PowerShell
                                                      5.1 安装器或完整 UAC 流程
  -----------------------------------------------------------------------------

### 10.2 2.5.3 用户侧 Windows 验收

在 2.5.3 交付后，用户提供的 PowerShell 7.7.0 验收输出确认：

**Sysinternals Suite** - `D:\apps\SysinternalsSuite` 存在。 - 扫描到 151
个 EXE。 - 扫描到 151 个二进制文件；Microsoft Authenticode 签名异常数为
0。 - 原始 ZIP 可读取，大小 357.3 MiB，164 个条目。

**OpenJDK 21** - `D:\apps\OpenJDK21\release` 显示
`JAVA_VERSION=21.0.13.1`。 - `java.exe -version` 成功。 -
`javac.exe -version` 成功。

**JAVA_HOME 与旧版本保留** - Machine、User 和当前 Process 的 `JAVA_HOME`
均为 `D:\apps\OpenJDK21`。 - 当前 PATH 实际解析到
`D:\apps\OpenJDK21\bin\java.exe`。 - 原
`C:\Program Files\Microsoft\jdk-21.0.13.103-hotspot` 文件仍存在，且
`java -version` 正常。

因此，2.5.3 的三个重点验收目标------Sysinternals 部署与签名、D 盘 JDK
运行、JAVA_HOME 指向 D 且 C 盘旧 JDK
保留------均有用户侧实机命令输出支持。

**证据限制：** 本次上传的 `result(6).json` 和 `session(6).log`
是启动阶段快照，`result.json` 状态仍为
`Running`，并非本次完整安装的最终报告。上述通过结论来自随后单独执行的
PowerShell 验收脚本，不代表 2.5.3 全部软件、完整
UAC、WinGet、重启和干净系统安装流程均已完成认证。

### 10.3 后续必须保留的验收项目

-   在真实 Windows PowerShell 5.1 和 PowerShell 7
    中分别运行完整测试套件。
-   从网络中断开始验证 Sysinternals Range 续传、ETag 变化、服务器忽略
    Range、ZIP 损坏和签名失败分支。
-   在干净 Windows 11 与已有软件混合环境中验证 WinGet
    安装、原生安装位置、UAC 同用户授权和拒绝。
-   验证 D 盘缺失、卷身份变化、E 盘拔除、下载中断和再次运行。
-   验证 Miniforge、uv/Python、fnm/Node、Rustup/Rust、Go、Java
    的真实命令入口和新终端会话。
-   验证重启待续、用户环境变量广播、旧配置迁移和日志编码。
-   验收结果必须按"通过/失败/未运行"记录；不得把静态文本检查当作安装器成功。

## 11. 维护与扩展约定

### 11.1 新增普通软件

1.  在 `config/packages.json` 增加唯一稳定 Key。
2.  填写准确的 Vendor、WinGet
    Source/ID、架构、安装范围、版本策略、组、权限、依赖和冲突。
3.  明确 `Deployment.LocationRole`：支持 D 盘目标的使用
    `Apps`；必须使用厂商默认位置的使用 `Native`。
4.  添加实际可验证的发现规则（文件、产品信息或注册信息）。
5.  明确安装后验证条件和恢复说明。
6.  在 Windows PowerShell 5.1 与 PowerShell 7
    测试安装、已有软件复用、重复运行和升级/更新行为。

显示名称不是唯一身份。不得通过模糊匹配软件显示名称来决定安装。

### 11.2 新增特殊运行环境

Python、Node、Conda、Go、Rust、Java
等不能只当作普通桌面软件。应有专用配置器负责： - 识别现有可执行文件； -
判断目标目录是否真正就绪； - 配置缓存和命令入口； -
在新进程/新终端中验证； - 区分"软件已安装"和"开发环境已可用"。

### 11.3 新增官方便携材料

1.  初始下载地址必须在明确允许的官方 HTTPS 主机范围内。
2.  下载写入 D 盘暂存/`.partial` 文件，不直接覆盖最终目录。
3.  支持中断续传时，必须校验 ETag/Last-Modified 与
    Content-Range，防止跨版本拼接。
4.  完成下载后验证长度、摘要或签名。
5.  ZIP 解压前检查绝对路径、`..`、驱动器前缀和路径穿越。
6.  解压后验证预期文件和 Authenticode 签名。
7.  失败时只清理本次创建且未验证的内容，不触碰已有有效安装。

### 11.4 日志与错误

-   在读取配置、加载模块和显示菜单之前启动会话日志。
-   保留原始异常类型、阶段、命令、参数、退出码、调用位置和堆栈。
-   对用户显示短错误；详细证据写入 `result.json` 和 `session.log`。
-   明确区分安装失败、验证失败、配置失败、依赖阻断、需要重启和用户取消。
-   日志写入失败也必须在可用控制台输出中说明；不得静默丢失错误。

### 11.5 文件数量与交付包

2.5.2
起采用最终用户包文件白名单，排除测试套件、CI、构建工具、历史报告和重复材料；2.5.3
保持 47 个文件。维护原则是： -
用户包只包含启动、运行、必要配置、简明文档和许可证； -
测试、构建、审查和历史证据保留在开发仓库/验收材料； -
不为了减少文件数把所有 PowerShell 逻辑合并成不可维护的巨型脚本； -
每次构建验证版本一致性、ZIP
CRC、路径安全、编码、文件白名单和两次构建摘要一致性。

## 12. 当前结论

截至 2.5.3，Whinset 已形成较清晰的产品形态：

-   用户侧：单一 `Run.bat`，最少交互，保留已有软件，失败后再次运行整理。
-   存储侧：D 盘分目录，E 盘可拔除，保护既有 `apps/user/driver`。
-   安装侧：精确软件身份、原生安装器适配、特殊软件专用部署和安装后验证。
-   安全侧：官方来源、SHA-256/Authenticode、受控 UAC
    worker、机器/用户/计划身份校验。
-   维护侧：模块化 PowerShell 内核、统一软件目录、结构化状态与日志、47
    文件运行包。
-   实机侧：Sysinternals、D 盘 OpenJDK 21、JAVA_HOME 与 C 盘旧 JDK
    保留已有用户侧通过证据。

目前不能宣称所有软件在所有 Windows 11
版本上都已完成端到端认证。后续开发的优先级应是扩大真实 Windows
5.1/WinGet/UAC/重启验收覆盖、减少安装器特殊分支中的失败率、保持已有软件复用和重复运行正确，而不是继续增加菜单、配置层或运行时确认步骤。

## 13. 参考资料与代码入口

### 2.5.3 交付包内资料

-   `README.md`：产品说明、风险与存储边界。
-   `START-HERE.zh-CN.txt`：快速开始。
-   `docs/releases/v2.5.3.md`：2.5.3 版本变化。
-   `VALIDATION.md`：源码级检查和未运行项目。
-   `config/genesis.json`：目录、选择、Python 版本和离线材料来源。
-   `config/packages.json`：34 个软件 Key、Profiles、Groups 与安装规则。
-   `config/foundation.json`：Foundation、WHUT、Custom 配置。
-   `src/Whinset/`：主要运行逻辑。
-   `src/Whinset.psd1` / `src/Whinset.psm1`：模块清单与入口。
-   `Run.bat`：根目录用户启动入口。
-   `scripts/Start-Whinset.ps1`：启动与日志初始化。
-   `scripts/Start-GenesisWizard.ps1`：交互向导。
-   `scripts/Session-Log.ps1`：会话日志。

### 项目链接

-   GitHub：<https://github.com/styayur/whinset>
-   当前公开
    README：<https://github.com/styayur/whinset/blob/main/README.md>
-   PowerShell WinGet
    包管理器：<https://learn.microsoft.com/windows/package-manager/winget/>
-   Sysinternals
    Suite：<https://learn.microsoft.com/en-us/sysinternals/downloads/sysinternals-suite>
-   Microsoft Build of
    OpenJDK：<https://learn.microsoft.com/en-us/java/openjdk/download>

------------------------------------------------------------------------

**维护提示：**
修改软件目录、存储规则、提权边界、下载器或状态模型时，必须同步更新
README、版本说明、验证记录和本开发文档。任何未在真实 Windows
上执行的项目都应继续标为未运行。
