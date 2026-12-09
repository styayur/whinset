#requires -Version 5.1
[CmdletBinding()]
param([string]$EvidencePath='')
# Production Invoke-WhinsetSetup and Initialize-WhinsetPackageManager execute.
# Native install, registration, platform, persistence and session sinks are
# controlled boundaries. No installer, registry update, UAC or real sleep runs.
$ErrorActionPreference='Stop'
Set-StrictMode -Version Latest
$script:WhinsetRoot=Split-Path $PSScriptRoot -Parent
. (Join-Path $script:WhinsetRoot 'src/Configuration.ps1')
. (Join-Path $script:WhinsetRoot 'src/SetupNewPC.Core.ps1')
Get-ChildItem -LiteralPath (Join-Path $script:WhinsetRoot 'src/Whinset') -Filter '*.ps1' -File | Sort-Object Name | ForEach-Object { . $_.FullName }
$script:productionReadiness=(Get-Command Initialize-WhinsetPackageManager).ScriptBlock
$script:tests=New-Object 'Collections.Generic.List[object]'
$originalSession=Get-Variable -Name WhinsetSessionLog -Scope Global -ErrorAction SilentlyContinue
$savedEnvironment=@{}
foreach ($name in @('WHINSET_PROGRESS','WHINSET_STORAGE_CONFIG','WHINSET_DATA_ROOT','LOCALAPPDATA','Path')) {
    $savedEnvironment[$name]=[Environment]::GetEnvironmentVariable($name,'Process')
}

