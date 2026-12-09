# Genesis preparation records are data, never an execution or elevation grant.
# Installation remains in the existing catalog/plan/worker pipeline.
function Assert-WhinsetGenesisFields {
    param([Parameter(Mandatory)]$Value,[Parameter(Mandatory)][string[]]$Allowed,[string[]]$Required=@(),[string]$Label='Object')
    if ($null -eq $Value -or $Value -isnot [Management.Automation.PSCustomObject]) { throw "$Label must be a JSON object." }
    $names=@($Value.PSObject.Properties.Name)
    foreach ($name in $names) { if ($Allowed -cnotcontains $name) { throw "Unknown or incorrectly cased $Label field: $name" } }
    foreach ($name in $Required) { if ($names -cnotcontains $name) { throw "Missing $Label field: $name" } }
}

function Read-WhinsetGenesisJson {
    param([Parameter(Mandatory)][string]$Path)
    $full=Resolve-WhinsetAbsolutePath -Path $Path
    Assert-WhinsetFoundationNoLinks -Path $full
    if (-not (Test-Path -LiteralPath $full -PathType Leaf)) { throw "Genesis data file not found: $full" }
    $item=Get-Item -LiteralPath $full -Force -ErrorAction Stop
    if ($item.Length -lt 2 -or $item.Length -gt 1MB) { throw 'Genesis data files must be nonempty and at most 1 MiB.' }
    $text=Get-Content -LiteralPath $full -Raw -Encoding UTF8 -ErrorAction Stop
    # ConvertFrom-Json can unwrap a one-item array on older hosts. Check the root
    # character before parsing so an array cannot masquerade as an object.
    if (-not $text.TrimStart().StartsWith('{')) { throw 'Genesis data must have an object at its root.' }
    return ($text | ConvertFrom-Json -ErrorAction Stop)
}

function Resolve-WhinsetGenesisPackageKeys {
    param([Parameter(Mandatory)][AllowEmptyCollection()][object[]]$Keys)
    if ($Keys.Count -eq 0) { throw 'Select at least one package.' }
    $catalog=Read-WhinsetCatalog -Path (Join-Path (Get-WhinsetRepositoryRoot) 'config/packages.json')
    $known=@($catalog.Packages.Key)+@('WUTNet')
    $seen=@{}
    foreach ($key in $Keys) {
        if ($key -isnot [string] -or $key -notmatch '^[A-Za-z0-9][A-Za-z0-9._+-]*$') { throw 'Package keys must be plain exact catalog keys.' }
        $matches=@($known | Where-Object { $_ -ieq $key })
        if ($matches.Count -ne 1) { throw "Unknown package Key: $key" }
        $canonical=[string]$matches[0]
        if ($seen.ContainsKey($canonical)) { throw "Duplicate package Key: $key" }
        $seen[$canonical]=$true
        Write-Output $canonical
    }
}

