#requires -Version 5.1
# Real PowerShell logic and filesystem tests; Windows registration/PE metadata
# are fixtures. No discovered executable, installer, network or UAC is started.
$ErrorActionPreference='Stop'
Set-StrictMode -Version Latest
$script:WhinsetRoot=Split-Path $PSScriptRoot -Parent
. (Join-Path $script:WhinsetRoot 'src/Configuration.ps1')
. (Join-Path $script:WhinsetRoot 'src/SetupNewPC.Core.ps1')
Get-ChildItem -LiteralPath (Join-Path $script:WhinsetRoot 'src/Whinset') -Filter '*.ps1' -File | Sort-Object Name | ForEach-Object { . $_.FullName }
# Windows discovery also appends executable locations found on PATH. Hide the
# host PATH so fixtures do not depend on software installed on the test machine.
$env:PATH=''
$count=0
function Assert-DiscoveryTest([bool]$Condition,[string]$Name) { if(-not $Condition){throw "FAIL: $Name"};$script:count++;Write-Output "PASS: $Name" }
function Invoke-WhinsetExternalCommand { throw 'Discovery must not start a program.' }
$storage=[pscustomobject]@{Enabled=$true;Layout='SplitRoots';Programs='D:\apps';Runtime='D:\apps\runtimes';Tools='D:\apps\tools';Policy=[pscustomobject]@{SystemInstallExceptions=@()}}
Assert-DiscoveryTest ((Get-WhinsetDiscoveryCompliance -Key ClashVerge -Path 'D:\apps\clashverge\clash-verge.exe' -Storage $storage) -eq 'Compliant') 'existing apps child is compliant'
Assert-DiscoveryTest ((Get-WhinsetDiscoveryCompliance -Key ClashVerge -Path 'D:\apps-other\clash-verge.exe' -Storage $storage) -eq 'OutsidePolicy') 'prefix sibling cannot pass directory policy'
Assert-DiscoveryTest ((Get-WhinsetDiscoveryCompliance -Key ClashVerge -Path '' -Storage $storage) -eq 'Unknown') 'missing real path remains unknown'
$storage.Policy.SystemInstallExceptions=@('PowerShell7')
Assert-DiscoveryTest ((Get-WhinsetDiscoveryCompliance -Key PowerShell7 -Path '' -Storage $storage) -eq 'Exception') 'named package exception remains explicit'
Assert-DiscoveryTest ((Get-WhinsetDiscoveryCompliance -Key ClashVerge -Path 'C:\Apps\clash-verge.exe' -Storage $storage) -eq 'OutsidePolicy') 'one exception never authorizes another package'
Assert-DiscoveryTest (-not (Test-WhinsetDiscoveryPath '\\server\apps\clash-verge.exe')) 'network registration target rejected'
Assert-DiscoveryTest (-not (Test-WhinsetDiscoveryPath 'D:\apps\..\outside\clash-verge.exe')) 'discovery traversal rejected'

