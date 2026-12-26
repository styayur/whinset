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
$script:OpTimeoutSec = @{ 'workspace'=720; 'inventory'=720; 'version' = 60; 'doctor' = 180; 'plan' = 300; 'status' = 120; 'cancel' = 90; 'recover-inspect' = 120; 'storage-inspect' = 180; 'storage-validate' = 180; 'storage-save' = 180; 'storage-defaults' = 120 }
$script:OpButtons = @{
    'inventory'        = @('ScanBtn')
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
foreach ($name in @('WorkspaceTab','WorkspacePanel','WorkspaceDrive','DiscoverBtn','WorkspaceRole','AddRoleBtn','RemoveRowBtn','ReadBlueprintBtn','WriteBlueprintBtn','SnapshotBtn','InitializeBtn','PreviewBtn','WorkspaceMessage','WorkspaceTree','WorkspaceGrid','SettingsTabs','PlanDetails','CopyBtn','ScanBtn','ScanText','LoadPresetBtn','SaveMineBtn','AddProfileBtn','ProfileBox','LanguageBtn','RecoveryNotice','InfoBtn','AdvancedBox','MainTabs','VersionText','EnvStatusText','StatusText','DoctorGrid','PackageGrid','SearchBox','FilterBox','EmptySelectText','SelectCountText','DefaultBtn','ClearSelBtn','ExportPresetBtn','NextToReviewBtn','ReviewBtn','NextToExecuteBtn','PlanInfoText','PlanGrid','BlockersText','StorageSummaryText','StorageTargetText','StorageIssueText','StorageReloadBtn','StorageValidateBtn','StorageSaveBtn','StorageRevertBtn','StorageDefaultsBtn','StorageDriveBox','StorageRerootBtn','StorageRoleBox','StoragePathBox','StorageApplyPathBtn','RootsGrid','DisksGrid','RefreshDrivesBtn','ImportBtn','ExportBtn','SettingsText','OpenSettingsFileBtn','StartBtn','CancelBtn','OpenRunFolderBtn','RunProgressBar','ExecSummaryText','ElevationBannerText','EventListBox','ResultBannerText','ResultSummaryText','ContractGrid','ResultDetailText','StatusRefreshBtn','RecoverInspectBtn','RecoverRefreshBtn','RecoverRetryBtn','RecoveryBannerText','RecoveryDetailText','PendingGrid','OpenRecoveryRunFolderBtn','ExportResultBtn','OpenResultRunFolderBtn')) {
    $script:Ui[$name] = $window.FindName($name)
    if ($null -eq $script:Ui[$name]) { throw "XAML control missing: $name" }
}


$script:Zh = [Globalization.CultureInfo]::CurrentUICulture.TwoLetterISOLanguageName -eq 'zh'
$script:Labels = [Collections.Generic.List[object]]::new()
$script:Descriptions = Get-Content (Join-Path $uiRoot 'descriptions.json') -Raw -Encoding UTF8 | ConvertFrom-Json
$script:Mine = Join-Path (Split-Path $script:SettingsPath -Parent) 'my-environment.json'

function Get-Label([string]$English,[string]$Chinese) {
    if ($script:Zh) { return $Chinese }
    return $English
}

# Collect only authored labels before data binding. Never translate user or CLI output.
function Register-Labels($Node) {
    foreach ($property in @('Content','Text','Header','ToolTip')) {
        if ($Node.$property -is [string] -and $Node.$property.Contains('|')) {
            $script:Labels.Add(@{ Node=$Node; Property=$property; Pair=$Node.$property.Split('|') })
        }
    }
    if ($Node -is [Windows.Controls.DataGrid]) { foreach ($column in $Node.Columns) { Register-Labels $column } }
    if ($Node -is [Windows.DependencyObject]) {
        foreach ($child in [Windows.LogicalTreeHelper]::GetChildren($Node)) {
            if ($child -is [Windows.DependencyObject]) { Register-Labels $child }
        }
    }
}

function Set-GuiLanguage {
    foreach ($label in $script:Labels) {
        $property=$label.Property
        $label.Node.$property = $label.Pair[[int]$script:Zh]
    }
    foreach ($box in @($script:Ui.ProfileBox,$script:Ui.FilterBox)) {
        $index=[Math]::Max(0,$box.SelectedIndex)
        $box.SelectedIndex=-1
        $box.SelectedIndex=$index
    }
    if (@($script:Ops | Where-Object Kind -eq inventory).Count) {
        $script:Ui.ScanText.Text=Get-Label 'Checking software…' '正在检测软件…'
    }
    $script:Ui.LanguageBtn.Content = Get-Label '简体中文' 'English'
}

Register-Labels $window
Set-GuiLanguage
$window.Width = [Math]::Min($window.Width,[Windows.SystemParameters]::WorkArea.Width)
$window.Height = [Math]::Min($window.Height,[Windows.SystemParameters]::WorkArea.Height)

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
function Get-SelectionSignature {
    param([string[]]$Keys = @((Get-SelectedKeys)))
    $stamp = ''
    try {
        $file = [IO.FileInfo]::new($script:SettingsPath)
        if ($file.Exists) { $stamp = $file.LastWriteTimeUtc.Ticks }
    } catch { $stamp = 'unavailable' }
    return (($Keys | Sort-Object) -join ',') + '#' + $stamp
}

function Update-SelectCountOnly {
    $selectedCount = @(Get-SelectedKeys).Count
    $visibleCount = @($script:Ui.PackageGrid.Items).Count
    $total = @($script:Catalog.Packages).Count
    $script:Ui.SelectCountText.Text = Get-Label "$selectedCount selected   ·   $visibleCount of $total shown" "已选 $selectedCount 项    ·    显示 $visibleCount / $total"
}

function Update-SettingsView {
    $path = $script:SettingsPath
    try { $settings = Get-WhinsetGuiSettings -Path $path }
    catch {
        $script:Ui.SettingsText.Text = Get-Label 'Settings could not be read.' '无法读取配置。'
        return
    }
    if ($null -eq $settings) {
        $script:Ui.SettingsText.Text = "$(Get-Label Settings 配置文件)`n$path"
    } else {
        $script:Ui.SettingsText.Text = "$(Get-Label Settings 配置文件): $path`n`n" + ($settings | ConvertTo-Json -Depth 8)
    }
}

function Update-StartButtonState {
    if ($script:ReviewedSignature -and ((Get-SelectionSignature) -ne $script:ReviewedSignature -or (Test-StorageDraftDirty))) {
        Invalidate-WhinsetGuiPlan (Get-Label 'Selection or settings changed' '选择或配置已变化')
    }
    $reviewedReady = -not $script:PlanRunning -and -not (Test-StorageDraftDirty) -and ($null -ne $script:Plan) -and (-not $script:PlanHasBlockers) -and ((Get-SelectionSignature) -eq $script:ReviewedSignature) -and $script:ReviewedSignature -ne ''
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
    $script:Ui.PlanGrid.ItemsSource = @()
    $script:Ui.PlanDetails.Text = ''
    $script:Ui.BlockersText.Visibility = 'Collapsed'
    if ($hadState) {
        $script:Ui.PlanInfoText.Text = $Reason
        $script:Ui.NextToExecuteBtn.IsEnabled = $false
        $script:Ui.StartBtn.IsEnabled = $false
    }
    Set-Status ((Get-Label 'Plan invalidated: ' '计划已作废: ') + $Reason)
}

function Update-SelectGrid {
    if ($null -eq $script:Catalog) { return }
    $filter = [string]$script:Ui.SearchBox.Text
    $filterName = switch ([int]$script:Ui.FilterBox.SelectedIndex) {
        1 { 'Default' }
        2 { 'Installed' }
        3 { 'Missing' }
        4 { 'Unknown' }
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
                Description = ''
                DisplayStatus = ''
                GroupsText = ($p.Groups -join ', ')
                Source     = [string]$p.Source
                StatusText = [string]$script:ItemStatus[$key]
                Id         = [string]$p.Id
            }
        }
        $row = $script:PackageRows[$key]
        $script:CheckedKeys[$key] = [bool]$row.IsChecked
        $row.StatusText = [string]$script:ItemStatus[$key]
        $row.Description = $script:Descriptions.$key.Split('|')[[int]$script:Zh]
        $row.DisplayStatus = switch ($row.StatusText) {
            'Checking' { Get-Label 'Checking…' '检测中…' }
            'Installed' { Get-Label 'Installed' '已安装' }
            'Missing' { Get-Label 'To install' '待安装' }
            default { Get-Label 'Check needed' '需验证' }
        }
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
    if ($keys.Count -eq 0) { Set-Status (Get-Label 'Select at least one package' '请选择至少一个软件'); return }
    if (Test-StorageDraftDirty) {
        $script:Ui.PlanInfoText.Text = Get-Label 'Save or discard the storage draft first.' '请先保存或放弃存储草稿。'
        return
    }
    if ($script:PlanRunning -or $script:ActiveJob) { return }
    Invalidate-WhinsetGuiPlan (Get-Label 'Refreshing' '刷新中')
    $script:Ui.PlanInfoText.Text = Get-Label 'Checking software and storage…' '正在检查软件与存储…'
    $op = Start-WhinsetGuiOperation -Kind 'plan' -CliArguments @('plan', '-Package', ($keys -join ','), '-Json') -OnComplete { param($r) Complete-WhinsetPlan $r }
    if ($null -eq $op) { Set-Status (Get-Label 'Plan generation already running' '计划正在生成中（重复提交已忽略）'); return }
    $script:PlanRunning = $true
    $script:PlanRequestedSignature = (Get-SelectionSignature -Keys $keys)
    Set-Status (Get-Label 'Generating plan' '正在生成计划（后台执行，窗口保持响应）…')
}

