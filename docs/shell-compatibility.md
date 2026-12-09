# 终端入口

桌面入口固定使用 Windows 自带的 PowerShell 5.1。CLI（命令行接口）可由 `whinset.ps1`、`whinset.cmd` 或实验性 `whinset.sh` / `whinset.nu` 调用同一引擎。

```powershell
.\whinset.ps1 version -Json
.\whinset.ps1 apply -Package Git,uv
```

`-Json` 只在标准输出返回 JSON，调用者同时检查进程退出码。多项软件可用逗号分隔；有空格的路径按所在终端的规则加引号。

`tests/Run-ShellTests.ps1` 用真实子进程检查参数、中文路径、JSON 和退出码。Windows 验证入口是 `scripts/Test-GenesisWindows.ps1`；当前版本的实测范围见 [README](../README.md) 和 [验证记录](../VALIDATION.md)。
