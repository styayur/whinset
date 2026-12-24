#requires -Version 5.1
# Whinset GUI (WPF view). Pure UI layer:
# - data shaping lives in ui/Whinset.Gui.Model.ps1 (pure, testable functions);
# - all product behavior runs as CLI child processes (whinset.ps1 plan/apply/cancel/doctor);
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
$script:SettingsPath = (Get-WhinsetGuiSettingsPath)
$script:RunEventsPath = ''
$script:EventLine = 0
$script:ActiveJob = $null
$script:RunDirectory = ''
$script:RunEventsAll = @()
$script:LastResultSummary = $null
$script:LastResultPayload = ''

# ---------- XAML ----------
$xamlText = [IO.File]::ReadAllText((Join-Path $uiRoot 'Whinset.Gui.xaml'), (New-Object Text.UTF8Encoding($false)))
$window = [System.Windows.Markup.XamlReader]::Load((New-Object System.Xml.XmlNodeReader ([xml]$xamlText)))

$script:Ui = @{}
foreach ($name in @('MainTabs','VersionText','EnvStatusText','StatusText','DoctorGrid','PackageGrid','SearchBox','FilterBox','EmptySelectText','SelectCountText','DefaultBtn','ClearSelBtn','ExportPresetBtn','NextToReviewBtn','ReviewBtn','NextToExecuteBtn','PlanInfoText','PlanGrid','BlockersText','StorageSummaryText','RootsGrid','DisksGrid','RefreshDrivesBtn','ImportBtn','ExportBtn','SettingsText','OpenSettingsFileBtn','StartBtn','CancelBtn','OpenRunFolderBtn','RunProgressBar','ExecSummaryText','ElevationBannerText','EventListBox','ResultBannerText','ResultSummaryText','ContractGrid','ResultDetailText','StatusRefreshBtn','RecoverInspectBtn','ExportResultBtn','OpenResultRunFolderBtn')) {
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

function Invoke-WhinsetCliSync {
    param([Parameter(Mandatory)][string[]]$CliArguments)
    $tmp = Join-Path ([IO.Path]::GetTempPath()) ('Whinset-Gui-Cli-' + [guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory -Path $tmp -Force | Out-Null
    $outFile = Join-Path $tmp 'stdout.txt'
    $errFile = Join-Path $tmp 'stderr.txt'
    $quoted = Get-WhinsetCliProcessArguments -CliArguments $CliArguments
    try {
        $p = Start-Process -FilePath $script:PsExe -ArgumentList $quoted -WorkingDirectory $script:RootDir -WindowStyle Hidden -PassThru -Wait -RedirectStandardOutput $outFile -RedirectStandardError $errFile
        $p.WaitForExit()
        $outText = if (Test-Path -LiteralPath $outFile) { [IO.File]::ReadAllText($outFile, [Text.Encoding]::UTF8) } else { '' }
        $errText = if (Test-Path -LiteralPath $errFile) { [IO.File]::ReadAllText($errFile, [Text.Encoding]::UTF8) } else { '' }
        return [pscustomobject]@{ ExitCode = [int]$p.ExitCode; Output = $outText; Error = $errText }
    } finally {
        Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue
    }
}

function Start-WhinsetCliBackground {
    param([Parameter(Mandatory)][string[]]$CliArguments, [Parameter(Mandatory)][string]$WorkDirectory)
    $outFile = Join-Path $WorkDirectory 'stdout.txt'
    $errFile = Join-Path $WorkDirectory 'stderr.txt'
    $quoted = Get-WhinsetCliProcessArguments -CliArguments $CliArguments
    $p = Start-Process -FilePath $script:PsExe -ArgumentList $quoted -WorkingDirectory $script:RootDir -WindowStyle Hidden -PassThru -RedirectStandardOutput $outFile -RedirectStandardError $errFile
    return [pscustomobject]@{ Process = $p; OutFile = $outFile; ErrFile = $errFile }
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
        $detailLines += '恢复检查为只读；如需重试请先审阅恢复项再通过 CLI 执行 whinset recover -Retry（重启后继续同样使用该命令）。'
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
}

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

function Update-StartButtonState {
    $reviewedReady = ($null -ne $script:Plan) -and (-not $script:PlanHasBlockers) -and ((Get-SelectionSignature) -eq $script:ReviewedSignature) -and $script:ReviewedSignature -ne ''
    $script:Ui.NextToExecuteBtn.IsEnabled = [bool]($reviewedReady -and ($null -eq $script:ActiveJob))
    $script:Ui.StartBtn.IsEnabled = [bool]($reviewedReady -and ($null -eq $script:ActiveJob))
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

function Update-RootsGrid {
    param($Storage)
    $items = @()
    if ($null -ne $Storage) {
        $layout = [string](Get-WhinsetStorageValueSafe $Storage 'Layout' '')
        if ($layout) { $script:Ui.StorageSummaryText.Text = "Layout 布局: $layout" }
        $roots = Get-WhinsetStorageValueSafe $Storage 'Roots' $null
        if ($null -ne $roots) {
            foreach ($property in $roots.PSObject.Properties) {
                $items += [pscustomobject]@{ Role = $property.Name; PathText = [string]$property.Value }
            }
        }
    }
    $script:Ui.RootsGrid.ItemsSource = $items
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
$script:Ui.RefreshDrivesBtn.Add_Click({ $script:Ui.DisksGrid.ItemsSource = @(Get-WhinsetGuiDriveReport) })

$script:Ui.ReviewBtn.Add_Click({
    try {
        $keys = @(Get-SelectedKeys)
        if ($keys.Count -eq 0) { Set-Status 'Select at least one package 请选择至少一个软件'; return }
        $script:Ui.ReviewBtn.IsEnabled = $false
        Set-Status 'Generating plan 正在生成计划…'
        $window.Dispatcher.Invoke([Action]{}, [System.Windows.Threading.DispatcherPriority]::Render)
        $argsList = @('plan','-Package', ($keys -join ','), '-Json')
        $r = Invoke-WhinsetCliSync -CliArguments $argsList
        $script:Ui.ReviewBtn.IsEnabled = $true
        if ($r.ExitCode -ne 0) {
            $msg = ($r.Error).Trim()
            $trimmed = ($r.Output).Trim()
            if ($trimmed) {
                try { $errObj = ConvertFrom-WhinsetGuiJson -Text $trimmed; if ($errObj.Error) { $msg = [string]$errObj.Error } } catch {}
            }
            Update-StartButtonState
            Set-Status ('Plan failed: ' + $msg)
            return
        }
        $plan = Convert-WhinsetGuiPlan -Json (($r.Output).Trim())
        $script:Plan = $plan
        $script:ReviewedPackageKeys = $keys
        $script:ReviewedSignature = (Get-SelectionSignature -Keys $keys)
        $script:PlanHasBlockers = ([int]$plan.Blockers.Count -gt 0)
        $script:Ui.PlanInfoText.Text = ("Plan hash 计划哈希: {0}`nCatalog 目录: {1}    Elevation required 需要提权: {2}`nSelected 选定: {3}    Missing 待安装: {4}    Already installed 已安装: {5}    Unknown 未知: {6}" -f $plan.PlanHash, $plan.CatalogVersion, $plan.RequiresElevation, $plan.SelectedCount, $plan.MissingCount, $plan.AlreadyInstalledCount, $plan.UnknownCount)
        $script:Ui.PlanGrid.ItemsSource = $plan.Operations
        foreach ($op in $plan.Operations) {
            if ($op.Key -and $op.Kind -eq 'package' -and $script:ItemStatus.ContainsKey([string]$op.Key)) { $script:ItemStatus[[string]$op.Key] = [string]$op.Status }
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

    } catch {
        $script:Ui.ReviewBtn.IsEnabled = $true
        Set-Status ('Plan error 计划错误: ' + [string]$_)
    }
})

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
        $runId = 'gui-' + (Get-Date -Format 'yyyyMMdd-HHmmss') + '-' + ([guid]::NewGuid().ToString('N').Substring(0,6))
        $runDir = Join-Path (Join-Path ([IO.Path]::GetTempPath()) 'Whinset-Gui') $runId
        New-Item -ItemType Directory -Path $runDir -Force | Out-Null
        $eventsPath = Join-Path $runDir 'events.jsonl'
        $script:RunEventsPath = $eventsPath
        $script:RunDirectory = $runDir
        $script:EventLine = 0
        $script:RunEventsAll = @()
        $script:LastResultSummary = $null
        $script:LastResultPayload = ''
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
        $script:Ui.CancelBtn.IsEnabled = $true
        Set-Status "Running $runId — cooperative cancel available 运行中，可随时协作取消（不结束安装器进程）"
        $argsList = @('apply','-Package', ($keys -join ','), '-Json','-EventsPath',$eventsPath)
        $script:ActiveJob = Start-WhinsetCliBackground -CliArguments $argsList -WorkDirectory $runDir
        $script:RunTimer.IsEnabled = $true

    } catch {
        $script:Ui.StartBtn.IsEnabled = $true
        Set-Status ('Run error 启动错误: ' + [string]$_)
    }
})

$script:Ui.CancelBtn.Add_Click({
    $script:Ui.CancelBtn.IsEnabled = $false
    Set-Status 'Cancellation requested 已请求取消（协作式；正在运行的安装器会完成当前步骤）'
    $window.Dispatcher.Invoke([Action]{}, [System.Windows.Threading.DispatcherPriority]::Render)
    $r = Invoke-WhinsetCliSync -CliArguments @('cancel','-Json')
    $script:Ui.CancelBtn.IsEnabled = $true
    if ($r.ExitCode -ne 0) { Set-Status ('Cancel failed: ' + (($r.Error).Trim())); return }
    try {
        $c = ConvertFrom-WhinsetGuiJson -Text $r.Output
        Add-EventLine ("cancel: RunId=$($c.RunId) Requested=$($c.Requested) AlreadyRequested=$($c.AlreadyRequested)")
        Set-Status 'Cancellation recorded 取消标记已写入；运行将在调度点停止（退出码 3）'
    } catch { Set-Status 'Cancellation requested' }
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
    if ($script:ReviewedSignature -and ((Get-SelectionSignature) -ne $script:ReviewedSignature)) {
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

$script:Ui.StatusRefreshBtn.Add_Click({
    try {
        Set-Status 'Querying status -Json (read-only)…'
        $window.Dispatcher.Invoke([Action]{}, [System.Windows.Threading.DispatcherPriority]::Render)
        $r = Invoke-WhinsetCliSync -CliArguments @('status','-Json')
        $text = ($r.Output).Trim()
        if (-not $text) { $text = ($r.Error).Trim() }
        if ($text.Length -gt 5000) { $text = $text.Substring(0, 5000) + '...[truncated]' }
        $script:Ui.ResultDetailText.Text = "whinset status -Json (exit $($r.ExitCode), read-only)`n$text"
        Set-Status "Status query finished (exit $($r.ExitCode))"
    } catch { Set-Status ('Status query error: ' + [string]$_) }
})
$script:Ui.RecoverInspectBtn.Add_Click({
    try {
        Set-Status 'Running read-only recover -Json (never -Retry)…'
        $window.Dispatcher.Invoke([Action]{}, [System.Windows.Threading.DispatcherPriority]::Render)
        $r = Invoke-WhinsetCliSync -CliArguments @('recover','-Json')
        $text = ($r.Output).Trim()
        if (-not $text) { $text = ($r.Error).Trim() }
        if ($text.Length -gt 5000) { $text = $text.Substring(0, 5000) + '...[truncated]' }
        $script:Ui.ResultDetailText.Text = "whinset recover -Json (exit $($r.ExitCode), read-only — 未传 -Retry)`n如需恢复重试或重启后继续，请确认输出后通过 CLI 执行 whinset recover -Retry。`n$text"
        Set-Status "Read-only recovery inspection finished (exit $($r.ExitCode))"
    } catch { Set-Status ('Recover inspect error: ' + [string]$_) }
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

# ---------- event tail ----------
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

# Lightweight UI poller: keeps checkbox selection state, selected count and Start readiness in sync.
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
})
$script:UiTimer.IsEnabled = $true

$window.Add_Closing({
    $script:RunTimer.IsEnabled = $false
    $script:UiTimer.IsEnabled = $false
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

try {
    $v = Invoke-WhinsetCliSync -CliArguments @('version','-Json')
    if ($v.ExitCode -eq 0) {
        $vo = $v.Output | ConvertFrom-Json
        $version = [string](Get-WhinsetStorageValueSafe $vo 'WhinsetVersion' '')
        if ($version) { $script:Ui.VersionText.Text = '  v' + $version }
    }
} catch { }

$window.Add_ContentRendered({
    Set-Status 'Checking environment 正在检查环境…'
    $window.Dispatcher.Invoke([Action]{}, [System.Windows.Threading.DispatcherPriority]::Render)
    $r = Invoke-WhinsetCliSync -CliArguments @('doctor','-Json')
    if ($r.ExitCode -eq 0 -and ($r.Output).Trim()) {
        try {
            $doctor = Convert-WhinsetGuiDoctor -Json $r.Output
            $script:Ui.DoctorGrid.ItemsSource = $doctor.Checks
            if ([bool]$doctor.Ok) { $script:Ui.EnvStatusText.Text = 'Environment ready 环境就绪' }
            else { $script:Ui.EnvStatusText.Text = 'Environment: ' + $doctor.Status }
        } catch { $script:Ui.EnvStatusText.Text = 'Environment check parse error' }
    } else {
        $script:Ui.EnvStatusText.Text = 'Environment check unavailable 环境检查不可用'
    }
    $startupMs = [int]$startupWatch.ElapsedMilliseconds
    $script:Ui.VersionText.ToolTip = "Startup to ready: $startupMs ms"
    Set-Status ("Ready 就绪 (startup ${startupMs} ms)")
    try { $script:Ui.SearchBox.Focus() | Out-Null } catch { }
})

[void]$window.ShowDialog()
$script:InstanceMutex.ReleaseMutex() | Out-Null
exit 0
