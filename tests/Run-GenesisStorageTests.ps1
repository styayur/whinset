#requires -Version 5.1
param([string]$EvidencePath='')
# Portable policy tests with explicit simulations for Windows volume/ACL APIs.
# No installer, network request, persistent environment write or native ACL edit.
$ErrorActionPreference='Stop'
Set-StrictMode -Version Latest
$root=Split-Path $PSScriptRoot -Parent
$script:WhinsetRoot=$root
. (Join-Path $root 'src/Whinset/00-Constants.ps1')
. (Join-Path $root 'src/Whinset/01-Utilities.ps1')
. (Join-Path $root 'src/Whinset/02-Catalog.ps1')
. (Join-Path $root 'src/Whinset/02-PackageRules.ps1')
. (Join-Path $root 'src/Whinset/03-Reconcile.ps1')
. (Join-Path $root 'src/Whinset/08-Foundation.ps1')
. (Join-Path $root 'src/Whinset/09-Genesis.ps1')
. (Join-Path $root 'src/Whinset/03-Storage.ps1')
. (Join-Path $root 'src/Whinset/06-Runtimes.ps1')
$script:defaults=Get-Content -LiteralPath (Join-Path $root 'config/genesis.json') -Raw -Encoding UTF8 | ConvertFrom-Json
$results=New-Object Collections.Generic.List[object]
function Assert($Value,[string]$Message='Assertion failed') { if (-not $Value) { throw $Message } }
function Reject([scriptblock]$Action,[string]$Pattern='*') {
    $caught=$false
    try { & $Action | Out-Null } catch { $caught=$true; Assert ($_.Exception.Message -like $Pattern) "Unexpected rejection: $_" }
    Assert $caught 'Expected rejection.'
}
function Test([string]$Name,[scriptblock]$Action) {
    try { & $Action; $results.Add([pscustomobject]@{Name=$Name;Status='PASS';Detail=''}); Write-Output "PASS $Name" }
    catch { $results.Add([pscustomobject]@{Name=$Name;Status='FAIL';Detail=[string]$_}); Write-Output "FAIL $Name : $_`n$($_.ScriptStackTrace)" }
}
function New-Spec { return ($script:defaults.Storage | ConvertTo-Json -Depth 20 | ConvertFrom-Json) }
function New-Binding([string]$Letter='D',[string]$Id='volume-d') {
    return [pscustomobject][ordered]@{ DriveLetter=$Letter; VolumeUniqueId=$Id; DiskUniqueId='disk-1'; PartitionGuid=('partition-' + $Letter); PartitionOffset='1073741824'; FileSystem='NTFS'; BusType='NVMe' }
}
function New-Layout {
    $spec=New-Spec
    $spec.Bindings=@(New-Binding)
    return (Get-WhinsetStorageLayout -Storage $spec)
}
function New-SessionPlan($Layout) {
    return [pscustomobject]@{ Request=[pscustomobject]@{ DataRoot=$Layout.Root; Storage=(ConvertTo-WhinsetStorageRequest $Layout); Packages=@('uv','fnm') } }
}