function Assert-Setup([bool]$Value,[string]$Message='Assertion failed') { if (-not $Value) { throw $Message } }
function New-SetupSettings([string[]]$Packages=@('Notepad3','SevenZip','Git','GitHubCLI','fnm','uv')) {
    $value=Read-WhinsetGenesisSettings -Path (Join-Path $script:WhinsetRoot 'config/genesis.json')
    $value.Selection.Packages=[string[]]$Packages
    return $value
}
function New-SetupBinding {
    return [pscustomobject]@{DriveLetter='D';VolumeUniqueId='setup-fixture-volume';DiskUniqueId='setup-fixture-disk';PartitionGuid='';PartitionOffset='1048576';FileSystem='NTFS';BusType='NVMe'}
}
function Reset-SetupFixture {
    $env:WHINSET_PROGRESS='0';$env:WHINSET_STORAGE_CONFIG=$null;$env:WHINSET_DATA_ROOT=$null;$env:LOCALAPPDATA=$null
    $script:coreCalls=New-Object 'Collections.Generic.List[object]'
    $script:foundationCalls=New-Object 'Collections.Generic.List[object]'
    $script:saves=New-Object 'Collections.Generic.List[object]'
    $script:sessionResults=New-Object 'Collections.Generic.List[object]'
    $script:readyCalls=0;$script:coreCode=0;$script:coreStop=$false;$script:coreThrows=$false
    $script:saveThrows=$false;$script:foundationThrows=$false;$script:coreThrown=$null;$script:saveThrown=$null
    $script:readyResult=[pscustomobject]@{Ready=$true;Changed=$false;StopAll=$false;Detail='fixture ready';ErrorDetails=$null}
    $script:coreOperation=[pscustomobject]@{Id='package:Git';Name='Git';Kind='package';Status='AlreadyInstalled';Phase='Complete';InstallationStatus='Existing';VerificationStatus='Passed';Detail='kept';Error='';ErrorDetails=$null;NativeMarker=([version]'2.47.0')}
    $script:lastCore=$null
    $storage=(New-SetupSettings @('WUTNet')).Storage
    $storage.Bindings=@(New-SetupBinding)
    $script:foundationResult=[pscustomobject]@{ExitCode=0;StopAll=$false;Storage=(Get-WhinsetStorageLayout -Storage $storage);Results=@([pscustomobject]@{Key='WUTNet';Status='InstalledVerified';Detail='fixture deployment verified';Error='';ErrorDetails=$null})}
    $global:WhinsetSessionLog=[pscustomobject]@{Closed=$false;Purpose='setup-fixture'}
    $script:hostIsWindows=$true;$script:versionCalls=0;$script:registrationCalls=0;$script:pathRefreshes=0;$script:sleeps=@();$script:registrationThrows=$false
    $script:versions=New-Object 'Collections.Generic.Queue[object]'
    $script:registrationResult=[pscustomobject]@{Success=$true;ExitCode=0;TimedOut=$false;Output='registration requested';Error=''}
}
function Test-Setup([string]$Name,[scriptblock]$Body) {
    Reset-SetupFixture
    try { & $Body; $script:tests.Add([pscustomobject]@{Name=$Name;Status='PASS';Detail=''}); Write-Output ('PASS: '+$Name) }
    catch { $script:tests.Add([pscustomobject]@{Name=$Name;Status='FAIL';Detail=([string]$_+"`n"+$_.ScriptStackTrace)}); Write-Output ('FAIL: '+$Name+': '+[string]$_+"`n"+$_.ScriptStackTrace) }
}
function Initialize-WhinsetPackageManager { $script:readyCalls++; return $script:readyResult }
function Invoke-WhinsetApply {
    [CmdletBinding()]
    param([string]$CatalogPath='',[string]$Profile='',[string[]]$Package=@(),[string[]]$Exclude=@(),[string[]]$Group=@(),
        [switch]$IncludePersonal,[switch]$SkipStoreApps,[string]$Stage='Auto',[switch]$ConfigureEnvironment,
        [string]$DataRoot='',[AllowNull()]$Storage=$null,[switch]$AllowSystemInstall,[string]$PythonVersion='3.15',
        [switch]$SkipCondaInit,[switch]$EnableWsl,[switch]$EnableDocker,[switch]$DockerSmokeTest,[switch]$ApplicationsOnly,
        [int]$MaxAttempts=2,[int]$InstallTimeoutSeconds=3600,[switch]$AcceptAgreements,[string]$StateDirectory='',[switch]$FreshRun)
    $received=@{}; foreach ($entry in $PSBoundParameters.GetEnumerator()) { $received[$entry.Key]=$entry.Value }
    $script:coreCalls.Add($received)
    if ($script:coreThrows) { try { throw [InvalidOperationException]::new('fixture core exception') } catch { $script:coreThrown=$_; throw } }
    $requestStorage=$null
    if ($Storage) { $requestStorage=ConvertTo-WhinsetStorageRequest -Storage (Get-WhinsetStorageLayout -Storage $Storage);$requestStorage.Bindings=@(New-SetupBinding) }
    $selected=[string[]]@($Package | Where-Object { $_ -notin $Exclude })
    $plan=[pscustomobject]@{Request=[pscustomobject]@{DataRoot=$DataRoot;Storage=$requestStorage;Packages=$selected;PythonVersion=$PythonVersion;ConfigureEnvironment=[bool]$ConfigureEnvironment;SkipCondaInit=[bool]$SkipCondaInit}}
    $script:lastCore=[pscustomobject]@{
        ExitCode=$script:coreCode;StopAll=$script:coreStop;Plan=$plan
        State=[pscustomobject]@{Operations=@($script:coreOperation)}
        Paths=[pscustomobject]@{RunDirectory='D:\data\whinset\runs\fixture'}
        Report=[pscustomobject]@{NativeMarker=([version]'2.47.0')};Error='';ErrorDetails=$null
    }
    return $script:lastCore
}
function Invoke-WhinsetFoundation {
    [CmdletBinding()]
    param($Verb,$Profile,[string[]]$Package,$ArtifactDirectory,[switch]$Offline,[switch]$AcceptAgreements,$Storage,$DataRoot)
    $received=@{}; foreach ($entry in $PSBoundParameters.GetEnumerator()) { $received[$entry.Key]=$entry.Value }
    $script:foundationCalls.Add($received)
    if ($script:foundationThrows) { throw 'fixture WUTNet exception' }
    return $script:foundationResult
}
function Save-WhinsetDesktopSettings {
    [CmdletBinding()]
    param($Settings,[switch]$InitializeStorage)
    $script:saves.Add([pscustomobject]@{Settings=$Settings;InitializeStorage=[bool]$InitializeStorage})
    if ($script:saveThrows) { try { throw 'fixture preference save exception' } catch { $script:saveThrown=$_; throw } }
}
function Set-WhinsetSessionResult {
    param($Context,$Result)
    $script:sessionResults.Add([pscustomobject]@{Context=$Context;Result=$Result})
}
function Invoke-Whinset { throw 'The coordinator must not re-enter the formatted/JSON CLI.' }
function Invoke-WhinsetExternalCommand { throw 'No native program is permitted in coordinator fixtures.' }
function Add-AppxPackage { throw 'No real App Installer registration is permitted.' }
function Test-WhinsetPackageManagerHost { return $script:hostIsWindows }
function Get-WhinsetWingetVersion {
    $script:versionCalls++
    if ($script:versions.Count -eq 0) { throw 'Unexpected extra version probe.' }
    return $script:versions.Dequeue()
}
function Invoke-WhinsetPackageManagerRegistration {
    $script:registrationCalls++
    if ($script:registrationThrows) { throw 'fixture registration failure' }
    return $script:registrationResult
}
function Update-WhinsetSessionPath { $script:pathRefreshes++ }
function Start-Sleep { param([int]$Seconds) $script:sleeps+=$Seconds }
function Add-SetupVersion([bool]$Available,[AllowNull()][string]$Version) { $script:versions.Enqueue([pscustomobject]@{Available=$Available;Version=$Version;Output='fixture';ExitCode=$(if($Available){0}else{1})}) }

