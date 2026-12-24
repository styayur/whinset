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
            if ($null -eq $key -or -not ($key -is [string]) -or [string]::IsNullOrWhiteSpace($key) -or ($key -match '[\x00-\x1f]')) { $errors.Add("Invalid package selector: $key") }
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