Test 'Default JSON parses actual single-separator Windows paths and preserves existing user roots' {
    $layout=Get-WhinsetStorageLayout -Storage $script:defaults.Storage
    Assert ($layout.Enabled -and $layout.Layout -ceq 'SplitRoots' -and $layout.Root -ceq '')
    Assert ($layout.Apps -ceq 'D:\apps' -and $layout.Apps.Length -eq 7)
    Assert ($layout.Runtime -ceq 'D:\apps\runtimes' -and $layout.Tools -ceq 'D:\apps\tools')
    Assert ($layout.Programs -ceq $layout.Apps -and $layout.State -ceq 'D:\data\whinset')
    Assert ($layout.Artifacts -ceq 'D:\cache\whinset\artifacts' -and $layout.Temp -ceq 'D:\temp\whinset')
    Assert (@($layout.Policy.ProtectedPaths) -contains 'D:\user')
    Assert (@($layout.Policy.ProtectedPaths) -contains 'D:\driver')
    Assert (@($script:defaults.ArtifactSources).Count -eq 1 -and -not $script:defaults.ArtifactSources[0].RequiredForDailyUse)
}
Test 'Unconfigured storage remains disabled without guessing a drive' {
    $layout=Get-WhinsetStorageLayout
    Assert (-not $layout.Enabled -and $layout.Layout -ceq 'Disabled' -and $layout.State -ceq '')
}
Test 'Legacy DataRoot keeps original program runtime cache tool and state paths' {
    $layout=Get-WhinsetStorageLayout -DataRoot 'd:/Whinset/'
    Assert ($layout.Layout -ceq 'LegacyDataRoot' -and $layout.Root -ceq 'D:\Whinset')
    foreach ($name in @('Runtime','Tools','Cache','Projects','Temp','State')) { Assert ($layout.$name -ceq ('D:\Whinset\' + $name)) }
    Assert ($layout.Programs -ceq 'D:\Whinset\Programs' -and $layout.Cli -ceq 'D:\Whinset\Whinset')
    $roundtrip=Get-WhinsetStorageLayout -DataRoot 'D:\Whinset' -Storage (ConvertTo-WhinsetStorageRequest $layout)
    Assert ((Get-WhinsetCanonicalJson $roundtrip) -ceq (Get-WhinsetCanonicalJson $layout))
}
Test 'Normalized split requests roundtrip without hidden environmental storage' {
    $layout=New-Layout
    $request=ConvertTo-WhinsetStorageRequest $layout
    $plan=New-SessionPlan $layout
    $prior=$env:WHINSET_DATA_ROOT
    try {
        $env:WHINSET_DATA_ROOT='C:\must-not-be-read'
        $actual=Get-WhinsetPlanStorage $plan
        Assert ((Get-WhinsetCanonicalJson (ConvertTo-WhinsetStorageRequest $actual)) -ceq (Get-WhinsetCanonicalJson $request))
    } finally { $env:WHINSET_DATA_ROOT=$prior }
}
Test 'Conflicting legacy and split layouts are rejected' {
    Reject { Get-WhinsetStorageLayout -DataRoot 'D:\Whinset' -Storage (New-Spec) } '*conflicting*'
    $legacy=ConvertTo-WhinsetStorageRequest (Get-WhinsetStorageLayout -DataRoot 'D:\Whinset')
    $legacy.Roots.Cache='F:\elsewhere'
    Reject { Get-WhinsetStorageLayout -Storage $legacy } '*preserve the original layout*'
}
Test 'C system volume UNC traversal ADS reserved names and drive roots are rejected for every role' {
    foreach ($bad in @('C:\cache','D:\','D:cache','\\server\share\cache','\\?\D:\cache','D:\a\..\cache','D:\cache:stream','D:\CON','D:\bad.\cache','D:\a\\cache')) {
        $spec=New-Spec; $spec.Roots.Cache=$bad
        Reject { Get-WhinsetStorageLayout -Storage $spec }
    }
    $prior=$env:SystemDrive
    try { $env:SystemDrive='Z:'; $spec=New-Spec; $spec.Roots.Temp='Z:\temp'; Reject { Get-WhinsetStorageLayout -Storage $spec } '*system drive*' }
    finally { $env:SystemDrive=$prior }
}
Test 'Unknown keys malformed arrays and missing roles fail instead of silently using defaults' {
    $spec=New-Spec; $spec | Add-Member NoteProperty Unrecognized $true
    Reject { Get-WhinsetStorageLayout -Storage $spec } '*Unknown Storage field*'
    $spec=New-Spec; $spec.Roots.PSObject.Properties.Remove('Cache')
    Reject { Get-WhinsetStorageLayout -Storage $spec } '*Roots.Cache*'
    $spec=New-Spec; $spec.Policy.SystemInstallExceptions='Bitwarden'
    Reject { Get-WhinsetStorageLayout -Storage $spec } '*array*'
    $spec=New-Spec; $spec.Bindings='D'
    Reject { Get-WhinsetStorageLayout -Storage $spec } '*array*'
}
Test 'Only package-specific system installation exceptions are accepted' {
    $spec=New-Spec; $spec.Policy.SystemInstallExceptions=@('Bitwarden','PowerShell7','Bitwarden')
    $layout=Get-WhinsetStorageLayout -Storage $spec
    Assert (@($layout.Policy.SystemInstallExceptions).Count -eq 2)
    foreach ($bad in @('*','C:\apps')) {
        $spec=New-Spec; $spec.Policy.SystemInstallExceptions=@($bad)
        Reject { Get-WhinsetStorageLayout -Storage $spec } '*exact package keys*'
    }
    $spec=New-Spec; $spec.Policy.SystemInstallExceptions=@('uv'); $spec.Roots.Cache='C:\uv'
    Reject { Get-WhinsetStorageLayout -Storage $spec } '*system drive*'
}
Test 'Role equality unsafe nesting and overlap with personal folders are rejected' {
    $spec=New-Spec; $spec.Roots.Temp=$spec.Roots.Cache
    Reject { Get-WhinsetStorageLayout -Storage $spec } '*same directory*'
    $spec=New-Spec; $spec.Roots.State='D:\cache\state'
    Reject { Get-WhinsetStorageLayout -Storage $spec } '*nested*'
    $spec=New-Spec; $spec.Roots.Projects='D:\user\projects'
    Reject { Get-WhinsetStorageLayout -Storage $spec } '*protected*'
    $spec=New-Spec; $spec.Policy.ProtectedPaths=@('D:\apps\clashverge')
    Reject { Get-WhinsetStorageLayout -Storage $spec } '*protected*'
}
Test 'Explicit parent roles are allowed without granting ownership of the parent' {
    $layout=New-Layout
    Assert ((Get-WhinsetManagedBoundary -Path 'D:\apps\uv' -Storage $layout -Role Apps) -ceq 'D:\apps\uv')
    Assert ((Get-WhinsetManagedBoundary -Path 'D:\apps\tools\uv-launcher\src' -Storage $layout -Role Tools) -ceq 'D:\apps\tools\uv-launcher')
    Assert ((Get-WhinsetManagedBoundary -Path 'D:\data\whinset\runs' -Storage $layout -Role State) -ceq 'D:\data\whinset')
    Reject { Get-WhinsetManagedBoundary -Path 'D:\apps' -Storage $layout -Role Apps } '*shared*'
}
Test 'Task paths cannot enter or encompass another role or a lookalike sibling' {
    $layout=New-Layout
    Reject { Get-WhinsetManagedBoundary -Path 'D:\apps2\uv' -Storage $layout -Role Apps } '*outside*'
    Reject { Get-WhinsetManagedBoundary -Path 'D:\apps\tools\uv' -Storage $layout -Role Apps } '*nested*'
    Reject { Get-WhinsetManagedBoundary -Path 'D:\cache\whinset' -Storage $layout -Role Cache } '*contain the Artifacts*'
    Reject { Get-WhinsetManagedBoundary -Path 'D:\cache\whinset\extra' -Storage $layout -Role Cache } '*contain the Artifacts*'
    Reject { Get-WhinsetManagedBoundary -Path 'D:\data\whinset' -Storage $layout -Role Cache } '*outside*'
}
Test 'A template with no volume bindings cannot create directories or fall back' {
    $layout=Get-WhinsetStorageLayout -Storage (New-Spec)
    function Get-WhinsetStorageVolume { param($DriveLetter) throw 'Unbound templates must not reach a drive query here.' }
    function New-Item { param($Path,$ItemType,[switch]$Force) throw 'No unbound writes are allowed.' }
    Reject { Initialize-WhinsetStorageProcess -Plan (New-SessionPlan $layout) } '*bindings are missing*'
}
Test 'A volume snapshot is deduplicated by actual configured drive and never probes optional E' {
    $layout=New-Layout; $script:queried=New-Object Collections.Generic.List[string]
    function Get-WhinsetStorageVolume { param($DriveLetter) $script:queried.Add($DriveLetter); return (New-Binding $DriveLetter) }
    $bindings=@(Get-WhinsetStorageBindings -Storage $layout)
    Assert ($bindings.Count -eq 1 -and $script:queried.Count -eq 1 -and $script:queried[0] -ceq 'D')
}
Test 'Matching volume disk partition and filesystem identities are accepted' {
    $layout=New-Layout
    function Get-WhinsetStorageVolume { param($DriveLetter) return (New-Binding $DriveLetter) }
    Assert-WhinsetStorageBindings $layout
    Assert ($script:WhinsetValidatedStorageVolumes.ContainsKey('D'))
}
Test 'Same letter with a different volume disk partition offset filesystem or bus is rejected' {
    $layout=New-Layout
    foreach ($field in @('VolumeUniqueId','DiskUniqueId','PartitionGuid','PartitionOffset','FileSystem','BusType')) {
        $script:changedField=$field
        function Get-WhinsetStorageVolume { param($DriveLetter) $b=New-Binding $DriveLetter; $b.($script:changedField)='changed'; return $b }
        Reject { Assert-WhinsetStorageBindings $layout } '*identity changed*'
    }
}
Test 'Wrong-letter duplicate and incomplete bindings cannot be used' {
    $spec=New-Spec; $spec.Bindings=@((New-Binding),(New-Binding))
    Reject { Get-WhinsetStorageLayout -Storage $spec } '*Duplicate*'
    $spec=New-Spec; $spec.Bindings=@(New-Binding 'F')
    $layout=Get-WhinsetStorageLayout -Storage $spec
    function Get-WhinsetStorageVolume { param($DriveLetter) return (New-Binding $DriveLetter) }
    Reject { Assert-WhinsetStorageBindings $layout } '*no unique binding*'
    $spec=New-Spec; $spec.Roots.Projects='F:\work'; $spec.Bindings=@(New-Binding)
    $layout=Get-WhinsetStorageLayout -Storage $spec
    Reject { Assert-WhinsetStorageBindings $layout } '*bindings are missing*'
}
Test 'A missing bound drive fails before any directory write or runtime launch' {
    $layout=New-Layout
    function Get-WhinsetStorageVolume { param($DriveLetter) throw 'Simulated volume offline.' }
    function New-Item { param($Path,$ItemType,[switch]$Force) throw 'Unexpected write.' }
    Reject { Initialize-WhinsetStorageProcess (New-SessionPlan $layout) } '*volume offline*'
}
Test 'Volume identity is refreshed at every initialization boundary' {
    $layout=New-Layout; $script:volumeReads=0
    function Get-WhinsetStorageVolume { param($DriveLetter) $script:volumeReads++; if ($script:volumeReads -eq 1) { return (New-Binding) }; return (New-Binding 'D' 'replacement') }
    Assert-WhinsetStorageBindings $layout
    Reject { Assert-WhinsetStorageBindings $layout } '*identity changed*'
    Assert ($script:volumeReads -eq 2)
}
Test 'A USB disk reported Fixed by Windows is still rejected for runtime storage' {
    $priorOs=$env:OS; $priorSystem=$env:SystemDrive
    try {
        $env:OS='Windows_NT'; $env:SystemDrive='C:'
        function Get-Volume { [CmdletBinding()] param($DriveLetter) return [pscustomobject]@{DriveLetter=$DriveLetter;DriveType='Fixed';FileSystem='NTFS';UniqueId=('volume-' + $DriveLetter)} }
        function Get-Partition { [CmdletBinding()] param($DriveLetter) return [pscustomobject]@{DriveLetter=$DriveLetter;DiskNumber=1;Guid='partition';Offset=1048576} }
        function Get-Disk { [CmdletBinding()] param($Number) return [pscustomobject]@{BusType='USB';UniqueId='usb-disk'} }
        Reject { Get-WhinsetStorageVolume 'D' } '*removable bus*'
    } finally { $env:OS=$priorOs; $env:SystemDrive=$priorSystem }
}
Test 'Native volume inspection excludes another letter pointing to the system volume' {
    $priorOs=$env:OS; $priorSystem=$env:SystemDrive
    try {
        $env:OS='Windows_NT'; $env:SystemDrive='C:'
        function Get-Volume { [CmdletBinding()] param($DriveLetter) return [pscustomobject]@{DriveLetter=$DriveLetter;DriveType='Fixed';FileSystem='NTFS';UniqueId='same-system-volume'} }
        function Get-Partition { [CmdletBinding()] param($DriveLetter) return [pscustomobject]@{DriveLetter=$DriveLetter;DiskNumber=1;Guid='partition';Offset=1048576} }
        function Get-Disk { [CmdletBinding()] param($Number) return [pscustomobject]@{BusType='NVMe';UniqueId='internal-disk'} }
        Reject { Get-WhinsetStorageVolume 'D' } '*Windows/C:*'
    } finally { $env:OS=$priorOs; $env:SystemDrive=$priorSystem }
}
Test 'Ordinary nonempty shared parents need no private ACL and preserve existing content' {
    $layout=New-Layout
    $script:existing=@{'D:\apps'=$true;'D:\apps\clashverge'=$true;'D:\apps\geek'=$true;'D:\cache'=$true;'D:\user'=$true;'D:\driver'=$true}
    $script:directoryCreates=New-Object Collections.Generic.List[string]
    function Assert-WhinsetStoragePath { param($Path,[switch]$RequireExisting) return (Resolve-WhinsetDataRoot $Path) }
    function Test-Path { param($LiteralPath,$PathType) return $script:existing.ContainsKey([string]$LiteralPath) }
    function Initialize-WhinsetPrivateRunDirectory { param($Path) throw 'A cache directory must not require private ACL setup.' }
    function Assert-WhinsetPrivatePath { param($Path,$UserSid) throw 'Ordinary storage must not apply a private-path policy.' }
    function Set-Acl { throw 'Shared parent permissions must not change.' }
    function Get-Acl { throw 'Ordinary Users/Authenticated Users access must not be a prerequisite.' }
    function New-Item { param($Path,$ItemType,[switch]$Force) $script:directoryCreates.Add($Path); $script:existing[$Path]=$true }
    Initialize-WhinsetOwnedStorageDirectory -Path 'D:\cache\uv\custom' -Storage $layout -Role Cache
    Assert ($script:directoryCreates.Count -eq 1 -and $script:directoryCreates[0] -ceq 'D:\cache\uv\custom')
    Initialize-WhinsetOwnedStorageDirectory -Path 'D:\cache\uv\custom' -Storage $layout -Role Cache
    Assert ($script:directoryCreates.Count -eq 1) 'The existing folder was unnecessarily recreated.'
    Assert ($script:existing.ContainsKey('D:\apps\clashverge') -and $script:existing.ContainsKey('D:\apps\geek') -and $script:existing.ContainsKey('D:\driver'))
}
Test 'Shared parent or another role cannot be initialized as an owned cache task' {
    $layout=New-Layout
    function Initialize-WhinsetPrivateRunDirectory { param($Path) throw 'Unsafe directory initialization reached mutation.' }
    Reject { Initialize-WhinsetOwnedStorageDirectory -Path 'D:\cache' -Storage $layout -Role Cache } '*shared*'
    Reject { Initialize-WhinsetOwnedStorageDirectory -Path 'D:\data\whinset' -Storage $layout -Role Cache } '*outside*'
}
Test 'Existing runtime tools are resolved from fresh identity discovery outside the requested leaf' {
    $script:runtimeDiscoveryCatalog=Read-WhinsetCatalog -Path (Join-Path $root 'config/packages.json')
    $layout=New-Layout; $plan=New-SessionPlan $layout
    $plan | Add-Member -NotePropertyName Observation -NotePropertyValue ([pscustomobject]@{Path='D:\stale\uv.exe'})
    $script:livePath='D:\apps\existing-tools\uv.exe'; $script:liveLookups=0
    function Test-Path { param($LiteralPath,$PathType) return $LiteralPath -ceq $script:livePath }
    function Update-WhinsetSessionPath { }
    function Get-Command { param($Name,$CommandType) return $null }
    function Get-WhinsetRepositoryRoot { return $root }
    function Read-WhinsetCatalog { param($Path) return $script:runtimeDiscoveryCatalog }
    function Test-WhinsetPackageInstalled { param($Package,[switch]$AcceptAgreements) Assert ($Package.Id -ceq 'astral-sh.uv'); return [pscustomobject]@{Installed=$true;VersionVerified=$true;Error=''} }
    function Get-WhinsetPackageDiscovery { param($Package,$Storage,$Probe) $script:liveLookups++; Assert $Probe.Installed; return [pscustomobject]@{Status='Installed';Reusable=$true;Path=$script:livePath} }
    function Test-WhinsetDiscoveryPath { param($Path) return $true }
    function Get-Item { param($LiteralPath,[switch]$Force) return [pscustomobject]@{FullName=$LiteralPath;PSIsContainer=$false;Attributes=[IO.FileAttributes]::Normal} }
    Assert ((Find-WhinsetManagedExecutable -Plan $plan -PackageKey uv -FileName uv.exe) -ceq $script:livePath)
    Assert ($script:liveLookups -eq 1) 'A saved observation was used instead of live discovery.'
}
Test 'Runtime discovery does not turn an unknown executable or redirected file into a command' {
    $script:runtimeDiscoveryCatalog=Read-WhinsetCatalog -Path (Join-Path $root 'config/packages.json')
    $layout=New-Layout; $plan=New-SessionPlan $layout
    $script:livePath='D:\apps\existing-tools\uv.exe'; $script:liveStatus='Unknown'; $script:pathAllowed=$true
    function Test-Path { param($LiteralPath,$PathType) return $LiteralPath -ceq $script:livePath }
    function Update-WhinsetSessionPath { }
    function Get-Command { param($Name,$CommandType) return $null }
    function Get-WhinsetRepositoryRoot { return $root }
    function Read-WhinsetCatalog { param($Path) return $script:runtimeDiscoveryCatalog }
    function Test-WhinsetPackageInstalled { param($Package,[switch]$AcceptAgreements) return [pscustomobject]@{Installed=$false;Error=''} }
    function Get-WhinsetPackageDiscovery { param($Package,$Storage,$Probe) return [pscustomobject]@{Status=$script:liveStatus;Reusable=$true;Path=$script:livePath} }
    function Test-WhinsetDiscoveryPath { param($Path) return $script:pathAllowed }
    function Get-Item { throw 'The rejected path must not become an executable.' }
    Assert ($null -eq (Find-WhinsetManagedExecutable -Plan $plan -PackageKey uv -FileName uv.exe))
    $script:liveStatus='Installed'; $script:pathAllowed=$false
    Assert ($null -eq (Find-WhinsetManagedExecutable -Plan $plan -PackageKey uv -FileName uv.exe))
}
Test 'An unusable uv cache does not prevent ordinary installation setup or another runtime' {
    $plan=New-SessionPlan (New-Layout)
    $script:initializedFolders=New-Object Collections.Generic.List[string]
    $values=Get-WhinsetStorageEnvironment -Plan $plan; $prior=@{}
    foreach ($key in @($values.Keys)+@('TEMP','TMP','XDG_RUNTIME_DIR')) { $prior[$key]=[Environment]::GetEnvironmentVariable($key,'Process') }
    function Assert-WhinsetStorageBindings { param($Storage) }
    function Initialize-WhinsetOwnedStorageDirectory {
        param($Path,$Storage,$Role)
        $script:initializedFolders.Add($Path)
        if ($Path -ceq 'D:\cache\uv') { throw 'Access to the selected uv cache is denied.' }
    }
    try {
        Initialize-WhinsetStorageProcess -Plan $plan
        Assert (($script:initializedFolders -join '|') -ceq 'D:\data\whinset|D:\temp\whinset') 'General package setup created unrelated directories.'
        $script:initializedFolders.Clear()
        Initialize-WhinsetStorageProcess -Plan $plan -PackageKey fnm
        Assert ($script:initializedFolders -contains 'D:\apps\runtimes\Node')
        Assert ($script:initializedFolders -contains 'D:\cache\npm')
        Assert ($script:initializedFolders -notcontains 'D:\cache\uv')
        Assert ($script:initializedFolders -notcontains 'D:\apps\whinset' -and $script:initializedFolders -notcontains 'D:\cache\whinset\artifacts' -and $script:initializedFolders -notcontains 'D:\work')
        Reject { Initialize-WhinsetStorageProcess -Plan $plan -PackageKey uv } '*uv cache is denied*'
        $script:initializedFolders.Clear()
        Initialize-WhinsetStorageProcess -Plan $plan
        Assert ($script:initializedFolders.Count -eq 2) 'A failed uv task leaked into unrelated setup.'
    } finally { foreach ($key in $prior.Keys) { [Environment]::SetEnvironmentVariable($key,$prior[$key],'Process') } }
}
Test 'Runtime environment covers uv cache Python tools Node and process configuration without a C target' {
    $values=Get-WhinsetStorageEnvironment (New-SessionPlan (New-Layout))
    Assert ($values.UV_CACHE_DIR -ceq 'D:\cache\uv')
    Assert ($values.UV_PYTHON_INSTALL_DIR -ceq 'D:\apps\runtimes\Python')
    Assert ($values.UV_TOOL_DIR -ceq 'D:\apps\tools\uv')
    Assert ($values.FNM_DIR -ceq 'D:\apps\runtimes\Node' -and $values.NPM_CONFIG_CACHE -ceq 'D:\cache\npm')
    Assert ($values.WHINSET_DATA_ROOT -ceq '' -and $values.WHINSET_STORAGE_CONFIG -ceq 'D:\data\whinset\settings.json')
    foreach ($entry in $values.GetEnumerator()) { if ($entry.Value -match '^[A-Za-z]:') { Assert (-not ([string]$entry.Value).StartsWith('C:',[StringComparison]::OrdinalIgnoreCase)) } }
}
Test 'uv uses copy when independent cache runtime tools or projects cross volumes' {
    $spec=New-Spec; $spec.Roots.Projects='F:\work'
    $layout=Get-WhinsetStorageLayout -Storage $spec
    Assert ((Get-WhinsetStorageEnvironment (New-SessionPlan $layout)).UV_LINK_MODE -ceq 'copy')
    $spec=New-Spec; $spec.Policy.UvLinkMode='copy'
    Assert ((Get-WhinsetStorageEnvironment (New-SessionPlan (Get-WhinsetStorageLayout -Storage $spec))).UV_LINK_MODE -ceq 'copy')
    Assert ((Get-WhinsetStorageEnvironment (New-SessionPlan (New-Layout))).UV_LINK_MODE -ceq 'hardlink')
}
Test 'A missing persisted storage configuration never falls back to legacy or C' {
    $prior=$env:WHINSET_STORAGE_CONFIG
    try { $env:WHINSET_STORAGE_CONFIG='D:\missing\storage.json'; function Test-Path { param($LiteralPath,$PathType) return $false }; Reject { Get-WhinsetDevelopmentStorageContext } '*configuration is unavailable*' }
    finally { $env:WHINSET_STORAGE_CONFIG=$prior }
}
Test 'Switching to a legacy layout clears the persisted split-storage pointer' {
    $layout=Get-WhinsetStorageLayout -DataRoot 'D:\Whinset'
    $values=Get-WhinsetStorageEnvironment (New-SessionPlan $layout)
    Assert ($values.WHINSET_STORAGE_CONFIG -ceq '' -and $values.WHINSET_DATA_ROOT -ceq 'D:\Whinset')
}
Test 'Development shell reads the actual default configuration as six independent package keys' {
    $context=Get-WhinsetDevelopmentStorageContext -ConfigPath (Join-Path $root 'config/genesis.json')
    Assert (@($context.Plan.Request.Packages).Count -eq 6)
    Assert ($context.Plan.Request.Packages[0] -is [string] -and @($context.Plan.Request.Packages) -contains 'uv')
}
Test 'Saved development selection remains an array and an explicit selection takes precedence' {
    $script:devStorage=ConvertTo-WhinsetStorageRequest (New-Layout)
    $script:explicitSettings=$script:defaults | ConvertTo-Json -Depth 20 | ConvertFrom-Json
    $script:explicitSettings.Selection.Packages=@('uv')
    function Test-Path { param($LiteralPath,$PathType) return ($LiteralPath -notlike '*settings.json') }
    function Read-WhinsetJsonFile {
        param($Path)
        if ($Path -eq 'D:\explicit.json') { return $script:explicitSettings }
        if ($Path -like '*development.json') { return [pscustomobject]@{SchemaVersion=1;Packages=@('fnm','Git')} }
        return $script:devStorage
    }
    $saved=Get-WhinsetDevelopmentStorageContext -ConfigPath 'D:\data\whinset\storage.json'
    Assert (@($saved.Plan.Request.Packages).Count -eq 2 -and $saved.Plan.Request.Packages[0] -ceq 'fnm')
    $explicit=Get-WhinsetDevelopmentStorageContext -ConfigPath 'D:\explicit.json'
    Assert (@($explicit.Plan.Request.Packages).Count -eq 1 -and $explicit.Plan.Request.Packages[0] -ceq 'uv')
}
Test 'Development shell follows a legacy pointer to the authoritative complete settings without reading stale storage' {
    $script:devAuthoritative=$script:defaults | ConvertTo-Json -Depth 25 | ConvertFrom-Json
    $script:devAuthoritative.Selection.Packages=@('Git','uv','WUTNet')
    $script:devAuthoritative.Storage.Roots.Projects='D:\selected-work'
    $script:devReadPaths=@()
    function Test-Path { param($LiteralPath,$PathType) return ($LiteralPath -notlike '*storage.json') }
    function Read-WhinsetJsonFile {
        param($Path)
        $script:devReadPaths+=$Path
        if ($Path -eq 'D:\data\whinset\settings.json') { return $script:devAuthoritative }
        throw ('An obsolete source was read: '+$Path)
    }
    $context=Get-WhinsetDevelopmentStorageContext -ConfigPath 'D:\data\whinset\storage.json'
    Assert ($context.Storage.Projects -ceq 'D:\selected-work' -and ($context.Plan.Request.Packages -join ',') -ceq 'Git,uv')
    Assert (($script:devAuthoritative.Selection.Packages -join ',') -ceq 'Git,uv,WUTNet') 'Development lookup must not edit the complete saved selection.'
    Assert (($script:devReadPaths -join ',') -ceq 'D:\data\whinset\settings.json')
    $catalog=Read-WhinsetCatalog -Path (Join-Path $root 'config/packages.json')
    $selection=Resolve-WhinsetSelection -Catalog $catalog -Profile Custom -Package @($context.Plan.Request.Packages)
    Assert (($selection.Packages.Key -join ',') -ceq 'Git,uv') 'The development shell must ignore the separate WUTNet deployment item.'
}
Test 'Development shell reads the current settings pointer and rejects a C cache before initialization' {
    $script:devAuthoritative=$script:defaults | ConvertTo-Json -Depth 25 | ConvertFrom-Json
    $script:devAuthoritative.Selection.Packages=@('uv')
    function Test-Path { param($LiteralPath,$PathType) return $true }
    function Read-WhinsetJsonFile { param($Path) return $script:devAuthoritative }
    $prior=$env:WHINSET_STORAGE_CONFIG
    try {
        $env:WHINSET_STORAGE_CONFIG='D:\data\whinset\settings.json'
        $context=Get-WhinsetDevelopmentStorageContext
        Assert ($context.Storage.Cache -ceq 'D:\cache' -and ($context.Plan.Request.Packages -join ',') -ceq 'uv')
        $script:devAuthoritative.Storage.Roots.Cache='C:\forbidden-cache'
        Reject { Get-WhinsetDevelopmentStorageContext } '*C:*'
    } finally { $env:WHINSET_STORAGE_CONFIG=$prior }
}
Test 'Legacy uv preference cleanup recognizes both generations of the exact managed settings pointer' {
    $layout=New-Layout
    $markers=@{UV_PYTHON_PREFERENCE='managed';WHINSET_STATE_ROOT=$layout.State;UV_PYTHON_INSTALL_DIR=($layout.Runtime+'\Python');UV_CACHE_DIR=($layout.Cache+'\uv');WHINSET_STORAGE_CONFIG=''}
    foreach ($file in @('storage.json','settings.json')) {
        $markers.WHINSET_STORAGE_CONFIG=$layout.State+'\'+$file
        Assert (Test-WhinsetLegacyUvPreference -Storage $layout -Values $markers)
    }
    $markers.WHINSET_STORAGE_CONFIG='D:\other-state\settings.json'
    Assert (-not (Test-WhinsetLegacyUvPreference -Storage $layout -Values $markers))
}
Test 'fnm shell-link verification permits only a real target under its managed Node directory' {
    $plan=New-SessionPlan (New-Layout)
    function Assert-WhinsetStoragePath { param($Path,[switch]$RequireExisting) return (Resolve-WhinsetDataRoot $Path) }
    function Get-Item {
        [CmdletBinding()] param($LiteralPath,[switch]$Force)
        if ($LiteralPath -eq 'D:\temp\whinset\fnm\shell-1') { return [pscustomobject]@{Attributes=[IO.FileAttributes]::ReparsePoint;Target=@('D:\apps\runtimes\Node\node-versions\v24\installation')} }
        return [pscustomobject]@{Attributes=[IO.FileAttributes]::Directory;PSIsContainer=$true}
    }
    $target=Assert-WhinsetFnmShellTarget -Plan $plan -Multishell 'D:\temp\whinset\fnm\shell-1'
    Assert ($target -ceq 'D:\apps\runtimes\Node\node-versions\v24\installation')
    foreach ($prefix in @('\\?\','\??\')) {
        $script:nativeFnmTarget=$prefix + 'D:\apps\runtimes\Node\node-versions\v24\installation'
        function Get-Item {
            [CmdletBinding()] param($LiteralPath,[switch]$Force)
            if ($LiteralPath -eq 'D:\temp\whinset\fnm\shell-1') { return [pscustomobject]@{Attributes=[IO.FileAttributes]::ReparsePoint;Target=$null;LinkTarget=$script:nativeFnmTarget} }
            return [pscustomobject]@{Attributes=[IO.FileAttributes]::Directory;PSIsContainer=$true}
        }
        $target=Assert-WhinsetFnmShellTarget -Plan $plan -Multishell 'D:\temp\whinset\fnm\shell-1'
        Assert ($target -ceq 'D:\apps\runtimes\Node\node-versions\v24\installation')
    }
}
Test 'fnm shell-link verification rejects C and lookalike targets before Node can start' {
    $plan=New-SessionPlan (New-Layout)
    function Assert-WhinsetStoragePath { param($Path,[switch]$RequireExisting) return (Resolve-WhinsetDataRoot $Path) }
    foreach ($bad in @('C:\Node','D:\apps\runtimes\NodeOther\installation')) {
        $script:fnmBadTarget=$bad
        function Get-Item { [CmdletBinding()] param($LiteralPath,[switch]$Force) return [pscustomobject]@{Attributes=[IO.FileAttributes]::ReparsePoint;Target=@($script:fnmBadTarget)} }
        Reject { Assert-WhinsetFnmShellTarget -Plan $plan -Multishell 'D:\temp\whinset\fnm\shell-1' }
    }
    function Get-Item { [CmdletBinding()] param($LiteralPath,[switch]$Force) return [pscustomobject]@{Attributes=[IO.FileAttributes]::ReparsePoint;Target=@('D:\apps\runtimes\Node\a','D:\apps\runtimes\Node\b')} }
    Reject { Assert-WhinsetFnmShellTarget -Plan $plan -Multishell 'D:\temp\whinset\fnm\shell-1' } '*could not be identified*'
}
Test 'Owned application locations remain a reviewed allowlist rather than guessed installer switches' {
    $layout=New-Layout
    Assert ((Get-WhinsetPackageLocation -Key uv -Storage $layout) -ceq 'D:\apps\uv')
    Assert ((Get-WhinsetPackageLocation -Key Rustup -Storage $layout) -ceq 'D:\apps\tools\cargo')
    Assert ((Get-WhinsetPackageLocation -Key ClashVerge -Storage $layout) -ceq '')
    Assert ((Get-WhinsetPackageLocation -Key Bitwarden -Storage $layout) -ceq '')
}
Test 'All changed runtime and entry scripts parse without executing their bodies' {
    foreach ($file in @('src/Whinset/03-Storage.ps1','src/Whinset/06-Runtimes.ps1','scripts/Invoke-ManagedUv.ps1','scripts/Open-DevShell.ps1','scripts/Enable-Pnpm.ps1')) {
        $tokens=$null; $parseErrors=$null
        $null=[Management.Automation.Language.Parser]::ParseFile((Join-Path $root $file),[ref]$tokens,[ref]$parseErrors)
        Assert (@($parseErrors).Count -eq 0) ($file + ': ' + (@($parseErrors | ForEach-Object Message) -join '; '))
    }
}

# Exercise the real v2 guard in a child PowerShell process. Only native Windows
# volume/ACL queries and uv's five directory-query subprocesses are simulated.
# The final process is a harmless local PowerShell probe, never a downloaded uv.
$guardRoot=Join-Path ([IO.Path]::GetTempPath()) ('whinset-genesis-guard-' + [guid]::NewGuid().ToString('N'))
try {
    $guardLauncher=Join-Path $guardRoot 'launcher'
    New-Item -ItemType Directory -Path $guardLauncher -Force | Out-Null
    foreach ($directory in @('src','config')) { Copy-Item -LiteralPath (Join-Path $root $directory) -Destination $guardLauncher -Recurse -Force }
    Copy-Item -LiteralPath (Join-Path $root 'scripts/Invoke-ManagedUv.ps1') -Destination $guardLauncher
    $mocks=@'
function Get-WhinsetStorageVolume {
    param($DriveLetter)
    $id='volume-d'; if ($env:WHINSET_GENESIS_VOLUME_ID) { $id=$env:WHINSET_GENESIS_VOLUME_ID }
    return [pscustomobject]@{DriveLetter=$DriveLetter;VolumeUniqueId=$id;DiskUniqueId='disk-1';PartitionGuid=('partition-' + $DriveLetter);PartitionOffset='1073741824';FileSystem='NTFS';BusType='NVMe'}
}
function Assert-WhinsetStoragePath { param($Path,[switch]$RequireExisting) return (Resolve-WhinsetDataRoot $Path) }
function Get-WhinsetMachineIdentity { return [pscustomobject]@{UserSid='S-1-5-21-SIMULATED'} }
function Initialize-WhinsetPrivateRunDirectory { param($Path) }
function Assert-WhinsetPrivatePath { param($Path,$UserSid) }
function Test-Path {
    [CmdletBinding()] param([string[]]$LiteralPath,[string[]]$Path,[string]$PathType='Any')
    $candidate=$LiteralPath; if (-not $candidate) { $candidate=$Path }
    if ($candidate.Count -eq 1 -and $candidate[0] -match '^[A-Za-z]:\\') { return $true }
    return (Microsoft.PowerShell.Management\Test-Path @PSBoundParameters)
}
function New-Item { param($Path,$ItemType,[switch]$Force) throw 'Unexpected directory mutation in guarded process fixture.' }
function Invoke-WhinsetExternalCommand {
    param($FilePath,$ArgumentList,$TimeoutSeconds)
    $query=$ArgumentList -join ' '
    $mapping=@{'cache dir'='UV_CACHE_DIR';'python dir'='UV_PYTHON_INSTALL_DIR';'python dir --bin'='UV_PYTHON_BIN_DIR';'tool dir'='UV_TOOL_DIR';'tool dir --bin'='UV_TOOL_BIN_DIR'}
    if (-not $mapping.ContainsKey($query)) { throw 'Unexpected uv subprocess.' }
    [IO.File]::AppendAllText($env:WHINSET_GENESIS_QUERIES,$query + "`n")
    return [pscustomobject]@{Success=$true;Output=[Environment]::GetEnvironmentVariable($mapping[$query],'Process');Error='';ExitCode=0;TimedOut=$false}
}
'@
    Write-WhinsetTextFile -Path (Join-Path $guardLauncher 'src/Whinset/99-GenesisGuardMocks.ps1') -Text $mocks
    $probe=Join-Path $guardRoot 'probe.ps1'
    Write-WhinsetTextFile -Path $probe -Text 'param([string]$Record) [IO.File]::WriteAllText($Record, ($env:UV_CACHE_DIR + "|" + $env:TEMP + "|" + $env:UV_PYTHON_INSTALL_DIR)); exit 9'
    function Invoke-GenesisGuardProbe {
        param([string[]]$Arguments=@(),[switch]$BadHash,[switch]$Unbound,[string]$VolumeId='volume-d')
        $layout=New-Layout
        $request=ConvertTo-WhinsetStorageRequest $layout
        if ($Unbound) { $request.Bindings=@() }
        $storageHash=Get-WhinsetHashText (Get-WhinsetCanonicalJson $request)
        if ($BadHash) { $storageHash='changed' }
        $pwsh=[Diagnostics.Process]::GetCurrentProcess().MainModule.FileName
        Write-WhinsetJsonFileAtomically -Path (Join-Path $guardLauncher 'context.json') -Value ([ordered]@{SchemaVersion=2;DataRoot='';Storage=$request;StorageHash=$storageHash;Executable=$pwsh})
        $record=Join-Path $guardRoot ([guid]::NewGuid().ToString('N') + '.record')
        $queries=$record + '.queries'
        $forward=@($Arguments)
        if ($forward.Count -eq 0) { $forward=@('-NoLogo','-NoProfile','-File',$probe,$record) }
        $allArgs=@('-NoLogo','-NoProfile','-ExecutionPolicy','Bypass','-File',(Join-Path $guardLauncher 'Invoke-ManagedUv.ps1'),'uv') + $forward
        $start=New-Object Diagnostics.ProcessStartInfo
        $start.FileName=$pwsh; $start.UseShellExecute=$false; $start.RedirectStandardOutput=$true; $start.RedirectStandardError=$true
        if ($start.PSObject.Properties['ArgumentList']) { foreach ($argument in $allArgs) { $start.ArgumentList.Add($argument) } }
        else {
            . (Join-Path $root 'src/SetupNewPC.Core.ps1')
            $start.Arguments=(@($allArgs | ForEach-Object { ConvertTo-NativeArgument $_ }) -join ' ')
        }
        $start.EnvironmentVariables['WHINSET_GENESIS_VOLUME_ID']=$VolumeId
        $start.EnvironmentVariables['WHINSET_GENESIS_QUERIES']=$queries
        $start.EnvironmentVariables['UV_CACHE_DIR']='C:\unmanaged-cache'
        $start.EnvironmentVariables['TEMP']='C:\unmanaged-temp'
        $start.EnvironmentVariables['TMP']='C:\unmanaged-temp'
        $process=New-Object Diagnostics.Process; $process.StartInfo=$start
        try {
            [void]$process.Start()
            $stdout=$process.StandardOutput.ReadToEndAsync(); $stderr=$process.StandardError.ReadToEndAsync()
            if (-not $process.WaitForExit(20000)) { $process.Kill(); throw 'Genesis guard probe timed out.' }
            $process.WaitForExit()
            $data=''; if (Test-Path -LiteralPath $record) { $data=[IO.File]::ReadAllText($record) }
            $queryData=@(); if (Test-Path -LiteralPath $queries) { $queryData=@([IO.File]::ReadAllLines($queries)) }
            return [pscustomobject]@{ExitCode=$process.ExitCode;Output=$stdout.Result;Error=$stderr.Result;Record=$data;Queries=@($queryData)}
        } finally { $process.Dispose() }
    }
    Test 'Version-2 uv context validates five directories and actually forwards a child with D cache and temporary paths' {
        $result=Invoke-GenesisGuardProbe
        Assert ($result.ExitCode -eq 9) $result.Error
        Assert ($result.Record -ceq 'D:\cache\uv|D:\temp\whinset|D:\apps\runtimes\Python') $result.Record
        Assert (@($result.Queries).Count -eq 5)
    }
    Test 'Version-2 uv context blocks a changed hash before any child directory query' {
        $result=Invoke-GenesisGuardProbe -BadHash
        Assert ($result.ExitCode -eq 2 -and -not $result.Record -and @($result.Queries).Count -eq 0 -and $result.Error -like '*hash does not match*') $result.Error
    }
    Test 'Version-2 uv context blocks unbound or substituted volumes before any child process' {
        $result=Invoke-GenesisGuardProbe -Unbound
        Assert ($result.ExitCode -eq 2 -and -not $result.Record -and @($result.Queries).Count -eq 0 -and $result.Error -like '*bindings are missing*') $result.Error
        $result=Invoke-GenesisGuardProbe -VolumeId 'replacement-volume'
        Assert ($result.ExitCode -eq 2 -and -not $result.Record -and @($result.Queries).Count -eq 0 -and $result.Error -like '*identity changed*') $result.Error
    }
    Test 'Version-2 uv context blocks C and non-cache role overrides before executing uv' {
        foreach ($path in @('C:\cache','D:\data\whinset','D:\cache','D:\cache\whinset')) {
            $result=Invoke-GenesisGuardProbe -Arguments @('--cache-dir',$path,'--version')
            Assert ($result.ExitCode -eq 2 -and -not $result.Record -and @($result.Queries).Count -eq 0) $result.Error
        }
    }
} finally {
    if (Test-Path -LiteralPath $guardRoot) { Remove-Item -LiteralPath $guardRoot -Recurse -Force -ErrorAction SilentlyContinue }
}

$failed=@($results | Where-Object Status -eq 'FAIL').Count
if ($EvidencePath) {
    Write-WhinsetJsonFileAtomically -Path $EvidencePath -Value ([ordered]@{ SchemaVersion=1; Suite='Genesis storage policy with simulated Windows volume and ACL calls'; PowerShellVersion=$PSVersionTable.PSVersion.ToString(); WindowsNativeAcceptance=$false; Results=@($results.ToArray()) })
}
Write-Output "$($results.Count-$failed) passed; $failed failed; Windows-native volume, ACL and installer acceptance not run"
if ($failed) { exit 1 }
exit 0
