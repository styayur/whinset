# Whinset GUI data model. Pure functions only: no WPF, no child processes.
# The view layer (Whinset.Gui.ps1) renders these results and drives CLI child processes.
# GUI and CLI consume the same interface contract (docs/interface-contract.md).

function Get-WhinsetGuiSettingsPath {
    if ($env:WHINSET_STORAGE_CONFIG) { return $env:WHINSET_STORAGE_CONFIG }
    if ($env:WHINSET_STATE_ROOT) { return (Join-Path ([IO.Path]::GetFullPath($env:WHINSET_STATE_ROOT)) 'settings.json') }
    if ($env:WHINSET_DATA_ROOT) {
        $root = [IO.Path]::GetFullPath($env:WHINSET_DATA_ROOT)
        $candidate = Join-Path $root 'whinset\settings.json'
        if (Test-Path -LiteralPath $candidate) { return $candidate }
        return (Join-Path (Join-Path $root 'whinset') 'settings.json')
    }
    $base = $env:LOCALAPPDATA
    if (-not $base) { $base = Join-Path $env:USERPROFILE 'AppData\Local' }
    return (Join-Path $base 'Whinset\v2\settings.json')
}

function Get-WhinsetGuiCatalog {
    param([Parameter(Mandatory)][string]$Path)
    $catalog = Get-Content -LiteralPath $Path -Raw -Encoding UTF8 | ConvertFrom-Json
    if ([int]$catalog.SchemaVersion -ne 2) { throw "Unsupported catalog schema: $($catalog.SchemaVersion)" }
    $packages = @($catalog.Packages | ForEach-Object {
        [pscustomobject][ordered]@{
            Key = [string]$_.Key
            Name = [string]$_.Name
            Source = [string]$_.Source
            Id = [string]$_.Id
            Groups = @($_.Groups)
            Dependencies = @($_.Dependencies)
        }
    })
    return [pscustomobject][ordered]@{
        SchemaVersion = [int]$catalog.SchemaVersion
        CatalogVersion = [string]$catalog.CatalogVersion
        Profiles = @($catalog.Profiles)
        Groups = @($catalog.Groups)
        Packages = $packages
    }
}

function Get-WhinsetGuiSettings {
    param([Parameter(Mandatory)][string]$Path)
    if (-not (Test-Path -LiteralPath $Path)) { return $null }
    return (Get-Content -LiteralPath $Path -Raw -Encoding UTF8 | ConvertFrom-Json)
}

function Test-WhinsetGuiSettingsDocument {
    param([AllowNull()]$Document)
    $errors = New-Object System.Collections.Generic.List[string]
    if ($null -eq $Document) { $errors.Add('The document is empty.'); return [pscustomobject][ordered]@{ Ok = $false; Errors = @($errors) } }
    $schema = [int](Get-WhinsetStorageValueSafe $Document 'SchemaVersion' 0)
    if ($schema -ne 1) { $errors.Add("SchemaVersion must be 1 (found $schema).") }
    $selection = Get-WhinsetStorageValueSafe $Document 'Selection' $null
    if ($null -eq $selection -or -not ($selection -is [System.Management.Automation.PSCustomObject])) { $errors.Add('Selection object is missing.') }
    else {
        $packages = @((Get-WhinsetStorageValueSafe $selection 'Packages' @()))
        if ($packages.Count -eq 0) { $errors.Add('Selection.Packages is empty.') }
        foreach ($key in $packages) {
            if ($null -eq $key -or -not ($key -is [string]) -or [string]::IsNullOrWhiteSpace($key) -or ($key -match '[\x00-\x1f]') -or ($key -notmatch '^[A-Za-z0-9][A-Za-z0-9._+-]*$')) { $errors.Add("Invalid package selector: $key") }
        }
    }
    $storage = Get-WhinsetStorageValueSafe $Document 'Storage' $null
    if ($null -ne $storage) {
        $layout = [string](Get-WhinsetStorageValueSafe $storage 'Layout' '')
        if ($layout -cnotin @('SplitRoots','LegacyDataRoot')) { $errors.Add("Storage.Layout must be SplitRoots or LegacyDataRoot (found $layout).") }
        $roots = Get-WhinsetStorageValueSafe $storage 'Roots' $null
        if ($null -eq $roots) { $errors.Add('Storage.Roots is missing.') }
        else {
            foreach ($role in $roots.PSObject.Properties) {
                if ($null -eq $role.Value -or -not ($role.Value -is [string]) -or [string]::IsNullOrWhiteSpace([string]$role.Value)) { $errors.Add("Storage role is invalid: $($role.Name)") }
            }
        }
    }
    $bindings = if ($null -ne $storage) { Get-WhinsetStorageValueSafe $storage 'Bindings' $null } else { $null }
    if ($null -ne $bindings) {
        foreach ($binding in @($bindings)) {
            $letter = [string](Get-WhinsetStorageValueSafe $binding 'DriveLetter' '')
            $volumeId = [string](Get-WhinsetStorageValueSafe $binding 'VolumeUniqueId' '')
            if ($letter -notmatch '^[A-Za-z]$' -or [string]::IsNullOrWhiteSpace($volumeId)) { $errors.Add('Storage.Bindings entries require a DriveLetter and VolumeUniqueId.') }
        }
    }
    $artifactSources = Get-WhinsetStorageValueSafe $Document 'ArtifactSources' $null
    if ($null -ne $artifactSources) {
        foreach ($source in @($artifactSources)) {
            if (-not ($source -is [System.Management.Automation.PSCustomObject]) -or [string]::IsNullOrWhiteSpace([string](Get-WhinsetStorageValueSafe $source 'Path' ''))) { $errors.Add('ArtifactSources entries need a Path.') }
        }
    }
    return [pscustomobject][ordered]@{ Ok = ($errors.Count -eq 0); Errors = @($errors) }
}

