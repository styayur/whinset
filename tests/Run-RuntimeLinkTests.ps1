#requires -Version 5.1
param([string]$EvidencePath='')
# Exercise the production storage and runtime-link checks with simulated Windows
# filesystem entries and volume APIs. No runtime verifier is mocked. These cases
# are portable policy regressions, not NTFS / Windows PowerShell 5.1 acceptance.
$ErrorActionPreference='Stop'
Set-StrictMode -Version Latest
$repositoryRoot=Split-Path $PSScriptRoot -Parent
$script:WhinsetRoot=$repositoryRoot
. (Join-Path $repositoryRoot 'src/Whinset/01-Utilities.ps1')
. (Join-Path $repositoryRoot 'src/Whinset/03-Storage.ps1')
. (Join-Path $repositoryRoot 'src/Whinset/06-Runtimes.ps1')
$defaults=Get-Content -LiteralPath (Join-Path $repositoryRoot 'config/genesis.json') -Raw -Encoding UTF8 | ConvertFrom-Json
$plan=[pscustomobject]@{Request=[pscustomobject]@{DataRoot='';Storage=$defaults.Storage;Packages=@('fnm','uv')}}
$script:nodeRoot='D:\apps\runtimes\Node'
$script:pythonRoot='D:\apps\runtimes\Python'
$script:nodeVersion=$script:nodeRoot+'\node-versions\v24.11.0\installation'
$script:pythonVersion=$script:pythonRoot+'\cpython-3.15.0-windows-x86_64-none'
$script:nodeAlias=$script:nodeRoot+'\aliases\default'
$script:pythonAlias=$script:pythonRoot+'\cpython-3.15-windows-x86_64-none'
$script:shell='D:\temp\whinset\fnm\shell-1'
$results=New-Object 'Collections.Generic.List[object]'

function Assert($Value,[string]$Message='Assertion failed') { if (-not $Value) { throw $Message } }
function Reject([scriptblock]$Action,[string]$Pattern='*') {
    $caught=$false
    try { & $Action | Out-Null }
    catch {
        $caught=$true
        Assert ($_.Exception.Message -like $Pattern) "Unexpected rejection: $_"
        Assert ($_.Exception.Message -notlike '*is not recognized*') "Missing command is not a valid rejection: $_"
    }
    Assert $caught 'Expected the runtime path to be rejected.'
}
function Add-FixtureDirectory([string]$Path) {
    $script:entries[$Path]=[pscustomobject]@{FullName=$Path;PSIsContainer=$true;Attributes=[IO.FileAttributes]::Directory;Target=$null;LinkTarget=$null}
}
function Add-FixtureFile([string]$Path) {
    $script:entries[$Path]=[pscustomobject]@{FullName=$Path;PSIsContainer=$false;Attributes=[IO.FileAttributes]::Normal;Target=$null;LinkTarget=$null}
}
function Add-FixtureLink([string]$Path,[AllowNull()]$Target,[switch]$File,[switch]$Fallback) {
    $attributes=[IO.FileAttributes]::ReparsePoint
    if (-not $File) { $attributes=$attributes -bor [IO.FileAttributes]::Directory }
    $entry=[pscustomobject]@{
        FullName=$Path;PSIsContainer=(-not $File);Attributes=$attributes
        Target=$Target;LinkTarget=$null
    }
    if ($Fallback) { $entry.Target=$null; $entry.LinkTarget=$Target }
    $script:entries[$Path]=$entry
}
function Reset-Fixture {
    $script:entries=@{}
    $script:WhinsetValidatedStorageVolumes=@{}
    foreach ($path in @('D:\','D:\apps','D:\apps\runtimes',$script:nodeRoot,$script:pythonRoot,
            ($script:nodeRoot+'\aliases'),($script:nodeRoot+'\node-versions'),
            ($script:nodeRoot+'\node-versions\v24.11.0'),$script:nodeVersion,$script:pythonVersion,
            'D:\temp','D:\temp\whinset','D:\temp\whinset\fnm')) { Add-FixtureDirectory $path }
    Add-FixtureFile ($script:nodeVersion+'\node.exe')
    Add-FixtureFile ($script:pythonVersion+'\python.exe')
    Add-FixtureLink $script:nodeAlias @($script:nodeVersion)
    Add-FixtureLink $script:pythonAlias @($script:pythonVersion)
    Add-FixtureLink $script:shell @($script:nodeAlias)
}
function Test([string]$Name,[scriptblock]$Action) {
    Reset-Fixture
    try {
        & $Action
        $results.Add([pscustomobject]@{Name=$Name;Status='PASS';Detail=''})
        Write-Output "PASS $Name"
    } catch {
        $detail="$_`n$($_.ScriptStackTrace)"
        $results.Add([pscustomobject]@{Name=$Name;Status='FAIL';Detail=$detail})
        Write-Output "FAIL $Name : $detail"
    }
}