function ConvertTo-WhinsetGenesisSettings {
    param([Parameter(Mandatory)]$Value)
    Assert-WhinsetGenesisFields -Value $Value -Allowed @('SchemaVersion','Storage','Selection','ArtifactSources') -Required @('SchemaVersion','Storage','Selection') -Label 'Genesis settings'
    if ($Value.SchemaVersion -is [bool] -or $Value.SchemaVersion -is [string] -or $Value.SchemaVersion -ne 1) { throw 'Genesis settings require numeric SchemaVersion 1.' }
    $layout=Get-WhinsetStorageLayout -Storage $Value.Storage
    if (-not $layout.Enabled) { throw 'Genesis settings must declare storage. Missing D: never falls back to C:.' }
    Assert-WhinsetGenesisFields -Value $Value.Selection -Allowed @('Packages','PythonVersion','ConfigureEnvironment','SkipCondaInit') -Required @('Packages','PythonVersion','ConfigureEnvironment','SkipCondaInit') -Label 'Selection'
    if ($Value.Selection.Packages -isnot [array]) { throw 'Selection.Packages must be an array.' }
    $keys=@(Resolve-WhinsetGenesisPackageKeys -Keys $Value.Selection.Packages)
    if ($Value.Selection.PythonVersion -isnot [string] -or $Value.Selection.PythonVersion -notmatch '^3\.[0-9]+(?:\.[0-9]+)?$') { throw 'Selection.PythonVersion must be a stable Python 3 version string.' }
    foreach ($name in @('ConfigureEnvironment','SkipCondaInit')) { if ($Value.Selection.$name -isnot [bool]) { throw "Selection.$name must be a JSON boolean." } }
    $sources=@()
    if ($Value.PSObject.Properties['ArtifactSources']) {
        if ($Value.ArtifactSources -isnot [array]) { throw 'ArtifactSources must be an array.' }
        foreach ($source in $Value.ArtifactSources) {
            Assert-WhinsetGenesisFields -Value $source -Allowed @('Path','RequiredForDailyUse') -Required @('Path','RequiredForDailyUse') -Label 'ArtifactSource'
            if ($source.Path -isnot [string] -or $source.Path -notmatch '^[A-Za-z]:\\[^\x00-\x1f"<>|?*]+$' -or $source.Path -match '(^|\\)\.\.?($|\\)' -or $source.Path.Substring(2).Contains(':')) { throw 'ArtifactSource.Path must be an explicit local directory without traversal.' }
            if ($source.RequiredForDailyUse -isnot [bool] -or $source.RequiredForDailyUse) { throw 'ArtifactSources cannot be daily runtime dependencies.' }
            $sources += [pscustomobject][ordered]@{ Path=[string]$source.Path; RequiredForDailyUse=$false }
        }
    }
    return [pscustomobject][ordered]@{
        SchemaVersion=1
        Storage=(ConvertTo-WhinsetStorageRequest -Storage $layout)
        Selection=[pscustomobject][ordered]@{ Packages=[string[]]$keys; PythonVersion=[string]$Value.Selection.PythonVersion; ConfigureEnvironment=[bool]$Value.Selection.ConfigureEnvironment; SkipCondaInit=[bool]$Value.Selection.SkipCondaInit }
        ArtifactSources=@($sources)
    }
}

function Read-WhinsetGenesisSettings {
    param([string]$Path='')
    if (-not $Path) { $Path=Join-Path (Get-WhinsetRepositoryRoot) 'config/genesis.json' }
    return (ConvertTo-WhinsetGenesisSettings -Value (Read-WhinsetGenesisJson -Path $Path))
}

function Get-WhinsetGenesisEnvironment {
    $windows=([Environment]::OSVersion.Platform -eq 'Win32NT')
    $phase='Unsupported'; $realUser=$false; $sid=''; $setupKnown=$false; $systemVolumeKnown=$false
    if ($windows) {
        try {
            $identity=Get-WhinsetMachineIdentity
            $sid=[string]$identity.UserSid
            $miniNt=Test-Path -LiteralPath 'HKLM:\SYSTEM\CurrentControlSet\Control\MiniNT'
            if ($miniNt) { $phase='WinPE'; $setupKnown=$true }
            else {
                $setup=Get-ItemProperty -LiteralPath 'HKLM:\SYSTEM\Setup' -ErrorAction Stop
                $inSetup=($setup.PSObject.Properties['SystemSetupInProgress'] -and [int]$setup.SystemSetupInProgress -ne 0)
                $inOobe=($setup.PSObject.Properties['OOBEInProgress'] -and [int]$setup.OOBEInProgress -ne 0)
                $setupKnown=$true
                $systemVolumeKnown=($env:SystemDrive -match '^[A-Za-z]:$')
                $serviceIdentity=($sid -in @('S-1-5-18','S-1-5-19','S-1-5-20') -or $sid -notmatch '^S-1-(?:5-21|12-1)-' -or $env:USERNAME -ieq 'defaultuser0' -or $env:USERPROFILE -match '(?i)\\(systemprofile|LocalService|NetworkService|defaultuser0)$')
                if ($inSetup -or $inOobe -or $env:USERNAME -ieq 'defaultuser0') { $phase='OOBE' }
                elseif ($serviceIdentity -or -not [Environment]::UserInteractive) { $phase='Service' }
                else { $phase='Desktop'; $realUser=$true }
            }
        } catch { $phase='UnknownWindows'; $realUser=$false }
    }
    $network=$false
    try { $network=[Net.NetworkInformation.NetworkInterface]::GetIsNetworkAvailable() } catch { }
    $storageCommands=$true
    foreach ($name in @('Get-Volume','Get-Partition','Get-Disk')) { if (-not (Get-Command -Name $name -ErrorAction SilentlyContinue)) { $storageCommands=$false } }
    return [pscustomobject][ordered]@{
        Phase=$phase; IsWindows=$windows; Is64BitProcess=[Environment]::Is64BitProcess; IsRealUser=$realUser
        UserSid=$(if ($realUser) { $sid } else { '' }); SetupStateKnown=$setupKnown; SystemVolumeKnown=$systemVolumeKnown
        Capabilities=[pscustomobject][ordered]@{
            PowerShellVersion=$PSVersionTable.PSVersion.ToString(); StorageInspection=$storageCommands
            HashVerification=$true; HttpsDownload=[bool](Get-Command -Name Invoke-WebRequest -ErrorAction SilentlyContinue)
            WingetPresent=[bool](Get-Command -Name winget.exe -CommandType Application -ErrorAction SilentlyContinue)
            NetworkInterfaceAvailable=$network
        }
        Notes=@('NetworkInterfaceAvailable is only local interface state; Internet/campus authentication is not established.', 'WinPE without a confirmed future Windows volume is inspection-only.', 'Preparation never runs installers or imports the future user identity.')
    }
}

