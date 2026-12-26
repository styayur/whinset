function ConvertTo-WhinsetPlanObservation {
    param([Parameter(Mandatory)][string]$Key, [Parameter(Mandatory)]$Observation)
    $status = [string](Get-WhinsetStorageValue $Observation 'Status' 'Unknown')
    $compliance = [string](Get-WhinsetStorageValue $Observation 'DirectoryCompliance' 'Unknown')
    if ($status -notin @('Installed','Missing','Unknown','Conflict')) { throw "Invalid discovery status for $Key." }
    if ($compliance -notin @('Compliant','OutsidePolicy','Unknown','NotRequested','Exception')) { throw "Invalid directory compliance for $Key." }
    $reusable = Get-WhinsetStorageValue $Observation 'Reusable' $false
    $versionVerified = Get-WhinsetStorageValue $Observation 'VersionVerified' $null
    if ($reusable -isnot [bool] -or ($null -ne $versionVerified -and $versionVerified -isnot [bool])) { throw "Invalid discovery booleans for $Key." }
    $result = [ordered]@{ Key=$Key; Status=$status; Reusable=$reusable; DirectoryCompliance=$compliance; VersionVerified=$versionVerified }
    foreach ($name in @('Origin','Path','Version','Detail','Management')) {
        $value = Get-WhinsetStorageValue $Observation $name ''
        if ($null -ne $value -and $value -isnot [string]) { throw "Invalid discovery $name for $Key." }
        if ([string]$value -match '[\x00-\x08\x0b\x0c\x0e-\x1f]' -or ([string]$value).Length -gt 8192) { throw "Invalid discovery text for $Key." }
        $result[$name] = [string]$value
    }
    return [pscustomobject]$result
}

function Get-WhinsetOperationIdentity {
    param([Parameter(Mandatory)]$Operation)
    return [ordered]@{
        Id=$Operation.Id; Kind=$Operation.Kind; Privilege=$Operation.Privilege; DependsOn=@($Operation.DependsOn | Sort-Object)
        PackageKey=$Operation.PackageKey; PackageId=$Operation.PackageId; Source=$Operation.Source; Architecture=$Operation.Architecture
        Scope=$Operation.Scope; Version=$Operation.Version; VersionPolicy=$Operation.VersionPolicy
        InstallLocation=[string](Get-WhinsetStorageValue $Operation 'InstallLocation' '')
        PlannedAction=[string](Get-WhinsetStorageValue $Operation 'PlannedAction' '')
        Observation=(Get-WhinsetStorageValue $Operation 'Observation')
    }
}

function New-WhinsetRecovery {
    param([string]$Class = 'manual', [string]$Instructions = 'Review the recorded change and reverse it manually after verifying the exact target.')
    return [pscustomobject][ordered]@{ Class = $Class; AutomaticRollback = $false; Instructions = $Instructions }
}

function New-WhinsetConfigOperation {
    param(
        [Parameter(Mandatory)][string]$Id,
        [Parameter(Mandatory)][string]$Kind,
        [Parameter(Mandatory)][string]$Name,
        [Parameter(Mandatory)][string]$Description,
        [Parameter(Mandatory)][string]$Privilege,
        [string[]]$DependsOn = @(),
        [Parameter(Mandatory)][string]$SortKey,
        [string]$PackageKey = '',
        [string]$PackageId = '',
        [Parameter(Mandatory)][string]$Scope,
        [Parameter(Mandatory)]$Recovery
    )
    return [pscustomobject][ordered]@{
        Id=$Id; Kind=$Kind; Name=$Name; Description=$Description; Privilege=$Privilege
        DependsOn=$DependsOn; Priority=300; SortKey=$SortKey; Action='configure'; InventoryStatus='Unknown'
        PackageKey=$PackageKey; PackageId=$PackageId; Source='winget'; Architecture='auto'; Scope=$Scope
        Version=$null; VersionPolicy='latest'; ExpectedState='configured'; Reboot='never'; Recovery=$Recovery
    }
}