function Complete-WhinsetPlan {
    param($r)
    $script:PlanRunning = $false
    $script:Ui.ReviewBtn.IsEnabled = $true
    if (Test-StorageDraftDirty) { $r.Stale=$true }
    if ($r.Stale -or (Get-SelectionSignature) -ne $script:PlanRequestedSignature) { Set-Status (Get-Label 'Plan result discarded — selection changed while generating' '生成期间选择已变更，结果已作废'); Update-StartButtonState; return }
    if ($r.Outcome -eq 'timeout') { Set-Status (Get-Label 'Plan generation timed out; the child process was stopped' '计划生成超时，子进程已终止'); Update-StartButtonState; return }
    $trimmed = ($r.Output).Trim()
    $startIndex = $trimmed.IndexOf('{')
    $plan = $null
    if ($startIndex -ge 0) { try { $plan = Convert-WhinsetGuiPlan -Json $trimmed.Substring($startIndex) } catch { $plan = $null } }
    if ($r.ExitCode -ne 0 -or $null -eq $plan -or $plan.ReviewHash -cnotmatch '^[0-9a-f]{64}$') {
        $script:Ui.PlanInfoText.Text = Get-Label 'Review unavailable. Refresh to retry.' '无法审阅，请刷新重试。'
        $msg = ($r.Error).Trim()
        if ($startIndex -ge 0) {
            try { $errObj = ConvertFrom-WhinsetGuiJson -Text $trimmed.Substring($startIndex); if ($errObj.Error) { $msg = [string]$errObj.Error } } catch { }
        }
        if (-not $msg) { $msg = (Get-Label 'no parseable plan JSON' '未返回可解析的计划 JSON (exit ') + $r.ExitCode + ')' }
        Update-StartButtonState
        Set-Status ((Get-Label 'Plan failed: ' '计划生成失败: ') + $msg)
        return
    }
    $script:Plan = $plan
    $script:ReviewedPackageKeys = @(Get-SelectedKeys)
    $script:ReviewedSignature = (Get-SelectionSignature -Keys $script:ReviewedPackageKeys)
    $script:PlanRequestedSignature = $script:ReviewedSignature
    $script:PlanHasBlockers = ([int]$plan.Blockers.Count -gt 0)
    $script:Ui.PlanInfoText.Text = ((Get-Label 'Selected {0}    To install {1}    Installed {2}    Check needed {3}    Elevation {4}' '已选 {0}    待安装 {1}    已安装 {2}    需验证 {3}    提权 {4}') -f $plan.SelectedCount,$plan.MissingCount,$plan.AlreadyInstalledCount,$plan.UnknownCount,$plan.RequiresElevation)
    $script:Ui.PlanDetails.Text = "PlanHash  $($plan.PlanHash)    CatalogVersion  $($plan.CatalogVersion)"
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
    Set-Status "$(Get-Label Ready 已生成计划)  ·  $($plan.Operations.Count)"
}

