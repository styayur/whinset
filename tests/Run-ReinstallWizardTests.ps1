#requires -Version 5.1
# Parser and first-run settings validation only. The real wizard functions and
# temporary JSON files are exercised; the interactive wizard is never started.
# No apply, WinGet installer, native disk discovery, UAC, CMD execution or reboot
# is performed. These checks do not certify Windows 11/PowerShell 5.1 acceptance.
[CmdletBinding()]
param()
Write-Output ("Environment: PowerShell {0} ({1}); {2}; 64-bit process: {3}" -f $PSVersionTable.PSVersion,$PSVersionTable.PSEdition,[Environment]::OSVersion.VersionString,[Environment]::Is64BitProcess)
Write-Output 'Scope: parser/settings/temporary-file I/O only. Real Windows 11 install, UAC, CMD and reboot: NOT RUN.'
$ErrorActionPreference = 'Stop'
$repository = Split-Path -Parent $PSScriptRoot
$entry = Join-Path $repository 'scripts/Start-Reinstall.ps1'
. $entry
$baselinePath = Join-Path $repository 'config/reinstall.json'
$baselineText = Get-Content -LiteralPath $baselinePath -Raw -Encoding UTF8
$scratch = Join-Path ([IO.Path]::GetTempPath()) ('whinset-wizard-validation-' + [guid]::NewGuid().ToString('N'))
[void](New-Item -ItemType Directory -Path $scratch)
$count = 0
function Assert-Test {
    param([bool]$Condition, [string]$Name)
    if (-not $Condition) { throw "FAILED: $Name" }
    $script:count++
}
function Test-RejectedSettings {
    param([string]$Name, [string]$Json)
    $path = Join-Path $scratch ($Name + '.json')
    [IO.File]::WriteAllText($path,$Json,[Text.UTF8Encoding]::new($false))
    $rejected = $false
    try { [void](Read-ReinstallSettings -Path $path) } catch { $rejected = $true }
    Assert-Test -Condition $rejected -Name $Name
}
try {
    $settings = Read-ReinstallSettings -Path $baselinePath
    Assert-Test ($settings.Packages.Count -eq 6 -and $settings.DataRoot -ceq '' -and $settings.PythonVersion -ceq '3.15') 'default settings'
    Assert-Test ($settings.ConfigureEnvironment -and -not $settings.AllowSystemInstall -and $settings.SkipCondaInit) 'boolean defaults'
    $cases = @(
        @{ Name='root-array-one'; Raw=('[' + $baselineText + ']') },
        @{ Name='root-array-empty'; Raw='[]' },
        @{ Name='root-null'; Raw='null' },
        @{ Name='invalid-json'; Raw='{"DataRoot":' },
        @{ Name='root-string'; Field='DataRoot'; Value=4 },
        @{ Name='root-c'; Field='DataRoot'; Value='C:\Whinset' },
        @{ Name='root-traversal'; Field='DataRoot'; Value='D:\Work\..\Whinset' },
        @{ Name='root-network'; Field='DataRoot'; Value='\\server\share\Whinset' },
        @{ Name='root-drive'; Field='DataRoot'; Value='D:\' },
        @{ Name='root-device'; Field='DataRoot'; Value='D:\CON.txt' },
        @{ Name='packages-string'; Field='Packages'; Value='Notepad3' },
        @{ Name='packages-empty'; Field='Packages'; Value=@() },
        @{ Name='packages-number'; Field='Packages'; Value=@('Notepad3',7) },
        @{ Name='packages-null'; Field='Packages'; Value=@('Notepad3',$null) },
        @{ Name='packages-duplicate'; Field='Packages'; Value=@('uv','UV') },
        @{ Name='packages-command'; Field='Packages'; Value=@('uv; Write-Host bad') },
        @{ Name='python-number'; Field='PythonVersion'; Value=3.15 },
        @{ Name='python-preview'; Field='PythonVersion'; Value='3.16.0a1' },
        @{ Name='configure-string'; Field='ConfigureEnvironment'; Value='false' },
        @{ Name='system-number'; Field='AllowSystemInstall'; Value=1 },
        @{ Name='conda-null'; Field='SkipCondaInit'; Value=$null }
    )
    foreach ($case in $cases) {
        if ($case.ContainsKey('Raw')) { $text = $case.Raw }
        else { $data = $baselineText | ConvertFrom-Json; $data.($case.Field) = $case.Value; $text = ConvertTo-Json -InputObject $data -Depth 6 }
        Test-RejectedSettings -Name $case.Name -Json $text
    }
    $data = $baselineText | ConvertFrom-Json
    $data.PSObject.Properties.Remove('SkipCondaInit')
    Test-RejectedSettings 'missing-field' (ConvertTo-Json -InputObject $data -Depth 6)
    $data = $baselineText | ConvertFrom-Json
    $data | Add-Member NoteProperty Token 'must never persist'
    Test-RejectedSettings 'unknown-field' (ConvertTo-Json -InputObject $data -Depth 6)
    Test-RejectedSettings 'wrong-case' ($baselineText.Replace('"DataRoot"','"dataroot"'))
    $originalSystemDrive = $env:SystemDrive
    try {
        $env:SystemDrive = 'E:'
        $blocked = $false
        try { [void](Resolve-ReinstallDataRoot -Path 'E:\Whinset') } catch { $blocked = $true }
        Assert-Test $blocked 'non-C system drive blocked'
    } finally { $env:SystemDrive = $originalSystemDrive }
    Assert-Test ((Resolve-ReinstallDataRoot -Path 'D:\Dev & Research\中文') -ceq 'D:\Dev & Research\中文') 'literal spaces unicode ampersand'
    $catalog = @(Get-ReinstallPackageOptions -Path (Join-Path $repository 'config/packages.json'))
    $keys = @(Resolve-ReinstallPackageKeys -Keys @('notepad3','uv') -Catalog $catalog)
    Assert-Test ($keys.Count -eq 2 -and $keys[0] -ceq 'Notepad3' -and $keys[1] -ceq 'uv') 'catalog keys only and no added software'
    $blocked = $false
    try { [void](Resolve-ReinstallPackageKeys -Keys @('definitely-unknown-package') -Catalog $catalog) } catch { $blocked=$true }
    Assert-Test $blocked 'unknown key rejected'
    $settings.DataRoot = 'D:\Dev & Research\中文'
    $savedPath = Join-Path $scratch 'saved.json'
    [IO.File]::WriteAllText($savedPath,$baselineText)
    Save-ReinstallSettings -Path $savedPath -Settings $settings
    $saved = Read-ReinstallSettings -Path $savedPath
    Assert-Test ($saved.DataRoot -ceq $settings.DataRoot -and $saved.Packages.Count -eq 6 -and $saved.PSObject.Properties.Name.Count -eq 6) 'atomic settings round trip'
    $tokens=$null; $errors=$null
    $ast=[Management.Automation.Language.Parser]::ParseFile($entry,[ref]$tokens,[ref]$errors)
    Assert-Test ($errors.Count -eq 0) 'entry parser'
    $commands = @($ast.FindAll({param($n) $n -is [Management.Automation.Language.CommandAst]},$true) | ForEach-Object { $_.GetCommandName() })
    Assert-Test (-not ($commands | Where-Object { $_ -in @('Invoke-Expression','iex','Start-Process','Set-ExecutionPolicy') })) 'no evaluated input elevation or persistent execution-policy command'
    $bytes=[IO.File]::ReadAllBytes($entry)
    Assert-Test ($bytes[0] -eq 239 -and $bytes[1] -eq 187 -and $bytes[2] -eq 191) 'PS5.1 UTF-8 BOM'
    $cmd=[IO.File]::ReadAllBytes((Join-Path $repository 'Start-Whinset.cmd'))
    Assert-Test (-not ($cmd | Where-Object { $_ -gt 127 })) 'CMD ASCII'
    Write-Output ("PASS: $count parser/settings checks; no installation or apply was invoked.")
} finally {
    Remove-Item -LiteralPath $scratch -Recurse -Force -ErrorAction SilentlyContinue
}
