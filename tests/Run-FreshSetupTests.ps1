#requires -Version 5.1
param([string]$EvidencePath='')
# The actual planner, session identity, state files, operation graph, installer
# adapter and worker-plan reconstruction run. Windows identity, WinGet and
# storage/privilege boundaries use fixtures. This is not Windows acceptance.
$ErrorActionPreference='Stop'
Set-StrictMode -Version Latest
$script:WhinsetRoot=Split-Path $PSScriptRoot -Parent
. (Join-Path $script:WhinsetRoot 'src/Configuration.ps1')
. (Join-Path $script:WhinsetRoot 'src/SetupNewPC.Core.ps1')
Get-ChildItem -LiteralPath (Join-Path $script:WhinsetRoot 'src/Whinset') -Filter '*.ps1' -File | Sort-Object Name | ForEach-Object { . $_.FullName }
$testRoot=Join-Path ([IO.Path]::GetTempPath()) ('Whinset-fresh-'+[guid]::NewGuid().ToString('N'))
[void][IO.Directory]::CreateDirectory($testRoot)
$catalogPath=Join-Path $script:WhinsetRoot 'config/packages.json'
$results=New-Object 'Collections.Generic.List[object]'
$savedEnvironment=@{}
foreach($name in @('WHINSET_STORAGE_CONFIG','WHINSET_DATA_ROOT','WHINSET_INSTALL_ROOT','WHINSET_PROGRESS','WHINSET_MUTEX_NAME')) { $savedEnvironment[$name]=[Environment]::GetEnvironmentVariable($name,'Process'); [Environment]::SetEnvironmentVariable($name,$null,'Process') }
$env:WHINSET_MUTEX_NAME='Whinset-fresh-'+[guid]::NewGuid().ToString('N')
$script:realPreflight=(Get-Command Invoke-WhinsetPackagePreflightRecheck).ScriptBlock

