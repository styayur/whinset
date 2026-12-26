# Whinset GUI · Habitation / Topology

Topology 新增 **设置 → 工作空间**。[目录蓝图与快照 / Workspace guide](workspace.md)。软件选择与目录预览各自确认。

Windows 11 上将完整 ZIP 解压到独立文件夹，以普通用户双击 `Whinset-GUI.cmd`。默认跟随 Windows 界面语言，右上角可切换本次会话语言。按 Tab 移动焦点、空格勾选、Ctrl+Tab 切换标签。点 i 查看说明。

1. **选择**。默认六项保持不变。基础、开发、AI、工程预设按目录 Profile 的组叠加。自定义从空白开始，我的环境恢复最后一次“保存为我的环境”保存的选择。搜索和筛选不会清空勾选或重新检测。技术详情显示来源、标识与分组。
2. **审阅**。进入即后台生成计划，核对安装位置、复用、权限、阻断与警告。选择或生效设置变化后必须重新审阅。存储草稿先保存或放弃。
3. **部署**。继续后点击确认部署并确认协议。执行进程重新探测，决策变化时拒绝运行。机器级操作沿用同账户 UAC。取消只停止后续调度。
4. **结果**。查看验证、复用、失败与待处理统计。查看失败原因，打开运行目录。复制脱敏摘要只包含计数、退出码与重启标记。导出完整 JSON 和原始日志仍需人工审查后分享。

设置包含只读环境检查、恢复、存储和完整配置。启动后如有待恢复项会显示入口。重启后先复查，重试须确认，同版本可信计划才可继续。存储只在保存时写入，保留 .bak，绝不自动迁移数据或改用系统盘。详见[配置](configuration.md)和[恢复](recovery.md)。

软件预设只包含 `{"SchemaVersion":1,"Packages":["Git","uv"]}`。导入替换勾选，不执行。个人预设使用启动时 GUI 设置路径旁的 `my-environment.json`，完整机器配置仍通过设置导入导出。beta.2 旧式预设含 Storage，是完整配置，导入前请核对磁盘。

## English

Start `Whinset-GUI.cmd` as a standard user. Add profiles or select Custom to clear. Save as mine stores a separate selection. Import only changes checkboxes. Review automatically probes again. Check locations and warnings, continue and confirm deployment. Results distinguish verification from installer exit. Copy diagnostics includes counts, exit code and restart flag only. Settings contains environment checks, recovery, storage and full configuration. After an upgrade generate a new plan. [CLI](cli.md) · [Contracts](interface-contract.md) · [History](../CHANGELOG.md)
