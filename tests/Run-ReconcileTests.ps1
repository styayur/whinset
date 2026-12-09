#requires -Version 5.1
# Production preference resolution, state, operation graph and event serialization
# run against real temporary files. Windows paths are mapped into that directory;
# registry, volume identity, installer execution and native UAC are fixtures.
$ErrorActionPreference='Stop'
Set-StrictMode -Version Latest
$script:WhinsetRoot=Split-Path $PSScriptRoot -Parent
. (Join-Path $script:WhinsetRoot 'src/Configuration.ps1')
. (Join-Path $script:WhinsetRoot 'src/SetupNewPC.Core.ps1')
Get-ChildItem -LiteralPath (Join-Path $script:WhinsetRoot 'src/Whinset') -Filter '*.ps1' -File | Sort-Object Name | ForEach-Object { . $_.FullName }
$script:realGenesisRead=(Get-Command Read-WhinsetGenesisJson).ScriptBlock
$script:realJsonWrite=(Get-Command Write-WhinsetJsonFileAtomically).ScriptBlock
$testRoot=Join-Path ([IO.Path]::GetTempPath()) ('Whinset-reconcile-'+[guid]::NewGuid().ToString('N'))
$script:caseRoot=$testRoot
$savedEnvironment=@{}
foreach($name in @('WHINSET_STORAGE_CONFIG','WHINSET_DATA_ROOT','WHINSET_INSTALL_ROOT','WHINSET_PROGRESS','WHINSET_BOOT_ID')) { $savedEnvironment[$name]=[Environment]::GetEnvironmentVariable($name,'Process') }
$script:passed=0;$script:failed=0