function New-WhinsetPlan {
    param(
        [Parameter(Mandatory)][string]$CatalogPath,
        [string]$Profile = '',
        [string[]]$Package = @(),
        [string[]]$Exclude = @(),
        [string[]]$Group = @(),
        [switch]$IncludePersonal,
        [switch]$SkipStoreApps,
        [ValidateSet('Auto','WindowsBase','Development')][string]$Stage = 'Auto',
        [switch]$ConfigureEnvironment,
        [string]$DataRoot = '',
        [AllowNull()]$Storage = $null,
        [switch]$AllowSystemInstall,
        [ValidatePattern('^3\.[0-9]+(?:\.[0-9]+)?$')][string]$PythonVersion = '3.15',
        [switch]$SkipCondaInit,
        [switch]$EnableWsl,
        [switch]$EnableDocker,
        [switch]$DockerSmokeTest,
        [switch]$ApplicationsOnly,
        [ValidateRange(1,5)][int]$MaxAttempts = 2,
        [ValidateRange(30,14400)][int]$InstallTimeoutSeconds = 3600,
        [switch]$Offline,
        [switch]$AcceptAgreements,
        [AllowNull()]$Environment = $null,
        [AllowNull()]$DiscoverySnapshot = $null,
        [ValidatePattern('^(?:[a-f0-9]{32})?$')][string]$SessionId = ''
    )
    if ($ApplicationsOnly -and ($ConfigureEnvironment -or $EnableWsl -or $EnableDocker -or $DockerSmokeTest)) { throw 'ApplicationsOnly cannot be combined with system or environment configuration.' }
    if ($DockerSmokeTest -and -not $EnableDocker) { throw 'DockerSmokeTest requires EnableDocker.' }
    if ($EnableDocker) { $EnableWsl = $true }
    $storage = Get-WhinsetStorageLayout -DataRoot $DataRoot -Storage $Storage
    $storageBlockers = @()
    if ($storage.Layout -eq 'SplitRoots' -and $AllowSystemInstall) { throw 'SplitRoots requires exact Storage.Policy.SystemInstallExceptions; a blanket -AllowSystemInstall is unsupported.' }
    if ($storage.Enabled) {
        if (-not $Offline) {
            try {
                if (@($storage.Bindings).Count -eq 0) {
                    $normalizedStorage = ConvertTo-WhinsetStorageRequest -Storage $storage
                    $normalizedStorage.Bindings = @(Get-WhinsetStorageBindings -Storage $storage)
                    $storage = Get-WhinsetStorageLayout -Storage $normalizedStorage
                } else { Assert-WhinsetStorageBindings -Storage $storage }
            } catch { $storageBlockers += $_.Exception.Message }
        }
        if ($storage.Layout -eq 'SplitRoots' -and @($storage.Bindings).Count -eq 0) { $storageBlockers += 'Storage volumes are not yet bound. Generate a fresh online plan on the target Windows desktop before apply.' }
    }
    $catalog = Read-WhinsetCatalog -Path $CatalogPath
    $selection = Resolve-WhinsetSelection -Catalog $catalog -Profile $Profile -Package $Package -Exclude $Exclude -Group $Group -IncludePersonal:$IncludePersonal -SkipStoreApps:$SkipStoreApps
    if ($null -eq $Environment) { $Environment = Get-WhinsetEnvironmentSnapshot }
    $selectedPackages = @($selection.Packages)
    foreach ($exception in @($storage.Policy.SystemInstallExceptions)) {
        if ($exception -cnotin @($catalog.Packages.Key) -and $exception -cnotin @('WSL','Docker')) { throw "Unknown exact system-install exception: $exception" }
    }
    if ($Stage -ne 'Auto') { $selectedPackages = @($selectedPackages | Where-Object { $_.Stage -eq $Stage }) }
    $selectedKeys = @{}
    foreach ($item in $selectedPackages) { $selectedKeys[$item.Key.ToLowerInvariant()] = $true }
    foreach ($item in $selectedPackages) {
        foreach ($dependency in $item.Dependencies) {
            if (-not $selectedKeys.ContainsKey($dependency.ToLowerInvariant())) { throw "Stage '$Stage' excludes dependency '$dependency' required by '$($item.Key)'. Use Stage Auto or include the dependency's stage." }
        }
        if ($item.ExpectedState -ne 'installed') { throw "Package '$($item.Key)' requests ExpectedState '$($item.ExpectedState)', which this release candidate does not execute." }
        if ($item.Architecture -notin @('auto','neutral') -and $item.Architecture -ne $Environment.Architecture) { throw "Package '$($item.Key)' requires $($item.Architecture) but the host architecture is $($Environment.Architecture)." }
    }

    $inventory = @{}
    $observations = @{}
    $warnings = New-Object System.Collections.Generic.List[string]
    $snapshotByKey = @{}
    if ($null -ne $DiscoverySnapshot) {
        if ($DiscoverySnapshot -is [string] -or $DiscoverySnapshot -isnot [Collections.IEnumerable]) { throw 'DiscoverySnapshot must be an array of observation data.' }
        foreach ($entry in @($DiscoverySnapshot)) {
            $key = [string](Get-WhinsetStorageValue $entry 'Key' '')
            if (-not $selectedKeys.ContainsKey($key.ToLowerInvariant()) -or $snapshotByKey.ContainsKey($key)) { throw 'DiscoverySnapshot contains an unknown or duplicate package.' }
            $snapshotByKey[$key] = ConvertTo-WhinsetPlanObservation -Key $key -Observation $entry
        }
        if ($storage.Layout -eq 'SplitRoots' -and $snapshotByKey.Count -ne $selectedPackages.Count) { throw 'DiscoverySnapshot does not cover every selected package.' }
    }
    foreach ($item in $selectedPackages) {
        $probe = [pscustomobject]@{ Installed=$null; VersionVerified=$null; Error=''; ExitCode=$null }
        if (-not $Offline -and $Environment.WingetAvailable) { $probe = Test-WhinsetPackageInstalled -Package $item -AcceptAgreements:$AcceptAgreements }
        elseif (-not $Offline) { $probe.Error = 'WinGet inventory is unavailable in this user session.' }
        if ($storage.Layout -eq 'SplitRoots') {
            if ($null -ne $DiscoverySnapshot) { $observation = $snapshotByKey[$item.Key] }
            elseif ($Offline) {
                $observation = ConvertTo-WhinsetPlanObservation -Key $item.Key -Observation ([pscustomobject]@{ Status='Unknown'; DirectoryCompliance='Unknown'; Reusable=$false; Detail='Offline template; discovery will run on the target Windows desktop.' })
            } else { $observation = ConvertTo-WhinsetPlanObservation -Key $item.Key -Observation (Get-WhinsetPackageDiscovery -Package $item -Storage $storage -Probe $probe) }
            $observations[$item.Key] = $observation
            $inventory[$item.Key] = [pscustomobject]@{ Status=$observation.Status; Error=$observation.Detail }
            continue
        }
        $status = 'Missing'
        if ($Offline -or -not $Environment.WingetAvailable) { $status = 'Unknown' }
        elseif ($probe.Installed -and ($item.VersionPolicy -ne 'pinned' -or $probe.VersionVerified)) { $status = 'Installed' }
        elseif ($probe.Installed -and $item.VersionPolicy -eq 'pinned') { $status = 'VersionConflict' }
        elseif ($probe.Error) { $status = 'Unknown'; [void]$warnings.Add("Inventory for $($item.Key) is unavailable: $($probe.Error)") }
        $inventory[$item.Key] = [pscustomobject][ordered]@{ Installed=$probe.Installed; VersionVerified=$probe.VersionVerified; Error=$probe.Error; Status=$status }
    }

    $operations = @()
    foreach ($item in $selectedPackages) {
        $inventoryStatus = [string]$inventory[$item.Key].Status
        $action = 'install'
        if ($inventoryStatus -eq 'Installed') { $action = 'none' }
        if ($inventoryStatus -eq 'VersionConflict') { $action = 'fail-conflict' }
        $observation = $null
        if ($storage.Layout -eq 'SplitRoots') {
            $observation = $observations[$item.Key]
            if ($item.Key -eq 'SysinternalsSuite') {
                # Always run the portable verifier: it also repairs the PATH
                # entry and can deploy the D: copy alongside an external install.
                $action = 'install'
            } elseif ($inventoryStatus -in @('Unknown','Conflict')) { $action = 'fail-review' }
            elseif ($inventoryStatus -eq 'Installed' -and -not $observation.Reusable) { $action = 'fail-review' }
            elseif ($inventoryStatus -eq 'Installed' -and (Test-WhinsetNeedsManagedJava21Copy -PackageKey $item.Key -Storage $storage)) {
                # An existing C: JDK is preserved, but it does not satisfy the
                # configured D: runtime target. Prepare the verified portable copy.
                $action = 'install'
            }
        }
        $priority = if ($item.Stage -eq 'WindowsBase') { 100 } else { 200 }
        $dependencies = @($item.Dependencies | ForEach-Object { "package:$_" })
        if ($storage.Enabled) { $dependencies += 'config:storage' }
        $operations += [pscustomobject][ordered]@{
            Id = "package:$($item.Key)"
            Kind = 'package'
            Name = $item.Name
            Description = "$($item.Vendor) · $($item.Source):$($item.Id)"
            Privilege = [string]$item.Privilege
            DependsOn = $dependencies
            Priority = $priority
            SortKey = $item.Key
            Action = $action
            InventoryStatus = $inventoryStatus
            PackageKey = $item.Key
            PackageId = $item.Id
            Source = $item.Source
            Architecture = $item.Architecture
            Scope = $item.Scope
            Version = $item.Version
            VersionPolicy = $item.VersionPolicy
            ExpectedState = $item.ExpectedState
            Reboot = $item.Reboot
            Recovery = $item.Recovery
            InstallLocation = Get-WhinsetPackageLocation -Key $item.Key -Storage $storage
            PlannedAction = $(if ($storage.Layout -eq 'SplitRoots') { $action } else { '' })
            Observation = $observation
            Capabilities = Get-WhinsetPackageCapabilities -Key $item.Key -Storage $storage
        }
    }

    if ($storage.Enabled) {
        $operations += New-WhinsetConfigOperation -Id 'config:storage' -Kind 'config-storage' -Name 'Non-C storage' -Description "Set validated program, runtime, data, cache and temporary directories before installers or downloads." -Privilege 'user' -SortKey '00-storage' -Scope 'user' -Recovery (New-WhinsetRecovery -Instructions 'Restore user environment values from RecoveryData. Data and installed software are not deleted automatically.')
        if ($selectedKeys.ContainsKey('uv')) {
            $operations += New-WhinsetConfigOperation -Id 'config:uv-guard' -Kind 'config-uv-guard' -Name 'uv storage guard' -Description 'Install local uv/uvx command wrappers that validate non-C paths and set TMP/TEMP per invocation, including --no-cache.' -Privilege 'user' -DependsOn @('package:uv') -SortKey 'uv-guard' -PackageKey 'uv' -PackageId 'astral-sh.uv' -Scope 'user' -Recovery (New-WhinsetRecovery -Instructions 'Remove the Tools\uv-launcher user PATH entry to remove the wrapper. The underlying official uv binary remains installed.')
        }
    }

    if (-not $ApplicationsOnly -and ($EnableWsl -or $EnableDocker)) {
        $operations += [pscustomobject][ordered]@{
            Id = 'system:wsl-features'; Kind = 'wsl-features'; Name = 'WSL prerequisites'; Description = 'Enable VirtualMachinePlatform and Windows Subsystem for Linux.'
            Privilege = 'elevated'; DependsOn = @(); Priority = 150; SortKey = 'wsl-features'; Action = 'configure'; InventoryStatus = 'Unknown'
            PackageKey = $null; PackageId = $null; Source = 'windows'; Architecture = 'auto'; Scope = 'machine'; Version = $null; VersionPolicy = 'latest'; ExpectedState = 'enabled'; Reboot = 'possible'
            Recovery = New-WhinsetRecovery -Class 'manual' -Instructions 'Disable the Windows optional features manually only if they are not needed by another workload.'
        }
        $operations += [pscustomobject][ordered]@{
            Id = 'system:wsl-runtime'; Kind = 'wsl-runtime'; Name = 'WSL 2 runtime'; Description = 'Update the machine WSL runtime.'
            Privilege = 'elevated'; DependsOn = @('system:wsl-features'); Priority = 250; SortKey = 'wsl-runtime'; Action = 'configure'; InventoryStatus = 'Unknown'
            PackageKey = $null; PackageId = $null; Source = 'windows'; Architecture = 'auto'; Scope = 'machine'; Version = $null; VersionPolicy = 'latest'; ExpectedState = 'enabled'; Reboot = 'possible'
            Recovery = New-WhinsetRecovery -Class 'manual' -Instructions 'Remove the Ubuntu distribution and disable WSL features manually if no longer required.'
        }
    }
    if (-not $ApplicationsOnly -and ($EnableWsl -or $EnableDocker)) {
        $operations += New-WhinsetConfigOperation -Id 'user:wsl-distribution' -Kind 'wsl-distribution' -Name 'Ubuntu for original user' -Description 'Install/register Ubuntu and configure WSL 2 in the original user context.' -Privilege 'user' -DependsOn @('system:wsl-runtime') -SortKey 'wsl-distribution' -Scope 'user' -Recovery (New-WhinsetRecovery -Class 'manual' -Instructions 'Review and unregister the user distribution manually only after backing up its data.')
    }
    if (-not $ApplicationsOnly -and $EnableDocker) {
        $operations += [pscustomobject][ordered]@{
            Id = 'system:docker'; Kind = 'docker'; Name = 'Docker Desktop'; Description = 'Install machine-scoped Docker Desktop from its exact WinGet ID.'
            Privilege = 'elevated'; DependsOn = @('system:wsl-runtime'); Priority = 260; SortKey = 'docker'; Action = 'configure'; InventoryStatus = 'Unknown'
            PackageKey = $null; PackageId = 'Docker.DockerDesktop'; Source = 'winget'; Architecture = 'auto'; Scope = 'machine'; Version = $null; VersionPolicy = 'latest'; ExpectedState = 'installed'; Reboot = 'possible'
            Recovery = New-WhinsetRecovery -Class 'external' -Instructions 'Use Windows Settings or Docker Desktop uninstall. WSL distributions and feature state remain separately managed.'
        }
    }

    if (-not $ApplicationsOnly -and $EnableDocker) {
        $operations += New-WhinsetConfigOperation -Id 'user:docker-verify' -Kind 'docker-user' -Name 'Docker original-user verification' -Description 'Verify the original user daemon and optionally run hello-world; first-run setup may require manual action.' -Privilege 'user' -DependsOn @('system:docker','user:wsl-distribution') -SortKey 'docker-user' -Scope 'user' -Recovery (New-WhinsetRecovery -Class 'external' -Instructions 'Review Docker Desktop user settings and data manually.')
    }
    if (-not $ApplicationsOnly -and $ConfigureEnvironment) {
        if ($selectedKeys.ContainsKey('gitlfs')) {
            $recovery = New-WhinsetRecovery -Class 'manual' -Instructions 'Run git lfs uninstall for the current user if Git LFS hooks are no longer wanted.'
            $operations += New-WhinsetConfigOperation -Id 'config:git-lfs' -Kind 'config-git-lfs' -Name 'Git LFS' -Description 'Install explicitly selected Git LFS hooks for the current user.' -Privilege 'user' -DependsOn @('package:Git','package:GitLFS') -SortKey 'git-lfs' -PackageKey 'GitLFS' -PackageId 'GitHub.GitLFS' -Scope 'user' -Recovery $recovery
        }
        if ($selectedKeys.ContainsKey('uv')) {
            $recovery = New-WhinsetRecovery -Class 'manual' -Instructions 'Inspect uv python list; remove unused interpreters explicitly with uv python uninstall. Existing project pins and .venv directories are preserved.'
            $uvDependencies = @('package:uv')
            if ($storage.Enabled) { $uvDependencies += 'config:uv-guard' }
            $operations += New-WhinsetConfigOperation -Id 'config:uv-python' -Kind 'config-uv' -Name 'uv-managed Python' -Description "Install Python $PythonVersion with uv; cache, interpreters and temporary downloads use non-C storage." -Privilege 'user' -DependsOn $uvDependencies -SortKey 'uv-python' -PackageKey 'uv' -PackageId 'astral-sh.uv' -Scope 'user' -Recovery $recovery
        }
        if ($selectedKeys.ContainsKey('fnm')) {
            $operations += New-WhinsetConfigOperation -Id 'config:fnm-node' -Kind 'config-fnm' -Name 'fnm-managed Node LTS' -Description 'Install the current Node LTS and record the resolved version as the fnm default. Project version files remain unchanged.' -Privilege 'user' -DependsOn @('package:fnm') -SortKey 'fnm-node' -PackageKey 'fnm' -PackageId 'Schniz.fnm' -Scope 'user' -Recovery (New-WhinsetRecovery -Instructions 'Use fnm list/default/uninstall to manage explicitly chosen Node versions.')
        }
        if ($selectedKeys.ContainsKey('miniforge')) {
            $instructions = 'Review the PowerShell profile change and conda auto_activate_base setting; reverse them manually if unwanted.'
            if ($SkipCondaInit) { $instructions = 'Only conda auto_activate_base is changed because SkipCondaInit was supplied.' }
            $recovery = New-WhinsetRecovery -Class 'manual' -Instructions $instructions
            $operations += New-WhinsetConfigOperation -Id 'config:conda' -Kind 'config-conda' -Name 'Miniforge user policy' -Description 'Use non-C environment/package directories; optionally initialize PowerShell and disable automatic base activation.' -Privilege 'user' -DependsOn @('package:Miniforge') -SortKey 'conda' -PackageKey 'Miniforge' -PackageId 'CondaForge.Miniforge3' -Scope 'user' -Recovery $recovery
        }
        if ($selectedKeys.ContainsKey('go')) {
            $recovery = New-WhinsetRecovery -Class 'manual' -Instructions 'Inspect go env -w values and restore any previous GOPATH manually.'
            $operations += New-WhinsetConfigOperation -Id 'config:go' -Kind 'config-go' -Name 'Go user environment' -Description 'Set GOPATH with go env -w for the current user.' -Privilege 'user' -DependsOn @('package:Go') -SortKey 'go' -PackageKey 'Go' -PackageId 'GoLang.Go' -Scope 'user' -Recovery $recovery
        }
        if ($selectedKeys.ContainsKey('rustup')) {
            $recovery = New-WhinsetRecovery -Class 'manual' -Instructions 'Remove ~/.cargo/bin from the user PATH and uninstall toolchains manually if unwanted.'
            $operations += New-WhinsetConfigOperation -Id 'config:rust' -Kind 'config-rust' -Name 'Rust user environment' -Description 'Ensure ~/.cargo/bin is on the current user PATH and install the stable toolchain if needed.' -Privilege 'user' -DependsOn @('package:Rustup') -SortKey 'rust' -PackageKey 'Rustup' -PackageId 'Rustlang.Rustup' -Scope 'user' -Recovery $recovery
        }
        if ($selectedKeys.ContainsKey('openjdk21')) {
            $recovery = New-WhinsetRecovery -Class 'manual' -Instructions 'Restore the previous machine JAVA_HOME and PATH values recorded in RecoveryData.'
            $operations += New-WhinsetConfigOperation -Id 'config:java-home' -Kind 'config-java-home' -Name 'JAVA_HOME' -Description 'Set the machine JAVA_HOME and PATH entry for Microsoft OpenJDK 21.' -Privilege 'elevated' -DependsOn @('package:OpenJDK21') -SortKey 'java-home' -PackageKey 'OpenJDK21' -PackageId 'Microsoft.OpenJDK.21' -Scope 'machine' -Recovery $recovery
        }
    }

    $ordered = @(Get-WhinsetTopologicalOrder -Nodes $operations -GraphName 'Whinset plan')
    foreach ($operation in $ordered) {
        if ($operation.Privilege -notin @('user','elevated')) { throw "Unsupported privilege '$($operation.Privilege)' for operation '$($operation.Id)'." }
    }

    $builtInCatalog = [IO.Path]::GetFullPath((Join-Path (Get-WhinsetRepositoryRoot) 'config\packages.json'))
    $isBuiltIn = ([IO.Path]::GetFullPath($catalog.Path) -ieq $builtInCatalog)
    $catalogHash = Get-WhinsetHashFile -Path $catalog.Path
    $request = [ordered]@{
        Profile = $selection.Profile
        Groups = @($selection.Groups | Sort-Object)
        Packages = @($selectedPackages | ForEach-Object { $_.Key } | Sort-Object)
        Exclude = @($Exclude | Sort-Object)
        IncludePersonal = [bool]$IncludePersonal
        SkipStoreApps = [bool]$SkipStoreApps
        Stage = $Stage
        ConfigureEnvironment = [bool]$ConfigureEnvironment
        SkipCondaInit = [bool]$SkipCondaInit
        EnableWsl = [bool]$EnableWsl
        EnableDocker = [bool]$EnableDocker
        DockerSmokeTest = [bool]$DockerSmokeTest
        ApplicationsOnly = [bool]$ApplicationsOnly
        DataRoot = $storage.Root
        Storage = $(if ($storage.Layout -eq 'SplitRoots' -or @($storage.Bindings).Count -gt 0) { ConvertTo-WhinsetStorageRequest -Storage $storage } else { $null })
        AllowSystemInstall = [bool]$AllowSystemInstall
        PythonVersion = $PythonVersion
    }
    $identity = [ordered]@{
        SchemaVersion = $script:WhinsetSchemaVersion
        WhinsetVersion = $script:WhinsetVersion
        Catalog = [ordered]@{ Version = $catalog.CatalogVersion; Sha256 = $catalogHash }
        Request = $request
        Execution = [ordered]@{ MaxAttempts = $MaxAttempts; InstallTimeoutSeconds = $InstallTimeoutSeconds }
        Environment = [ordered]@{ ComputerName = $Environment.ComputerName; UserSid = $Environment.UserSid; Architecture = $Environment.Architecture; BuildNumber = $Environment.BuildNumber; ProductType = $Environment.ProductType; PowerShellVersion = $Environment.PowerShellVersion }
        Packages = @($selectedPackages | Sort-Object Key | ForEach-Object { [ordered]@{ Key=$_.Key; Id=$_.Id; Source=$_.Source; Architecture=$_.Architecture; Scope=$_.Scope; Version=$_.Version; VersionPolicy=$_.VersionPolicy; Privilege=$_.Privilege; Stage=$_.Stage; Dependencies=@($_.Dependencies | Sort-Object) } })
        Observations = @($observations.Values | Sort-Object Key)
        Operations = @($ordered | Sort-Object Id | ForEach-Object { Get-WhinsetOperationIdentity -Operation $_ })
    }
    # An ordinary setup is a new session. The nonce belongs to the immutable
    # identity so the existing worker can rebuild and verify it without a
    # separate path or authorization scheme. Explicit recovery omits a new nonce.
    if ($SessionId) { $identity['SessionId'] = $SessionId }
    $planHash = Get-WhinsetHashText -Text (Get-WhinsetCanonicalJson -Value $identity)
    $runId = $planHash.Substring(0,12)
    $missing = @($ordered | Where-Object { $_.Action -eq 'install' }).Count
    $installed = @($ordered | Where-Object { $_.InventoryStatus -eq 'Installed' }).Count
    $unknown = @($ordered | Where-Object { $_.InventoryStatus -eq 'Unknown' -and $_.Kind -eq 'package' }).Count
    $actionable = @($ordered | Where-Object { $_.Action -ne 'none' })
    $user = @($ordered | Where-Object { $_.Privilege -eq 'user' })
    $elevated = @($actionable | Where-Object { $_.Privilege -eq 'elevated' })
    $requiresElevation = $elevated.Count -gt 0
    $uacPrompts = 0
    if ($requiresElevation -and -not $Environment.IsAdministrator) { $uacPrompts = 1 }
    $blockers = @($Environment.Blockers) + @($storageBlockers)
    # Uncertain inventory belongs to its package. It must never prevent an
    # unrelated, independently selected application from being installed.
    if (-not $storage.Enabled -and @($selectedPackages | Where-Object { $_.Key -in @('uv','fnm','Miniforge','Rustup') }).Count -gt 0) { $blockers += 'uv/fnm/Miniforge/Rustup require validated non-C Storage or an explicit legacy -DataRoot. No runtime/cache download is allowed before it is validated.' }
    if ($storage.Enabled) {
        $unmapped = @($operations | Where-Object { $_.Kind -eq 'package' -and $_.Action -ne 'none' -and -not $_.InstallLocation } | ForEach-Object { $_.PackageKey })
        if ($EnableWsl) { $unmapped += 'WSL' }; if ($EnableDocker) { $unmapped += 'Docker' }
        if ($storage.Layout -eq 'SplitRoots') { $unmapped = @($unmapped | Where-Object { $_ -cnotin @($storage.Policy.SystemInstallExceptions) }) }
        if ($unmapped.Count -gt 0) {
            $message = "System/vendor-managed installation location: $($unmapped -join ', ')."
            if ($storage.Layout -eq 'SplitRoots') { [void]$warnings.Add($message + ' Native installation is used when a supported custom target is unavailable; these may install on C:.') }
            elseif ($AllowSystemInstall) { [void]$warnings.Add($message + ' Explicitly allowed by -AllowSystemInstall; these may install on C:.') }
            else { [void]$warnings.Add($message + ' A new package without a supported target or a configured exception is skipped individually; other packages continue.') }
        }
    }
    if (-not $isBuiltIn) { $blockers += 'Custom catalogs are plan-only in this release candidate; use the built-in catalog for apply or the legacy entrypoint for a reviewed custom catalog.' }
    $rebootPossible = (@($actionable | Where-Object { $_.Reboot -ne 'never' }).Count -gt 0)
    # 2.6.0 interface events; no-op when no event sink is set.
    Write-WhinsetEvent -Name 'environment.checked' -RunId $runId -Data @{ ComputerName=$Environment.ComputerName; IsWindows11=[bool]$Environment.IsWindows11; Architecture=$Environment.Architecture; WingetAvailable=[bool]$Environment.WingetAvailable; WingetVersion=[string]$Environment.WingetVersion; PendingReboot=[bool]((@($Environment.PendingReboot)).Count -gt 0); Blockers=@($blockers); Warnings=@($Environment.Warnings + $warnings) }
    foreach ($observation in @($observations.Values | Sort-Object Key)) {
        Write-WhinsetEvent -Name 'package.detected' -RunId $runId -Data @{ PackageKey=$observation.Key; Status=$observation.Status; Reusable=$observation.Reusable; Origin=[string](Get-WhinsetStorageValue $observation 'Origin' ''); Version=[string](Get-WhinsetStorageValue $observation 'Version' ''); Detail=[string](Get-WhinsetStorageValue $observation 'Detail' '') }
    }
    Write-WhinsetEvent -Name 'plan.generated' -RunId $runId -Data @{ PlanHash=$planHash; OperationCount=$ordered.Count; ActionableOperationCount=$actionable.Count; MissingCount=$missing; AlreadyInstalledCount=$installed; UnknownCount=$unknown; RequiresElevation=$requiresElevation; UacPromptsExpected=$uacPrompts }
    return [pscustomobject][ordered]@{
        SchemaVersion = $script:WhinsetSchemaVersion
        WhinsetVersion = $script:WhinsetVersion
        PlanHash = $planHash
        RunId = $runId
        CatalogVersion = $catalog.CatalogVersion
        Catalog = [ordered]@{ Path = $catalog.Path; Sha256 = $catalogHash; BuiltIn = $isBuiltIn }
        Request = $request
        Storage = $storage
        Execution = [ordered]@{ MaxAttempts = $MaxAttempts; InstallTimeoutSeconds = $InstallTimeoutSeconds }
        Environment = $Environment
        Selection = [ordered]@{ SelectedCount = $selectedPackages.Count; MissingCount = $missing; AlreadyInstalledCount = $installed; UnknownCount = $unknown; Reasons = $selection.SelectionReasons }
        Operations = @($ordered)
        Order = @($ordered | ForEach-Object { $_.Id })
        Summary = [ordered]@{ OperationCount = $ordered.Count; ActionableOperationCount = $actionable.Count; UserOperationCount = $user.Count; ElevatedOperationCount = $elevated.Count; RequiresElevation = $requiresElevation; UacPromptsExpected = $uacPrompts; RebootPossible = $rebootPossible; PendingRebootNow = (@($Environment.PendingReboot).Count -gt 0) }
        InterruptionPoints = @(@('BeforeElevation') + @($(if ($rebootPossible) { 'PossibleRebootAfterOperations' })))
        RecoveryLimitations = @('Package installers can change PATH, services, registry keys and other machine state outside Whinset control.', 'Successful package installs remain after a failed run; use exact vendor-specific uninstall instructions.', 'Windows optional features and WSL/Docker first-run state may require manual reversal.', 'No operation is automatically rolled back.')
        Blockers = @($blockers)
        Warnings = @($Environment.Warnings + $warnings)
        Identity = $identity
    }
}