function Get-WhinsetGenesisBoundStorage {
    param([Parameter(Mandatory)]$Settings)
    $storage=Get-WhinsetStorageLayout -Storage $Settings.Storage
    if (@($storage.Bindings).Count -gt 0) { Assert-WhinsetStorageBindings -Storage $storage }
    else { $storage.Bindings=@(Get-WhinsetStorageBindings -Storage $storage) }
    Assert-WhinsetStorageBindings -Storage $storage
    return $storage
}

function Get-WhinsetGenesisPreparationLocation {
    param([Parameter(Mandatory)]$Storage,[Parameter(Mandatory)][ValidateSet('Desktop','OOBE')][string]$Phase,[Parameter(Mandatory)][ValidatePattern('^[a-f0-9]{32}$')][string]$RunId)
    if ($Phase -eq 'Desktop') { return [pscustomobject]@{Root=[string]$Storage.Artifacts; Directory=([string]$Storage.Artifacts + '\genesis-' + $RunId); PreDesktop=$false} }
    # The future account does not yet own its private Artifacts/State paths.
    # Keep preparation data in a separate container on the bound internal
    # artifact volume, without creating Apps/Data/Cache/Artifacts ancestors.
    $root=([string]$Storage.Artifacts).Substring(0,2) + '\Whinset-Prepare'
    foreach ($role in @('Apps','Runtime','Tools','Data','Cache','Temp','Projects','State','Artifacts','Cli')) {
        if ((Test-WhinsetStorageContains -Path $root -Root ([string]$Storage.$role) -AllowEqual) -or (Test-WhinsetStorageContains -Path ([string]$Storage.$role) -Root $root -AllowEqual)) { throw "The separate OOBE preparation container overlaps the $role role. Use desktop preparation instead." }
    }
    foreach ($protected in @($Storage.Policy.ProtectedPaths)) {
        if ((Test-WhinsetStorageContains -Path $root -Root $protected -AllowEqual) -or (Test-WhinsetStorageContains -Path $protected -Root $root -AllowEqual)) { throw 'The OOBE preparation container overlaps protected content. No existing directory was adopted.' }
    }
    return [pscustomobject]@{Root=$root;Directory=($root + '\genesis-' + $RunId);PreDesktop=$true}
}

function Assert-WhinsetGenesisPreparationDirectory {
    param([Parameter(Mandatory)][string]$Path)
    Assert-WhinsetFoundationNoLinks -Path $Path
    if (-not (Test-Path -LiteralPath $Path -PathType Container)) { throw 'Preparation directory is unavailable.' }
    # Use normal filesystem access. Materials are checked by their pinned bytes;
    # existing shared-container ownership or inheritance is not a policy gate.
    [void](Get-Item -LiteralPath $Path -Force -ErrorAction Stop)
}

