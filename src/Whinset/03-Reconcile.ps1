# One saved settings object describes the next fresh run, never an old execution grant.
function Read-WhinsetSavedSettingsSource {
    param([Parameter(Mandatory)][string]$Path)
    # An old persisted pointer may outlive storage.json. A complete settings.json
    # beside it is authoritative even when that obsolete duplicate is damaged.
    if ($Path -match '(?i)(?:^|[\\/])storage\.json$') {
        $parent=if ($Path -match '^[A-Za-z]:\\') { Get-WhinsetStorageParent -Path $Path } else { Split-Path $Path -Parent }
        $currentPath=if ($Path -match '^[A-Za-z]:\\') { $parent + '\settings.json' } else { Join-Path $parent 'settings.json' }
        if (Test-Path -LiteralPath $currentPath -PathType Leaf) { return (Read-WhinsetGenesisSettings -Path $currentPath) }
    }
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { throw 'Managed storage settings are missing. Restore the settings or select an explicit configuration; no C: fallback is allowed.' }
    $value=Read-WhinsetGenesisJson -Path $Path
    if ($null -ne (Get-WhinsetStorageValue $value 'Storage')) { return (ConvertTo-WhinsetGenesisSettings -Value $value) }
    $layout=Get-WhinsetStorageLayout -Storage $value
    if (-not $layout.Enabled) { throw 'The saved storage layout is disabled.' }
    $currentPath=$layout.State + '\settings.json'
    if (Test-Path -LiteralPath $currentPath -PathType Leaf) { return (Read-WhinsetGenesisSettings -Path $currentPath) }
    # 2.4.0 saved only layout and package keys. Read it without rewriting history;
    # the first actual storage/configuration operation writes settings.json.
    $settings=Read-WhinsetGenesisSettings
    $settings.Storage=ConvertTo-WhinsetStorageRequest -Storage $layout
    $developmentPath=$layout.State + '\development.json'
    if (Test-Path -LiteralPath $developmentPath -PathType Leaf) {
        $development=Read-WhinsetGenesisJson -Path $developmentPath
        Assert-WhinsetGenesisFields -Value $development -Allowed @('SchemaVersion','Packages') -Required @('SchemaVersion','Packages') -Label 'Saved development selection'
        if ($development.SchemaVersion -is [bool] -or $development.SchemaVersion -is [string] -or $development.SchemaVersion -ne 1 -or $development.Packages -isnot [array]) { throw 'Invalid saved development selection.' }
        $settings.Selection.Packages=[string[]]@(Resolve-WhinsetGenesisPackageKeys -Keys $development.Packages)
    }
    return (ConvertTo-WhinsetGenesisSettings -Value $settings)
}

function Resolve-WhinsetDesktopSettings {
    param([string]$SettingsPath='')
    if ($SettingsPath) { return (Read-WhinsetGenesisSettings -Path $SettingsPath) }
    if ($env:WHINSET_STORAGE_CONFIG) { return (Read-WhinsetSavedSettingsSource -Path ([string]$env:WHINSET_STORAGE_CONFIG)) }
    $settings=Read-WhinsetGenesisSettings
    $layout=Get-WhinsetStorageLayout -Storage $settings.Storage
    $currentPath=$layout.State + '\settings.json'
    if (Test-Path -LiteralPath $currentPath -PathType Leaf) { return (Read-WhinsetGenesisSettings -Path $currentPath) }
    $legacyPath=$layout.State + '\storage.json'
    if (Test-Path -LiteralPath $legacyPath -PathType Leaf) { return (Read-WhinsetSavedSettingsSource -Path $legacyPath) }
    return $settings
}