try {
    Test-Setup 'defaults reach one core call with fresh-run and environment choices intact' {
        $settings=New-SetupSettings
        $result=Invoke-WhinsetSetup -Settings $settings
        Assert-Setup ($result.Ok -and $result.ExitCode -eq 0 -and $script:coreCalls.Count -eq 1 -and $script:foundationCalls.Count -eq 0)
        $a=$script:coreCalls[0]
        Assert-Setup (($a.Package -join ',') -ceq 'Notepad3,SevenZip,Git,GitHubCLI,fnm,uv' -and $a.Profile -ceq 'Custom' -and $a.FreshRun -and $a.AcceptAgreements)
        Assert-Setup ($a.PythonVersion -ceq $settings.Selection.PythonVersion -and [bool]$a.ConfigureEnvironment -eq $settings.Selection.ConfigureEnvironment -and [bool]$a.SkipCondaInit -eq $settings.Selection.SkipCondaInit)
        Assert-Setup ($script:saves.Count -eq 1 -and -not $script:saves[0].InitializeStorage)
    }
    Test-Setup 'explicit core arguments override settings and every option is forwarded' {
        $settings=New-SetupSettings @('uv')
        $arguments=@{CatalogPath=(Join-Path $script:WhinsetRoot 'config/packages.json');Profile='Custom';Package=[string[]]@('Git','WUTNet');Exclude=[string[]]@('uv');Group=[string[]]@('Developer');IncludePersonal=$true;SkipStoreApps=$true;Stage='Development';ConfigureEnvironment=$false;Storage=$settings.Storage;AllowSystemInstall=$false;PythonVersion='3.13';SkipCondaInit=$false;EnableWsl=$true;EnableDocker=$true;DockerSmokeTest=$true;ApplicationsOnly=$true;MaxAttempts=3;InstallTimeoutSeconds=45;StateDirectory='D:\data\whinset'}
        $result=Invoke-WhinsetSetup -Settings $settings -ApplyArguments $arguments
        Assert-Setup ($result.Ok -and $script:coreCalls.Count -eq 1 -and $script:foundationCalls.Count -eq 1)
        $a=$script:coreCalls[0]
        foreach ($key in $arguments.Keys) {
            if ($key -eq 'Package') { continue }
            Assert-Setup ($a.ContainsKey($key)) ('Missing argument '+$key)
            if ($arguments[$key] -is [bool]) { Assert-Setup ([bool]$a[$key] -eq $arguments[$key]) ('Wrong boolean '+$key) }
            elseif ($arguments[$key] -is [array]) { Assert-Setup (($a[$key] -join ',') -ceq ($arguments[$key] -join ',')) ('Wrong list '+$key) }
            elseif ($key -ne 'Storage') { Assert-Setup ([string]$a[$key] -ceq [string]$arguments[$key]) ('Wrong scalar '+$key) }
        }
        Assert-Setup (($a.Package -join ',') -ceq 'Git' -and $a.FreshRun -and ($arguments.Package -join ',') -ceq 'Git,WUTNet') 'WUTNet must be removed only from the copied core request.'
        Assert-Setup (($script:saves[0].Settings.Selection.Packages -join ',') -ceq 'Git,WUTNet' -and -not $script:saves[0].Settings.Selection.ConfigureEnvironment -and $script:saves[0].Settings.Selection.PythonVersion -ceq '3.13')
    }
    Test-Setup 'mixed selection deploys core and WUTNet once with shared locations and unified results' {
        $result=Invoke-WhinsetSetup -Settings (New-SetupSettings @('uv','WUTNet')) -ArtifactDirectory 'E:\setup\whinset'
        Assert-Setup ($result.Ok -and $script:coreCalls.Count -eq 1 -and $script:foundationCalls.Count -eq 1)
        Assert-Setup (($script:coreCalls[0].Package -join ',') -ceq 'uv' -and ($script:foundationCalls[0].Package -join ',') -ceq 'WUTNet')
        Assert-Setup ($script:foundationCalls[0].Offline -and $script:foundationCalls[0].ArtifactDirectory -ceq 'E:\setup\whinset' -and $script:foundationCalls[0].AcceptAgreements)
        Assert-Setup ($script:foundationCalls[0].Storage.Roots.Apps -ceq $script:coreCalls[0].Storage.Roots.Apps -and $result.Results.Count -eq 2)
        Assert-Setup ($result.Results[1].Id -ceq 'package:WUTNet' -and $result.Results[1].Status -ceq 'Succeeded' -and $result.Results[1].VerificationStatus -ceq 'Passed')
        Assert-Setup ($script:saves.Count -eq 1 -and ($script:saves[0].Settings.Selection.Packages -join ',') -ceq 'uv,WUTNet')
    }
    Test-Setup 'explicit WUTNet-only CLI selection replaces saved default package choices' {
        $result=Invoke-WhinsetSetup -Settings (New-SetupSettings) -ApplyArguments @{Package=[string[]]@('WUTNet')}
        Assert-Setup ($result.Ok -and $script:coreCalls.Count -eq 0 -and $script:readyCalls -eq 0 -and $script:foundationCalls.Count -eq 1)
        Assert-Setup ($script:saves.Count -eq 1 -and $script:saves[0].InitializeStorage -and ($script:saves[0].Settings.Selection.Packages -join ',') -ceq 'WUTNet')
    }
    Test-Setup 'excluded WUTNet is neither forwarded to WinGet nor deployed separately' {
        $result=Invoke-WhinsetSetup -Settings (New-SetupSettings @('Git','WUTNet')) -ApplyArguments @{Exclude=[string[]]@('WUTNet')}
        Assert-Setup ($result.Ok -and $script:foundationCalls.Count -eq 0 -and ($script:coreCalls[0].Package -join ',') -ceq 'Git' -and 'WUTNet' -notin $script:coreCalls[0].Exclude)
        Assert-Setup (($script:saves[0].Settings.Selection.Packages -join ',') -ceq 'Git')
    }
    Test-Setup 'an ordinary core failure continues independent WUTNet and retains failure' {
        $script:coreCode=1;$script:coreOperation.Status='Failed';$script:coreOperation.Error='fixture core item failure'
        $result=Invoke-WhinsetSetup -Settings (New-SetupSettings @('uv','WUTNet'))
        Assert-Setup (-not $result.Ok -and $result.ExitCode -eq 1 -and -not $result.StopAll -and $script:foundationCalls.Count -eq 1)
        Assert-Setup ($result.Results[0].Status -ceq 'Failed' -and $result.Results[1].Status -ceq 'Succeeded' -and $script:saves[0].InitializeStorage)
        Assert-Setup ($script:saves[0].Settings.Storage.Bindings[0].VolumeUniqueId -ceq 'setup-fixture-volume' -and ($script:saves[0].Settings.Selection.Packages -join ',') -ceq 'uv,WUTNet')
    }
    foreach ($code in @(3,4,3010)) {
        Test-Setup ('cancellation, UAC denial or reboot prevents later capabilities: '+$code) {
            $script:coreCode=$code
            $result=Invoke-WhinsetSetup -Settings (New-SetupSettings @('uv','WUTNet'))
            Assert-Setup ($result.ExitCode -eq $code -and -not $result.Ok -and $result.StopAll -and $script:foundationCalls.Count -eq 0)
        }
    }
    Test-Setup 'explicit StopAll prevents another capability after an interrupted installer' {
        $script:coreCode=1;$script:coreStop=$true
        $result=Invoke-WhinsetSetup -Settings (New-SetupSettings @('uv','WUTNet'))
        Assert-Setup ($result.ExitCode -eq 1 -and $result.StopAll -and $script:foundationCalls.Count -eq 0)
    }
    foreach ($status in @('InstalledVerified','AlreadyVerified')) {
        Test-Setup ('standalone WUTNet '+$status+' initializes only verified bound storage') {
            $script:foundationResult.Results[0].Status=$status
            $result=Invoke-WhinsetSetup -Settings (New-SetupSettings @('WUTNet')) -Offline
            Assert-Setup ($result.Ok -and $script:coreCalls.Count -eq 0 -and $script:readyCalls -eq 0 -and $script:foundationCalls.Count -eq 1)
            Assert-Setup ($script:saves.Count -eq 1 -and $script:saves[0].InitializeStorage -and ($script:saves[0].Settings.Selection.Packages -join ',') -ceq 'WUTNet')
            Assert-Setup ($script:saves[0].Settings.Storage.Bindings[0].VolumeUniqueId -ceq 'setup-fixture-volume' -and -not $script:saves[0].Settings.Storage.PSObject.Properties['Enabled'])
            Assert-Setup ($result.Results[0].VerificationStatus -ceq 'Passed' -and $result.Results[0].Status -in @('Succeeded','AlreadyInstalled'))
        }
    }
    foreach ($case in @(@{Status='Failed';Code=1},@{Status='Blocked';Code=2},@{Status='Unknown';Code=0},@{Status='Installed';Code=0})) {
        Test-Setup ('unverified WUTNet '+$case.Status+' cannot claim success or initialize settings') {
            $script:foundationResult.Results[0].Status=$case.Status;$script:foundationResult.ExitCode=$case.Code
            $result=Invoke-WhinsetSetup -Settings (New-SetupSettings @('WUTNet'))
            Assert-Setup (-not $result.Ok -and $result.ExitCode -ne 0 -and $result.Results[0].Status -in @('Failed','Blocked'))
            Assert-Setup ($script:saves.Count -eq 1 -and -not $script:saves[0].InitializeStorage -and @($script:saves[0].Settings.Storage.Bindings).Count -eq 0)
        }
    }
    Test-Setup 'empty WUTNet results cannot be treated as a verified installation' {
        $script:foundationResult.Results=@()
        $result=Invoke-WhinsetSetup -Settings (New-SetupSettings @('WUTNet'))
        Assert-Setup ($result.ExitCode -eq 1 -and -not $result.Ok -and $result.Results.Count -eq 1 -and $result.Results[0].Error -like '*verified*')
        Assert-Setup (-not $script:saves[0].InitializeStorage)
    }
    Test-Setup 'missing WUTNet storage leaves setup incomplete instead of adopting unbound paths' {
        $script:foundationResult.Storage=$null
        $result=Invoke-WhinsetSetup -Settings (New-SetupSettings @('WUTNet'))
        Assert-Setup ($result.ExitCode -eq 1 -and -not $result.Ok -and @($result.Results | Where-Object Status -eq Failed).Count -eq 1 -and -not $script:saves[0].InitializeStorage)
    }
    Test-Setup 'a preference failure turns success into a reported configuration failure' {
        $script:saveThrows=$true
        $result=Invoke-WhinsetSetup -Settings (New-SetupSettings @('Git'))
        $failure=@($result.Results | Where-Object Id -eq 'config:preferences')
        Assert-Setup ($result.ExitCode -eq 1 -and -not $result.Ok -and $failure.Count -eq 1 -and $failure[0].Phase -ceq 'Configuration')
        Assert-Setup ($failure[0].ErrorDetails.Position -ceq [string]$script:saveThrown.InvocationInfo.PositionMessage -and $failure[0].ErrorDetails.Stack -ceq [string]$script:saveThrown.ScriptStackTrace)
    }
    Test-Setup 'a preference failure preserves the earlier UAC denial exit code' {
        $script:saveThrows=$true;$script:coreCode=4
        $result=Invoke-WhinsetSetup -Settings (New-SetupSettings @('Git','WUTNet'))
        Assert-Setup ($result.ExitCode -eq 4 -and $result.Status -ceq 'ElevationDenied' -and $result.StopAll -and $script:foundationCalls.Count -eq 0)
        Assert-Setup (@($result.Results | Where-Object Id -eq 'config:preferences').Count -eq 1)
    }
    Test-Setup 'handoff setup does not save or initialize everyday preferences' {
        $result=Invoke-WhinsetSetup -Settings (New-SetupSettings @('WUTNet')) -SkipPreferenceSave -ArtifactDirectory 'D:\cache\whinset\prepared'
        Assert-Setup ($result.Ok -and $script:foundationCalls.Count -eq 1 -and $script:saves.Count -eq 0)
    }
    Test-Setup 'a thrown core error preserves its original details and stops later work' {
        $script:coreThrows=$true
        $result=Invoke-WhinsetSetup -Settings (New-SetupSettings @('Git','WUTNet'))
        $failure=@($result.Results | Where-Object Id -eq 'setup:applications')
        Assert-Setup ($result.ExitCode -eq 1 -and $result.StopAll -and $script:foundationCalls.Count -eq 0 -and $failure.Count -eq 1)
        Assert-Setup ($failure[0].Error -ceq 'fixture core exception' -and $failure[0].ErrorDetails.Position -ceq [string]$script:coreThrown.InvocationInfo.PositionMessage -and $failure[0].ErrorDetails.Stack -ceq [string]$script:coreThrown.ScriptStackTrace)
        Assert-Setup ($failure[0].ErrorDetails.ExceptionType -ceq $script:coreThrown.Exception.GetType().FullName -and $failure[0].ErrorDetails.Category -ceq [string]$script:coreThrown.FullyQualifiedErrorId)
    }
    Test-Setup 'native operation objects retain their identity and types through the coordinator' {
        $result=Invoke-WhinsetSetup -Settings (New-SetupSettings @('Git'))
        Assert-Setup ([object]::ReferenceEquals($result.State,$script:lastCore.State) -and [object]::ReferenceEquals($result.Results[0],$script:coreOperation))
        Assert-Setup ($result.Results[0].NativeMarker -is [version] -and [object]::ReferenceEquals($result.Report,$script:lastCore.Report))
    }
    Test-Setup 'session sink receives the exact unified result once including successful and failed items' {
        $script:coreCode=1;$script:coreOperation.Status='Failed'
        $result=Invoke-WhinsetSetup -Settings (New-SetupSettings @('Git','WUTNet'))
        Assert-Setup ($script:sessionResults.Count -eq 1 -and [object]::ReferenceEquals($script:sessionResults[0].Result,$result) -and [object]::ReferenceEquals($script:sessionResults[0].Context,$global:WhinsetSessionLog))
        Assert-Setup ($script:sessionResults[0].Result.Results.Count -eq 2 -and $script:sessionResults[0].Result.Results[0].Status -ceq 'Failed' -and $script:sessionResults[0].Result.Results[1].Status -ceq 'Succeeded')
    }
    Test-Setup 'a closed session is not overwritten by another setup' {
        $global:WhinsetSessionLog.Closed=$true
        $result=Invoke-WhinsetSetup -Settings (New-SetupSettings @('Git'))
        Assert-Setup ($result.Ok -and $script:sessionResults.Count -eq 0)
    }
    Test-Setup 'explicit legacy DataRoot preserves its existing execution mode' {
        $result=Invoke-WhinsetSetup -ApplyArguments @{Profile='Custom';Package=[string[]]@('Git');DataRoot='D:\legacy'}
        Assert-Setup ($result.Ok -and -not $script:coreCalls[0].FreshRun -and $script:coreCalls[0].DataRoot -ceq 'D:\legacy' -and $script:saves.Count -eq 0)
    }
    Test-Setup 'first-run WUTNet success preserves bound storage and the full selection when WinGet is unavailable' {
        $script:readyResult=[pscustomobject]@{Ready=$false;Changed=$false;StopAll=$false;Detail='fixture registration unavailable';ErrorDetails=$null}
        $settings=New-SetupSettings @('Git','WUTNet')
        Assert-Setup (@($settings.Storage.Bindings).Count -eq 0) 'The initial request must not already carry a validated binding.'
        $result=Invoke-WhinsetSetup -Settings $settings
        Assert-Setup ($result.ExitCode -eq 5 -and -not $result.Ok -and $script:coreCalls.Count -eq 0 -and $script:foundationCalls.Count -eq 1)
        Assert-Setup ($result.Results[0].Id -ceq 'config:winget' -and $result.Results[1].Status -ceq 'Succeeded' -and $script:saves.Count -eq 1 -and $script:saves[0].InitializeStorage)
        Assert-Setup (($script:saves[0].Settings.Selection.Packages -join ',') -ceq 'Git,WUTNet' -and $script:saves[0].Settings.Storage.Bindings[0].VolumeUniqueId -ceq 'setup-fixture-volume')
    }
    Test-Setup 'explicit CLI packages are remembered after WinGet failure instead of the saved defaults' {
        $script:readyResult=[pscustomobject]@{Ready=$false;Changed=$false;StopAll=$false;Detail='fixture registration unavailable';ErrorDetails=$null}
        $result=Invoke-WhinsetSetup -Settings (New-SetupSettings) -ApplyArguments @{Package=[string[]]@('Git','WUTNet')}
        Assert-Setup ($result.ExitCode -eq 5 -and $script:coreCalls.Count -eq 0 -and $script:foundationCalls.Count -eq 1 -and $script:saves.Count -eq 1)
        Assert-Setup ($script:saves[0].InitializeStorage -and ($script:saves[0].Settings.Selection.Packages -join ',') -ceq 'Git,WUTNet')
    }
    foreach ($selectionCase in @(
        @{Name='profile, group, exclusions and stage';Arguments=@{Profile='Minimal';Package=[string[]]@('WUTNet');Group=[string[]]@('Developer');Exclude=[string[]]@('GitHubCLI');Stage='WindowsBase'};Expected='Git,Notepad3,PowerShell7,SevenZip,WindowsTerminal,WUTNet'},
        @{Name='store filtering';Arguments=@{Profile='Custom';Package=[string[]]@('WUTNet');Group=[string[]]@('AI');SkipStoreApps=$true};Expected='CodexCLI,WUTNet'}
    )) {
        Test-Setup ('WinGet unavailability still remembers resolved '+$selectionCase.Name) {
            $script:readyResult=[pscustomobject]@{Ready=$false;Changed=$false;StopAll=$false;Detail='fixture registration unavailable';ErrorDetails=$null}
            $result=Invoke-WhinsetSetup -Settings (New-SetupSettings) -ApplyArguments $selectionCase.Arguments
            Assert-Setup ($result.ExitCode -eq 5 -and $script:readyCalls -eq 1 -and $script:coreCalls.Count -eq 0 -and $script:foundationCalls.Count -eq 1 -and $script:saves.Count -eq 1)
            Assert-Setup ($script:saves[0].InitializeStorage -and ($script:saves[0].Settings.Selection.Packages -join ',') -ceq $selectionCase.Expected) 'The remembered selection must match the pure catalog resolution even though no core plan exists.'
            Assert-Setup ($script:saves[0].Settings.Storage.Bindings[0].VolumeUniqueId -ceq 'setup-fixture-volume')
        }
    }
    Test-Setup 'an unsupported package-manager host stops before all installation capabilities' {
        $script:readyResult=[pscustomobject]@{Ready=$false;Changed=$false;StopAll=$true;Detail='fixture unsupported host';ErrorDetails=$null}
        $result=Invoke-WhinsetSetup -Settings (New-SetupSettings @('Git','WUTNet'))
        Assert-Setup ($result.ExitCode -eq 5 -and $result.StopAll -and $script:coreCalls.Count -eq 0 -and $script:foundationCalls.Count -eq 0 -and $script:saves.Count -eq 0)
    }
    Test-Setup 'offline ordinary software request fails before native operations or preference writes' {
        $result=Invoke-WhinsetSetup -Settings (New-SetupSettings @('Git')) -Offline
        Assert-Setup ($result.ExitCode -eq 2 -and $result.StopAll -and $result.Error -like '*live package source*' -and $script:readyCalls -eq 0 -and $script:coreCalls.Count -eq 0 -and $script:saves.Count -eq 0)
    }
    Test-Setup 'empty selection never silently becomes a default package install' {
        $result=Invoke-WhinsetSetup -Settings (New-SetupSettings @('WUTNet')) -ApplyArguments @{Exclude=[string[]]@('WUTNet')}
        Assert-Setup ($result.ExitCode -eq 2 -and $script:coreCalls.Count -eq 0 -and $script:foundationCalls.Count -eq 0 -and $script:saves.Count -eq 0)
    }

    # Run the real readiness function body against the native boundary fixtures.
    Test-Setup 'ready WinGet needs no registration, PATH update or wait' {
        Add-SetupVersion $true '1.12.0'
        $result=& $script:productionReadiness
        Assert-Setup ($result.Ready -and -not $result.Changed -and -not $result.StopAll -and $script:versionCalls -eq 1 -and $script:registrationCalls -eq 0 -and $script:pathRefreshes -eq 0 -and $script:sleeps.Count -eq 0)
    }
    Test-Setup 'unregistered WinGet is repaired once and verified before becoming ready' {
        Add-SetupVersion $false $null;Add-SetupVersion $true '1.12.0'
        $result=& $script:productionReadiness
        Assert-Setup ($result.Ready -and $result.Changed -and $script:registrationCalls -eq 1 -and $script:versionCalls -eq 2 -and $script:pathRefreshes -eq 1 -and $script:sleeps.Count -eq 0)
    }
    Test-Setup 'asynchronous registration waits once and verifies actual availability again' {
        Add-SetupVersion $false $null;Add-SetupVersion $false $null;Add-SetupVersion $true '1.12.0'
        $result=& $script:productionReadiness
        Assert-Setup ($result.Ready -and $script:registrationCalls -eq 1 -and $script:versionCalls -eq 3 -and $script:sleeps.Count -eq 1 -and $script:sleeps[0] -eq 2)
    }
    Test-Setup 'failed registration reports actionable failure and preserves process diagnostics' {
        $script:registrationResult=[pscustomobject]@{Success=$false;ExitCode=87;TimedOut=$false;Output='fixture registration output';Error='fixture registration stderr'}
        Add-SetupVersion $false $null;Add-SetupVersion $false $null
        $result=& $script:productionReadiness
        Assert-Setup (-not $result.Ready -and -not $result.Changed -and $script:registrationCalls -eq 1 -and $script:sleeps.Count -eq 0)
        Assert-Setup ($result.Detail -like '*Microsoft Store*' -and $result.ErrorDetails.ExitCode -eq 87 -and $result.ErrorDetails.Output -ceq 'fixture registration output' -and $result.ErrorDetails.ErrorOutput -ceq 'fixture registration stderr')
    }
    Test-Setup 'a successful registration exit alone cannot claim that WinGet is ready' {
        Add-SetupVersion $false $null;Add-SetupVersion $false $null;Add-SetupVersion $false $null
        $result=& $script:productionReadiness
        Assert-Setup (-not $result.Ready -and -not $result.Changed -and $script:registrationCalls -eq 1 -and $script:versionCalls -eq 3 -and $result.ErrorDetails.Command -ceq 'Add-AppxPackage')
    }
    Test-Setup 'an outdated or malformed WinGet version cannot pass readiness' {
        Add-SetupVersion $true '1.7.0';Add-SetupVersion $true 'broken-version';Add-SetupVersion $true '1.7.0'
        $result=& $script:productionReadiness
        Assert-Setup (-not $result.Ready -and -not $result.Changed -and $script:registrationCalls -eq 1 -and $script:versionCalls -eq 3)
    }
    Test-Setup 'a thrown registration error is retained without escaping or pretending success' {
        $script:registrationThrows=$true;Add-SetupVersion $false $null
        $result=& $script:productionReadiness
        Assert-Setup (-not $result.Ready -and -not $result.Changed -and $script:registrationCalls -eq 1 -and $result.ErrorDetails.Message -ceq 'fixture registration failure' -and $result.ErrorDetails.Position -and $result.ErrorDetails.Stack)
    }
    Test-Setup 'non-Windows readiness returns without probing or changing the machine' {
        $script:hostIsWindows=$false
        $result=& $script:productionReadiness
        Assert-Setup (-not $result.Ready -and -not $result.Changed -and $result.StopAll -and $script:registrationCalls -eq 0 -and $script:versionCalls -eq 0 -and $script:pathRefreshes -eq 0 -and $script:sleeps.Count -eq 0)
    }
} finally {
    foreach ($entry in $savedEnvironment.GetEnumerator()) { [Environment]::SetEnvironmentVariable($entry.Key,$entry.Value,'Process') }
    if ($originalSession) { $global:WhinsetSessionLog=$originalSession.Value }
    else { Remove-Variable -Name WhinsetSessionLog -Scope Global -ErrorAction SilentlyContinue }
}
$passed=@($script:tests | Where-Object Status -eq 'PASS').Count
$failed=@($script:tests | Where-Object Status -eq 'FAIL').Count
if ($EvidencePath) {
    $parent=Split-Path ([IO.Path]::GetFullPath($EvidencePath)) -Parent
    [void][IO.Directory]::CreateDirectory($parent)
    $evidence=[ordered]@{SchemaVersion=1;Scope='Real setup/readiness functions with mocked native installation, registration and persistence boundaries';PowerShell=$PSVersionTable.PSVersion.ToString();Passed=$passed;Failed=$failed;WindowsNative='NOT RUN';Tests=@($script:tests.ToArray())}
    [IO.File]::WriteAllText([IO.Path]::GetFullPath($EvidencePath),($evidence | ConvertTo-Json -Depth 10),(New-Object Text.UTF8Encoding($false)))
}
Write-Output ("PASS: $passed setup coordinator/readiness checks; FAIL: $failed; native Windows installation, App Installer registration, UAC and reboot NOT RUN.")
if ($failed) { exit 1 }
