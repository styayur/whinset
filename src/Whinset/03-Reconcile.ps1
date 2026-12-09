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