function Update-RootsGrid {
    param($Storage)
    $items = @()
    if ($null -ne $Storage) {
        $layout = [string](Get-WhinsetStorageValueSafe $Storage 'Layout' '')
        if ($layout -and -not $script:StorageDraft) { $script:Ui.StorageSummaryText.Text = "$layout" }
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
    Invalidate-WhinsetGuiPlan (Get-Label 'Run started' '运行已启动')
    Invalidate-WhinsetGuiOperations -Kind inventory
    $script:LastRunKind = $Kind
    $script:Ui.EventListBox.Items.Clear() | Out-Null
    $script:Ui.ContractGrid.ItemsSource = @()
    $script:Ui.ResultBannerText.Text = Get-Label 'Running' '正在执行'
    $script:Ui.ResultSummaryText.Text = ''
    $script:Ui.ResultDetailText.Text = ''
    $script:Ui.ElevationBannerText.Text = ''
    $script:Ui.ExecSummaryText.Text = Get-Label 'Waiting for events…' '等待运行事件…'
    $script:Ui.RunProgressBar.Visibility = [System.Windows.Visibility]::Visible
    Add-EventLine ("run dir: $runDir")
    $script:Ui.StartBtn.IsEnabled = $false
    $script:Ui.NextToExecuteBtn.IsEnabled = $false
    $script:Ui.RecoverRetryBtn.IsEnabled = $false
    $script:Ui.CancelBtn.IsEnabled = $true
    if ($StartStatus) { Set-Status $StartStatus } else { Set-Status "$(Get-Label Running 运行中) $runId" }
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
        $script:Ui.ResultBannerText.Text = (Get-Label 'Deployment finished' '部署结束') + "  (exit $($summary.ExitCode))"
        $counts=$summary.Counts
        $script:Ui.ResultSummaryText.Text = ((Get-Label 'Verified {0}    Reused {1}    Failed / blocked {2}    Pending / interrupted {3}    Unverified {4}    Skipped {5}' '验证成功 {0}    复用 {1}    失败或阻断 {2}    待恢复或中断 {3}    未验证 {4}    跳过 {5}') -f $counts.Verified,$counts.Reused,($counts.InstallFailed+$counts.Blocked),($counts.AwaitingRestart+$counts.Pending+$counts.Running+$counts.Cancelled),$counts.InstalledUnverified,$counts.Skipped)
        if ($parsed.Error -like 'ReviewChanged:*') { $script:Ui.ResultBannerText.Text=Get-Label 'Plan changed. Review again.' '计划发生变化，请重新审阅。' }
        if ($parsed.RunDirectory -and [IO.Directory]::Exists($parsed.RunDirectory)) { $script:RunDirectory=$parsed.RunDirectory }
        $detailLines = @("RunId: $($summary.RunId)", "PlanHash: $($summary.PlanHash)")
        if ($summary.LogPath) { $detailLines += "LogPath: $($summary.LogPath)" }
        if ($summary.FailureReason) { $detailLines += "FailureReason: $($summary.FailureReason)" }
        if ($summary.RestartRequired) { $detailLines += Get-Label 'Restart, then check recovery.' '请重启后检查恢复。' }
        elseif (!$summary.Ok) { $detailLines += Get-Label 'Check the failure reason and logs before retrying.' '请先检查失败原因和日志，再尝试恢复。' }
        $script:Ui.ResultDetailText.Text = ($detailLines -join "`n")
        Set-Status ("Run finished: exit $($parsed.ExitCode) — $($parsed.Status)")
    } else {
        $script:LastResultSummary = $null
        $script:LastResultPayload = ''
        $script:Ui.ContractGrid.ItemsSource = @()
        $script:Ui.ResultBannerText.Text = (Get-Label 'No contract result' '未返回契约结果') + " (exit $code)"
        $script:Ui.ResultSummaryText.Text = Get-Label 'Check logs before retrying.' '请查看运行目录日志。'
        $rawDetail = ($errText.Trim() + "`n" + $trimmed).Trim()
        if ($rawDetail.Length -gt 6000) { $rawDetail = $rawDetail.Substring(0, 6000) + '...[truncated]' }
        $script:Ui.ResultDetailText.Text = $rawDetail
        Set-Status ("Run finished: exit $code — no parseable JSON contract")
    }
    Update-StartButtonState
    Request-Inventory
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
    if ($null -eq $op) { Set-Status (Get-Label 'Storage query already running' '存储查询进行中（重复提交已忽略）'); return }
    Set-Status (Get-Label 'Reading effective storage settings' '正在读取生效存储配置（后台，只读）…')
}