function Assert-Reconcile([bool]$Value,[string]$Message='Assertion failed') { if(-not $Value){throw $Message} }
function Convert-ReconcileTestPath([string]$Value) {
    foreach($nativePath in @($testRoot,$script:WhinsetRoot)) {
        $nativeRoot=$nativePath.TrimEnd([IO.Path]::DirectorySeparatorChar,[IO.Path]::AltDirectorySeparatorChar)
        if($Value -ieq $nativeRoot -or $Value.StartsWith($nativeRoot+[IO.Path]::DirectorySeparatorChar,[StringComparison]::OrdinalIgnoreCase)) { return $Value }
    }
    if($Value -match '^D:\\') { return (Join-Path $script:caseRoot ('D/'+$Value.Substring(3).Replace('\','/'))) }
    return $Value
}
function Test-Path {
    [CmdletBinding(DefaultParameterSetName='Path')]
    param([Parameter(Position=0,ParameterSetName='Path')][string[]]$Path,[Parameter(ParameterSetName='LiteralPath')][string[]]$LiteralPath,[string]$PathType='Any')
    $arguments=@{PathType=$PathType}
    if($PSCmdlet.ParameterSetName -eq 'LiteralPath') { $arguments.LiteralPath=@($LiteralPath | ForEach-Object {Convert-ReconcileTestPath $_}) }
    else { $arguments.Path=@($Path | ForEach-Object {Convert-ReconcileTestPath $_}) }
    return (Microsoft.PowerShell.Management\Test-Path @arguments)
}
function Read-WhinsetGenesisJson { param($Path) return (& $script:realGenesisRead -Path (Convert-ReconcileTestPath $Path)) }
function Write-WhinsetJsonFileAtomically { param($Path,$Value,[int]$Depth=40) & $script:realJsonWrite -Path (Convert-ReconcileTestPath $Path) -Value $Value -Depth $Depth }
function Assert-WhinsetStorageBindings { param($Storage) }
function Assert-WhinsetManagedDirectory { param($Path,$Storage,$Role) Assert-Reconcile ($Role -eq 'State') 'Only the preferences State directory is expected here.' }
function Invoke-WhinsetExternalCommand { throw 'Native programs must never run in this fixture suite.' }
function Initialize-WhinsetPackageManager { return [pscustomobject]@{Ready=$true;Changed=$false;StopAll=$false;Detail='fixture package manager is ready';ErrorDetails=$null} }
function Get-WhinsetMachineIdentity { return @{ComputerName='fixture';UserSid='S-1-5-21-reconcile'} }
function Test-Reconcile([string]$Name,[scriptblock]$Action) {
    $script:caseRoot=Join-Path $testRoot ('case-'+[string]($script:passed+$script:failed+1))
    New-Item -ItemType Directory -Path $script:caseRoot -Force | Out-Null
    $env:WHINSET_STORAGE_CONFIG=$null;$env:WHINSET_DATA_ROOT=$null;$env:WHINSET_INSTALL_ROOT=$null;$env:WHINSET_PROGRESS='0';$env:WHINSET_BOOT_ID='fixture-boot'
    try { & $Action;$script:passed++;Write-Output ('PASS '+$Name) }
    catch { $script:failed++;Write-Output ('FAIL '+$Name+': '+[string]$_+' '+$_.ScriptStackTrace) }
}
function New-ReconcileSettings([string[]]$Packages=@('uv','fnm'),[string]$State='D:\data\whinset',[switch]$Bound) {
    $value=Read-WhinsetGenesisSettings -Path (Join-Path $script:WhinsetRoot 'config/genesis.json')
    $value.Storage.Roots.State=$State
    $value.Selection.Packages=$Packages
    $value.Selection.PythonVersion='3.13';$value.Selection.ConfigureEnvironment=$true;$value.Selection.SkipCondaInit=$false
    $value.ArtifactSources=@([pscustomobject]@{Path='E:\offline\my-whinset';RequiredForDailyUse=$false})
    if($Bound) { $value.Storage.Bindings=@([pscustomobject]@{DriveLetter='D';VolumeUniqueId='fixture-volume-d';DiskUniqueId='fixture-disk-d';PartitionGuid='';PartitionOffset='';FileSystem='NTFS';BusType='SATA'}) }
    return (ConvertTo-WhinsetGenesisSettings $value)
}
function Write-ReconcilePreferences($Settings,[switch]$StorageOnly) {
    Write-WhinsetJsonFileAtomically -Path ($Settings.Storage.Roots.State+'\storage.json') -Value $Settings.Storage
    if(-not $StorageOnly) { Write-WhinsetJsonFileAtomically -Path ($Settings.Storage.Roots.State+'\settings.json') -Value $Settings }
}
function New-ReconcileOperation([string]$Id='package:Notepad3',[string]$Kind='package',[string]$Privilege='user') {
    $key=if($Id.StartsWith('package:')){$Id.Substring(8)}else{$Id}
    return [pscustomobject]@{Id=$Id;Name=$key;Kind=$Kind;Privilege=$Privilege;Action='install';PlannedAction='install';DependsOn=@();PackageKey=$key;PackageId=('fixture.'+$key);Source='winget';Architecture='auto';Scope='auto';Version=$null;VersionPolicy='latest';InstallLocation=('D:\apps\'+$key);Recovery=[pscustomobject]@{Class='automatic';Instructions='fixture'}}
}
function New-ReconcileContext([object[]]$Operations=@((New-ReconcileOperation))) {
    $settings=New-ReconcileSettings -Bound
    $identity=[pscustomobject]@{ComputerName='fixture';UserSid='S-1-5-21-reconcile';BootId='fixture-boot';PendingReboot=@()}
    $hash=[guid]::NewGuid().ToString('N')+('a'*32)
    $request=[pscustomobject]@{DataRoot='';Storage=$settings.Storage;Packages=@($Operations | Where-Object Kind -eq 'package' | ForEach-Object PackageKey);ConfigureEnvironment=$true;SkipCondaInit=$false;PythonVersion='3.13'}
    $plan=[pscustomobject]@{RunId=$hash.Substring(0,12);PlanHash=$hash;Environment=$identity;Request=$request;Execution=[pscustomobject]@{MaxAttempts=3;InstallTimeoutSeconds=30};Operations=$Operations;Order=@($Operations | ForEach-Object Id);Summary=[pscustomobject]@{RequiresElevation=(@($Operations|Where-Object Privilege -eq 'elevated').Count -gt 0)}}
    $paths=Get-WhinsetRunPaths -StateRoot $script:caseRoot -PlanHash $hash
    New-Item -ItemType Directory -Path $paths.RunDirectory -Force | Out-Null
    return [pscustomobject]@{Plan=$plan;Paths=$paths;State=(New-WhinsetRunState -Plan $plan -Environment $identity -Paths $paths)}
}
function New-ReconcileCliResult {
    $context=New-ReconcileContext
    Set-WhinsetOperationRecord -State $context.State -OperationId 'package:Notepad3' -Status AlreadyInstalled
    $context.State.Status='Complete'
    return [pscustomobject]@{ExitCode=0;Status='Complete';Plan=$context.Plan;State=$context.State;Paths=$context.Paths}
}
function Invoke-ReconcileInstallFixture([string]$Mode) {
    $context=New-ReconcileContext
    $script:installMode=$Mode;$script:probeCalls=0;$script:discoveryCalls=0;$script:installerCalls=0
    if($Mode -eq 'installer-failed') { $context.Plan.Execution.MaxAttempts=1 }
    function Initialize-WhinsetStorageProcess { param($Plan) }
    function Initialize-WhinsetOwnedStorageDirectory { param($Path,$Storage,$Role) }
    function Test-WhinsetPackageInstalled {
        param($Package,[switch]$AcceptAgreements)
        $script:probeCalls++
        if($script:probeCalls -gt 1 -and $script:installMode -eq 'probe-threw') { throw 'inventory service unavailable after successful installer' }
        return [pscustomobject]@{Installed=($script:probeCalls -gt 1 -and $script:installMode -ne 'probe-negative');VersionVerified=$true;Error='';ExitCode=0}
    }
    function Get-WhinsetPackageDiscovery {
        param($Package,$Storage,$Probe)
        $script:discoveryCalls++
        if($script:discoveryCalls -gt 1 -and $script:installMode -eq 'discovery-threw') { throw 'post-install discovery fixture failure' }
        $status=if(-not $Probe.Installed){'Missing'}elseif($script:installMode -eq 'conflicting-location'){'Conflict'}else{'Installed'}
        return [pscustomobject]@{Status=$status;Reusable=$Probe.Installed;DirectoryCompliance='Compliant';Path='D:\apps\Notepad3\Notepad3.exe';Version='fixture';Detail='fixture';Management='ExternalReadOnly'}
    }
    function Assert-WhinsetPackageLocation { param($Key,$Location,$Storage) if($script:installMode -eq 'wrong-location'){throw 'Requested installation directory is missing'} }
    function Invoke-WhinsetExternalCommand {
        param($FilePath,$ArgumentList,$TimeoutSeconds)
        $script:installerCalls++
        Assert-Reconcile ($FilePath -eq 'winget.exe' -and $ArgumentList -contains '--location' -and $ArgumentList -contains 'D:\apps\Notepad3')
        $success=$script:installMode -ne 'installer-failed'
        return [pscustomobject]@{Success=$success;ExitCode=$(if($success){0}else{1603});TimedOut=$false;Output='installer output fixture';Error=$(if($success){''}else{'native installer error fixture'})}
    }
    $phase=Invoke-WhinsetOperationGraph -Plan $context.Plan -State $context.State -Paths $context.Paths -Privilege user
    $saved=Read-WhinsetRunState -Path $context.Paths.StatePath
    $events=@(Get-Content -LiteralPath $context.Paths.EventsPath -Encoding UTF8 | ForEach-Object {$_|ConvertFrom-Json})
    return [pscustomobject]@{Context=$context;Record=$saved.Operations[0];Events=$events;InstallerCalls=$script:installerCalls;Phase=$phase}
}

try {
    Test-Reconcile 'No saved preferences yields the bundled default selection without creating files' {
        $settings=Resolve-WhinsetDesktopSettings
        Assert-Reconcile (($settings.Selection.Packages -join ',') -eq 'Notepad3,SevenZip,Git,GitHubCLI,fnm,uv')
        Assert-Reconcile (@(Get-ChildItem -LiteralPath $script:caseRoot -Recurse -File).Count -eq 0)
    }
    Test-Reconcile 'Saving settings round-trips choices and options while retaining executed volume bindings' {
        $bound=New-ReconcileSettings -Bound
        Write-ReconcilePreferences -Settings $bound -StorageOnly
        $chosen=New-ReconcileSettings -Packages @('Git','uv')
        Save-WhinsetDesktopSettings -Settings $chosen
        $stored=Resolve-WhinsetDesktopSettings
        Assert-Reconcile (($stored.Selection.Packages -join ',') -eq 'Git,uv' -and $stored.Selection.PythonVersion -eq '3.13' -and -not $stored.Selection.SkipCondaInit)
        Assert-Reconcile ($stored.Storage.Bindings.Count -eq 1 -and $stored.Storage.Bindings[0].VolumeUniqueId -eq 'fixture-volume-d')
        Assert-Reconcile ($stored.ArtifactSources[0].Path -eq 'E:\offline\my-whinset')
    }
    Test-Reconcile 'Saving an executed plan preserves its selection and the previously chosen artifact source' {
        $settings=New-ReconcileSettings -Bound
        Write-ReconcilePreferences $settings
        $request=[pscustomobject]@{Storage=$settings.Storage;DataRoot='';Packages=@('Git');PythonVersion='3.12';ConfigureEnvironment=$false;SkipCondaInit=$true}
        Save-WhinsetDesktopSettings -Plan ([pscustomobject]@{Request=$request})
        $stored=Resolve-WhinsetDesktopSettings
        Assert-Reconcile (($stored.Selection.Packages -join ',') -eq 'Git' -and $stored.Selection.PythonVersion -eq '3.12' -and -not $stored.Selection.ConfigureEnvironment -and $stored.Selection.SkipCondaInit)
        Assert-Reconcile ($stored.ArtifactSources[0].Path -eq 'E:\offline\my-whinset') 'An ordinary apply must not replace the saved artifact source with the bundled default.'
    }
    Test-Reconcile 'Unbound preferences cannot replace a different executed layout' {
        $settings=New-ReconcileSettings -Bound
        Write-ReconcilePreferences $settings
        $path=Convert-ReconcileTestPath ($settings.Storage.Roots.State+'\settings.json')
        $before=Get-WhinsetHashFile $path
        $settings.Storage.Roots.Projects='D:\different-work'; $settings.Storage.Bindings=@()
        $message=''
        try { Save-WhinsetDesktopSettings -Settings $settings } catch { $message=$_.Exception.Message }
        Assert-Reconcile ($message -match 'differs' -and (Get-WhinsetHashFile $path) -eq $before)
    }
    Test-Reconcile 'An explicitly selected current plan can replace a damaged old preferences file' {
        $settings=New-ReconcileSettings -Bound
        Write-ReconcilePreferences -Settings $settings -StorageOnly
        $path=Convert-ReconcileTestPath ($settings.Storage.Roots.State+'\settings.json')
        [IO.File]::WriteAllText($path,'{damaged old preferences',(New-Object Text.UTF8Encoding($false)))
        $request=[pscustomobject]@{Storage=$settings.Storage;DataRoot='';Packages=@('Git');PythonVersion='3.12';ConfigureEnvironment=$false;SkipCondaInit=$true}
        Save-WhinsetDesktopSettings -Plan ([pscustomobject]@{Request=$request})
        $restored=Resolve-WhinsetDesktopSettings
        Assert-Reconcile (($restored.Selection.Packages -join ',') -eq 'Git' -and $restored.Selection.PythonVersion -eq '3.12' -and $restored.Storage.Bindings[0].VolumeUniqueId -eq 'fixture-volume-d')
    }
    Test-Reconcile 'An explicit settings file takes precedence over a missing inherited storage file' {
        $settings=New-ReconcileSettings -Packages @('SevenZip')
        $explicit=Join-Path $script:caseRoot 'explicit.json'
        Write-WhinsetJsonFileAtomically -Path $explicit -Value $settings
        $env:WHINSET_STORAGE_CONFIG='D:\missing-state\storage.json'
        $resolved=Resolve-WhinsetDesktopSettings -SettingsPath $explicit
        Assert-Reconcile (($resolved.Selection.Packages -join ',') -eq 'SevenZip')
        $message='';try{$null=Resolve-WhinsetDesktopSettings}catch{$message=$_.Exception.Message}
        Assert-Reconcile ($message -match 'missing')
        $failure=Invoke-Whinset apply -Json | ConvertFrom-Json
        Assert-Reconcile (-not $failure.Ok -and $failure.ErrorDetails.Stack -match 'Resolve-WhinsetDesktopSettings' -and $failure.ErrorDetails.Position)
    }
    Test-Reconcile 'Legacy development selection is read from the actual managed state root' {
        $settings=New-ReconcileSettings -State 'D:\custom-state' -Bound
        Write-ReconcilePreferences -Settings $settings -StorageOnly
        Write-WhinsetJsonFileAtomically -Path 'D:\custom-state\development.json' -Value ([pscustomobject]@{SchemaVersion=1;Packages=@('Git','uv')})
        $env:WHINSET_STORAGE_CONFIG='D:\custom-state\storage.json'
        $resolved=Resolve-WhinsetDesktopSettings
        Assert-Reconcile ($resolved.Storage.Roots.State -eq 'D:\custom-state' -and ($resolved.Selection.Packages -join ',') -eq 'Git,uv')
        Assert-Reconcile ($resolved.Selection.PythonVersion -eq '3.15' -and $resolved.Selection.ConfigureEnvironment)
    }
    Test-Reconcile 'Complete saved settings are authoritative over an obsolete duplicate storage layout' {
        $settings=New-ReconcileSettings -Bound
        Write-ReconcilePreferences $settings
        $settings.Storage.Roots.Projects='D:\unexpected-projects'
        Write-WhinsetJsonFileAtomically -Path 'D:\data\whinset\settings.json' -Value $settings
        $resolved=Resolve-WhinsetDesktopSettings
        Assert-Reconcile ($resolved.Storage.Roots.Projects -eq 'D:\unexpected-projects' -and $resolved.Storage.Bindings[0].VolumeUniqueId -eq 'fixture-volume-d')
        $legacy=Read-WhinsetGenesisJson -Path 'D:\data\whinset\storage.json'
        Assert-Reconcile ($legacy.Roots.Projects -eq 'D:\work') 'Reading current settings must leave historical duplicates untouched.'
    }
    Test-Reconcile 'A single settings file is sufficient for default and inherited custom-state launches' {
        $settings=New-ReconcileSettings -Packages @('Git','WUTNet') -Bound
        Write-WhinsetJsonFileAtomically -Path 'D:\data\whinset\settings.json' -Value $settings
        $resolved=Resolve-WhinsetDesktopSettings
        Assert-Reconcile (($resolved.Selection.Packages -join ',') -eq 'Git,WUTNet')
        Assert-Reconcile (-not (Test-Path -LiteralPath 'D:\data\whinset\storage.json'))
        $settings.Storage.Roots.State='D:\custom-state'
        Write-WhinsetJsonFileAtomically -Path 'D:\custom-state\settings.json' -Value $settings
        $env:WHINSET_STORAGE_CONFIG='D:\custom-state\settings.json'
        $resolved=Resolve-WhinsetDesktopSettings
        Assert-Reconcile ($resolved.Storage.Roots.State -eq 'D:\custom-state' -and ($resolved.Selection.Packages -join ',') -eq 'Git,WUTNet')
    }
    Test-Reconcile 'An old storage pointer uses valid adjacent settings even when the old duplicate is missing or damaged' {
        $settings=New-ReconcileSettings -State 'D:\custom-state' -Packages @('SevenZip') -Bound
        Write-WhinsetJsonFileAtomically -Path 'D:\custom-state\settings.json' -Value $settings
        $env:WHINSET_STORAGE_CONFIG='D:\custom-state\storage.json'
        Assert-Reconcile (((Resolve-WhinsetDesktopSettings).Selection.Packages -join ',') -eq 'SevenZip')
        [IO.File]::WriteAllText((Convert-ReconcileTestPath 'D:\custom-state\storage.json'),'{obsolete damaged duplicate')
        Assert-Reconcile (((Resolve-WhinsetDesktopSettings).Selection.Packages -join ',') -eq 'SevenZip')
    }
    Test-Reconcile 'Damaged current settings do not silently revert to an older layout or C drive' {
        $settings=New-ReconcileSettings -Bound
        Write-ReconcilePreferences $settings
        [IO.File]::WriteAllText((Convert-ReconcileTestPath 'D:\data\whinset\settings.json'),'{damaged current authority')
        $message='';try{$null=Resolve-WhinsetDesktopSettings}catch{$message=$_.Exception.Message}
        Assert-Reconcile ([bool]$message)
        $settings.Storage.Roots.Cache='C:\cache'
        Write-WhinsetJsonFileAtomically -Path 'D:\data\whinset\settings.json' -Value $settings
        $message='';try{$null=Resolve-WhinsetDesktopSettings}catch{$message=$_.Exception.Message}
        Assert-Reconcile ($message -match 'C:')
    }
    Test-Reconcile 'A storage-only save preserves the complete selection and creates no duplicate preference files' {
        $settings=New-ReconcileSettings -Packages @('Git','uv','WUTNet') -Bound
        Write-WhinsetJsonFileAtomically -Path 'D:\data\whinset\settings.json' -Value $settings
        $request=[pscustomobject]@{Storage=$settings.Storage;DataRoot='';Packages=@('Git','uv');PythonVersion='3.12';ConfigureEnvironment=$false;SkipCondaInit=$true}
        Save-WhinsetDesktopSettings -Plan ([pscustomobject]@{Request=$request}) -StorageOnly
        $resolved=Resolve-WhinsetDesktopSettings
        Assert-Reconcile (($resolved.Selection.Packages -join ',') -eq 'Git,uv,WUTNet' -and $resolved.Selection.PythonVersion -eq '3.13')
        Assert-Reconcile ($resolved.ArtifactSources[0].Path -eq 'E:\offline\my-whinset')
        Assert-Reconcile (-not (Test-Path -LiteralPath 'D:\data\whinset\storage.json') -and -not (Test-Path -LiteralPath 'D:\data\whinset\development.json'))
    }
    Test-Reconcile 'Executed bound settings can replace obsolete roots while retaining live binding verification' {
        $settings=New-ReconcileSettings -Bound
        Write-ReconcilePreferences $settings
        $settings.Storage.Roots.Projects='D:\new-work'
        $script:checkedSettingsBinding=''
        function Assert-WhinsetStorageBindings { param($Storage) $script:checkedSettingsBinding=$Storage.Bindings[0].VolumeUniqueId }
        Save-WhinsetDesktopSettings -Settings $settings
        Assert-Reconcile ($script:checkedSettingsBinding -eq 'fixture-volume-d' -and (Resolve-WhinsetDesktopSettings).Storage.Roots.Projects -eq 'D:\new-work')
        $path=Convert-ReconcileTestPath 'D:\data\whinset\settings.json';$before=Get-WhinsetHashFile $path
        function Assert-WhinsetStorageBindings { param($Storage) throw 'fixture changed volume identity' }
        $message='';try{Save-WhinsetDesktopSettings -Settings $settings}catch{$message=$_.Exception.Message}
        Assert-Reconcile ($message -match 'changed volume' -and (Get-WhinsetHashFile $path) -eq $before)
    }
    Test-Reconcile 'The actual storage operation writes only current settings and preserves old compatibility files byte for byte' {
        $settings=New-ReconcileSettings -Packages @('Git','WUTNet') -Bound
        Write-ReconcilePreferences -Settings $settings -StorageOnly
        Write-WhinsetJsonFileAtomically -Path 'D:\data\whinset\development.json' -Value ([pscustomobject]@{SchemaVersion=1;Packages=@('Git','WUTNet')})
        $legacyStorage=Convert-ReconcileTestPath 'D:\data\whinset\storage.json'
        $legacySelection=Convert-ReconcileTestPath 'D:\data\whinset\development.json'
        $storageHash=Get-WhinsetHashFile $legacyStorage;$selectionHash=Get-WhinsetHashFile $legacySelection
        function Initialize-WhinsetStorageProcess { param($Plan) }
        function Get-WhinsetStorageEnvironment { param($Plan) return [ordered]@{} }
        $request=[pscustomobject]@{Storage=$settings.Storage;DataRoot='';Packages=@('Git');PythonVersion='3.13';ConfigureEnvironment=$true;SkipCondaInit=$false}
        $result=Invoke-WhinsetStorageOperation -Plan ([pscustomobject]@{Request=$request})
        Assert-Reconcile ($result.Status -eq 'Succeeded' -and (Test-Path -LiteralPath 'D:\data\whinset\settings.json'))
        Assert-Reconcile ((Get-WhinsetHashFile $legacyStorage) -eq $storageHash -and (Get-WhinsetHashFile $legacySelection) -eq $selectionHash)
        Assert-Reconcile ((Resolve-WhinsetDesktopSettings).Storage.Bindings[0].VolumeUniqueId -eq 'fixture-volume-d')
        Assert-Reconcile (((Resolve-WhinsetDesktopSettings).Selection.Packages -join ',') -eq 'Git,WUTNet') 'Initial migration must preserve the complete historical selection until the unified setup saves its actual choices.'
    }
    Test-Reconcile 'Bare CLI apply loads saved choices and bound roots even with an inherited legacy DataRoot' {
        $settings=New-ReconcileSettings -Packages @('Git','uv') -State 'D:\custom-state' -Bound
        Write-ReconcilePreferences $settings
        $env:WHINSET_STORAGE_CONFIG='D:\custom-state\storage.json';$env:WHINSET_DATA_ROOT='D:\old-data'
        $script:cliRequest=$null
        function Invoke-WhinsetApply {
            param($Storage,$DataRoot,$StateDirectory,$Profile,$Package,[switch]$AcceptAgreements,[switch]$ConfigureEnvironment,[switch]$SkipCondaInit,$PythonVersion)
            $script:cliRequest=[pscustomobject]@{Storage=$Storage;DataRoot=$DataRoot;StateDirectory=$StateDirectory;Profile=$Profile;Packages=$Package;Accepted=[bool]$AcceptAgreements;Configure=[bool]$ConfigureEnvironment;SkipInit=[bool]$SkipCondaInit;Python=$PythonVersion}
            return (New-ReconcileCliResult)
        }
        $output=@(Invoke-Whinset apply -Json)
        Assert-Reconcile ($output.Count -eq 1 -and ($output[0]|ConvertFrom-Json).Ok -and $global:LASTEXITCODE -eq 0)
        Assert-Reconcile ($script:cliRequest.Profile -eq 'Custom' -and ($script:cliRequest.Packages -join ',') -eq 'Git,uv' -and $script:cliRequest.Accepted)
        Assert-Reconcile ($script:cliRequest.StateDirectory -eq 'D:\custom-state' -and -not $script:cliRequest.DataRoot -and $script:cliRequest.Storage.Bindings.Count -eq 1)
        Assert-Reconcile ($script:cliRequest.Python -eq '3.13' -and $script:cliRequest.Configure -and -not $script:cliRequest.SkipInit)
    }
    Test-Reconcile 'Explicit CLI package, profile and false runtime switches override saved defaults' {
        Write-ReconcilePreferences (New-ReconcileSettings -Bound)
        $script:cliRequests=@()
        function Invoke-WhinsetApply {
            param($Profile,$Package,[switch]$ConfigureEnvironment,[switch]$SkipCondaInit,$PythonVersion)
            $script:cliRequests+=[pscustomobject]@{Profile=$Profile;Packages=@($Package);Configure=[bool]$ConfigureEnvironment;SkipInit=[bool]$SkipCondaInit;Python=$PythonVersion}
            return (New-ReconcileCliResult)
        }
        $first=Invoke-Whinset apply -Package SevenZip -ConfigureEnvironment:$false -SkipCondaInit:$true -PythonVersion 3.12 -Json | ConvertFrom-Json
        $second=Invoke-Whinset apply -Profile Minimal -ConfigureEnvironment:$false -Json | ConvertFrom-Json
        Assert-Reconcile ($first.Ok -and $second.Ok -and $script:cliRequests.Count -eq 2)
        Assert-Reconcile (($script:cliRequests[0].Packages -join ',') -eq 'SevenZip' -and -not $script:cliRequests[0].Configure -and $script:cliRequests[0].SkipInit -and $script:cliRequests[0].Python -eq '3.12')
        Assert-Reconcile ($script:cliRequests[1].Profile -eq 'Minimal' -and $script:cliRequests[1].Packages.Count -eq 0 -and -not $script:cliRequests[1].Configure)
    }
    Test-Reconcile 'Explicit CLI Storage, DataRoot and SettingsPath bypass broken inherited preferences' {
        $env:WHINSET_STORAGE_CONFIG='D:\missing-state\storage.json'
        $script:cliRequests=@()
        function Invoke-WhinsetApply { param($Storage,$DataRoot,$Package) $script:cliRequests+=[pscustomobject]@{Storage=$Storage;DataRoot=$DataRoot;Packages=@($Package)};return (New-ReconcileCliResult) }
        $settings=New-ReconcileSettings
        $first=Invoke-Whinset apply -Storage $settings.Storage -Package Git -Json | ConvertFrom-Json
        $second=Invoke-Whinset apply -DataRoot 'D:\explicit-data' -Package Git -Json | ConvertFrom-Json
        $explicit=Join-Path $script:caseRoot 'explicit-cli.json'
        Write-WhinsetJsonFileAtomically -Path $explicit -Value $settings
        $third=Invoke-Whinset apply -SettingsPath $explicit -Json | ConvertFrom-Json
        Assert-Reconcile ($first.Ok -and $second.Ok -and $third.Ok -and $script:cliRequests.Count -eq 3)
        Assert-Reconcile ($script:cliRequests[0].Storage.Roots.Apps -eq 'D:\apps' -and -not $script:cliRequests[0].DataRoot)
        Assert-Reconcile ($null -eq $script:cliRequests[1].Storage -and $script:cliRequests[1].DataRoot -eq 'D:\explicit-data')
        Assert-Reconcile ($script:cliRequests[2].Storage.Roots.State -eq $settings.Storage.Roots.State -and ($script:cliRequests[2].Packages -join ',') -eq 'uv,fnm')
    }
    Test-Reconcile 'CLI apply persists the explicit file artifact source with the actual executed selection' {
        Write-ReconcilePreferences (New-ReconcileSettings -Bound)
        $settings=New-ReconcileSettings -Packages @('Git')
        $settings.ArtifactSources=@([pscustomobject]@{Path='E:\fresh\materials';RequiredForDailyUse=$false})
        $settings.Selection.ConfigureEnvironment=$false;$settings.Selection.PythonVersion='3.12'
        $explicit=Join-Path $script:caseRoot 'new-explicit-settings.json'
        Write-WhinsetJsonFileAtomically -Path $explicit -Value $settings
        function Invoke-WhinsetApply {
            param($Storage,$Package,[switch]$ConfigureEnvironment,[switch]$SkipCondaInit,$PythonVersion)
            $context=New-ReconcileContext @((New-ReconcileOperation 'package:Git'))
            $context.Plan.Request.Storage=$Storage;$context.Plan.Request.Packages=@($Package)
            $context.Plan.Request.ConfigureEnvironment=[bool]$ConfigureEnvironment;$context.Plan.Request.SkipCondaInit=[bool]$SkipCondaInit;$context.Plan.Request.PythonVersion=$PythonVersion
            Save-WhinsetDesktopSettings -Plan $context.Plan
            Set-WhinsetOperationRecord -State $context.State -OperationId 'package:Git' -Status AlreadyInstalled
            $context.State.Status='Complete'
            return [pscustomobject]@{ExitCode=0;Status='Complete';Plan=$context.Plan;State=$context.State;Paths=$context.Paths}
        }
        $result=Invoke-Whinset apply -SettingsPath $explicit -Json | ConvertFrom-Json
        Assert-Reconcile $result.Ok
        $stored=Resolve-WhinsetDesktopSettings
        Assert-Reconcile ($stored.ArtifactSources[0].Path -eq 'E:\fresh\materials') 'Explicit artifact preferences must survive the next ordinary launch.'
        Assert-Reconcile (($stored.Selection.Packages -join ',') -eq 'Git' -and -not $stored.Selection.ConfigureEnvironment -and $stored.Selection.PythonVersion -eq '3.12' -and $stored.Storage.Bindings.Count -eq 1)
    }
    Test-Reconcile 'A preferences-save failure keeps software results and preserves an existing nonzero exit code' {
        . (Join-Path $script:WhinsetRoot 'scripts/Session-Log.ps1')
        # The portable fixture may live on a Windows runner's C: temporary
        # volume; restrict this logging-only substitute to this exact case.
        function Test-WhinsetSessionLogPath { param($Path) return $Path.StartsWith(($script:caseRoot+[IO.Path]::DirectorySeparatorChar),[StringComparison]::OrdinalIgnoreCase) }
        $previousSession=Get-Variable -Name WhinsetSessionLog -Scope Global -ErrorAction SilentlyContinue
        $logContext=Start-WhinsetSessionLog -SourceRoot $script:WhinsetRoot -PreferredRoot (Join-Path $script:caseRoot 'session') -Quiet
        function Save-WhinsetDesktopSettings { param($Settings) throw 'preferences file write fixture failure' }
        function Invoke-WhinsetApply {
            $context=New-ReconcileContext
            $status=if($script:softwareExitCode -eq 3010){'AwaitingReboot'}else{'AlreadyInstalled'}
            Set-WhinsetOperationRecord -State $context.State -OperationId 'package:Notepad3' -Status $status -ExitCode $script:softwareExitCode -RebootRequired:($script:softwareExitCode -eq 3010)
            $context.State.Status=if($script:softwareExitCode -eq 3010){'AwaitingReboot'}else{'Complete'}
            Save-WhinsetRunState -State $context.State -Paths $context.Paths
            $script:softwareContext=$context
            return [pscustomobject]@{ExitCode=$script:softwareExitCode;Status=$context.State.Status;Plan=$context.Plan;State=$context.State;Paths=$context.Paths;Error='original software diagnostic'}
        }
        try { foreach($script:softwareExitCode in @(0,3010)) {
            $result=Invoke-Whinset apply -Json | ConvertFrom-Json
            $expectedCode=if($script:softwareExitCode -eq 0){1}else{$script:softwareExitCode}
            $expectedStatus=if($script:softwareExitCode -eq 0){'AlreadyInstalled'}else{'AwaitingReboot'}
            Assert-Reconcile (-not $result.Ok -and $result.ExitCode -eq $expectedCode -and $global:LASTEXITCODE -eq $expectedCode)
            Assert-Reconcile ($result.State.Operations[0].Status -eq $expectedStatus -and $result.State.RunId -eq $script:softwareContext.State.RunId)
            $stored=Read-WhinsetRunState $script:softwareContext.Paths.StatePath
            Assert-Reconcile ($stored.Operations[0].Status -eq $expectedStatus -and $stored.Operations[0].ExitCode -eq $script:softwareExitCode)
            $preferenceResult=@($result.Results | Where-Object Id -eq 'config:preferences')
            Assert-Reconcile ($result.Error -match 'original software diagnostic' -and $preferenceResult.Count -eq 1 -and $preferenceResult[0].Error -eq 'preferences file write fixture failure' -and $preferenceResult[0].ErrorDetails.Phase -eq 'Configuration' -and $preferenceResult[0].ErrorDetails.Stack -match 'Save-WhinsetDesktopSettings' -and $preferenceResult[0].ErrorDetails.Position)
            $sessionSummary=Read-WhinsetJsonFile -Path $logContext.SummaryPath
            $loggedPreference=@($sessionSummary.Results | Where-Object Id -eq 'config:preferences')
            Assert-Reconcile ($loggedPreference.Count -eq 1 -and $loggedPreference[0].Error -eq $preferenceResult[0].Error -and $loggedPreference[0].ErrorDetails.Stack -eq $preferenceResult[0].ErrorDetails.Stack -and $loggedPreference[0].ErrorDetails.Position -eq $preferenceResult[0].ErrorDetails.Position) 'The public CLI startup log must retain the same final-save result, not only stdout JSON.'
        } } finally {
            Stop-WhinsetSessionLog -Context $logContext -ExitCode 1
            if ($previousSession) { $global:WhinsetSessionLog=$previousSession.Value }
            else { Remove-Variable -Name WhinsetSessionLog -Scope Global -ErrorAction SilentlyContinue }
        }
    }
    Test-Reconcile 'A graph exception keeps its stack in state, event and report while independent work continues' {
        $context=New-ReconcileContext @((New-ReconcileOperation),(New-ReconcileOperation 'package:Git'))
        function Invoke-ReconcileMissingPath { return ([pscustomobject]@{Other='fixture'}).Path }
        function Invoke-WhinsetOperationInternal { param($Plan,$State,$Operation,$Paths) if($Operation.PackageKey -eq 'Notepad3'){Invoke-ReconcileMissingPath};return (New-WhinsetOperationResult -Status Succeeded -ExitCode 0) }
        $phase=Invoke-WhinsetOperationGraph -Plan $context.Plan -State $context.State -Paths $context.Paths -Privilege user
        $saved=Read-WhinsetRunState $context.Paths.StatePath
        $failed=Get-WhinsetOperationRecord -State $saved -OperationId 'package:Notepad3'
        Assert-Reconcile (-not $phase.StopAll -and (Get-WhinsetOperationRecord $saved 'package:Git').Status -eq 'Succeeded')
        Assert-Reconcile ($failed.Status -eq 'Failed' -and $failed.Phase -eq 'Discovery' -and $failed.ErrorDetails.Stack -match 'Invoke-ReconcileMissingPath' -and $failed.ErrorDetails.Position -and $failed.ErrorDetails.Category -match 'PropertyNotFound')
        $events=@(Get-Content -LiteralPath $context.Paths.EventsPath -Encoding UTF8 | ForEach-Object {$_|ConvertFrom-Json})
        $failure=@($events | Where-Object {$_.Type -eq 'operation.end' -and $_.OperationId -eq 'package:Notepad3'})[0]
        Assert-Reconcile ($failure.ErrorDetails.Stack -eq $failed.ErrorDetails.Stack -and $failure.Phase -eq 'Discovery')
        $null=Write-WhinsetRunReport -Plan $context.Plan -State $saved -Paths $context.Paths
        $report=Read-WhinsetJsonFile $context.Paths.ReportPath
        Assert-Reconcile ($report.PackageResults[0].ErrorDetails.Stack -eq $failed.ErrorDetails.Stack)
    }
    Test-Reconcile 'Legacy state gains diagnostic fields and a successful update clears stale diagnostics' {
        $context=New-ReconcileContext
        foreach($name in @('Phase','InstallationStatus','VerificationStatus','ErrorDetails')){$context.State.Operations[0].PSObject.Properties.Remove($name)}
        Write-WhinsetJsonFileAtomically -Path $context.Paths.StatePath -Value $context.State
        $loaded=Read-WhinsetRunState $context.Paths.StatePath
        Assert-Reconcile ($null -ne $loaded.Operations[0].PSObject.Properties['ErrorDetails'] -and $loaded.Operations[0].Phase -eq '')
        Set-WhinsetOperationRecord -State $loaded -OperationId 'package:Notepad3' -Status Failed -Error old -Phase Verification -InstallationStatus Installed -VerificationStatus Failed -ErrorDetails ([pscustomobject]@{Message='old';Stack='old stack'})
        Set-WhinsetOperationRecord -State $loaded -OperationId 'package:Notepad3' -Status AlreadyInstalled -Phase Complete -InstallationStatus Existing -VerificationStatus Passed
        Save-WhinsetRunState -State $loaded -Paths $context.Paths
        $readBack=Read-WhinsetRunState $context.Paths.StatePath
        Assert-Reconcile ($readBack.Operations[0].Status -eq 'AlreadyInstalled' -and $null -eq $readBack.Operations[0].ErrorDetails -and -not $readBack.Operations[0].Error -and $readBack.Operations[0].VerificationStatus -eq 'Passed')
    }
    Test-Reconcile 'Successful installer followed by a discovery exception runs once and records installed-but-unverified' {
        $case=Invoke-ReconcileInstallFixture discovery-threw
        Assert-Reconcile ($case.InstallerCalls -eq 1 -and $case.Record.Status -eq 'Failed' -and $case.Record.ExitCode -eq 0)
        Assert-Reconcile ($case.Record.Phase -eq 'Verification' -and $case.Record.InstallationStatus -eq 'Installed' -and $case.Record.VerificationStatus -eq 'Failed')
        Assert-Reconcile ($case.Record.ErrorDetails.Stack -match 'Get-WhinsetPackageDiscovery' -and $case.Record.ErrorDetails.Position)
        Assert-Reconcile (@($case.Events | Where-Object Type -eq 'install.start').Count -eq 1 -and @($case.Events | Where-Object Type -eq 'install.end')[0].ExitCode -eq 0)
        $end=@($case.Events|Where-Object Type -eq 'operation.end')[0]
        Assert-Reconcile ($end.InstallationStatus -eq 'Installed' -and $end.ErrorDetails.Stack -eq $case.Record.ErrorDetails.Stack)
    }
    Test-Reconcile 'A failed or negative probe after installer success never launches that installer again' {
        foreach($mode in @('probe-threw','probe-negative')) {
            $case=Invoke-ReconcileInstallFixture $mode
            Assert-Reconcile ($case.InstallerCalls -eq 1 -and $case.Record.Status -eq 'Failed' -and $case.Record.ExitCode -eq 0 -and $case.Record.Phase -eq 'Verification' -and $case.Record.InstallationStatus -eq 'Unknown' -and $case.Record.VerificationStatus -eq 'Failed') $mode
        }
    }
    Test-Reconcile 'Wrong or conflicting post-install locations remain failed without a duplicate installation' {
        foreach($mode in @('wrong-location','conflicting-location')) {
            $case=Invoke-ReconcileInstallFixture $mode
            Assert-Reconcile ($case.InstallerCalls -eq 1 -and $case.Record.Status -eq 'Failed' -and $case.Record.InstallationStatus -eq 'Installed' -and $case.Record.VerificationStatus -eq 'Failed') $mode
        }
    }
    Test-Reconcile 'A native installer failure retains its exit code, arguments and output' {
        $case=Invoke-ReconcileInstallFixture installer-failed
        Assert-Reconcile ($case.InstallerCalls -eq 1 -and $case.Record.Phase -eq 'Installation' -and $case.Record.InstallationStatus -eq 'Failed' -and $case.Record.ExitCode -eq 1603)
        Assert-Reconcile ($case.Record.ErrorDetails.Command -eq 'winget.exe' -and $case.Record.ErrorDetails.Arguments -contains '--location' -and $case.Record.ErrorDetails.Output -eq 'installer output fixture' -and $case.Record.ErrorDetails.ErrorOutput -eq 'native installer error fixture')
    }
    Test-Reconcile 'Preflight discovery failure affects only its package and records a diagnostic event' {
        $context=New-ReconcileContext @((New-ReconcileOperation),(New-ReconcileOperation 'package:Git'))
        function Test-WhinsetPackageInstalled { param($Package,[switch]$AcceptAgreements) return [pscustomobject]@{Installed=$true;VersionVerified=$true;Error='';ExitCode=0} }
        function Get-WhinsetPackageDiscovery { param($Package,$Storage,$Probe) if($Package.Key -eq 'Notepad3'){throw 'single-package preflight fixture'};return [pscustomobject]@{Status='Installed';Reusable=$true;Path='D:\apps\Git\cmd\git.exe';Detail='fixture';DirectoryCompliance='Compliant';Management='ExternalReadOnly'} }
        Invoke-WhinsetPackagePreflightRecheck -Plan $context.Plan -State $context.State -Paths $context.Paths
        $saved=Read-WhinsetRunState $context.Paths.StatePath
        Assert-Reconcile ((Get-WhinsetOperationRecord $saved 'package:Notepad3').ErrorDetails.Stack -match 'Get-WhinsetPackageDiscovery')
        Assert-Reconcile ((Get-WhinsetOperationRecord $saved 'package:Git').Status -eq 'AlreadyInstalled')
        $event=Get-Content -LiteralPath $context.Paths.EventsPath -Encoding UTF8 | ConvertFrom-Json
        Assert-Reconcile ($event.OperationId -eq 'package:Notepad3' -and $event.Phase -eq 'Discovery' -and $event.ErrorDetails.Message -eq 'single-package preflight fixture')
    }
    Test-Reconcile 'Fresh preflight keeps an installed prior failure but still enforces its requested installation directory' {
        $context=New-ReconcileContext
        $context.State.Operations[0].Attempts=1;$context.State.Operations[0].Status='Failed'
        function Test-WhinsetPackageInstalled { param($Package,[switch]$AcceptAgreements) return [pscustomobject]@{Installed=$true;VersionVerified=$true;Error='';ExitCode=0} }
        function Get-WhinsetPackageDiscovery { param($Package,$Storage,$Probe) return [pscustomobject]@{Status='Installed';Reusable=$true;Path='D:\apps\Notepad3\Notepad3.exe';Detail='fixture';DirectoryCompliance='Compliant';Management='ExternalReadOnly'} }
        $script:wrongLocation=$false;$script:locationChecks=0
        function Assert-WhinsetPackageLocation { param($Key,$Location,$Storage) $script:locationChecks++;if($script:wrongLocation){throw 'prior installer ignored requested directory'} }
        Invoke-WhinsetPackagePreflightRecheck -Plan $context.Plan -State $context.State -Paths $context.Paths
        Assert-Reconcile ($context.State.Operations[0].Status -eq 'AlreadyInstalled' -and $context.State.Operations[0].InstallationStatus -eq 'Existing' -and $script:locationChecks -eq 1)
        $script:wrongLocation=$true
        Invoke-WhinsetPackagePreflightRecheck -Plan $context.Plan -State $context.State -Paths $context.Paths
        Assert-Reconcile ($context.State.Operations[0].Status -eq 'Blocked' -and $context.State.Operations[0].Phase -eq 'Verification' -and $context.State.Operations[0].ErrorDetails.Stack -and $script:locationChecks -eq 2)
    }
    Test-Reconcile 'A partial prior run rechecks only the selected repeatable environment tasks and retains install attempts' {
        $operations=@((New-ReconcileOperation),(New-ReconcileOperation 'package:Git'))
        foreach($kind in @('config-storage','config-uv-guard','config-uv','config-fnm','config-git-lfs','wsl-features')){$operations+=New-ReconcileOperation -Id $kind -Kind $kind}
        $context=New-ReconcileContext $operations
        foreach($record in $context.State.Operations){$record.Status='Succeeded';$record.Attempts=1}
        $context.State.Operations[0].Status='Failed';$context.State.Operations[0].Attempts=2
        $context.State.Status='CompletedWithFailures'
        Save-WhinsetRunState -State $context.State -Paths $context.Paths
        $reopened=Get-WhinsetRunContext -Plan $context.Plan -Environment $context.Plan.Environment -StateRoot $script:caseRoot
        $repeatable=@('config-storage','config-uv-guard','config-uv','config-fnm')
        Assert-Reconcile ((Get-WhinsetOperationRecord $reopened.State 'package:Notepad3').Attempts -eq 2 -and (Get-WhinsetOperationRecord $reopened.State 'package:Git').Status -eq 'Succeeded')
        foreach($id in $repeatable){Assert-Reconcile ((Get-WhinsetOperationRecord $reopened.State $id).Status -eq 'Pending') ("Must recheck "+$id)}
        Assert-Reconcile ((Get-WhinsetOperationRecord $reopened.State 'config-git-lfs').Status -eq 'Succeeded' -and (Get-WhinsetOperationRecord $reopened.State 'wsl-features').Status -eq 'Succeeded')
        # Model changed external state at the native configuration boundary.
        $script:configured=@{};$script:executed=@()
        function Invoke-WhinsetOperationInternal { param($Plan,$State,$Operation,$Paths) $script:executed+=$Operation.Id;if($Operation.Kind -eq 'package'){return (New-WhinsetOperationResult -Status AlreadyInstalled)};$script:configured[$Operation.Id]=$true;return (New-WhinsetOperationResult -Status Succeeded) }
        $null=Invoke-WhinsetOperationGraph -Plan $context.Plan -State $reopened.State -Paths $reopened.Paths -Privilege user
        Assert-Reconcile ($script:configured.Count -eq 4 -and $script:executed -notcontains 'package:Git' -and $script:executed -notcontains 'config-git-lfs' -and $script:executed -notcontains 'wsl-features')
    }
    Test-Reconcile 'An unchanged boot preserves the reboot gate before any fresh environment work' {
        $context=New-ReconcileContext @((New-ReconcileOperation),(New-ReconcileOperation -Id 'config-uv' -Kind 'config-uv'))
        $context.State.Status='AwaitingReboot';$context.State.RebootRequired=$true
        $context.State.Operations[0].Status='AwaitingReboot';$context.State.Operations[0].Attempts=1
        $context.State.Operations[1].Status='Succeeded'
        Save-WhinsetRunState -State $context.State -Paths $context.Paths
        $reopened=Get-WhinsetRunContext -Plan $context.Plan -Environment $context.Plan.Environment -StateRoot $script:caseRoot
        Assert-Reconcile ($reopened.RebootGate -and $reopened.State.RebootRequired -and $reopened.State.Operations[0].Attempts -eq 1 -and $reopened.State.Operations[1].Status -eq 'Succeeded')
    }
    Test-Reconcile 'A completed prior run starts fresh and clears old operation diagnostics' {
        $context=New-ReconcileContext
        $context.State.Status='Complete';$record=$context.State.Operations[0];$record.Status='Succeeded';$record.Attempts=2;$record.Phase='Verification';$record.ErrorDetails=[pscustomobject]@{Message='old';Stack='old'}
        Save-WhinsetRunState -State $context.State -Paths $context.Paths
        $reopened=Get-WhinsetRunContext -Plan $context.Plan -Environment $context.Plan.Environment -StateRoot $script:caseRoot
        Assert-Reconcile (-not $reopened.RebootGate -and $reopened.State.Status -eq 'Running' -and $reopened.State.Operations[0].Status -eq 'Pending' -and $reopened.State.Operations[0].Attempts -eq 0 -and $null -eq $reopened.State.Operations[0].ErrorDetails)
    }
} finally {
    foreach($entry in $savedEnvironment.GetEnumerator()){[Environment]::SetEnvironmentVariable($entry.Key,$entry.Value,'Process')}
    if(Microsoft.PowerShell.Management\Test-Path -LiteralPath $testRoot){Remove-Item -LiteralPath $testRoot -Recurse -Force}
}
Write-Output "$script:passed passed; $script:failed failed; Windows registry, installers, volumes and UAC NOT RUN"
if($script:failed){exit 1}