function Get-WhinsetStorageValueSafe {
    param($Value, [string]$Name, $Fallback)
    if ($null -eq $Value) { return $Fallback }
    $property = $Value.PSObject.Properties[$Name]
    if ($null -eq $property) { return $Fallback }
    return $property.Value
}

function Test-WhinsetGuiSettingsFile {
    param([Parameter(Mandatory)][string]$Path)
    try {
        $raw = Get-Content -LiteralPath $Path -Raw -Encoding UTF8
    } catch {
        return [pscustomobject][ordered]@{ Ok = $false; Errors = @("The file could not be read: $($_.Exception.Message)"); Document = $null }
    }
    try { $document = $raw | ConvertFrom-Json }
    catch { return [pscustomobject][ordered]@{ Ok = $false; Errors = @('The file is not valid JSON.'); Document = $null } }
    $result = Test-WhinsetGuiSettingsDocument -Document $document
    return [pscustomobject][ordered]@{ Ok = [bool]$result.Ok; Errors = @($result.Errors); Document = $document }
}

function Export-WhinsetGuiSettings {
    param([Parameter(Mandatory)][string]$SourcePath, [Parameter(Mandatory)][string]$DestinationPath)
    if (-not (Test-Path -LiteralPath $SourcePath)) { throw "Settings file not found: $SourcePath" }
    $result = Test-WhinsetGuiSettingsFile -Path $SourcePath
    if (-not $result.Ok) { throw ('Settings validation failed: ' + ($result.Errors -join '; ')) }
    $parent = Split-Path $DestinationPath -Parent
    if ($parent -and -not (Test-Path -LiteralPath $parent)) { New-Item -ItemType Directory -Path $parent -Force | Out-Null }
    $full = [IO.Path]::GetFullPath($DestinationPath)
    if ((Split-Path $full -Leaf) -cne 'settings.json') { throw 'The exported file must be named settings.json.' }
    [IO.File]::WriteAllText($full, ((Get-Content -LiteralPath $SourcePath -Raw -Encoding UTF8).TrimEnd() + "`n"), (New-Object Text.UTF8Encoding($false)))
    return $full
}

function Import-WhinsetGuiSettings {
    param([Parameter(Mandatory)][string]$SourcePath, [Parameter(Mandatory)][string]$DestinationPath)
    $result = Test-WhinsetGuiSettingsFile -Path $SourcePath
    if (-not $result.Ok) { throw ('Import validation failed: ' + ($result.Errors -join '; ')) }
    $destinationDirectory = Split-Path $DestinationPath -Parent
    if ($destinationDirectory -and -not (Test-Path -LiteralPath $destinationDirectory)) { New-Item -ItemType Directory -Path $destinationDirectory -Force | Out-Null }
    $backup = $null
    if (Test-Path -LiteralPath $DestinationPath) {
        if ((Get-Item -LiteralPath $DestinationPath -Force).Attributes -band [IO.FileAttributes]::ReparsePoint) { throw 'The settings destination must not be a symbolic link or reparse point.' }
        $backup = $DestinationPath + '.pre-gui-import'
        Copy-Item -LiteralPath $DestinationPath -Destination $backup -Force
    }
    # Byte copy of a validated JSON document; the file is never executed.
    Copy-Item -LiteralPath $SourcePath -Destination $DestinationPath -Force
    return [pscustomobject][ordered]@{ Destination = $DestinationPath; Backup = $backup }
}

function ConvertFrom-WhinsetGuiJson {
    param([Parameter(Mandatory)][string]$Text)
    $trimmed = $Text.Trim()
    $start = $trimmed.IndexOf('{')
    if ($start -gt 0) { $trimmed = $trimmed.Substring($start) }
    return ($trimmed | ConvertFrom-Json)
}