function Complete-StorageRead {
    param($r)
    if ($r.Stale) { Update-StorageActionButtons; return }
    if ($r.Outcome -eq 'timeout') {
        $script:Ui.StorageIssueText.Text = (Get-Label 'Storage query timed out; the child process was stopped' '存储查询超时，子进程已终止。未将缺少证据的输出推断为成功。')
        Set-Status (Get-Label 'Storage query timed out' '存储查询超时（子进程已终止）')
        Update-StorageActionButtons
        return
    }
    $trimmed = ($r.Output).Trim()
    $startIndex = $trimmed.IndexOf('{')
    $report = $null
    if ($startIndex -ge 0) { try { $report = Convert-WhinsetGuiStorageReport -Json $trimmed.Substring($startIndex) } catch { $report = $null } }
    if ($null -eq $report -or [string]::IsNullOrWhiteSpace($report.Layout) -and -not $report.Error) {
        $script:Ui.StorageIssueText.Text = ((Get-Label 'Storage query returned no parseable JSON' '存储查询未返回可解析 JSON (exit ') + $r.ExitCode + ')。')
        Update-StorageActionButtons
        return
    }
    if ($report.Error -and -not $report.Ok -and -not $report.Storage) {
        $script:Ui.StorageIssueText.Text = ((Get-Label 'Storage query failed: ' '存储查询失败: ') + $report.Error)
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
    if ($report.TargetPath -and $report.TargetPath -ine $script:SettingsPath) {
        $script:SettingsPath=$report.TargetPath
        Update-SettingsView
    }
    Update-StorageGrid
    $script:Ui.StorageTargetText.Text = $report.TargetPath + '  (' + $report.TargetSource + ')'
    $script:Ui.StorageSummaryText.Text = $report.Layout + '  ·  ' + (Get-Label 'Volume verified' '卷已验证') + ' ' + $report.VolumesVerified
    if (!$report.SavedReadable) { $script:Ui.StorageSummaryText.Text += Get-Label '  Saved settings unreadable. Showing defaults.' '  无法读取已保存配置，显示默认值。' }
    $issueLines = @()
    if ($report.Error -and $report.Ok) { $issueLines += $report.Error }
    foreach ($issue in $report.Issues) { $issueLines += [string]$issue }
    $script:Ui.StorageIssueText.Text = ($issueLines -join "`n")
    Update-StorageDriveBox
    Update-StorageActionButtons
    Set-Status (Get-Label 'Storage settings loaded' '存储配置已载入（后台读取完成）')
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
    if ($null -eq $script:StorageDraft -or -not $script:StorageEditable) { Set-Status (Get-Label 'No editable storage draft' '没有可编辑的存储草稿'); return }
    $localErrors = @()
    foreach ($key in $script:StorageDraft.Keys) {
        $check = Test-WhinsetGuiStoragePathShape -Path ([string]$script:StorageDraft[$key])
        if (-not $check.Ok) { $localErrors += ("{0}: {1}" -f $key, ($check.Errors -join '; ')) }
    }
    if ($localErrors.Count -gt 0) {
        $script:Ui.StorageIssueText.Text = ((Get-Label 'Draft path check: ' '草稿路径检查: ') + ($localErrors -join ' | '))
        Set-Status (Get-Label 'Draft has invalid paths' '草稿存在非法路径，未提交校验')
        return
    }
    $draftFile = Join-Path $script:DraftDir ('draft-' + [guid]::NewGuid().ToString('N') + '.json')
    try {
        [void](New-WhinsetGuiStorageDraftJson -Roots $script:StorageDraft -BaseDocument $script:StorageBaseDoc -DestinationPath $draftFile)
    } catch {
        $script:Ui.StorageIssueText.Text = ((Get-Label 'Draft build failed: ' '草稿生成失败: ') + [string]$_.Exception.Message)
        return
    }
    $op = Start-WhinsetGuiOperation -Kind ('storage-' + $Action) -CliArguments @('storage', $Action, '-SettingsPath', $draftFile, '-Json') -OnComplete { param($r) Complete-StorageDraftOp $r }
    if ($null -eq $op) { Remove-Item -LiteralPath $draftFile -Force -ErrorAction SilentlyContinue; Set-Status ('Storage ' + $Action + ' already running ' + $Action + ' 进行中（重复提交已忽略）'); return }
    $op.DraftFile = $draftFile
    if ($Action -eq 'validate') { Set-Status (Get-Label 'Validating draft storage layout' '正在校验草稿存储布局（后台，含实时卷身份绑定）…') }
    else { Set-Status (Get-Label 'Saving storage settings' '正在保存存储设置（后台）…') }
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
        Set-Status (Get-Label 'Draft validated' '草稿校验通过（含实时卷身份绑定）。可点击 Save 写入生效配置。')
    } elseif ($report.Ok -and $Action -eq 'save') {
        $script:StorageLoaded = @{}
        foreach ($key in $script:StorageDraft.Keys) { $script:StorageLoaded[$key] = $script:StorageDraft[$key] }
        Invalidate-WhinsetGuiPlan (Get-Label 'Storage settings saved' '存储设置已保存')
        Set-Status (Get-Label 'Storage settings saved' '存储设置已写入生效配置；计划已作废，请重新生成。')
        Request-StorageInspect
    } else {
        Set-Status ('Storage ' + $Action + ' refused ' + $Action + ' 被拒绝 (exit ' + $report.ExitCode + ')')
    }
    Update-StorageActionButtons
}

function Request-StorageDefaults {
    $op = Start-WhinsetGuiOperation -Kind 'storage-defaults' -CliArguments @('storage','defaults','-Json') -OnComplete { param($r) Complete-StorageDefaults $r }
    if ($null -eq $op) { Set-Status (Get-Label 'Storage defaults query already running' '默认值查询进行中'); return }
    Set-Status (Get-Label 'Loading factory default storage draft' '正在载入出厂默认存储草稿（后台，只读）…')
}

function Complete-StorageDefaults {
    param($r)
    if ($r.Outcome -eq 'timeout') { $script:Ui.StorageIssueText.Text = (Get-Label 'Defaults query timed out' '默认值查询超时'); Set-Status (Get-Label 'Defaults query timed out' '默认值查询超时（子进程已终止）'); Update-StorageActionButtons; return }
    $trimmed = ($r.Output).Trim()
    $startIndex = $trimmed.IndexOf('{')
    $report = $null
    if ($startIndex -ge 0) { try { $report = Convert-WhinsetGuiStorageReport -Json $trimmed.Substring($startIndex) } catch { $report = $null } }
    if ($null -eq $report -or -not $report.Storage) {
        $script:Ui.StorageIssueText.Text = (Get-Label 'Defaults query returned no parseable JSON' '默认值查询未返回可解析 JSON')
        Update-StorageActionButtons
        return
    }
    $draft = @{}
    foreach ($row in $report.Rows) { $draft[[string]$row.Role] = [string]$row.PathText }
    $script:StorageDraft = $draft
    $script:StorageEditable = $true
    Update-StorageGrid
    $script:Ui.StorageIssueText.Text = '已载入出厂默认草稿（尚未校验/保存）。默认根目录仍会先做实时卷身份校验。'
    Set-Status (Get-Label 'Factory default draft loaded' '出厂默认草稿已载入 — Validate 校验后可 Save')
    Update-StorageActionButtons
}

