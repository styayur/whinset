#requires -Version 5.1
# Whinset GUI (WPF view). Pure UI layer:
# - data shaping lives in ui/Whinset.Gui.Model.ps1 (pure, testable functions);
# - all product behavior runs as CLI child processes (whinset.ps1 plan/apply/cancel/doctor/storage/recover);
# - every CLI call is asynchronous: the window never blocks, stale results are discarded,
#   hung children are killed at their timeout, and duplicate submissions are refused;
# - the GUI never imports the Whinset module and never executes settings files;
# - live progress comes from the JSONL event protocol (-EventsPath), tail-only.

Add-Type -AssemblyName WindowsBase
Add-Type -AssemblyName PresentationFramework
Add-Type -AssemblyName PresentationCore
$ErrorActionPreference = 'Stop'
$startupWatch = [Diagnostics.Stopwatch]::StartNew()
try {
    if (-not ('WhinsetGuiDpi.NativeMethods' -as [type])) {
        Add-Type -Namespace WhinsetGuiDpi -Name NativeMethods -MemberDefinition '[System.Runtime.InteropServices.DllImport("user32.dll")] public static extern bool SetProcessDPIAware();' -ErrorAction Stop
    }
    [void][WhinsetGuiDpi.NativeMethods]::SetProcessDPIAware()
} catch { }

$uiRoot = $PSScriptRoot
if (-not $uiRoot) { $uiRoot = Split-Path $MyInvocation.MyCommand.Path -Parent }
$root = Split-Path $uiRoot -Parent
. (Join-Path $uiRoot 'Whinset.Gui.Model.ps1')

$script:CliPath = Join-Path $root 'whinset.ps1'
$script:RootDir = $root
if (-not (Test-Path -LiteralPath $script:CliPath)) { throw "whinset.ps1 not found next to the UI: $script:CliPath" }
$script:PsExe = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
if (-not (Test-Path -LiteralPath $script:PsExe)) { $script:PsExe = (Get-Command powershell.exe).Source }
$script:AniEncoding = [Text.Encoding]::Default

$script:InstanceMutex = New-Object System.Threading.Mutex($false, 'Whinset.Gui.SingleInstance')
if (-not $script:InstanceMutex.WaitOne(0)) {
    [Console]::Out.WriteLine('Whinset GUI is already running.')
    exit 0
}

$script:Catalog = $null
$script:CheckedKeys = @{}
$script:PackageRows = @{}
$script:ItemStatus = @{}
$script:Plan = $null
$script:PlanHasBlockers = $false
$script:ReviewedSignature = ''
$script:ReviewedPackageKeys = @()
$script:PlanRequestedSignature = ''
$script:PlanRunning = $false
$script:SettingsPath = (Get-WhinsetGuiSettingsPath)
$script:RunEventsPath = ''
$script:EventLine = 0
$script:ActiveJob = $null
$script:LastRunKind = ''
$script:RunDirectory = ''
$script:RunEventsAll = @()
$script:LastResultSummary = $null
$script:LastResultPayload = ''

# ---------- background CLI operation engine ----------
$script:Ops = @()
$script:OpCounter = 0
$script:OpTempRoot = Join-Path (Join-Path ([IO.Path]::GetTempPath()) 'Whinset-Gui') 'ops'
$script:DraftDir = Join-Path (Join-Path ([IO.Path]::GetTempPath()) 'Whinset-Gui') 'drafts'
$script:OpTimeoutSec = @{ 'version' = 60; 'doctor' = 180; 'plan' = 300; 'status' = 120; 'cancel' = 90; 'recover-inspect' = 120; 'storage-inspect' = 180; 'storage-validate' = 180; 'storage-save' = 180; 'storage-defaults' = 120 }
$script:OpButtons = @{
    'plan'             = @('ReviewBtn')
    'cancel'           = @('CancelBtn')
    'status'           = @('StatusRefreshBtn')
    'recover-inspect'  = @('RecoverInspectBtn','RecoverRefreshBtn')
    'storage-inspect'  = @('StorageReloadBtn')
    'storage-validate' = @('StorageValidateBtn')
    'storage-save'     = @('StorageSaveBtn')
    'storage-defaults' = @('StorageDefaultsBtn')
}

# ---------- XAML ----------
$xamlText = [IO.File]::ReadAllText((Join-Path $uiRoot 'Whinset.Gui.xaml'), (New-Object Text.UTF8Encoding($false)))
$window = [System.Windows.Markup.XamlReader]::Load((New-Object System.Xml.XmlNodeReader ([xml]$xamlText)))

$script:Ui = @{}
foreach ($name in @('MainTabs','VersionText','EnvStatusText','StatusText','DoctorGrid','PackageGrid','SearchBox','FilterBox','EmptySelectText','SelectCountText','DefaultBtn','ClearSelBtn','ExportPresetBtn','NextToReviewBtn','ReviewBtn','NextToExecuteBtn','PlanInfoText','PlanGrid','BlockersText','StorageSummaryText','StorageTargetText','StorageIssueText','StorageReloadBtn','StorageValidateBtn','StorageSaveBtn','StorageRevertBtn','StorageDefaultsBtn','StorageDriveBox','StorageRerootBtn','StorageRoleBox','StoragePathBox','StorageApplyPathBtn','RootsGrid','DisksGrid','RefreshDrivesBtn','ImportBtn','ExportBtn','SettingsText','OpenSettingsFileBtn','StartBtn','CancelBtn','OpenRunFolderBtn','RunProgressBar','ExecSummaryText','ElevationBannerText','EventListBox','ResultBannerText','ResultSummaryText','ContractGrid','ResultDetailText','StatusRefreshBtn','RecoverInspectBtn','RecoverRefreshBtn','RecoverRetryBtn','RecoveryBannerText','RecoveryDetailText','PendingGrid','OpenRecoveryRunFolderBtn','ExportResultBtn','OpenResultRunFolderBtn')) {
    $script:Ui[$name] = $window.FindName($name)
    if ($null -eq $script:Ui[$name]) { throw "XAML control missing: $name" }
}

# ---------- helpers ----------
function Set-Status([string]$Text) { $script:Ui.StatusText.Text = $Text }

function Add-EventLine([string]$Text) {
    $list = $script:Ui.EventListBox
    $list.Items.Add([pscustomobject]@{ Display = $Text }) | Out-Null
    if ($list.Items.Count -gt 600) { $list.Items.RemoveAt(0) }
    if ($list.Items.Count -gt 0) { $list.ScrollIntoView($list.Items[$list.Items.Count - 1]) | Out-Null }
}

function Format-WhinsetGuiEvent([psobject]$Event) {
    $name = [string](Get-WhinsetStorageValueSafe $Event 'Event' '?')
    $severity = [string](Get-WhinsetStorageValueSafe $Event 'Severity' '')
    $message = [string](Get-WhinsetStorageValueSafe $Event 'Message' '')
    $details = @()
    foreach ($property in $Event.PSObject.Properties) {
        if ($property.Name -in @('SchemaVersion','Event','RunId','Timestamp','Phase','Severity','Message','Progress')) { continue }
        $value = $property.Value
        if ($null -eq $value) { continue }
        if ($value -is [System.Collections.IEnumerable] -and $value -isnot [string]) { $value = ($value -join ',') }
        $details += "$($property.Name)=$value"
    }
    $line = $name
    if ($severity) { $line = "$name [$severity]" }
    if ($message) { $line += "  $message" }
    if ($details.Count -gt 0) { $line += "  (" + ($details -join ' ') + ')' }
    return $line
}

function Get-WhinsetCliProcessArguments {
    param([Parameter(Mandatory)][string[]]$CliArguments)
    $escapedCli = $script:CliPath.Replace("'", "''")
    $tokens = @($CliArguments | ForEach-Object { $t = [string]$_; if ($t -like '-*' -or $t -match '^[A-Za-z0-9]+(,[A-Za-z0-9]+)+$') { $t } else { "'" + $t.Replace("'", "''") + "'" } })
    $inner = "[Console]::OutputEncoding = New-Object System.Text.UTF8Encoding(`$false); & '$escapedCli' " + ($tokens -join ' ') + "; exit `$LASTEXITCODE"
    return ('-NoLogo -NoProfile -ExecutionPolicy Bypass -Command "' + $inner + '"')
}

function Start-WhinsetCliBackground {
    param([Parameter(Mandatory)][string[]]$CliArguments, [Parameter(Mandatory)][string]$WorkDirectory)
    $outFile = Join-Path $WorkDirectory 'stdout.txt'
    $errFile = Join-Path $WorkDirectory 'stderr.txt'
    $quoted = Get-WhinsetCliProcessArguments -CliArguments $CliArguments
    $p = Start-Process -FilePath $script:PsExe -ArgumentList $quoted -WorkingDirectory $script:RootDir -WindowStyle Hidden -PassThru -RedirectStandardOutput $outFile -RedirectStandardError $errFile
    return [pscustomobject]@{ Process = $p; OutFile = $outFile; ErrFile = $errFile }
}

