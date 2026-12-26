function Get-WhinsetActionableOperations {
    param([Parameter(Mandatory)]$Plan, [Parameter(Mandatory)]$State)
    $result = @()
    foreach ($operation in @($Plan.Operations)) {
        if ($operation.Action -eq 'none') { continue }
        $record = Get-WhinsetOperationRecord -State $State -OperationId $operation.Id
        if ($record -and (Test-WhinsetOperationTerminalSuccess -Status $record.Status)) { continue }
        if ($record -and $record.Status -in @('Failed','Blocked','AwaitingReboot')) { continue }
        $result += $operation
    }
    return $result
}

function Reset-WhinsetStateForReconcile {
    param([Parameter(Mandatory)]$State, [Parameter(Mandatory)]$Plan, [Parameter(Mandatory)]$FreshState)
    foreach ($record in @($State.Operations)) {
        $record.Status = 'Pending'
        $record.Attempts = 0
        $record.StartedAt = $null
        $record.EndedAt = $null
        $record.DurationMs = 0
        $record.ExitCode = $null
        $record.Error = ''
        $record.Detail = ''
        $record.RebootRequired = $false
        $record.RecoveryData = $null
        foreach ($name in @('Phase','InstallationStatus','VerificationStatus','ErrorDetails')) { $record | Add-Member -NotePropertyName $name -NotePropertyValue $(if($name -eq 'ErrorDetails'){$null}else{''}) -Force }
    }
    $State.CreatedAt = $FreshState.CreatedAt
    $State.BootId = $FreshState.BootId
    $State.Status = 'Running'
    $State.Detail = 'Fresh reconciliation run using the same deterministic plan.'
    $State.RebootRequired = $false
    $State.Elevation.Required = [bool]$Plan.Summary.RequiresElevation
    $State.Elevation.Attempted = $false
    $State.Elevation.AlreadyElevated = $false
    $State.Elevation.Denied = $false
}

function Get-WhinsetRunContext {
    param([Parameter(Mandatory)]$Plan, [Parameter(Mandatory)]$Environment, [Parameter(Mandatory)][string]$StateRoot, [switch]$FreshRun)
    $paths = Get-WhinsetRunPaths -StateRoot $StateRoot -PlanHash $Plan.PlanHash
    if ($FreshRun) {
        if ([string](Get-WhinsetStorageValue $Plan.Identity 'SessionId' '') -cnotmatch '^[a-f0-9]{32}$') { throw 'A fresh setup requires a newly generated session identity.' }
        if (Test-Path -LiteralPath $paths.StatePath) { throw 'This setup session already has a result. Start a fresh setup or explicitly recover this run.' }
    }
    Initialize-WhinsetPrivateRunDirectory -Path $paths.RunDirectory
    $fresh = New-WhinsetRunState -Plan $Plan -Environment $Environment -Paths $paths
    $state = $null
    if (Test-Path -LiteralPath $paths.StatePath) {
        $state = Read-WhinsetRunState -Path $paths.StatePath
        Assert-WhinsetStateMatchesPlan -State $state -Plan $Plan
        if ($state.Status -eq 'AwaitingReboot' -and [string]$state.BootId -eq [string](Get-WhinsetBootId)) {
            Write-WhinsetJsonFileAtomically -Path $paths.PlanPath -Value $Plan
            return [pscustomobject][ordered]@{ Paths=$paths; State=$state; RebootGate=$true; ReusedState=$true }
        }
        if ($state.Status -eq 'Complete') {
            Reset-WhinsetStateForReconcile -State $state -Plan $Plan -FreshState $fresh
        } else {
            if ([string]$state.BootId -ne [string](Get-WhinsetBootId)) {
                $state.BootId = [string](Get-WhinsetBootId)
                $state.RebootRequired = $false
                foreach ($record in @($state.Operations)) { $record.RebootRequired = $false }
            }
            foreach ($record in @($state.Operations)) {
                if ($record.Status -in @('Running','Failed','AwaitingReboot','Blocked')) {
                    $record.Status = 'Pending'
                    $record.Error = ''
                    $record.ErrorDetails = $null
                    $record.Phase = ''
                    $record.InstallationStatus = ''
                    $record.VerificationStatus = ''
                    $record.Detail = 'Resumed after interruption or reboot.'
                    $record.EndedAt = $null
                }
            }
            # These user-environment steps are reconciliation: an old success
            # must not hide a subsequently changed PATH, launcher or runtime.
            foreach ($operation in @($Plan.Operations | Where-Object { $_.Kind -in @('config-storage','config-uv-guard','config-uv','config-fnm') })) {
                $record=Get-WhinsetOperationRecord -State $state -OperationId $operation.Id
                if ($record -and (Test-WhinsetOperationTerminalSuccess -Status $record.Status)) {
                    Set-WhinsetOperationRecord -State $state -OperationId $operation.Id -Status Pending -Detail 'Rechecking the current managed environment.'
                    $record.StartedAt=$null; $record.EndedAt=$null; $record.DurationMs=0
                }
            }
            $state.Status = 'Running'
            $state.Detail = 'Resuming the deterministic plan.'
            $state.Elevation.Denied = $false
            $state.Elevation.Attempted = $false
        }
        $state.Elevation.Required = [bool]((@(Get-WhinsetActionableOperations -Plan $Plan -State $state | Where-Object { $_.Privilege -eq 'elevated' }).Count) -gt 0)
    } else {
        $state = $fresh
        Write-WhinsetRunEvent -RunDirectory $paths.RunDirectory -Type 'run.created' -Data @{ RunId=$Plan.RunId; PlanHash=$Plan.PlanHash; WhinsetVersion=$script:WhinsetVersion }
    }
    Write-WhinsetJsonFileAtomically -Path $paths.PlanPath -Value $Plan
    Save-WhinsetRunState -State $state -Paths $paths
    return [pscustomobject][ordered]@{ Paths=$paths; State=$state; RebootGate=$false; ReusedState=($null -ne $state -and $state.CreatedAt -ne $fresh.CreatedAt) }
}

