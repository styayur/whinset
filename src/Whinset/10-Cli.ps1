function Expand-WhinsetSelectorArguments {
    param([AllowEmptyCollection()][string[]]$Values = @())
    foreach ($value in $Values) {
        foreach ($item in @($value -split ',')) {
            if ([string]::IsNullOrWhiteSpace($item)) { throw 'Empty package/group selectors are invalid; omit the parameter or use Profile Custom for an empty plan.' }
            Write-Output $item.Trim()
        }
    }
}

function Invoke-Whinset {
    <#
    .SYNOPSIS
        Deterministic Windows 11 setup with explicit plans, package identities and one-UAC orchestration.
    .DESCRIPTION
        Whinset separates planning from execution. Use plan to inspect the exact operation graph, apply to execute it, status to inspect resumable state, doctor to check prerequisites and recover to inspect or retry failed/interrupted work.
    .EXAMPLE
        whinset plan -Profile Developer
    .EXAMPLE
        whinset apply -Profile Minimal
    .EXAMPLE
        whinset doctor -Json
    #>
    [CmdletBinding()]
    param(
        [Parameter(Position=0)][string]$Command = 'help',
        [Parameter(Position=1)][string]$Topic = '',
        [string]$Profile = '',
        [string[]]$Package = @(),
        [string[]]$Exclude = @(),
        [string[]]$Group = @(),
        [switch]$IncludePersonal,
        [switch]$SkipStoreApps,
        [string]$Stage = 'Auto',
        [switch]$ConfigureEnvironment,
        [string]$DataRoot = '',
        [AllowNull()]$Storage = $null,
        [string]$SettingsPath = '',
        [string]$HandoffPath = '',
        [switch]$AllowSystemInstall,
        [ValidatePattern('^3\.[0-9]+(?:\.[0-9]+)?$')][string]$PythonVersion = '3.15',
        [switch]$SkipCondaInit,
        [switch]$EnableWsl,
        [switch]$EnableDocker,
        [switch]$DockerSmokeTest,
        [switch]$ApplicationsOnly,
        [int]$MaxAttempts = 2,
        [int]$InstallTimeoutSeconds = 3600,
        [switch]$AcceptAgreements,
        [switch]$Json,
        [switch]$Offline,
        [switch]$Detailed,
        [Alias('WhatIf')][switch]$PlanOnly,
        [string]$ConfigPath = '',
        [string]$StateDirectory = '',
        [string]$RunId = '',
        [string]$ArtifactDirectory = '',
        [switch]$Retry,
        [string]$EventsPath = '',
        [string]$ExpectedReviewHash = '',
        [string]$BlueprintPath = '',
        [string]$OutputPath = '',
        [string]$Drive = '',
        [string]$Role = '',
        [switch]$ConfirmCreate,
        [Alias('?')][switch]$Help
    )
    $commandKey = [string]$Command
    if ([string]::IsNullOrWhiteSpace($commandKey)) { $commandKey = 'help' }
    $commandKey = $commandKey.ToLowerInvariant()
    $exitCode = 0
    try {
        if ($commandKey -notin $script:WhinsetAllowedCommands) { throw "Unknown command '$Command'. Run 'whinset help'." }
        Set-WhinsetEventSink -Path $EventsPath
        $eventSinkPath = if ($null -ne $script:WhinsetEventSink) { $script:WhinsetEventSink.Path } else { '' }
        Write-WhinsetEvent -Name 'session.started' -Phase 'Session' -Data @{ Command=$commandKey; WhinsetVersion=$script:WhinsetVersion; EventsPath=$eventSinkPath }
        # PowerShell -File/CMD pass comma-separated values as one string, while
        # an in-process PowerShell invocation can pass a real string array.
        $Package = @(Expand-WhinsetSelectorArguments -Values $Package)
        $Exclude = @(Expand-WhinsetSelectorArguments -Values $Exclude)
        $Group = @(Expand-WhinsetSelectorArguments -Values $Group)
        $badGroups = @($Group | Where-Object { $_ -notin $script:WhinsetAllowedGroups })
        if ($badGroups.Count -gt 0) { throw "Unknown group. Available groups: $($script:WhinsetAllowedGroups -join ', ')" }
        if ($Stage -notin @('Auto','WindowsBase','Development')) { throw 'Stage must be Auto, WindowsBase or Development.' }
        if ($MaxAttempts -lt 1 -or $MaxAttempts -gt 5) { throw 'MaxAttempts must be between 1 and 5.' }
        if ($InstallTimeoutSeconds -lt 30 -or $InstallTimeoutSeconds -gt 14400) { throw 'InstallTimeoutSeconds must be between 30 and 14400.' }
        if ($commandKey -eq 'workspace' -and !$Help) {
            if ($PlanOnly) { $Topic='plan' }
            foreach ($name in $PSBoundParameters.Keys) {
                if ($name -notin @('Command','Topic','BlueprintPath','OutputPath','Drive','Role','ConfirmCreate','ExpectedReviewHash','Json','EventsPath','PlanOnly','Verbose','ErrorAction')) {
                    throw "Unsupported workspace parameter: $name"
                }
            }
            $report=Invoke-WhinsetWorkspace -Action $Topic -BlueprintPath $BlueprintPath -OutputPath $OutputPath -Drive $Drive -Role $Role -ConfirmCreate:$ConfirmCreate -ExpectedReviewHash $ExpectedReviewHash
            $exitCode=[int]$report.ExitCode
            if ($Json) { Write-Output (ConvertTo-WhinsetJson -Value $report -Depth 20) }
            else { Write-WhinsetWorkspaceReport $report }
            $global:LASTEXITCODE=$exitCode
            return
        }
        if ($BlueprintPath -or $OutputPath -or $Drive -or $Role -or $ConfirmCreate) { throw 'Use workspace for directory blueprints.' }
        if ($PSBoundParameters.ContainsKey('ExpectedReviewHash') -and
            ($commandKey -ne 'apply' -or $ExpectedReviewHash -cnotmatch '\A[0-9a-f]{64}\z' -or -not $AcceptAgreements -or 'WUTNet' -in $Package)) {
            throw 'ExpectedReviewHash requires apply -AcceptAgreements and a valid review digest for core packages.'
        }
        if ($Help -or $commandKey -eq 'help') {
            $helpTopic = $Topic
            if ($commandKey -eq 'help') { $helpTopic = $Topic } else { $helpTopic = $Command }
            $text = Show-WhinsetHelp -Topic $helpTopic
            if ($Json) { Write-Output (ConvertTo-WhinsetJson -Value ([pscustomobject][ordered]@{ Ok=$true; Command='help'; Text=$text }) -Depth 5) }
            else { Write-Output $text }
            $global:LASTEXITCODE = 0
            return
        }
        if ($commandKey -eq 'genesis') {
            if (-not $Topic) { $Topic = 'inspect' }
            if ($PlanOnly -and $Topic -eq 'prepare') { $Topic = 'inspect' }
            if ($DataRoot -or $null -ne $Storage -or $ConfigPath -or $Retry) { throw 'Genesis uses -SettingsPath and -HandoffPath. Legacy DataRoot and executable-plan retry are separate commands.' }
            $genesis = Invoke-WhinsetGenesis -Verb $Topic -SettingsPath $SettingsPath -HandoffPath $HandoffPath -ArtifactDirectory $ArtifactDirectory -Package $Package -Offline:$Offline -AcceptAgreements:$AcceptAgreements
            if ($Json) { Write-Output (ConvertTo-WhinsetJson -Value $genesis -Depth 60) } else { Write-WhinsetGenesisHuman -Report $genesis }
            $global:LASTEXITCODE = [int]$genesis.ExitCode
            return
        }
        if ($HandoffPath) { throw '-HandoffPath is only supported by genesis.' }
        if ($commandKey -eq 'migration') {
            if ($Topic -and $Topic -notin @('plan','inspect')) { throw 'migration supports plan and inspect. Source software and historical execution plans are never moved or replayed automatically.' }
            if (-not $SettingsPath) { $SettingsPath = Join-Path (Get-WhinsetRepositoryRoot) 'config\genesis.json' }
            $migrationSettings = Read-WhinsetGenesisSettings -Path $SettingsPath
            $migration = Get-WhinsetMigrationReport -LegacyDataRoot $DataRoot -LegacyStateDirectory $StateDirectory -Storage $migrationSettings.Storage
            if ($Json) { Write-Output (ConvertTo-WhinsetJson -Value $migration -Depth 40) } else { Write-WhinsetMigrationHuman -Report $migration }
            $global:LASTEXITCODE = [int]$migration.ExitCode
            return
        }
        $selectionDefaults=$null
        $resolvedDesktopSettings=$null
        if ($SettingsPath) {
            if ($DataRoot -or $null -ne $Storage) { throw '-SettingsPath cannot be combined with -DataRoot or an inline -Storage object.' }
            $settings = Read-WhinsetGenesisSettings -Path $SettingsPath
            $Storage = $settings.Storage
            $selectionDefaults=$settings.Selection
            $resolvedDesktopSettings=$settings
        } elseif ($null -eq $Storage -and -not $DataRoot -and (-not $env:WHINSET_DATA_ROOT -or $env:WHINSET_STORAGE_CONFIG) -and -not ($commandKey -eq 'install-cli' -and $env:WHINSET_INSTALL_ROOT -and -not $env:WHINSET_STORAGE_CONFIG) -and $commandKey -in @('plan','apply','status','recover','doctor','install-cli','foundation','update')) {
            $settings=Resolve-WhinsetDesktopSettings
            $Storage=$settings.Storage
            $selectionDefaults=$settings.Selection
            $resolvedDesktopSettings=$settings
        }
        if ($selectionDefaults -and $commandKey -in @('plan','apply')) {
            if (-not $Profile -and $Package.Count -eq 0 -and $Group.Count -eq 0) { $Package = @($selectionDefaults.Packages); $Profile = 'Custom' }
            if (-not $PSBoundParameters.ContainsKey('ConfigureEnvironment')) { $ConfigureEnvironment = [bool]$selectionDefaults.ConfigureEnvironment }
            if (-not $PSBoundParameters.ContainsKey('SkipCondaInit')) { $SkipCondaInit = [bool]$selectionDefaults.SkipCondaInit }
            if (-not $PSBoundParameters.ContainsKey('PythonVersion')) { $PythonVersion = [string]$selectionDefaults.PythonVersion }
        }
        if ($null -ne $Storage) {
            $cliStorage = Get-WhinsetStorageLayout -Storage $Storage
            $Storage = ConvertTo-WhinsetStorageRequest -Storage $cliStorage
            if (-not $StateDirectory -and $commandKey -in @('apply','status','recover','doctor')) { $StateDirectory = $cliStorage.State }
        }
        if ($commandKey -in @('foundation','update') -or ($commandKey -eq 'doctor' -and ($Topic -eq 'foundation' -or 'Foundation' -in $Group))) {
            if ($ConfigureEnvironment -or $EnableWsl -or $EnableDocker -or $DockerSmokeTest -or $ConfigPath -or $RunId -or $Retry -or $IncludePersonal -or $SkipStoreApps -or $Stage -ne 'Auto' -or $ApplicationsOnly -or $AllowSystemInstall -or $SkipCondaInit) { throw 'Foundation shares storage settings but does not accept development-runtime or saved-run options.' }
            if (@($Group | Where-Object { $_ -ne 'Foundation' }).Count -gt 0) { throw 'Only -Group Foundation is supported here.' }
            $verb = $Topic
            if ($commandKey -eq 'doctor') { $verb = 'doctor' }
            if ($commandKey -eq 'update') { if (-not $verb) { $verb = 'check' }; $verb = 'update-' + $verb }
            if (-not $verb) { $verb = 'plan' }
            if ($PlanOnly -and $verb -in @('apply','update-apply','repair','fetch')) { if ($verb -eq 'update-apply') { $verb = 'update-plan' } else { $verb = 'plan' } }
            $foundation = Invoke-WhinsetFoundation -Verb $verb -Storage $Storage -DataRoot $DataRoot -StateDirectory $StateDirectory -Profile $Profile -Package $Package -Exclude $Exclude -ArtifactDirectory $ArtifactDirectory -Offline:$Offline -Detailed:$Detailed -AcceptAgreements:$AcceptAgreements -MaxAttempts $MaxAttempts -InstallTimeoutSeconds $InstallTimeoutSeconds
            if ($Json) { Write-Output (ConvertTo-WhinsetJson -Value $foundation -Depth 60) } else { Write-WhinsetFoundationHuman -Report $foundation }
            $global:LASTEXITCODE = [int]$foundation.ExitCode
            return
        }
        if ($commandKey -eq 'plan' -and 'WUTNet' -in $Package) { throw 'WUTNet is a reviewed script capability, not a WinGet package. Use Start-Whinset.cmd for a combined plan or foundation plan/apply -Package WUTNet with the same -SettingsPath.' }
        if ($ArtifactDirectory -and $commandKey -ne 'apply') { throw '-ArtifactDirectory is only supported by apply, foundation and update.' }
        if ($PlanOnly -and $commandKey -eq 'apply') { $commandKey = 'plan' }
        if ($null -eq $Storage -and -not $DataRoot -and $env:WHINSET_DATA_ROOT -and $commandKey -in @('plan','apply')) { $DataRoot = [string]$env:WHINSET_DATA_ROOT }
        if (-not $ConfigPath) { $ConfigPath = Join-Path (Get-WhinsetRepositoryRoot) 'config\packages.json' }
        switch ($commandKey) {
            'version' {
                $info = [pscustomobject][ordered]@{ Name='Whinset'; Version=$script:WhinsetVersion; PowerShell=$PSVersionTable.PSVersion.ToString(); Edition=[string]$PSVersionTable.PSEdition; RepositoryRoot=(Get-WhinsetRepositoryRoot) }
                if ($Json) { Write-Output (ConvertTo-WhinsetJson -Value $info -Depth 8) } else { Write-Output "Whinset $($info.Version)  PowerShell $($info.PowerShell) $($info.Edition)" }
            }
            'plan' {
                $plan = New-WhinsetPlan -CatalogPath $ConfigPath -Profile $Profile -Package $Package -Exclude $Exclude -Group $Group -IncludePersonal:$IncludePersonal -SkipStoreApps:$SkipStoreApps -Stage $Stage -ConfigureEnvironment:$ConfigureEnvironment -DataRoot $DataRoot -Storage $Storage -AllowSystemInstall:$AllowSystemInstall -PythonVersion $PythonVersion -SkipCondaInit:$SkipCondaInit -EnableWsl:$EnableWsl -EnableDocker:$EnableDocker -DockerSmokeTest:$DockerSmokeTest -ApplicationsOnly:$ApplicationsOnly -MaxAttempts $MaxAttempts -InstallTimeoutSeconds $InstallTimeoutSeconds -Offline:$Offline
                if ($Json) {
                    $plan | Add-Member -NotePropertyName ReviewHash -NotePropertyValue (Get-WhinsetReviewHash $plan)
                    Write-Output (ConvertTo-WhinsetJson -Value $plan -Depth 60) } else { Write-WhinsetPlanHuman -Plan $plan -Detailed:$Detailed }
            }
            'apply' {
                $applyArguments=@{
                    CatalogPath=$ConfigPath;Profile=$Profile;Package=$Package;Exclude=$Exclude;Group=$Group
                    IncludePersonal=[bool]$IncludePersonal;SkipStoreApps=[bool]$SkipStoreApps;Stage=$Stage
                    ConfigureEnvironment=[bool]$ConfigureEnvironment;DataRoot=$DataRoot;Storage=$Storage
                    AllowSystemInstall=[bool]$AllowSystemInstall;PythonVersion=$PythonVersion;SkipCondaInit=[bool]$SkipCondaInit
                    EnableWsl=[bool]$EnableWsl;EnableDocker=[bool]$EnableDocker;DockerSmokeTest=[bool]$DockerSmokeTest
                    ApplicationsOnly=[bool]$ApplicationsOnly;MaxAttempts=$MaxAttempts;InstallTimeoutSeconds=$InstallTimeoutSeconds
                    StateDirectory=$StateDirectory
                }
                if ($ExpectedReviewHash) { $applyArguments.ExpectedReviewHash = $ExpectedReviewHash }
                $result=Invoke-WhinsetSetup -Settings $resolvedDesktopSettings -ApplyArguments $applyArguments -ArtifactDirectory $ArtifactDirectory -Offline:$Offline
                $exitCode=[int]$result.ExitCode
                if ($Json) {
                    $runId='';$hash='';$directory='';$log='';$recovery=$null
                    if ($result.State) { $runId=[string]$result.State.RunId;$recovery=Get-WhinsetRecoveryPlan -State $result.State }
                    if ($result.Plan) { $hash=[string]$result.Plan.PlanHash }
                    if ($result.Paths) { $directory=[string]$result.Paths.RunDirectory;$log=[string]$result.Paths.EventsPath }
                    $contract=Get-WhinsetContractResult -Summary $result -Plan $result.Plan
                    $contract.RunId=$runId;$contract.PlanHash=$hash;$contract.LogPath=$log
                    $output=[ordered]@{
                        Ok=$result.Ok;ExitCode=$exitCode;Status=$result.Status;StopAll=$result.StopAll
                        RunId=$runId;PlanHash=$hash;RunDirectory=$directory;LogPath=$log
                        Contract=$contract
                        State=$result.State;Recovery=$recovery;Results=$result.Results
                        Error=$result.Error;ErrorDetails=$result.ErrorDetails
                    }
                    Write-Output (ConvertTo-WhinsetJson -Value $output -Depth 60)
                } else { Write-WhinsetSetupHuman -Result $result }
            }
            'status' {
                $status = Get-WhinsetStatusObject -StateRoot $StateDirectory -RunId $RunId
                if ($Json) { Write-Output (ConvertTo-WhinsetJson -Value $status -Depth 60) } else { Write-WhinsetStatusHuman -Status $status }
            }
            'doctor' {
                $report = Get-WhinsetDoctorReport -StateRoot $StateDirectory
                if (-not $report.Ok) { $exitCode = [int]$script:WhinsetExitCodes.Unhealthy }
                if ($Json) { Write-Output (ConvertTo-WhinsetJson -Value $report -Depth 60) } else { Write-WhinsetDoctorHuman -Report $report }
            }
            'resolve' {
                if (-not $Topic -and $Package.Count -gt 0) { $Topic = $Package[0] }
                if (-not $Topic) { throw 'resolve requires a query, for example: whinset resolve chrome' }
                $catalog = Read-WhinsetCatalog -Path $ConfigPath
                $resolved = Get-WhinsetResolveResult -Catalog $catalog -Query $Topic
                if (-not $resolved.Ok) { $exitCode = [int]$script:WhinsetExitCodes.InvalidInput }
                if ($Json) { Write-Output (ConvertTo-WhinsetJson -Value $resolved -Depth 20) } else { Write-WhinsetResolveHuman -Result $resolved }
            }
            'recover' {
                $root = $StateDirectory
                if (-not $root) { $root = Get-WhinsetDefaultStateRoot }
                if ($Retry) {
                    if (-not $RunId) {
                        $status = Get-WhinsetStatusObject -StateRoot $root
                        if (-not $status.HasRun) { throw 'No Whinset run is available to retry.' }
                        $RunId = $status.Latest.RunId
                    }
                    $result = Invoke-WhinsetResumeRun -StateRoot $root -RunId $RunId
                    $exitCode = [int]$result.ExitCode
                    if ($Json) {
                        $contract = Get-WhinsetContractResult -Summary $result -Plan $result.Plan
                        $contract.RunId = [string]$result.State.RunId; $contract.PlanHash = [string]$result.Plan.PlanHash; $contract.LogPath = [string]$result.Paths.EventsPath
                        Write-Output (ConvertTo-WhinsetJson -Value ([ordered]@{ Ok=($exitCode -eq 0); ExitCode=$exitCode; Status=$result.Status; RunId=$result.State.RunId; PlanHash=$result.Plan.PlanHash; Contract=$contract; State=$result.State; Recovery=(Get-WhinsetRecoveryPlan -State $result.State); RunDirectory=$result.Paths.RunDirectory; LogPath=$result.Paths.EventsPath; Error=$result.Error }) -Depth 60)
                    }
                    else { Write-WhinsetApplyHuman -Result $result }
                } else {
                    $status = Get-WhinsetStatusObject -StateRoot $root -RunId $RunId
                    if (-not $status.HasRun) { throw 'No Whinset run is available for recovery.' }
                    $runDirectory = ''
                    if ($status.Latest.PSObject.Properties['Paths']) { $runDirectory = [string]$status.Latest.Paths.RunDirectory }
                    $output = [ordered]@{ Ok=$true; ExitCode=0; RunId=$status.Latest.RunId; RunDirectory=$runDirectory; Recovery=$status.Recovery }
                    if ($Json) { Write-Output (ConvertTo-WhinsetJson -Value $output -Depth 40) }
                    else {
                        Write-Output ("Run {0} status: {1}" -f $status.Latest.RunId, $status.Latest.Status)
                        Write-Output ("Reboot required: {0}; same boot: {1}" -f $status.Recovery.RebootRequired, $status.Recovery.SameBoot)
                        if ($status.Recovery.PendingOperations.Count -gt 0) { $status.Recovery.PendingOperations | ForEach-Object { [pscustomobject][ordered]@{ Name=$_.Name; Status=$_.Status; Privilege=$_.Privilege; Error=$_.Error; Rollback=$_.Recovery.Class } } | Format-Table -AutoSize | Out-String -Width 240 | Write-Output }
                        Write-Output ("Retry: {0}" -f $status.Recovery.RetryCommand)
                    }
                }
            }
            'storage' {
                if ($Retry -or $Package.Count -gt 0 -or $Group.Count -gt 0 -or $DataRoot) { throw 'storage accepts -Topic, -SettingsPath and an inline -Storage object only.' }
                $storageVerb = if ($Topic) { [string]$Topic } else { 'inspect' }
                if ($storageVerb -notin @('inspect','validate','save','defaults')) { throw 'storage supports inspect, validate, save and defaults.' }
                $storageReport = Get-WhinsetStorageEditReport -Verb $storageVerb -Storage $Storage -SettingsDocument $resolvedDesktopSettings -SettingsPath $SettingsPath
                $exitCode = [int]$storageReport.ExitCode
                if ($Json) { Write-Output (ConvertTo-WhinsetJson -Value $storageReport -Depth 60) } else { Write-WhinsetStorageHuman -Report $storageReport }
            }
            'cancel' {
                if ($Retry -or $Package.Count -gt 0 -or $Group.Count -gt 0) { throw 'cancel accepts -StateDirectory and -RunId only.' }
                $root = $StateDirectory
                if (-not $root) { $root = Get-WhinsetDefaultStateRoot }
                $cancel = Request-WhinsetCancellation -StateRoot $root -RunId $RunId
                if ($Json) { Write-Output (ConvertTo-WhinsetJson -Value $cancel -Depth 8) }
                else {
                    if ([bool]$cancel.AlreadyRequested) { Write-Output ('Run ' + $cancel.RunId + ' already has a cancellation request.') }
                    else { Write-Output ('Cancellation requested for run ' + $cancel.RunId + '.') }
                    Write-Output 'Whinset stops scheduling new operations. An installer that is already running is left to finish; no installer process is force-killed.'
                    Write-Output ('Marker: ' + $cancel.CancellationPath)
                }
            }
            'contract' {
                $contract = Get-WhinsetContractMetadata
                if ($Json) { Write-Output (ConvertTo-WhinsetJson -Value $contract -Depth 12) }
                else {
                    Write-Output ('Whinset interface contract ' + $contract.ContractVersion + ' (event protocol ' + $contract.EventProtocolVersion + ')')
                    Write-Output ('Commands: ' + ($contract.Commands -join ', '))
                    Write-Output ('Events:   ' + ($contract.EventNames -join ', '))
                    Write-Output ('Item states: ' + ($contract.ItemStates -join ', '))
                    Write-Output ('Event sink file name: ' + $contract.EventSinkName + ' (see docs/interface-contract.md)')
                }
            }
            'install-cli' {
                $install = Install-WhinsetCli -Storage $Storage -DataRoot $DataRoot
                if ($Json) { Write-Output (ConvertTo-WhinsetJson -Value $install -Depth 12) }
                else {
                    Write-Output "Installed Whinset CLI at $($install.InstallRoot)"
                    Write-Output $install.CommandHint
                    if ($install.PathAdded) { Write-Output 'The current user PATH was updated. Open a new terminal to use the command.' }
                }
            }
        }
    } catch {
        $session=Get-Variable -Name WhinsetSessionLog -Scope Global -ErrorAction SilentlyContinue
        if ($session -and $session.Value -and -not $session.Value.Closed) {
            if (Get-Command Write-WhinsetSessionError -ErrorAction SilentlyContinue) { Write-WhinsetSessionError -Context $session.Value -ErrorRecord $_ }
            else { $session.Value.Errors.Add([pscustomobject]@{Time=[DateTimeOffset]::Now.ToString('o');Message=$_.Exception.Message;Stack=[string]$_.ScriptStackTrace;Position=[string]$_.InvocationInfo.PositionMessage;Category=[string]$_.FullyQualifiedErrorId}) }
        }
        if ($commandKey -eq 'doctor') { $exitCode = [int]$script:WhinsetExitCodes.Unhealthy }
        elseif ($commandKey -in @('help','plan','resolve','apply','recover','storage','workspace','genesis','migration','cancel','contract')) { $exitCode = [int]$script:WhinsetExitCodes.InvalidInput }
        else { $exitCode = [int]$script:WhinsetExitCodes.OperationFailed }
        if ($Json) { Write-Output (ConvertTo-WhinsetJson -Value ([ordered]@{ Ok=$false; Command=$commandKey; ExitCode=$exitCode; Error=$_.Exception.Message; ErrorDetails=(ConvertTo-WhinsetErrorDetails -ErrorRecord $_) }) -Depth 12) }
        else { [Console]::Error.WriteLine("whinset: $($_.Exception.Message)") }
    }
    finally {
        if ($null -ne $script:WhinsetEventSink) {
            $severity = if ($exitCode -eq 0) { 'info' } else { 'error' }
            Write-WhinsetEvent -Name 'session.completed' -Phase 'Session' -Severity $severity -Data @{ Command=$commandKey; ExitCode=$exitCode }
        }
    }
    $global:LASTEXITCODE = $exitCode
}
