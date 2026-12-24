# Unified interface contract and versioned JSONL realtime event protocol.
# GUI and CLI consume the same contract; the file event sink is the realtime
# channel. Events are facts, never terminal rendering.
$script:WhinsetContractVersion = 1
$script:WhinsetEventProtocolVersion = 1
$script:WhinsetEventNames = @(
    'session.started','environment.checked','plan.generated','package.detected',
    'package.started','package.progress','package.completed','package.failed',
    'elevation.required','elevation.denied','restart.required',
    'cancellation.requested','session.completed'
)
$script:WhinsetContractItemStates = @(
    'Pending','Running','Verified','Reused','InstalledUnverified',
    'InstallFailed','Skipped','Blocked','AwaitingRestart','Cancelled'
)
$script:WhinsetEventSink = $null

function Set-WhinsetEventSink {
    param([AllowEmptyString()][string]$Path)
    if ([string]::IsNullOrWhiteSpace($Path)) { $script:WhinsetEventSink = $null; return }
    if ($Path -match '[\x00-\x08\x0b\x0c\x0e-\x1f]') { throw 'Invalid event path characters.' }
    $full = [IO.Path]::GetFullPath($Path)
    if ((Split-Path $full -Leaf) -cne 'events.jsonl') { throw 'The event sink must be named events.jsonl.' }
    $parent = Split-Path $full -Parent
    if (Test-Path -LiteralPath $full) { if ((Get-Item -LiteralPath $full -Force).Attributes -band [IO.FileAttributes]::ReparsePoint) { throw 'The event file must not be a symbolic link or reparse point.' } }
    if ($parent -and -not (Test-Path -LiteralPath $parent)) { New-Item -ItemType Directory -Path $parent -Force | Out-Null }
    $script:WhinsetEventSink = @{ Path = $full }
}

function Write-WhinsetEvent {
    param(
        [Parameter(Mandatory)][string]$Name,
        [AllowEmptyString()][string]$RunId = '',
        [AllowEmptyString()][string]$Phase = '',
        [AllowEmptyString()][string]$Severity = 'info',
        [AllowEmptyString()][string]$Message = '',
        [AllowNull()][hashtable]$Data = @{},
        [AllowNull()]$Progress = $null
    )
    if ($null -eq $script:WhinsetEventSink) { return }
    if ($Name -notin $script:WhinsetEventNames) { throw "Unknown event name: $Name" }
    if ($Severity -notin @('debug','info','warning','error')) { throw "Unknown event severity: $Severity" }
    $payload = [ordered]@{
        SchemaVersion = $script:WhinsetEventProtocolVersion
        Event = $Name
        RunId = $RunId
        Timestamp = Get-WhinsetTimestamp
        Phase = $Phase
        Severity = $Severity
        Message = (Protect-WhinsetLogText -Text $Message)
        Progress = $Progress
    }
    foreach ($key in @($Data.Keys | Sort-Object)) {
        $value = Protect-WhinsetLogField -Name ([string]$key) -Value $Data[$key]
        if ($null -ne $value -and -not ($value -is [string] -or $value -is [bool] -or $value -is [int32] -or $value -is [int64] -or $value -is [double] -or $value -is [System.Collections.IDictionary] -or $value -is [System.Management.Automation.PSCustomObject] -or $value -is [System.Collections.IEnumerable])) {
            $value = [string]$value
        }
        $payload[$key] = $value
    }
    try { Append-WhinsetJsonLine -Path $script:WhinsetEventSink.Path -Value ([pscustomobject]$payload) }
    catch {
        # Event logging must never break the run it observes.
        Write-Verbose ('Whinset event sink failure: ' + $_.Exception.Message)
    }
}

function Get-WhinsetCancellationPath {
    param([Parameter(Mandatory)][string]$RunDirectory)
    return (Join-Path $RunDirectory 'cancellation.json')
}