function Save-WhinsetDesktopSettings {
    [CmdletBinding(DefaultParameterSetName='Plan')]
    param(
        [Parameter(Mandatory,ParameterSetName='Plan')]$Plan,
        [Parameter(ParameterSetName='Plan')][switch]$StorageOnly,
        [Parameter(Mandatory,ParameterSetName='Settings')]$Settings,
        [Parameter(ParameterSetName='Settings')][switch]$InitializeStorage
    )
    if ($PSCmdlet.ParameterSetName -eq 'Plan') {
        $layout=Get-WhinsetPlanStorage -Plan $Plan
        if (-not $layout.Enabled -or $layout.Layout -ne 'SplitRoots') { return }
        $saved=Read-WhinsetGenesisSettings
        $previousPath=$layout.State + '\settings.json'
        $hasPrevious=$false
        if (Test-Path -LiteralPath $previousPath -PathType Leaf) {
            try { $saved=Read-WhinsetGenesisSettings -Path $previousPath; $hasPrevious=$true }
            catch { Write-Verbose 'Replacing unreadable saved preferences with the explicitly supplied current plan.' }
        } elseif ($StorageOnly -and (Test-Path -LiteralPath ($layout.State+'\storage.json') -PathType Leaf)) {
            try { $saved=Read-WhinsetSavedSettingsSource -Path ($layout.State+'\storage.json'); $hasPrevious=$true }
            catch { Write-Verbose 'Replacing unreadable legacy preferences with the explicitly supplied current plan.' }
        }
        $saved.Storage=ConvertTo-WhinsetStorageRequest -Storage $layout
        # The storage operation must not replace a full selection (including
        # WUTNet) with only the packages handled by the core installer.
        if (@($Plan.Request.Packages).Count -gt 0 -and (-not $StorageOnly -or -not $hasPrevious)) {
            $saved.Selection=[pscustomobject][ordered]@{
                Packages=[string[]]@($Plan.Request.Packages)
                PythonVersion=[string](Get-WhinsetStorageValue $Plan.Request 'PythonVersion' $saved.Selection.PythonVersion)
                ConfigureEnvironment=[bool](Get-WhinsetStorageValue $Plan.Request 'ConfigureEnvironment' $saved.Selection.ConfigureEnvironment)
                SkipCondaInit=[bool](Get-WhinsetStorageValue $Plan.Request 'SkipCondaInit' $saved.Selection.SkipCondaInit)
            }
        }
    } else {
        $saved=ConvertTo-WhinsetGenesisSettings -Value $Settings
        $layout=Get-WhinsetStorageLayout -Storage $saved.Storage
        if ($layout.Layout -ne 'SplitRoots') { return }
    }
    $currentPath=$layout.State + '\settings.json'
    $legacyPath=$layout.State + '\storage.json'
    $hasCurrent=Test-Path -LiteralPath $currentPath -PathType Leaf
    $hasLegacy=Test-Path -LiteralPath $legacyPath -PathType Leaf
    if ($PSCmdlet.ParameterSetName -eq 'Settings' -and -not $hasCurrent -and -not $hasLegacy) {
        if (-not $InitializeStorage) { return }
        # Only an actually completed standalone deployment requests this. A log
        # directory by itself never authorizes saved managed storage settings.
        if (@($layout.Bindings).Count -eq 0 -or -not (Test-Path -LiteralPath $layout.State -PathType Container)) { throw 'Completed setup did not provide an existing bound state directory.' }
        Assert-WhinsetStorageBindings -Storage $layout
        $request=[pscustomobject]@{
            DataRoot=$layout.Root; Storage=(ConvertTo-WhinsetStorageRequest -Storage $layout)
            Packages=@($saved.Selection.Packages); PythonVersion=$saved.Selection.PythonVersion
            ConfigureEnvironment=$saved.Selection.ConfigureEnvironment; SkipCondaInit=$saved.Selection.SkipCondaInit
        }
        [void](Invoke-WhinsetStorageOperation -Plan ([pscustomobject]@{Request=$request}))
        $hasCurrent=$true
    }
    if (@($layout.Bindings).Count -eq 0) {
        # The desktop may still hold the original unbound settings object. Adopt
        # only the identity saved by execution for exactly that requested layout.
        $bound=$null
        if ($hasCurrent) { $bound=Get-WhinsetStorageLayout -Storage (Read-WhinsetGenesisSettings -Path $currentPath).Storage }
        elseif ($hasLegacy) { $bound=Get-WhinsetStorageLayout -Storage (Read-WhinsetGenesisJson -Path $legacyPath) }
        if (-not $bound -or @($bound.Bindings).Count -eq 0) { throw 'Completed setup did not provide verified storage bindings.' }
        $expected=ConvertTo-WhinsetStorageRequest -Storage $layout
        $comparison=ConvertTo-WhinsetStorageRequest -Storage $bound
        $expected.Bindings=@(); $comparison.Bindings=@()
        if ((Get-WhinsetCanonicalJson $expected) -cne (Get-WhinsetCanonicalJson $comparison)) { throw 'The executed storage layout differs from the preferences being saved.' }
        $layout=$bound
    }
    # One authority, with live volume and path checks. Old storage.json is never
    # an independent veto over a fully validated current configuration.
    Assert-WhinsetStorageBindings -Storage $layout
    Assert-WhinsetManagedDirectory -Path $layout.State -Storage $layout -Role State
    $saved.Storage=ConvertTo-WhinsetStorageRequest -Storage $layout
    $saved=ConvertTo-WhinsetGenesisSettings -Value $saved
    Write-WhinsetJsonFileAtomically -Path $currentPath -Value $saved
}