function Initialize-WhinsetGenesisStagingDirectory {
    param([Parameter(Mandatory)][string]$Path,[Parameter(Mandatory)]$Storage,[ValidateSet('Desktop','OOBE')][string]$Phase='Desktop')
    [void](Assert-WhinsetStoragePath -Path $Path)
    if (Test-Path -LiteralPath $Path) { throw 'A preparation run always requires a new staging directory; existing content is preserved.' }
    if ($Phase -eq 'Desktop') {
        [void](Get-WhinsetManagedBoundary -Path $Path -Storage $Storage -Role Artifacts)
        Initialize-WhinsetOwnedStorageDirectory -Path $Path -Storage $Storage -Role Artifacts
        return
    }
    $container=([string]$Storage.Artifacts).Substring(0,2) + '\Whinset-Prepare'
    if ($Path -notmatch ('^' + [regex]::Escape($container) + '\\genesis-[a-f0-9]{32}$')) { throw 'Unexpected OOBE preparation destination.' }
    if (-not (Test-Path -LiteralPath $container)) { [void](New-Item -ItemType Directory -Path $container -ErrorAction Stop) }
    Assert-WhinsetGenesisPreparationDirectory -Path $container
    [void](New-Item -ItemType Directory -Path $Path -ErrorAction Stop)
    Assert-WhinsetGenesisPreparationDirectory -Path $Path
}

function Save-WhinsetGenesisStagedArtifact {
    param([Parameter(Mandatory)]$Artifact,[Parameter(Mandatory)][string]$Directory,[string]$SourceDirectory='',[switch]$Offline)
    if (-not $SourceDirectory) { return (Save-WhinsetFoundationArtifact -Artifact $Artifact -Directory $Directory -Offline:$Offline) }
    $source=Join-Path (Resolve-WhinsetAbsolutePath -Path $SourceDirectory) ([string]$Artifact.FileName)
    $target=Join-Path $Directory ([string]$Artifact.FileName)
    Assert-WhinsetFoundationNoLinks -Path $source
    Assert-WhinsetFoundationNoLinks -Path $target
    if (-not (Test-WhinsetFoundationArtifact -Path $source -Artifact $Artifact)) { throw 'Selected offline source is missing or does not match the pinned size and SHA-256.' }
    if (Test-Path -LiteralPath $target) {
        if (-not (Test-WhinsetFoundationArtifact -Path $target -Artifact $Artifact)) { throw 'Existing staging content failed verification and was preserved.' }
        return $target
    }
    $partial=Join-Path $Directory ('.genesis-copy-' + [guid]::NewGuid().ToString('N') + '.partial')
    try {
        [IO.File]::Copy($source,$partial,$false)
        if (-not (Test-WhinsetFoundationArtifact -Path $partial -Artifact $Artifact)) { throw 'Copied offline material failed verification; no completed artifact was published.' }
        Assert-WhinsetFoundationNoLinks -Path $target
        [IO.File]::Move($partial,$target)
        return $target
    } finally { if (Test-Path -LiteralPath $partial -PathType Leaf) { Remove-Item -LiteralPath $partial -Force -ErrorAction SilentlyContinue } }
}

function New-WhinsetGenesisHandoff {
    param([Parameter(Mandatory)]$Settings,[Parameter(Mandatory)]$Storage,[Parameter(Mandatory)]$Environment,[Parameter(Mandatory)][AllowEmptyCollection()][object[]]$Artifacts)
    return [pscustomobject][ordered]@{
        SchemaVersion=1; Kind='WhinsetGenesisHandoff'; WhinsetVersion=$script:WhinsetVersion
        PreparedAt=[DateTimeOffset]::UtcNow.ToString('o'); PreparedPhase=[string]$Environment.Phase
        Status=$(if (@($Artifacts | Where-Object Status -ne 'HashVerified').Count -gt 0) { 'NeedsAttention' } else { 'AwaitingDesktop' })
        Settings=[pscustomobject][ordered]@{ SchemaVersion=1; Storage=(ConvertTo-WhinsetStorageRequest -Storage $Storage); Selection=$Settings.Selection; ArtifactSources=@() }
        Artifacts=@($Artifacts)
    }
}

