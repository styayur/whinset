#requires -Version 5.1
# Selection-policy tests only. No installers, environment changes or UAC are used.
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
$repositoryRoot = Split-Path $PSScriptRoot -Parent
$testRoot = Join-Path ([IO.Path]::GetTempPath()) ('Whinset-selection-tests-' + [guid]::NewGuid().ToString('N'))
$script:WhinsetRoot = $repositoryRoot
. (Join-Path $repositoryRoot 'src/Whinset/00-Constants.ps1')
. (Join-Path $repositoryRoot 'src/Whinset/01-Utilities.ps1')
. (Join-Path $repositoryRoot 'src/Whinset/02-PackageRules.ps1')
. (Join-Path $repositoryRoot 'src/Whinset/02-Catalog.ps1')
$script:passed = 0
$script:failed = 0

function Assert($Condition, [string]$Message = 'Assertion failed') {
    if (-not $Condition) { throw $Message }
}
function Assert-Throws([scriptblock]$Action, [string]$Pattern = '*') {
    $caught = $false
    try { & $Action | Out-Null }
    catch { $caught = $true; Assert ($_.Exception.Message -like $Pattern) "Unexpected error: $_" }
    Assert $caught 'Expected an exception.'
}
function Assert-PackageKeys($Selection, [string[]]$Expected) {
    $actualText = (@($Selection.Packages | ForEach-Object { $_.Key } | Sort-Object) -join ',')
    $expectedText = (@($Expected | Sort-Object) -join ',')
    Assert ($actualText -ceq $expectedText) "Expected [$expectedText], got [$actualText]."
}
function Test([string]$Name, [scriptblock]$Action) {
    try { & $Action; $script:passed++; Write-Output "PASS $Name" }
    catch { $script:failed++; Write-Output "FAIL $Name : $_`n$($_.ScriptStackTrace)" }
}
function New-CatalogFixture([string]$Name, [scriptblock]$Change) {
    $document = Get-Content -LiteralPath $catalogPath -Raw -Encoding UTF8 | ConvertFrom-Json
    & $Change $document
    $path = Join-Path $testRoot ($Name + '.json')
    $document | ConvertTo-Json -Depth 20 | Set-Content -LiteralPath $path -Encoding UTF8
    return $path
}