# ---------- recovery tab ----------
function Request-RecoverInspect {
    $op = Start-WhinsetGuiOperation -Kind 'recover-inspect' -CliArguments @('recover','-Json') -OnComplete { param($r) Complete-RecoverInspect $r }
    if ($null -eq $op) { Set-Status (Get-Label 'Recovery inspection already running' '恢复检测进行中（重复提交已忽略）'); return }
    Set-Status (Get-Label 'Running read-only recover -Json' '正在执行只读恢复检查（后台，未传 -Retry）…')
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
        Set-Status (Get-Label 'Recovery check timed out' '恢复检测超时（子进程已终止）')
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
        $script:Ui.RecoverRetryBtn.IsEnabled = $false
        return
    }
    $script:Ui.PendingGrid.ItemsSource = @($report.Pending)
    $banner = ''
    if ($report.RebootRequired) { $banner=Get-Label 'Restart Windows before retrying.' '请重启 Windows 后重试。' }
    elseif (@($report.Pending).Count) { $banner=(Get-Label 'Pending operations  ' '待恢复操作  ') + @($report.Pending).Count }
    else { $banner=Get-Label 'Nothing to recover' '无需恢复' }
    $script:Ui.RecoveryNotice.Visibility = if ($report.RebootRequired -or @($report.Pending).Count) { 'Visible' } else { 'Collapsed' }
    $script:Ui.RecoveryBannerText.Text = $banner
    $detail = @(('RunId: ' + $report.RunId), ('RebootRequired: ' + $report.RebootRequired + '; SameBoot: ' + $report.SameBoot))
    if ($report.RetryCommand) { $detail += ('RetryCommand: ' + $report.RetryCommand) }
    if ($report.RunDirectory) { $detail += ('RunDirectory: ' + $report.RunDirectory) }
    $raw = $text.Substring($startIndex)
    if ($raw.Length -gt 4000) { $raw = $raw.Substring(0, 4000) + '...[truncated]' }
    $detail += ('whinset recover -Json (exit ' + $r.ExitCode + ', read-only — 未传 -Retry)')
    $detail += $raw
    $script:Ui.RecoveryDetailText.Text = ($detail -join "`n")

    $script:Ui.RecoverRetryBtn.IsEnabled = [bool]($report.HasRun -and @($report.Pending).Count -and !($report.RebootRequired -and $report.SameBoot) -and $null -eq $script:ActiveJob)
    Set-Status ("$(Get-Label Recovery 恢复检测完成) (exit $($r.ExitCode))")
}


function Request-Inventory {
    if ($script:ActiveJob) { return }
    if (@($script:Ops | Where-Object Kind -eq 'inventory').Count) {
        Invalidate-WhinsetGuiOperations -Kind inventory
        return
    }
    $script:Ui.ScanText.Text = Get-Label 'Checking software…' '正在检测软件…'
    foreach ($key in @($script:ItemStatus.Keys)) { $script:ItemStatus[$key]='Checking' }
    Update-SelectGrid
    [void](Start-WhinsetGuiOperation -Kind inventory -CliArguments @('plan','-Profile','Full','-Json') -OnComplete {
        param($r)
        if ($r.Stale) { Request-Inventory; return }
        $snapshot=$null
        if ($r.ExitCode -eq 0 -and $r.Outcome -ne 'timeout') {
            try { $snapshot=Convert-WhinsetGuiPlan $r.Output } catch { }
        }
        foreach ($key in @($script:ItemStatus.Keys)) {
            if ($script:ItemStatus[$key] -eq 'Checking') { $script:ItemStatus[$key]='Unknown' }
        }
        foreach ($item in $snapshot.Operations) {
            if ($item.Kind -eq 'package' -and $script:ItemStatus[$item.Key] -eq 'Unknown') { $script:ItemStatus[$item.Key]=$item.Status }
        }
        $script:Ui.ScanText.Text=if ($snapshot) { (Get-Label 'Last scan ' '上次检测 ') + (Get-Date -Format HH:mm) }
            else { Get-Label 'Scan unavailable. Refresh to retry.' '检测不可用，请刷新重试。' }
        Update-SelectGrid
    })
}

function Set-PackageSelection([string[]]$Keys,[switch]$Append) {
    foreach ($row in $script:PackageRows.Values) {
        $row.IsChecked=($row.Key -in $Keys -or ($Append -and $row.IsChecked))
    }
    Update-SelectGrid
    Update-StartButtonState
}

$script:Ui.LanguageBtn.Add_Click({
    $script:Zh=!$script:Zh
    Set-GuiLanguage
    Update-SelectGrid
    if ($script:Plan -and $script:Ui.MainTabs.SelectedIndex -eq 1) { Request-WhinsetPlan }
    Set-Status (Get-Label 'English' '简体中文')
})
$script:Ui.InfoBtn.Add_Click({
    $message=Get-Label 'Review software and locations before you deploy. Find storage, configuration and recovery under Settings. Logs stay on this computer.' '部署前请核对软件和目标位置。存储、配置和恢复位于设置中。日志仅在本机保存。'
    [void][Windows.MessageBox]::Show($window,$message,('Whinset '+$script:Catalog.CatalogVersion))
})
$script:Ui.RecoveryNotice.Add_Click({ $script:Ui.MainTabs.SelectedIndex=4; $script:Ui.SettingsTabs.SelectedIndex=0 })
$script:Ui.ScanBtn.Add_Click({ Request-Inventory })
$script:Ui.AdvancedBox.Add_Click({
    foreach ($column in $script:Ui.PackageGrid.Columns[4..7]) {
        $column.Visibility=if ($script:Ui.AdvancedBox.IsChecked) { 'Visible' } else { 'Collapsed' }
    }
})
$script:Ui.CopyBtn.Add_Click({
    if (!$script:LastResultSummary) { Set-Status (Get-Label 'No result yet' '暂无结果'); return }
    try {
        [Windows.Clipboard]::SetText((Get-WhinsetGuiDiagnostics $script:LastResultSummary))
        Set-Status (Get-Label 'Copied exit code and counts' '已复制退出码和分类统计')
    } catch { Set-Status $_.Exception.Message }
})
$script:Ui.AddProfileBtn.Add_Click({
    try {
        $i=$script:Ui.ProfileBox.SelectedIndex
        if ($i -eq 5) { Set-PackageSelection @(Read-WhinsetSelectionPreset $script:Mine $script:Catalog) }
        elseif ($i -eq 4) { Set-PackageSelection @() }
        else {
            $profile=@('minimal','developer','ai','engineering')[$i]
            Set-PackageSelection @(Get-WhinsetGuiProfileKeys $script:Catalog $profile) -Append
        }
    } catch { Set-Status (Get-Label 'Save a selection first or check the preset.' '请先保存软件选择或检查预设。') }
})
$script:Ui.SaveMineBtn.Add_Click({
    try {
        Save-WhinsetSelectionPreset $script:Mine @(Get-SelectedKeys)
        Set-Status (Get-Label 'Saved my environment' '已保存我的环境')
    } catch { Set-Status $_.Exception.Message }
})
$script:Ui.LoadPresetBtn.Add_Click({
    $dialog=New-Object Microsoft.Win32.OpenFileDialog
    $dialog.Filter='JSON|*.json'
    if (!$dialog.ShowDialog($window)) { return }
    try { Set-PackageSelection @(Read-WhinsetSelectionPreset $dialog.FileName $script:Catalog) }
    catch { Set-Status $_.Exception.Message }
})