function Read-WhinsetGenesisHandoff {
    param([Parameter(Mandatory)][string]$Path)
    $handoff=Read-WhinsetGenesisJson -Path $Path
    $fields=@('SchemaVersion','Kind','WhinsetVersion','PreparedAt','PreparedPhase','Status','Settings','Artifacts')
    Assert-WhinsetGenesisFields -Value $handoff -Allowed $fields -Required $fields -Label 'Handoff'
    if ($handoff.SchemaVersion -is [bool] -or $handoff.SchemaVersion -is [string] -or $handoff.SchemaVersion -ne 1 -or $handoff.Kind -cne 'WhinsetGenesisHandoff' -or $handoff.WhinsetVersion -cne $script:WhinsetVersion) { throw 'This handoff cannot be replayed by the current version. Keep it as history and generate a fresh plan.' }
    if ($handoff.PreparedPhase -cnotin @('OOBE','Desktop') -or $handoff.Status -cnotin @('AwaitingDesktop','NeedsAttention')) { throw 'Unsupported handoff phase or status.' }
    $date=[DateTimeOffset]::MinValue
    if (-not [DateTimeOffset]::TryParse([string]$handoff.PreparedAt,[ref]$date)) { throw 'Handoff PreparedAt must be a valid timestamp.' }
    $settings=ConvertTo-WhinsetGenesisSettings -Value $handoff.Settings
    $layout=Get-WhinsetStorageLayout -Storage $settings.Storage
    if (@($layout.Bindings).Count -eq 0) { throw 'Handoff has no original volume identity; review the settings and create a fresh plan.' }
    if ($handoff.Artifacts -isnot [array] -or $handoff.Artifacts.Count -eq 0 -or $handoff.Artifacts.Count -gt 4) { throw 'Handoff must contain one to four exact pinned artifact records.' }
    $spec=Get-WhinsetFoundationSpec
    $seen=@{}
    foreach ($record in $handoff.Artifacts) {
        $recordFields=@('Key','Version','FileName','Sha256','Size','Status')
        Assert-WhinsetGenesisFields -Value $record -Allowed $recordFields -Required $recordFields -Label 'Handoff artifact'
        $matches=@($spec.Artifacts | Where-Object { $_.Key -ceq $record.Key })
        if ($matches.Count -ne 1 -or $seen.ContainsKey([string]$record.Key)) { throw 'Handoff artifact key is unknown or duplicated.' }
        $seen[[string]$record.Key]=$true
        $pin=$matches[0]
        foreach ($name in @('Version','FileName','Sha256')) { if ($record.$name -isnot [string] -or $record.$name -cne $pin.$name) { throw "Handoff $name does not match the installed fixed manifest." } }
        if ($record.Size -is [string] -or $record.Size -is [bool] -or $record.Size -ne $pin.Size -or $record.Status -cnotin @('HashVerified','Failed')) { throw 'Handoff artifact size/status is invalid.' }
    }
    $handoff.Settings=$settings
    return $handoff
}

function Test-WhinsetGenesisBindingIdentity {
    param([Parameter(Mandatory)]$Original,[Parameter(Mandatory)]$Current)
    foreach ($field in @('VolumeUniqueId','DiskUniqueId','PartitionGuid','PartitionOffset','FileSystem','BusType')) {
        $a=[string](Get-WhinsetStorageValue -Object $Original -Name $field -Default '')
        $b=[string](Get-WhinsetStorageValue -Object $Current -Name $field -Default '')
        if ($a -ine $b) { return $false }
        if ($field -in @('VolumeUniqueId','DiskUniqueId','PartitionOffset','FileSystem','BusType') -and -not $a) { return $false }
    }
    return $true
}