# Only filesystem observations and Windows volume calls are simulated.
function Get-Volume {
    [CmdletBinding()] param([string]$DriveLetter)
    return [pscustomobject]@{DriveLetter=$DriveLetter;DriveType='Fixed';FileSystem='NTFS';UniqueId=('volume-'+$DriveLetter)}
}
function Get-Partition {
    [CmdletBinding()] param([string]$DriveLetter)
    return [pscustomobject]@{DriveLetter=$DriveLetter;DiskNumber=1;Guid=('partition-'+$DriveLetter);Offset=1073741824}
}
function Get-Disk {
    [CmdletBinding()] param([int]$Number)
    return [pscustomobject]@{BusType='NVMe';UniqueId=('disk-'+$Number)}
}
function Test-Path {
    [CmdletBinding()] param([string]$LiteralPath,[string]$PathType='Any')
    if (-not $script:entries.ContainsKey($LiteralPath)) { return $false }
    if ($PathType -eq 'Container') { return [bool]$script:entries[$LiteralPath].PSIsContainer }
    if ($PathType -eq 'Leaf') { return -not $script:entries[$LiteralPath].PSIsContainer }
    return $true
}
function Get-Item {
    [CmdletBinding()] param([string]$LiteralPath,[switch]$Force)
    if (-not $script:entries.ContainsKey($LiteralPath)) { throw "Fixture path is missing: $LiteralPath" }
    return $script:entries[$LiteralPath]
}
function Invoke-WhinsetExternalCommand {
    param($FilePath,$ArgumentList,$TimeoutSeconds)
    throw 'Runtime-link checks must not start a subprocess.'
}