# ---------- handlers ----------

$script:Ui.DefaultBtn.Add_Click({
    $script:CheckedKeys = @{}
    foreach ($key in $script:PackageRows.Keys) { $script:PackageRows[$key].IsChecked = $false }
    foreach ($key in @('Notepad3','SevenZip','Git','GitHubCLI','fnm','uv')) { $script:CheckedKeys[$key] = $true; if ($script:PackageRows.ContainsKey($key)) { $script:PackageRows[$key].IsChecked = $true } }
    Update-SelectGrid
    Set-Status (Get-Label 'Default selection applied' '已应用默认选择（6 项）')
})
$script:Ui.ClearSelBtn.Add_Click({
    $script:CheckedKeys = @{}
    foreach ($key in $script:PackageRows.Keys) { $script:PackageRows[$key].IsChecked = $false }
    Update-SelectGrid
    Set-Status (Get-Label 'Selection cleared' '已清空选择')
})
$script:Ui.SearchBox.Add_TextChanged({ Update-SelectGrid })
$script:Ui.RefreshDrivesBtn.Add_Click({
    $script:Ui.DisksGrid.ItemsSource = @(Get-WhinsetGuiDriveReport)
    Update-StorageDriveBox
})

$script:Ui.ReviewBtn.Add_Click({ Request-WhinsetPlan })

$script:Ui.StartBtn.Add_Click({
    try {
        if ($null -eq $script:Plan) { Set-Status (Get-Label 'Generate a plan first' '请先生成计划（审阅 标签页）'); return }
        if ((Get-SelectionSignature) -ne $script:ReviewedSignature) {
            $script:Ui.StartBtn.IsEnabled = $false
            Set-Status (Get-Label 'Selection changed after review — generate the plan again' '选择已变更，请重新生成计划')
            return
        }
        $keys = @($script:ReviewedPackageKeys)
        if ($keys.Count -eq 0) { Set-Status (Get-Label 'No packages selected' '未选择软件'); return }
        if ($script:PlanHasBlockers -or $script:PlanRunning -or (Test-StorageDraftDirty) -or !$script:Plan.ReviewHash) { return }
        $digest=$script:Plan.ReviewHash
        $question=Get-Label 'Deploy the reviewed plan and accept package agreements? Windows may request elevation.' '确认部署已审阅的计划并接受软件协议？Windows 可能请求提权。'
        if ([Windows.MessageBox]::Show($window,$question,'Whinset','YesNo','Question','No') -ne 'Yes') { return }
        if ($digest -cne $script:Plan.ReviewHash -or (Get-SelectionSignature) -ne $script:ReviewedSignature) { return }
        [void](Start-WhinsetGuiRun -CliArguments @('apply','-Package',($keys -join ','),'-ExpectedReviewHash',$digest,'-AcceptAgreements') -Kind 'apply')
    } catch {
        $script:Ui.StartBtn.IsEnabled = [bool]($null -eq $script:ActiveJob)
        Set-Status ((Get-Label 'Run error: ' '启动错误: ') + [string]$_)
    }
})

$script:Ui.CancelBtn.Add_Click({
    $op = Start-WhinsetGuiOperation -Kind 'cancel' -CliArguments @('cancel','-Json') -OnComplete { param($r)
        $script:Ui.CancelBtn.IsEnabled = [bool]($null -ne $script:ActiveJob)
        if ($r.Outcome -eq 'timeout') { Set-Status (Get-Label 'Cancel request timed out' '取消请求超时（子进程已终止）'); return }
        if ($r.ExitCode -ne 0) { Set-Status ((Get-Label 'Cancel failed: ' '取消请求失败: ') + (($r.Error).Trim())); return }
        try {
            $c = ConvertFrom-WhinsetGuiJson -Text ($r.Output).Trim()
            Add-EventLine ("cancel: RunId=$($c.RunId) Requested=$($c.Requested) AlreadyRequested=$($c.AlreadyRequested)")
            Set-Status (Get-Label 'Cancellation recorded' '取消标记已写入；运行将在调度点停止（退出码 3）')
        } catch { Set-Status (Get-Label 'Cancellation requested' '取消已请求') }
    }
    if ($null -eq $op) { Set-Status (Get-Label 'Cancel request already running' '取消请求进行中'); return }
    Set-Status (Get-Label 'Requesting cancellation' '正在请求取消（后台；协作式，正在运行的安装器会完成当前步骤）…')
})

$script:Ui.ImportBtn.Add_Click({
    $dialog = New-Object Microsoft.Win32.OpenFileDialog
    $dialog.Title = (Get-Label 'Import Whinset settings' '导入配置')
    $dialog.Filter = 'settings.json|settings.json|JSON files|*.json|All files|*.*'
    if ([bool]$dialog.ShowDialog($window) -ne $true) { return }
    $check = Test-WhinsetGuiSettingsFile -Path $dialog.FileName
    if (-not [bool]$check.Ok) {
        [Windows.MessageBox]::Show($window, (($check.Errors) -join "`n"), (Get-Label 'Import validation failed' '导入校验失败'), [Windows.MessageBoxButton]::OK, [Windows.MessageBoxImage]::Warning) | Out-Null
        return
    }
    $answer = [Windows.MessageBox]::Show($window, "Import settings from`n$($dialog.FileName)`n`nThe current file is backed up automatically. 导入前会自动备份当前配置。", (Get-Label 'Import settings' '导入配置'), [Windows.MessageBoxButton]::YesNo, [Windows.MessageBoxImage]::Question)
    if ($answer -ne [Windows.MessageBoxResult]::Yes) { return }
    $result = Import-WhinsetGuiSettings -SourcePath $dialog.FileName -DestinationPath $script:SettingsPath
    Set-Status ((Get-Label 'Imported: ' '已导入。Backup 备份: ') + $result.Backup)
    Invalidate-WhinsetGuiPlan (Get-Label 'Settings imported' '配置已导入')
    Update-SettingsView
    Request-StorageInspect
    Request-Inventory
})

