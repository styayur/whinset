#requires -Version 5.1
# Pure tests: no network, installation, UAC, real credentials or Windows tasks.
$ErrorActionPreference='Stop'
Set-StrictMode -Version Latest
$script:WhinsetRoot=Split-Path $PSScriptRoot -Parent
. (Join-Path $script:WhinsetRoot 'src/Configuration.ps1')
. (Join-Path $script:WhinsetRoot 'src/SetupNewPC.Core.ps1')
Get-ChildItem -LiteralPath (Join-Path $script:WhinsetRoot 'src/Whinset') -Filter '*.ps1' -File | Sort-Object Name | ForEach-Object { . $_.FullName }
$count=0
function Assert-FoundationTest([bool]$Condition,[string]$Name) { if (-not $Condition) { throw "FAIL: $Name" }; $script:count++; Write-Output "PASS: $Name" }
function Assert-FoundationThrows([scriptblock]$Body,[string]$Name) { $failed=$false;try{ & $Body | Out-Null }catch{$failed=$true};Assert-FoundationTest $failed $Name }
$spec=Get-WhinsetFoundationSpec
Assert-FoundationTest ($spec.Artifacts.Count -eq 4) 'four validated official pins'
Assert-FoundationTest ((@(Resolve-WhinsetFoundationKeys) -join ',') -ceq 'PowerShell7,ClashVerge,Bitwarden') 'generic default excludes campus tooling'
Assert-FoundationTest ((@(Resolve-WhinsetFoundationKeys -Profile WHUT) -join ',') -ceq 'PowerShell7,ClashVerge,Bitwarden,WUTNet') 'WHUT adds WUTNet only'
Assert-FoundationTest ((@(Resolve-WhinsetFoundationKeys -Package WUTNet) -join ',') -ceq 'WUTNet') 'WUTNet alone, no implicit PowerShell or proxy install'
Assert-FoundationTest (@(Resolve-WhinsetFoundationKeys -Profile Custom).Count -eq 0) 'empty Custom'
Assert-FoundationTest ((@(Resolve-WhinsetFoundationKeys -Profile WHUT -Exclude ClashVerge,Bitwarden) -join ',') -ceq 'PowerShell7,WUTNet') 'explicit exclusion'
Assert-FoundationThrows { Resolve-WhinsetFoundationKeys -Package 'uv' } 'reject development tools in L0'
Assert-FoundationThrows { Resolve-WhinsetFoundationKeys -Package 'WUTNet;bad' } 'reject injected selector'
Assert-FoundationThrows { Invoke-WhinsetFoundation -Verb fetch -Package Unknown } 'invalid fetch selector rejected before download'
Assert-FoundationTest ((Get-WhinsetFoundationRoot) -eq 'D:\data\whinset\Foundation') 'Foundation management records use the default shared State role'
Assert-FoundationTest ((Get-WhinsetFoundationWutPath) -eq 'D:\apps\tools\WUTNet\whut-net.ps1') 'WUTNet default no longer uses LOCALAPPDATA'
Assert-FoundationThrows { Resolve-WhinsetFoundationStorage -DataRoot 'D:\Legacy' -Storage ([pscustomobject]@{}) } 'ambiguous Foundation legacy and split roots rejected'
$catalog=Read-WhinsetCatalog -Path (Join-Path $script:WhinsetRoot 'config/packages.json')
$generic=Resolve-WhinsetSelection -Catalog $catalog -Profile Foundation
Assert-FoundationTest ((@($generic.Packages.Key | Sort-Object) -join ',') -ceq 'Bitwarden,ClashVerge,PowerShell7') 'generic catalog Foundation independent'
Assert-FoundationTest ((@((Resolve-WhinsetSelection -Catalog $catalog -Profile Minimal).Packages.Key | Sort-Object) -join ',') -ceq 'Notepad3,SevenZip') 'Minimal unchanged'
$dir=Join-Path ([IO.Path]::GetTempPath()) ('whinset-foundation-test-'+[guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $dir | Out-Null
try {
    $path=Join-Path $dir 'test.ps1'
    [IO.File]::WriteAllText($path,'harmless fixture')
    $fixture=[pscustomobject]@{ FileName='test.ps1'; Size=(Get-Item -LiteralPath $path).Length; Sha256=(Get-WhinsetHashFile -Path $path); Url='https://invalid.invalid/' }
    Assert-FoundationTest (Test-WhinsetFoundationArtifact -Path $path -Artifact $fixture) 'size and digest verification'
    Assert-FoundationTest ((Save-WhinsetFoundationArtifact -Artifact $fixture -Directory $dir -Offline) -eq $path) 'offline valid artifact reuse'
    [IO.File]::WriteAllText($path,'modified fixture')
    Assert-FoundationTest (-not (Test-WhinsetFoundationArtifact -Path $path -Artifact $fixture)) 'tampered artifact rejected'
    Assert-FoundationThrows { Save-WhinsetFoundationArtifact -Artifact $fixture -Directory $dir -Offline } 'tampered cache never overwritten'
    Assert-FoundationTest ([IO.File]::ReadAllText($path) -ceq 'modified fixture') 'tampered cache preserved'
    Remove-Item -LiteralPath $path
    Assert-FoundationThrows { Save-WhinsetFoundationArtifact -Artifact $fixture -Directory $dir -Offline } 'offline missing artifact fails without network'
    Assert-FoundationTest (-not (Test-Path -LiteralPath $path)) 'offline missing artifact not created'
} finally { Remove-Item -LiteralPath $dir -Recurse -Force }
# Mock platform and installer boundaries while using the real coordinator.
function Get-WhinsetStorageBindings { param($Storage) [pscustomobject]@{DriveLetter='D';VolumeUniqueId='fixture-volume';DiskUniqueId='fixture-disk';PartitionGuid='fixture-partition';PartitionOffset='1048576';FileSystem='NTFS';BusType='NVMe'} }
function Assert-WhinsetStorageBindings { param($Storage) if($Storage.Layout -eq 'SplitRoots' -and @($Storage.Bindings).Count -eq 0){throw 'Missing fixture binding.'} }
function Get-WhinsetWingetVersion { [pscustomobject]@{Available=$false;Version=$null} }
function Get-WhinsetFoundationWutState { param($Artifact,$Storage) 'Missing' }
function Assert-WhinsetFoundationWindows { }
function Install-WhinsetFoundationWutNet { param($Artifact,$ArtifactDirectory,[switch]$Offline,[switch]$Upgrade,$Storage) $script:copyCount++; 'InstalledVerified' }
$script:copyCount=0
$report=Invoke-WhinsetFoundation -Verb apply -Package WUTNet -Offline -ArtifactDirectory 'fixture'
Assert-FoundationTest ($report.Ok -and $script:copyCount -eq 1) 'explicit apply executes without a second agreement flag'
$script:copyCount=0
$report=Invoke-WhinsetFoundation -Verb plan -Package WUTNet -Offline
Assert-FoundationTest ($report.Results[0].Action -eq 'VerifyAndCopy' -and $script:copyCount -eq 0) 'L0 plan never copies'
Assert-FoundationTest ($report.Storage.Bindings.Count -eq 1 -and $report.Storage.Bindings[0].VolumeUniqueId -eq 'fixture-volume') 'WUTNet-only plan captures the reviewed storage binding'
$report=Invoke-WhinsetFoundation -Verb apply -Package WUTNet -Offline -AcceptAgreements -ArtifactDirectory 'fixture'
Assert-FoundationTest ($report.Ok -and $script:copyCount -eq 1 -and $report.Results[0].Status -eq 'InstalledVerified') 'WUTNet can deploy with WinGet absent (mocked copy)'
$report=Invoke-WhinsetFoundation -Verb update-apply -Package WUTNet -Offline -AcceptAgreements
Assert-FoundationTest ($report.Results[0].Status -eq 'NotInstalled' -and $script:copyCount -eq 1) 'update never installs missing WUTNet'
function Get-WhinsetFoundationWutState { param($Artifact,$Storage) 'UnmanagedOrChanged' }
$report=Invoke-WhinsetFoundation -Verb update-apply -Package WUTNet -Offline -AcceptAgreements
Assert-FoundationTest (-not $report.Ok -and $script:copyCount -eq 1) 'unknown WUTNet version not overwritten'
function Get-WhinsetFoundationWutState { param($Artifact,$Storage) 'ReviewedPrevious' }
function Install-WhinsetFoundationWutNet { param($Artifact,$ArtifactDirectory,[switch]$Offline,[switch]$Upgrade,$Storage) if(-not $Upgrade){throw 'upgrade switch missing'};$script:copyCount++; 'UpdatedVerified' }
$report=Invoke-WhinsetFoundation -Verb update-apply -Package WUTNet -Offline -AcceptAgreements -ArtifactDirectory 'fixture'
Assert-FoundationTest ($report.Ok -and $script:copyCount -eq 2 -and $report.Results[0].Status -eq 'UpdatedVerified') 'explicit reviewed WUTNet update calls upgrade path (mocked replacement)'
# v2.3 coordinator contracts: one storage request, explicit position blockers,
# no implicit system-volume fallback or artifact-source/runtime confusion.
Assert-FoundationTest ((Get-WhinsetFoundationWutPath -DataRoot 'D:\Legacy') -eq 'D:\Legacy\Tools\WUTNet\whut-net.ps1') 'explicit legacy DataRoot still resolves to the legacy Tools role'
Assert-FoundationThrows { Resolve-WhinsetFoundationStorage -DataRoot 'C:\Legacy' } 'Foundation legacy argument cannot bypass non-C policy'
$script:capturedStorage=$null
$script:coreBlockers=@()
$script:coreInventory='Unknown'
$script:corePath=''
$script:coreCompliance='Unknown'
function New-WhinsetPlan {
    param($CatalogPath,$Profile,$Package,[switch]$ApplicationsOnly,[switch]$Offline,$MaxAttempts,$InstallTimeoutSeconds,$Storage)
    $script:capturedStorage=$Storage
    [pscustomobject]@{Blockers=$script:coreBlockers;Operations=@([pscustomobject]@{Kind='package';PackageKey='Bitwarden';InventoryStatus=$script:coreInventory;Observation=[pscustomobject]@{Path=$script:corePath;DirectoryCompliance=$script:coreCompliance}})}
}
$report=Invoke-WhinsetFoundation -Verb plan -Package Bitwarden -Offline
Assert-FoundationTest ($script:capturedStorage.Layout -eq 'SplitRoots' -and $script:capturedStorage.Roots.Apps -eq 'D:\apps' -and $report.Storage.State -eq 'D:\data\whinset') 'Foundation and core receive the same split storage roles'
$script:coreBlockers=@()
$script:coreInventory='Installed';$script:corePath='C:\Apps\Bitwarden.exe';$script:coreCompliance='OutsidePolicy'
$report=Invoke-WhinsetFoundation -Verb apply -Package Bitwarden -Offline -AcceptAgreements
Assert-FoundationTest ($report.Ok -and $report.ExitCode -eq 0 -and $report.Results[0].Status -eq 'Installed') 'existing registered installation is retained regardless of its old directory'
Assert-FoundationTest ($report.Results[0].ActualPath -eq 'C:\Apps\Bitwarden.exe' -and $report.Results[0].Initialization -eq 'ManualLoginAndSync') 'actual location and user account initialization stay separate'
$script:fetchedDirectory=''
function Assert-WhinsetStorageBindings { param($Storage) }
function Assert-WhinsetStoragePath { param($Path) return $Path }
function Save-WhinsetFoundationArtifact { param($Artifact,$Directory,[switch]$Offline) $script:fetchedDirectory=$Directory; return ($Directory+'\'+$Artifact.FileName) }
$report=Invoke-WhinsetFoundation -Verb fetch -Package WUTNet -Offline
Assert-FoundationTest ($report.Ok -and $script:fetchedDirectory -eq 'D:\cache\whinset\artifacts') 'default fetch uses the declared artifacts role, independently of the runtime target'

$script:rebindAttempts=0
function Get-WhinsetStorageBindings { param($Storage) $script:rebindAttempts++;throw 'Unavailable volume fixture.' }
$copiesBefore=$script:copyCount
$report=Invoke-WhinsetFoundation -Verb apply -Package WUTNet -Offline -AcceptAgreements -ArtifactDirectory 'fixture'
Assert-FoundationTest (-not $report.Ok -and $report.ExitCode -eq 2 -and $script:copyCount -eq $copiesBefore) 'unavailable default volume blocks WUTNet before any copy'
$boundSettings=Get-Content -LiteralPath (Join-Path $script:WhinsetRoot 'config/genesis.json') -Raw | ConvertFrom-Json
$boundSettings.Storage.Bindings=@([pscustomobject]@{DriveLetter='D';VolumeUniqueId='reviewed-volume'})
$script:rebindAttempts=0
function Assert-WhinsetStorageBindings { param($Storage) throw 'Drive now refers to a different volume.' }
$report=Invoke-WhinsetFoundation -Verb apply -Package WUTNet -Offline -AcceptAgreements -Storage $boundSettings.Storage -ArtifactDirectory 'fixture'
Assert-FoundationTest (-not $report.Ok -and $script:rebindAttempts -eq 0 -and $script:copyCount -eq $copiesBefore) 'changed drive identity never silently replaces a reviewed binding'

Write-Output "PASS: $count Foundation checks; Windows-native operations and installer execution NOT RUN."