function Convert-WhinsetGuiDoctor {
    param([Parameter(Mandatory)][string]$Json)
    $document = (ConvertFrom-WhinsetGuiJson -Text $Json)
    return [pscustomobject][ordered]@{
        Ok = [bool](Get-WhinsetStorageValueSafe $document 'Ok' $false)
        Status = [string](Get-WhinsetStorageValueSafe $document 'Status' '')
        Checks = @((Get-WhinsetStorageValueSafe $document 'Checks' @()) | ForEach-Object {
            [pscustomobject][ordered]@{
                Name = [string](Get-WhinsetStorageValueSafe $_ 'Name' '')
                Status = [string](Get-WhinsetStorageValueSafe $_ 'Status' '')
                Detail = [string](Get-WhinsetStorageValueSafe $_ 'Detail' '')
            }
        })
        Environment = (Get-WhinsetStorageValueSafe $document 'Environment' $null)
        Failures = @((Get-WhinsetStorageValueSafe $document 'Failures' @()))
    }
}

function Convert-WhinsetGuiPlan {
    param([Parameter(Mandatory)][string]$Json)
    $document = (ConvertFrom-WhinsetGuiJson -Text $Json)
    $operations = @((Get-WhinsetStorageValueSafe $document 'Operations' @()) | ForEach-Object {
        $op = $_
        $observation = Get-WhinsetStorageValueSafe $op 'Observation' $null
        $keyValue = Get-WhinsetStorageValueSafe $op 'PackageKey' ''
        if (-not $keyValue) { $keyValue = [string](Get-WhinsetStorageValueSafe $op 'Key' (Get-WhinsetStorageValueSafe $op 'Id' '')) }
        $statusValue = [string](Get-WhinsetStorageValueSafe $observation 'Status' '')
        if (-not $statusValue) { $statusValue = [string](Get-WhinsetStorageValueSafe $op 'InventoryStatus' '') }
        if (-not $statusValue) { $statusValue = [string](Get-WhinsetStorageValueSafe $op 'Kind' '') }
        $actionValue = [string](Get-WhinsetStorageValueSafe $op 'PlannedAction' '')
        if (-not $actionValue) { $actionValue = [string](Get-WhinsetStorageValueSafe $op 'Action' '') }
        [pscustomobject][ordered]@{
            Key = [string]$keyValue
            Kind = [string](Get-WhinsetStorageValueSafe $op 'Kind' '')
            Name = [string](Get-WhinsetStorageValueSafe $op 'Name' '')
            Status = $statusValue
            Version = $( $v = [string](Get-WhinsetStorageValueSafe $op 'Version' ''); if (-not $v) { $v = [string](Get-WhinsetStorageValueSafe $observation 'Version' '') }; $v )
            InstallLocation = [string](Get-WhinsetStorageValueSafe $op 'InstallLocation' '')
            PlannedAction = $actionValue
            Detail = [string](Get-WhinsetStorageValueSafe $observation 'Detail' '')
        }
    })
    $selection = Get-WhinsetStorageValueSafe $document 'Selection' $null
    $summary = Get-WhinsetStorageValueSafe $document 'Summary' $null
    $requiresElevation = [bool](Get-WhinsetStorageValueSafe $summary 'RequiresElevation' $false)
    return [pscustomobject][ordered]@{
        ReviewHash = [string](Get-WhinsetStorageValueSafe $document 'ReviewHash' '')
        PlanHash = [string](Get-WhinsetStorageValueSafe $document 'PlanHash' '')
        RunId = [string](Get-WhinsetStorageValueSafe $document 'RunId' '')
        CatalogVersion = [string](Get-WhinsetStorageValueSafe $document 'CatalogVersion' '')
        RequiresElevation = $requiresElevation
        SelectedCount = [int](Get-WhinsetStorageValueSafe $selection 'SelectedCount' 0)
        MissingCount = [int](Get-WhinsetStorageValueSafe $selection 'MissingCount' 0)
        AlreadyInstalledCount = [int](Get-WhinsetStorageValueSafe $selection 'AlreadyInstalledCount' 0)
        UnknownCount = [int](Get-WhinsetStorageValueSafe $selection 'UnknownCount' 0)
        Storage = (Get-WhinsetStorageValueSafe $document 'Storage' $null)
        Operations = $operations
        Blockers = @((Get-WhinsetStorageValueSafe $document 'Blockers' @()))
        Warnings = @((Get-WhinsetStorageValueSafe $document 'Warnings' @()))
    }
}

