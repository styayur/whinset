# 下载与构建

2.4.0 使用完整 ZIP。解压后运行 `Start-Whinset.cmd`，不依赖在线的一行下载脚本。

```powershell
pwsh -NoProfile -File .\scripts\Build-Release.ps1 -Version v2.4.0 -LocalBundle -OutputDirectory .\dist
python .\tests\Verify-LightBundle.py .\dist\Whinset-v2.4.0.zip
```

构建固定文件顺序、文本编码和 ZIP 时间戳，输出 `SHA256SUMS.txt`。本地构建不更改已发布的 `beatwin.txt`，不会生成指向未发布版本的下载入口。

旧的 bootstrap 模板和校验代码保留供既有发布流程使用。当前使用方法与风险说明见 [README](../README.md)。
