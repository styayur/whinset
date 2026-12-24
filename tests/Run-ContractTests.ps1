#requires -Version 5.1
# Contract and realtime event protocol tests. No real installers, Windows features or UAC prompts are used.
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
$root = Split-Path $PSScriptRoot -Parent
$testRoot = Join-Path ([IO.Path]::GetTempPath()) ('Whinset-contract-tests-' + [guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $testRoot -Force | Out-Null
$script:oldWhinsetMutexName = $env:WHINSET_MUTEX_NAME
$env:WHINSET_MUTEX_NAME = 'Local\Whinset-contract-tests-' + $PID + '-' + [guid]::NewGuid().ToString('N')
$script:WhinsetRoot = $root
. (Join-Path $root 'src/Configuration.ps1')
. (Join-Path $root 'src/SetupNewPC.Core.ps1')
Get-ChildItem -LiteralPath (Join-Path $root 'src/Whinset') -Filter '*.ps1' -File | Sort-Object Name | ForEach-Object { . $_.FullName }
$script:passed = 0
$script:failed = 0
$script:skipped = 0
$script:isWindowsHost = [Environment]::OSVersion.Platform -eq [PlatformID]::Win32NT
function Assert($Condition, [string]$Message = 'Assertion failed') { if (-not $Condition) { throw $Message } }
function Assert-Throws([scriptblock]$Action, [string]$Pattern = '*') {
    $caught = $false
    try { & $Action | Out-Null } catch { $caught = $true; Assert ($_.Exception.Message -like $Pattern) "Unexpected error: $_" }
    Assert $caught 'Expected an exception'
}
function Test([string]$Name, [scriptblock]$Action) {
    try { & $Action; $script:passed++; Write-Output "PASS $Name" }
    catch {
        if ($_.Exception.Data.Contains('WhinsetTestSkip')) {
            $script:skipped++; Write-Output "SKIP $Name : $($_.Exception.Message)"
        } else {
            $script:failed++; Write-Output "FAIL $Name : $_`n$($_.ScriptStackTrace)"
        }
    }
}
function Skip-Test([string]$Reason) {
    $exception = New-Object InvalidOperationException($Reason)
    $exception.Data['WhinsetTestSkip'] = $true
    throw $exception
}
function Clear-EventSink { Set-WhinsetEventSink -Path '' }
function Read-EventLines([string]$Path) {
    @((Get-Content -LiteralPath $Path -Encoding UTF8 | Where-Object { $_ -match '\S' } | ForEach-Object { $_ | ConvertFrom-Json }))
}
function New-FakeRun([string]$StateRoot, [string]$RunId, [string]$Status = 'Running') {
    $paths = Get-WhinsetRunPaths -StateRoot $StateRoot -PlanHash 'contracttest'
    if (-not (Test-Path -LiteralPath $paths.RunDirectory)) { New-Item -ItemType Directory -Path $paths.RunDirectory -Force | Out-Null }
    $state = [ordered]@{
        SchemaVersion = $script:WhinsetStateSchemaVersion; RunId = $RunId; PlanHash = 'contracttest'
        Status = $Status; ExitCode = $null; Detail = ''; CreatedAt = Get-WhinsetTimestamp; UpdatedAt = Get-WhinsetTimestamp
        MachineIdentity = [ordered]@{ ComputerName = 'test'; UserSid = 'S-1-5-18' }; OriginalUserSid = 'S-1-5-18'
        ElevatedUserSid = $null; BootId = ''; AgreementAcceptedAt = Get-WhinsetTimestamp
        Elevation = [ordered]@{ Required = $false; Attempted = $false; AlreadyElevated = $false; Denied = $false }
        RebootRequired = $false; Operations = @(); Summary = [ordered]@{ Pending = 0; Running = 0; Succeeded = 0; AlreadyInstalled = 0; Skipped = 0; Warning = 0; Failed = 0; AwaitingReboot = 0; Blocked = 0 }
        Paths = [ordered]@{ RunDirectory = $paths.RunDirectory; Plan = $paths.PlanPath; Events = $paths.EventsPath; Report = $paths.ReportPath }
    }
    Write-WhinsetJsonFileAtomically -Path $paths.StatePath -Value $state
    Set-WhinsetLatestRun -Paths $paths -RunId $RunId -PlanHash 'contracttest' -Status $Status
    return $paths
}

try {
    Test 'Event sink enforces the events.jsonl file name' {
        $dir = Join-Path $testRoot 'sink-name'
        New-Item -ItemType Directory -Path $dir -Force | Out-Null
        Assert-Throws { Set-WhinsetEventSink -Path (Join-Path $dir 'operations.jsonl') } '*events.jsonl*'
        Assert-Throws { Set-WhinsetEventSink -Path (Join-Path $dir 'EVENTS.JSONL') } '*events.jsonl*'
        Set-WhinsetEventSink -Path (Join-Path $dir 'events.jsonl')
        Assert ($null -ne $script:WhinsetEventSink) 'sink should be set'
        Assert ($script:WhinsetEventSink.Path -ieq (Join-Path $dir 'events.jsonl')) 'sink path should match'
        Clear-EventSink
        Assert ($null -eq $script:WhinsetEventSink) 'sink should be cleared'
    }
    Test 'Event sink rejects invalid path characters' {
        Assert-Throws { Set-WhinsetEventSink -Path ("D:\temp`0bad\events.jsonl") } '*Invalid event path*'
        Clear-EventSink
    }
    Test 'Events are valid JSON lines, UTF-8 without BOM, with protocol fields' {
        $dir = Join-Path $testRoot 'sink-lines'
        New-Item -ItemType Directory -Path $dir -Force | Out-Null
        $path = Join-Path $dir 'events.jsonl'
        Set-WhinsetEventSink -Path $path
        Write-WhinsetEvent -Name 'session.started' -RunId 'r1' -Phase 'Session' -Data @{ Zebra = 1; Alpha = 'a' }
        Write-WhinsetEvent -Name 'package.progress' -RunId 'r1' -Phase 'Installation' -Data @{ OperationId = 'op1' } -Progress ([ordered]@{ Indeterminate = $true })
        Clear-EventSink
        $bytes = [IO.File]::ReadAllBytes($path)
        Assert (-not ($bytes.Length -ge 3 -and $bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF)) 'event file must not start with a UTF-8 BOM'
        $lines = @((Get-Content -LiteralPath $path -Encoding UTF8 | Where-Object { $_ -match '\S' }))
        Assert ($lines.Count -eq 2) 'two events expected'
        $first = $lines[0] | ConvertFrom-Json
        Assert ([int]$first.SchemaVersion -eq [int]$script:WhinsetEventProtocolVersion) 'schema version'
        Assert ($first.Event -eq 'session.started' -and $first.RunId -eq 'r1' -and $first.Phase -eq 'Session' -and $first.Severity -eq 'info') 'common fields'
        Assert ($null -ne $first.Timestamp) 'timestamp'
        $keys = @($first.PSObject.Properties.Name)
        $zi = $keys.IndexOf('Zebra'); $ai = $keys.IndexOf('Alpha')
        Assert ($ai -ge 0 -and $zi -gt $ai) 'data keys must be sorted alphabetically'
        $second = $lines[1] | ConvertFrom-Json
        Assert ($second.Progress.Indeterminate -eq $true) 'indeterminate progress without a fabricated percentage'
    }
    Test 'Write-WhinsetEvent is a no-op without a sink and rejects unknown names' {
        Clear-EventSink
        $none = Join-Path $testRoot 'no-sink\events.jsonl'
        Write-WhinsetEvent -Name 'session.started' -Data @{ X = 1 }
        Assert (-not (Test-Path -LiteralPath $none)) 'no file may be created without a sink'
        $dir = Join-Path $testRoot 'sink-invalid'
        New-Item -ItemType Directory -Path $dir -Force | Out-Null
        Set-WhinsetEventSink -Path (Join-Path $dir 'events.jsonl')
        Assert-Throws { Write-WhinsetEvent -Name 'package.exploded' } '*Unknown event name*'
        Assert-Throws { Write-WhinsetEvent -Name 'session.started' -Severity 'fatal' } '*Unknown event severity*'
        Clear-EventSink
    }
    Test 'Non-primitive event data values are stringified' {
        $dir = Join-Path $testRoot 'sink-values'
        New-Item -ItemType Directory -Path $dir -Force | Out-Null
        $path = Join-Path $dir 'events.jsonl'
        Set-WhinsetEventSink -Path $path
        Write-WhinsetEvent -Name 'session.started' -Data @{ When = (Get-Date); Things = @('a','b'); Ok = $true }
        Clear-EventSink
        $first = (Read-EventLines $path)[0]
        Assert ($first.When -is [string]) 'datetime must be stringified'
        Assert ($first.Things.Count -eq 2) 'arrays stay arrays'
        Assert ($first.Ok -eq $true) 'booleans stay booleans'
    }
    Test 'Contract item states distinguish installation fact from verification' {
        Assert ((Get-WhinsetContractItemState -Status 'AlreadyInstalled') -eq 'Reused') 'AlreadyInstalled'
        Assert ((Get-WhinsetContractItemState -Status 'Succeeded' -VerificationStatus 'Succeeded') -eq 'Verified') 'Succeeded'
        Assert ((Get-WhinsetContractItemState -Status 'Succeeded' -VerificationStatus 'Failed') -eq 'InstalledUnverified') 'installer success is not verification'
        Assert ((Get-WhinsetContractItemState -Status 'Warning' -VerificationStatus 'Failed') -eq 'InstalledUnverified') 'Warning unverified'
        Assert ((Get-WhinsetContractItemState -Status 'AwaitingReboot') -eq 'AwaitingRestart') 'AwaitingReboot'
        Assert ((Get-WhinsetContractItemState -Status 'Failed' -InstallationStatus 'Installed') -eq 'InstalledUnverified') 'installed but operation failed'
        Assert ((Get-WhinsetContractItemState -Status 'Failed' -InstallationStatus '') -eq 'InstallFailed') 'plain failure'
        Assert ((Get-WhinsetContractItemState -Status 'Blocked') -eq 'Blocked') 'blocked'
        Assert ((Get-WhinsetContractItemState -Status 'Pending' -RunCanceled $true) -eq 'Cancelled') 'canceled pending'
        Assert ((Get-WhinsetContractItemState -Status 'Pending') -eq 'Pending') 'pending'
    }
    Test 'Contract result envelope maps exit codes, states and locations' {
        $summary = [pscustomobject]@{
            Ok = $false; ExitCode = 1; Status = 'CompletedWithFailures'; StopAll = $false
            Error = 'boom'; State = $null
            Results = @(
                [pscustomobject]@{ Id = 'op1'; Name = 'A'; Kind = 'package'; Status = 'Succeeded'; InstallationStatus = 'Installed'; VerificationStatus = 'Failed'; Phase = 'Verification'; Error = ''; RebootRequired = $false },
                [pscustomobject]@{ Id = 'op2'; Name = 'B'; Kind = 'package'; Status = 'Failed'; InstallationStatus = ''; VerificationStatus = ''; Phase = 'Installation'; Error = 'nope'; RebootRequired = $false },
                [pscustomobject]@{ Id = 'op3'; Name = 'C'; Kind = 'package'; Status = 'AlreadyInstalled'; InstallationStatus = 'Existing'; VerificationStatus = 'Succeeded'; Phase = 'Discovery'; Error = ''; RebootRequired = $false }
            )
        }
        $plan = [pscustomobject]@{ Operations = @([pscustomobject]@{ Id = 'op1'; InstallLocation = 'D:\apps\A' }) }
        $contract = Get-WhinsetContractResult -Summary $summary -Plan $plan
        Assert ($contract.ContractVersion -eq $script:WhinsetContractVersion) 'contract version'
        Assert ($contract.EventProtocolVersion -eq $script:WhinsetEventProtocolVersion) 'event protocol version'
        Assert ($contract.Ok -eq $false -and [int]$contract.ExitCode -eq 1) 'ok/exit code'
        Assert ($contract.RestartRequired -eq $false -and $contract.Cancelled -eq $false -and $contract.ElevationDenied -eq $false -and $contract.EnvironmentBlocked -eq $false) 'flags'
        Assert ($contract.FailureReason -eq 'boom') 'failure reason'
        $i1 = $contract.Items | Where-Object { $_.Id -eq 'op1' }
        Assert ($i1.State -eq 'InstalledUnverified' -and $i1.Location -eq 'D:\apps\A') 'op1 unverified with location'
        $i2 = $contract.Items | Where-Object { $_.Id -eq 'op2' }
        Assert ($i2.State -eq 'InstallFailed' -and $i2.FailureReason -eq 'nope') 'op2 failed'
        $i3 = $contract.Items | Where-Object { $_.Id -eq 'op3' }
        Assert ($i3.State -eq 'Reused') 'op3 reused'
        Assert ([int]$contract.Summary.InstalledUnverified -eq 1 -and [int]$contract.Summary.InstallFailed -eq 1 -and [int]$contract.Summary.Reused -eq 1) 'summary counts'
    }
    Test 'Contract envelope flags reboot, elevation denial and canceled runs' {
        $reboot = Get-WhinsetContractResult -Summary ([pscustomobject]@{ ExitCode = 3010; Status = 'AwaitingReboot'; Error = ''; Results = @() }) -Plan $null
        Assert ($reboot.RestartRequired -eq $true) 'reboot required'
        $denied = Get-WhinsetContractResult -Summary ([pscustomobject]@{ ExitCode = 4; Status = 'ElevationDenied'; Error = 'denied'; Results = @() }) -Plan $null
        Assert ($denied.ElevationDenied -eq $true) 'elevation denied'
        $canceled = Get-WhinsetContractResult -Summary ([pscustomobject]@{
            ExitCode = 3; Status = 'Canceled'; Error = ''
            State = [pscustomobject]@{ Status = 'Canceled' }
            Results = @([pscustomobject]@{ Id = 'op1'; Name = 'A'; Kind = 'package'; Status = 'Pending'; Error = '' })
        }) -Plan $null
        Assert ($canceled.Cancelled -eq $true) 'canceled flag'
        Assert (($canceled.Items | Where-Object { $_.Id -eq 'op1' }).State -eq 'Cancelled') 'pending becomes Cancelled on a canceled run'
    }
    Test 'Cancellation marker is idempotent and testable' {
        $stateRoot = Join-Path $testRoot 'state-root'
        New-Item -ItemType Directory -Path $stateRoot -Force | Out-Null
        $paths = New-FakeRun -StateRoot $stateRoot -RunId 'canceltest0001'
        Assert (-not (Test-WhinsetCancellationRequested -RunDirectory $paths.RunDirectory)) 'no marker initially'
        $first = Request-WhinsetCancellation -StateRoot $stateRoot -RunId 'canceltest0001'
        Assert ($first.Ok -eq $true -and $first.AlreadyRequested -eq $false) 'first request'
        $second = Request-WhinsetCancellation -StateRoot $stateRoot -RunId 'canceltest0001'
        Assert ($second.AlreadyRequested -eq $true) 'second request is idempotent'
        Assert (Test-WhinsetCancellationRequested -RunDirectory $paths.RunDirectory) 'marker visible'
        $marker = Read-WhinsetJsonFile -Path $first.CancellationPath
        Assert ($marker.RunId -eq 'canceltest0001') 'marker records the run id'
        Assert-Throws { Request-WhinsetCancellation -StateRoot $stateRoot -RunId 'missing99999' } '*No run found*'
    }
    Test 'Cancellation targets the latest run when no RunId is given' {
        $stateRoot = Join-Path $testRoot 'state-root-latest'
        New-Item -ItemType Directory -Path $stateRoot -Force | Out-Null
        $paths = New-FakeRun -StateRoot $stateRoot -RunId 'latestrun0001'
        $result = Request-WhinsetCancellation -StateRoot $stateRoot
        Assert ($result.RunId -eq 'latestrun0001') 'latest run used'
        Assert ((Split-Path $result.CancellationPath -Parent) -ieq $paths.RunDirectory) 'marker inside the run directory'
    }
    Test 'Contract metadata matches the module contract constants' {
        $meta = Get-WhinsetContractMetadata
        Assert ($meta.ContractVersion -eq $script:WhinsetContractVersion) 'version'
        Assert (@($meta.EventNames) -contains 'session.started' -and @($meta.EventNames).Count -eq @($script:WhinsetEventNames).Count) 'event names'
        Assert (@($meta.ItemStates).Count -eq @($script:WhinsetContractItemStates).Count) 'item states'
        Assert (@($meta.Commands) -contains 'cancel' -and @($meta.Commands) -contains 'contract') 'new commands listed'
        Assert ([int]$meta.ExitCodes.Canceled -eq 3 -and [int]$meta.ExitCodes.RebootRequired -eq 3010) 'exit codes'
        Assert ($meta.EventSinkName -eq 'events.jsonl') 'sink name'
    }
    Test 'CLI emits a paired session.started and session.completed event file' {
        if (-not $script:isWindowsHost) { Skip-Test 'Windows host required for the CLI child process' }
        $dir = Join-Path $testRoot 'cli-events'
        New-Item -ItemType Directory -Path $dir -Force | Out-Null
        $eventsPath = Join-Path $dir 'events.jsonl'
        $hostExe = (Get-Process -Id $PID).Path
        $output = & $hostExe -NoProfile -ExecutionPolicy Bypass -File (Join-Path $root 'whinset.ps1') contract -Json -EventsPath $eventsPath 2>&1 | Out-String
        Assert ($LASTEXITCODE -eq 0) "contract command should succeed: $output"
        $lines = Read-EventLines $eventsPath
        Assert ($lines.Count -ge 2) 'at least two session events'
        Assert ($lines[0].Event -eq 'session.started' -and $lines[0].Command -eq 'contract') 'first event'
        Assert ($lines[-1].Event -eq 'session.completed' -and [int]$lines[-1].ExitCode -eq 0) 'last event'
    }
    Test 'CLI plan run emits the plan event sequence in order' {
        if (-not $script:isWindowsHost) { Skip-Test 'Windows host required for the CLI child process' }
        $dir = Join-Path $testRoot 'cli-plan-events'
        New-Item -ItemType Directory -Path $dir -Force | Out-Null
        $eventsPath = Join-Path $dir 'events.jsonl'
        $hostExe = (Get-Process -Id $PID).Path
        $output = & $hostExe -NoProfile -ExecutionPolicy Bypass -File (Join-Path $root 'whinset.ps1') plan -Package Notepad3 -Json -EventsPath $eventsPath 2>&1 | Out-String
        Assert ($LASTEXITCODE -eq 0) "plan command should succeed: $output"
        $lines = Read-EventLines $eventsPath
        $names = @($lines | ForEach-Object { $_.Event })
        Assert ($names.IndexOf('session.started') -eq 0) 'session.started first'
        foreach ($name in @('environment.checked','plan.generated','session.completed')) { Assert ($names -contains $name) "missing $name" }
        Assert (($names.IndexOf('environment.checked') -lt $names.IndexOf('plan.generated')) -and ($names.IndexOf('plan.generated') -lt $names.IndexOf('session.completed'))) 'ordering'
        $generated = $lines | Where-Object { $_.Event -eq 'plan.generated' } | Select-Object -First 1
        Assert ($null -ne $generated.PlanHash) 'plan.generated carries the plan hash'
        Assert (@(@($lines) | Where-Object { [int]$_.SchemaVersion -ne [int]$script:WhinsetEventProtocolVersion }).Count -eq 0) 'all events share the protocol version'
    }
    Test 'CLI cancel command writes the marker and reports it in JSON' {
        if (-not $script:isWindowsHost) { Skip-Test 'Windows host required for the CLI child process' }
        $stateRoot = Join-Path $testRoot 'state-root-cli'
        New-Item -ItemType Directory -Path $stateRoot -Force | Out-Null
        $paths = New-FakeRun -StateRoot $stateRoot -RunId 'clirun0000001'
        $hostExe = (Get-Process -Id $PID).Path
        $output = & $hostExe -NoProfile -ExecutionPolicy Bypass -File (Join-Path $root 'whinset.ps1') cancel -Json -StateDirectory $stateRoot 2>&1 | Out-String
        Assert ($LASTEXITCODE -eq 0) "cancel command should succeed: $output"
        $json = ($output | ConvertFrom-Json)
        Assert ($json.Ok -eq $true -and $json.RunId -eq 'clirun0000001') 'cancel result'
        Assert ((Split-Path $json.CancellationPath -Parent) -ieq $paths.RunDirectory) 'marker path'
        Assert (Test-Path -LiteralPath $json.CancellationPath) 'marker exists'
    }
    Test 'CLI contract command exposes the contract metadata as JSON' {
        if (-not $script:isWindowsHost) { Skip-Test 'Windows host required for the CLI child process' }
        $hostExe = (Get-Process -Id $PID).Path
        $output = & $hostExe -NoProfile -ExecutionPolicy Bypass -File (Join-Path $root 'whinset.ps1') contract -Json 2>&1 | Out-String
        Assert ($LASTEXITCODE -eq 0) "contract command should succeed: $output"
        $json = ($output | ConvertFrom-Json)
        Assert ([int]$json.ContractVersion -eq [int]$script:WhinsetContractVersion) 'contract version'
        Assert ([int]$json.EventProtocolVersion -eq [int]$script:WhinsetEventProtocolVersion) 'event protocol version'
        Assert ($json.WhinsetVersion -eq $script:WhinsetVersion) 'whinset version'
    }
} finally {
    Clear-EventSink
    if ($null -ne $script:oldWhinsetMutexName) { $env:WHINSET_MUTEX_NAME = $script:oldWhinsetMutexName } else { Remove-Item Env:WHINSET_MUTEX_NAME -ErrorAction SilentlyContinue }
}
Write-Output ''
Write-Output "Whinset contract tests: $script:passed passed, $script:failed failed, $script:skipped skipped."
if ($script:failed -gt 0) { exit 1 }
exit 0