function Convert-WhinsetGuiApplyResult {
    param([Parameter(Mandatory)][string]$Json)
    $document = (ConvertFrom-WhinsetGuiJson -Text $Json)
    $contract = Get-WhinsetStorageValueSafe $document 'Contract' $null
    $items = @()
    if ($null -ne $contract) {
        $items = @((Get-WhinsetStorageValueSafe $contract 'Items' @()) | ForEach-Object {
            [pscustomobject][ordered]@{
                Id = [string](Get-WhinsetStorageValueSafe $_ 'Id' '')
                Name = [string](Get-WhinsetStorageValueSafe $_ 'Name' '')
                State = [string](Get-WhinsetStorageValueSafe $_ 'State' '')
                Location = [string](Get-WhinsetStorageValueSafe $_ 'Location' '')
                FailureReason = [string](Get-WhinsetStorageValueSafe $_ 'FailureReason' '')
                RestartRequired = [bool](Get-WhinsetStorageValueSafe $_ 'RestartRequired' $false)
            }
        })
    }
    return [pscustomobject][ordered]@{
        Ok = [bool](Get-WhinsetStorageValueSafe $document 'Ok' $false)
        ExitCode = [int](Get-WhinsetStorageValueSafe $document 'ExitCode' -1)
        Status = [string](Get-WhinsetStorageValueSafe $document 'Status' '')
        Error = [string](Get-WhinsetStorageValueSafe $document 'Error' '')
        RunId = [string](Get-WhinsetStorageValueSafe $document 'RunId' '')
        PlanHash = [string](Get-WhinsetStorageValueSafe $document 'PlanHash' '')
        LogPath = [string](Get-WhinsetStorageValueSafe $document 'LogPath' '')
        RunDirectory = [string](Get-WhinsetStorageValueSafe $document 'RunDirectory' '')
        Contract = $contract
        Items = $items
    }
}

function Get-WhinsetGuiNewEvents {
    param([Parameter(Mandatory)][string]$Path, [Parameter(Mandatory)][int]$StartLine)
    if (-not (Test-Path -LiteralPath $Path)) { return [pscustomobject][ordered]@{ Events = @(); NextLine = $StartLine } }
    $lines = @(Get-Content -LiteralPath $Path -Encoding UTF8)
    $events = @()
    for ($i = $StartLine; $i -lt $lines.Count; $i++) {
        if (-not ($lines[$i] -match '\S')) { continue }
        try { $events += ($lines[$i] | ConvertFrom-Json) } catch { }
    }
    return [pscustomobject][ordered]@{ Events = $events; NextLine = $lines.Count }
}

function Get-WhinsetGuiDriveReport {
    $drives = @()
    try {
        foreach ($drive in @(Get-CimInstance Win32_LogicalDisk -Filter "DriveType=3" -ErrorAction Stop)) {
            $size = [double]$drive.Size; $free = [double]$drive.FreeSpace
            $drives += [pscustomobject][ordered]@{
                Letter = [string]$drive.DeviceID
                FileSystem = [string]$drive.FileSystem
                SizeGB = if ($size -gt 0) { [math]::Round($size / 1GB, 1) } else { 0 }
                FreeGB = if ($size -gt 0) { [math]::Round($free / 1GB, 1) } else { 0 }
                FreePercent = if ($size -gt 0) { [math]::Round(100.0 * $free / $size, 1) } else { 0 }
            }
        }
    } catch { }
    return @($drives)
}
function Test-WhinsetGuiPackageFilter {
    param([Parameter(Mandatory)]$Row, [AllowNull()][string]$Text = '', [AllowNull()][string]$Filter = 'All', [string[]]$DefaultKeys = @('Notepad3','SevenZip','Git','GitHubCLI','fnm','uv'))
    $key = [string](Get-WhinsetStorageValueSafe $Row 'Key' '')
    $name = [string](Get-WhinsetStorageValueSafe $Row 'Name' '')
    $status = [string](Get-WhinsetStorageValueSafe $Row 'StatusText' '')
    $filterName = if ([string]::IsNullOrWhiteSpace($Filter)) { 'All' } else { $Filter }
    $filterOk = $true
    switch ($filterName) {
        'Default' { $filterOk = ($key -cin $DefaultKeys) }
        'Installed' { $filterOk = ($status -in @('Installed','AlreadyInstalled','Verified','Reused')) }
        # Legacy callers use this to include everything without positive evidence.
        'NotInstalled' { $filterOk = ($status -notin @('Installed','AlreadyInstalled','Verified','Reused')) }
        'Missing' { $filterOk = ($status -eq 'Missing') }
        'Unknown' { $filterOk = ($status -notin @('Installed','AlreadyInstalled','Verified','Reused','Missing','Checking')) }
        default { $filterOk = $true }
    }
    if (-not $filterOk) { return $false }
    if ([string]::IsNullOrWhiteSpace($Text)) { return $true }
    return (($name.IndexOf($Text, [StringComparison]::OrdinalIgnoreCase) -ge 0) -or ($key.IndexOf($Text, [StringComparison]::OrdinalIgnoreCase) -ge 0))
}