# One reusable surface for the GUI and automation to inspect, validate and
# persist managed storage settings without duplicating path, volume-identity
# or save rules in the interface layer. The live settings location is where
# the next plan or apply reads: WHINSET_STORAGE_CONFIG, else the state-root
# settings.json. -SettingsPath only supplies the draft document to check.
function Get-WhinsetStorageSettingsTarget {
    if ($env:WHINSET_STORAGE_CONFIG) {
        $pointer=[IO.Path]::GetFullPath([string]$env:WHINSET_STORAGE_CONFIG)
        $write=$pointer
        if ($pointer -match '(?i)(?:^|[\\/])storage\.json$') {
            $sibling=[IO.Path]::Combine([IO.Path]::GetDirectoryName($pointer),'settings.json')
            if (Test-Path -LiteralPath $sibling -PathType Leaf) { $write=$sibling }
        }
        return [pscustomobject]@{ReadPath=$pointer;WritePath=$write;Source='Environment'}
    }
    $layout=Get-WhinsetStorageLayout -Storage (Read-WhinsetGenesisSettings).Storage
    $current=$layout.State + '\settings.json'
    if (Test-Path -LiteralPath $current -PathType Leaf) { return [pscustomobject]@{ReadPath=$current;WritePath=$current;Source='SavedSettings'} }
    $legacy=$layout.State + '\storage.json'
    if (Test-Path -LiteralPath $legacy -PathType Leaf) { return [pscustomobject]@{ReadPath=$legacy;WritePath=$current;Source='LegacyStorage'} }
    return [pscustomobject]@{ReadPath='';WritePath=$current;Source='Defaults'}
}

