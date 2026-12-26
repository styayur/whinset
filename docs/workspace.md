# 工作空间蓝图 · Workspace Blueprint

Topology v3.1.0-beta.1 · Windows 11 · PowerShell 5.1 / 7

**蓝图**记录目标目录和磁盘绑定。**软件预设**只记录包键。**快照**记录已观测的软件、版本和位置，附配置的存储布局与可选蓝图。**计划**对当前机器上的操作和现状取摘要。四者不能互相替代。

## 图形界面

1. 打开 `Whinset-GUI.cmd`，进入设置 → 工作空间。没有默认选择的磁盘。插入介质后点刷新，刷新不会改写已有绑定。
2. 选择磁盘和用途，添加布局。可以多次添加，工作与个人资料可以同盘。可选归档、备份和资源库可在另一块盘上。
3. 双击路径编辑，或用 F2。取消勾选会排除该项，移出草稿不删除磁盘上的任何内容。更换盘符请删除对应草稿行并在目标盘上重新添加、核对，不会自动重新绑定。
4. 点预览，查看目录树。已存在直接复用，待创建包括缺少的父目录。不可用的可选盘会跳过。文件冲突、重解析点、保护路径、失效绑定和必需盘离线都会阻断确认。取消相关项或修正后再预览。
5. 确认初始化。计划和卷会重新检查。创建途中失败时按行报告，保留成功项目。再次预览后可重试。全程不提权、不启动安装器、不复制或清空文件、不修改 ACL、分区、盘符、用户文件夹、系统 AppData 或注册表。

![目录预览](assets/gui-topology.png)

| 用途 | 相对目录示例 |
| --- | --- |
| Workspace | `apps\runtimes`, `apps\tools`, `apps\portable`, `data\whinset`, `data\appdata`, `work\projects`, `work\repositories` |
| Personal | `personal\documents`, `personal\downloads`, `personal\media` |
| Library | `library\books`, `library\papers`, `library\datasets` |
| Archive | `archive\projects`, `archive\documents`, `archive\media`, `setup\whinset`, `setup\installers`, `setup\drivers` |
| Backup | `backup\settings`, `backup\snapshots` |
| Scratch | `cache`, `temp` |

默认保护 `D:\user` 和 `D:\driver`，所以个人资料示例使用 `personal`。本功能使用单独的卷身份摘要。固定盘和可识别身份的 NTFS/exFAT 介质可用于目录规划，可移除或 USB 盘限可选 Archive、Backup、Library。无法可靠识别的设备不可用。软件部署仍遵循原有 SplitRoots 固定盘限制。目录名中的波浪号也被拒绝，以排除短文件名别名。路径最多 240 个字符，最多 128 行。

## PowerShell

在解压目录运行。先列出可用卷，将示例 F 换成已检查的非系统盘。导出目标必须为已有目录中的新 JSON 文件。导入只读取和检查结构。

```powershell
.\whinset.ps1 workspace inspect -Json
.\whinset.ps1 workspace export -Drive F -Role Workspace -OutputPath .\folders.json -Json
.\whinset.ps1 workspace import -BlueprintPath .\folders.json -Json
.\whinset.ps1 workspace validate -BlueprintPath .\folders.json -Json
$p = .\whinset.ps1 workspace plan -BlueprintPath .\folders.json -Json | ConvertFrom-Json
$p.Items | Format-Table Role, Path, Status, Blocked
```

核对列表，确认要创建目录后才单独运行下一条。请用同一引擎重新预览后再执行。

```powershell
.\whinset.ps1 workspace apply -BlueprintPath .\folders.json -ExpectedReviewHash $p.ReviewHash -ConfirmCreate -Json
```

```powershell
.\whinset.ps1 workspace snapshot -BlueprintPath .\folders.json -OutputPath .\observed.json -Json
```

蓝图示例中零值是无效绑定占位符。请用 export 生成真实绑定，只编辑确认过的目录和选项。跨机器请重新选择磁盘。

```json
{"SchemaVersion":1,"Directories":[{"Role":"Workspace","Path":"F:\\work\\projects","VolumeId":"0000000000000000000000000000000000000000000000000000000000000000","Optional":false,"Enabled":true}]}
```

退出码 0 表示该命令完成，1 表示执行中出现逐项失败，2 表示输入、规划或授权条件不满足。`ReviewHash` 绑定版本、蓝图和当前操作，不能重放旧状态。`Items` 逐项返回 `Exists`、`Create`、`Created`、`Excluded`、`Unavailable`、`VolumeChanged`、`UnsupportedMedia`、`Conflict`、`Protected`、`AccessFailed` 或 `Changed`。`Blocked` 标明哪项阻断。可指定 `-EventsPath` 接收现有会话事件和 plan.generated。显式 apply 使用普通 CLI 会话日志。

快照可省略蓝图。只读注册、目录和可执行文件元数据，不启动发现的程序。缺乏证据的版本或位置为空；不输出令牌、日志、整份配置、命令行或环境转储。实际路径、软件清单和目录名仍可能涉及隐私，请保存在本机，分享前逐项检查。快照不备份文件、密钥、授权或第三方程序状态，不能用作部署输入。

## English

Open **Settings → Workspace**. Select a non-system drive and role, add a layout, edit paths and exclusions, preview the tree and confirm. An optional archive, library or backup can use removable media and may stay offline. Missing volume identity, protected paths, files or junctions block affected work. Review again after any change. Existing folders are reused. No elevation, file migration, deletion, redirection or automatic rollback occurs.

Run the PowerShell examples above in order, replacing F with an inspected drive. Generate the binding with export. Import reads data only. Apply requires both confirmation and the latest ReviewHash. Output JSON files must be new. Exit 0 means success, 1 indicates a partial execution failure and 2 indicates blocked input or review. A snapshot contains observed software, supported runtime metadata, configured storage and optional blueprint paths. Unconfirmed values stay empty. Keep inventories and paths private. A snapshot cannot restore personal data or reproduce application state.

[Schema](../config/workspace.schema.json) · [Templates](../config/workspace-layout.json) · [CLI](cli.md) · [Security](security-model.md)
