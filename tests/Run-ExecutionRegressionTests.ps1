#requires -Version 5.1
param([string]$EvidencePath = '')
# Deterministic orchestration regression tests. Windows identity, ACLs, RunAs,
# installers and persistent environment changes are simulated. The real planner,
# operation graph, state files, worker, nonce checks and recovery entrypoint run.
# These checks do not replace interactive Windows UAC/reboot acceptance.
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
$root = Split-Path $PSScriptRoot -Parent
$script:WhinsetRoot = $root
. (Join-Path $root 'src/Configuration.ps1')
. (Join-Path $root 'src/SetupNewPC.Core.ps1')
Get-ChildItem -LiteralPath (Join-Path $root 'src/Whinset') -Filter '*.ps1' -File | Sort-Object Name | ForEach-Object { . $_.FullName }
$script:productionCondaOperation = (Get-Command Invoke-WhinsetCondaOperation).ScriptBlock
$script:productionHashFile = (Get-Command Get-WhinsetHashFile).ScriptBlock

$script:testRoot = Join-Path ([IO.Path]::GetTempPath()) ('Whinset-execution-' + [guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $script:testRoot -Force | Out-Null
$results = New-Object Collections.Generic.List[object]
$catalogPath = Join-Path $root 'config/packages.json'
$catalog = Read-WhinsetCatalog -Path $catalogPath
$chatGptId = [string](@($catalog.Packages | Where-Object Key -eq 'ChatGPT')[0]).Id
$elevatedTimeoutId = [string](@($catalog.Packages | Where-Object Key -eq 'OpenJDK21')[0]).Id

function Assert($Value, [string]$Message = 'Assertion failed') { if (-not $Value) { throw $Message } }
function Reset-ExecutionSimulation {
    $script:liveAdministrator = $false
    $script:workerActive = $false
    $script:timeoutPackageId = ''
    $script:stopConfiguration = ''
    $script:corruptResult = ''
    $script:installed = @{}
    $script:installCalls = New-Object Collections.Generic.List[string]
    $script:configurationCalls = New-Object Collections.Generic.List[string]
    $script:executionEvents = New-Object Collections.Generic.List[string]
    $script:elevationCalls = 0
    $script:pathRefreshes = 0
    $script:aclChecks = 0
    $script:activePaths = $null
}
function Test([string]$Name, [scriptblock]$Action) {
    Reset-ExecutionSimulation
    try {
        & $Action
        $results.Add([pscustomobject]@{ Name=$Name; Status='PASS'; Detail='' })
        Write-Output "PASS $Name"
    } catch {
        $results.Add([pscustomobject]@{ Name=$Name; Status='FAIL'; Detail=[string]$_ })
        Write-Output "FAIL $Name : $_`n$($_.ScriptStackTrace)"
    }
}
function Get-WhinsetMachineIdentity { return [pscustomobject]@{ ComputerName='EXECUTION-TEST'; UserSid='S-1-5-21-EXECUTION-TEST' } }
function Get-WhinsetBootId { return 'execution-test-boot' }
function Test-WhinsetIsAdministrator { return $script:liveAdministrator }
# The live platform/tool provider is mocked together with the execution boundary.
function Get-WhinsetEnvironmentSnapshot { return $script:executionLiveEnvironment }

# Platform-neutral paths are isolated to this suite's temporary directory.
# Native ACL/path protections continue to be tested by Run-HardeningTests.ps1.
function Get-WhinsetRunPaths {
    param([string]$StateRoot, [string]$PlanHash)
    $stateRootPath = [IO.Path]::GetFullPath($StateRoot)
    $testPrefix = [IO.Path]::GetFullPath($script:testRoot) + [IO.Path]::DirectorySeparatorChar
    if (-not $stateRootPath.StartsWith($testPrefix, [StringComparison]::OrdinalIgnoreCase)) { throw 'Test state path escaped its temporary root.' }
    if ($PlanHash -cnotmatch '^[a-f0-9]{64}$') { throw 'Unexpected test plan hash.' }
    $runDirectory = Join-Path (Join-Path $stateRootPath 'runs') $PlanHash
    return [pscustomobject]@{
        StateRoot=$stateRootPath; RunDirectory=$runDirectory
        PlanPath=(Join-Path $runDirectory 'plan.json'); StatePath=(Join-Path $runDirectory 'state.json')
        EventsPath=(Join-Path $runDirectory 'operations.jsonl'); ReportPath=(Join-Path $runDirectory 'report.json')
        ElevatedResultPath=(Join-Path $runDirectory 'elevated-result.json')
        ElevationRequestPath=(Join-Path $runDirectory 'elevation-request.json')
        LatestPath=(Join-Path $stateRootPath 'latest.json')
    }
}
function Initialize-WhinsetPrivateRunDirectory { param($Path) New-Item -ItemType Directory -Path $Path -Force | Out-Null }
function Assert-WhinsetPrivatePath {
    param($Path, $UserSid)
    $script:aclChecks++
    Assert (Test-Path -LiteralPath $Path) 'Worker checked a missing fixture path.'
    # 2.4 path checks no longer require an ACL owner. Same-user elevation has
    # separate nonce/state/identity assertions below.
    if ($UserSid) { Assert ($UserSid -eq (Get-WhinsetMachineIdentity).UserSid) 'Worker checked the wrong fixture identity.' }
}
function Update-WhinsetSessionPath {
    $script:pathRefreshes++
    $script:executionEvents.Add('path-refreshed')
}
function Test-WhinsetPackageInstalled {
    param($Package, [switch]$AcceptAgreements)
    $key = "$($Package.Source):$($Package.Id)"
    $present = $script:installed.ContainsKey($key)
    return [pscustomobject]@{ Installed=$present; VersionVerified=$present; Error=''; ExitCode=$(if ($present) { 0 } else { -1978335212 }) }
}
function Invoke-WhinsetExternalCommand {
    param($FilePath, $ArgumentList, $TimeoutSeconds, $WorkingDirectory)
    if ($FilePath -ne 'winget.exe' -or $ArgumentList[0] -ne 'install') { throw "Unexpected external command: $FilePath $($ArgumentList -join ' ')" }
    $idPosition = [array]::IndexOf($ArgumentList, '--id')
    $sourcePosition = [array]::IndexOf($ArgumentList, '--source')
    if ($idPosition -lt 0 -or $sourcePosition -lt 0) { throw 'Installer did not use an exact package identity.' }
    $id = [string]$ArgumentList[$idPosition + 1]
    $source = [string]$ArgumentList[$sourcePosition + 1]
    $script:installCalls.Add($id)
    $script:executionEvents.Add('install:' + $id)
    if ($id -eq $script:timeoutPackageId) { return [pscustomobject]@{ Success=$false; ExitCode=-1; TimedOut=$true; Output=''; Error='Simulated installer timeout' } }
    $script:installed["$($source):$id"] = $true
    return [pscustomobject]@{ Success=$true; ExitCode=0; TimedOut=$false; Output='Simulated installation completed'; Error='' }
}
function Invoke-TestConfiguration {
    param([string]$Id, [switch]$UserOperation)
    $script:configurationCalls.Add($Id)
    $script:executionEvents.Add($Id)
    if ($UserOperation -and $script:pathRefreshes -eq 0) { throw 'Post-install user configuration ran before the original process PATH was refreshed.' }
    if ($Id -eq $script:stopConfiguration) { return (New-WhinsetOperationResult -Status Failed -Error 'Simulated configuration stop' -StopAll) }
    return (New-WhinsetOperationResult -Status Succeeded -ExitCode 0 -Detail 'Simulated configuration completed')
}
function Invoke-WhinsetGitLfsOperation { Invoke-TestConfiguration 'config:git-lfs' -UserOperation }
function Invoke-WhinsetUvOperation { Invoke-TestConfiguration 'config:uv-python' -UserOperation }
function Invoke-WhinsetCondaOperation { param($Plan) Invoke-TestConfiguration 'config:conda' -UserOperation }
function Invoke-WhinsetGoOperation { Invoke-TestConfiguration 'config:go' -UserOperation }
function Invoke-WhinsetRustOperation { Invoke-TestConfiguration 'config:rust' -UserOperation }
function Invoke-WhinsetJavaHomeOperation { Invoke-TestConfiguration 'config:java-home' }

function Start-Process {
    param($FilePath, $ArgumentList, $Verb, $WindowStyle, [switch]$Wait, [switch]$PassThru, $ErrorAction)
    Assert ($Verb -eq 'RunAs' -and $Wait -and $PassThru) 'Unexpected elevation transport contract.'
    $script:elevationCalls++
    $script:executionEvents.Add('elevation-requested')
    $request = Read-WhinsetJsonFile -Path $script:activePaths.ElevationRequestPath
    $originalAdministrator = $script:liveAdministrator
    $script:liveAdministrator = $true
    $script:workerActive = $true
    try {
        $workerResult = Invoke-WhinsetElevatedWorker -PlanPath $request.PlanPath -PlanHash $request.PlanHash -Nonce $request.Nonce
    } finally {
        $script:liveAdministrator = $originalAdministrator
        $script:workerActive = $false
    }
    $processExit = [int]$workerResult.ExitCode
    switch ($script:corruptResult) {
        'nonce' { $workerResult.Nonce = '0' * 32 }
        'missing-stop' { $workerResult.PSObject.Properties.Remove('StopAll') }
        'string-stop' { $workerResult.StopAll = 'false' }
        'stop-success' { $workerResult.StopAll = $true; $workerResult.ExitCode = 0; $processExit = 0 }
    }
    if ($script:corruptResult) { Write-WhinsetJsonFileAtomically -Path $script:activePaths.ElevatedResultPath -Value $workerResult }
    $script:executionEvents.Add('worker-returned')
    return [pscustomobject]@{ ExitCode=$processExit }
}

function New-ExecutionFixture {
    param([string]$Name, [bool]$PlanWasAdministrator = $false, [string]$Profile = 'Custom', [bool]$ConfigureEnvironment = $true, [switch]$IncludeChatGpt)
    $environment = [pscustomobject]@{
        Caption='Windows 11 simulated execution fixture'; OsVersion='10.0.26100'; BuildNumber=26100; ProductType=1; IsWindows11=$true
        PowerShellVersion='5.1'; PowerShellEdition='Desktop'; Is64BitProcess=$true; Architecture='x64'
        IsAdministrator=$PlanWasAdministrator; ComputerName='EXECUTION-TEST'; UserSid='S-1-5-21-EXECUTION-TEST'
        UserProfile=$script:testRoot; LocalAppData=$script:testRoot; Temp=$script:testRoot
        WingetAvailable=$true; WingetVersion='1.9.0'; WingetVersionOk=$true; PendingReboot=@(); Blockers=@(); Warnings=@(); BootId='execution-test-boot'
    }
    $script:executionLiveEnvironment = $environment
    $extraPackages = @()
    if ($ConfigureEnvironment) { $extraPackages += @('GitLFS','Go','OpenJDK21') }
    if ($IncludeChatGpt) { $extraPackages += 'ChatGPT' }
    $plan = New-WhinsetPlan -CatalogPath $catalogPath -Profile $Profile -Package $extraPackages -ConfigureEnvironment:$ConfigureEnvironment -Offline -Environment $environment
    $stateRoot = Join-Path $script:testRoot $Name
    $paths = Get-WhinsetRunPaths -StateRoot $stateRoot -PlanHash $plan.PlanHash
    $script:activePaths = $paths
    return [pscustomobject]@{ Plan=$plan; StateRoot=$stateRoot; Paths=$paths }
}
function Save-InterruptedFixture {
    param($Fixture)
    $context = Get-WhinsetRunContext -Plan $Fixture.Plan -Environment $Fixture.Plan.Environment -StateRoot $Fixture.StateRoot
    $context.State.Status = 'CompletedWithFailures'
    $context.State.Operations[0].Status = 'Failed'
    $context.State.Operations[0].Error = 'Simulated interruption before recovery'
    Save-WhinsetRunState -State $context.State -Paths $context.Paths
}

# Execute the actual Conda function separately from the graph's orchestration
# doubles. Only Windows storage and the external conda process are substituted.
function Invoke-CondaRuntimeFixture {
    param([bool]$SkipCondaInit=$true, [AllowNull()]$HostProfile=$null,
        [switch]$MissingHostProfile, [switch]$FailProfileHash, [string]$FailureCommand='')
    $priorProfile=Get-Variable -Name PROFILE -Scope Global -ErrorAction SilentlyContinue
    $priorValue=if ($priorProfile) { $priorProfile.Value } else { $null }
    $calls=New-Object 'Collections.Generic.List[string]'
    $condaPlan=[pscustomobject]@{Request=[pscustomobject]@{SkipCondaInit=$SkipCondaInit}}
    function Get-WhinsetPlanStorage { param($Plan) [pscustomobject]@{Enabled=$false} }
    function Find-WhinsetCondaExecutable { param($Plan) 'fixture-conda.exe' }
    function Get-WhinsetHashFile {
        param($Path)
        if ($FailProfileHash) { throw 'Fixture profile snapshot is unreadable.' }
        & $script:productionHashFile -Path $Path
    }
    function Invoke-WhinsetExternalCommand {
        param($FilePath,$ArgumentList,$TimeoutSeconds)
        Assert ($FilePath -eq 'fixture-conda.exe') 'Unexpected external command in Conda fixture.'
        $calls.Add(($ArgumentList -join ' '))
        $success=($ArgumentList[0] -ne $FailureCommand)
        [pscustomobject]@{Success=$success;ExitCode=$(if($success){0}else{29});TimedOut=$false;Output='conda fixture output';Error=$(if($success){''}else{'fixture command failure'})}
    }
    function Invoke-ProfileShadowingCaller {
        param([string]$Profile='Custom')
        & $script:productionCondaOperation -Plan $condaPlan
    }
    try {
        if ($MissingHostProfile) { Remove-Variable -Name PROFILE -Scope Global -Force -ErrorAction SilentlyContinue }
        else { Set-Variable -Name PROFILE -Scope Global -Value $HostProfile -Force }
        $operation=Invoke-ProfileShadowingCaller -Profile Custom
        return [pscustomobject]@{Operation=$operation;Calls=@($calls.ToArray())}
    } finally {
        if ($priorProfile) { Set-Variable -Name PROFILE -Scope Global -Value $priorValue -Force }
        else { Remove-Variable -Name PROFILE -Scope Global -Force -ErrorAction SilentlyContinue }
    }
}

try {
    Test 'User installer timeout stops the run before UAC and is not retried by a later phase' {
        $fixture = New-ExecutionFixture -Name 'user-timeout' -Profile Minimal -ConfigureEnvironment $false -IncludeChatGpt
        $script:timeoutPackageId = $chatGptId
        $result = Invoke-WhinsetApplyPlanUnlocked -Plan $fixture.Plan -StateRoot $fixture.StateRoot -AcceptAgreements
        Assert ($result.ExitCode -eq 1 -and $result.StopAll) 'Timeout was not reported as a stopped run.'
        Assert ($script:elevationCalls -eq 0) 'An elevated phase started after the user timeout.'
        Assert ($script:installCalls.Count -eq 1 -and $script:installCalls[0] -eq $chatGptId) 'A later installer or automatic retry ran after timeout.'
        Assert ($script:pathRefreshes -eq 0) 'Execution entered the post-install user phase.'
    }
    Test 'Already-elevated installer timeout prevents pending user configuration' {
        $fixture = New-ExecutionFixture -Name 'elevated-timeout' -PlanWasAdministrator $true
        $script:liveAdministrator = $true
        $script:timeoutPackageId = $elevatedTimeoutId
        $result = Invoke-WhinsetApplyPlanUnlocked -Plan $fixture.Plan -StateRoot $fixture.StateRoot -AcceptAgreements
        Assert ($result.ExitCode -eq 1 -and $result.StopAll)
        Assert ($script:elevationCalls -eq 0)
        Assert (-not $script:configurationCalls.Contains('config:git-lfs')) 'User configuration ran after the elevated timeout.'
        Assert ($script:pathRefreshes -eq 0)
        Assert ($script:installCalls[$script:installCalls.Count - 1] -eq $elevatedTimeoutId) 'Another installer started after the timed-out installer.'
    }
    Test 'Worker stop-all survives the real request/result nonce chain and stops later phases' {
        $fixture = New-ExecutionFixture -Name 'worker-timeout'
        $script:timeoutPackageId = $elevatedTimeoutId
        $result = Invoke-WhinsetApplyPlanUnlocked -Plan $fixture.Plan -StateRoot $fixture.StateRoot -AcceptAgreements
        $request = Read-WhinsetJsonFile -Path $fixture.Paths.ElevationRequestPath
        $workerResult = Read-WhinsetJsonFile -Path $fixture.Paths.ElevatedResultPath
        Assert ($result.ExitCode -eq 1 -and $result.StopAll)
        Assert ($workerResult.StopAll -and $workerResult.Nonce -ceq $request.Nonce -and $workerResult.PlanHash -eq $fixture.Plan.PlanHash)
        Assert ($script:elevationCalls -eq 1 -and $script:aclChecks -ge 4)
        Assert (-not $script:configurationCalls.Contains('config:git-lfs'))
        Assert ($script:pathRefreshes -eq 0)
        Assert (Test-Path -LiteralPath (Join-Path $fixture.Paths.RunDirectory ('elevation-consumed-' + $request.Nonce))) 'Worker did not claim the request nonce.'
    }
    foreach ($corruption in @('nonce','missing-stop','string-stop','stop-success')) {
        Test "Worker result corruption fails closed before user configuration: $corruption" {
            $fixture = New-ExecutionFixture -Name ('invalid-' + $corruption)
            $script:corruptResult = $corruption
            $result = Invoke-WhinsetApplyPlanUnlocked -Plan $fixture.Plan -StateRoot $fixture.StateRoot -AcceptAgreements
            Assert ($result.ExitCode -eq 1 -and $result.Error) 'Invalid result was accepted.'
            Assert (-not $script:configurationCalls.Contains('config:git-lfs')) 'User configuration ran with an invalid worker result.'
            Assert ($script:pathRefreshes -eq 0)
            if ($corruption -eq 'nonce') { Assert ($result.Error -like '*nonce*') }
            else { Assert ($result.Error -like '*stop-all*') }
        }
    }
    Test 'Recovery uses the live standard-user token and refreshes PATH before user configuration' {
        $fixture = New-ExecutionFixture -Name 'recover-as-user' -PlanWasAdministrator $true
        Save-InterruptedFixture -Fixture $fixture
        $script:liveAdministrator = $false
        $result = Invoke-WhinsetResumeRun -StateRoot $fixture.StateRoot -RunId $fixture.Plan.RunId
        Assert ($result.ExitCode -eq 0) "Recovery failed: $($result.State.Detail)"
        Assert ($script:elevationCalls -eq 1) 'A historical administrator snapshot bypassed the current UAC boundary.'
        Assert ($result.Plan.Environment.IsAdministrator) 'Recovery rewrote the historical plan snapshot.'
        Assert ($script:pathRefreshes -eq 1)
        $events = @($script:executionEvents.ToArray())
        $workerIndex = [array]::IndexOf($events, 'worker-returned')
        $refreshIndex = [array]::IndexOf($events, 'path-refreshed')
        $gitIndex = [array]::IndexOf($events, 'config:git-lfs')
        Assert ($workerIndex -ge 0 -and $refreshIndex -gt $workerIndex -and $gitIndex -gt $refreshIndex) 'PATH refresh did not occur between worker completion and user configuration.'
    }
    Test 'Recovery uses the live administrator token without requesting another UAC' {
        $fixture = New-ExecutionFixture -Name 'recover-as-admin' -PlanWasAdministrator $false
        Save-InterruptedFixture -Fixture $fixture
        $script:liveAdministrator = $true
        $result = Invoke-WhinsetResumeRun -StateRoot $fixture.StateRoot -RunId $fixture.Plan.RunId
        Assert ($result.ExitCode -eq 0)
        Assert ($script:elevationCalls -eq 0 -and $result.State.Elevation.AlreadyElevated) 'Recovery used the stale unelevated snapshot.'
        Assert (-not $result.Plan.Environment.IsAdministrator) 'Recovery rewrote the historical plan snapshot.'
        Assert ($script:configurationCalls.Contains('config:git-lfs') -and $script:pathRefreshes -eq 1)
    }
    Test 'Recovery rechecks current prerequisites before changing saved state or starting installers' {
        $fixture = New-ExecutionFixture -Name 'recover-not-ready'
        Save-InterruptedFixture -Fixture $fixture
        $before = Get-WhinsetHashFile -Path $fixture.Paths.StatePath
        $script:executionLiveEnvironment.Blockers = @('Fixture current desktop or WinGet is not ready.')
        $caught = $false
        try { Invoke-WhinsetResumeRun -StateRoot $fixture.StateRoot -RunId $fixture.Plan.RunId | Out-Null }
        catch { $caught=$true; Assert ($_.Exception.Message -like '*current desktop or WinGet*') ([string]$_) }
        Assert $caught 'Recovery ignored the live prerequisite failure.'
        Assert ((Get-WhinsetHashFile -Path $fixture.Paths.StatePath) -ceq $before) 'Recovery changed state before platform readiness was established.'
        Assert ($script:installCalls.Count -eq 0 -and $script:elevationCalls -eq 0) 'Recovery began work despite unavailable prerequisites.'
    }
    Test 'A stop in the post-install user phase is retained in the final result' {
        $fixture = New-ExecutionFixture -Name 'post-user-stop'
        $script:stopConfiguration = 'config:git-lfs'
        $result = Invoke-WhinsetApplyPlanUnlocked -Plan $fixture.Plan -StateRoot $fixture.StateRoot -AcceptAgreements
        Assert ($result.ExitCode -eq 1 -and $result.StopAll)
        Assert ($script:configurationCalls.Contains('config:git-lfs'))
        Assert (-not $script:configurationCalls.Contains('config:go')) 'A later user configuration ran after stop-all.'
        Assert ($result.State.Detail -like '*post-install user*')
    }
    Test 'Real Conda configuration ignores a caller Profile parameter and never reads profiles when init is skipped' {
        $script:condaProfileReads=0
        $hostProfile=[pscustomobject]@{}
        $hostProfile | Add-Member -MemberType ScriptProperty -Name CurrentUserAllHosts -Value { $script:condaProfileReads++;throw 'Profile must not be read when init is skipped.' }
        $result=Invoke-CondaRuntimeFixture -SkipCondaInit $true -HostProfile $hostProfile -FailProfileHash
        Assert ($result.Operation.Status -eq 'Succeeded')
        Assert (($result.Calls -join '|') -eq 'config --set auto_activate_base false|--version')
        Assert ($script:condaProfileReads -eq 0 -and $null -eq $result.Operation.RecoveryData.ProfilePath -and $null -eq $result.Operation.RecoveryData.PriorProfileSha256)
        Assert (-not $result.Operation.RecoveryData.ProfileSnapshotError)
    }
    Test 'Real Conda init uses the global host profile and records its actual prior file hash' {
        $path=Join-Path $script:testRoot 'conda global profile.ps1'
        Write-WhinsetTextFile -Path $path -Text "# fixture profile`n"
        $before=Get-WhinsetHashFile -Path $path
        $hostProfile='fixture current host profile' | Add-Member -NotePropertyName CurrentUserAllHosts -NotePropertyValue $path -PassThru
        $result=Invoke-CondaRuntimeFixture -SkipCondaInit $false -HostProfile $hostProfile
        Assert ($result.Operation.Status -eq 'Succeeded')
        Assert (($result.Calls -join '|') -eq 'init powershell|config --set auto_activate_base false|--version')
        Assert ($result.Operation.RecoveryData.ProfilePath -eq $path -and $result.Operation.RecoveryData.PriorProfileSha256 -eq $before)
        Assert ((Get-WhinsetHashFile -Path $path) -eq $before) 'Conda fixture modified the profile.'
    }
    Test 'Real Conda init works with an absent global profile or a plain string without profile properties' {
        foreach ($missing in @($false,$true)) {
            $result=Invoke-CondaRuntimeFixture -SkipCondaInit $false -HostProfile 'plain-string-profile' -MissingHostProfile:$missing
            Assert ($result.Operation.Status -eq 'Succeeded')
            Assert (($result.Calls -join '|') -eq 'init powershell|config --set auto_activate_base false|--version')
            Assert ($null -eq $result.Operation.RecoveryData.ProfilePath -and $result.Operation.RecoveryData.ProfileSnapshotError)
        }
    }
    Test 'An unreadable optional profile snapshot is recorded without blocking real Conda configuration' {
        $path=Join-Path $script:testRoot 'conda unreadable profile.ps1'
        Write-WhinsetTextFile -Path $path -Text "# fixture profile`n"
        $hostProfile='fixture profile' | Add-Member -NotePropertyName CurrentUserAllHosts -NotePropertyValue $path -PassThru
        $result=Invoke-CondaRuntimeFixture -SkipCondaInit $false -HostProfile $hostProfile -FailProfileHash
        Assert ($result.Operation.Status -eq 'Succeeded' -and $result.Calls.Count -eq 3)
        Assert ($result.Operation.RecoveryData.ProfilePath -eq $path -and $null -eq $result.Operation.RecoveryData.PriorProfileSha256)
        Assert ($result.Operation.RecoveryData.ProfileSnapshotError -like '*snapshot is unreadable*')
    }
    foreach ($failedCommand in @('init','config','--version')) {
        Test "Real Conda command failure stays failed without running later commands: $failedCommand" {
            $result=Invoke-CondaRuntimeFixture -SkipCondaInit $false -HostProfile 'plain-string-profile' -FailureCommand $failedCommand
            $expectedCount=switch($failedCommand){'init'{1};'config'{2};'--version'{3}}
            Assert ($result.Operation.Status -eq 'Failed' -and $result.Operation.ExitCode -eq 29)
            Assert ($result.Operation.Error -like '*fixture command failure*')
            Assert ($result.Calls.Count -eq $expectedCount)
            Assert ($result.Operation.RecoveryData.ProfileSnapshotError)
        }
    }
} finally {
    if ($EvidencePath) {
        Write-WhinsetJsonFileAtomically -Path $EvidencePath -Value ([ordered]@{
            SchemaVersion=1
            Suite='Deterministic execution regression; simulated Windows identity, ACLs, RunAs and installers'
            PowerShellVersion=$PSVersionTable.PSVersion.ToString()
            Results=@($results.ToArray())
        })
    }
    if (Test-Path -LiteralPath $script:testRoot) { Remove-Item -LiteralPath $script:testRoot -Recurse -Force -ErrorAction SilentlyContinue }
}
$failed = @($results | Where-Object Status -eq 'FAIL').Count
Write-Output "$($results.Count - $failed) passed; $failed failed"
if ($failed) { exit 1 }
exit 0