$script:Ui.ExportBtn.Add_Click({
    $dialog = New-Object Microsoft.Win32.SaveFileDialog
    $dialog.Title = (Get-Label 'Export Whinset settings' '导出配置')
    $dialog.Filter = 'settings.json|settings.json'
    $dialog.FileName = 'settings.json'
    if ([bool]$dialog.ShowDialog($window) -ne $true) { return }
    try {
        $full = Export-WhinsetGuiSettings -SourcePath $script:SettingsPath -DestinationPath $dialog.FileName
        Set-Status ((Get-Label 'Exported: ' '已导出: ') + $full)
    } catch {
        [Windows.MessageBox]::Show($window, [string]$_ , (Get-Label 'Export failed' '导出失败'), [Windows.MessageBoxButton]::OK, [Windows.MessageBoxImage]::Warning) | Out-Null
    }
})

$script:Ui.OpenSettingsFileBtn.Add_Click({
    if (Test-Path -LiteralPath $script:SettingsPath) { Invoke-Item -LiteralPath $script:SettingsPath }
    else { Set-Status ('No settings file yet: ' + $script:SettingsPath) }
})

$script:Ui.FilterBox.Add_SelectionChanged({ if ($null -ne $script:Catalog) { Update-SelectGrid } })
$script:Ui.MainTabs.Add_SelectionChanged({
    if ($_.OriginalSource -eq $script:Ui.MainTabs -and $script:Ui.MainTabs.SelectedIndex -eq 1) { Request-WhinsetPlan }
})
$script:Ui.NextToReviewBtn.Add_Click({ $script:Ui.MainTabs.SelectedIndex = 1 })
$script:Ui.NextToExecuteBtn.Add_Click({
    Update-StartButtonState
    if ($script:Ui.NextToExecuteBtn.IsEnabled) { $script:Ui.MainTabs.SelectedIndex = 2 }
})
$script:Ui.ExportPresetBtn.Add_Click({
    $dialog = New-Object Microsoft.Win32.SaveFileDialog
    $dialog.Title = (Get-Label 'Export preset (data-only settings)' '导出预设')
    $dialog.Filter = 'JSON preset|*.json|All files|*.*'
    $dialog.FileName = 'preset.json'
    if ([bool]$dialog.ShowDialog($window) -ne $true) { return }
    try {
        Save-WhinsetSelectionPreset $dialog.FileName @(Get-SelectedKeys)
        Set-Status (Get-Label 'Selection exported' '已导出软件选择')
    } catch {
        [Windows.MessageBox]::Show($window, [string]$_, (Get-Label 'Preset export failed' '导出预设失败'), [Windows.MessageBoxButton]::OK, [Windows.MessageBoxImage]::Warning) | Out-Null
    }
})
function Open-GuiRunDirectory {
    if ($script:RunDirectory -and (Test-Path -LiteralPath $script:RunDirectory -PathType Container)) { Invoke-Item -LiteralPath $script:RunDirectory }
    else { Set-Status (Get-Label 'No run directory yet' '本次会话尚未产生运行目录') }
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
        if ($r.Outcome -eq 'timeout') { Set-Status (Get-Label 'Status query timed out' '状态查询超时（子进程已终止）'); return }
        $text = ($r.Output).Trim()
        if (-not $text) { $text = ($r.Error).Trim() }
        if ($text.Length -gt 5000) { $text = $text.Substring(0, 5000) + '...[truncated]' }
        $script:Ui.ResultDetailText.Text = "whinset status -Json (exit $($r.ExitCode), read-only, background)`n$text"
        Set-Status "$(Get-Label Status 状态查询完成) (exit $($r.ExitCode))"
    }
    if ($null -eq $op) { Set-Status (Get-Label 'Status query already running' '状态查询进行中（重复提交已忽略）'); return }
    Set-Status 'Querying status -Json (read-only, background)…'
})
$script:Ui.RecoverInspectBtn.Add_Click({
    $script:Ui.MainTabs.SelectedIndex = 4
    $script:Ui.SettingsTabs.SelectedIndex = 0
    Request-RecoverInspect
})
$script:Ui.RecoverRefreshBtn.Add_Click({ Request-RecoverInspect })
$script:Ui.RecoverRetryBtn.Add_Click({
    if ($null -ne $script:ActiveJob) { Set-Status (Get-Label 'A run is already active' '已有运行在进行中'); return }
    $pendingCount = @($script:Ui.PendingGrid.Items).Count
    $answer = [Windows.MessageBox]::Show($window, ((Get-Label "Retry {0} pending operations from the saved plan? Windows may request elevation." "确认执行 whinset recover -Retry？`n`n将按已保存并通过哈希校验的历史计划继续（当前待恢复项 {0} 个）。`n可能需要一次 UAC。正在运行的安装器不会被强制结束。") -f $pendingCount), (Get-Label 'Recover retry' '恢复重试'), [Windows.MessageBoxButton]::YesNo, [Windows.MessageBoxImage]::Warning)
    if ($answer -ne [Windows.MessageBoxResult]::Yes) { Set-Status (Get-Label 'Recover retry not confirmed' '未确认，恢复重试未执行'); return }
    [void](Start-WhinsetGuiRun -CliArguments @('recover', '-Retry') -Kind 'recover-retry' -StartStatus (Get-Label 'Retrying recover -Retry in background' '正在后台执行恢复重试（事件流见执行页）…'))
})