function Get-WhinsetGenesisResume {
    param([Parameter(Mandatory)][string]$HandoffPath,[AllowNull()]$Settings=$null)
    $environment=Get-WhinsetGenesisEnvironment
    if (-not $environment.IsRealUser -or $environment.Phase -ne 'Desktop') { throw 'Complete Windows setup and resume in the intended real desktop account. No preparation identity or authorization is inherited.' }
    $handoff=Read-WhinsetGenesisHandoff -Path $HandoffPath
    if ($null -eq $Settings) { $Settings=$handoff.Settings }
    $settings=ConvertTo-WhinsetGenesisSettings -Value $Settings
    $original=Get-WhinsetStorageLayout -Storage $handoff.Settings.Storage
    $current=Get-WhinsetStorageLayout -Storage $settings.Storage
    # An explicit new settings file may describe the same volumes under new
    # letters. Compare full volume evidence; never repair old plan hashes.
    $current.Bindings=@(Get-WhinsetStorageBindings -Storage $current)
    Assert-WhinsetStorageBindings -Storage $current
    $rebound=$false
    foreach ($role in @('Apps','Runtime','Tools','Data','Cache','Temp','Projects','State','Artifacts','Cli')) {
        $oldPath=[string]$original.$role; $newPath=[string]$current.$role
        $old=@($original.Bindings | Where-Object DriveLetter -eq $oldPath.Substring(0,1))
        $now=@($current.Bindings | Where-Object DriveLetter -eq $newPath.Substring(0,1))
        if ($old.Count -ne 1 -or $now.Count -ne 1 -or -not (Test-WhinsetGenesisBindingIdentity -Original $old[0] -Current $now[0])) { throw "Original volume for $role does not match the current selection. No writes or C: fallback occurred." }
        if ($oldPath.Substring(2) -ine $newPath.Substring(2)) { throw "The $role relative path changed. Prepare a new plan explicitly instead of treating this as resume." }
        if ($oldPath -ine $newPath) { $rebound=$true }
    }
    $directory=Split-Path (Resolve-WhinsetAbsolutePath -Path $HandoffPath) -Parent
    $results=@(); $valid=$true; $spec=Get-WhinsetFoundationSpec
    foreach ($record in $handoff.Artifacts) {
        $pin=@($spec.Artifacts | Where-Object Key -eq $record.Key)[0]
        $path=Join-Path $directory $pin.FileName
        Assert-WhinsetFoundationNoLinks -Path $path
        $verified=Test-WhinsetFoundationArtifact -Path $path -Artifact $pin
        if (-not $verified) { $valid=$false }
        $results += [pscustomobject][ordered]@{Key=$pin.Key; Status=$(if($verified){'HashVerified'}else{'MissingOrChanged'}); Path=$path}
    }
    $settings.Storage=ConvertTo-WhinsetStorageRequest -Storage $current
    return [pscustomobject][ordered]@{
        Version=$script:WhinsetVersion; Command='resume'; Ok=$valid; ExitCode=$(if($valid){0}else{2})
        Status=$(if($valid){'ReadyForReview'}else{'NeedsAttention'}); Environment=$environment
        Settings=$settings; Storage=$current; ArtifactDirectory=$directory; PreparationDirectory=$directory; Results=$results; Checks=@(); DriveLettersChanged=$rebound
        Notes=@('The handoff is data only. Its files were checked against the current fixed manifest.', 'The current desktop account must review a newly generated plan before any installation.', 'No old UAC authorization, task, command or run state was imported.')
    }
}

