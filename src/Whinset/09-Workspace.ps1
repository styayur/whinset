# Pure-data workspace blueprints. A document is never an execution grant.
function Test-WhinsetBlueprint {
    param([Parameter(Mandatory)]$Blueprint)
    $fields=@('SchemaVersion','Directories')
    Assert-WhinsetGenesisFields $Blueprint $fields $fields 'blueprint'
    if ($Blueprint.SchemaVersion -isnot [int] -and $Blueprint.SchemaVersion -isnot [long] -or $Blueprint.SchemaVersion -ne 1 -or
        $Blueprint.Directories -isnot [array] -or $Blueprint.Directories.Count -notin (1..128)) { throw 'Expected workspace schema 1 and 1-128 directories.' }
    $seen=@{}
    foreach ($row in $Blueprint.Directories) {
        $fields=@('Role','Path','VolumeId','Optional','Enabled')
        Assert-WhinsetGenesisFields $row $fields $fields 'directory'
        if ($row.Role -isnot [string] -or $row.Role -cnotin @('Workspace','Personal','Library','Archive','Backup','Scratch') -or
            $row.VolumeId -isnot [string] -or $row.VolumeId -cnotmatch '\A[a-f0-9]{64}\z' -or
            $row.Enabled -isnot [bool] -or $row.Optional -isnot [bool] -or $row.Path -isnot [string] -or
            !$row.Path -or $row.Path.Length -gt 240 -or $row.Path -cne (Resolve-WhinsetDataRoot $row.Path)) { throw 'Invalid role, target, volume identity or flag.' }
        foreach ($part in $row.Path.Substring(3).Split('\')) {
            if ($part.Trim() -cne $part -or $part -match '[~\x00-\x1f\u202a-\u202e\u2066-\u2069]' -or
                $part -match '^(?:conin\$|conout\$|con|aux|prn|nul|clock\$|(?:com|lpt)[0-9¹²³]) *(?:\.|$)' -or
                $part -in @('Windows','Windows.old','Program Files','Program Files (x86)','ProgramData','System Volume Information',
                    '$Recycle.Bin','Recovery','Boot','EFI','Users','Documents and Settings','WindowsApps','WpSystem','MSOCache','Config.Msi')) {
                throw 'Invalid, reserved or protected path component.'
            }
        }
        if ($seen[$row.Path]) { throw 'Duplicate directory path.' }
        $seen[$row.Path]=$true
    }
    foreach ($row in $Blueprint.Directories) {
        if (!$row.Enabled) { continue }
        $parent=Get-WhinsetStorageParent $row.Path
        while ($parent.Length -gt 3) {
            if ($seen[$parent] -and !($Blueprint.Directories | Where-Object Path -eq $parent).Enabled) { throw 'Excluded parent has an enabled child.' }
            $parent=Get-WhinsetStorageParent $parent
        }
    }
}

function New-WhinsetWorkspaceTemplate {
    param([string]$Drive,[string]$Role)
    if ($Drive -notmatch '\A[A-Za-z]:?\\?\z') { throw 'Specify one drive letter.' }
    $volume=Get-WhinsetWorkspaceVolume $Drive.Substring(0,1).ToUpperInvariant()
    $template=Read-WhinsetJsonFile (Join-Path (Get-WhinsetRepositoryRoot) 'config/workspace-layout.json')
    if ($Role -cnotin $template.PSObject.Properties.Name) { throw 'Choose Workspace, Personal, Library, Archive, Backup or Scratch.' }
    $rows=foreach ($relative in $template.$Role) {
        [pscustomobject][ordered]@{Role=$Role; Path=$volume.Drive+$relative; VolumeId=$volume.VolumeId; Optional=($Role -in @('Archive','Backup','Library')); Enabled=$true}
    }
    [pscustomobject]@{SchemaVersion=1; Directories=@($rows)}
}

function Get-WhinsetWorkspaceStep {
    param($Row,$Volumes,[string[]]$Protected,[switch]$Create)
    if (!$Row.Enabled) { return 'Excluded' }
    foreach ($path in $Protected) {
        if ((Test-WhinsetStorageContains $Row.Path $path -AllowEqual) -or (Test-WhinsetStorageContains $path $Row.Path -AllowEqual)) { return 'Protected' }
    }
    $letter=$Row.Path.Substring(0,1)
    if (!$Volumes.ContainsKey($letter)) {
        try { $Volumes[$letter]=Get-WhinsetWorkspaceVolume $letter }
        catch { $Volumes[$letter]=$null }
    }
    $disk=$Volumes[$letter]
    if (!$disk) { return 'Unavailable' }
    if ($Row.VolumeId -cne $disk.VolumeId) { return 'VolumeChanged' }
    if ($disk.Removable -and (!$Row.Optional -or $Row.Role -notin @('Archive','Backup','Library'))) { return 'UnsupportedMedia' }
    try {
        if ([Whinset.WorkspaceDirectories]::Volume($disk.Drive) -ine $disk.Mount) { return 'VolumeChanged' }
        return [Whinset.WorkspaceDirectories]::Walk($disk.Mount,$Row.Path.Substring(3),$Create.IsPresent)
    } catch { return 'AccessFailed' }
}

function Get-WhinsetWorkspacePlan {
    param($Blueprint,[string[]]$Protected)
    $volumes=@{}
    $steps=foreach ($row in $Blueprint.Directories) {
        $state=Get-WhinsetWorkspaceStep $row $volumes $Protected
        $blocked=$state -notin @('Exists','Create','Excluded') -and !($state -eq 'Unavailable' -and $row.Optional)
        [pscustomobject][ordered]@{Role=$row.Role;Path=$row.Path;Status=$state;Blocked=$blocked}
    }
    $identity=[ordered]@{Version=$script:WhinsetVersion;Blueprint=$Blueprint;Steps=@($steps)}
    $hash=Get-WhinsetHashText (Get-WhinsetCanonicalJson $identity)
    Write-WhinsetEvent -Name 'plan.generated' -Data @{PlanHash=$hash;OperationCount=@($steps).Count}
    [pscustomobject]@{ReviewHash=$hash; Items=@($steps); Blocked=(@($steps | Where-Object Blocked).Count -gt 0)}
}

function Invoke-WhinsetDirectoryPlan {
    param($Blueprint,$Plan,[string[]]$Protected)
    # Re-probe each volume before the first write, and check the mount for every step.
    $live=@{}
    for ($i=0; $i -lt $Plan.Items.Count; $i++) {
        $step=$Plan.Items[$i]
        $row=$Blueprint.Directories[$i]
        if ($step.Status -notin @('Create','Exists')) { continue }
        $status=Get-WhinsetWorkspaceStep $row $live $Protected -Create:($step.Status -eq 'Create')
        if ($status -eq 'Create') { $status='Changed' }
        $step.Status=$status
        $step.Blocked=$status -notin @('Exists','Created')
    }
}

function Write-WhinsetWorkspaceJson {
    param([string]$Path,$Value)
    $full=Resolve-WhinsetAbsolutePath $Path
    $parent=[IO.Path]::GetDirectoryName($full)
    if ([IO.Path]::GetExtension($full) -ine '.json' -or $full -notmatch '^[A-Za-z]:\\[^:]+$' -or
        ![IO.Directory]::Exists($parent) -or [IO.File]::Exists($full)) { throw 'Choose a new local .json file in an existing directory.' }
    Assert-WhinsetFoundationNoLinks $full
    $tmp=$full+'.'+[guid]::NewGuid().ToString('N')
    Write-WhinsetTextFile -Path $tmp -Text (ConvertTo-WhinsetJson -Value $Value -Depth 20)
    # Move is atomic on the same volume and refuses an existing destination.
    [IO.File]::Move($tmp,$full)
}

function Protect-WhinsetSnapshotPath {
    param([string]$Path)
    if (!$Path -or $Path -notmatch '^[A-Za-z]:\\' -or
        $Path -match '(?i)(?:credential|password|secret|token|private.?key|licen[cs]e.?key|api.?key|[a-z0-9_-]{32,}|(?:[a-z0-9]{5}-){4}[a-z0-9]{5})') { return $null }
    return ($Path -replace '(?i)^([a-z]:\\Users\\)[^\\]+','$1<user>')
}

function Get-WhinsetObservedRuntime {
    # Read metadata from identity-matched local files only. Do not start programs from PATH.
    foreach ($entry in @(
        @('Python','python.exe','Python'),@('Node','node.exe','Node.js'),
        @('Java','java.exe','OpenJDK|Java'),@('PowerShell','pwsh.exe','PowerShell')
    )) {
        $path=$null; $version=$null
        try {
            $candidate=Get-Command $entry[1] -CommandType Application -ErrorAction Stop | Select-Object -First 1
            if (Test-WhinsetDiscoveryPath $candidate.Source) {
                $meta=[Diagnostics.FileVersionInfo]::GetVersionInfo($candidate.Source)
                if ($meta.ProductName -match $entry[2] -and $meta.ProductVersion -match '\A[vV]?(\d+(?:\.\d+){1,5})(?:[+ -].*)?\z') {
                    $version=$Matches[1]
                    $path=Protect-WhinsetSnapshotPath $candidate.Source
                }
            }
        } catch { $version=$null }
        [pscustomobject]@{Name=$entry[0];Version=$version;Location=$path}
    }
}

function Get-WhinsetWorkspaceSnapshot {
    param($Settings,$Blueprint)
    $layout=Get-WhinsetStorageLayout -Storage $Settings.Storage
    $catalog=Read-WhinsetCatalog (Join-Path (Get-WhinsetRepositoryRoot) 'config/packages.json')
    $tools=foreach ($package in $catalog.Packages) {
        $status='Unknown'; $location=$null; $version=$null
        try {
            $probe=Test-WhinsetPackageInstalled -Package $package
            $actual=Get-WhinsetPackageDiscovery -Package $package -Storage $layout -Probe $probe
            $status=$actual.Status
            if ($status -eq 'Installed' -and $actual.Path) {
                $location=Protect-WhinsetSnapshotPath $actual.Path
                if ($actual.Version -match '\A[vV]?(\d+(?:\.\d+){1,5})(?:[+ -].*)?\z') { $version=$Matches[1] }
                elseif ([IO.File]::Exists($location)) {
                    $metadata=[Diagnostics.FileVersionInfo]::GetVersionInfo($location)
                    if ($metadata.ProductVersion -match '\A[vV]?(\d+(?:\.\d+){1,5})(?:[+ -].*)?\z') { $version=$Matches[1] }
                }
            }
        } catch { $status='Unknown'; $location=$null; $version=$null }
        [pscustomobject][ordered]@{Key=$package.Key;Verification=$status;Version=$version;Location=$location}
    }
    $roots=[ordered]@{}
    foreach ($p in $layout.Roots.PSObject.Properties) { $roots[$p.Name]=Protect-WhinsetSnapshotPath $p.Value }
    $desired=$null
    if ($Blueprint) {
        $desired=@($Blueprint.Directories | ForEach-Object {
            [ordered]@{Role=$_.Role;Path=(Protect-WhinsetSnapshotPath $_.Path);Optional=$_.Optional;Enabled=$_.Enabled}
        })
    }
    # No environment dump, registry values, free-form errors, run logs or private settings.
    [pscustomobject][ordered]@{
        SchemaVersion=1;Kind='WorkspaceSnapshot';WhinsetVersion=$script:WhinsetVersion;CapturedUtc=[datetime]::UtcNow.ToString('o')
        WindowsBuild=[Environment]::OSVersion.Version.Build;PowerShell=$PSVersionTable.PSVersion.ToString()
        Software=@($tools);Runtimes=@(Get-WhinsetObservedRuntime)
        Storage=[ordered]@{Layout=$layout.Layout;Roots=$roots};Blueprint=$desired
    }
}

function Invoke-WhinsetWorkspace {
    param([string]$Action,[string]$BlueprintPath,[string]$OutputPath,[string]$Drive,[string]$Role,[switch]$ConfirmCreate,[string]$ExpectedReviewHash)
    if (!$Action) { $Action=if ($BlueprintPath) { 'plan' } else { 'inspect' } }
    if ($Action -notin @('inspect','plan','validate','apply','export','import','snapshot')) { throw 'Unknown workspace action.' }
    if ($OutputPath -and $Action -notin @('export','snapshot')) { throw 'Only export and snapshot write JSON.' }
    if ($Action -eq 'apply') {
        if (!$ConfirmCreate -or !$BlueprintPath -or $ExpectedReviewHash -cnotmatch '\A[a-f0-9]{64}\z') { throw 'Review a plan and pass -BlueprintPath, -ExpectedReviewHash and -ConfirmCreate.' }
    } elseif ($ConfirmCreate -or $ExpectedReviewHash) { throw 'Confirmation only applies to workspace apply.' }
    $report=[ordered]@{Command='workspace';Action=$Action;Version=$script:WhinsetVersion;Ok=$true;ExitCode=0;Error='';Drives=@();Blueprint=$null;ReviewHash='';Items=@();Snapshot=$null}
    if ($Drive -or $Role) {
        if ($BlueprintPath -or $Action -ne 'export') { throw 'Only export supports a template. Do not combine it with a saved blueprint.' }
        $report.Blueprint=New-WhinsetWorkspaceTemplate $Drive $Role
    } elseif ($BlueprintPath) { $report.Blueprint=Read-WhinsetGenesisJson $BlueprintPath }
    if ($report.Blueprint) { Test-WhinsetBlueprint $report.Blueprint }
    elseif ($Action -notin @('inspect','snapshot')) { throw 'Specify a blueprint.' }
    if ($Action -eq 'inspect') { $report.Drives=@(Get-WhinsetWorkspaceDrives) }
    if ($Action -eq 'export') {
        if (!$OutputPath) { throw 'Choose an output file.' }
        Write-WhinsetWorkspaceJson $OutputPath $report.Blueprint
    }
    if ($Action -eq 'snapshot') {
        $report.Snapshot=Get-WhinsetWorkspaceSnapshot (Resolve-WhinsetDesktopSettings) $report.Blueprint
        $report.Blueprint=$null
        if ($OutputPath) { Write-WhinsetWorkspaceJson $OutputPath $report.Snapshot }
    }
    if ($Action -in @('plan','validate','apply')) {
        $settings=Resolve-WhinsetDesktopSettings
        $layout=Get-WhinsetStorageLayout -Storage $settings.Storage
        $protected=@($layout.Policy.ProtectedPaths)
        $plan=Get-WhinsetWorkspacePlan $report.Blueprint $protected
        $report.ReviewHash=$plan.ReviewHash
        $report.Items=$plan.Items
        if ($plan.Blocked) { $report.ExitCode=2; $report.Error='Resolve or exclude blocked paths before applying.' }
        elseif ($Action -eq 'apply') {
            if ($ExpectedReviewHash -cne $plan.ReviewHash) { throw 'Blueprint or environment changed. Review a fresh plan.' }
            Invoke-WhinsetDirectoryPlan $report.Blueprint $plan $protected
            if (@($report.Items | Where-Object Blocked).Count) { $report.ExitCode=1; $report.Error='Some directories could not be initialized. Review each item.' }
        }
    }
    $report.Ok=$report.ExitCode -eq 0
    return [pscustomobject]$report
}

function Write-WhinsetWorkspaceReport {
    param($Report)
    if ($Report.Drives.Count) { $Report.Drives | Format-List | Out-String | Write-Output }
    if ($Report.Items.Count) {
        $Report.Items | Format-Table -AutoSize -Wrap | Out-String -Width 240 | Write-Output
        Write-Output "ReviewHash $($Report.ReviewHash)"
    } elseif ($Report.Snapshot) { ConvertTo-WhinsetJson $Report.Snapshot -Depth 20 }
    elseif ($Report.Blueprint) { ConvertTo-WhinsetJson $Report.Blueprint -Depth 20 }
    elseif (!$Report.Drives.Count) { Write-Output 'No eligible volume.' }
    if ($Report.Error) { Write-Output $Report.Error }
}