function Get-WhinsetGuiEventProgress {
    param([AllowEmptyCollection()][object[]]$Events = @())
    $stateByOp = @{}
    $banner = ''
    foreach ($ev in $Events) {
        $name = [string](Get-WhinsetStorageValueSafe $ev 'Event' '')
        $opId = [string](Get-WhinsetStorageValueSafe $ev 'OperationId' '')
        if (-not $opId) { $opId = [string](Get-WhinsetStorageValueSafe $ev 'PackageKey' '') }
        switch ($name) {
            'package.started' { if ($opId) { $stateByOp[$opId] = 'started' } }
            'package.completed' { if ($opId) { $stateByOp[$opId] = 'completed' } }
            'package.failed' { if ($opId) { $stateByOp[$opId] = 'failed' } }
            'elevation.required' { $banner = '需要管理员权限或正在执行提权阶段：如弹出 UAC，请核对同账户后再允许。' }
            'elevation.denied' { $banner = 'UAC 提权被拒绝：已停止提权阶段（退出码 4），已完成的用户阶段结果保留。' }
            'restart.required' { $banner = '需要重启系统：安装器请求重启。请重启后运行 whinset recover -Retry 继续。' }
            'cancellation.requested' { $banner = '已请求协作式取消：当前安装器完成当前步骤后停止调度后续操作（不强杀安装器）。' }
            default { }
        }
    }
    $completed = @($stateByOp.Values | Where-Object { $_ -eq 'completed' }).Count
    $failed = @($stateByOp.Values | Where-Object { $_ -eq 'failed' }).Count
    return [pscustomobject][ordered]@{
        StartedCount = $stateByOp.Count
        CompletedCount = [int]$completed
        FailedCount = [int]$failed
        FinishedCount = [int]($completed + $failed)
        BannerText = $banner
        Indeterminate = $true
    }
}

function Get-WhinsetGuiContractSummary {
    param([AllowNull()][object[]]$Items = @(), [int]$ExitCode = 0, [string]$Status = '', [string]$RunId = '', [string]$PlanHash = '', [string]$FailureReason = '', [string]$LogPath = '')
    $states = @('Pending','Running','Verified','Reused','InstalledUnverified','InstallFailed','Skipped','Blocked','AwaitingRestart','Cancelled')
    $counts = [ordered]@{}
    foreach ($s in $states) { $counts[$s] = 0 }
    foreach ($item in @($Items)) {
        $st = [string](Get-WhinsetStorageValueSafe $item 'State' '')
        if ($counts.Contains($st)) { $counts[$st] = [int]$counts[$st] + 1 }
    }
    $parts = @()
    foreach ($s in $states) { if ([int]$counts[$s] -gt 0) { $parts += "$s $([int]$counts[$s])" } }
    $summaryText = if ($parts.Count) { ($parts -join '  ') } else { '尚无契约条目 No contract items yet' }
    $ok = ($ExitCode -eq 0)
    $banner = switch ($ExitCode) {
        0 { "运行完成 Run completed (exit 0, $Status)" }
        3010 { "需要重启 Reboot required (exit 3010)：重启后请运行 whinset recover -Retry。" }
        3 { "已取消 Canceled (exit 3)：协作式取消已生效。" }
        4 { "提权被拒绝 Elevation denied (exit 4)：用户阶段已完成项保留。" }
        default { "运行结束但未全部成功 Run finished with issues (exit $ExitCode, $Status)" }
    }
    return [pscustomobject][ordered]@{
        Ok = $ok
        ExitCode = $ExitCode
        Status = $Status
        RunId = $RunId
        PlanHash = $PlanHash
        RestartRequired = ($ExitCode -eq 3010)
        Cancelled = ($ExitCode -eq 3)
        ElevationDenied = ($ExitCode -eq 4)
        FailureReason = $FailureReason
        LogPath = $LogPath
        Counts = [pscustomobject]$counts
        SummaryText = $summaryText
        BannerText = $banner
        Items = @($Items)
    }
}

function Get-WhinsetGuiPresetDocument {
    param([AllowNull()]$BaseSettings = $null, [Parameter(Mandatory)][string[]]$PackageKeys)
    if ($PackageKeys.Count -eq 0) { throw 'Select at least one package for a preset.' }
    $clean = @()
    $seen = @{}
    foreach ($k in $PackageKeys) {
        if ($k -isnot [string] -or $k -notmatch '^[A-Za-z0-9][A-Za-z0-9._+-]*$') { throw "Invalid preset package key: $k" }
        $lower = $k.ToLowerInvariant()
        if ($seen.ContainsKey($lower)) { throw "Duplicate preset package key: $k" }
        $seen[$lower] = $true
        $clean += $k
    }
    $baseSelection = if ($null -ne $BaseSettings) { Get-WhinsetStorageValueSafe $BaseSettings 'Selection' $null } else { $null }
    $storage = if ($null -ne $BaseSettings) { Get-WhinsetStorageValueSafe $BaseSettings 'Storage' $null } else { $null }
    if ($null -eq $storage) {
        $storage = [pscustomobject][ordered]@{
            SchemaVersion = 1
            Layout = 'SplitRoots'
            Roots = [pscustomobject][ordered]@{
                Apps='D:\apps'; Runtime='D:\apps\runtimes'; Tools='D:\apps\tools'; Data='D:\data'; Cache='D:\cache'
                Temp='D:\temp\whinset'; Projects='D:\work'; State='D:\data\whinset'; Artifacts='D:\cache\whinset\artifacts'; Cli='D:\apps\whinset'
            }
            Policy = [pscustomobject][ordered]@{ SystemInstallExceptions=@(); ProtectedPaths=@('D:\user','D:\driver'); UvLinkMode='auto' }
            Bindings = @()
        }
    }
    $sources = if ($null -ne $BaseSettings) { Get-WhinsetStorageValueSafe $BaseSettings 'ArtifactSources' @() } else { @() }
    if ($null -eq $sources) { $sources = @() }
    $pythonVersion = [string](Get-WhinsetStorageValueSafe $baseSelection 'PythonVersion' '3.15')
    if (-not $pythonVersion) { $pythonVersion = '3.15' }
    $selection = [pscustomobject][ordered]@{
        Packages = [string[]]$clean
        PythonVersion = $pythonVersion
        ConfigureEnvironment = [bool](Get-WhinsetStorageValueSafe $baseSelection 'ConfigureEnvironment' $true)
        SkipCondaInit = [bool](Get-WhinsetStorageValueSafe $baseSelection 'SkipCondaInit' $true)
    }
    return [pscustomobject][ordered]@{
        SchemaVersion = 1
        Storage = $storage
        Selection = $selection
        ArtifactSources = @($sources)
    }
}