function Assert($Value,[string]$Message='Assertion failed') { if(-not $Value) { throw $Message } }
function Reject([scriptblock]$Body,[string]$Pattern='*') {
    $rejected=$false
    try { & $Body | Out-Null } catch { $rejected=$true; Assert ($_.Exception.Message -like $Pattern) ([string]$_) }
    Assert $rejected 'Expected rejection'
}
function Test([string]$Name,[scriptblock]$Body) {
    $script:stateRoot=Join-Path $testRoot ([string]($results.Count+1))
    $script:installed=@{}; $script:probeCounts=@{}; $script:installCount=0
    $script:installMode='success'; $script:boot='fresh-boot-1'; $script:preflightCount=0
    $script:allowPreflight=$false; $script:administrator=$true; $script:elevationCount=0
    try { & $Body; $results.Add([pscustomobject]@{Name=$Name;Status='PASS';Detail=''}); Write-Output ('PASS '+$Name) }
    catch { $results.Add([pscustomobject]@{Name=$Name;Status='FAIL';Detail=[string]$_}); Write-Output ('FAIL '+$Name+': '+[string]$_+"`n"+$_.ScriptStackTrace) }
}
function Get-WhinsetMachineIdentity { return [pscustomobject]@{ComputerName='FRESH-TEST';UserSid='S-1-5-21-FRESH-TEST'} }
function Get-WhinsetBootId { return $script:boot }
function Test-WhinsetIsAdministrator { return $script:administrator }
function Get-WhinsetEnvironmentSnapshot {
    return [pscustomobject]@{
        Caption='Windows fixture';OsVersion='10.0.26100';BuildNumber=26100;ProductType=1;IsWindows11=$true
        PowerShellVersion='5.1';PowerShellEdition='Desktop';Is64BitProcess=$true;Architecture='x64';IsAdministrator=$script:administrator
        ComputerName='FRESH-TEST';UserSid='S-1-5-21-FRESH-TEST';UserProfile=$testRoot;LocalAppData=$testRoot;Temp=$testRoot
        WingetAvailable=$true;WingetVersion='1.9.0';WingetVersionOk=$true;PendingReboot=@();Blockers=@();Warnings=@();BootId=$script:boot
    }
}
function Initialize-WhinsetPrivateRunDirectory { param($Path) [void][IO.Directory]::CreateDirectory($Path) }
function Update-WhinsetSessionPath { }
function Test-WhinsetPackageInstalled {
    param($Package,[switch]$AcceptAgreements)
    $id=[string]$Package.Id
    if(-not $script:probeCounts.ContainsKey($id)) { $script:probeCounts[$id]=0 }
    $script:probeCounts[$id]++
    $present=$script:installed.ContainsKey($id)
    return [pscustomobject]@{Installed=$present;VersionVerified=$present;Error='';ExitCode=$(if($present){0}else{-1978335212})}
}
function Invoke-WhinsetExternalCommand {
    param($FilePath,$ArgumentList,$TimeoutSeconds,$WorkingDirectory)
    Assert ($FilePath -eq 'winget.exe' -and $ArgumentList[0] -eq 'install') 'Only the installer boundary may be invoked.'
    Assert ($ArgumentList -contains '--exact' -and $ArgumentList -contains '--no-upgrade') 'Exact, keep-existing installation semantics must remain.'
    $script:installCount++
    if($script:installMode -eq 'timeout') { return [pscustomobject]@{Success=$false;ExitCode=-1;TimedOut=$true;Output='';Error='Fixture timeout'} }
    if($script:installMode -eq 'failure') { return [pscustomobject]@{Success=$false;ExitCode=1603;TimedOut=$false;Output='';Error='Fixture installer failure'} }
    if($script:installMode -eq 'restart') { return [pscustomobject]@{Success=$false;ExitCode=3010;TimedOut=$false;Output='';Error='Fixture reboot request'} }
    $id=[string]$ArgumentList[[array]::IndexOf($ArgumentList,'--id')+1]
    $script:installed[$id]=$true
    return [pscustomobject]@{Success=$true;ExitCode=0;TimedOut=$false;Output='Fixture installation completed';Error=''}
}
function Invoke-WhinsetPackagePreflightRecheck {
    param($Plan,$State,$Paths)
    $script:preflightCount++
    if(-not $script:allowPreflight) { throw 'A fresh run must not repeat global package preflight.' }
    & $script:realPreflight -Plan $Plan -State $State -Paths $Paths
}
function Assert-WhinsetPrivatePath {
    param($Path,$UserSid)
    Assert (Test-Path -LiteralPath $Path) 'Worker must validate an existing fixture path.'
    if($UserSid) { Assert ($UserSid -eq (Get-WhinsetMachineIdentity).UserSid) }
}
function Start-Process {
    param($FilePath,$ArgumentList,$Verb,$WindowStyle,[switch]$Wait,[switch]$PassThru,$ErrorAction)
    Assert ($Verb -eq 'RunAs' -and $Wait -and $PassThru) 'Unexpected UAC boundary.'
    $script:elevationCount++
    $directory=Get-WhinsetLatestRunDirectory -StateRoot $script:stateRoot
    $request=Read-WhinsetJsonFile -Path (Join-Path $directory 'elevation-request.json')
    $before=$script:administrator
    try {
        $script:administrator=$true
        $worker=Invoke-WhinsetElevatedWorker -PlanPath $request.PlanPath -PlanHash $request.PlanHash -Nonce $request.Nonce
    } finally { $script:administrator=$before }
    return [pscustomobject]@{ExitCode=[int]$worker.ExitCode}
}
function New-TestPlan([string]$SessionId='',[string[]]$Package=@('Chrome')) {
    return (New-WhinsetPlan -CatalogPath $catalogPath -Profile Custom -Package $Package -ApplicationsOnly -Environment (Get-WhinsetEnvironmentSnapshot) -SessionId $SessionId)
}
function Invoke-TestSetup([string[]]$Package=@('Chrome')) {
    return (Invoke-WhinsetApply -CatalogPath $catalogPath -Profile Custom -Package $Package -ApplicationsOnly -MaxAttempts 1 -StateDirectory $script:stateRoot -FreshRun)
}
function New-PreviousRun([string]$Status='CompletedWithFailures',[string]$OperationStatus='Failed',[string]$Phase='Installation',[string]$ErrorText='fixture') {
    $plan=New-TestPlan
    $context=Get-WhinsetRunContext -Plan $plan -Environment $plan.Environment -StateRoot $script:stateRoot
    $context.State.Status=$Status
    Set-WhinsetOperationRecord -State $context.State -OperationId 'package:Chrome' -Status $OperationStatus -Phase $Phase -Error $ErrorText
    Save-WhinsetRunState -State $context.State -Paths $context.Paths
    return $context
}

