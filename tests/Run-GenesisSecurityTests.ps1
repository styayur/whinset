#requires -Version 5.1
# Actual temporary-file snapshot/path tests. The former multi-user ACL gate
# is intentionally removed in 2.4; tests assert it is not consulted or edited.
# Native Windows permissions and UAC remain separate, unexecuted acceptance.
$ErrorActionPreference='Stop'
Set-StrictMode -Version Latest
$script:WhinsetRoot=Split-Path $PSScriptRoot -Parent
. (Join-Path $script:WhinsetRoot 'src/Configuration.ps1')
. (Join-Path $script:WhinsetRoot 'src/SetupNewPC.Core.ps1')
Get-ChildItem -LiteralPath (Join-Path $script:WhinsetRoot 'src/Whinset') -Filter '*.ps1' -File | Sort-Object Name | ForEach-Object { . $_.FullName }
$count=0
function Assert-SecurityTest([bool]$Condition,[string]$Name) { if(-not $Condition){throw "FAIL: $Name"};$script:count++;Write-Output "PASS: $Name" }
function Assert-SecurityThrows([scriptblock]$Body,[string]$Name) { $failed=$false;try{& $Body | Out-Null}catch{$failed=$true};Assert-SecurityTest $failed $Name }
$script:securitySid='S-1-5-21-111-222-333-1001'
$script:aclReads=0; $script:aclWrites=0; $script:redirectedFixturePath=''
function Get-Item {
    param($LiteralPath,[switch]$Force)
    if ($script:redirectedFixturePath -and $LiteralPath -eq $script:redirectedFixturePath) { return [pscustomobject]@{Attributes=[IO.FileAttributes]::ReparsePoint;PSIsContainer=$true} }
    Microsoft.PowerShell.Management\Get-Item -LiteralPath $LiteralPath -Force:$Force -ErrorAction Stop
}
function Get-Acl { $script:aclReads++; throw 'Normal source and storage paths must not depend on ACL inspection.' }
function Set-Acl { $script:aclWrites++; throw 'Shared or existing directory permissions must remain unchanged.' }
function Get-WhinsetMachineIdentity { [pscustomobject]@{UserSid=$script:securitySid;ComputerName='security-fixture'} }
$rootBefore=$script:WhinsetRoot
$temp=Join-Path ([IO.Path]::GetTempPath()) ('whinset-security-'+[guid]::NewGuid().ToString('N'))
$source=Join-Path $temp 'source';$runs=Join-Path $temp 'runs'
foreach($name in @('src','config','scripts')){New-Item -ItemType Directory -Path (Join-Path $source $name) -Force | Out-Null}
New-Item -ItemType Directory -Path $runs | Out-Null
[IO.File]::WriteAllText((Join-Path $source 'src/Whinset.ElevatedWorker.ps1'),'# fixture is copied, never executed')
[IO.File]::WriteAllText((Join-Path $source 'src/Whinset.psm1'),'# inert module fixture')
[IO.File]::WriteAllText((Join-Path $source 'config/packages.json'),'{}')
[IO.File]::WriteAllText((Join-Path $source 'scripts/helper.ps1'),'# inert helper fixture')
$script:WhinsetRoot=$source
try {
    # These are directory operations on the real host filesystem. Windows ACL
    # acceptance has separate native cases in Run-HardeningTests.
    Assert-WhinsetPrivatePath -Path $source -UserSid $script:securitySid
    Assert-SecurityTest ($script:aclReads -eq 0) 'ordinary source path requires no ACL or owner inspection'
    Initialize-WhinsetPrivateRunDirectory -Path $source
    Assert-SecurityTest ($script:aclWrites -eq 0) 'reusing an existing directory never edits its permissions'
    $newLeaf=Join-Path $temp 'apps/runtimes/Node'
    Initialize-WhinsetPrivateRunDirectory -Path $newLeaf
    Assert-SecurityTest ((Test-Path -LiteralPath $newLeaf -PathType Container) -and $script:aclReads -eq 0 -and $script:aclWrites -eq 0) 'new nested runtime folders use ordinary inherited permissions'
    $occupied=Join-Path $temp 'occupied'
    [IO.File]::WriteAllText($occupied,'keep this file')
    Assert-SecurityThrows {Initialize-WhinsetPrivateRunDirectory -Path $occupied} 'a file occupying a required folder produces an actual filesystem error'
    Assert-SecurityTest ([IO.File]::ReadAllText($occupied) -ceq 'keep this file') 'failed folder creation preserves the existing file'
    Assert-SecurityThrows {Assert-WhinsetPrivatePath -Path (Join-Path $source 'missing.ps1')} 'a genuinely missing source file still fails'

    $script:redirectedFixturePath=$source
    Assert-SecurityThrows {New-WhinsetWorkerSnapshot -RunDirectory $runs} 'a redirected source folder is rejected before copying'
    $script:redirectedFixturePath=$temp
    Assert-SecurityThrows {Assert-WhinsetPrivatePath -Path $source} 'a redirected ancestor is still rejected without consulting its ACL'
    $script:redirectedFixturePath=''

    $worker=New-WhinsetWorkerSnapshot -RunDirectory $runs
    Assert-SecurityTest (Test-Path -LiteralPath $worker -PathType Leaf) 'actual snapshot contains the elevated worker fixture'
    Assert-SecurityTest ($script:aclReads -eq 0 -and $script:aclWrites -eq 0) 'source snapshot neither inspects nor changes ordinary folder permissions'
    $engine=Split-Path (Split-Path $worker -Parent) -Parent
    Assert-SecurityTest ($engine.StartsWith($runs+[IO.Path]::DirectorySeparatorChar,[StringComparison]::OrdinalIgnoreCase)) 'snapshot resides under its dedicated run directory'
    $manifest=Read-WhinsetJsonFile -Path (Join-Path $engine 'engine-manifest.json')
    Assert-SecurityTest ($manifest.SchemaVersion -eq 1 -and $manifest.Version -eq $script:WhinsetVersion -and $manifest.Files.Count -eq 4) 'manifest lists exactly the copied engine source files'
    foreach($file in @($manifest.Files)){
        $copied=Join-Path $engine $file.Path
        $original=Join-Path $source $file.Path
        Assert-SecurityTest ((Get-WhinsetHashFile -Path $copied) -ceq $file.Sha256 -and (Get-WhinsetHashFile -Path $original) -ceq $file.Sha256) ('copied bytes and frozen manifest agree: '+$file.Path)
    }
    $workerHash=Get-WhinsetHashFile -Path $worker
    [IO.File]::WriteAllText((Join-Path $source 'src/Whinset.ElevatedWorker.ps1'),'# changed only after the snapshot finished')
    Assert-SecurityTest ((Get-WhinsetHashFile -Path $worker) -ceq $workerHash) 'later source edits do not alter the copied snapshot'
    $script:securitySourceMutationFile=Join-Path $source 'src/Whinset.ElevatedWorker.ps1'
    $script:securityMutationMode='Replace'
    function Copy-Item {
        param($LiteralPath,$Destination,[switch]$Recurse)
        if($script:securityMutationMode -eq 'Replace'){
            [IO.File]::WriteAllText($script:securitySourceMutationFile,'# changed after preflight, before real copy')
        } elseif($script:securityMutationMode -eq 'Add'){
            [IO.File]::WriteAllText((Join-Path (Split-Path $script:securitySourceMutationFile -Parent) 'unexpected.ps1'),'# unexpected file, never executed')
        }
        $script:securityMutationMode=''
        Microsoft.PowerShell.Management\Copy-Item -LiteralPath $LiteralPath -Destination $Destination -Recurse:$Recurse
    }
    Assert-SecurityThrows {New-WhinsetWorkerSnapshot -RunDirectory $runs} 'source replacement after preflight fails against the frozen hash'
    $script:securityMutationMode='Add'
    Assert-SecurityThrows {New-WhinsetWorkerSnapshot -RunDirectory $runs} 'new file inserted after preflight is rejected by the frozen inventory'
    $manifests=@(Get-ChildItem -LiteralPath $runs -Filter engine-manifest.json -File -Recurse)
    Assert-SecurityTest ($manifests.Count -eq 1) 'failed snapshots never receive a verified engine manifest'

} finally {
    $script:WhinsetRoot=$rootBefore
    Remove-Item -LiteralPath $temp -Recurse -Force
}
Write-Output "PASS: $count Genesis security checks; native Windows permissions and UAC NOT RUN; local multi-user isolation is not a product guarantee."