function Start-WhinsetGuiOperation {
    param(
        [Parameter(Mandatory)][string]$Kind,
        [Parameter(Mandatory)][string[]]$CliArguments,
        [Parameter(Mandatory)][scriptblock]$OnComplete
    )
    foreach ($running in @($script:Ops)) {
        if ($running.Kind -eq $Kind -and -not $running.Done) { return $null }
    }
    if (-not (Test-Path -LiteralPath $script:OpTempRoot)) { New-Item -ItemType Directory -Path $script:OpTempRoot -Force | Out-Null }
    if (-not (Test-Path -LiteralPath $script:DraftDir)) { New-Item -ItemType Directory -Path $script:DraftDir -Force | Out-Null }
    $script:OpCounter++
    $opDir = Join-Path $script:OpTempRoot ('op-' + $script:OpCounter + '-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
    New-Item -ItemType Directory -Path $opDir -Force | Out-Null
    try {
        $proc = Start-WhinsetCliBackground -CliArguments $CliArguments -WorkDirectory $opDir
    } catch {
        Remove-Item -LiteralPath $opDir -Recurse -Force -ErrorAction SilentlyContinue
        throw
    }
    $timeout = [int]$script:OpTimeoutSec[$Kind]
    if (-not $timeout) { $timeout = 300 }
    $op = New-Object PSObject -Property @{
        Id = $script:OpCounter; Kind = $Kind; Process = $proc.Process; OutFile = $proc.OutFile; ErrFile = $proc.ErrFile
        Dir = $opDir; DraftFile = ''; Deadline = (Get-Date).AddSeconds($timeout); Done = $false; Stale = $false; Outcome = ''; OnComplete = $OnComplete
    }
    $script:Ops = @($script:Ops) + @($op)
    foreach ($buttonName in @($script:OpButtons[$Kind])) {
        if (-not $buttonName) { continue }
        $script:Ui[$buttonName].IsEnabled = $false
    }
    $script:OpTimer.IsEnabled = $true
    return $op
}

function Invalidate-WhinsetGuiOperations {
    param([Parameter(Mandatory)][string]$Kind)
    foreach ($op in @($script:Ops)) {
        if ($op.Kind -eq $Kind -and -not $op.Done) { $op.Stale = $true }
    }
}

function Complete-WhinsetGuiOperation {
    param([Parameter(Mandatory)]$Op)
    $Op.Done = $true
    $script:Ops = @($script:Ops | Where-Object { $_ -ne $Op })
    $exit = -1
    try { $exit = [int]$Op.Process.ExitCode } catch { }
    $stdout = ''
    $stderr = ''
    try { if (Test-Path -LiteralPath $Op.OutFile) { $stdout = [IO.File]::ReadAllText($Op.OutFile, [Text.Encoding]::UTF8) } } catch { }
    try { if (Test-Path -LiteralPath $Op.ErrFile) { $stderr = [IO.File]::ReadAllText($Op.ErrFile, [Text.Encoding]::UTF8) } } catch { }
    Remove-Item -LiteralPath $Op.Dir -Recurse -Force -ErrorAction SilentlyContinue
    if ($Op.DraftFile -and (Test-Path -LiteralPath $Op.DraftFile)) { Remove-Item -LiteralPath $Op.DraftFile -Force -ErrorAction SilentlyContinue }
    foreach ($buttonName in @($script:OpButtons[$Op.Kind])) {
        if (-not $buttonName) { continue }
        if ($buttonName -eq 'CancelBtn') { $script:Ui[$buttonName].IsEnabled = [bool]($null -ne $script:ActiveJob); continue }
        $script:Ui[$buttonName].IsEnabled = $true
    }
    $result = [pscustomobject]@{ ExitCode = $exit; Output = $stdout; Error = $stderr; Outcome = $Op.Outcome; Stale = $Op.Stale; Kind = $Op.Kind }
    & $Op.OnComplete $result
}

# ---------- selection and plan state ----------
function Find-VisualCheckBoxes($root) {
    $found = @()
    if ($null -eq $root) { return $found }
    $count = [System.Windows.Media.VisualTreeHelper]::GetChildrenCount($root)
    for ($i = 0; $i -lt $count; $i++) {
        $child = [System.Windows.Media.VisualTreeHelper]::GetChild($root, $i)
        if ($child -is [System.Windows.Controls.CheckBox]) { $found += $child }
        $found += Find-VisualCheckBoxes $child
    }
    return $found
}

function Get-SelectionSignature {
    param([string[]]$Keys = @((Get-SelectedKeys)))
    return (($Keys | Sort-Object) -join ',')
}

function Update-SelectCountOnly {
    $selectedCount = @(Get-SelectedKeys).Count
    $visibleCount = @($script:Ui.PackageGrid.Items).Count
    $total = @($script:Catalog.Packages).Count
    $script:Ui.SelectCountText.Text = "Selected 已选 $selectedCount / $total (showing $visibleCount)"
}

function Update-SettingsView {
    $path = $script:SettingsPath
    $settings = Get-WhinsetGuiSettings -Path $path
    if ($null -eq $settings) {
        $script:Ui.SettingsText.Text = "No settings file yet at`n$path"
    } else {
        $script:Ui.SettingsText.Text = "Settings file 配置文件: $path`n`n" + ($settings | ConvertTo-Json -Depth 8)
    }
}

function Update-StartButtonState {
    $reviewedReady = ($null -ne $script:Plan) -and (-not $script:PlanHasBlockers) -and ((Get-SelectionSignature) -eq $script:ReviewedSignature) -and $script:ReviewedSignature -ne ''
    $script:Ui.NextToExecuteBtn.IsEnabled = [bool]($reviewedReady -and ($null -eq $script:ActiveJob))
    $script:Ui.StartBtn.IsEnabled = [bool]($reviewedReady -and ($null -eq $script:ActiveJob))
    $script:Ui.NextToReviewBtn.IsEnabled = [bool](-not $script:PlanRunning)
}

function Invalidate-WhinsetGuiPlan {
    param([Parameter(Mandatory)][string]$Reason)
    $hadState = ($null -ne $script:Plan) -or ($script:ReviewedSignature -ne '')
    $script:Plan = $null
    $script:PlanHasBlockers = $false
    $script:ReviewedSignature = ''
    $script:ReviewedPackageKeys = @()
    Invalidate-WhinsetGuiOperations -Kind 'plan'
    $script:PlanRequestedSignature = ''
    if ($hadState) {
        $script:Ui.PlanInfoText.Text = ('Plan invalidated 计划已作废: ' + $Reason) + "`n" + '请回到「2 审阅」重新生成计划后再执行。'
        $script:Ui.NextToExecuteBtn.IsEnabled = $false
        $script:Ui.StartBtn.IsEnabled = $false
    }
    Set-Status ('Plan invalidated 计划已作废: ' + $Reason)
}

function Update-SelectGrid {
    if ($null -eq $script:Catalog) { return }
    $filter = [string]$script:Ui.SearchBox.Text
    $filterName = switch ([int]$script:Ui.FilterBox.SelectedIndex) {
        1 { 'Default' }
        2 { 'Installed' }
        3 { 'NotInstalled' }
        default { 'All' }
    }
    $rows = @()
    foreach ($p in $script:Catalog.Packages) {
        $key = [string]$p.Key
        if (-not $script:PackageRows.ContainsKey($key)) {
            $script:PackageRows[$key] = [pscustomobject]@{
                IsChecked  = [bool]$script:CheckedKeys[$key]
                Key        = $key
                Name       = [string]$p.Name
                GroupsText = ($p.Groups -join ', ')
                Source     = [string]$p.Source
                StatusText = [string]$script:ItemStatus[$key]
                Id         = [string]$p.Id
            }
        }
        $row = $script:PackageRows[$key]
        $script:CheckedKeys[$key] = [bool]$row.IsChecked
        $row.StatusText = [string]$script:ItemStatus[$key]
        if (Test-WhinsetGuiPackageFilter -Row $row -Text $filter -Filter $filterName) { $rows += $row }
    }
    $script:Ui.PackageGrid.ItemsSource = $rows
    if (@($rows).Count -eq 0) { $script:Ui.EmptySelectText.Visibility = [System.Windows.Visibility]::Visible } else { $script:Ui.EmptySelectText.Visibility = [System.Windows.Visibility]::Collapsed }
    Update-SelectCountOnly
}

function Get-SelectedKeys {
    $keys = @()
    foreach ($p in $script:Catalog.Packages) {
        $row = $script:PackageRows[[string]$p.Key]
        if ($null -ne $row -and $row.IsChecked -eq $true) {
            $keys += [string]$p.Key
            $script:CheckedKeys[[string]$p.Key] = $true
        } else {
            $script:CheckedKeys[[string]$p.Key] = $false
        }
    }
    return $keys
}

# ---------- plan (async) ----------
function Request-WhinsetPlan {
    if ($null -eq $script:Catalog) { return }
    $keys = @(Get-SelectedKeys)
    if ($keys.Count -eq 0) { Set-Status 'Select at least one package 请选择至少一个软件'; return }
    $op = Start-WhinsetGuiOperation -Kind 'plan' -CliArguments @('plan', '-Package', ($keys -join ','), '-Json') -OnComplete { param($r) Complete-WhinsetPlan $r }
    if ($null -eq $op) { Set-Status 'Plan generation already running 计划正在生成中（重复提交已忽略）'; return }
    $script:PlanRunning = $true
    $script:PlanRequestedSignature = (Get-SelectionSignature -Keys $keys)
    Set-Status 'Generating plan 正在生成计划（后台执行，窗口保持响应）…'
}

function Complete-WhinsetPlan {
    param($r)
    $script:PlanRunning = $false
    $script:Ui.ReviewBtn.IsEnabled = $true
    if ($r.Stale) { Set-Status 'Plan result discarded — selection changed while generating 生成期间选择已变更，结果已作废'; Update-StartButtonState; return }
    if ($r.Outcome -eq 'timeout') { Set-Status 'Plan generation timed out; the child process was stopped 计划生成超时，子进程已终止'; Update-StartButtonState; return }
    $trimmed = ($r.Output).Trim()
    $startIndex = $trimmed.IndexOf('{')
    $plan = $null
    if ($startIndex -ge 0) { try { $plan = Convert-WhinsetGuiPlan -Json $trimmed.Substring($startIndex) } catch { $plan = $null } }
    if ($r.ExitCode -ne 0 -or $null -eq $plan) {
        $msg = ($r.Error).Trim()
        if ($startIndex -ge 0) {
            try { $errObj = ConvertFrom-WhinsetGuiJson -Text $trimmed.Substring($startIndex); if ($errObj.Error) { $msg = [string]$errObj.Error } } catch { }
        }
        if (-not $msg) { $msg = 'no parseable plan JSON 未返回可解析的计划 JSON (exit ' + $r.ExitCode + ')' }
        Update-StartButtonState
        Set-Status ('Plan failed 计划生成失败: ' + $msg)
        return
    }
    $script:Plan = $plan
    $script:ReviewedPackageKeys = @(Get-SelectedKeys)
    $script:ReviewedSignature = (Get-SelectionSignature -Keys $script:ReviewedPackageKeys)
    $script:PlanRequestedSignature = $script:ReviewedSignature
    $script:PlanHasBlockers = ([int]$plan.Blockers.Count -gt 0)
    $script:Ui.PlanInfoText.Text = ("Plan hash 计划哈希: {0}`nCatalog 目录: {1}    Elevation required 需要提权: {2}`nSelected 选定: {3}    Missing 待安装: {4}    Already installed 已安装: {5}    Unknown 未知: {6}" -f $plan.PlanHash, $plan.CatalogVersion, $plan.RequiresElevation, $plan.SelectedCount, $plan.MissingCount, $plan.AlreadyInstalledCount, $plan.UnknownCount)
    $script:Ui.PlanGrid.ItemsSource = $plan.Operations
    foreach ($op2 in $plan.Operations) {
        if ($op2.Key -and $op2.Kind -eq 'package' -and $script:ItemStatus.ContainsKey([string]$op2.Key)) { $script:ItemStatus[[string]$op2.Key] = [string]$op2.Status }
    }
    Update-SelectGrid
    if ($plan.Blockers.Count -gt 0 -or $plan.Warnings.Count -gt 0) {
        $script:Ui.BlockersText.Text = ((@($plan.Blockers) + @($plan.Warnings)) -join "`n")
        $script:Ui.BlockersText.Visibility = [System.Windows.Visibility]::Visible
    } else {
        $script:Ui.BlockersText.Visibility = [System.Windows.Visibility]::Collapsed
    }
    Update-RootsGrid $plan.Storage
    Update-StartButtonState
    Set-Status "Plan ready 计划已生成（$($plan.Operations.Count) operations）"
}

function Update-RootsGrid {
    param($Storage)
    $items = @()
    if ($null -ne $Storage) {
        $layout = [string](Get-WhinsetStorageValueSafe $Storage 'Layout' '')
        if ($layout -and -not $script:StorageDraft) { $script:Ui.StorageSummaryText.Text = "Layout 布局: $layout" }
        $roots = Get-WhinsetStorageValueSafe $Storage 'Roots' $null
        if ($null -ne $roots) {
            foreach ($property in $roots.PSObject.Properties) {
                $items += [pscustomobject]@{ Role = $property.Name; PathText = [string]$property.Value }
            }
        }
    }
    if (-not $script:StorageDraft) { $script:Ui.RootsGrid.ItemsSource = $items }
}

# ---------- run engine (apply / recover -Retry) ----------
function Start-WhinsetGuiRun {
    param([Parameter(Mandatory)][string[]]$CliArguments, [Parameter(Mandatory)][string]$Kind, [string]$StartStatus = '')
    if ($null -ne $script:ActiveJob) { return $false }
    $runId = 'gui-' + (Get-Date -Format 'yyyyMMdd-HHmmss') + '-' + ([guid]::NewGuid().ToString('N').Substring(0, 6))
    $runDir = Join-Path (Join-Path ([IO.Path]::GetTempPath()) 'Whinset-Gui') $runId
    New-Item -ItemType Directory -Path $runDir -Force | Out-Null
    $eventsPath = Join-Path $runDir 'events.jsonl'
    $script:RunEventsPath = $eventsPath
    $script:RunDirectory = $runDir
    $script:EventLine = 0
    $script:RunEventsAll = @()
    $script:LastResultSummary = $null
    $script:LastResultPayload = ''
    $script:LastRunKind = $Kind
    $script:Ui.EventListBox.Items.Clear() | Out-Null
    $script:Ui.ContractGrid.ItemsSource = @()
    $script:Ui.ResultBannerText.Text = '正在执行… Running in progress'
    $script:Ui.ResultSummaryText.Text = ''
    $script:Ui.ResultDetailText.Text = ''
    $script:Ui.ElevationBannerText.Text = ''
    $script:Ui.ExecSummaryText.Text = '运行已启动，等待 JSONL 事件…'
    $script:Ui.RunProgressBar.Visibility = [System.Windows.Visibility]::Visible
    Add-EventLine ("run dir: $runDir")
    $script:Ui.StartBtn.IsEnabled = $false
    $script:Ui.NextToExecuteBtn.IsEnabled = $false
    $script:Ui.RecoverRetryBtn.IsEnabled = $false
    $script:Ui.CancelBtn.IsEnabled = $true
    if ($StartStatus) { Set-Status $StartStatus } else { Set-Status "Running $runId — cooperative cancel available 运行中，可随时协作取消（不结束安装器进程）" }
    $script:ActiveJob = Start-WhinsetCliBackground -CliArguments (@($CliArguments) + @('-Json', '-EventsPath', $eventsPath)) -WorkDirectory $runDir
    $script:RunTimer.IsEnabled = $true
    $script:Ui.MainTabs.SelectedIndex = 2
    return $true
}

function Complete-WhinsetGuiRun {
    $job = $script:ActiveJob
    if ($null -eq $job) { return }
    $script:ActiveJob = $null
    $script:RunTimer.IsEnabled = $false
    $script:Ui.CancelBtn.IsEnabled = $false
    $job.Process.WaitForExit()
    $tail = Get-WhinsetGuiNewEvents -Path $script:RunEventsPath -StartLine $script:EventLine
    $script:EventLine = [int]$tail.NextLine
    foreach ($event in $tail.Events) {
        Add-EventLine (Format-WhinsetGuiEvent $event)
        $script:RunEventsAll = @($script:RunEventsAll) + @($event)
    }
    $script:Ui.RunProgressBar.Visibility = [System.Windows.Visibility]::Collapsed
    $code = [int]$job.Process.ExitCode
    $output = if (Test-Path -LiteralPath $job.OutFile) { [IO.File]::ReadAllText($job.OutFile, [Text.Encoding]::UTF8) } else { '' }
    $errText = if (Test-Path -LiteralPath $job.ErrFile) { [IO.File]::ReadAllText($job.ErrFile, [Text.Encoding]::UTF8) } else { '' }
    $trimmed = $output.Trim()
    $startIndex = $trimmed.IndexOf('{')
    $parsed = $null
    if ($startIndex -ge 0) { try { $parsed = Convert-WhinsetGuiApplyResult -Json ($trimmed.Substring($startIndex)) } catch { $parsed = $null } }
    if ($null -ne $parsed) {
        $summary = Get-WhinsetGuiContractSummary -Items $parsed.Items -ExitCode $parsed.ExitCode -Status $parsed.Status -RunId $parsed.RunId -PlanHash $parsed.PlanHash -FailureReason $parsed.Error -LogPath $parsed.LogPath
        $script:LastResultSummary = $summary
        $script:LastResultPayload = $trimmed.Substring($startIndex)
        $script:Ui.ContractGrid.ItemsSource = $summary.Items
        $script:Ui.ResultBannerText.Text = $summary.BannerText
        $script:Ui.ResultSummaryText.Text = $summary.SummaryText
        $detailLines = @("RunId: $($summary.RunId)", "PlanHash: $($summary.PlanHash)")
        if ($summary.LogPath) { $detailLines += "LogPath: $($summary.LogPath)" }
        if ($summary.FailureReason) { $detailLines += "FailureReason: $($summary.FailureReason)" }
        if ($summary.RestartRequired) { $detailLines += 'Restart required 需要重启：重启后到「5 恢复」页确认后执行 recover -Retry。' }
        else { $detailLines += '恢复检查为只读；如需重试请在「5 恢复」页审阅待恢复项后确认执行（内部仍调用 whinset recover -Retry）。' }
        $script:Ui.ResultDetailText.Text = ($detailLines -join "`n")
        Set-Status ("Run finished: exit $($parsed.ExitCode) — $($parsed.Status)")
    } else {
        $script:LastResultSummary = $null
        $script:LastResultPayload = ''
        $script:Ui.ContractGrid.ItemsSource = @()
        $script:Ui.ResultBannerText.Text = "运行结束但未返回可解析的 JSON 契约结果 (exit $code)"
        $script:Ui.ResultSummaryText.Text = '未将缺少证据的输出推断为成功；请查看 stderr/stdout 与运行目录日志。'
        $rawDetail = ($errText.Trim() + "`n" + $trimmed).Trim()
        if ($rawDetail.Length -gt 6000) { $rawDetail = $rawDetail.Substring(0, 6000) + '...[truncated]' }
        $script:Ui.ResultDetailText.Text = $rawDetail
        Set-Status ("Run finished: exit $code — no parseable JSON contract")
    }
    Update-StartButtonState
    $script:Ui.MainTabs.SelectedIndex = 3
    Request-RecoverInspect
}

# ---------- storage tab ----------
$script:StorageDraft = $null
$script:StorageLoaded = $null
$script:StorageBaseDoc = $null
$script:StorageEditable = $false
$script:StorageTargetPath = ''

function Update-StorageGrid {
    if ($null -eq $script:StorageDraft) { return }
    $items = @()
    foreach ($role in @('Apps','Runtime','Tools','Data','Cache','Temp','Projects','State','Artifacts','Cli')) {
        if ($script:StorageDraft.ContainsKey($role)) { $items += [pscustomobject]@{ Role = $role; PathText = [string]$script:StorageDraft[$role] } }
    }
    $script:Ui.RootsGrid.ItemsSource = $items
}

function Test-StorageDraftDirty {
    if ($null -eq $script:StorageDraft -or $null -eq $script:StorageLoaded) { return $false }
    if (@($script:StorageDraft.Keys).Count -ne @($script:StorageLoaded.Keys).Count) { return $true }
    foreach ($key in $script:StorageDraft.Keys) {
        if ([string]$script:StorageDraft[$key] -ne [string]$script:StorageLoaded[$key]) { return $true }
    }
    return $false
}

function Update-StorageActionButtons {
    $running = @($script:Ops | Where-Object { -not $_.Done -and $_.Kind -like 'storage-*' }).Count -gt 0
    $editable = [bool]$script:StorageEditable -and $null -ne $script:StorageDraft -and $null -eq $script:ActiveJob
    $dirty = Test-StorageDraftDirty
    $script:Ui.StorageReloadBtn.IsEnabled = -not $running
    $script:Ui.StorageValidateBtn.IsEnabled = $editable -and -not $running
    $script:Ui.StorageSaveBtn.IsEnabled = $editable -and $dirty -and -not $running
    $script:Ui.StorageRevertBtn.IsEnabled = $dirty
    $script:Ui.StorageDefaultsBtn.IsEnabled = $editable -and -not $running
    $script:Ui.StorageRerootBtn.IsEnabled = $editable -and -not $running
    $script:Ui.StorageApplyPathBtn.IsEnabled = $editable -and -not $running
}

function Request-StorageInspect {
    $op = Start-WhinsetGuiOperation -Kind 'storage-inspect' -CliArguments @('storage','inspect','-Json') -OnComplete { param($r) Complete-StorageRead $r }
    if ($null -eq $op) { Set-Status 'Storage query already running 存储查询进行中（重复提交已忽略）'; return }
    Set-Status 'Reading effective storage settings 正在读取生效存储配置（后台，只读）…'
}

function Complete-StorageRead {
    param($r)
    if ($r.Stale) { Update-StorageActionButtons; return }
    if ($r.Outcome -eq 'timeout') {
        $script:Ui.StorageIssueText.Text = 'Storage query timed out; the child process was stopped 存储查询超时，子进程已终止。未将缺少证据的输出推断为成功。'
        Set-Status 'Storage query timed out 存储查询超时（子进程已终止）'
        Update-StorageActionButtons
        return
    }
    $trimmed = ($r.Output).Trim()
    $startIndex = $trimmed.IndexOf('{')
    $report = $null
    if ($startIndex -ge 0) { try { $report = Convert-WhinsetGuiStorageReport -Json $trimmed.Substring($startIndex) } catch { $report = $null } }
    if ($null -eq $report -or [string]::IsNullOrWhiteSpace($report.Layout) -and -not $report.Error) {
        $script:Ui.StorageIssueText.Text = ('Storage query returned no parseable JSON 存储查询未返回可解析 JSON (exit ' + $r.ExitCode + ')。')
        Update-StorageActionButtons
        return
    }
    if ($report.Error -and -not $report.Ok -and -not $report.Storage) {
        $script:Ui.StorageIssueText.Text = ('Storage query failed 存储查询失败: ' + $report.Error)
        Update-StorageActionButtons
        return
    }
    $script:StorageBaseDoc = Get-WhinsetStorageValueSafe $report.Document 'Settings' $null
    $draft = @{}
    foreach ($row in $report.Rows) { $draft[[string]$row.Role] = [string]$row.PathText }
    $script:StorageDraft = $draft
    $script:StorageLoaded = @{}
    foreach ($key in $draft.Keys) { $script:StorageLoaded[$key] = $draft[$key] }
    $script:StorageEditable = [bool]$report.Editable
    $script:StorageTargetPath = [string]$report.TargetPath
    Update-StorageGrid
    $exists = if ($report.TargetExists) { '已存在' } else { '不存在' }
    $script:Ui.StorageTargetText.Text = ('生效设置文件: ' + [string]$report.TargetPath + '  (source ' + [string]$report.TargetSource + ', 已存在: ' + $exists + ')')
    $verified = if ($report.VolumesVerified) { '已实时校验' } else { '未通过/未校验' }
    $savedNote = if (-not $report.SavedReadable) { '；已保存配置无法读取，下方为出厂默认（仅供参考）' } elseif ($report.Action -eq 'defaults') { '；当前显示出厂默认' } else { '' }
    $script:Ui.StorageSummaryText.Text = ('Layout 布局: ' + [string]$report.Layout + '；卷身份 ' + $verified + '；可编辑: ' + $(if ($report.Editable) { '是' } else { '否' }) + $savedNote + '。修改仅作用于草稿，保存前会先校验。')
    $issueLines = @()
    if ($report.Error -and $report.Ok) { $issueLines += $report.Error }
    foreach ($issue in $report.Issues) { $issueLines += [string]$issue }
    $script:Ui.StorageIssueText.Text = ($issueLines -join "`n")
    Update-StorageDriveBox
    Update-StorageActionButtons
    Set-Status 'Storage settings loaded 存储配置已载入（后台读取完成）'
}

function Update-StorageDriveBox {
    $systemLetter = ([IO.Path]::GetPathRoot($env:SystemDrive) -replace '[:\\]', '').ToUpperInvariant()
    $script:Ui.StorageDriveBox.Items.Clear()
    foreach ($drive in @(Get-WhinsetGuiDriveReport)) {
        $letter = ([string]$drive.Letter -replace '[:\\]', '').ToUpperInvariant()
        if ($letter -eq $systemLetter) { continue }
        $item = [pscustomobject]@{ Display = ('{0} ({1}, 剩余 {2} GB)' -f $drive.Letter, $drive.FileSystem, $drive.FreeGB); Letter = ($letter + ':\') }
        [void]$script:Ui.StorageDriveBox.Items.Add($item)
    }
    if ($script:Ui.StorageDriveBox.Items.Count -gt 0) { $script:Ui.StorageDriveBox.SelectedIndex = 0 }
}

function Request-StorageDraftOp {
    param([Parameter(Mandatory)][ValidateSet('validate','save')][string]$Action)
    if ($null -eq $script:StorageDraft -or -not $script:StorageEditable) { Set-Status 'No editable storage draft 没有可编辑的存储草稿'; return }
    $localErrors = @()
    foreach ($key in $script:StorageDraft.Keys) {
        $check = Test-WhinsetGuiStoragePathShape -Path ([string]$script:StorageDraft[$key])
        if (-not $check.Ok) { $localErrors += ("{0}: {1}" -f $key, ($check.Errors -join '; ')) }
    }
    if ($localErrors.Count -gt 0) {
        $script:Ui.StorageIssueText.Text = ('Draft path check 草稿路径检查: ' + ($localErrors -join ' | '))
        Set-Status 'Draft has invalid paths 草稿存在非法路径，未提交校验'
        return
    }
    $draftFile = Join-Path $script:DraftDir ('draft-' + [guid]::NewGuid().ToString('N') + '.json')
    try {
        [void](New-WhinsetGuiStorageDraftJson -Roots $script:StorageDraft -BaseDocument $script:StorageBaseDoc -DestinationPath $draftFile)
    } catch {
        $script:Ui.StorageIssueText.Text = ('Draft build failed 草稿生成失败: ' + [string]$_.Exception.Message)
        return
    }
    $op = Start-WhinsetGuiOperation -Kind ('storage-' + $Action) -CliArguments @('storage', $Action, '-SettingsPath', $draftFile, '-Json') -OnComplete { param($r) Complete-StorageDraftOp $r }
    if ($null -eq $op) { Remove-Item -LiteralPath $draftFile -Force -ErrorAction SilentlyContinue; Set-Status ('Storage ' + $Action + ' already running ' + $Action + ' 进行中（重复提交已忽略）'); return }
    $op.DraftFile = $draftFile
    if ($Action -eq 'validate') { Set-Status 'Validating draft storage layout 正在校验草稿存储布局（后台，含实时卷身份绑定）…' }
    else { Set-Status 'Saving storage settings 正在保存存储设置（后台）…' }
    Update-StorageActionButtons
}

function Complete-StorageDraftOp {
    param($r)
    $Action = ([string]$r.Kind) -replace '^storage-', ''
    $trimmed = ($r.Output).Trim()
    $startIndex = $trimmed.IndexOf('{')
    $report = $null
    if ($startIndex -ge 0) { try { $report = Convert-WhinsetGuiStorageReport -Json $trimmed.Substring($startIndex) } catch { $report = $null } }
    if ($r.Outcome -eq 'timeout') {
        $script:Ui.StorageIssueText.Text = ('Storage ' + $Action + ' timed out; the child process was stopped ' + $Action + ' 超时，子进程已终止。生效配置未被确认写入。')
        Set-Status ('Storage ' + $Action + ' timed out 存储操作超时（子进程已终止）')
        Update-StorageActionButtons
        return
    }
    if ($null -eq $report) {
        $msg = ($r.Error).Trim()
        if (-not $msg -and $startIndex -ge 0) { try { $errObj = ConvertFrom-WhinsetGuiJson -Text $trimmed.Substring($startIndex); if ($errObj.Error) { $msg = [string]$errObj.Error } } catch { } }
        if (-not $msg) { $msg = 'no parseable JSON (exit ' + $r.ExitCode + ')' }
        $script:Ui.StorageIssueText.Text = ('Storage ' + $Action + ' failed ' + $Action + ' 失败: ' + $msg)
        Update-StorageActionButtons
        return
    }
    $issueLines = @()
    if ($report.Error) { $issueLines += $report.Error }
    foreach ($issue in $report.Issues) { $issueLines += [string]$issue }
    $issueLines = @($issueLines | Where-Object { $_ })
    $script:Ui.StorageIssueText.Text = ($issueLines -join "`n")
    if ($report.Ok -and $Action -eq 'validate') {
        Set-Status 'Draft validated 草稿校验通过（含实时卷身份绑定）。可点击 Save 写入生效配置。'
    } elseif ($report.Ok -and $Action -eq 'save') {
        $script:StorageLoaded = @{}
        foreach ($key in $script:StorageDraft.Keys) { $script:StorageLoaded[$key] = $script:StorageDraft[$key] }
        Invalidate-WhinsetGuiPlan 'Storage settings saved 存储设置已保存'
        Set-Status 'Storage settings saved 存储设置已写入生效配置；计划已作废，请重新生成。'
        Request-StorageInspect
    } else {
        Set-Status ('Storage ' + $Action + ' refused ' + $Action + ' 被拒绝 (exit ' + $report.ExitCode + ')')
    }
    Update-StorageActionButtons
}

function Request-StorageDefaults {
    $op = Start-WhinsetGuiOperation -Kind 'storage-defaults' -CliArguments @('storage','defaults','-Json') -OnComplete { param($r) Complete-StorageDefaults $r }
    if ($null -eq $op) { Set-Status 'Storage defaults query already running 默认值查询进行中'; return }
    Set-Status 'Loading factory default storage draft 正在载入出厂默认存储草稿（后台，只读）…'
}

function Complete-StorageDefaults {
    param($r)
    if ($r.Outcome -eq 'timeout') { $script:Ui.StorageIssueText.Text = 'Defaults query timed out 默认值查询超时'; Set-Status 'Defaults query timed out 默认值查询超时（子进程已终止）'; Update-StorageActionButtons; return }
    $trimmed = ($r.Output).Trim()
    $startIndex = $trimmed.IndexOf('{')
    $report = $null
    if ($startIndex -ge 0) { try { $report = Convert-WhinsetGuiStorageReport -Json $trimmed.Substring($startIndex) } catch { $report = $null } }
    if ($null -eq $report -or -not $report.Storage) {
        $script:Ui.StorageIssueText.Text = 'Defaults query returned no parseable JSON 默认值查询未返回可解析 JSON'
        Update-StorageActionButtons
        return
    }
    $draft = @{}
    foreach ($row in $report.Rows) { $draft[[string]$row.Role] = [string]$row.PathText }
    $script:StorageDraft = $draft
    $script:StorageEditable = $true
    Update-StorageGrid
    $script:Ui.StorageIssueText.Text = '已载入出厂默认草稿（尚未校验/保存）。默认根目录仍会先做实时卷身份校验。'
    Set-Status 'Factory default draft loaded 出厂默认草稿已载入 — Validate 校验后可 Save'
    Update-StorageActionButtons
}

# ---------- recovery tab ----------
function Request-RecoverInspect {
    $op = Start-WhinsetGuiOperation -Kind 'recover-inspect' -CliArguments @('recover','-Json') -OnComplete { param($r) Complete-RecoverInspect $r }
    if ($null -eq $op) { Set-Status 'Recovery inspection already running 恢复检测进行中（重复提交已忽略）'; return }
    Set-Status 'Running read-only recover -Json 正在执行只读恢复检查（后台，未传 -Retry）…'
}

function Complete-RecoverInspect {
    param($r)
    $script:Ui.RecoverInspectBtn.IsEnabled = $true
    $script:Ui.RecoverRefreshBtn.IsEnabled = $true
    if ($r.Stale) { return }
    $text = ($r.Output).Trim()
    $errorText = ($r.Error).Trim()
    $startIndex = $text.IndexOf('{')
    $report = $null
    if ($startIndex -ge 0) { try { $report = Convert-WhinsetGuiRecoverReport -Json $text.Substring($startIndex) } catch { $report = $null } }
    if ($r.Outcome -eq 'timeout') {
        $script:Ui.RecoveryBannerText.Text = '恢复检测超时，子进程已终止；未将缺少证据的输出推断为成功。'
        Set-Status 'Recovery check timed out 恢复检测超时（子进程已终止）'
        $script:Ui.RecoverRetryBtn.IsEnabled = $false
        return
    }
    if ($null -eq $report -or ((-not $report.Ok) -and -not $report.HasRun)) {
        $msg = if ($report -and $report.Error) { $report.Error } elseif ($errorText) { $errorText } else { "no parseable JSON (exit $($r.ExitCode))" }
        $pendingCount = 0
        if ($report) { $pendingCount = @($report.Pending).Count }
        $script:Ui.PendingGrid.ItemsSource = @()
        if ($report -and $pendingCount -gt 0) { $script:Ui.PendingGrid.ItemsSource = $report.Pending }
        $script:Ui.RecoveryBannerText.Text = ('恢复检测失败 (exit ' + $r.ExitCode + '): ' + $msg)
        $guidance = Get-WhinsetGuiRecoveryGuidance -Text $msg
        if ($guidance) { $script:Ui.RecoveryBannerText.Text = $guidance }
        $script:Ui.RecoveryDetailText.Text = ('whinset recover -Json (exit ' + $r.ExitCode + ', read-only — 未传 -Retry)') + "`n" + $msg
        $script:Ui.RecoverRetryBtn.IsEnabled = ($report -and [bool]$report.HasRun)
        return
    }
    $script:Ui.PendingGrid.ItemsSource = @($report.Pending)
    $banner = ''
    if ($report.RebootRequired) { $banner = '需要重启后继续（Reboot required）：请先重启 Windows，再回到本页确认执行 recover -Retry；同一启动周期内重试仍会返回 3010。' }
    elseif (@($report.Pending).Count -gt 0) { $banner = ('检测到 {0} 个待恢复操作（Run {1}）。重试将按已保存且哈希校验的计划继续；正在运行的安装器不会被强制结束。' -f @($report.Pending).Count, $report.RunId) }
    else { $banner = ('最近运行 {0} 状态无需恢复重试（可能已完成或等待确认）。' -f $report.RunId) }
    $script:Ui.RecoveryBannerText.Text = $banner
    $detail = @(('RunId: ' + $report.RunId), ('RebootRequired: ' + $report.RebootRequired + '; SameBoot: ' + $report.SameBoot))
    if ($report.RetryCommand) { $detail += ('RetryCommand: ' + $report.RetryCommand) }
    if ($report.RunDirectory) { $detail += ('RunDirectory: ' + $report.RunDirectory) }
    $raw = $text.Substring($startIndex)
    if ($raw.Length -gt 4000) { $raw = $raw.Substring(0, 4000) + '...[truncated]' }
    $detail += ('whinset recover -Json (exit ' + $r.ExitCode + ', read-only — 未传 -Retry)')
    $detail += $raw
    $script:Ui.RecoveryDetailText.Text = ($detail -join "`n")
    $script:Ui.ResultDetailText.Text = ('whinset recover -Json (exit ' + $r.ExitCode + ', read-only) — 详细待恢复项见「5 恢复」页。') + "`n" + $raw
    $script:Ui.RecoverRetryBtn.IsEnabled = [bool]($report.HasRun -and $null -eq $script:ActiveJob)
    Set-Status ("Read-only recovery inspection finished 只读恢复检测完成 (exit $($r.ExitCode))")
}

# ---------- handlers ----------
$script:Ui.DefaultBtn.Add_Click({
    $script:CheckedKeys = @{}
    foreach ($key in $script:PackageRows.Keys) { $script:PackageRows[$key].IsChecked = $false }
    foreach ($key in @('Notepad3','SevenZip','Git','GitHubCLI','fnm','uv')) { $script:CheckedKeys[$key] = $true; if ($script:PackageRows.ContainsKey($key)) { $script:PackageRows[$key].IsChecked = $true } }
    Update-SelectGrid
    Set-Status 'Default selection applied 已应用默认选择（6 项）'
})
$script:Ui.ClearSelBtn.Add_Click({
    $script:CheckedKeys = @{}
    foreach ($key in $script:PackageRows.Keys) { $script:PackageRows[$key].IsChecked = $false }
    Update-SelectGrid
    Set-Status 'Selection cleared 已清空选择'
})
$script:Ui.SearchBox.Add_TextChanged({ Update-SelectGrid })
$script:Ui.RefreshDrivesBtn.Add_Click({
    $script:Ui.DisksGrid.ItemsSource = @(Get-WhinsetGuiDriveReport)
    Update-StorageDriveBox
})

$script:Ui.ReviewBtn.Add_Click({ Request-WhinsetPlan })

$script:Ui.StartBtn.Add_Click({
    try {
        if ($null -eq $script:Plan) { Set-Status 'Generate a plan first 请先生成计划（审阅 标签页）'; return }
        if ((Get-SelectionSignature) -ne $script:ReviewedSignature) {
            $script:Ui.StartBtn.IsEnabled = $false
            Set-Status 'Selection changed after review — generate the plan again 选择已变更，请重新生成计划'
            return
        }
        $keys = @($script:ReviewedPackageKeys)
        if ($keys.Count -eq 0) { Set-Status 'No packages selected 未选择软件'; return }
        [void](Start-WhinsetGuiRun -CliArguments @('apply', '-Package', ($keys -join ',')) -Kind 'apply')
    } catch {
        $script:Ui.StartBtn.IsEnabled = [bool]($null -eq $script:ActiveJob)
        Set-Status ('Run error 启动错误: ' + [string]$_)
    }
})

$script:Ui.CancelBtn.Add_Click({
    $op = Start-WhinsetGuiOperation -Kind 'cancel' -CliArguments @('cancel','-Json') -OnComplete { param($r)
        $script:Ui.CancelBtn.IsEnabled = [bool]($null -ne $script:ActiveJob)
        if ($r.Outcome -eq 'timeout') { Set-Status 'Cancel request timed out 取消请求超时（子进程已终止）'; return }
        if ($r.ExitCode -ne 0) { Set-Status ('Cancel failed 取消请求失败: ' + (($r.Error).Trim())); return }
        try {
            $c = ConvertFrom-WhinsetGuiJson -Text ($r.Output).Trim()
            Add-EventLine ("cancel: RunId=$($c.RunId) Requested=$($c.Requested) AlreadyRequested=$($c.AlreadyRequested)")
            Set-Status 'Cancellation recorded 取消标记已写入；运行将在调度点停止（退出码 3）'
        } catch { Set-Status 'Cancellation requested 取消已请求' }
    }
    if ($null -eq $op) { Set-Status 'Cancel request already running 取消请求进行中'; return }
    Set-Status 'Requesting cancellation 正在请求取消（后台；协作式，正在运行的安装器会完成当前步骤）…'
})

$script:Ui.ImportBtn.Add_Click({
    $dialog = New-Object Microsoft.Win32.OpenFileDialog
    $dialog.Title = 'Import Whinset settings 导入配置'
    $dialog.Filter = 'settings.json|settings.json|JSON files|*.json|All files|*.*'
    if ([bool]$dialog.ShowDialog($window) -ne $true) { return }
    $check = Test-WhinsetGuiSettingsFile -Path $dialog.FileName
    if (-not [bool]$check.Ok) {
        [Windows.MessageBox]::Show($window, (($check.Errors) -join "`n"), 'Import validation failed 导入校验失败', [Windows.MessageBoxButton]::OK, [Windows.MessageBoxImage]::Warning) | Out-Null
        return
    }
    $answer = [Windows.MessageBox]::Show($window, "Import settings from`n$($dialog.FileName)`n`nThe current file is backed up automatically. 导入前会自动备份当前配置。", 'Import settings 导入配置', [Windows.MessageBoxButton]::YesNo, [Windows.MessageBoxImage]::Question)
    if ($answer -ne [Windows.MessageBoxResult]::Yes) { return }
    $result = Import-WhinsetGuiSettings -SourcePath $dialog.FileName -DestinationPath $script:SettingsPath
    Set-Status ('Imported 已导入。Backup 备份: ' + $result.Backup)
    Invalidate-WhinsetGuiPlan 'Settings imported 配置已导入'
    Update-SettingsView
})

$script:Ui.ExportBtn.Add_Click({
    $dialog = New-Object Microsoft.Win32.SaveFileDialog
    $dialog.Title = 'Export Whinset settings 导出配置'
    $dialog.Filter = 'settings.json|settings.json'
    $dialog.FileName = 'settings.json'
    if ([bool]$dialog.ShowDialog($window) -ne $true) { return }
    try {
        $full = Export-WhinsetGuiSettings -SourcePath $script:SettingsPath -DestinationPath $dialog.FileName
        Set-Status ('Exported 已导出: ' + $full)
    } catch {
        [Windows.MessageBox]::Show($window, [string]$_ , 'Export failed 导出失败', [Windows.MessageBoxButton]::OK, [Windows.MessageBoxImage]::Warning) | Out-Null
    }
})

$script:Ui.OpenSettingsFileBtn.Add_Click({
    if (Test-Path -LiteralPath $script:SettingsPath) { Invoke-Item -LiteralPath $script:SettingsPath }
    else { Set-Status ('No settings file yet: ' + $script:SettingsPath) }
})

$script:Ui.FilterBox.Add_SelectionChanged({ if ($null -ne $script:Catalog) { Update-SelectGrid } })
$script:Ui.NextToReviewBtn.Add_Click({
    $script:Ui.MainTabs.SelectedIndex = 1
    if ($script:PlanRequestedSignature -and ((Get-SelectionSignature) -ne $script:PlanRequestedSignature)) {
        Set-Status 'Selection changed — generate the plan again 选择已变化，请点击生成计划'
    } elseif ($script:ReviewedSignature -and ((Get-SelectionSignature) -ne $script:ReviewedSignature)) {
        Set-Status 'Selection changed — click Generate plan to re-review 选择已变化，请点击生成计划重新审阅'
    } else {
        Set-Status 'Review the plan or click Generate plan 审阅当前计划，或点击生成计划'
    }
})
$script:Ui.NextToExecuteBtn.Add_Click({
    Update-StartButtonState
    if ($script:Ui.NextToExecuteBtn.IsEnabled) { $script:Ui.MainTabs.SelectedIndex = 2 }
})
$script:Ui.ExportPresetBtn.Add_Click({
    $dialog = New-Object Microsoft.Win32.SaveFileDialog
    $dialog.Title = 'Export preset (data-only settings) 导出预设'
    $dialog.Filter = 'JSON preset|*.json|All files|*.*'
    $dialog.FileName = 'preset.json'
    if ([bool]$dialog.ShowDialog($window) -ne $true) { return }
    try {
        $base = if (Test-Path -LiteralPath $script:SettingsPath) { Get-WhinsetGuiSettings -Path $script:SettingsPath } else { $null }
        $doc = Get-WhinsetGuiPresetDocument -BaseSettings $base -PackageKeys @(Get-SelectedKeys)
        $full = Export-WhinsetGuiPreset -Document $doc -DestinationPath $dialog.FileName
        Set-Status ('Preset exported (never executed by GUI) 预设已导出: ' + $full + ' — 使用 whinset plan -SettingsPath 审阅后再执行')
    } catch {
        [Windows.MessageBox]::Show($window, [string]$_, 'Preset export failed 导出预设失败', [Windows.MessageBoxButton]::OK, [Windows.MessageBoxImage]::Warning) | Out-Null
    }
})
function Open-GuiRunDirectory {
    if ($script:RunDirectory -and (Test-Path -LiteralPath $script:RunDirectory -PathType Container)) { Invoke-Item -LiteralPath $script:RunDirectory }
    else { Set-Status 'No run directory yet 本次会话尚未产生运行目录' }
}
$script:Ui.OpenRunFolderBtn.Add_Click({ Open-GuiRunDirectory })
$script:Ui.OpenResultRunFolderBtn.Add_Click({ Open-GuiRunDirectory })
$script:Ui.OpenRecoveryRunFolderBtn.Add_Click({
    $recoveryDir = ''
    if ($script:Ui.RecoveryDetailText.Text -match 'RunDirectory: (\S+)') { $recoveryDir = $Matches[1] }
    if ($recoveryDir -and (Test-Path -LiteralPath $recoveryDir -PathType Container)) { Invoke-Item -LiteralPath $recoveryDir }
    else { Open-GuiRunDirectory }
})

$script:Ui.StatusRefreshBtn.Add_Click({
    $op = Start-WhinsetGuiOperation -Kind 'status' -CliArguments @('status','-Json') -OnComplete { param($r)
        $script:Ui.StatusRefreshBtn.IsEnabled = $true
        if ($r.Outcome -eq 'timeout') { Set-Status 'Status query timed out 状态查询超时（子进程已终止）'; return }
        $text = ($r.Output).Trim()
        if (-not $text) { $text = ($r.Error).Trim() }
        if ($text.Length -gt 5000) { $text = $text.Substring(0, 5000) + '...[truncated]' }
        $script:Ui.ResultDetailText.Text = "whinset status -Json (exit $($r.ExitCode), read-only, background)`n$text"
        Set-Status "Status query finished 状态查询完成 (exit $($r.ExitCode))"
    }
    if ($null -eq $op) { Set-Status 'Status query already running 状态查询进行中（重复提交已忽略）'; return }
    Set-Status 'Querying status -Json (read-only, background)…'
})
$script:Ui.RecoverInspectBtn.Add_Click({
    $script:Ui.MainTabs.SelectedIndex = 4
    Request-RecoverInspect
})
$script:Ui.RecoverRefreshBtn.Add_Click({ Request-RecoverInspect })
$script:Ui.RecoverRetryBtn.Add_Click({
    if ($null -ne $script:ActiveJob) { Set-Status 'A run is already active 已有运行在进行中'; return }
    $pendingCount = @($script:Ui.PendingGrid.Items).Count
    $answer = [Windows.MessageBox]::Show($window, ("确认执行 whinset recover -Retry？`n`n将按已保存并通过哈希校验的历史计划继续（当前待恢复项 {0} 个）。`n可能需要一次 UAC。正在运行的安装器不会被强制结束。" -f $pendingCount), 'Recover retry 恢复重试', [Windows.MessageBoxButton]::YesNo, [Windows.MessageBoxImage]::Warning)
    if ($answer -ne [Windows.MessageBoxResult]::Yes) { Set-Status 'Recover retry not confirmed 未确认，恢复重试未执行'; return }
    [void](Start-WhinsetGuiRun -CliArguments @('recover', '-Retry') -Kind 'recover-retry' -StartStatus 'Retrying recover -Retry in background 正在后台执行恢复重试（事件流见执行页）…')
})

$script:Ui.ExportResultBtn.Add_Click({
    if ($null -eq $script:LastResultSummary) {
        Set-Status 'Export refused: no contract result yet 尚无结果，拒绝导出'
        $script:Ui.ResultDetailText.Text = '未生成结果文件：本次会话尚未执行运行，或运行未返回可解析的契约 JSON。绝不伪造结果文件。'
        return
    }
    $dialog = New-Object Microsoft.Win32.SaveFileDialog
    $dialog.Title = 'Export contract result 导出结果'
    $dialog.Filter = 'JSON result|*.json'
    $dialog.FileName = 'result.json'
    if ([bool]$dialog.ShowDialog($window) -ne $true) { return }
    try {
        $full = [IO.Path]::GetFullPath($dialog.FileName)
        if ([IO.Path]::GetExtension($full) -ine '.json') { throw 'Result export must use a .json extension.' }
        [IO.File]::WriteAllText($full, (ConvertTo-WhinsetGuiResultExportText -Summary $script:LastResultSummary), (New-Object Text.UTF8Encoding($false)))
        Set-Status ('Result exported 已导出结果: ' + $full)
    } catch {
        Set-Status ('Result export failed: ' + [string]$_)
    }
})

# ---------- storage handlers ----------
$script:Ui.StorageReloadBtn.Add_Click({ Request-StorageInspect })
$script:Ui.StorageValidateBtn.Add_Click({ Request-StorageDraftOp -Action 'validate' })
$script:Ui.StorageDefaultsBtn.Add_Click({ Request-StorageDefaults })
$script:Ui.StorageRevertBtn.Add_Click({
    if ($null -eq $script:StorageLoaded) { return }
    $script:StorageDraft = @{}
    foreach ($key in $script:StorageLoaded.Keys) { $script:StorageDraft[$key] = $script:StorageLoaded[$key] }
    Update-StorageGrid
    $script:Ui.StorageIssueText.Text = ''
    Set-Status 'Draft discarded 已放弃未保存修改'
    Update-StorageActionButtons
})
$script:Ui.StorageSaveBtn.Add_Click({
    $answer = [Windows.MessageBox]::Show($window, ("确认将草稿存储配置写入生效设置文件？`n`n目标: $script:StorageTargetPath`n`n校验会重新绑定实时卷身份；保存不会创建、迁移或删除任何软件与用户数据。保存后当前计划将被作废，需要重新生成。"), 'Save storage settings 保存存储设置', [Windows.MessageBoxButton]::YesNo, [Windows.MessageBoxImage]::Question)
    if ($answer -ne [Windows.MessageBoxResult]::Yes) { Set-Status 'Storage save cancelled 已取消保存'; return }
    Request-StorageDraftOp -Action 'save'
})
foreach ($roleName in @('Apps','Runtime','Tools','Data','Cache','Temp','Projects','State','Artifacts','Cli')) {
    [void]$script:Ui.StorageRoleBox.Items.Add($roleName)
}
$script:Ui.StorageRoleBox.Add_SelectionChanged({
    $role = [string]$script:Ui.StorageRoleBox.SelectedItem
    if ($role -and $script:StorageDraft -and $script:StorageDraft.ContainsKey($role)) { $script:Ui.StoragePathBox.Text = [string]$script:StorageDraft[$role] }
})
$script:Ui.StorageApplyPathBtn.Add_Click({
    $role = [string]$script:Ui.StorageRoleBox.SelectedItem
    if (-not $role -or $null -eq $script:StorageDraft) { Set-Status 'Select a role first 请先选择角色'; return }
    $path = ([string]$script:Ui.StoragePathBox.Text).Trim()
    $check = Test-WhinsetGuiStoragePathShape -Path $path
    if (-not [bool]$check.Ok) {
        $script:Ui.StorageIssueText.Text = ('Path check 路径检查: ' + ($check.Errors -join '; '))
        return
    }
    $script:StorageDraft[$role] = $path
    Update-StorageGrid
    $script:Ui.StorageIssueText.Text = ''
    Set-Status ('Draft updated 草稿已更新: ' + $role + ' → ' + $path + '（尚未校验/保存）')
    Update-StorageActionButtons
})
$script:Ui.StorageRerootBtn.Add_Click({
    $selected = $script:Ui.StorageDriveBox.SelectedItem
    if ($null -eq $selected -or $null -eq $script:StorageDraft) { Set-Status 'Pick a non-system drive first 请先选择非系统盘'; return }
    $updated = Set-WhinsetGuiStorageRootsDrive -Roots $script:StorageDraft -Letter ([string]$selected.Letter)
    $script:StorageDraft = $updated
    Update-StorageGrid
    $role = [string]$script:Ui.StorageRoleBox.SelectedItem
    if ($role -and $updated.ContainsKey($role)) { $script:Ui.StoragePathBox.Text = [string]$updated[$role] }
    Set-Status ('Draft re-rooted to ' + [string]$selected.Letter + ' 草稿盘符已替换（仅路径前缀；不迁移已有数据，校验后保存）')
    Update-StorageActionButtons
})

# ---------- timers ----------
$script:PlanRunning = $false

$script:OpTimer = New-Object System.Windows.Threading.DispatcherTimer
$script:OpTimer.Interval = [TimeSpan]::FromMilliseconds(400)
$script:OpTimer.Add_Tick({
    foreach ($op in @($script:Ops)) {
        if ($op.Done) { continue }
        $exited = $false
        try { $exited = [bool]$op.Process.HasExited } catch { $exited = $true }
        if (-not $exited -and (Get-Date) -gt $op.Deadline) {
            try { $op.Process.Kill(); [void]$op.Process.WaitForExit(2000) } catch { }
            try { $op.Process.Refresh(); if (-not $op.Process.HasExited) { $op.Process.Kill() } } catch { }
            $op.Outcome = 'timeout'
            # Always complete: a child that ignores Kill must still release buttons, temp dir and the stale guard.
            $exited = $true
        }
        if ($exited) { Complete-WhinsetGuiOperation -Op $op }
    }
    if (@($script:Ops | Where-Object { -not $_.Done }).Count -eq 0) { $script:OpTimer.IsEnabled = $false }
})

$script:RunTimer = New-Object System.Windows.Threading.DispatcherTimer
$script:RunTimer.Interval = [TimeSpan]::FromMilliseconds(500)
$script:RunTimer.Add_Tick({
    if (-not $script:RunEventsPath) {
        if ($null -ne $script:ActiveJob -and $script:ActiveJob.Process.HasExited) { Complete-WhinsetGuiRun }
        return
    }
    $tail = Get-WhinsetGuiNewEvents -Path $script:RunEventsPath -StartLine $script:EventLine
    $script:EventLine = [int]$tail.NextLine
    foreach ($event in $tail.Events) {
        Add-EventLine (Format-WhinsetGuiEvent $event)
        $script:RunEventsAll = @($script:RunEventsAll) + @($event)
    }
    if ($null -ne $script:ActiveJob) {
        $ep = Get-WhinsetGuiEventProgress -Events $script:RunEventsAll
        $script:Ui.ExecSummaryText.Text = "已启动 $($ep.StartedCount) 项 / 已完成 $($ep.CompletedCount) 项 / 失败 $($ep.FailedCount) 项（Indeterminate 不确定进度，不伪造百分比）"
        if ($ep.BannerText) { $script:Ui.ElevationBannerText.Text = $ep.BannerText }
    }
    if ($null -ne $script:ActiveJob -and $script:ActiveJob.Process.HasExited) { Complete-WhinsetGuiRun }
})

# Lightweight UI poller: keeps checkbox selection state, selected count, Start readiness and
# in-flight plan staleness in sync without blocking the dispatcher.
$script:UiTimer = New-Object System.Windows.Threading.DispatcherTimer
$script:UiTimer.Interval = [TimeSpan]::FromMilliseconds(500)
$script:UiTimer.Add_Tick({
    foreach ($cb in (Find-VisualCheckBoxes $script:Ui.PackageGrid)) {
        $dc = $cb.DataContext
        if ($null -ne $dc -and $dc.PSObject.Properties['Key']) {
            $key = [string]$dc.Key
            if ($script:PackageRows.ContainsKey($key)) { $script:PackageRows[$key].IsChecked = [bool]$cb.IsChecked }
            $script:CheckedKeys[$key] = [bool]$cb.IsChecked
        }
    }
    Update-SelectCountOnly
    Update-StartButtonState
    Update-StorageActionButtons
    if ($script:PlanRequestedSignature -and $script:PlanRunning -and ((Get-SelectionSignature) -ne $script:PlanRequestedSignature)) {
        Invalidate-WhinsetGuiOperations -Kind 'plan'
    }
})

$window.Add_Closing({
    $script:RunTimer.IsEnabled = $false
    $script:UiTimer.IsEnabled = $false
    $script:OpTimer.IsEnabled = $false
    # Short-lived read-only children die with the window; an active apply/recover run is left
    # to finish cooperatively (cancellation stays available through the CLI).
    foreach ($op in @($script:Ops)) {
        if (-not $op.Done) { try { $op.Process.Kill() } catch { } }
    }
})

# ---------- initial load ----------
$script:Catalog = Get-WhinsetGuiCatalog -Path (Join-Path $root 'config\packages.json')
foreach ($k in @('Notepad3','SevenZip','Git','GitHubCLI','fnm','uv')) { $script:CheckedKeys[$k] = $true }
foreach ($p in $script:Catalog.Packages) { $script:ItemStatus[$p.Key] = '' }
Update-SelectGrid
Update-StartButtonState
Update-SettingsView
$script:Ui.DisksGrid.ItemsSource = @(Get-WhinsetGuiDriveReport)
$script:Ui.VersionText.Text = '  v' + $script:Catalog.CatalogVersion
Set-Status 'Loading environment 正在检查环境…'

[void](Start-WhinsetGuiOperation -Kind 'version' -CliArguments @('version','-Json') -OnComplete { param($r)
    if ($r.ExitCode -eq 0) {
        $text = ($r.Output).Trim(); $start = $text.IndexOf('{')
        if ($start -ge 0) {
            try {
                $vo = ConvertFrom-WhinsetGuiJson -Text $text.Substring($start)
                $version = [string](Get-WhinsetStorageValueSafe $vo 'WhinsetVersion' '')
                if ($version) { $script:Ui.VersionText.Text = '  v' + $version }
            } catch { }
        }
    }
})

$window.Add_ContentRendered({
    Request-Doctor
    Request-StorageInspect
    Set-Status 'Checking environment 正在检查环境（后台，窗口保持响应）…'
})

function Request-Doctor {
    $op = Start-WhinsetGuiOperation -Kind 'doctor' -CliArguments @('doctor','-Json') -OnComplete { param($r)
        if ($r.ExitCode -eq 0 -and ($r.Output).Trim()) {
            try {
                $doctor = Convert-WhinsetGuiDoctor -Json $r.Output
                $script:Ui.DoctorGrid.ItemsSource = $doctor.Checks
                if ([bool]$doctor.Ok) { $script:Ui.EnvStatusText.Text = 'Environment ready 环境就绪' }
                else { $script:Ui.EnvStatusText.Text = 'Environment: ' + $doctor.Status }
            } catch { $script:Ui.EnvStatusText.Text = 'Environment check parse error 环境检查结果解析失败' }
        } elseif ($r.Outcome -eq 'timeout') {
            $script:Ui.EnvStatusText.Text = 'Environment check timed out 环境检查超时（子进程已终止）'
        } else {
            $script:Ui.EnvStatusText.Text = 'Environment check unavailable 环境检查不可用'
        }
        $startupMs = [int]$startupWatch.ElapsedMilliseconds
        $script:Ui.VersionText.ToolTip = "Startup to ready: $startupMs ms"
        Set-Status ("Ready 就绪 (startup ${startupMs} ms; checks run in background)")
        try { $script:Ui.SearchBox.Focus() | Out-Null } catch { }
    }
}

[void]$window.ShowDialog()
$script:InstanceMutex.ReleaseMutex() | Out-Null
exit 0