function Request-WhinsetCancellation {
    param([AllowEmptyString()][string]$StateRoot = '', [AllowEmptyString()][string]$RunId = '')
    if (-not $StateRoot) { $StateRoot = Get-WhinsetDefaultStateRoot }
    $StateRoot = [IO.Path]::GetFullPath($StateRoot)
    $runDirectory = $null
    if ($RunId) {
        $found = Find-WhinsetRunByRunId -StateRoot $StateRoot -RunId $RunId
        if (-not $found) { throw "No run found for RunId '$RunId' under $StateRoot" }
        $runDirectory = $found.Directory
    } else {
        $runDirectory = Get-WhinsetLatestRunDirectory -StateRoot $StateRoot
        if (-not $runDirectory) { throw 'No Whinset run is available to cancel.' }
        $state = Read-WhinsetRunState -Path (Join-Path $runDirectory 'state.json')
        $RunId = [string]$state.RunId
    }
    $cancellationPath = Get-WhinsetCancellationPath -RunDirectory $runDirectory
    if (Test-Path -LiteralPath $cancellationPath) {
        return [pscustomobject][ordered]@{ Ok = $true; AlreadyRequested = $true; RunId = $RunId; CancellationPath = $cancellationPath }
    }
    Write-WhinsetJsonFileAtomically -Path $cancellationPath -Value ([ordered]@{
        SchemaVersion = 1; RunId = $RunId; RequestedAt = Get-WhinsetTimestamp
        Note = 'Cooperative cancellation: Whinset stops scheduling new operations. An installer that is already running is left to finish; Whinset never force-kills installer processes.'
    })
    return [pscustomobject][ordered]@{ Ok = $true; AlreadyRequested = $false; RunId = $RunId; CancellationPath = $cancellationPath }
}

function Test-WhinsetCancellationRequested {
    param([Parameter(Mandatory)][string]$RunDirectory)
    return (Test-Path -LiteralPath (Get-WhinsetCancellationPath -RunDirectory $RunDirectory))
}

function Get-WhinsetContractItemState {
    param([Parameter(Mandatory)][string]$Status, [string]$InstallationStatus = '', [string]$VerificationStatus = '', [bool]$RunCanceled = $false)
    if ($RunCanceled -and $Status -in @('Pending','Running','Blocked')) { return 'Cancelled' }
    switch ($Status) {
        'AlreadyInstalled' { return 'Reused' }
        'Succeeded' { if ($VerificationStatus -eq 'Failed') { return 'InstalledUnverified' } else { return 'Verified' } }
        'Warning' { if ($VerificationStatus -eq 'Failed') { return 'InstalledUnverified' } else { return 'Verified' } }
        'AwaitingReboot' { return 'AwaitingRestart' }
        'Skipped' { return 'Skipped' }
        'Failed' { if ($InstallationStatus -in @('Installed','Existing')) { return 'InstalledUnverified' } else { return 'InstallFailed' } }
        'Blocked' { return 'Blocked' }
        'Running' { return 'Running' }
        default { return 'Pending' }
    }
}

function Get-WhinsetContractItem {
    param([Parameter(Mandatory)]$Item, [AllowEmptyString()][string]$Location = '', [bool]$RunCanceled = $false)
    $status = [string](Get-WhinsetStorageValue $Item 'Status' '')
    $installationStatus = [string](Get-WhinsetStorageValue $Item 'InstallationStatus' '')
    $verificationStatus = [string](Get-WhinsetStorageValue $Item 'VerificationStatus' '')
    $phase = [string](Get-WhinsetStorageValue $Item 'Phase' '')
    $failureReason = [string](Get-WhinsetStorageValue $Item 'Error' '')
    if (-not $failureReason) {
        $details = Get-WhinsetStorageValue $Item 'ErrorDetails' $null
        if ($details) { $failureReason = [string](Get-WhinsetStorageValue $details 'Message' '') }
    }
    return [pscustomobject][ordered]@{
        Id = [string](Get-WhinsetStorageValue $Item 'Id' '')
        Name = [string](Get-WhinsetStorageValue $Item 'Name' '')
        Kind = [string](Get-WhinsetStorageValue $Item 'Kind' '')
        State = (Get-WhinsetContractItemState -Status $status -InstallationStatus $installationStatus -VerificationStatus $verificationStatus -RunCanceled $RunCanceled)
        InstallationStatus = $installationStatus
        VerificationStatus = $verificationStatus
        Phase = $phase
        Location = $Location
        FailureReason = (Protect-WhinsetLogText -Text $failureReason)
        RestartRequired = [bool](Get-WhinsetStorageValue $Item 'RebootRequired' $false)
    }
}