function Invoke-WhinsetGenesis {
    param([Parameter(Mandatory)][ValidateSet('inspect','prepare','resume')][string]$Verb,[string]$SettingsPath='',[string]$HandoffPath='',[string]$ArtifactDirectory='',[string[]]$Package=@(),[switch]$Offline,[switch]$AcceptAgreements,[AllowNull()]$Storage=$null)
    if ($Verb -eq 'resume') {
        if (-not $HandoffPath) { throw 'genesis resume requires -HandoffPath. After setup, use the same Start-Whinset.cmd and select resume.' }
        $resumeSettings=$null
        if ($SettingsPath) { $resumeSettings=Read-WhinsetGenesisSettings -Path $SettingsPath }
        if ($null -ne $Storage) { throw 'Resume accepts a complete reviewed settings file, not an isolated replacement Storage object.' }
        return (Get-WhinsetGenesisResume -HandoffPath $HandoffPath -Settings $resumeSettings)
    }
    if ($HandoffPath) { throw '-HandoffPath is only used by genesis resume.' }
    $settings=Read-WhinsetGenesisSettings -Path $SettingsPath
    if ($null -ne $Storage) { $settings.Storage=ConvertTo-WhinsetStorageRequest -Storage (Get-WhinsetStorageLayout -Storage $Storage) }
    $layout=Get-WhinsetStorageLayout -Storage $settings.Storage
    $environment=Get-WhinsetGenesisEnvironment
    $report=[ordered]@{Version=$script:WhinsetVersion;Command=$Verb;Ok=$true;ExitCode=0;Environment=$environment;Settings=$settings;Storage=$layout;Status='Inspected';Results=@();Checks=@();HandoffPath='';ArtifactDirectory='';PreparationDirectory='';Notes=@('Shared apps/cache/work parents and existing user/driver folders are not taken over.', 'WinPE is capability inspection only in this release. OOBE and desktop can stage verified materials.', 'Prepared assets do not establish campus authentication, proxy configuration or password-vault login.')}
    if ($Verb -eq 'inspect') {
        if ($environment.IsWindows -and $environment.Capabilities.StorageInspection) {
            try { $layout=Get-WhinsetGenesisBoundStorage -Settings $settings; $report.Storage=$layout; $report.Checks+= [pscustomobject]@{Name='Storage volumes';Status='Verified';Detail='Current volume identities match the declared storage.'} }
            catch { $report.Ok=$false; $report.ExitCode=5; $report.Checks+= [pscustomobject]@{Name='Storage volumes';Status='Blocked';Detail=$_.Exception.Message} }
            if (Get-Command -Name Get-WhinsetExistingTools -ErrorAction SilentlyContinue) { $report.Results=@(Get-WhinsetExistingTools -Storage $layout) }
            $driveRoot=$layout.Apps.Substring(0,2) + '\'
            $driverPath=$driveRoot + 'driver'; $userPath=$driveRoot + 'user'
            foreach ($protected in @($layout.Policy.ProtectedPaths)) {
                if (($protected -split '\\')[-1] -ieq 'driver') { $driverPath=$protected }
                if (($protected -split '\\')[-1] -ieq 'user') { $userPath=$protected }
            }
            if (Get-Command -Name Get-WhinsetDriverArchiveIndex -ErrorAction SilentlyContinue) { $report['DriverArchive']=Get-WhinsetDriverArchiveIndex -Path $driverPath }
            if (Get-Command -Name Get-WhinsetUserFolderMap -ErrorAction SilentlyContinue) { $report['UserFolders']=Get-WhinsetUserFolderMap -ExpectedRoot $userPath }
        } else { $report.Checks+= [pscustomobject]@{Name='Storage volumes';Status='NotChecked';Detail='Native Windows volume inspection is unavailable.'} }
        return [pscustomobject]$report
    }
    if ($environment.Phase -in @('WinPE','Unsupported','UnknownWindows','Service') -or -not $environment.SystemVolumeKnown -or -not $environment.Is64BitProcess -or -not $environment.Capabilities.StorageInspection) {
        $report.Ok=$false; $report.ExitCode=5; $report.Status='AwaitingDesktop'
        $report.Notes+='No target write or download was started. Finish Windows setup and run Start-Whinset.cmd in the real desktop account.'
        return [pscustomobject]$report
    }
    $keys=@(Resolve-WhinsetFoundationKeys -Profile Custom -Package $Package)
    if ($keys.Count -eq 0) { $keys=@('WUTNet') }
    $layout=Get-WhinsetGenesisBoundStorage -Settings $settings
    $report.Storage=$layout
    $spec=Get-WhinsetFoundationSpec
    if ($ArtifactDirectory) { Assert-WhinsetFoundationNoLinks -Path (Resolve-WhinsetAbsolutePath -Path $ArtifactDirectory); if (-not (Test-Path -LiteralPath $ArtifactDirectory -PathType Container)) { throw 'The selected offline material source is unavailable.' } }
    $location=Get-WhinsetGenesisPreparationLocation -Storage $layout -Phase $environment.Phase -RunId ([guid]::NewGuid().ToString('N'))
    $runDirectory=[string]$location.Directory
    Initialize-WhinsetGenesisStagingDirectory -Path $runDirectory -Storage $layout -Phase $environment.Phase
    $report.PreparationDirectory=$runDirectory
    if ($location.PreDesktop) { $report.Notes+='OOBE materials use the separate Whinset-Prepare container on the bound internal volume. Future-user Apps/Data/Cache/Artifacts paths were not initialized. This SYSTEM-owned source is not automatically deleted or used as a daily runtime location.' }
    $records=@()
    foreach ($key in $keys) {
        $artifact=@($spec.Artifacts | Where-Object Key -eq $key)[0]
        $status='Failed'
        try {
            Assert-WhinsetStorageBindings -Storage $layout
            $path=Save-WhinsetGenesisStagedArtifact -Artifact $artifact -Directory $runDirectory -SourceDirectory $ArtifactDirectory -Offline:$Offline
            $status='HashVerified'
            $report.Results += [pscustomobject][ordered]@{Key=$key;Status=$status;Detail=$path}
        } catch { $report.Ok=$false; $report.ExitCode=1; $report.Results += [pscustomobject][ordered]@{Key=$key;Status='Failed';Detail=$_.Exception.Message} }
        $records += [pscustomobject][ordered]@{Key=$artifact.Key;Version=$artifact.Version;FileName=$artifact.FileName;Sha256=$artifact.Sha256;Size=$artifact.Size;Status=$status}
    }
    $handoff=New-WhinsetGenesisHandoff -Settings $settings -Storage $layout -Environment $environment -Artifacts $records
    $handoffPath=Join-Path $runDirectory 'handoff.json'
    Assert-WhinsetStorageBindings -Storage $layout
    Assert-WhinsetFoundationNoLinks -Path $handoffPath
    Write-WhinsetJsonFileAtomically -Path $handoffPath -Value $handoff -Depth 40
    $report.Status=$handoff.Status; $report.HandoffPath=$handoffPath; $report.ArtifactDirectory=$runDirectory
    $report.Notes+='Keep this handoff path. Desktop resume rechecks every asset and creates a fresh user-bound plan. Nothing has been installed.'
    return [pscustomobject]$report
}