function Get-WhinsetFreshRunBarrier {
    param([Parameter(Mandatory)][string]$StateRoot, [Parameter(Mandatory)]$Environment)
    # Read only facts that outlive a single invocation. A previous success or
    # ordinary failure is never used to decide whether software exists today.
    $runsRoot = Join-Path ([IO.Path]::GetFullPath($StateRoot)) 'runs'
    if (-not (Test-Path -LiteralPath $runsRoot -PathType Container)) { return $null }
    $bootId = [string](Get-WhinsetBootId)
    foreach ($directory in @(Get-ChildItem -LiteralPath $runsRoot -Directory -ErrorAction SilentlyContinue | Sort-Object LastWriteTimeUtc -Descending)) {
        if ($directory.Name -cnotmatch '^[a-f0-9]{64}$' -or ($directory.Attributes -band [IO.FileAttributes]::ReparsePoint)) { continue }
        $statePath = Join-Path $directory.FullName 'state.json'
        if (-not (Test-Path -LiteralPath $statePath -PathType Leaf)) { continue }
        try {
            $previous = Read-WhinsetRunState -Path $statePath
            if ([string]$previous.OriginalUserSid -cne [string]$Environment.UserSid -or [string]$previous.MachineIdentity.ComputerName -ine [string]$Environment.ComputerName -or [string]$previous.BootId -cne $bootId) { continue }
            if ($previous.Status -eq 'AwaitingReboot' -or @($previous.Operations | Where-Object Status -eq 'AwaitingReboot').Count -gt 0) {
                $reason = [string](Get-WhinsetStorageValue $previous 'RestartReason' 'InstallerRequestedRestart')
                $detail = '上次安装要求重启。请重启 Windows 后再次运行，已安装的软件会保留。'
                if ($reason -eq 'InstallationTimeout') { $detail = '上次安装超时，尚不能确认安装进程已结束；请重启 Windows 后继续。' }
                return [pscustomobject]@{ Reason=$reason; Detail=$detail; PreviousRunId=[string]$previous.RunId }
            }
            # 2.4.x already recorded install.end / TimedOut. Use that actual
            # installer result, never an error-message substring or a failed
            # verification/configuration, to avoid overlapping another install.
            $uncertain = @($previous.Operations | Where-Object { $_.Kind -eq 'package' -and $_.Status -in @('Failed','Running') -and $_.Phase -in @('','Installation') } | ForEach-Object { [string]$_.Id })
            if ($uncertain.Count -eq 0) { continue }
            $eventsPath = Join-Path $directory.FullName 'operations.jsonl'
            if (-not (Test-Path -LiteralPath $eventsPath -PathType Leaf)) { continue }
            foreach ($line in @(Get-Content -LiteralPath $eventsPath -Encoding UTF8 -ErrorAction Stop)) {
                try { $entry = $line | ConvertFrom-Json -ErrorAction Stop } catch { continue }
                if ([string](Get-WhinsetStorageValue $entry 'Type' '') -ne 'install.end' -or [string](Get-WhinsetStorageValue $entry 'OperationId' '') -notin $uncertain) { continue }
                $timedOut = Get-WhinsetStorageValue $entry 'TimedOut' $false
                if ($timedOut -is [bool] -and $timedOut) {
                    return [pscustomobject]@{ Reason='InstallationTimeout'; Detail='上次安装超时，尚不能确认安装进程已结束；请重启 Windows 后继续。'; PreviousRunId=[string]$previous.RunId }
                }
            }
        } catch { Write-Verbose ('Historical run was not used: ' + $_.Exception.Message) }
    }
    return $null
}

function Initialize-WhinsetFreshPackageState {
    param([Parameter(Mandatory)]$Plan, [Parameter(Mandatory)]$State, [Parameter(Mandatory)]$Paths)
    # The new plan has just observed the current system. Preserve its existing
    # applications; missing packages are checked again by the installer itself.
    foreach ($operation in @($Plan.Operations | Where-Object Kind -eq 'package')) {
        if ($operation.Action -eq 'none') {
            $observation = Get-WhinsetStorageValue $operation 'Observation' $null
            $recovery = $null
            if ($observation) { $recovery = New-WhinsetDiscoveryRecovery -Discovery $observation }
            Set-WhinsetOperationRecord -State $State -OperationId $operation.Id -Status AlreadyInstalled -Detail 'Current discovery confirmed the existing application; its version and location are preserved.' -ExitCode 0 -Phase Complete -InstallationStatus Existing -VerificationStatus Passed -RecoveryData $recovery
            Write-WhinsetOperationProgress -Operation $operation -Status AlreadyInstalled
        } elseif ($operation.Action -in @('fail-review','fail-conflict')) {
            $observation = Get-WhinsetStorageValue $operation 'Observation' $null
            $detail = [string](Get-WhinsetStorageValue $observation 'Detail' '')
            if (-not $detail) { $detail = 'The existing application could not be identified or does not match the requested version. It was left unchanged.' }
            Set-WhinsetOperationRecord -State $State -OperationId $operation.Id -Status Failed -Error $detail -Phase Discovery -InstallationStatus Unknown -VerificationStatus Failed
            Write-WhinsetOperationProgress -Operation $operation -Status Failed -ErrorText $detail -Phase Discovery
        } else { continue }
        $record = Get-WhinsetOperationRecord -State $State -OperationId $operation.Id
        Write-WhinsetRunEvent -RunDirectory $Paths.RunDirectory -Type 'operation.end' -Data @{ OperationId=$record.Id; Name=$record.Name; Status=$record.Status; Error=$record.Error; Phase=$record.Phase; InstallationStatus=$record.InstallationStatus; VerificationStatus=$record.VerificationStatus }
    }
    Save-WhinsetRunState -State $State -Paths $Paths
}

function Write-WhinsetRunReport {
    param([Parameter(Mandatory)]$Plan, [Parameter(Mandatory)]$State, [Parameter(Mandatory)]$Paths)
    $report = [ordered]@{
        SchemaVersion = 2
        GeneratedAt = Get-WhinsetTimestamp
        WhinsetVersion = $script:WhinsetVersion
        Plan = $Plan
        State = $State
        Recovery = Get-WhinsetRecoveryPlan -State $State
        Storage = Get-WhinsetPlanStorage -Plan $Plan
        PackageResults = @($State.Operations | Where-Object { $_.Kind -eq 'package' } | ForEach-Object {
            [ordered]@{ Id=$_.Id; Status=$_.Status; Attempts=$_.Attempts; Detail=$_.Detail; Error=$_.Error; Phase=(Get-WhinsetStorageValue $_ 'Phase' ''); InstallationStatus=(Get-WhinsetStorageValue $_ 'InstallationStatus' ''); VerificationStatus=(Get-WhinsetStorageValue $_ 'VerificationStatus' ''); ErrorDetails=(Get-WhinsetStorageValue $_ 'ErrorDetails' $null); Evidence=$_.RecoveryData }
        })
    }
    Write-WhinsetJsonFileAtomically -Path $Paths.ReportPath -Value $report -Depth 60
    return $report
}