function Get-WhinsetStorageEditReport {
    param(
        [Parameter(Mandatory)][ValidateSet('inspect','validate','save','defaults')][string]$Verb,
        [AllowNull()]$Storage=$null,
        [AllowNull()]$SettingsDocument=$null,
        [string]$SettingsPath=''
    )
    $issues=New-Object Collections.Generic.List[string]
    $report=[ordered]@{
        Version=$script:WhinsetVersion;Command='storage';Action=$Verb;Ok=$true;ExitCode=0
        TargetPath='';TargetSource='';TargetExists=$false;SavedReadable=$true;SavedError=''
        Editable=$false;Layout='';Storage=$null;Settings=$null;VolumesVerified=$false;Issues=@();Notes=@()
    }
    $target=Get-WhinsetStorageSettingsTarget
    $report.TargetPath=$target.WritePath
    $report.TargetSource=$target.Source
    $report.TargetExists=[bool](Test-Path -LiteralPath $target.WritePath -PathType Leaf)
    $draftPath=''
    if ($SettingsPath) { $draftPath=[IO.Path]::GetFullPath($SettingsPath) }
    $report.Notes=@(
        'Managed paths and live volume identities use the same rules as plan and apply; there is no C: fallback.',
        'Save writes only the settings document; the previous file is retained as .bak by the atomic writer. It replaces only the storage section; the saved package selection and artifact sources are re-read from the live target, never from the draft. Software and user data are never created, moved or deleted here beyond the state directory that hosts the settings file.',
        'After a successful save, previously generated plans are stale; generate a fresh plan before applying.'
    )
    if ($Verb -in @('inspect','defaults') -and $null -eq $Storage) {
        if ($Verb -eq 'defaults') { $display=Read-WhinsetGenesisSettings }
        else {
            $display=$null
            $readPath=if ($draftPath) { $draftPath } elseif ($report.TargetExists) { $target.ReadPath } else { '' }
            if ($readPath) {
                try { $display=Read-WhinsetSavedSettingsSource -Path $readPath }
                catch {
                    $report.SavedReadable=$false; $report.SavedError=$_.Exception.Message
                    $display=Read-WhinsetGenesisSettings
                    [void]$issues.Add('The saved settings document could not be read; the factory default layout is shown for reference only.')
                }
            } else { $display=Read-WhinsetGenesisSettings }
        }
        $layout=Get-WhinsetStorageLayout -Storage $display.Storage
        $report.Layout=[string]$layout.Layout
        $report.Storage=ConvertTo-WhinsetStorageRequest -Storage $layout
        $report.Settings=$display
        $report.Editable=($layout.Layout -eq 'SplitRoots')
        if ($report.Editable) {
            try {
                if (@($layout.Bindings).Count -eq 0) { $layout.Bindings=@(Get-WhinsetStorageBindings -Storage $layout) }
                Assert-WhinsetStorageBindings -Storage $layout
                $report.VolumesVerified=$true
            } catch { $report.VolumesVerified=$false; [void]$issues.Add("Live volume check: $($_.Exception.Message)") }
        } elseif ($report.TargetExists) {
            [void]$issues.Add('LegacyDataRoot settings are read-only for storage editing. Review whinset migration plan, then save an explicit SplitRoots layout.')
        }
        $report.Issues=@($issues)
        return [pscustomobject]$report
    }
    $candidate = $Storage
    if ($null -eq $candidate -and $null -ne $SettingsDocument) { $candidate = Get-WhinsetStorageValue $SettingsDocument 'Storage' $null }
    if ($null -eq $candidate) { throw 'storage validate and save require a candidate layout via -Storage or a draft -SettingsPath document.' }
    try {
        $layout=Get-WhinsetStorageLayout -Storage $candidate
        if ($layout.Layout -ne 'SplitRoots') { throw 'Only SplitRoots storage can be validated or saved here. Review "whinset migration plan", then save an explicit SplitRoots layout.' }
        if (@($layout.Bindings).Count -eq 0) { $layout.Bindings=@(Get-WhinsetStorageBindings -Storage $layout) }
        Assert-WhinsetStorageBindings -Storage $layout
        Assert-WhinsetManagedDirectory -Path $layout.State -Storage $layout -Role State
        $request=ConvertTo-WhinsetStorageRequest -Storage $layout
        $report.Layout='SplitRoots'; $report.Editable=$true; $report.VolumesVerified=$true; $report.Storage=$request
        if ($Verb -eq 'save') {
            # A storage save replaces only the Storage section. Selection and
            # artifact sources always come from the freshly re-read live target,
            # never from the draft, so a stale draft cannot erase saved choices.
            $live=$null
            if ($target.ReadPath -and (Test-Path -LiteralPath $target.ReadPath -PathType Leaf)) {
                try { $live=Read-WhinsetSavedSettingsSource -Path $target.ReadPath }
                catch { throw "The saved settings document could not be read: $($_.Exception.Message) Fix or move it aside before saving; existing settings are never overwritten blindly." }
            } else { $live=Read-WhinsetGenesisSettings }
            $liveSources=@()
            if ($live.PSObject.Properties['ArtifactSources'] -and $null -ne $live.ArtifactSources) { $liveSources=@($live.ArtifactSources) }
            $merged=ConvertTo-WhinsetGenesisSettings -Value ([pscustomobject][ordered]@{
                SchemaVersion=1
                Storage=$request
                Selection=$live.Selection
                ArtifactSources=$liveSources
            })
            $stateParent=[IO.Path]::GetDirectoryName($target.WritePath)
            if (-not (Test-Path -LiteralPath $stateParent -PathType Container)) {
                [void](New-Item -ItemType Directory -Path $stateParent -Force)
                [void]$issues.Add("Created the verified state directory $stateParent to host the settings document.")
            }
            Write-WhinsetJsonFileAtomically -Path $target.WritePath -Value $merged -Depth 60
            $report.TargetExists=$true
            $report.Settings=$merged
        }
    } catch {
        $report.Ok=$false
        $report.ExitCode=[int]$script:WhinsetExitCodes.InvalidInput
        $report.VolumesVerified=$false
        [void]$issues.Add($_.Exception.Message)
    }
    $report.Issues=@($issues)
    return [pscustomobject]$report
}

function Write-WhinsetStorageHuman {
    param([Parameter(Mandatory)]$Report)
    Write-Output ('Storage {0}: target {1} (source {2}, exists: {3})' -f ([string]$Report.Action).ToLowerInvariant(), $Report.TargetPath, $Report.TargetSource, ([bool]$Report.TargetExists).ToString().ToLowerInvariant())
    if ($Report.Layout) { Write-Output ('Layout: {0}; volume identities: {1}' -f $Report.Layout, $(if ($Report.VolumesVerified) { 'verified' } else { 'not verified' })) }
    if ($Report.Storage) {
        foreach ($role in @('Apps','Runtime','Tools','Data','Cache','Temp','Projects','State','Artifacts','Cli')) {
            Write-Output ('  {0}: {1}' -f $role, [string]$Report.Storage.Roots.$role)
        }
    }
    if (-not $Report.SavedReadable -and $Report.SavedError) { Write-Output ('Saved settings error: ' + $Report.SavedError) }
    foreach ($issue in @($Report.Issues)) { Write-Output ('Issue: ' + $issue) }
    if ($Report.Action -eq 'save' -and $Report.Ok) { Write-Output 'Settings saved. Generate a fresh plan before applying.' }
}