function Test-WhinsetPlanTrust {
    param([Parameter(Mandatory)]$Plan, [string]$TrustedCatalogPath = '')
    $errors = New-Object System.Collections.Generic.List[string]
    if ($null -eq $Plan -or [int]$Plan.SchemaVersion -ne $script:WhinsetSchemaVersion) { [void]$errors.Add("Plan schema must be $script:WhinsetSchemaVersion. Historical plans are read-only.") }
    if (-not $Plan.PSObject.Properties['Identity'] -or -not $Plan.PSObject.Properties['Operations']) { [void]$errors.Add('Plan is missing Identity or Operations.') }
    if ($errors.Count -eq 0) {
        if ([string]$Plan.WhinsetVersion -ne $script:WhinsetVersion -or [string]$Plan.Identity.WhinsetVersion -ne $script:WhinsetVersion) { [void]$errors.Add('Plan version differs from this executable. Generate a new plan.') }
        $sessionId = [string](Get-WhinsetStorageValue $Plan.Identity 'SessionId' '')
        if ($sessionId -and $sessionId -cnotmatch '^[a-f0-9]{32}$') { [void]$errors.Add('Plan session identity is invalid.') }
        $actualHash = Get-WhinsetHashText -Text (Get-WhinsetCanonicalJson -Value $Plan.Identity)
        if ($actualHash -ne [string]$Plan.PlanHash) { [void]$errors.Add('Plan hash does not match the serialized identity.') }
        if (-not $TrustedCatalogPath) { $TrustedCatalogPath = Join-Path (Get-WhinsetRepositoryRoot) 'config\packages.json' }
        $trustedHash = Get-WhinsetHashFile -Path $TrustedCatalogPath
        if ([string]$Plan.Identity.Catalog.Sha256 -ne $trustedHash) { [void]$errors.Add('Plan catalog hash does not match the trusted built-in catalog.') }
        $catalog = Read-WhinsetCatalog -Path $TrustedCatalogPath
        $byKey = @{}
        foreach ($item in $catalog.Packages) { $byKey[$item.Key.ToLowerInvariant()] = $item }
        $seen = @{}
        if ((Get-WhinsetCanonicalJson $Plan.Request) -cne (Get-WhinsetCanonicalJson $Plan.Identity.Request)) { [void]$errors.Add('Plan request differs from its hashed identity.') }
        try {
            $expectedStorage = Get-WhinsetPlanStorage -Plan $Plan
            if ((Get-WhinsetCanonicalJson $expectedStorage) -cne (Get-WhinsetCanonicalJson $Plan.Storage)) { [void]$errors.Add('Plan Storage differs from the hashed request.') }
        } catch { [void]$errors.Add($_.Exception.Message) }
        $projected = @($Plan.Operations | Sort-Object Id | ForEach-Object { Get-WhinsetOperationIdentity -Operation $_ })
        if ((Get-WhinsetCanonicalJson $projected) -cne (Get-WhinsetCanonicalJson $Plan.Identity.Operations)) { [void]$errors.Add('Executable operation fields differ from the hashed identity.') }
        $allowedKinds = @('package','wsl-features','wsl-runtime','wsl-distribution','docker','docker-user','config-storage','config-fnm','config-git-lfs','config-uv','config-uv-guard','config-conda','config-go','config-rust','config-java-home')
        foreach ($operation in @($Plan.Operations)) {
            if (-not $operation.Id -or $seen.ContainsKey([string]$operation.Id)) { [void]$errors.Add("Duplicate or empty operation ID: $($operation.Id)") }
            $seen[[string]$operation.Id] = $true
            if ([string]$operation.Kind -notin $allowedKinds) { [void]$errors.Add("Operation kind is not allowlisted: $($operation.Kind)") }
            if ([string]$operation.Privilege -notin @('user','elevated')) { [void]$errors.Add("Operation privilege is invalid: $($operation.Id)") }
            if ($operation.Kind -eq 'package') {
                $key = ([string]$operation.PackageKey).ToLowerInvariant()
                if (-not $byKey.ContainsKey($key)) { [void]$errors.Add("Unknown package operation: $($operation.PackageKey)") }
                else {
                    $trusted = $byKey[$key]
                    if ([string]$operation.PackageId -ne $trusted.Id -or [string]$operation.Source -ne $trusted.Source -or [string]$operation.Privilege -ne $trusted.Privilege) { [void]$errors.Add("Package operation metadata differs from the trusted catalog: $($operation.PackageKey)") }
                }
            } elseif ($operation.Kind -eq 'docker') {
                if ([string]$operation.PackageId -ne 'Docker.DockerDesktop' -or [string]$operation.Source -ne 'winget') { [void]$errors.Add('Docker operation metadata is not trusted.') }
            } elseif ($operation.Kind -notlike 'config-*' -and $operation.Kind -notlike 'wsl-*' -and $operation.Kind -ne 'docker-user') {
                [void]$errors.Add("Executable operation is not recognized: $($operation.Id)")
            }
        }
        try { [void](Get-WhinsetTopologicalOrder -Nodes @($Plan.Operations) -GraphName 'serialized plan') } catch { [void]$errors.Add($_.Exception.Message) }
    }
    return [pscustomobject][ordered]@{ Valid = ($errors.Count -eq 0); Errors = @($errors) }
}



