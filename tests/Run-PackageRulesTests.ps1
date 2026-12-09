#requires -Version 5.1
$ErrorActionPreference='Stop'
Set-StrictMode -Version Latest
$script:WhinsetRoot=Split-Path $PSScriptRoot -Parent
. (Join-Path $script:WhinsetRoot 'src/Configuration.ps1')
. (Join-Path $script:WhinsetRoot 'src/SetupNewPC.Core.ps1')
Get-ChildItem -LiteralPath (Join-Path $script:WhinsetRoot 'src/Whinset') -Filter '*.ps1' -File | Sort-Object Name | ForEach-Object { . $_.FullName }
$originalRoot=$script:WhinsetRoot
$testRoot=Join-Path ([IO.Path]::GetTempPath()) ('Whinset-package-rules-'+[guid]::NewGuid().ToString('N'))
[void][IO.Directory]::CreateDirectory((Join-Path $testRoot 'config'))
$source=Get-Content -LiteralPath (Join-Path $originalRoot 'config/packages.json') -Raw -Encoding UTF8
$script:passed=0;$script:failed=0
function Assert-Rules([bool]$Condition,[string]$Message='Assertion failed') { if (-not $Condition) { throw $Message } }
function Test-Rules([string]$Name,[scriptblock]$Body) {
    try { & $Body;$script:passed++;Write-Output ('PASS '+$Name) }
    catch { $script:failed++;Write-Output ('FAIL '+$Name+': '+$_+' '+$_.ScriptStackTrace) }
}
function Write-RulesFixture($Catalog) {
    $path=Join-Path $testRoot 'config/packages.json'
    [IO.File]::WriteAllText($path,($Catalog|ConvertTo-Json -Depth 30),(New-Object Text.UTF8Encoding($false)))
    return $path
}
function Reject-Rules([scriptblock]$Change) {
    $catalog=$source|ConvertFrom-Json
    & $Change $catalog
    $path=Write-RulesFixture $catalog
    $caught=$false
    try { Read-WhinsetCatalog -Path $path | Out-Null } catch { $caught=$true }
    Assert-Rules $caught 'Invalid deployment data was accepted.'
}
try {
    $settings=Read-WhinsetGenesisSettings
    $layout=Get-WhinsetStorageLayout -Storage $settings.Storage
    Test-Rules 'Default software location, executable and discovery use the catalog definition' {
        $catalog=Read-WhinsetCatalog -Path (Join-Path $originalRoot 'config/packages.json')
        foreach ($key in @('Notepad3','SevenZip','Git','GitHubCLI','fnm','uv','Miniforge','Zed','Go')) {
            $package=@($catalog.Packages|Where-Object Key -eq $key)[0]
            Assert-Rules ($package.Deployment.LocationRole -eq 'Apps')
            Assert-Rules ((Get-WhinsetPackageLocation -Key $key -Storage $layout) -ceq ('D:\apps\'+$package.Deployment.Subdirectory))
            Assert-Rules ((Get-WhinsetDiscoveryRule -Key $key).Files.Count -gt 0)
            Assert-Rules ([bool]$package.Deployment.Executable)
        }
    }
    Test-Rules 'Native desktop applications do not receive a fabricated D target' {
        foreach ($key in @('Chrome','Bitwarden','PowerShell7','ClashVerge','PotPlayer','PixPin')) {
            Assert-Rules ((Get-WhinsetPackageDeployment $key).LocationRole -eq 'Native')
            Assert-Rules (-not (Get-WhinsetPackageLocation -Key $key -Storage $layout))
        }
    }
    Test-Rules 'Rustup keeps its tools location' { Assert-Rules ((Get-WhinsetPackageLocation Rustup $layout) -ceq 'D:\apps\tools\cargo') }
    Test-Rules 'Geek remains observation-only and cannot enter package selection' {
        $catalog=Read-WhinsetCatalog -Path (Join-Path $originalRoot 'config/packages.json')
        Assert-Rules ('Geek' -notin $catalog.Packages.Key)
        Assert-Rules ((Get-WhinsetDiscoveryRule Geek).Files[0] -ceq 'geek.exe')
        $caught=$false
        try { Resolve-WhinsetGenesisPackageKeys -Keys @('Geek') | Out-Null } catch { $caught=$true }
        Assert-Rules $caught
    }
    Test-Rules 'Older schema-2 catalogs without deployment metadata are still readable' {
        $catalog=$source|ConvertFrom-Json
        foreach ($package in $catalog.Packages) { $package.PSObject.Properties.Remove('Deployment') }
        $catalog.PSObject.Properties.Remove('ExistingApplications')
        $read=Read-WhinsetCatalog -Path (Write-RulesFixture $catalog)
        Assert-Rules ($read.Packages.Count -eq 34 -and $read.ExistingApplications.Count -eq 0)
    }
    Test-Rules 'Rule cache refreshes when the actual catalog content changes' {
        $catalog=$source|ConvertFrom-Json
        $script:WhinsetRoot=$testRoot
        [void](Write-RulesFixture $catalog)
        Assert-Rules ((Get-WhinsetPackageLocation Notepad3 $layout) -ceq 'D:\apps\Notepad3')
        @($catalog.Packages|Where-Object Key -eq 'Notepad3')[0].Deployment.Subdirectory='Notepad3-fixture'
        [void](Write-RulesFixture $catalog)
        Assert-Rules ((Get-WhinsetPackageLocation Notepad3 $layout) -ceq 'D:\apps\Notepad3-fixture')
        $script:WhinsetRoot=$originalRoot
    }
    Test-Rules 'Directory traversal is rejected' { Reject-Rules {param($c) $c.Packages[0].Deployment.LocationRole='Apps';$c.Packages[0].Deployment.Subdirectory='..\user';$c.Packages[0].Deployment.Executable='app.exe'} }
    Test-Rules 'Absolute installation paths cannot enter a relative role' { Reject-Rules {param($c) $c.Packages[0].Deployment.Subdirectory='C:\apps'} }
    Test-Rules 'Native installer cannot request a custom subdirectory' { Reject-Rules {param($c) $c.Packages[0].Deployment.Subdirectory='forced'} }
    Test-Rules 'Executable metadata cannot contain a path or command' { Reject-Rules {param($c) $c.Packages[0].Deployment.Executable='..\cmd.exe'} }
    Test-Rules 'Invalid discovery expressions are rejected at catalog load' { Reject-Rules {param($c) $c.Packages[0].Deployment.Discovery.Registry='['} }
    Test-Rules 'Unknown executable policy fields are rejected' { Reject-Rules {param($c) $c.Packages[0].Deployment|Add-Member -NotePropertyName Command -NotePropertyValue 'cmd.exe'} }
    Test-Rules 'Observation-only definitions cannot impersonate an installable package' { Reject-Rules {param($c) $c.ExistingApplications[0].Key=$c.Packages[0].Key} }
    Test-Rules 'Observation-only definitions cannot request installation targets' { Reject-Rules {param($c) $c.ExistingApplications[0].Deployment.LocationRole='Apps';$c.ExistingApplications[0].Deployment.Subdirectory='Geek';$c.ExistingApplications[0].Deployment.Executable='geek.exe'} }
} finally {
    $script:WhinsetRoot=$originalRoot
    Remove-Item -LiteralPath $testRoot -Recurse -Force -ErrorAction SilentlyContinue
}
Write-Output ("Passed: {0}; Failed: {1}" -f $script:passed,$script:failed)
if ($script:failed) { exit 1 }