function Complete-WhinsetStoppedRun {
    param([Parameter(Mandatory)]$Plan, [Parameter(Mandatory)]$State, [Parameter(Mandatory)]$Paths, [Parameter(Mandatory)][string]$Phase)
    $canceled = [string]$State.Status -eq 'Canceled'
    if (-not $canceled) { $State.Status = 'CompletedWithFailures' }
    if ($canceled) { $State.Detail = 'Execution was cancelled by the user. Later operations were not scheduled; an installer already running may still finish.' }
    else { $State.Detail = "Execution stopped during the $Phase phase. No later phase was started. Inspect the failed operation and any installer processes before explicitly retrying." }
    Save-WhinsetRunState -State $State -Paths $Paths
    $report = Write-WhinsetRunReport -Plan $Plan -State $State -Paths $Paths
    $exitCode = if ($canceled) { [int]$script:WhinsetExitCodes.Canceled } else { [int]$script:WhinsetExitCodes.OperationFailed }
    Write-WhinsetRunEvent -RunDirectory $Paths.RunDirectory -Type 'run.stopped' -Data @{ Phase=$Phase; StopAll=$true; Canceled=$canceled; ExitCode=$exitCode }
    return [pscustomobject][ordered]@{ ExitCode=$exitCode; Status=$State.Status; StopAll=$true; Plan=$Plan; State=$State; Paths=$Paths; Report=$report }
}