function Export-WhinsetGuiPreset {
    param([Parameter(Mandatory)]$Document, [Parameter(Mandatory)][string]$DestinationPath)
    $full = [IO.Path]::GetFullPath($DestinationPath)
    if ([IO.Path]::GetExtension($full) -ine '.json') { throw 'Preset files must use a .json extension.' }
    $check = Test-WhinsetGuiSettingsDocument -Document $Document
    if (-not $check.Ok) { throw ('Preset validation failed: ' + ($check.Errors -join '; ')) }
    $parent = Split-Path $full -Parent
    if ($parent -and -not (Test-Path -LiteralPath $parent)) { New-Item -ItemType Directory -Path $parent -Force | Out-Null }
    [IO.File]::WriteAllText($full, ($Document | ConvertTo-Json -Depth 20) + "`n", (New-Object Text.UTF8Encoding($false)))
    return $full
}

function ConvertTo-WhinsetGuiResultExportText {
    param([Parameter(Mandatory)]$Summary)
    $doc = [ordered]@{
        SchemaVersion = 1
        Ok = [bool]$Summary.Ok
        ExitCode = [int]$Summary.ExitCode
        Status = [string]$Summary.Status
        RunId = [string]$Summary.RunId
        PlanHash = [string]$Summary.PlanHash
        LogPath = [string]$Summary.LogPath
        RestartRequired = [bool]$Summary.RestartRequired
        Cancelled = [bool]$Summary.Cancelled
        ElevationDenied = [bool]$Summary.ElevationDenied
        FailureReason = [string]$Summary.FailureReason
        SummaryText = [string]$Summary.SummaryText
        Counts = $Summary.Counts
        Items = @($Summary.Items)
    }
    return (($doc | ConvertTo-Json -Depth 10) + "`n")
}