function Get-WhinsetTrustedPlan {
    param([Parameter(Mandatory)][string]$PlanPath, [Parameter(Mandatory)][string]$ExpectedPlanHash)
    $stored = Read-WhinsetJsonFile -Path $PlanPath
    $trustedCatalog = Join-Path (Get-WhinsetRepositoryRoot) 'config\packages.json'
    if (-not $stored.PSObject.Properties['Identity'] -or -not $stored.PSObject.Properties['Request']) { throw 'Stored plan is missing trusted fields.' }
    if (-not $stored.PSObject.Properties['WhinsetVersion'] -or [string]$stored.WhinsetVersion -ne $script:WhinsetVersion) { throw 'Saved plan belongs to a different Whinset version. Inspect status and generate a fresh reviewed plan; do not replay across releases.' }
    $trustedHash = Get-WhinsetHashFile -Path $trustedCatalog
    if ([string]$stored.Identity.Catalog.Sha256 -ne $trustedHash) { throw 'Stored plan catalog hash does not match the installed catalog.' }
    $request = $stored.Request
    $execution = $stored.Execution
    if ($null -eq $execution) { $execution = [pscustomobject]@{ MaxAttempts=2; InstallTimeoutSeconds=3600 } }
    $rebuilt = New-WhinsetPlan -CatalogPath $trustedCatalog -Profile ([string]$request.Profile) -Package @($request.Packages) -Exclude @($request.Exclude) -Group @($request.Groups) -IncludePersonal:$request.IncludePersonal -SkipStoreApps:$request.SkipStoreApps -Stage ([string]$request.Stage) -ConfigureEnvironment:$request.ConfigureEnvironment -DataRoot ([string]$request.DataRoot) -Storage (Get-WhinsetStorageValue $request 'Storage') -DiscoverySnapshot (Get-WhinsetStorageValue $stored.Identity 'Observations' @()) -AllowSystemInstall:$request.AllowSystemInstall -PythonVersion ([string]$request.PythonVersion) -SkipCondaInit:$request.SkipCondaInit -EnableWsl:$request.EnableWsl -EnableDocker:$request.EnableDocker -DockerSmokeTest:$request.DockerSmokeTest -ApplicationsOnly:$request.ApplicationsOnly -MaxAttempts ([int]$execution.MaxAttempts) -InstallTimeoutSeconds ([int]$execution.InstallTimeoutSeconds) -Offline -Environment $stored.Environment -SessionId ([string](Get-WhinsetStorageValue $stored.Identity 'SessionId' ''))
    if ([string]$rebuilt.PlanHash -ne $ExpectedPlanHash -or [string]$stored.PlanHash -ne $ExpectedPlanHash) { throw 'Plan hash verification failed after trusted reconstruction.' }
    $fields = @('Id','Kind','Privilege','DependsOn','PackageKey','PackageId','Source','Architecture','Scope','Version','VersionPolicy','InstallLocation','PlannedAction','Observation')
    $storedGraph = @($stored.Operations | Select-Object $fields)
    $trustedGraph = @($rebuilt.Operations | Select-Object $fields)
    if ((Get-WhinsetCanonicalJson $storedGraph) -cne (Get-WhinsetCanonicalJson $trustedGraph) -or (@($stored.Order) -join "`n") -cne (@($rebuilt.Order) -join "`n")) { throw 'Serialized operation graph differs from trusted reconstruction.' }
    return $rebuilt
}

# Separate consent from worker authorization. A new run gets a fresh SessionId,
# but must still match the reviewed decisions, including legacy inventory actions.
function Get-WhinsetReviewHash {
    param([Parameter(Mandatory)]$Plan)
    $decision = [ordered]@{}
    foreach ($key in $Plan.Identity.Keys) {
        if ($key -ne 'SessionId') { $decision[$key] = $Plan.Identity[$key] }
    }
    $decision.Summary = $Plan.Summary
    $decision.Warnings = @($Plan.Warnings)
    $decision.Blockers = @($Plan.Blockers)
    $decision.Steps = @($Plan.Operations | ForEach-Object {
        [ordered]@{ Id=$_.Id; Action=$_.Action; InventoryStatus=$_.InventoryStatus }
    })
    return Get-WhinsetHashText (Get-WhinsetCanonicalJson $decision)
}
