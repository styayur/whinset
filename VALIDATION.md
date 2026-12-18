# Whinset 2.5.3 验证记录

本版从 2.5.2 源码继续修复 2026-12-08 Windows 实机日志中的两个问题：Sysinternals Suite 下载流意外 EOF，以及 OpenJDK 21 仅识别到 C 盘副本后跳过 D 盘部署。

## 源码级检查

- 版本常量、PowerShell 模块清单、Foundation 清单和软件目录版本统一为 2.5.3。
- 官方下载器仅接受 `https://aka.ms/` 与 `https://download.sysinternals.com/` 初始地址；使用 TLS 1.2、系统默认代理、流式写入和 HTTP Range 续传；用 ETag / Last-Modified 防止跨版本拼接。
- 下载先写入 D 盘 `.partial` 文件；已知内容长度必须完整匹配。ZIP 接纳前检查中央目录；中断文件留待下一次运行续传。
- Sysinternals 不使用 BITS，不创建额外系统级下载缓存；不绕过 WinGet 哈希或 Authenticode 签名校验。
- Sysinternals 在 SplitRoots 下始终经过便携部署验证器；有效 D 盘目录会被复用并补齐 PATH。下载/解压/签名失败时清理本次无效下载和本次创建的未验证目录，不触碰已有目录。
- OpenJDK 21 的计划与预检区分“外部已安装”与“配置目标已就绪”。只有 C 盘注册时仍会准备 D 盘副本；有效 D 盘副本优先于外部注册记录。
- `JAVA_HOME` 仅使用经版本和可执行文件检查的 D 盘 JDK；C 盘已有安装保留。
- Miniforge、Rustup、其他已安装软件和原有 D/E 盘布局不变。

## 本次可执行检查

- JSON 配置解析、版本一致性、ZIP CRC、路径安全、文件白名单和 PowerShell 源文件编码检查。
- 源码分支检查覆盖：C 盘 Java + D 盘目标缺失时安排便携部署；D 盘目标有效时复用；Sysinternals 总是进入便携验证器；HTTP EOF 后保留 `.partial` 并在下次运行请求 Range。
- 交付 ZIP 解压回读与文件摘要核对。

## 本次静态检查结果

- **20/20 项源码级检查通过**：配置 JSON 解析、版本一致性、32 个 PowerShell 文件 UTF-8 BOM、脚本字符串与括号配对、下载续传逻辑、Java D 盘部署分支、Sysinternals 签名检查及无安全绕过。
- **交付 ZIP 检查通过**：47 个文件；ZIP CRC、路径安全、文件清单和解压回读逐字节一致。
- 上述脚本检查是源码结构与关键分支检查，不等同于 PowerShell 5.1 解析器执行，也不等同于真实安装器运行。

## 官方来源

- Microsoft Sysinternals Suite：<https://learn.microsoft.com/en-us/sysinternals/downloads/sysinternals-suite>（微软页面列出的完整套件下载约 357.3 MB，下载 URL 为滚动内容）。
- Microsoft Build of OpenJDK：<https://learn.microsoft.com/en-us/java/openjdk/download>（2.5.3 使用 Windows x64 ZIP `21.0.13.1-1` 及官方 SHA-256 sidecar）。

## Windows 实机验收状态

当前构建环境没有 Windows PowerShell 5.1、WinGet、Authenticode 服务或可访问的 Windows 桌面，以下仍为 **NOT RUN**：

- 对真实微软下载端点执行 HTTP Range 断点续传，并完成 357 MB 级 Sysinternals ZIP 的下载、解压与全部签名检查。
- 微软 OpenJDK 21.0.13.1-1 ZIP 与 SHA-256 sidecar 的真实下载、摘要比对、解压及 `java -version`。
- C 盘已有 JDK + D 盘目标缺失场景的完整计划、UAC、部署、JAVA_HOME 与 PATH 实机验收。
- Windows PowerShell 5.1、WinGet、UAC 和重启后的完整桌面流程。

不得将源码级检查或 ZIP 检查描述为上述 Windows 实机验收已通过。

<!-- Native auto-merge validation, 2026-12-18. -->