function Get-WhinsetPowerShellExecutable {
    $processPath = (Get-Process -Id $PID).Path
    if ($processPath) { return $processPath }
    return (Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe')
}

function Write-WhinsetElevatedProgress {
    param([Parameter(Mandatory)]$Plan,[Parameter(Mandatory)]$Paths,[Parameter(Mandatory)][hashtable]$Cursor)
    if ($env:WHINSET_PROGRESS -ne '1') { return }
    try {
        $lines=@(Get-Content -LiteralPath $Paths.EventsPath -Encoding UTF8 -ErrorAction Stop)
        while ($Cursor.Index -lt $lines.Count) {
            try { $entry=$lines[$Cursor.Index] | ConvertFrom-Json -ErrorAction Stop }
            catch {
                if ($Cursor.Index -eq ($lines.Count - 1)) { break }
                $Cursor.Index++ # Skip damaged earlier output; execution is independent.
                continue
            }
            $Cursor.Index++
            if ($entry.Type -notin @('operation.start','operation.end')) { continue }
            $operation=@($Plan.Operations | Where-Object Id -eq $entry.OperationId | Select-Object -First 1)
            if ($operation.Count -eq 0) { continue }
            $status=if($entry.Type -eq 'operation.start'){'Running'}else{[string]$entry.Status}
            $errorText=[string](Get-WhinsetStorageValue $entry 'Error' '')
            Write-WhinsetOperationProgress -Operation $operation[0] -Status $status -ErrorText $errorText -Phase ([string](Get-WhinsetStorageValue $entry 'Phase' '')) -InstallationStatus ([string](Get-WhinsetStorageValue $entry 'InstallationStatus' '')) -VerificationStatus ([string](Get-WhinsetStorageValue $entry 'VerificationStatus' ''))
        }
    } catch { } # The worker owns its event file; progress is never an execution gate.
}

function Invoke-WhinsetElevation {
    param([Parameter(Mandatory)]$Plan, [Parameter(Mandatory)]$Paths)
    $nonce = [guid]::NewGuid().ToString('N')
    $request = [ordered]@{
        SchemaVersion = 1
        RunId = $Plan.RunId
        PlanHash = $Plan.PlanHash
        PlanPath = $Paths.PlanPath
        Nonce = $nonce
        OriginalUserSid = (Get-WhinsetMachineIdentity).UserSid
        CreatedAt = Get-WhinsetTimestamp
    }
    Write-WhinsetJsonFileAtomically -Path $Paths.ElevationRequestPath -Value $request
    Write-WhinsetRunEvent -RunDirectory $Paths.RunDirectory -Type 'elevation.start' -Data @{ Nonce=$nonce; PlanHash=$Plan.PlanHash }
    if (Test-Path -LiteralPath $Paths.ElevatedResultPath) { Remove-Item -LiteralPath $Paths.ElevatedResultPath -Force }
    $worker = New-WhinsetWorkerSnapshot -RunDirectory $Paths.RunDirectory
    if (-not (Test-Path -LiteralPath $worker)) { throw "Elevated worker not found: $worker" }
    $powerShell = Get-WhinsetPowerShellExecutable
    $snapshotRoot = Split-Path (Split-Path $worker -Parent) -Parent
    $manifestSha256 = Get-WhinsetHashFile -Path (Join-Path $snapshotRoot 'engine-manifest.json')
    $workerArguments = @('-NoLogo','-NoProfile','-NonInteractive','-ExecutionPolicy','Bypass','-File',$worker,'-PlanPath',$Paths.PlanPath,'-PlanHash',$Plan.PlanHash,'-Nonce',$nonce,'-ManifestSha256',$manifestSha256)
    $argumentString = (@($workerArguments | ForEach-Object { ConvertTo-NativeArgument -Argument ([string]$_) }) -join ' ')
    try {
        if ($env:WHINSET_PROGRESS -eq '1') {
            $cursor=@{Index=@(Get-Content -LiteralPath $Paths.EventsPath -Encoding UTF8 -ErrorAction SilentlyContinue).Count}
            $process = Start-Process -FilePath $powerShell -ArgumentList $argumentString -Verb RunAs -WindowStyle Hidden -PassThru -ErrorAction Stop
            while (-not $process.WaitForExit(500)) { Write-WhinsetElevatedProgress -Plan $Plan -Paths $Paths -Cursor $cursor }
            Write-WhinsetElevatedProgress -Plan $Plan -Paths $Paths -Cursor $cursor
        } else {
            $process = Start-Process -FilePath $powerShell -ArgumentList $argumentString -Verb RunAs -WindowStyle Hidden -Wait -PassThru -ErrorAction Stop
        }
    } catch {
        $message = $_.Exception.Message
        $nativeCode = Get-WhinsetNativeErrorCode -Exception $_.Exception
        $denied = ($nativeCode -eq 1223)
        Write-WhinsetRunEvent -RunDirectory $Paths.RunDirectory -Type 'elevation.exception' -Data @{ Denied=$denied; NativeErrorCode=$nativeCode; Error=$message }
        return [pscustomobject][ordered]@{ Granted=$false; Denied=$denied; ExitCode=$null; Error=$message; Result=$null }
    }
    $processExit = $null
    try { $processExit = $process.ExitCode } catch { }
    if (Test-Path -LiteralPath $Paths.ElevatedResultPath) {
        try {
            $result = Read-WhinsetJsonFile -Path $Paths.ElevatedResultPath
            if ($result.SchemaVersion -ne 1 -or $result.Nonce -cne $nonce -or $result.PlanHash -cne $Plan.PlanHash -or $result.RunId -ne $Plan.RunId -or $null -eq $processExit -or [int]$result.ExitCode -ne [int]$processExit) { throw 'Elevated result identity, nonce or process exit code does not match.' }
            if (-not $result.PSObject.Properties['StopAll'] -or $result.StopAll -isnot [bool]) { throw 'Elevated result is missing a valid stop-all signal.' }
            if ($result.StopAll -and [int]$result.ExitCode -eq 0) { throw 'Elevated result cannot report both stop-all and success.' }
        } catch {
            $errorText = $_.Exception.Message
            Write-WhinsetRunEvent -RunDirectory $Paths.RunDirectory -Type 'elevation.invalid-result' -Data @{ ExitCode=$processExit; Error=$errorText }
            return [pscustomobject]@{ Granted=$true; Denied=$false; ExitCode=$processExit; Error=$errorText; Result=$null }
        }
        Write-WhinsetRunEvent -RunDirectory $Paths.RunDirectory -Type 'elevation.end' -Data @{ ExitCode=$result.ExitCode; Error=$result.Error; StopAll=$result.StopAll }
        return [pscustomobject][ordered]@{ Granted=$true; Denied=$false; ExitCode=$result.ExitCode; Error=[string]$result.Error; Result=$result }
    }
    $errorText = "Elevated worker exited without a result file (process exit $processExit)."
    Write-WhinsetRunEvent -RunDirectory $Paths.RunDirectory -Type 'elevation.end' -Data @{ ExitCode=$processExit; Error=$errorText }
    return [pscustomobject][ordered]@{ Granted=$true; Denied=$false; ExitCode=$processExit; Error=$errorText; Result=$null }
}

function Invoke-WhinsetElevatedWorker {
    param([Parameter(Mandatory)][string]$PlanPath, [Parameter(Mandatory)][string]$PlanHash, [Parameter(Mandatory)][string]$Nonce)
    $runDirectory = Split-Path $PlanPath -Parent
    $resultPath = Join-Path $runDirectory 'elevated-result.json'
    $statePath = Join-Path $runDirectory 'state.json'
    $requestPath = Join-Path $runDirectory 'elevation-request.json'
    $validated = $false
    try {
        if (-not (Test-WhinsetIsAdministrator)) { throw 'Elevated worker requires an administrator token.' }
        $currentSid = [string](Get-WhinsetMachineIdentity).UserSid
        foreach ($path in @($runDirectory,$PlanPath,$statePath,$requestPath)) { Assert-WhinsetPrivatePath -Path $path -UserSid $currentSid }
        if (-not (Test-Path -LiteralPath $requestPath)) { throw 'Elevation request file is missing.' }
        $request = Read-WhinsetJsonFile -Path $requestPath
        if ([string]$request.Nonce -ne $Nonce -or [string]$request.PlanHash -ne $PlanHash) { throw 'Elevation request nonce or plan hash does not match.' }
        $plan = Get-WhinsetTrustedPlan -PlanPath $PlanPath -ExpectedPlanHash $PlanHash
        $state = Read-WhinsetRunState -Path $statePath
        Assert-WhinsetElevationRequest -Request $request -Plan $plan -State $state -PlanPath $PlanPath -PlanHash $PlanHash -Nonce $Nonce
        $expectedDirectory = Join-Path (Split-Path $runDirectory -Parent) $PlanHash
        if ([IO.Path]::GetFullPath($runDirectory) -ine [IO.Path]::GetFullPath($expectedDirectory)) { throw 'Run directory does not match plan hash.' }
        $claimPath = Join-Path $runDirectory ('elevation-consumed-' + $Nonce)
        $claim = [IO.File]::Open($claimPath,[IO.FileMode]::CreateNew,[IO.FileAccess]::Write,[IO.FileShare]::None)
        $claim.Dispose()
        $validated = $true
        $workerStorage = Get-WhinsetPlanStorage -Plan $plan
        if ($workerStorage.Enabled) { Assert-WhinsetStorageBindings -Storage $workerStorage; Initialize-WhinsetStorageProcess -Plan $plan }
        $state.ElevatedUserSid = [string](Get-WhinsetMachineIdentity).UserSid
        $state.Elevation.Attempted = $true
        $state.Elevation.AlreadyElevated = $false
        $baseRoot = Split-Path (Split-Path $runDirectory -Parent) -Parent
        $paths = Get-WhinsetRunPaths -StateRoot $baseRoot -PlanHash $PlanHash
        Save-WhinsetRunState -State $state -Paths $paths
        Write-WhinsetRunEvent -RunDirectory $runDirectory -Type 'elevated-worker.start' -Data @{ PlanHash=$PlanHash; UserSid=$state.ElevatedUserSid }
        $phase = Invoke-WhinsetOperationGraph -Plan $plan -State $state -Paths $paths -Privilege 'elevated'
        $statuses = @($state.Operations | ForEach-Object { $_.Status })
        $exitCode = 0
        if ($phase.StopAll) { $exitCode = [int]$script:WhinsetExitCodes.OperationFailed }
        elseif ($statuses -contains 'AwaitingReboot') { $exitCode = [int]$script:WhinsetExitCodes.RebootRequired }
        elseif ($statuses -contains 'Failed' -or $statuses -contains 'Blocked') { $exitCode = [int]$script:WhinsetExitCodes.OperationFailed }
        $result = [pscustomobject][ordered]@{ SchemaVersion=1; Nonce=$Nonce; RunId=$plan.RunId; PlanHash=$PlanHash; ExitCode=$exitCode; Status='ElevatedPhaseFinished'; StopAll=[bool]$phase.StopAll; Error=''; FinishedAt=(Get-WhinsetTimestamp) }
        Write-WhinsetJsonFileAtomically -Path $resultPath -Value $result
        Write-WhinsetRunEvent -RunDirectory $runDirectory -Type 'elevated-worker.end' -Data @{ ExitCode=$exitCode; StopAll=[bool]$phase.StopAll }
        return $result
    } catch {
        $result = [pscustomobject][ordered]@{ SchemaVersion=1; Nonce=$Nonce; RunId=$null; PlanHash=$PlanHash; ExitCode=1; Status='ElevatedPhaseFailed'; StopAll=$true; Error=$_.Exception.Message; FinishedAt=(Get-WhinsetTimestamp) }
        if ($validated) {
            $result.RunId = $plan.RunId
            try { Write-WhinsetJsonFileAtomically -Path $resultPath -Value $result } catch { }
        }
        throw
    }
}

function Invoke-WhinsetPackagePreflightRecheck {
    param([Parameter(Mandatory)]$Plan, [Parameter(Mandatory)]$State, [Parameter(Mandatory)]$Paths)
    $changed = $false
    foreach ($operation in @($Plan.Operations | Where-Object { $_.Kind -eq 'package' })) {
        $record = Get-WhinsetOperationRecord -State $State -OperationId $operation.Id
        try {
        # Recheck packages even when a partial prior run recorded success.
        $package = [pscustomobject][ordered]@{ Key=$operation.PackageKey; Id=$operation.PackageId; Source=$operation.Source; Architecture=$operation.Architecture; Scope=$operation.Scope; Version=$operation.Version; VersionPolicy=$operation.VersionPolicy }
        $probe = Test-WhinsetPackageInstalled -Package $package -AcceptAgreements
        $storage = Get-WhinsetPlanStorage -Plan $Plan
        if ($storage.Layout -eq 'SplitRoots') {
            $discovery = Get-WhinsetPackageDiscovery -Package $package -Storage $storage -Probe $probe
            if ($package.Key -eq 'SysinternalsSuite') {
                $operation.Action = 'install'
                Set-WhinsetOperationRecord -State $State -OperationId $operation.Id -Status 'Pending' -Detail 'Verify or prepare the official Microsoft portable suite at the configured D: location.'
                $changed = $true
                continue
            }
            if ($discovery.Status -eq 'Installed' -and $discovery.Reusable) {
                if (Test-WhinsetNeedsManagedJava21Copy -PackageKey $package.Key -Storage $storage) {
                    $operation.Action = 'install'
                    $detail = 'The existing C: Java installation was preserved; preparing the verified D: Java 21 runtime.'
                    Set-WhinsetOperationRecord -State $State -OperationId $operation.Id -Status 'Pending' -Detail $detail
                    Write-WhinsetOperationProgress -Operation $operation -Status 'Pending'
                    $changed = $true
                    continue
                }
                if ($record.Attempts -gt 0 -and $operation.PlannedAction -eq 'install' -and $operation.InstallLocation) {
                    try { Assert-WhinsetPackageLocation -Key $package.Key -Location $operation.InstallLocation -Storage $storage }
                    catch {
                        $operation.Action = 'fail-review'
                        Set-WhinsetOperationRecord -State $State -OperationId $operation.Id -Status 'Blocked' -Error $_.Exception.Message -Phase Verification -InstallationStatus Existing -VerificationStatus Failed -ErrorDetails (ConvertTo-WhinsetErrorDetails -ErrorRecord $_ -Phase Verification) -RecoveryData ([pscustomobject]@{ Discovery=$discovery; ActualPath=$discovery.Path; DirectoryCompliance='WrongRequestedLocation' })
                        $changed = $true
                        continue
                    }
                }
                $operation.Action = 'none'
                Set-WhinsetOperationRecord -State $State -OperationId $operation.Id -Status 'AlreadyInstalled' -Detail ("Rechecked existing package; retained at {0}. {1}" -f $discovery.Path,$discovery.Detail) -ExitCode 0 -Phase Complete -InstallationStatus Existing -VerificationStatus Passed -RecoveryData ([pscustomobject]@{ Discovery=$discovery; ActualPath=$discovery.Path; DirectoryCompliance=$discovery.DirectoryCompliance; Management=$discovery.Management })
                Write-WhinsetOperationProgress -Operation $operation -Status AlreadyInstalled
            } elseif ($discovery.Status -eq 'Missing') {
                if ($operation.PlannedAction -eq 'none') {
                    $operation.Action = 'fail-review'
                    Set-WhinsetOperationRecord -State $State -OperationId $operation.Id -Status 'Blocked' -Error 'The existing application reviewed for retention is now missing. Generate a new plan before authorizing a replacement installation.'
                    $changed = $true
                    continue
                }
                # Prefer a supported D: target; otherwise use the native installer.
                $operation.Action = 'install'
                Set-WhinsetOperationRecord -State $State -OperationId $operation.Id -Status 'Pending' -Detail $(if($operation.InstallLocation){'Current discovery confirms this package is missing.'}else{'Package is missing; use the native vendor installation location.'})
            } else {
                $operation.Action = 'fail-review'
                Set-WhinsetOperationRecord -State $State -OperationId $operation.Id -Status 'Blocked' -Error ("Review {0}: {1}, location {2}. {3}" -f $package.Key,$discovery.Status,$discovery.DirectoryCompliance,$discovery.Detail) -RecoveryData ([pscustomobject]@{ Discovery=$discovery; ActualPath=$discovery.Path; DirectoryCompliance=$discovery.DirectoryCompliance })
                Write-WhinsetOperationProgress -Operation $operation -Status Blocked -ErrorText $discovery.Detail
            }
            $changed = $true
            continue
        }
        if ($probe.Installed -and ($package.VersionPolicy -ne 'pinned' -or $probe.VersionVerified)) {
            if ($record.Attempts -gt 0 -and $operation.PSObject.Properties['InstallLocation'] -and $operation.InstallLocation) {
                try {
                    Assert-WhinsetPackageLocation -Key $package.Key -Location $operation.InstallLocation -Storage (Get-WhinsetPlanStorage -Plan $Plan)
                } catch {
                    # A failed non-C install must not become AlreadyInstalled on
                    # retry merely because WinGet registered it somewhere else.
                    $operation.Action = 'install'
                    Set-WhinsetOperationRecord -State $State -OperationId $operation.Id -Status 'Failed' -Error $_.Exception.Message -Phase Verification -InstallationStatus Existing -VerificationStatus Failed -ErrorDetails (ConvertTo-WhinsetErrorDetails -ErrorRecord $_ -Phase Verification)
                    $changed = $true
                    continue
                }
            }
            $operation.Action = 'none'
            Set-WhinsetOperationRecord -State $State -OperationId $operation.Id -Status 'AlreadyInstalled' -Detail 'Rechecked immediately before elevation; no installer was started.' -ExitCode 0 -Phase Complete -InstallationStatus Existing -VerificationStatus Passed
            $changed = $true
        } elseif ($probe.Installed -and $package.VersionPolicy -eq 'pinned' -and -not $probe.VersionVerified) {
            $operation.Action = 'fail-conflict'
            Set-WhinsetOperationRecord -State $State -OperationId $operation.Id -Status 'Failed' -Error "Installed version differs from pinned $($package.Version). No upgrade or downgrade was attempted." -ExitCode $probe.ExitCode
            $changed = $true
        } elseif ($probe.Error) {
            Set-WhinsetOperationRecord -State $State -OperationId $operation.Id -Status 'Failed' -Error $probe.Error -ExitCode $probe.ExitCode
            $changed = $true
        } else {
            $operation.Action = 'install'
            Set-WhinsetOperationRecord -State $State -OperationId $operation.Id -Status 'Pending' -Detail 'Package is missing; install remains pending.'
            $changed = $true
        }
        } catch {
            $details=ConvertTo-WhinsetErrorDetails -ErrorRecord $_ -Phase Discovery
            Set-WhinsetOperationRecord -State $State -OperationId $operation.Id -Status Failed -Error $details.Message -Phase Discovery -InstallationStatus Unknown -VerificationStatus Failed -ErrorDetails $details
            Write-WhinsetRunEvent -RunDirectory $Paths.RunDirectory -Type 'operation.end' -Data @{OperationId=$operation.Id;Status='Failed';Phase='Discovery';Error=$details.Message;ErrorDetails=$details}
            Write-WhinsetOperationProgress -Operation $operation -Status Failed -ErrorText $details.Message -Phase Discovery
            $changed=$true
        }
    }
    if ($changed) { Save-WhinsetRunState -State $State -Paths $Paths }
}

function Invoke-WhinsetApplyPlanUnlocked {
    param([Parameter(Mandatory)]$Plan, [Parameter(Mandatory)][string]$StateRoot, [switch]$AcceptAgreements, [switch]$FreshRun)
    # Invoking apply (or choosing deployment in the launcher) is the action.
    # AcceptAgreements remains accepted for backwards-compatible callers.
    Assert-WhinsetSameUser -OriginalUserSid $Plan.Environment.UserSid -CurrentUserSid ([string](Get-WhinsetMachineIdentity).UserSid)
    Assert-WhinsetSameMachine -Plan $Plan
    $trust = Test-WhinsetPlanTrust -Plan $Plan
    if (-not $trust.Valid) { throw ('Plan validation failed: ' + ($trust.Errors -join ' ')) }
    if (@($Plan.Blockers).Count -gt 0) { throw ('Apply is blocked: ' + (@($Plan.Blockers) -join ' ')) }
    $environment = $Plan.Environment
    # A recovered plan retains its original snapshot; the current process token decides elevation.
    $isAdministrator = [bool](Test-WhinsetIsAdministrator)
    $applyStorage = Get-WhinsetPlanStorage -Plan $Plan
    if ($applyStorage.Enabled -and @($applyStorage.Bindings).Count -eq 0) { throw 'This plan has no volume identity binding. Generate a fresh online plan on the target Windows machine before applying; there is no C: fallback.' }
    if ($applyStorage.Enabled) { $StateRoot = Prepare-WhinsetStorageForApply -Plan $Plan -StateRoot $StateRoot }
    $barrier = $null
    if ($FreshRun) { $barrier = Get-WhinsetFreshRunBarrier -StateRoot $StateRoot -Environment $environment }
    $context = Get-WhinsetRunContext -Plan $Plan -Environment $environment -StateRoot $StateRoot -FreshRun:$FreshRun
    $paths = $context.Paths
    $state = $context.State
    if ($barrier) {
        $state.Status = 'AwaitingReboot'; $state.Detail = $barrier.Detail; $state.RebootRequired = $true
        $state | Add-Member -NotePropertyName RestartReason -NotePropertyValue $barrier.Reason -Force
        Save-WhinsetRunState -State $state -Paths $paths
        Write-WhinsetRunEvent -RunDirectory $paths.RunDirectory -Type 'run.reboot-gate' -Data @{ BootId=$state.BootId; Reason=$barrier.Reason; PreviousRunId=$barrier.PreviousRunId }
        Write-WhinsetEvent -Name 'restart.required' -RunId $state.RunId -Phase 'Gate' -Severity 'warning' -Data @{ Reason=$barrier.Reason; PreviousRunId=$barrier.PreviousRunId }
        $report = Write-WhinsetRunReport -Plan $Plan -State $state -Paths $paths
        return [pscustomobject][ordered]@{ ExitCode=[int]$script:WhinsetExitCodes.RebootRequired; Status='AwaitingReboot'; StopAll=$true; Error=$barrier.Detail; Plan=$Plan; State=$state; Paths=$paths; Report=$report }
    }
    if ($context.RebootGate) {
        Write-WhinsetRunEvent -RunDirectory $paths.RunDirectory -Type 'run.reboot-gate' -Data @{ BootId=$state.BootId }
        Write-WhinsetEvent -Name 'restart.required' -RunId $state.RunId -Phase 'Gate' -Severity 'warning' -Data @{ Reason='SameBootAwaitingReboot' }
        $report = Write-WhinsetRunReport -Plan $Plan -State $state -Paths $paths
        return [pscustomobject][ordered]@{ ExitCode=[int]$script:WhinsetExitCodes.RebootRequired; Status='AwaitingReboot'; Plan=$Plan; State=$state; Paths=$paths; Report=$report }
    }
    $state.Elevation.AlreadyElevated = $isAdministrator
    Write-WhinsetRunEvent -RunDirectory $paths.RunDirectory -Type 'run.start' -Data @{ RunId=$Plan.RunId; PlanHash=$Plan.PlanHash; UserSid=$environment.UserSid; IsAdministrator=$isAdministrator; PlannedIsAdministrator=[bool]$environment.IsAdministrator }

    if ($FreshRun) { Initialize-WhinsetFreshPackageState -Plan $Plan -State $state -Paths $paths }
    else { Invoke-WhinsetPackagePreflightRecheck -Plan $Plan -State $state -Paths $paths }
    $userPhase = Invoke-WhinsetOperationGraph -Plan $Plan -State $state -Paths $paths -Privilege 'user'
    if ($userPhase.StopAll) { return (Complete-WhinsetStoppedRun -Plan $Plan -State $state -Paths $paths -Phase 'user') }
    $statuses = @($state.Operations | ForEach-Object { $_.Status })
    if ($statuses -notcontains 'AwaitingReboot') {
        $elevatedActionable = @(Get-WhinsetActionableOperations -Plan $Plan -State $state | Where-Object { $_.Privilege -eq 'elevated' })
        $state.Elevation.Required = ($elevatedActionable.Count -gt 0)
        if ($elevatedActionable.Count -gt 0) {
            if ($isAdministrator) {
                $state.Elevation.AlreadyElevated = $true
                $state.Elevation.Attempted = $true
                Save-WhinsetRunState -State $state -Paths $paths
                Write-WhinsetRunEvent -RunDirectory $paths.RunDirectory -Type 'elevation.already-elevated'
                Write-WhinsetEvent -Name 'elevation.required' -RunId $state.RunId -Phase 'Elevation' -Data @{ UacPrompt=$false; AlreadyElevated=$true }
                $elevatedPhase = Invoke-WhinsetOperationGraph -Plan $Plan -State $state -Paths $paths -Privilege 'elevated'
                if ($elevatedPhase.StopAll) { return (Complete-WhinsetStoppedRun -Plan $Plan -State $state -Paths $paths -Phase 'elevated') }
            } else {
                $state.Elevation.Attempted = $true
                Save-WhinsetRunState -State $state -Paths $paths
                Write-WhinsetEvent -Name 'elevation.required' -RunId $state.RunId -Phase 'Elevation' -Data @{ UacPrompt=$true; AlreadyElevated=$false; ElevatedOperationCount=$elevatedActionable.Count }
                $elevation = Invoke-WhinsetElevation -Plan $Plan -Paths $paths
                if (-not $elevation.Granted) {
                    $state = Read-WhinsetRunState -Path $paths.StatePath
                    if ($elevation.Denied) { $state.Status = 'ElevationDenied' } else { $state.Status = 'CompletedWithFailures' }
                    if ($elevation.Denied) { $state.Detail = 'Administrator authorization was declined. No elevated operation was started.' }
                    else { $state.Detail = "Elevation failed before the worker started: $($elevation.Error)" }
                    $state.Elevation.Denied = [bool]$elevation.Denied
                    Save-WhinsetRunState -State $state -Paths $paths
                    if ($elevation.Denied) { Write-WhinsetEvent -Name 'elevation.denied' -RunId $state.RunId -Phase 'Elevation' -Severity 'error' -Message 'Administrator authorization was declined. No elevated operation was started.' }
                    if ($elevation.Denied) { Write-WhinsetRunEvent -RunDirectory $paths.RunDirectory -Type 'elevation.denied' -Data @{ Reason='Administrator authorization was declined'; ElevatedOperationCount=$elevatedActionable.Count } }
                    else { Write-WhinsetRunEvent -RunDirectory $paths.RunDirectory -Type 'elevation.failed' -Data @{ Reason='Elevation failed before the worker started'; Error=$elevation.Error } }
                    $report = Write-WhinsetRunReport -Plan $Plan -State $state -Paths $paths
                    if ($elevation.Denied) { $exitCode = [int]$script:WhinsetExitCodes.ElevationDenied }
                    else { $exitCode = [int]$script:WhinsetExitCodes.OperationFailed }
                    return [pscustomobject][ordered]@{ ExitCode=$exitCode; Status=$state.Status; StopAll=$true; Plan=$Plan; State=$state; Paths=$paths; Report=$report; Error=$elevation.Error }
                }
                $state = Read-WhinsetRunState -Path $paths.StatePath
                if (-not $elevation.Result -or ($elevation.Result.PSObject.Properties["Error"] -and $elevation.Result.Error)) {
                    $state = Read-WhinsetRunState -Path $paths.StatePath
                    $state.Status = "CompletedWithFailures"
                    $state.Detail = "Elevated worker did not complete cleanly: $($elevation.Error)"
                    Save-WhinsetRunState -State $state -Paths $paths
                    $report = Write-WhinsetRunReport -Plan $Plan -State $state -Paths $paths
                    return [pscustomobject][ordered]@{ ExitCode=[int]$script:WhinsetExitCodes.OperationFailed; Status=$state.Status; StopAll=$true; Plan=$Plan; State=$state; Paths=$paths; Report=$report; Error=$elevation.Error }
                }
                if ($elevation.Result.StopAll) { return (Complete-WhinsetStoppedRun -Plan $Plan -State $state -Paths $paths -Phase 'elevated') }
            }
        }
        $statuses = @($state.Operations | ForEach-Object { $_.Status })
        if ($statuses -notcontains 'AwaitingReboot') {
            # Installers update persistent PATH, not this original user's existing process environment.
            Update-WhinsetSessionPath
            $postUserPhase = Invoke-WhinsetOperationGraph -Plan $Plan -State $state -Paths $paths -Privilege 'user'
            if ($postUserPhase.StopAll) { return (Complete-WhinsetStoppedRun -Plan $Plan -State $state -Paths $paths -Phase 'post-install user') }
        }
    }

    $state = Read-WhinsetRunState -Path $paths.StatePath
    $statuses = @($state.Operations | ForEach-Object { $_.Status })
    if ($statuses -contains 'AwaitingReboot') {
        $state.Status = 'AwaitingReboot'
        $state.Detail = 'A restart is required. Restart Windows, then run whinset apply with the same options or whinset recover -Retry.'
        $exitCode = [int]$script:WhinsetExitCodes.RebootRequired
        Write-WhinsetEvent -Name 'restart.required' -RunId $state.RunId -Phase 'Final' -Severity 'warning' -Message 'Restart Windows, then run whinset recover -Retry.'
    } elseif ($statuses -contains 'Failed' -or $statuses -contains 'Blocked') {
        $state.Status = 'CompletedWithFailures'
        $state.Detail = 'One or more operations failed. Review operation errors and use whinset recover.'
        $exitCode = [int]$script:WhinsetExitCodes.OperationFailed
    } elseif ($statuses -contains 'Pending' -or $statuses -contains 'Running') {
        $state.Status = 'Incomplete'
        $state.Detail = 'Some operations did not run. Inspect blockers and retry.'
        $exitCode = [int]$script:WhinsetExitCodes.OperationFailed
    } else {
        $state.Status = 'Complete'
        $state.Detail = 'All selected operations completed or were verified as already present.'
        $exitCode = [int]$script:WhinsetExitCodes.Success
    }
    Save-WhinsetRunState -State $state -Paths $paths
    $report = Write-WhinsetRunReport -Plan $Plan -State $state -Paths $paths
    Write-WhinsetRunEvent -RunDirectory $paths.RunDirectory -Type 'run.end' -Data @{ Status=$state.Status; ExitCode=$exitCode }
    return [pscustomobject][ordered]@{ ExitCode=$exitCode; Status=$state.Status; Plan=$Plan; State=$state; Paths=$paths; Report=$report }
}

function Invoke-WhinsetApplyPlan {
    param([Parameter(Mandatory)]$Plan, [Parameter(Mandatory)][string]$StateRoot, [switch]$AcceptAgreements, [switch]$FreshRun)
    $mutexName = 'Local\Whinset-v2'
    if ($env:WHINSET_MUTEX_NAME) { $mutexName = [string]$env:WHINSET_MUTEX_NAME }
    $mutex = New-Object Threading.Mutex($false, $mutexName)
    $owned = $false
    $temporaryEnvironment = [ordered]@{}
    foreach ($name in @('TMP','TEMP','XDG_RUNTIME_DIR','FNM_MULTISHELL_PATH')) { $temporaryEnvironment[$name] = [Environment]::GetEnvironmentVariable($name,'Process') }
    try {
        try { $owned = $mutex.WaitOne(0) } catch [Threading.AbandonedMutexException] { $owned = $true }
        if (-not $owned) { throw 'Another Whinset apply is already running. Wait for it to finish before retrying.' }
        return (Invoke-WhinsetApplyPlanUnlocked -Plan $Plan -StateRoot $StateRoot -AcceptAgreements:$AcceptAgreements -FreshRun:$FreshRun)
    } finally {
        if ($owned) { try { $mutex.ReleaseMutex() } catch { } }
        $mutex.Dispose()
        foreach ($entry in $temporaryEnvironment.GetEnumerator()) { [Environment]::SetEnvironmentVariable($entry.Key,$entry.Value,'Process') }
    }
}
function Invoke-WhinsetApply {
    param(
        [string]$CatalogPath = '',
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
        [switch]$AcceptAgreements,
        [string]$StateDirectory = '',
        [string]$ExpectedReviewHash = '',
        [switch]$FreshRun
    )
    if (-not $CatalogPath) { $CatalogPath = Join-Path (Get-WhinsetRepositoryRoot) 'config\packages.json' }
    $sessionId = if ($FreshRun) { [guid]::NewGuid().ToString('N') } else { '' }
    $plan = New-WhinsetPlan -CatalogPath $CatalogPath -Profile $Profile -Package $Package -Exclude $Exclude -Group $Group -IncludePersonal:$IncludePersonal -SkipStoreApps:$SkipStoreApps -Stage $Stage -ConfigureEnvironment:$ConfigureEnvironment -DataRoot $DataRoot -Storage $Storage -AllowSystemInstall:$AllowSystemInstall -PythonVersion $PythonVersion -SkipCondaInit:$SkipCondaInit -EnableWsl:$EnableWsl -EnableDocker:$EnableDocker -DockerSmokeTest:$DockerSmokeTest -ApplicationsOnly:$ApplicationsOnly -MaxAttempts $MaxAttempts -InstallTimeoutSeconds $InstallTimeoutSeconds -AcceptAgreements -SessionId $sessionId
    if ($ExpectedReviewHash -and ($plan.Blockers.Count -or (Get-WhinsetReviewHash $plan) -cne $ExpectedReviewHash)) {
        throw 'ReviewChanged: Generate and review a fresh plan before deployment.'
    }
    if (-not $StateDirectory) {
        if ($plan.Storage.Enabled) { $StateDirectory = $plan.Storage.State }
        else { $StateDirectory = Get-WhinsetDefaultStateRoot }
    }
    return (Invoke-WhinsetApplyPlan -Plan $plan -StateRoot $StateDirectory -AcceptAgreements:$AcceptAgreements -FreshRun:$FreshRun)
}

function Find-WhinsetRunByRunId {
    param([Parameter(Mandatory)][string]$StateRoot, [Parameter(Mandatory)][string]$RunId)
    $runsRoot = Join-Path ([IO.Path]::GetFullPath($StateRoot)) 'runs'
    if (-not (Test-Path -LiteralPath $runsRoot)) { return $null }
    foreach ($directory in @(Get-ChildItem -LiteralPath $runsRoot -Directory -ErrorAction SilentlyContinue)) {
        $statePath = Join-Path $directory.FullName 'state.json'
        if (-not (Test-Path -LiteralPath $statePath)) { continue }
        try { $state = Read-WhinsetRunState -Path $statePath; if ([string]$state.RunId -eq $RunId) { return [pscustomobject]@{ Directory=$directory.FullName; StatePath=$statePath; PlanPath=(Join-Path $directory.FullName 'plan.json'); State=$state } } } catch { }
    }
    return $null
}

function Invoke-WhinsetResumeRun {
    param([Parameter(Mandatory)][string]$StateRoot, [Parameter(Mandatory)][string]$RunId)
    $found = Find-WhinsetRunByRunId -StateRoot $StateRoot -RunId $RunId
    if (-not $found) { throw "No Whinset run found for RunId '$RunId' under $StateRoot" }
    $stored = Read-WhinsetJsonFile -Path $found.PlanPath
    $plan = Get-WhinsetTrustedPlan -PlanPath $found.PlanPath -ExpectedPlanHash ([string]$stored.PlanHash)
    # A historical snapshot cannot establish today's platform/session/tool readiness.
    Assert-WhinsetApplyPrerequisites -Environment (Get-WhinsetEnvironmentSnapshot)
    return (Invoke-WhinsetApplyPlan -Plan $plan -StateRoot $StateRoot -AcceptAgreements)
}