$script:Ui.ExportResultBtn.Add_Click({
    if ($null -eq $script:LastResultSummary) {
        Set-Status (Get-Label 'Export refused: no contract result yet' '尚无结果，拒绝导出')
        $script:Ui.ResultDetailText.Text = '未生成结果文件：本次会话尚未执行运行，或运行未返回可解析的契约 JSON。绝不伪造结果文件。'
        return
    }
    $dialog = New-Object Microsoft.Win32.SaveFileDialog
    $dialog.Title = (Get-Label 'Export contract result' '导出结果')
    $dialog.Filter = 'JSON result|*.json'
    $dialog.FileName = 'result.json'
    if ([bool]$dialog.ShowDialog($window) -ne $true) { return }
    try {
        $full = [IO.Path]::GetFullPath($dialog.FileName)
        if ([IO.Path]::GetExtension($full) -ine '.json') { throw 'Result export must use a .json extension.' }
        [IO.File]::WriteAllText($full, (ConvertTo-WhinsetGuiResultExportText -Summary $script:LastResultSummary), (New-Object Text.UTF8Encoding($false)))
        Set-Status ((Get-Label 'Result exported: ' '已导出结果: ') + $full)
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
    Set-Status (Get-Label 'Draft discarded' '已放弃未保存修改')
    Update-StorageActionButtons
})
$script:Ui.StorageSaveBtn.Add_Click({
    $answer = [Windows.MessageBox]::Show($window, (Get-Label "Save storage settings to $script:StorageTargetPath and rebind volumes? Review will be required again." "确认将草稿存储配置写入生效设置文件？`n`n目标: $script:StorageTargetPath`n`n校验会重新绑定实时卷身份；保存不会创建、迁移或删除任何软件与用户数据。保存后当前计划将被作废，需要重新生成。"), (Get-Label 'Save storage settings' '保存存储设置'), [Windows.MessageBoxButton]::YesNo, [Windows.MessageBoxImage]::Question)
    if ($answer -ne [Windows.MessageBoxResult]::Yes) { Set-Status (Get-Label 'Storage save cancelled' '已取消保存'); return }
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
    if (-not $role -or $null -eq $script:StorageDraft) { Set-Status (Get-Label 'Select a role first' '请先选择角色'); return }
    $path = ([string]$script:Ui.StoragePathBox.Text).Trim()
    $check = Test-WhinsetGuiStoragePathShape -Path $path
    if (-not [bool]$check.Ok) {
        $script:Ui.StorageIssueText.Text = ((Get-Label 'Path check: ' '路径检查: ') + ($check.Errors -join '; '))
        return
    }
    $script:StorageDraft[$role] = $path
    Update-StorageGrid
    $script:Ui.StorageIssueText.Text = ''
    Set-Status ((Get-Label 'Draft updated: ' '草稿已更新: ') + $role + ' → ' + $path + '（尚未校验/保存）')
    Update-StorageActionButtons
})
$script:Ui.StorageRerootBtn.Add_Click({
    $selected = $script:Ui.StorageDriveBox.SelectedItem
    if ($null -eq $selected -or $null -eq $script:StorageDraft) { Set-Status (Get-Label 'Pick a non-system drive first' '请先选择非系统盘'); return }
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
        $script:Ui.ExecSummaryText.Text = "$(Get-Label Started 已启动) $($ep.StartedCount)    $(Get-Label Finished 已完成) $($ep.CompletedCount)    $(Get-Label Failed 失败) $($ep.FailedCount)"
        if ($ep.BannerText) { $script:Ui.ElevationBannerText.Text = $ep.BannerText }
    }
    if ($null -ne $script:ActiveJob -and $script:ActiveJob.Process.HasExited) { Complete-WhinsetGuiRun }
})

# Lightweight UI poller: keeps checkbox selection state, selected count, Start readiness and
# in-flight plan staleness in sync without blocking the dispatcher.
$script:UiTimer = New-Object System.Windows.Threading.DispatcherTimer
$script:UiTimer.Interval = [TimeSpan]::FromMilliseconds(500)
$script:UiTimer.Add_Tick({
    # Selection checkboxes now update the persistent row directly on every toggle.
    Update-SelectCountOnly
    Update-StartButtonState
    Update-StorageActionButtons
    if ($script:PlanRequestedSignature -and $script:PlanRunning -and ((Get-SelectionSignature) -ne $script:PlanRequestedSignature)) {
        Invalidate-WhinsetGuiOperations -Kind 'plan'
    }
})

$script:UiTimer.Start()
$window.Add_Closing({
    if ($script:WorkspaceBusy -and $script:WorkspaceAction -eq 'apply') {
        $_.Cancel=$true
        Set-Status (Get-Label 'Waiting for directory results…' '请等待目录初始化结果…')
        return
    }
    $script:RunTimer.IsEnabled = $false
    $script:UiTimer.IsEnabled = $false
    $script:OpTimer.IsEnabled = $false
    # Short-lived read-only children die with the window; an active apply/recover run is left
    # to finish cooperatively (cancellation stays available through the CLI).
    foreach ($op in @($script:Ops)) {
        if (-not $op.Done) { try { $op.Process.Kill() } catch { } }
    }
})

. (Join-Path $uiRoot 'Whinset.Gui.Workspace.ps1')

# ---------- initial load ----------
$script:Catalog = Get-WhinsetGuiCatalog -Path (Join-Path $root 'config\packages.json')
foreach ($k in @('Notepad3','SevenZip','Git','GitHubCLI','fnm','uv')) { $script:CheckedKeys[$k] = $true }
foreach ($p in $script:Catalog.Packages) { $script:ItemStatus[$p.Key] = '' }
Update-SelectGrid
Update-StartButtonState
Update-SettingsView
$script:Ui.DisksGrid.ItemsSource = @(Get-WhinsetGuiDriveReport)
$script:Ui.VersionText.Text = '  v' + $script:Catalog.CatalogVersion
Set-Status (Get-Label 'Loading environment' '正在检查环境…')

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
    Request-RecoverInspect
    Request-Inventory
    Request-StorageInspect
    Set-Status (Get-Label 'Checking environment' '正在检查环境（后台，窗口保持响应）…')
})

function Request-Doctor {
    $op = Start-WhinsetGuiOperation -Kind 'doctor' -CliArguments @('doctor','-Json') -OnComplete { param($r)
        if ($r.ExitCode -eq 0 -and ($r.Output).Trim()) {
            try {
                $doctor = Convert-WhinsetGuiDoctor -Json $r.Output
                $script:Ui.DoctorGrid.ItemsSource = $doctor.Checks
                if ([bool]$doctor.Ok) { $script:Ui.EnvStatusText.Text = (Get-Label 'Environment ready' '环境就绪') }
                else { $script:Ui.EnvStatusText.Text = 'Environment: ' + $doctor.Status }
            } catch { $script:Ui.EnvStatusText.Text = (Get-Label 'Environment check parse error' '环境检查结果解析失败') }
        } elseif ($r.Outcome -eq 'timeout') {
            $script:Ui.EnvStatusText.Text = (Get-Label 'Environment check timed out' '环境检查超时（子进程已终止）')
        } else {
            $script:Ui.EnvStatusText.Text = (Get-Label 'Environment check unavailable' '环境检查不可用')
        }
        $startupMs = [int]$startupWatch.ElapsedMilliseconds
        $script:Ui.VersionText.ToolTip = "Startup to ready: $startupMs ms"
        Set-Status ("$(Get-Label Ready 就绪)")
        try { $script:Ui.SearchBox.Focus() | Out-Null } catch { }
    }
}

[void]$window.ShowDialog()
$script:InstanceMutex.ReleaseMutex() | Out-Null
exit 0