# Test the actual bounded walker on temporary fixtures. Only its Windows path
# validator is replaced so the same filesystem checks run on Linux and Windows.
$pathValidator=(Get-Command Test-WhinsetDiscoveryPath).ScriptBlock
function Test-WhinsetDiscoveryPath { param($Path) return $true }
$temp=Join-Path ([IO.Path]::GetTempPath()) ('whinset-discovery-'+[guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path (Join-Path $temp 'clashverge') -Force | Out-Null
New-Item -ItemType Directory -Path (Join-Path $temp 'geek') -Force | Out-Null
try {
    [IO.File]::WriteAllText((Join-Path $temp 'clashverge/clash-verge.exe'),'fixture only; not executable')
    [IO.File]::WriteAllText((Join-Path $temp 'geek/geek.exe'),'fixture only; not executable')
    [IO.File]::WriteAllText((Join-Path $temp 'keep.txt'),'preserve shared content')
    $filesBefore=@(Get-ChildItem -LiteralPath $temp -Recurse -File | ForEach-Object {Get-WhinsetHashFile $_.FullName})
    $walk=Find-WhinsetDiscoveryExecutables -Roots @($temp) -FileNames @('clash-verge.exe','geek.exe')
    Assert-DiscoveryTest ($walk.Paths.Count -eq 2 -and $walk.Errors.Count -eq 0) 'bounded read-only walk finds existing Clash and Geek'
    $limited=Find-WhinsetDiscoveryExecutables -Roots @($temp) -FileNames @('clash-verge.exe') -MaxEntries 1
    Assert-DiscoveryTest ($limited.Errors.Count -gt 0) 'scan limit is recorded, never interpreted as absence'
    $drivers=Get-WhinsetDriverArchiveIndex -Path $temp
    Assert-DiscoveryTest ($drivers.Status -eq 'Observed' -and $drivers.Files.Count -eq 2 -and $drivers.Note -match 'No installer was started') 'driver archive indexing reads metadata without executing EXE files'
    $filesAfter=@(Get-ChildItem -LiteralPath $temp -Recurse -File | ForEach-Object {Get-WhinsetHashFile $_.FullName})
    Assert-DiscoveryTest (($filesBefore -join ',') -ceq ($filesAfter -join ',')) 'discovery leaves existing bytes unchanged'
} finally { Remove-Item -LiteralPath $temp -Recurse -Force;Set-Item Function:Test-WhinsetDiscoveryPath $pathValidator }

# The real bounded walker must locate a declared Tools target even when the
# shared Apps scan reaches its limit. Only Windows paths, registry and PE
# metadata are adapted; package discovery and filesystem enumeration stay real.
& {
    $walker=(Get-Command Find-WhinsetDiscoveryExecutables).ScriptBlock
    $testDrive=Join-Path ([IO.Path]::GetTempPath()) ('whinset-rust-discovery-'+[guid]::NewGuid().ToString('N'))
    $testApps=Join-Path $testDrive 'apps'
    $testCargo=Join-Path $testApps 'tools/cargo/bin'
    $fixtureRegistrations=@()
    $rootTrace=New-Object 'Collections.Generic.List[object]'
    New-Item -ItemType Directory -Path $testCargo -Force | Out-Null
    function ConvertTo-DiscoveryFixturePath([string]$Path) {
        if ($Path -notmatch '^D:\\') { return $null }
        return (Join-Path $testDrive ($Path.Substring(3).Replace('\',[IO.Path]::DirectorySeparatorChar)))
    }
    function Test-WhinsetDiscoveryPath { param($Path) return $true }
    function Get-WhinsetRegisteredApplicationLocations { param($Rule) return [pscustomobject]@{Locations=$fixtureRegistrations;Errors=@()} }
    function Find-WhinsetDiscoveryExecutables {
        param($Roots,$FileNames)
        $rootTrace.Add([string[]]@($Roots))
        $mapped=@($Roots | ForEach-Object { ConvertTo-DiscoveryFixturePath ([string]$_) } | Where-Object { $_ })
        $walk=& $walker -Roots $mapped -FileNames $FileNames
        $windowsPaths=@($walk.Paths | ForEach-Object { 'D:\'+$_.Substring($testDrive.Length+1).Replace([IO.Path]::DirectorySeparatorChar,'\') })
        return [pscustomobject]@{Paths=$windowsPaths;Errors=@($walk.Errors)}
    }
    function Get-WhinsetExecutableObservation {
        param($Path,$Rule,$Origin)
        # The selected target models the real metadata-free Rust CLI. A second
        # legacy copy below has explicit product metadata to prove a conflict.
        $legacyIdentity=$Path.StartsWith('D:\apps\Rustup\',[StringComparison]::OrdinalIgnoreCase)
        return [pscustomobject]@{Path=$Path;Origin=$Origin;ProductName=$(if($legacyIdentity){'rustup'}else{''});CompanyName='';Version=$(if($legacyIdentity){'1.29.3'}else{''});IdentityMatched=$legacyIdentity;Sha256=(Get-WhinsetHashFile (ConvertTo-DiscoveryFixturePath $Path));Signature='NotChecked';Management='ExternalReadOnly';Detail='Windows executable metadata fixture'}
    }
    try {
        # At least 4096 unrelated entries must not hide a requested target.
        # A flat directory makes the bound deterministic across file orderings.
        for($i=0;$i -lt 4100;$i++){[IO.File]::WriteAllText((Join-Path $testApps ('unrelated-'+$i+'.txt')),'fixture')}
        [IO.File]::WriteAllText((Join-Path $testCargo 'rustup.exe'),'fixture only; never executed')
        $rustRule=Get-WhinsetDiscoveryRule Rustup
        Assert-DiscoveryTest (('Rustup: the Rust toolchain installer' -match $rustRule.Registry) -and ('RustupOther' -notmatch $rustRule.Registry)) 'Rustup registration matches its official colon-delimited name without matching another product'
        $broad=Find-WhinsetDiscoveryExecutables -Roots @('D:\apps') -FileNames @('rustup.exe')
        Assert-DiscoveryTest ($broad.Paths.Count -eq 0 -and $broad.Errors.Count -eq 1 -and $broad.Errors[0] -match 'limit') 'real shared-folder scan reaches its bound before an existing nested Rustup binary'
        $direct=Find-WhinsetDiscoveryExecutables -Roots @('D:\apps\tools\cargo') -FileNames @('rustup.exe')
        Assert-DiscoveryTest ($direct.Paths.Count -eq 1 -and $direct.Errors.Count -eq 0) 'real declared Tools scan finds Rustup without scanning all Apps entries'
        $rustStorage=[pscustomobject]@{Enabled=$true;Layout='SplitRoots';Programs='D:\apps';Runtime='D:\apps\runtimes';Tools='D:\apps\tools';Policy=[pscustomobject]@{SystemInstallExceptions=@()}}
        $rustPackage=[pscustomobject]@{Key='Rustup';VersionPolicy='latest';Version=$null}
        $rustPresent=[pscustomobject]@{Installed=$true;VersionVerified=$true;Error='';ExitCode=0}
        $rustMissing=[pscustomobject]@{Installed=$false;VersionVerified=$false;Error='';ExitCode=0}
        $actual=Get-WhinsetPackageDiscovery -Package $rustPackage -Storage $rustStorage -Probe $rustPresent
        Assert-DiscoveryTest ($actual.Status -eq 'Installed' -and $actual.Reusable -and $actual.Path -eq 'D:\apps\tools\cargo\bin\rustup.exe' -and $actual.DirectoryCompliance -eq 'Compliant' -and $actual.Errors.Count -gt 0) 'real discovery verifies the requested Rustup target despite unrelated broad-scan exhaustion'
        $fixtureRegistrations=@([pscustomobject]@{Path='D:\registered-rustup';Origin='Registration';Version='1.29.3';DisplayName='Rustup: the Rust toolchain installer'})
        $rootTrace.Clear()
        $null=Get-WhinsetPackageDiscovery -Package $rustPackage -Storage $rustStorage -Probe $rustPresent
        # Windows also appends executable locations found on PATH; the declared
        # target, registration roots and legacy Programs-key root stay first.
        Assert-DiscoveryTest ((($rootTrace[0] | Select-Object -First 3) -join '|') -ceq 'D:\apps\tools\cargo|D:\registered-rustup|D:\apps\Rustup') 'declared target is searched before registration roots and the legacy Programs-key root'
        $fixtureRegistrations=@()
        $unregistered=Get-WhinsetPackageDiscovery -Package $rustPackage -Storage $rustStorage -Probe $rustMissing
        Assert-DiscoveryTest ($unregistered.Status -eq 'Unknown' -and -not $unregistered.Reusable) 'a target filename without product metadata or exact registration is still not verified'
        $rustStorage.Tools='D:\other-tools'
        $outsideCargo=ConvertTo-DiscoveryFixturePath 'D:\other-tools\cargo\bin'
        New-Item -ItemType Directory -Path $outsideCargo -Force | Out-Null
        [IO.File]::WriteAllText((Join-Path $outsideCargo 'rustup.exe'),'independent tools fixture')
        $independent=Get-WhinsetPackageDiscovery -Package $rustPackage -Storage $rustStorage -Probe $rustPresent
        Assert-DiscoveryTest ($independent.Status -eq 'Installed' -and $independent.Path -eq 'D:\other-tools\cargo\bin\rustup.exe' -and $independent.DirectoryCompliance -eq 'Compliant') 'a declared Tools root outside Apps is searched directly and remains compliant'
        Remove-Item -LiteralPath (Join-Path $outsideCargo 'rustup.exe') -Force
        $absentTarget=Get-WhinsetPackageDiscovery -Package $rustPackage -Storage $rustStorage -Probe $rustPresent
        Assert-DiscoveryTest (-not $absentTarget.Path -and $absentTarget.DirectoryCompliance -eq 'Unknown') 'exact registration cannot invent a verified target when the expected executable is absent'
        [IO.File]::WriteAllText((Join-Path $outsideCargo 'rustup.exe'),'independent tools fixture')
        $legacyBin=ConvertTo-DiscoveryFixturePath 'D:\apps\Rustup\bin'
        New-Item -ItemType Directory -Path $legacyBin -Force | Out-Null
        [IO.File]::WriteAllText((Join-Path $legacyBin 'rustup.exe'),'separate product-confirmed fixture')
        $conflict=Get-WhinsetPackageDiscovery -Package $rustPackage -Storage $rustStorage -Probe $rustPresent
        Assert-DiscoveryTest ($conflict.Status -eq 'Conflict' -and -not $conflict.Reusable -and $conflict.Candidates.Count -eq 2) 'legacy Programs-key lookup is retained and distinct Rustup installations remain a conflict'
    } finally { if(Test-Path -LiteralPath $testDrive){Remove-Item -LiteralPath $testDrive -Recurse -Force} }
}

# Fixture only native discovery boundaries; decision logic remains production.
$script:paths=@();$script:scanErrors=@();$script:targetErrors=@();$script:metadata=@{};$script:locations=@()
function Get-WhinsetRegisteredApplicationLocations { param($Rule) [pscustomobject]@{Locations=$script:locations;Errors=@()} }
function Find-WhinsetDiscoveryExecutables { param($Roots,$FileNames) [pscustomobject]@{Paths=$script:paths;Errors=$(if(@($Roots).Count -eq 1 -and $Roots[0] -eq 'D:\apps'){$script:scanErrors}else{$script:targetErrors})} }
function Get-WhinsetExecutableObservation { param($Path,$Rule,$Origin) $copy=$script:metadata[$Path].PSObject.Copy();$copy.Origin=$Origin;return $copy }
function New-ObservationFixture([string]$Path,[bool]$Match=$true) { [pscustomobject]@{Path=$Path;Origin='DeclaredApps';ProductName='Clash Verge';CompanyName='fixture';Version='2.5.10';IdentityMatched=$Match;Sha256=('a'*64);Signature='NotChecked';Management='ExternalReadOnly';Detail='fixture'} }
$package=[pscustomobject]@{Key='ClashVerge';VersionPolicy='latest';Version=$null}
$missing=[pscustomobject]@{Installed=$false;VersionVerified=$false;Error='';ExitCode=0}
$present=[pscustomobject]@{Installed=$true;VersionVerified=$true;Error='';ExitCode=0}
$unknown=[pscustomobject]@{Installed=$false;VersionVerified=$false;Error='WinGet unavailable';ExitCode=1}
$observed=Get-WhinsetPackageDiscovery -Package $package -Storage $storage -Probe $missing
Assert-DiscoveryTest ($observed.Status -eq 'Missing') 'complete negative inventory allows a missing decision'
$observed=Get-WhinsetPackageDiscovery -Package $package -Storage $storage -Probe $unknown
Assert-DiscoveryTest ($observed.Status -eq 'Unknown' -and -not $observed.Reusable) 'WinGet error never becomes missing'
$offline=[pscustomobject]@{Installed=$null;VersionVerified=$null;Error='';Status='Unknown'}
$observed=Get-WhinsetPackageDiscovery -Package $package -Storage $storage -Probe $offline
Assert-DiscoveryTest ($observed.Status -eq 'Unknown') 'offline null inventory never becomes missing'
$script:scanErrors=@('Access denied')
$observed=Get-WhinsetPackageDiscovery -Package $package -Storage $storage -Probe $missing
Assert-DiscoveryTest ($observed.Status -eq 'Missing' -and $observed.Errors.Count -gt 0) 'an unreadable unrelated shared folder does not block an exact negative package query'
$script:scanErrors=@('Discovery limit reached; remaining files were not examined.')
$observed=Get-WhinsetPackageDiscovery -Package $package -Storage $storage -Probe $missing
Assert-DiscoveryTest ($observed.Status -eq 'Missing' -and $observed.Errors.Count -gt 0) 'a broad shared-folder scan limit does not block unrelated new software'
$script:targetErrors=@('This package candidate directory could not be read completely.')
$observed=Get-WhinsetPackageDiscovery -Package $package -Storage $storage -Probe $missing
Assert-DiscoveryTest ($observed.Status -eq 'Unknown' -and -not $observed.Reusable) 'an unreadable package-specific candidate still prevents duplicate installation'
$script:targetErrors=@()
$script:scanErrors=@();$script:paths=@('D:\apps\clashverge\clash-verge.exe')
$script:metadata[$script:paths[0]]=New-ObservationFixture $script:paths[0]
$observed=Get-WhinsetPackageDiscovery -Package $package -Storage $storage -Probe $missing
Assert-DiscoveryTest ($observed.Status -eq 'Installed' -and $observed.Reusable -and $observed.Management -eq 'ExternalReadOnly') 'metadata-confirmed GUI portable is preserved without adoption'
Assert-DiscoveryTest ($observed.DirectoryCompliance -eq 'Compliant' -and $observed.Path -eq $script:paths[0]) 'portable report retains actual D location'
$script:metadata[$script:paths[0]]=New-ObservationFixture $script:paths[0] $false
$observed=Get-WhinsetPackageDiscovery -Package $package -Storage $storage -Probe $missing
Assert-DiscoveryTest ($observed.Status -eq 'Unknown' -and -not $observed.Reusable) 'filename alone cannot establish reusable identity'
$script:metadata[$script:paths[0]]=New-ObservationFixture $script:paths[0]
$script:paths+= 'D:\apps\clash-old\clash-verge.exe';$script:metadata[$script:paths[1]]=New-ObservationFixture $script:paths[1]
$observed=Get-WhinsetPackageDiscovery -Package $package -Storage $storage -Probe $present
Assert-DiscoveryTest ($observed.Status -eq 'Installed' -and $observed.Reusable -and -not $observed.Path -and -not $observed.Version -and $observed.Candidates.Count -eq 2 -and $observed.DirectoryCompliance -eq 'Unknown') 'registered native application is preserved without silently choosing one of two copies'
$observed=Get-WhinsetPackageDiscovery -Package $package -Storage $storage -Probe $missing
Assert-DiscoveryTest ($observed.Status -eq 'Conflict' -and -not $observed.Reusable) 'two unregistered copies remain a conflict instead of authorizing another install'
$script:paths=@()
$observed=Get-WhinsetPackageDiscovery -Package $package -Storage $storage -Probe $present
Assert-DiscoveryTest ($observed.Status -eq 'Installed' -and $observed.Reusable -and $observed.DirectoryCompliance -eq 'Unknown') 'exact registered application is reusable even when its directory is unknown'
$package.VersionPolicy='pinned';$package.Version='2.5.9';$present.VersionVerified=$false
$observed=Get-WhinsetPackageDiscovery -Package $package -Storage $storage -Probe $present
Assert-DiscoveryTest ($observed.Status -eq 'Conflict') 'pinned version mismatch is not accepted'
$uv=[pscustomobject]@{Key='uv';VersionPolicy='latest';Version=$null}
$script:paths=@('D:\apps\uv\uv.exe');$script:metadata[$script:paths[0]]=New-ObservationFixture $script:paths[0] $false
$present.VersionVerified=$true
$observed=Get-WhinsetPackageDiscovery -Package $uv -Storage $storage -Probe $present
Assert-DiscoveryTest ($observed.Status -eq 'Installed' -and $observed.DirectoryCompliance -eq 'Compliant') 'exact CLI registration plus requested executable locates binaries without PE version resources'
$script:metadata[$script:paths[0]]=New-ObservationFixture $script:paths[0]
$observed=Get-WhinsetPackageDiscovery -Package $uv -Storage $storage -Probe $missing
Assert-DiscoveryTest ($observed.Status -eq 'Installed' -and $observed.Reusable) 'identity-confirmed existing CLI is reused without requiring package-manager registration'
$recovery=New-WhinsetDiscoveryRecovery -Discovery $observed
Assert-DiscoveryTest ($recovery.ActualPath -eq $observed.Path -and $recovery.Discovery.Status -eq 'Installed') 'actual path and existing identity retained as evidence'
$script:paths=@('C:\Users\fixture\bin\uv.exe');$script:metadata[$script:paths[0]]=New-ObservationFixture $script:paths[0] $false
$observed=Get-WhinsetPackageDiscovery -Package $uv -Storage $storage -Probe $present
Assert-DiscoveryTest ($observed.Status -eq 'Installed' -and $observed.Reusable -and -not $observed.Path) 'exact registration is not erased by a filename-only candidate or unknown actual path'
$observed=Get-WhinsetPackageDiscovery -Package $uv -Storage $storage -Probe $missing
Assert-DiscoveryTest ($observed.Status -eq 'Unknown' -and -not $observed.Reusable) 'filename-only unregistered CLI remains unknown and cannot trigger a duplicate install'

# The registry reader emits both InstallLocation directories and DisplayIcon
# executable paths. Exercise those real shapes through production discovery;
# replacing discovery itself would hide regex/candidate-collection collisions.
foreach($application in @(
    [pscustomobject]@{Key='Notepad3';Product='Notepad3';Version='6.26.1208';Root='C:\Program Files\Notepad3';Files=@('Notepad3.exe');Icon='Notepad3.exe'},
    [pscustomobject]@{Key='SevenZip';Product='7-Zip';Version='25.01';Root='C:\Program Files\7-Zip';Files=@('7z.exe','7zFM.exe');Icon='7zFM.exe'}
)) {
    $registeredPackage=[pscustomobject]@{Key=$application.Key;VersionPolicy='latest';Version=$null}
    $script:paths=@($application.Files | ForEach-Object { $application.Root+'\'+$_ })
    foreach($path in $script:paths) {
        $script:metadata[$path]=New-ObservationFixture $path
        $script:metadata[$path].ProductName=$application.Product
        $script:metadata[$path].Version=$application.Version
    }
    $directory=[pscustomobject]@{Path=$application.Root;Origin='Registration';Version=$application.Version;DisplayName=$application.Product}
    $icon=[pscustomobject]@{Path=($application.Root+'\'+$application.Icon);Origin='Registration';Version=$application.Version;DisplayName=$application.Product}
    foreach($registrationCase in @(
        [pscustomobject]@{Name='InstallLocation';Locations=@($directory)},
        [pscustomobject]@{Name='DisplayIcon';Locations=@($icon)},
        [pscustomobject]@{Name='InstallLocation and DisplayIcon';Locations=@($directory,$icon)}
    )) {
        $script:locations=$registrationCase.Locations
        foreach($inventory in @($present,$missing)) {
            $observed=Get-WhinsetPackageDiscovery -Package $registeredPackage -Storage $storage -Probe $inventory
            Assert-DiscoveryTest ($observed.Status -eq 'Installed' -and $observed.Reusable -and $observed.Path -eq $script:paths[0] -and $observed.Version -eq $application.Version -and $observed.Candidates.Count -eq $application.Files.Count -and $observed.DirectoryCompliance -eq 'OutsidePolicy' -and $observed.Management -eq 'ExternalReadOnly') ("{0} with {1} remains reusable with WinGet Installed={2}" -f $application.Key,$registrationCase.Name,$inventory.Installed)
        }
    }
}

# A fresh apply after the affected installation uses live discovery to keep the
# existing application. Native checks are fixtures; the real runner and discovery
# cooperate here, and any attempted installer still throws at the test boundary.
& {
    $settings=Read-WhinsetGenesisSettings -Path (Join-Path $script:WhinsetRoot 'config/genesis.json')
    $plan=[pscustomobject]@{Request=[pscustomobject]@{DataRoot='';Storage=$settings.Storage;Packages=@('Notepad3')}}
    $operation=[pscustomobject]@{Id='package:Notepad3';Action='none';PlannedAction='none';PackageKey='Notepad3';PackageId='Rizonesoft.Notepad3';Source='winget';Architecture='auto';Scope='auto';Version=$null;VersionPolicy='latest'}
    $state=[pscustomobject]@{Operations=@([pscustomobject]@{Id='package:Notepad3';Attempts=0})}
    $script:paths=@('D:\apps\Notepad3\Notepad3.exe')
    $script:locations=@([pscustomobject]@{Path='D:\apps\Notepad3';Origin='Registration';Version='6.26.1208';DisplayName='Notepad3'},[pscustomobject]@{Path=$script:paths[0];Origin='Registration';Version='6.26.1208';DisplayName='Notepad3'})
    $script:metadata[$script:paths[0]]=New-ObservationFixture $script:paths[0]
    $script:metadata[$script:paths[0]].ProductName='Notepad3';$script:metadata[$script:paths[0]].Version='6.26.1208'
    function Assert-WhinsetStorageBindings { param($Storage) }
    function Test-WhinsetPackageInstalled { param($Package,[switch]$AcceptAgreements) return $script:registryProbe }
    function Initialize-WhinsetStorageProcess { throw 'Keeping an existing application must not prepare a replacement installation.' }
    foreach($script:registryProbe in @($present,$missing)) {
        $result=Invoke-WhinsetPackageOperation -Plan $plan -State $state -Operation $operation -Paths ([pscustomobject]@{})
        Assert-DiscoveryTest ($result.Status -eq 'AlreadyInstalled' -and $result.RecoveryData.ActualPath -eq $script:paths[0] -and $result.RecoveryData.Management -eq 'ExternalReadOnly') ("real discovery and runner preserve registered Notepad3 without an installer with WinGet Installed={0}" -f $script:registryProbe.Installed)
    }
}

$git=[pscustomobject]@{Key='Git';VersionPolicy='latest';Version=$null}
$script:locations=@([pscustomobject]@{Path='C:\Program Files\Git';Origin='Registration';Version='2.50';DisplayName='Git'})
$script:paths=@('C:\Program Files\Git\bin\git.exe','C:\Program Files\Git\cmd\git.exe','C:\Program Files\Git\mingw64\bin\git.exe')
foreach($path in $script:paths){$script:metadata[$path]=New-ObservationFixture $path}
$observed=Get-WhinsetPackageDiscovery -Package $git -Storage $storage -Probe $present
Assert-DiscoveryTest ($observed.Status -eq 'Installed' -and $observed.Reusable -and $observed.DirectoryCompliance -eq 'OutsidePolicy') 'multiple Git entrypoints under one registered installation are preserved as one application'
$script:locations += [pscustomobject]@{Path='C:\Program Files\Git\git-bash.exe';Origin='Registration';Version='2.50';DisplayName='Git'}
foreach($inventory in @($present,$missing)) {
    $observed=Get-WhinsetPackageDiscovery -Package $git -Storage $storage -Probe $inventory
    Assert-DiscoveryTest ($observed.Status -eq 'Installed' -and $observed.Reusable -and $observed.Candidates.Count -eq 3 -and $observed.Path -eq $script:paths[0]) ("Git entrypoints with an executable DisplayIcon stay one installation with WinGet Installed={0}" -f $inventory.Installed)
}
$script:paths+='D:\apps\Git\bin\git.exe';$script:metadata[$script:paths[-1]]=New-ObservationFixture $script:paths[-1]
$observed=Get-WhinsetPackageDiscovery -Package $git -Storage $storage -Probe $present
Assert-DiscoveryTest ($observed.Status -eq 'Conflict' -and -not $observed.Reusable) 'distinct Git installations remain an actual conflict'
$script:locations=@()
# The real runner must obtain live evidence even for a plan's keep action.
$settings=Get-Content -LiteralPath (Join-Path $script:WhinsetRoot 'config/genesis.json') -Raw | ConvertFrom-Json
$plan=[pscustomobject]@{Request=[pscustomobject]@{DataRoot='';Storage=$settings.Storage;Packages=@('ClashVerge')}}
$operation=[pscustomobject]@{Id='package:ClashVerge';Action='none';PackageKey='ClashVerge';PackageId='ClashVergeRev.ClashVergeRev';Source='winget';Architecture='auto';Scope='auto';Version=$null;VersionPolicy='latest';Observation=[pscustomobject]@{Path='C:\untrusted-plan\evil.exe'}}
$script:live=[pscustomobject]@{Status='Installed';Reusable=$true;DirectoryCompliance='Compliant';Path='D:\apps\clashverge\clash-verge.exe';Detail='live fixture'}
function Assert-WhinsetStorageBindings { param($Storage) }
function Test-WhinsetPackageInstalled { param($Package,[switch]$AcceptAgreements) return [pscustomobject]@{Installed=$true;VersionVerified=$true;Error='';ExitCode=0} }
function Get-WhinsetPackageDiscovery { param($Package,$Storage,$Probe) return $script:live }
function Get-WhinsetOperationRecord { param($State,$OperationId) return $null }
$result=Invoke-WhinsetPackageOperation -Plan $plan -State ([pscustomobject]@{}) -Operation $operation -Paths ([pscustomobject]@{})
Assert-DiscoveryTest ($result.Status -eq 'AlreadyInstalled' -and $result.RecoveryData.ActualPath -eq $script:live.Path) 'runner uses live observation and ignores plan-supplied executable path'
$script:live.DirectoryCompliance='OutsidePolicy'
$result=Invoke-WhinsetPackageOperation -Plan $plan -State ([pscustomobject]@{}) -Operation $operation -Paths ([pscustomobject]@{})
Assert-DiscoveryTest ($result.Status -eq 'AlreadyInstalled' -and $result.RecoveryData.DirectoryCompliance -eq 'OutsidePolicy') 'runner preserves an existing application outside the new target and records its location policy'
$script:live.DirectoryCompliance='Unknown';$script:live.Path=''
$result=Invoke-WhinsetPackageOperation -Plan $plan -State ([pscustomobject]@{}) -Operation $operation -Paths ([pscustomobject]@{})
Assert-DiscoveryTest ($result.Status -eq 'AlreadyInstalled' -and -not $result.RecoveryData.ActualPath) 'runner preserves exact registration without inventing a known program path'
$script:live.Status='Unknown';$script:live.Reusable=$false
$result=Invoke-WhinsetPackageOperation -Plan $plan -State ([pscustomobject]@{}) -Operation $operation -Paths ([pscustomobject]@{})
Assert-DiscoveryTest ($result.Status -eq 'Failed') 'runner never converts live unknown into a duplicate installation'
$operation.Action='fail-review'
$result=Invoke-WhinsetPackageOperation -Plan $plan -State ([pscustomobject]@{}) -Operation $operation -Paths ([pscustomobject]@{})
Assert-DiscoveryTest ($result.Status -eq 'Failed') 'review-required action cannot start an installer'

$script:discoveryCalls=0;$script:installerCalls=0
$plan | Add-Member -NotePropertyName Execution -NotePropertyValue ([pscustomobject]@{MaxAttempts=2;InstallTimeoutSeconds=30})
$operation.Action='install';$operation.PackageKey='uv';$operation.PackageId='astral-sh.uv'
function Test-WhinsetPackageInstalled { param($Package,[switch]$AcceptAgreements) [pscustomobject]@{Installed=$false;VersionVerified=$false;Error='';ExitCode=0} }
function Get-WhinsetPackageDiscovery { param($Package,$Storage,$Probe) $script:discoveryCalls++; [pscustomobject]@{Status=$(if($script:discoveryCalls -eq 1){'Missing'}else{'Unknown'});Reusable=$false;DirectoryCompliance='Unknown';Path='D:\apps\uv\uv.exe';Detail='partial install fixture'} }
function Initialize-WhinsetStorageProcess { param($Plan) }
function Assert-WhinsetManagedDirectory { param($Path,$Storage,$Role) }
function Initialize-WhinsetOwnedStorageDirectory { param($Path,$Storage,$Role) }
function Write-WhinsetRunEvent { param($RunDirectory,$Type,$Data) }
function Invoke-WhinsetExternalCommand { param($FilePath,$ArgumentList,$TimeoutSeconds) $script:installerCalls++; [pscustomobject]@{Success=$false;ExitCode=1;TimedOut=$false;Output='fixture failure';Error='fixture failure'} }
function Start-Sleep { param($Seconds) }
$result=Invoke-WhinsetPackageOperation -Plan $plan -State ([pscustomobject]@{}) -Operation $operation -Paths ([pscustomobject]@{RunDirectory='fixture'})
Assert-DiscoveryTest ($result.Status -eq 'Failed' -and $script:installerCalls -eq 1 -and $script:discoveryCalls -eq 2) 'uncertain partial installation blocks a second installer attempt'

$operation | Add-Member -NotePropertyName PlannedAction -NotePropertyValue 'none'
$result=Invoke-WhinsetPackageOperation -Plan $plan -State ([pscustomobject]@{}) -Operation $operation -Paths ([pscustomobject]@{RunDirectory='fixture'})
Assert-DiscoveryTest ($result.Status -eq 'Failed' -and $script:installerCalls -eq 1 -and $script:discoveryCalls -eq 2) 'mutable runtime action cannot expand a reviewed preserve-only action'
$operation | Add-Member -NotePropertyName Privilege -NotePropertyValue 'user'
$operation | Add-Member -NotePropertyName DependsOn -NotePropertyValue @()
$graphPlan=[pscustomobject]@{Operations=@($operation);Order=@($operation.Id)}
$script:graphCalls=0
function Get-WhinsetOperationRecord { param($State,$OperationId) return @($State.Operations | Where-Object Id -eq $OperationId)[0] }
function Invoke-WhinsetOperationInternal { param($Plan,$State,$Operation,$Paths) $script:graphCalls++;throw 'Terminated operation must not be automatically retried.' }
foreach($status in @('Failed','Blocked','AwaitingReboot')){
    $graphState=[pscustomobject]@{Operations=@([pscustomobject]@{Id=$operation.Id;Status=$status})}
    $phase=Invoke-WhinsetOperationGraph -Plan $graphPlan -State $graphState -Paths ([pscustomobject]@{}) -Privilege user
    Assert-DiscoveryTest ($script:graphCalls -eq 0 -and $graphState.Operations[0].Status -eq $status) ("graph preserves $status until explicit recovery resets it")
}

Write-Output "PASS: $count Genesis discovery checks; native registry, authentic PE metadata and real Windows applications NOT RUN."
