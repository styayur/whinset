# Whinset v3.0.0-beta.2 实机 GUI 观察记录（UIAutomation 驱动）

- **日期**：2026-12-25（规范轮次 23:40:12–23:40:54，一次连续会话全部通过）
- **环境**：真实 Windows 11（`10.0.26300`，build 26300）日常开发机；WPF GUI 以当前普通账户权限运行（未提权常驻），窗口逻辑尺寸 1120×740（200% DPI，截图物理像素 2240×1480）。存储操作全部指向沙箱目标：`WHINSET_STORAGE_CONFIG` 环境变量指定的独立设置文件（界面如实显示 `source Environment`），机器日常生效配置只读比对哈希、未被写入。
- **驱动方式**：PowerShell + `System.Windows.Automation`（UIAutomation）查找命名控件并 Invoke / Select / 读取文本与启用状态。存储保存的确认对话框为 WPF 拥有的原生 `#32770` 消息框：其"是(Y)"按钮不出现在 UIA 子树中，改用 Win32 原生回退（`GetDlgItem(IDYES=6)` + `SendMessageW(BM_CLICK)`）真实点击确认，属真实用户级交互而非绕过。
- **隐私**：观察记录与截图均已检查，不含主机名、用户名或个人凭据；本文不记录机器名。

## 实机观察到的行为（全部真实观察，19/19 步通过）

1. **异步引擎启动**：窗口秒开，状态栏显示 `Ready 就绪 (startup 4520 ms; checks run in background)`——`doctor` 检查以后台子进程运行，不阻塞界面；期间窗口保持可交互（截图、切页均即时响应）。
2. **Storage 页真实载入沙箱目标**：`生效设置文件: …gui-accept-settings.json (source Environment, 已存在: 已存在)`，布局 `SplitRoots`、卷身份 `已实时校验`、`可编辑: 是`，10 个角色路径表格与磁盘容量表（C:/D:/E: NTFS）如实渲染。
3. **草稿编辑与脏门禁**：Role 选 `Temp`、路径框读出当前基线后填入草稿；点击 `Apply 应用到草稿` 显示 `Draft updated 草稿已更新: Temp → Q:\NoSuchVolume\TempDemo（尚未校验/保存）`，随即 `Validate` 由禁用变为可用（脏才允许校验）。
4. **真实拒绝不存在卷（绝不静默回退 C 盘）**：`Validate` 约 4 秒返回，界面如实显示底层 `MSFT_Volume` 实时查询错误：`找不到任何"DriveLetter"属性等于"Q"的 MSFT_Volume 对象。请验证属性值，然后重试。`——与 `plan`/`apply` 同源的路径与卷身份校验在 GUI 内生效，无任何 C 盘回退迹象。
5. **放弃草稿**：`Discard` 后显示 `Draft discarded 已放弃未保存修改`，草稿回到生效基线。
6. **Recovery 页真实重测**：`Recover inspect（只读）` 后台执行 `recover -Json`（退出码 0），页面如实显示本机真实挂起重启横幅：`需要重启后继续（Reboot required）：请先重启 Windows，再回到本页确认执行 recover -Retry；同一启动周期内重试仍会返回 3010。` 未点击任何重试，未重启宿主机。
7. **后台生成计划**：`Generate plan` 走后台子进程，完成后审阅页显示 `PlanHash = fa9fa9c016a41e84ea484066edb86d52f1ab14322418ce5d3ac293083abdb09b`、`Catalog 目录: 3.0.0-beta.2`、`Elevation required = False`、`Selected 6 / Missing 0 / Already installed 6 / Unknown 0`。
8. **有效草稿校验通过**：把 Temp 改为已存在非系统卷上的新目录后 `Validate` 显示 `Draft validated 草稿校验通过（含实时卷身份绑定）。可点击 Save 写入生效配置。`，`Save` 随之启用（轮询 ≤15 秒确认）。
9. **保存确认与真实写入沙箱**：`Save` 弹出标题 `Save storage settings 保存存储设置` 的确认框，原生点击"是(Y)"后：`storage` 保存子进程退出码 0，原子写入并保留 `.bak`，仅替换 `Storage` 段（落盘后读回确认 `Temp` 已指向新目录、`.bak` 存在）。状态栏短暂提示 `Storage settings saved…` 随后被保存后的后台重载读为 `Storage settings loaded…`（瞬时状态文本竞态，属如实行为；持久证据以计划作废与文件读回为准）。
10. **保存即作废计划**：状态区显示 `Plan invalidated 计划已作废: Storage settings saved 存储设置已保存`——存储配置变更自动作废既有审阅计划。
11. **执行门控一致**：计划作废后 `StartBtn.IsEnabled = False`（`start-gated-after-invalidation` 实测），必须重新审阅才能执行，与 beta.1 审阅-执行契约一致。
12. **窗口干净退出**：UIA `WindowPattern.Close()` 后进程正常退出，无残留子进程、无临时操作目录遗留（超时/孤儿进程静默丢弃缺陷已在引擎层修复并由 `Run-GuiTests` 静态契约断言锁定：超时必走完成路径，绝不静默丢弃）。

## 完整性核对

- 沙箱设置文件保存前自动备份 `.bak` 存在；读回 `Temp` 角色已更新为本次草稿目录。
- 机器日常生效 `settings.json`（`D:\data\whinset\`）SHA-256 在整轮观察前后**完全一致**（`live settings unchanged: True`）。
- 全程未点击 `Start`、未安装/卸载任何软件、未重启、未提权。

## 明确未做的操作（NOT RUN 边界）

- GUI 内真实 `apply` 安装（含下载与逐项安装执行）、真实同账户 UAC 接受/拒绝点击（含 beta.2 新增的无条件 `elevation.denied` 运行记录端到端）、干净机端到端供应、把存储设置保存到日常生效配置（仅验证沙箱目标）、真实重启续跑（本机挂起重启未执行）、断网恢复、物理卷热插拔重验、Authenticode 签名——均在验收矩阵中标为 **NOT RUN**。
- 每跳重定向拒绝与 `Content-Range` 边界拒绝需要可控网络服务端，本机无法在不加测试缝隙的前提下复现，标 **NOT RUN**（最终文件仍由固定 SHA-256 兜底）。

## 截图清单（`docs/assets/`，2240×1480 物理像素，真实窗口截取）

`gui-beta2-select.png`（选择页默认六项与筛选）、`gui-beta2-review.png`（后台计划审阅：PlanHash/目录版本/计数）、`gui-beta2-execute.png`（计划作废后 Start 门控禁用）、`gui-beta2-result.png`（结果页真实初始态"本会话尚未执行"）、`gui-beta2-recovery.png`（真实 Reboot required 横幅）、`gui-beta2-storage.png`（可编辑草稿校验通过、Save 就绪）、`gui-beta2-overview.png`（概览页后台 doctor 结果）。