function Get-WhinsetContractResult {
    param([Parameter(Mandatory)]$Summary, [AllowNull()]$Plan = $null)
    $exitCode = [int](Get-WhinsetStorageValue $Summary 'ExitCode' 0)
    $runCanceled = [bool]((Get-WhinsetStorageValue $Summary 'Results' @()) | Where-Object { [string](Get-WhinsetStorageValue $_ 'Status' '') -eq 'Canceled' })
    $state = Get-WhinsetStorageValue $Summary 'State' $null
    if ($state -and [string](Get-WhinsetStorageValue $state 'Status' '') -eq 'Canceled') { $runCanceled = $true }
    $locations = @{}
    if ($Plan) {
        foreach ($operation in @($Plan.Operations)) {
            $location = [string](Get-WhinsetStorageValue $operation 'InstallLocation' '')
            if ($location) { $locations[[string]$operation.Id] = $location }
        }
    }
    $items = @($Summary.Results | ForEach-Object {
        $id = [string](Get-WhinsetStorageValue $_ 'Id' '')
        $location = ''
        if ($locations.Contains($id)) { $location = $locations[$id] }
        Get-WhinsetContractItem -Item $_ -Location $location -RunCanceled $runCanceled
    })
    $counts = @{ Pending = 0; Running = 0; Verified = 0; Reused = 0; InstalledUnverified = 0; InstallFailed = 0; Skipped = 0; Blocked = 0; AwaitingRestart = 0; Cancelled = 0 }
    foreach ($item in $items) { if ($counts.Contains($item.State)) { $counts[$item.State] += 1 } }
    $environmentBlocked = ($exitCode -eq [int]$script:WhinsetExitCodes.Unhealthy)
    $errorText = [string](Get-WhinsetStorageValue $Summary 'Error' '')
    return [pscustomobject][ordered]@{
        ContractVersion = $script:WhinsetContractVersion
        EventProtocolVersion = $script:WhinsetEventProtocolVersion
        GeneratedAt = Get-WhinsetTimestamp
        Ok = ($exitCode -eq 0)
        ExitCode = $exitCode
        Status = [string](Get-WhinsetStorageValue $Summary 'Status' '')
        RestartRequired = ($exitCode -eq [int]$script:WhinsetExitCodes.RebootRequired)
        Cancelled = $runCanceled
        ElevationDenied = ($exitCode -eq [int]$script:WhinsetExitCodes.ElevationDenied)
        EnvironmentBlocked = $environmentBlocked
        FailureReason = (Protect-WhinsetLogText -Text $errorText)
        RunId = ''
        PlanHash = ''
        LogPath = ''
        Summary = [pscustomobject]$counts
        Items = $items
    }
}

function Get-WhinsetContractMetadata {
    return [pscustomobject][ordered]@{
        ContractVersion = $script:WhinsetContractVersion
        EventProtocolVersion = $script:WhinsetEventProtocolVersion
        WhinsetVersion = $script:WhinsetVersion
        Commands = @($script:WhinsetAllowedCommands)
        EventNames = @($script:WhinsetEventNames)
        ItemStates = @($script:WhinsetContractItemStates)
        ExitCodes = $script:WhinsetExitCodes
        EventSinkName = 'events.jsonl'
        EventFile = 'One JSON object per line, UTF-8 without BOM. Progress without a known percentage is {"Indeterminate":true}; a known integer percentage is {"Indeterminate":false,"Percent":N}.'
    }
}