$priorOS=$env:OS
$priorSystemDrive=$env:SystemDrive
try {
    $env:OS='Windows_NT'
    $env:SystemDrive='C:'
    Test 'fnm shell to default alias to installed version resolves with the production root check' {
        $actual=Assert-WhinsetFnmShellTarget -Plan $plan -Multishell $script:shell
        Assert ($actual -ceq $script:nodeVersion) $actual
        $executable=Resolve-WhinsetRuntimePath -Path ($script:nodeAlias+'\node.exe') -Root $script:nodeRoot -PathType Leaf
        Assert ($executable -ceq ($script:nodeVersion+'\node.exe')) $executable
        Assert ($script:entries[$script:shell].Target[0] -ceq $script:nodeAlias) 'Validation must not rewrite the shell link.'
    }
    Test 'uv minor-version junction resolves a complete interpreter path without replacing its alias' {
        $actual=Resolve-WhinsetRuntimePath -Path ($script:pythonAlias+'\python.exe') -Root $script:pythonRoot -PathType Leaf
        Assert ($actual -ceq ($script:pythonVersion+'\python.exe')) $actual
        Assert ($script:entries[$script:pythonAlias].Target[0] -ceq $script:pythonVersion)
    }
    Test 'Relative targets resolve from the link parent and preserve remaining path components' {
        Add-FixtureLink $script:nodeAlias @('..\node-versions\v24.11.0\installation')
        $actual=Resolve-WhinsetRuntimePath -Path ($script:nodeAlias+'\node.exe') -Root $script:nodeRoot -PathType Leaf
        Assert ($actual -ceq ($script:nodeVersion+'\node.exe')) $actual
    }
    Test 'Windows native prefixes work through Target and the LinkTarget fallback' {
        foreach ($prefix in @('\\?\','\??\')) {
            foreach ($fallback in @($false,$true)) {
                Add-FixtureLink $script:nodeAlias @($prefix+$script:nodeVersion) -Fallback:$fallback
                $actual=Resolve-WhinsetRuntimePath -Path $script:nodeAlias -Root $script:nodeRoot -PathType Container
                Assert ($actual -ceq $script:nodeVersion) $actual
            }
        }
    }
    Test 'A file link is accepted only when its destination remains under the runtime root' {
        Add-FixtureFile ($script:nodeVersion+'\node-real.exe')
        Add-FixtureLink ($script:nodeVersion+'\node.exe') @('node-real.exe') -File
        $actual=Resolve-WhinsetRuntimePath -Path ($script:nodeAlias+'\node.exe') -Root $script:nodeRoot -PathType Leaf
        Assert ($actual -ceq ($script:nodeVersion+'\node-real.exe')) $actual
        Add-FixtureLink ($script:nodeVersion+'\node.exe') @('C:\Windows\node.exe') -File
        Reject { Resolve-WhinsetRuntimePath -Path ($script:nodeAlias+'\node.exe') -Root $script:nodeRoot -PathType Leaf }
    }
    Test 'Links in an intermediate directory are resolved before visiting trailing components' {
        Add-FixtureLink ($script:nodeRoot+'\versions') @($script:nodeRoot+'\node-versions')
        $actual=Resolve-WhinsetRuntimePath -Path ($script:nodeRoot+'\versions\v24.11.0\installation\node.exe') -Root $script:nodeRoot -PathType Leaf
        Assert ($actual -ceq ($script:nodeVersion+'\node.exe')) $actual
    }
    Test 'C drive other runtime roots and lookalike sibling roots remain rejected' {
        foreach ($target in @('C:\Node',$script:pythonVersion,($script:nodeRoot+'Other\installation'))) {
            Add-FixtureLink $script:nodeAlias @($target)
            Reject { Resolve-WhinsetRuntimePath -Path $script:nodeAlias -Root $script:nodeRoot -PathType Container }
        }
    }
    Test 'Relative traversal cannot escape the runtime root' {
        Add-FixtureLink $script:nodeAlias @('..\..\..\..\elsewhere')
        Reject { Resolve-WhinsetRuntimePath -Path $script:nodeAlias -Root $script:nodeRoot -PathType Container }
    }
    Test 'Self-links and two-link cycles are rejected' {
        Add-FixtureLink $script:nodeAlias @($script:nodeAlias)
        Reject { Resolve-WhinsetRuntimePath -Path $script:nodeAlias -Root $script:nodeRoot -PathType Container }
        Add-FixtureLink $script:nodeAlias @($script:nodeRoot+'\aliases\second')
        Add-FixtureLink ($script:nodeRoot+'\aliases\second') @($script:nodeAlias)
        Reject { Resolve-WhinsetRuntimePath -Path $script:nodeAlias -Root $script:nodeRoot -PathType Container }
    }
    Test 'Dangling links and missing executable leaves remain failures' {
        Add-FixtureLink $script:nodeAlias @($script:nodeRoot+'\missing')
        Reject { Resolve-WhinsetRuntimePath -Path $script:nodeAlias -Root $script:nodeRoot -PathType Container }
        Reject { Resolve-WhinsetRuntimePath -Path ($script:pythonAlias+'\missing.exe') -Root $script:pythonRoot -PathType Leaf }
    }
    Test 'Non-directory intermediate components and incorrect terminal types are rejected' {
        Add-FixtureFile ($script:nodeRoot+'\not-a-directory')
        Reject { Resolve-WhinsetRuntimePath -Path ($script:nodeRoot+'\not-a-directory\node.exe') -Root $script:nodeRoot -PathType Leaf }
        Reject { Resolve-WhinsetRuntimePath -Path $script:nodeVersion -Root $script:nodeRoot -PathType Leaf }
        Reject { Resolve-WhinsetRuntimePath -Path ($script:nodeVersion+'\node.exe') -Root $script:nodeRoot -PathType Container }
    }
    Test 'Runtime roots and their ancestors retain the strict no-redirection rule' {
        Add-FixtureLink $script:nodeRoot @('D:\somewhere')
        Reject { Resolve-WhinsetRuntimePath -Path ($script:nodeAlias+'\node.exe') -Root $script:nodeRoot -PathType Leaf } '*junction or symbolic link*'
        Reset-Fixture
        Add-FixtureLink 'D:\apps' @('D:\elsewhere')
        Reject { Resolve-WhinsetRuntimePath -Path ($script:nodeAlias+'\node.exe') -Root $script:nodeRoot -PathType Leaf } '*junction or symbolic link*'
    }
    Test 'Missing or ambiguous target metadata is not silently accepted' {
        Add-FixtureLink $script:nodeAlias @($script:nodeVersion,$script:pythonVersion)
        Reject { Resolve-WhinsetRuntimePath -Path $script:nodeAlias -Root $script:nodeRoot -PathType Container }
        Add-FixtureLink $script:nodeAlias $null
        Reject { Resolve-WhinsetRuntimePath -Path $script:nodeAlias -Root $script:nodeRoot -PathType Container }
    }
    Test 'Existing ordinary paths and the root itself still validate' {
        $actual=Resolve-WhinsetRuntimePath -Path ($script:nodeVersion+'\node.exe') -Root $script:nodeRoot -PathType Leaf
        Assert ($actual -ceq ($script:nodeVersion+'\node.exe')) $actual
        $actual=Resolve-WhinsetRuntimePath -Path $script:nodeRoot -Root $script:nodeRoot -PathType Container
        Assert ($actual -ceq $script:nodeRoot) $actual
    }
    Test 'Initial paths outside the root and shell links outside the fnm temporary directory are rejected' {
        Reject { Resolve-WhinsetRuntimePath -Path ($script:pythonVersion+'\python.exe') -Root $script:nodeRoot -PathType Leaf }
        Reject { Assert-WhinsetFnmShellTarget -Plan $plan -Multishell 'D:\temp\whinset\fnmOther\shell-1' }
    }
} finally {
    $env:OS=$priorOS
    $env:SystemDrive=$priorSystemDrive
}

$failed=@($results | Where-Object Status -eq 'FAIL').Count
if ($EvidencePath) {
    $evidence=[ordered]@{
        SchemaVersion=1;Suite='Runtime-link policy with simulated Windows filesystem and volume APIs'
        PowerShellVersion=$PSVersionTable.PSVersion.ToString();WindowsNativeAcceptance=$false
        Results=@($results.ToArray())
    }
    [IO.File]::WriteAllText([IO.Path]::GetFullPath($EvidencePath),($evidence | ConvertTo-Json -Depth 10),[Text.UTF8Encoding]::new($false))
}
Write-Output "$($results.Count-$failed) passed; $failed failed; Windows-native junction and PowerShell 5.1 acceptance not run"
if ($failed) { exit 1 }
exit 0
