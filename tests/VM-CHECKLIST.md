# Whinset 2.4.0 Windows 验证清单

记录 Windows 版本、PowerShell/WinGet 版本、执行命令、目录、退出码与实际日志。逐项填写 PASS、FAIL 或 NOT RUN；本清单不代表这些场景已经执行。当前证据见 [VALIDATION](../VALIDATION.md)，风险边界见 [README](../README.md)。

## 点击即用与提前日志

- [ ] 从含中文、空格、方括号的非 C 解压目录双击 Start-Whinset.cmd。
- [ ] 回车直接开始默认六项，2 自选、3 日志、Q 退出；没有额外确认口令。
- [ ] 损坏配置、缺失模块和向导解析错误均在 session.log / result.json 留下实际错误。
- [ ] D 默认日志目录不可写时，回退非 C 解压目录；菜单能打开实际日志目录。
- [ ] 普通 Users/Authenticated Users Modify 继承权限下，已有 D:\apps、来源包和状态目录可用；既有权限与文件保持原样。

## 软件与目录

- [ ] 默认六项在目标目录安装；第二次运行识别为已有软件。
- [ ] 同一套 Git 的多个 EXE 被视为同一安装。
- [ ] 已有 Clash Verge、Geek 和其他识别明确的软件保留原位。
- [ ] 单项失败不阻止其他独立软件，依赖项记录为 Blocked；最终退出码仍非零。
- [ ] 不支持目标目录的软件只影响该项。
- [ ] uv 缓存、Python、fnm/Node 与临时目录使用设置中的路径。
- [ ] 持久化配置后在新终端运行同一 CLI 命令，默认选择与目录保持一致。
- [ ] E 盘材料复制到本机并部署后，断开 E 不影响日常工具。

## 系统授权与接续

- [ ] 多个管理员任务集中到一次正常 UAC；管理员进度在主窗口显示。
- [ ] 拒绝 UAC 返回 4；已有管理员会话不再请求提权。
- [ ] 不同用户凭据、过期请求和重复使用请求的行为符合记录的账户/请求规则。
- [ ] 3010 结果保留，系统重启后可以继续；同次启动不继续新安装器。
- [ ] 安装器超时或工作进程结果丢失时，停止后续安装并保存真实错误。
- [ ] 可选 OOBE 准备和桌面手动接续读取材料与当前配置；不自动登录或建立任务。

## 命令与打包

- [ ] Windows PowerShell 5.1、PowerShell 7、CMD 的 JSON、编码和退出码一致。
- [ ] tests/Run-HardeningTests.ps1 完整运行；tests/Run-ShellTests.ps1 按本机已安装终端生成证据。
- [ ] Verify-LightBundle.py 检查实际 ZIP 通过；SHA256SUMS.txt 与文件一致。