function Write-WhinsetGenesisHuman {
    param([Parameter(Mandatory)]$Report)
    Write-Output ('Whinset Genesis: ' + $Report.Status)
    Write-Output ('Environment: ' + $Report.Environment.Phase)
    foreach ($role in @('Apps','Runtime','Tools','Data','Cache','Temp','Projects','State','Artifacts','Cli')) { Write-Output ('  {0}: {1}' -f $role,$Report.Storage.$role) }
    foreach ($check in @($Report.Checks)) { Write-Output ('  [{0}] {1}: {2}' -f $check.Status,$check.Name,$check.Detail) }
    foreach ($result in @($Report.Results)) { Write-Output ($result | ConvertTo-Json -Compress -Depth 12) }
    if ($Report.PSObject.Properties['DriverArchive']) { Write-Output ('Driver archive: {0}; {1} files. EXE installers do not establish WinPE-loadable driver availability.' -f $Report.DriverArchive.Status,@($Report.DriverArchive.Files).Count) }
    if ($Report.PSObject.Properties['UserFolders']) { Write-Output ('User folder mappings: ' + $Report.UserFolders.Status); foreach($folder in @($Report.UserFolders.Folders)){ Write-Output ('  {0}: {1}' -f $folder.Name,$folder.Path) } }
    if ($Report.PSObject.Properties['PreparationDirectory'] -and $Report.PreparationDirectory) { Write-Output ('Preparation directory: ' + $Report.PreparationDirectory) }
    if ($Report.PSObject.Properties['HandoffPath'] -and $Report.HandoffPath) { Write-Output ('Handoff: ' + $Report.HandoffPath) }
    foreach ($note in @($Report.Notes)) { Write-Output ('  ' + $note) }
}