try {
    New-Item -ItemType Directory -Path $testRoot -Force | Out-Null
    $catalogPath = Join-Path $repositoryRoot 'config/packages.json'
    $catalog = Read-WhinsetCatalog -Path $catalogPath

    Test 'Bare selection defaults to Notepad3 and 7-Zip without development dependencies' {
        $selection = Resolve-WhinsetSelection -Catalog $catalog
        Assert ($selection.Profile -eq 'minimal')
        Assert-PackageKeys $selection @('Notepad3','SevenZip')
    }
    Test 'Custom is a valid empty selection and an empty dependency graph' {
        $selection = Resolve-WhinsetSelection -Catalog $catalog -Profile Custom
        Assert ($selection.Profile -eq 'custom')
        Assert ($selection.Groups.Count -eq 0)
        Assert-PackageKeys $selection @()
        Assert (@(Test-WhinsetCatalogCycles -Catalog ([pscustomobject]@{ Packages=@() })).Count -eq 0)
    }
    Test 'A package request starts empty instead of inheriting Developer or Minimal' {
        $selection = Resolve-WhinsetSelection -Catalog $catalog -Package Notepad3
        Assert ($selection.Profile -eq 'custom')
        Assert-PackageKeys $selection @('Notepad3')
        Assert ($selection.SelectionReasons.Notepad3 -eq 'explicit')
    }
    Test 'uv and fnm are independently selectable without system Python or Node packages' {
        Assert-PackageKeys (Resolve-WhinsetSelection -Catalog $catalog -Package uv) @('uv')
        Assert-PackageKeys (Resolve-WhinsetSelection -Catalog $catalog -Package fnm) @('fnm')
    }
    Test 'A group request selects only that group' {
        $selection = Resolve-WhinsetSelection -Catalog $catalog -Group AI
        Assert ($selection.Profile -eq 'custom')
        Assert-PackageKeys $selection @('ChatGPT','CodexCLI')
        Assert ($selection.SelectionReasons.CodexCLI -eq 'group')
    }
    Test 'Explicit profiles keep their additive package and group semantics' {
        $selection = Resolve-WhinsetSelection -Catalog $catalog -Profile Minimal -Package Zed -Group AI
        Assert ($selection.Profile -eq 'minimal')
        Assert-PackageKeys $selection @('Notepad3','SevenZip','Zed','ChatGPT','CodexCLI')
        Assert ($selection.SelectionReasons.Notepad3 -eq 'profile')
        Assert ($selection.SelectionReasons.Zed -eq 'explicit')
    }
    Test 'Developer includes only the selected development basics plus Minimal' {
        $selection = Resolve-WhinsetSelection -Catalog $catalog -Profile Developer
        Assert-PackageKeys $selection @('Notepad3','SevenZip','Git','GitHubCLI','fnm','uv','PowerShell7','WindowsTerminal')
    }
    Test 'AI and Engineering do not inherit Developer' {
        Assert-PackageKeys (Resolve-WhinsetSelection -Catalog $catalog -Profile AI) @('Notepad3','SevenZip','ChatGPT','CodexCLI')
        Assert-PackageKeys (Resolve-WhinsetSelection -Catalog $catalog -Profile Engineering) @('Notepad3','SevenZip','Miniforge','RProject','RStudio','FreeCAD')
    }
    Test 'Candidate editors and API clients remain explicit optional choices' {
        Assert-PackageKeys (Resolve-WhinsetSelection -Catalog $catalog -Package Zed) @('Zed')
        Assert-PackageKeys (Resolve-WhinsetSelection -Catalog $catalog -Package Postman) @('Postman')
        Assert ($catalog.Groups -contains 'Optional')
        foreach ($key in @('Zed','Postman','GitLFS','OpenJDK21','Go','Rustup','MinGW')) {
            $item = Resolve-WhinsetPackageReference -Catalog $catalog -Reference $key
            Assert ($item.Groups -contains 'Optional') "$key is not optional."
            Assert ($item.Groups -notcontains 'Developer') "$key is bundled with Developer."
        }
    }
    Test 'Full remains an explicit selection of every retained catalog package' {
        $selection = Resolve-WhinsetSelection -Catalog $catalog -Profile Full
        Assert-PackageKeys $selection @($catalog.Packages | ForEach-Object { $_.Key })
        foreach ($key in @('VSCode','SystemPython','NodeJS','Anaconda','DBeaver','MobaXterm','KiCad','Listary','CCSwitch','Logseq')) {
            Assert (@($selection.Packages | Where-Object { $_.Key -eq $key }).Count -eq 0) "$key is still selected."
        }
    }
    Test 'Git LFS retains its actual Git requirement without appearing in Developer' {
        $selection = Resolve-WhinsetSelection -Catalog $catalog -Package GitLFS
        Assert-PackageKeys $selection @('Git','GitLFS')
        Assert ($selection.SelectionReasons.Git -eq 'dependency of GitLFS')
        Assert-Throws { Resolve-WhinsetSelection -Catalog $catalog -Package GitLFS -Exclude Git } '*Cannot exclude*depends on it*'
    }
    Test 'Required dependencies remain ordered and cannot be silently excluded' {
        $selection = Resolve-WhinsetSelection -Catalog $catalog -Package RStudio
        Assert-PackageKeys $selection @('RProject','RStudio')
        $order = @(Test-WhinsetCatalogCycles -Catalog $selection | ForEach-Object { $_.Id })
        Assert ([array]::IndexOf($order,'RProject') -lt [array]::IndexOf($order,'RStudio'))
        Assert-Throws { Resolve-WhinsetSelection -Catalog $catalog -Package RStudio -Exclude RProject } '*Cannot exclude*depends on it*'
    }
    Test 'Exclusions retain Minimal defaults when no package or group was supplied' {
        $selection = Resolve-WhinsetSelection -Catalog $catalog -Exclude SevenZip
        Assert ($selection.Profile -eq 'minimal')
        Assert-PackageKeys $selection @('Notepad3')
        Assert-Throws { Resolve-WhinsetSelection -Catalog $catalog -Package Notepad3 -Exclude Notepad3 } '*both explicitly selected and excluded*'
    }
    Test 'IncludePersonal preserves its explicit additive behavior' {
        $selection = Resolve-WhinsetSelection -Catalog $catalog -IncludePersonal
        Assert ($selection.Profile -eq 'minimal')
        Assert (@($selection.Packages | Where-Object { $_.Key -eq 'Notepad3' }).Count -eq 1)
        Assert (@($selection.Packages | Where-Object { $_.Key -eq 'Chrome' }).Count -eq 1)
        $custom = Resolve-WhinsetSelection -Catalog $catalog -Profile Custom -IncludePersonal
        Assert (@($custom.Packages | Where-Object { $_.Key -eq 'Notepad3' }).Count -eq 0)
    }
    Test 'Store exclusions still distinguish group selections from explicit packages' {
        Assert-PackageKeys (Resolve-WhinsetSelection -Catalog $catalog -Group AI -SkipStoreApps) @('CodexCLI')
        Assert-Throws { Resolve-WhinsetSelection -Catalog $catalog -Package ChatGPT -SkipStoreApps } '*from msstore*'
    }
    Test 'Selection is deterministic across input order, duplicates and case' {
        $first = Resolve-WhinsetSelection -Catalog $catalog -Package @('uv','Notepad3','fnm')
        $second = Resolve-WhinsetSelection -Catalog $catalog -Package @('FNM','notepad3','UV','fnm')
        Assert-PackageKeys $first @('fnm','Notepad3','uv')
        Assert (($first.Packages.Key -join ',') -ceq ($second.Packages.Key -join ','))
    }
    Test 'Schema 2 catalogs without Custom still support independent package selection' {
        $path = New-CatalogFixture 'legacy-schema2' { param($document) $document.Profiles.PSObject.Properties.Remove('custom') }
        $legacy = Read-WhinsetCatalog -Path $path
        Assert ($legacy.SchemaVersion -eq 2)
        Assert-PackageKeys (Resolve-WhinsetSelection -Catalog $legacy -Package Notepad3) @('Notepad3')
        Assert-PackageKeys (Resolve-WhinsetSelection -Catalog $legacy -Profile Custom) @()
    }
    Test 'Custom cannot accidentally contain a preset and other profiles keep validation' {
        $path = New-CatalogFixture 'nonempty-custom' { param($document) $document.Profiles.custom.Groups = @('Core') }
        Assert-Throws { Read-WhinsetCatalog -Path $path } '*custom*empty Groups array*'
        $path = New-CatalogFixture 'empty-minimal' { param($document) $document.Profiles.minimal.Groups = @() }
        Assert-Throws { Read-WhinsetCatalog -Path $path } '*minimal*nonempty Groups array*'
    }
    Test 'Unknown selectors fail instead of silently falling back to a preset' {
        Assert-Throws { Resolve-WhinsetSelection -Catalog $catalog -Profile Typo } '*Unknown profile*'
        Assert-Throws { Resolve-WhinsetSelection -Catalog $catalog -Group Typo } '*Unknown group*'
        Assert-Throws { Resolve-WhinsetSelection -Catalog $catalog -Package MissingPackage } '*Unknown package reference*'
    }
} finally {
    if (Test-Path -LiteralPath $testRoot) { Remove-Item -LiteralPath $testRoot -Recurse -Force }
}
Write-Output "$script:passed passed; $script:failed failed"
if ($script:failed -gt 0) { exit 1 }
exit 0