# ---------- storage editing (backed by the CLI 'storage' verb) ----------
function Test-WhinsetGuiStoragePathShape {
    param([AllowNull()][string]$Path)
    $errors = @()
    if ([string]::IsNullOrWhiteSpace($Path)) { return [pscustomobject]@{ Ok = $false; Errors = @('Path is empty 路径为空') } }
    $text = [string]$Path
    if ($text -notmatch '^[A-Za-z]:\\') { $errors += 'Path must start with a drive letter (D:\...) 路径必须以盘符开头' }
    if ($text.Length -gt 260) { $errors += 'Path is longer than 260 characters 路径超过 260 字符' }
    if ($text -match '[<>|"?*]') { $errors += 'Path contains invalid characters 路径包含非法字符' }
    if ($text -match '(^|\\)\.\.?($|\\)') { $errors += 'Path must not contain . or .. segments 路径不得包含 . 或 .. 段' }
    if ($errors.Count -eq 0 -and $text.Length -le 3) { $errors += 'Path must be a directory below the drive root, not a bare drive 路径须为盘符下的目录' }
    return [pscustomobject]@{ Ok = ($errors.Count -eq 0); Errors = @($errors) }
}
function Set-WhinsetGuiStorageRootsDrive {
    param([Parameter(Mandatory)][hashtable]$Roots, [Parameter(Mandatory)][string]$Letter)
    $drive = ($Letter -replace '[:\\].*$', '').ToUpperInvariant()
    if ($drive -notmatch '^[A-Z]$') { throw 'Storage drive letter must be a single A-Z letter.' }
    $updated = @{}
    foreach ($key in $Roots.Keys) {
        $value = [string]$Roots[$key]
        if ($value -match '^[A-Za-z]:\\') { $updated[$key] = ($drive + ':\') + $value.Substring(3) }
        else { $updated[$key] = $value }
    }
    return $updated
}
function New-WhinsetGuiStorageDraftJson {
    param(
        [Parameter(Mandatory)][hashtable]$Roots,
        [AllowNull()]$BaseDocument = $null,
        [Parameter(Mandatory)][string]$DestinationPath
    )
    $full = [IO.Path]::GetFullPath($DestinationPath)
    $roles = @('Apps','Runtime','Tools','Data','Cache','Temp','Projects','State','Artifacts','Cli')
    $rootsObject = [pscustomobject][ordered]@{}
    foreach ($role in $roles) {
        if (-not $Roots.ContainsKey($role) -or [string]::IsNullOrWhiteSpace([string]$Roots[$role])) { throw "Missing draft path for role $role." }
        $rootsObject | Add-Member -NotePropertyName $role -NotePropertyValue ([string]$Roots[$role])
    }
    $storage = Get-WhinsetStorageValueSafe $BaseDocument 'Storage' $null
    $policy = Get-WhinsetStorageValueSafe $storage 'Policy' ([pscustomobject]@{ SystemInstallExceptions = @(); ProtectedPaths = @(); UvLinkMode = 'auto' })
    $selection = Get-WhinsetStorageValueSafe $BaseDocument 'Selection' $null
    $artifactSources = Get-WhinsetStorageValueSafe $BaseDocument 'ArtifactSources' @()
    # The CLI resolves -SettingsPath through the full settings schema before the
    # storage verb sees it, so the draft must always carry a complete Selection.
    $selectionOut = [ordered]@{
        Packages = @((Get-WhinsetStorageValueSafe $selection 'Packages' @()) | ForEach-Object { [string]$_ })
        PythonVersion = [string](Get-WhinsetStorageValueSafe $selection 'PythonVersion' '3.15')
        ConfigureEnvironment = [bool](Get-WhinsetStorageValueSafe $selection 'ConfigureEnvironment' $true)
        SkipCondaInit = [bool](Get-WhinsetStorageValueSafe $selection 'SkipCondaInit' $true)
    }
    $document = [ordered]@{
        SchemaVersion = 1
        Storage = [ordered]@{ SchemaVersion = 1; Layout = 'SplitRoots'; Roots = $rootsObject; Policy = $policy; Bindings = @() }
        Selection = $selectionOut
        ArtifactSources = @($artifactSources)
    }
    $parent = Split-Path $full -Parent
    if ($parent -and -not (Test-Path -LiteralPath $parent)) { New-Item -ItemType Directory -Path $parent -Force | Out-Null }
    [IO.File]::WriteAllText($full, (($document | ConvertTo-Json -Depth 20) + "`n"), (New-Object Text.UTF8Encoding($false)))
    return $full
}
function Convert-WhinsetGuiStorageReport {
    param([Parameter(Mandatory)][string]$Json)
    $document = ConvertFrom-WhinsetGuiJson -Text $Json
    $errorText = [string](Get-WhinsetStorageValueSafe $document 'Error' '')
    $issues = @((Get-WhinsetStorageValueSafe $document 'Issues' @()))
    if (-not $errorText -and -not [bool](Get-WhinsetStorageValueSafe $document 'Ok' $true) -and $issues.Count -gt 0) { $errorText = [string]$issues[0] }
    $storage = Get-WhinsetStorageValueSafe $document 'Storage' $null
    $rows = @()
    if ($null -ne $storage) {
        $roots = Get-WhinsetStorageValueSafe $storage 'Roots' $null
        if ($null -ne $roots) {
            foreach ($property in $roots.PSObject.Properties) { $rows += [pscustomobject]@{ Role = [string]$property.Name; PathText = [string]$property.Value } }
        }
    }
    return [pscustomobject][ordered]@{
        Ok = [bool](Get-WhinsetStorageValueSafe $document 'Ok' $false)
        ExitCode = [int](Get-WhinsetStorageValueSafe $document 'ExitCode' -1)
        Action = [string](Get-WhinsetStorageValueSafe $document 'Action' '')
        TargetPath = [string](Get-WhinsetStorageValueSafe $document 'TargetPath' '')
        TargetSource = [string](Get-WhinsetStorageValueSafe $document 'TargetSource' '')
        TargetExists = [bool](Get-WhinsetStorageValueSafe $document 'TargetExists' $false)
        SavedReadable = [bool](Get-WhinsetStorageValueSafe $document 'SavedReadable' $true)
        Layout = [string](Get-WhinsetStorageValueSafe $document 'Layout' '')
        Editable = [bool](Get-WhinsetStorageValueSafe $document 'Editable' $false)
        VolumesVerified = [bool](Get-WhinsetStorageValueSafe $document 'VolumesVerified' $false)
        Issues = $issues
        Rows = $rows
        Storage = $storage
        Document = $document
        Error = $errorText
    }
}
# ---------- recovery tab ----------
function Convert-WhinsetGuiRecoverReport {
    param([Parameter(Mandatory)][string]$Json)
    $document = ConvertFrom-WhinsetGuiJson -Text $Json
    $recovery = Get-WhinsetStorageValueSafe $document 'Recovery' $null
    $pending = @((Get-WhinsetStorageValueSafe $recovery 'PendingOperations' @()) | ForEach-Object {
        $class = [string](Get-WhinsetStorageValueSafe (Get-WhinsetStorageValueSafe $_ 'Recovery') 'Class' '')
        [pscustomobject][ordered]@{
            Name = [string](Get-WhinsetStorageValueSafe $_ 'Name' '')
            Status = [string](Get-WhinsetStorageValueSafe $_ 'Status' '')
            Privilege = [string](Get-WhinsetStorageValueSafe $_ 'Privilege' '')
            Error = [string](Get-WhinsetStorageValueSafe $_ 'Error' '')
            RecoveryClass = $class
        }
    })
    return [pscustomobject][ordered]@{
        Ok = [bool](Get-WhinsetStorageValueSafe $document 'Ok' $false)
        ExitCode = [int](Get-WhinsetStorageValueSafe $document 'ExitCode' -1)
        RunId = [string](Get-WhinsetStorageValueSafe $document 'RunId' '')
        RunDirectory = [string](Get-WhinsetStorageValueSafe $document 'RunDirectory' '')
        RebootRequired = [bool](Get-WhinsetStorageValueSafe $recovery 'RebootRequired' $false)
        SameBoot = [bool](Get-WhinsetStorageValueSafe $recovery 'SameBoot' $false)
        RetryCommand = [string](Get-WhinsetStorageValueSafe $recovery 'RetryCommand' '')
        Pending = $pending
        HasRun = -not [string]::IsNullOrWhiteSpace([string](Get-WhinsetStorageValueSafe $document 'RunId' ''))
        Error = [string](Get-WhinsetStorageValueSafe $document 'Error' '')
        Raw = $document
    }
}
function Get-WhinsetGuiRecoveryGuidance {
    param([AllowNull()][string]$Text)
    $value = [string]$Text
    if ([string]::IsNullOrWhiteSpace($value)) { return '' }
    if ($value -match '(?i)(schema|version|plan hash|no whinset run|not available|trusted|reconstruct)') {
        return 'Saved run is incompatible with this Whinset version or its plan snapshot cannot be verified. Do not force a retry: regenerate a fresh plan (Select → Review) and apply it. 历史运行与本版本不兼容或计划快照无法校验时，请勿强制重试，应重新生成计划后执行。'
    }
    return ''
}

function Read-WhinsetSelectionPreset {
    param([string]$Path, $Catalog)
    if ([IO.FileInfo]::new($Path).Length -gt 16384) { throw 'Preset too large.' }
    $text=[IO.File]::ReadAllText($Path)
    if (!$text.TrimStart().StartsWith('{')) { throw 'Expected a JSON object.' }
    $doc = ConvertFrom-Json -InputObject $text
    if ($doc -isnot [pscustomobject] -or ($doc.PSObject.Properties.Name | Sort-Object) -join ',' -cne 'Packages,SchemaVersion' -or
        $doc.SchemaVersion -is [string] -or $doc.SchemaVersion -is [bool] -or $doc.SchemaVersion -ne 1 -or
        $doc.Packages -isnot [array] -or !$doc.Packages.Count) { throw 'Expected a selection preset, version 1.' }
    $seen = @{}
    foreach ($key in $doc.Packages) {
        if ($key -isnot [string] -or $key -cnotin $Catalog.Packages.Key -or $seen[$key]) { throw 'Unknown or duplicate package key.' }
        $seen[$key]=$true
    }
    return $doc.Packages
}

function Save-WhinsetSelectionPreset {
    param([string]$Path, [string[]]$Keys)
    if (!$Keys.Count -or [IO.Path]::GetExtension($Path) -ine '.json' -or [IO.Path]::GetFileName($Path) -ieq 'settings.json') {
        throw 'Choose packages and a separate preset JSON file.'
    }
    $target = [IO.Path]::GetFullPath($Path)
    [void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($target))
    $temp = $target + '.' + [guid]::NewGuid().ToString('N')
    $data = [ordered]@{ SchemaVersion=1; Packages=$Keys } | ConvertTo-Json
    [IO.File]::WriteAllText($temp,$data,[Text.UTF8Encoding]::new($false))
    if ([IO.File]::Exists($target)) { [IO.File]::Replace($temp,$target,$target+'.bak') }
    else { [IO.File]::Move($temp,$target) }
}

function Get-WhinsetGuiProfileKeys {
    param($Catalog,[string]$Profile)
    $groups = @($Catalog.Profiles[0].$Profile.Groups)
    foreach ($p in $Catalog.Packages) {
        if (@($p.Groups | Where-Object { $_ -in $groups }).Count) { $p.Key }
    }
}

function Get-WhinsetGuiDiagnostics {
    param($Summary)
    # Strict allowlist. Never copy a free-form error, path, inventory, or command line.
    return ([ordered]@{ ExitCode=[int]$Summary.ExitCode; Counts=$Summary.Counts; RestartRequired=[bool]$Summary.RestartRequired } | ConvertTo-Json)
}