try {
    Test 'Legacy plans stay deterministic while new sessions have separate hashed identities' {
        $legacy=New-TestPlan; $again=New-TestPlan
        Assert ($legacy.PlanHash -ceq $again.PlanHash)
        $one=New-TestPlan -SessionId ('1'*32); $two=New-TestPlan -SessionId ('2'*32)
        Assert ($one.PlanHash -cne $two.PlanHash -and $one.RunId -cne $two.RunId)
        Assert ((Get-WhinsetCanonicalJson $one.Identity.Operations) -ceq (Get-WhinsetCanonicalJson $two.Identity.Operations))
        Assert ((Test-WhinsetPlanTrust -Plan $one).Valid)
    }
    Test 'An elevated worker rebuilds the fresh session without changing its plan hash' {
        $plan=New-TestPlan -SessionId ([guid]::NewGuid().ToString('N'))
        $context=Get-WhinsetRunContext -Plan $plan -Environment $plan.Environment -StateRoot $script:stateRoot -FreshRun
        $rebuilt=Get-WhinsetTrustedPlan -PlanPath $context.Paths.PlanPath -ExpectedPlanHash $plan.PlanHash
        Assert ($rebuilt.PlanHash -ceq $plan.PlanHash -and $rebuilt.RunId -ceq $plan.RunId)
        Assert ($rebuilt.Identity.SessionId -ceq $plan.Identity.SessionId)
    }
    Test 'A fresh ordinary-user run crosses the complete validated worker request and result boundary once' {
        $script:administrator=$false
        $result=Invoke-TestSetup
        Assert ($result.ExitCode -eq 0 -and $script:installCount -eq 1 -and $script:elevationCount -eq 1)
        Assert (-not $script:administrator -and $result.State.OriginalUserSid -eq $result.State.ElevatedUserSid)
        $request=Read-WhinsetJsonFile -Path $result.Paths.ElevationRequestPath
        $worker=Read-WhinsetJsonFile -Path $result.Paths.ElevatedResultPath
        Assert ($worker.PlanHash -ceq $result.Plan.PlanHash -and $worker.RunId -ceq $result.Plan.RunId -and $worker.Nonce -ceq $request.Nonce)
        Assert (Test-Path -LiteralPath (Join-Path $result.Paths.RunDirectory ('elevation-consumed-'+$request.Nonce)))
    }
    Test 'Session tampering and reusing a fresh session are rejected' {
        $plan=New-TestPlan -SessionId ([guid]::NewGuid().ToString('N'))
        $null=Get-WhinsetRunContext -Plan $plan -Environment $plan.Environment -StateRoot $script:stateRoot -FreshRun
        Reject { Get-WhinsetRunContext -Plan $plan -Environment $plan.Environment -StateRoot $script:stateRoot -FreshRun } '*already has a result*'
        $plan.Identity.SessionId='a'*32
        Assert (-not (Test-WhinsetPlanTrust -Plan $plan).Valid)
        Reject { New-TestPlan -SessionId '../unsafe' }
    }
    Test 'Missing native software installs through the real graph without repeated global preflight' {
        $result=Invoke-TestSetup
        Assert ($result.ExitCode -eq 0 -and $script:installCount -eq 1)
        Assert ($script:preflightCount -eq 0)
        Assert ($script:probeCounts['Google.Chrome'] -eq 3) 'Expected one plan observation, one immediately before install, and one verification.'
        Assert ($result.State.Operations[0].InstallationStatus -eq 'Installed' -and $result.State.Operations[0].VerificationStatus -eq 'Passed')
    }
    Test 'The next run preserves an installed app and creates a new result without changing the previous result' {
        $first=Invoke-TestSetup
        $before=[IO.File]::ReadAllText($first.Paths.StatePath)
        $second=Invoke-TestSetup
        Assert ($second.ExitCode -eq 0 -and $script:installCount -eq 1)
        Assert ($second.State.Operations[0].Status -eq 'AlreadyInstalled' -and $second.State.Operations[0].Attempts -eq 0)
        Assert ($first.State.RunId -cne $second.State.RunId -and $first.Paths.RunDirectory -cne $second.Paths.RunDirectory)
        Assert ($before -ceq [IO.File]::ReadAllText($first.Paths.StatePath))
    }
    Test 'SplitRoots setup keeps an observed D app and installs an independent native app through the same fresh flow' {
        $settings=Read-WhinsetGenesisSettings -Path (Join-Path $script:WhinsetRoot 'config/genesis.json')
        $script:installed['Rizonesoft.Notepad3']=$true
        function Get-WhinsetStorageBindings {
            param($Storage)
            return [pscustomobject]@{DriveLetter='D';VolumeUniqueId='fixture-volume';DiskUniqueId='fixture-disk';PartitionGuid='';PartitionOffset='';FileSystem='NTFS';BusType='NVMe'}
        }
        function Assert-WhinsetStorageBindings {
            param($Storage)
            Assert ($Storage.Bindings.Count -eq 1 -and $Storage.Bindings[0].VolumeUniqueId -eq 'fixture-volume')
        }
        function Prepare-WhinsetStorageForApply { param($Plan,$StateRoot) return $StateRoot }
        function Initialize-WhinsetStorageProcess { param($Plan) }
        function Initialize-WhinsetOwnedStorageDirectory { param($Path,$Storage,$Role) throw 'Native Chrome and existing Notepad3 must not create an application target.' }
        function Invoke-WhinsetStorageOperation { param($Plan) return (New-WhinsetOperationResult -Status Succeeded -ExitCode 0 -Detail 'Fixture user storage setup') }
        function Get-WhinsetPackageDiscovery {
            param($Package,$Storage,$Probe)
            $path=if($Package.Key -eq 'Notepad3'){'D:\apps\Notepad3\Notepad3.exe'}else{''}
            return [pscustomobject]@{Status=$(if($Probe.Installed){'Installed'}else{'Missing'});Reusable=[bool]$Probe.Installed;Path=$path;Origin='Fixture';DirectoryCompliance=$(if($path){'Compliant'}else{'Unknown'});Version='fixture';VersionVerified=$true;Management='ExternalReadOnly';Detail='Fixture current application observation'}
        }
        $result=Invoke-WhinsetApply -CatalogPath $catalogPath -Profile Custom -Package Notepad3,Chrome -Storage $settings.Storage -ApplicationsOnly -MaxAttempts 1 -StateDirectory $script:stateRoot -FreshRun
        Assert ($result.ExitCode -eq 0 -and $script:installCount -eq 1)
        $kept=@($result.State.Operations | Where-Object Id -eq 'package:Notepad3')[0]
        Assert ($kept.Status -eq 'AlreadyInstalled' -and $kept.Attempts -eq 0 -and $kept.RecoveryData.ActualPath -eq 'D:\apps\Notepad3\Notepad3.exe')
        Assert (@($result.State.Operations | Where-Object Id -eq 'package:Chrome')[0].Status -eq 'Succeeded')
        Assert ($script:preflightCount -eq 0)
    }
    Test 'An ordinary failed installation is attempted afresh after the user fixes the cause' {
        $script:installMode='failure'; $first=Invoke-TestSetup
        Assert ($first.ExitCode -eq 1)
        $script:installMode='success'; $second=Invoke-TestSetup
        Assert ($second.ExitCode -eq 0 -and $script:installCount -eq 2)
        Assert ((Read-WhinsetRunState $first.Paths.StatePath).Operations[0].Status -eq 'Failed')
    }
    Test 'A real reboot request cannot be bypassed by selecting another package in the same boot' {
        $script:installMode='restart'; $first=Invoke-TestSetup
        Assert ($first.ExitCode -eq 3010)
        $script:installMode='success'; $second=Invoke-TestSetup -Package Bitwarden
        Assert ($second.ExitCode -eq 3010 -and $second.StopAll -and $script:installCount -eq 1)
        Assert ($second.State.ExitCode -eq 3010 -and $second.State.Operations[0].Attempts -eq 0)
        $script:boot='fresh-boot-2'; $third=Invoke-TestSetup -Package Bitwarden
        Assert ($third.ExitCode -eq 0 -and $script:installCount -eq 2)
    }
    Test 'Actual installer timeout requires a restart before another fresh installation can begin' {
        $script:installMode='timeout'; $first=Invoke-TestSetup
        Assert ($first.ExitCode -eq 1 -and $first.StopAll)
        $script:installMode='success'; $second=Invoke-TestSetup
        Assert ($second.ExitCode -eq 3010 -and $script:installCount -eq 1)
        Assert ($second.Error -match '上次安装超时' -and $second.State.RestartReason -eq 'InstallationTimeout')
        $third=Invoke-TestSetup
        Assert ($third.ExitCode -eq 3010 -and $third.Error -match '尚不能确认安装进程')
        $script:boot='fresh-boot-2'; $afterRestart=Invoke-TestSetup
        Assert ($afterRestart.ExitCode -eq 0 -and $script:installCount -eq 2)
    }
    Test 'The exact 2.4.x timeout event is recognized without restoring its failed plan' {
        $previous=New-PreviousRun
        Write-WhinsetRunEvent -RunDirectory $previous.Paths.RunDirectory -Type 'install.end' -Data @{OperationId='package:Chrome';TimedOut=$true;ExitCode=-1}
        $result=Invoke-TestSetup
        Assert ($result.ExitCode -eq 3010 -and $script:installCount -eq 0)
        Assert ($result.State.RunId -cne $previous.State.RunId)
        Assert ((Read-WhinsetRunState $previous.Paths.StatePath).Operations[0].Status -eq 'Failed')
    }
    Test 'Verification failure and timeout-like wording do not create a reboot requirement' {
        $previous=New-PreviousRun -Phase Verification -ErrorText 'An installer timeout was mentioned by a verification tool'
        Write-WhinsetRunEvent -RunDirectory $previous.Paths.RunDirectory -Type 'install.end' -Data @{OperationId='package:Chrome';TimedOut=$false;ExitCode=0}
        $result=Invoke-TestSetup
        Assert ($result.ExitCode -eq 0 -and $script:installCount -eq 1)
    }
    Test 'Another account or machine cannot impose a saved reboot gate on this session' {
        $previous=New-PreviousRun -Status AwaitingReboot -OperationStatus AwaitingReboot
        $previous.State.OriginalUserSid='S-1-5-21-OTHER'
        Save-WhinsetRunState -State $previous.State -Paths $previous.Paths
        Assert ($null -eq (Get-WhinsetFreshRunBarrier -StateRoot $script:stateRoot -Environment (Get-WhinsetEnvironmentSnapshot)))
        $previous.State.OriginalUserSid=(Get-WhinsetMachineIdentity).UserSid
        $previous.State.MachineIdentity.ComputerName='ANOTHER-COMPUTER'
        Save-WhinsetRunState -State $previous.State -Paths $previous.Paths
        Assert ($null -eq (Get-WhinsetFreshRunBarrier -StateRoot $script:stateRoot -Environment (Get-WhinsetEnvironmentSnapshot)))
    }
    Test 'A corrupt historical ordinary result does not prevent live setup' {
        $previous=New-PreviousRun
        [IO.File]::WriteAllText($previous.Paths.StatePath,'invalid historical json')
        $result=Invoke-TestSetup
        Assert ($result.ExitCode -eq 0 -and $script:installCount -eq 1)
    }
    Test 'Explicit recovery still uses its exact stored session and the original recovery path' {
        $first=Invoke-TestSetup
        $script:allowPreflight=$true
        $recovered=Invoke-WhinsetResumeRun -StateRoot $script:stateRoot -RunId $first.State.RunId
        Assert ($recovered.ExitCode -eq 0 -and $recovered.Paths.RunDirectory -ceq $first.Paths.RunDirectory)
        Assert ($script:preflightCount -eq 1 -and $script:installCount -eq 1)
    }
} finally {
    foreach($entry in $savedEnvironment.GetEnumerator()) { [Environment]::SetEnvironmentVariable($entry.Key,$entry.Value,'Process') }
    if(Test-Path -LiteralPath $testRoot) { Remove-Item -LiteralPath $testRoot -Recurse -Force }
}
$failed=@($results | Where-Object Status -eq 'FAIL').Count
$report=[ordered]@{Suite='FreshSetup';Platform=[Environment]::OSVersion.Platform.ToString();PowerShell=$PSVersionTable.PSVersion.ToString();Passed=($results.Count-$failed);Failed=$failed;WindowsNative='NOT RUN';Results=@($results.ToArray())}
if($EvidencePath) { Write-WhinsetJsonFileAtomically -Path $EvidencePath -Value $report }
Write-Output ('{0} passed; {1} failed; Windows installation/UAC/reboot NOT RUN' -f $report.Passed,$failed)
if($failed) { exit 1 }
