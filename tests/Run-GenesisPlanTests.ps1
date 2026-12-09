#requires -Version 5.1
# Real plan compilation, hashing, serialization and CLI tests. Windows discovery
# and volume providers are fixtures; this is not native Windows acceptance.
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
$script:WhinsetRoot = Split-Path $PSScriptRoot -Parent
. (Join-Path $script:WhinsetRoot 'src/Configuration.ps1')
. (Join-Path $script:WhinsetRoot 'src/SetupNewPC.Core.ps1')
Get-ChildItem (Join-Path $script:WhinsetRoot 'src/Whinset') -Filter '*.ps1' | Sort-Object Name | ForEach-Object { . $_.FullName }
$script:passed=0; $script:failed=0
$testRoot = Join-Path ([IO.Path]::GetTempPath()) ('Whinset-genesis-plan-' + [guid]::NewGuid().ToString('N'))
[void](New-Item -ItemType Directory -Path $testRoot)
function Assert($Value,[string]$Message='Assertion failed') { if (-not $Value) { throw $Message } }
function Reject([scriptblock]$Body,[string]$Pattern='*') { $caught=$false; try { & $Body | Out-Null } catch { $caught=$true; Assert ($_.Exception.Message -like $Pattern) ([string]$_) }; Assert $caught 'Expected rejection' }
function Test([string]$Name,[scriptblock]$Body) { try { & $Body; $script:passed++; Write-Output "PASS $Name" } catch { $script:failed++; Write-Output "FAIL $Name : $_`n$($_.ScriptStackTrace)" } }
function Clone($Value) { ConvertTo-WhinsetJson -Value $Value -Depth 60 | ConvertFrom-Json }
$settingsPath = Join-Path $script:WhinsetRoot 'config/genesis.json'
$settings = Read-WhinsetGenesisSettings -Path $settingsPath
$catalogPath = Join-Path $script:WhinsetRoot 'config/packages.json'
$script:binding = [pscustomobject]@{ DriveLetter='D'; VolumeUniqueId='volume-a'; DiskUniqueId='disk-a'; PartitionGuid='partition-a'; PartitionOffset='1048576'; FileSystem='NTFS'; BusType='NVMe' }
$script:observationStatus='Missing'; $script:observationPath=''; $script:compliance='Unknown'; $script:reusable=$false
$script:packageStates=@{}; $script:probeAgreements=New-Object Collections.Generic.List[bool]
function Get-WhinsetStorageBindings { param($Storage) $script:binding }
function Assert-WhinsetStorageBindings { param($Storage) if (@($Storage.Bindings).Count -ne 1 -or $Storage.Bindings[0].VolumeUniqueId -cne $script:binding.VolumeUniqueId) { throw 'Fixture volume identity changed.' } }
function Test-WhinsetPackageInstalled { param($Package,[switch]$AcceptAgreements) $script:probeAgreements.Add([bool]$AcceptAgreements); [pscustomobject]@{ Installed=$false; VersionVerified=$null; Error=''; ExitCode=-1978335212 } }
function Get-WhinsetPackageDiscovery {
    param($Package,$Storage,$Probe)
    $status=$script:observationStatus
    if ($script:packageStates.ContainsKey($Package.Key)) { $status=$script:packageStates[$Package.Key] }
    [pscustomobject]@{ Status=$status; Origin='Fixture'; Path=$script:observationPath; Version='1.0'; VersionVerified=$true; Reusable=$script:reusable; DirectoryCompliance=$script:compliance; Detail='Fixture discovery; no executable invoked.'; Management='ExternalReadOnly' }
}
$environment = [pscustomobject]@{
    Caption='Windows fixture'; OsVersion='10.0.26100'; BuildNumber=26100; ProductType=1; IsWindows11=$true
    PowerShellVersion='5.1'; PowerShellEdition='Desktop'; Is64BitProcess=$true; Architecture='x64'
    IsAdministrator=$false; ComputerName='GENESIS-TEST'; UserSid='S-1-5-21-111'; UserProfile=$testRoot; LocalAppData=$testRoot; Temp=$testRoot
    WingetAvailable=$true; WingetVersion='1.9.0'; WingetVersionOk=$true; PendingReboot=@(); Blockers=@(); Warnings=@(); BootId='fixture-boot'
}
$script:genesisTestEnvironment = $environment
function Get-WhinsetEnvironmentSnapshot { return $script:genesisTestEnvironment }
function Plan($Storage=$settings.Storage) { New-WhinsetPlan -CatalogPath $catalogPath -Storage $Storage -Package Notepad3 -Environment $environment }
try {
    Test 'Canonical JSON preserves empty arrays and empty objects under StrictMode' {
        Assert ((Get-WhinsetCanonicalJson @()) -ceq '[]')
        Assert ((Get-WhinsetCanonicalJson ([pscustomobject]@{})) -ceq '{}')
        Assert ((Get-WhinsetCanonicalJson @('one')) -ceq '["one"]')
        Assert ((Get-WhinsetCanonicalJson $null) -ceq 'null')
    }
    Test 'Default plan captures volume identity without creating any directories' {
        $before=@(Get-ChildItem $testRoot -Force).Count
        $p=Plan
        Assert ($p.SchemaVersion -eq 3 -and $p.Request.Storage.Layout -eq 'SplitRoots')
        Assert ($p.Request.Storage.Bindings[0].VolumeUniqueId -ceq 'volume-a')
        Assert (-not $p.Request.DataRoot -and $p.Storage.Programs -ceq 'D:\apps')
        Assert ($p.Storage.State -ceq 'D:\data\whinset' -and $p.Storage.Cache -ceq 'D:\cache')
        Assert (@(Get-ChildItem $testRoot -Force).Count -eq $before)
        Assert (@($p.Blockers).Count -eq 0) ($p.Blockers -join '; ')
    }
    Test 'Every independently selected default program uses its own apps target' {
        $p=New-WhinsetPlan -CatalogPath $catalogPath -Storage $settings.Storage -Package $settings.Selection.Packages -ConfigureEnvironment -Environment $environment
        Assert (@($p.Operations | Where-Object Kind -eq 'package').Count -eq 6)
        foreach ($operation in @($p.Operations | Where-Object Kind -eq 'package')) { Assert ($operation.InstallLocation.StartsWith('D:\apps\',[StringComparison]::OrdinalIgnoreCase)) $operation.InstallLocation }
        Assert (@($p.Operations | Where-Object Id -eq 'config:uv-guard').Count -eq 1)
    }
    Test 'Chrome and other native desktop packages have install actions without configured exceptions' {
        $p=New-WhinsetPlan -CatalogPath $catalogPath -Storage $settings.Storage -Package Chrome,PowerShell7,Bitwarden,ClashVerge,uv -Environment $environment
        Assert (@($p.Blockers).Count -eq 0)
        foreach($key in @('Chrome','PowerShell7','Bitwarden','ClashVerge')) {
            $operation=@($p.Operations | Where-Object Id -eq "package:$key")[0]
            Assert ($operation.Action -eq 'install' -and -not $operation.InstallLocation) $key
        }
        Assert (@($p.Operations | Where-Object Id -eq 'package:uv')[0].InstallLocation -eq 'D:\apps\uv')
    }
    Test 'Each storage role and exact exception is bound to the plan hash' {
        $base=Plan
        foreach ($role in @('Cache','Temp','State','Tools','Projects')) {
            $changed=Clone $settings.Storage
            $changed.Roots.$role = [string]$changed.Roots.$role + '-other'
            Assert ((Plan $changed).PlanHash -cne $base.PlanHash) $role
        }
        $changed=Clone $settings.Storage; $changed.Policy.SystemInstallExceptions=@('PowerShell7')
        Assert ((Plan $changed).PlanHash -cne $base.PlanHash)
    }
    Test 'Another volume under the same drive letter changes plan identity' {
        $base=Plan
        try { $script:binding.VolumeUniqueId='volume-b'; Assert ((Plan).PlanHash -cne $base.PlanHash) } finally { $script:binding.VolumeUniqueId='volume-a' }
    }
    Test 'Unknown observations never become installation requests' {
        try { $script:observationStatus='Unknown'; $p=Plan; $op=@($p.Operations | Where-Object Kind -eq 'package')[0]; Assert ($op.Action -eq 'fail-review' -and @($p.Blockers).Count -eq 0) } finally { $script:observationStatus='Missing' }
    }
    Test 'One uncertain package does not block an independent missing package' {
        try {
            $script:packageStates=@{Notepad3='Unknown';SevenZip='Missing'}
            $p=New-WhinsetPlan -CatalogPath $catalogPath -Storage $settings.Storage -Package Notepad3,SevenZip -Environment $environment
            Assert (@($p.Blockers).Count -eq 0)
            Assert (@($p.Operations | Where-Object Id -eq 'package:Notepad3')[0].Action -eq 'fail-review')
            Assert (@($p.Operations | Where-Object Id -eq 'package:SevenZip')[0].Action -eq 'install')
        } finally { $script:packageStates=@{} }
    }
    Test 'Execute-time discovery accepts WinGet source terms while plain plan remains read-only' {
        $script:probeAgreements.Clear(); $null=Plan
        Assert ($script:probeAgreements.Count -gt 0 -and -not $script:probeAgreements[0])
        $script:probeAgreements.Clear()
        $null=New-WhinsetPlan -CatalogPath $catalogPath -Storage $settings.Storage -Package Notepad3 -Environment $environment -AcceptAgreements
        Assert ($script:probeAgreements.Count -gt 0 -and $script:probeAgreements[0])
    }
    Test 'Confirmed existing software is retained at its observed path and hashed' {
        $base=Plan
        try {
            $script:observationStatus='Installed'; $script:observationPath='D:\apps\existing-notepad\Notepad3.exe'; $script:compliance='Compliant'; $script:reusable=$true
            $p=Plan; $op=@($p.Operations | Where-Object Kind -eq 'package')[0]
            Assert ($op.Action -eq 'none' -and $op.PlannedAction -eq 'none' -and $op.Observation.Path -ceq $script:observationPath)
            Assert ($p.PlanHash -cne $base.PlanHash -and @($p.Blockers).Count -eq 0)
        } finally { $script:observationStatus='Missing'; $script:observationPath=''; $script:compliance='Unknown'; $script:reusable=$false }
    }
    Test 'Existing software on C is preserved without blocking independent work' {
        try {
            $script:observationStatus='Installed'; $script:observationPath='C:\Program Files\Notepad3\Notepad3.exe'; $script:compliance='OutsidePolicy'; $script:reusable=$true
            $p=Plan; Assert ($p.Selection.AlreadyInstalledCount -eq 1 -and @($p.Blockers).Count -eq 0)
            Assert (@($p.Operations | Where-Object Kind -eq 'package')[0].Action -eq 'none')
            Assert (@($p.Operations | Where-Object Kind -eq 'package')[0].Observation.DirectoryCompliance -eq 'OutsidePolicy')
            $explicit=Clone $settings.Storage; $explicit.Policy.SystemInstallExceptions=@('Notepad3')
            Assert (@((Plan $explicit).Blockers).Count -eq 0)
        } finally { $script:observationStatus='Missing'; $script:observationPath=''; $script:compliance='Unknown'; $script:reusable=$false }
    }
    Test 'Blanket and unknown package exceptions are rejected' {
        Reject { New-WhinsetPlan -CatalogPath $catalogPath -Storage $settings.Storage -Package Notepad3 -AllowSystemInstall -Environment $environment } '*exact*'
        $bad=Clone $settings.Storage; $bad.Policy.SystemInstallExceptions=@('TypoPackage')
        Reject { Plan $bad } '*Unknown exact*'
    }
    Test 'Offline templates clearly require live discovery and volume binding' {
        $p=New-WhinsetPlan -CatalogPath $catalogPath -Storage $settings.Storage -Package Notepad3 -Offline -Environment $environment
        Assert (@($p.Request.Storage.Bindings).Count -eq 0 -and @($p.Blockers).Count -ge 1)
        Assert (@($p.Operations | Where-Object { $_.Kind -eq 'package' -and $_.Action -eq 'install' }).Count -eq 0)
    }
    Test 'Serialized split plan reconstructs from allowlisted code without live discovery' {
        $p=Plan; $path=Join-Path $testRoot 'plan.json'; Write-WhinsetJsonFileAtomically -Path $path -Value $p -Depth 60
        $trusted=Get-WhinsetTrustedPlan -PlanPath $path -ExpectedPlanHash $p.PlanHash
        Assert ($trusted.PlanHash -ceq $p.PlanHash -and (Test-WhinsetPlanTrust $trusted).Valid)
    }
    Test 'Storage projection, request and observed path tampering fail trust checks' {
        foreach ($field in @('Projection','Request','Observation','PlannedAction')) {
            $p=Clone (Plan)
            switch ($field) {
                'Projection' { $p.Storage.State='D:\data\wrong-state' }
                'Request' { $p.Request.Storage.Roots.Cache='D:\wrong-cache' }
                'Observation' { @($p.Operations | Where-Object Kind -eq 'package')[0].Observation.Path='C:\wrong.exe' }
                'PlannedAction' { @($p.Operations | Where-Object Kind -eq 'package')[0].PlannedAction='none' }
            }
            Assert (-not (Test-WhinsetPlanTrust $p).Valid) $field
        }
    }
    Test 'Old plan versions cannot be replayed through new engine' {
        $p=Plan; $p.WhinsetVersion='2.2.0'; $path=Join-Path $testRoot 'old-plan.json'; Write-WhinsetJsonFileAtomically -Path $path -Value $p -Depth 60
        Reject { Get-WhinsetTrustedPlan -PlanPath $path -ExpectedPlanHash $p.PlanHash } '*different Whinset version*'
        Assert (-not (Test-WhinsetPlanTrust $p).Valid)
    }
    Test 'Legacy DataRoot compiles with its original directory arrangement' {
        $p=New-WhinsetPlan -CatalogPath $catalogPath -DataRoot 'D:\legacy' -Package Notepad3 -Offline -Environment $environment
        Assert ($p.Storage.Layout -eq 'LegacyDataRoot' -and $p.Storage.Programs -ceq 'D:\legacy\Programs' -and $p.Storage.State -ceq 'D:\legacy\State')
        Assert ($null -eq $p.Request.Storage -and (Test-WhinsetPlanTrust $p).Valid)
    }
    Test 'CLI applies settings defaults and respects explicit false overrides' {
        $json=Invoke-Whinset plan -SettingsPath $settingsPath -Offline -Json
        $p=$json | ConvertFrom-Json
        Assert ($global:LASTEXITCODE -eq 0 -and $p.Request.ConfigureEnvironment -and $p.Request.Packages.Count -eq 6)
        $json=Invoke-Whinset plan -SettingsPath $settingsPath -Package Notepad3 -ConfigureEnvironment:$false -Offline -Json
        $p=$json | ConvertFrom-Json
        Assert ($global:LASTEXITCODE -eq 0 -and -not $p.Request.ConfigureEnvironment -and $p.Request.Packages.Count -eq 1)
    }
    Test 'Missing installed storage settings do not silently select C state' {
        $previous=$env:WHINSET_STORAGE_CONFIG
        try { $env:WHINSET_STORAGE_CONFIG=Join-Path $testRoot 'missing.json'; Reject { Get-WhinsetDefaultStateRoot } '*no system-drive fallback*' } finally { $env:WHINSET_STORAGE_CONFIG=$previous }
    }
    Test 'Retained application disappearing cannot expand the reviewed plan into installation' {
        try {
            $script:observationStatus='Installed'; $script:observationPath='D:\apps\kept\Notepad3.exe'; $script:compliance='Compliant'; $script:reusable=$true
            $p=Plan
            $paths=Get-WhinsetRunPaths -StateRoot (Join-Path $testRoot 'preflight') -PlanHash $p.PlanHash
            $state=New-WhinsetRunState -Plan $p -Environment $environment -Paths $paths
            $script:observationStatus='Missing'; $script:reusable=$false
            function Save-WhinsetRunState { param($State,$Paths) }
            Invoke-WhinsetPackagePreflightRecheck -Plan $p -State $state -Paths $paths
            Assert ((Get-WhinsetOperationRecord -State $state -OperationId 'package:Notepad3').Status -eq 'Blocked')
            Assert (@(Get-WhinsetActionableOperations -Plan $p -State $state | Where-Object Kind -eq 'package').Count -eq 0)
        } finally { $script:observationStatus='Missing'; $script:observationPath=''; $script:compliance='Unknown'; $script:reusable=$false }
    }
    Test 'A failed install at the wrong requested location cannot become success on resume' {
        $p=Plan; $paths=Get-WhinsetRunPaths -StateRoot (Join-Path $testRoot 'wrong-location') -PlanHash $p.PlanHash
        $state=New-WhinsetRunState -Plan $p -Environment $environment -Paths $paths
        $record=Get-WhinsetOperationRecord -State $state -OperationId 'package:Notepad3'; $record.Attempts=1
        try {
            $script:observationStatus='Installed'; $script:observationPath='D:\apps\wrong\Notepad3.exe'; $script:compliance='Compliant'; $script:reusable=$true
            function Assert-WhinsetPackageLocation { param($Key,$Location,$Storage) throw 'Fixture: actual application is outside the exact requested location.' }
            function Save-WhinsetRunState { param($State,$Paths) }
            Invoke-WhinsetPackagePreflightRecheck -Plan $p -State $state -Paths $paths
            Assert ($record.Status -eq 'Blocked' -and $record.RecoveryData.DirectoryCompliance -eq 'WrongRequestedLocation')
        } finally { $script:observationStatus='Missing'; $script:observationPath=''; $script:compliance='Unknown'; $script:reusable=$false }
    }
    Test 'A matching user SID does not permit executing another computer plan' {
        $p=Plan
        function Get-WhinsetMachineIdentity { [pscustomobject]@{ComputerName='ANOTHER-PC';UserSid='S-1-5-21-111'} }
        Reject { Assert-WhinsetSameMachine -Plan $p } '*different computer identity*'
        function Get-WhinsetMachineIdentity { [pscustomobject]@{ComputerName='GENESIS-TEST';UserSid='S-1-5-21-111'} }
        Assert-WhinsetSameMachine -Plan $p
    }
    Test 'Historical state review is read-only and cannot transfer authorization' {
        $stateRoot=Join-Path $testRoot 'history'; $run=Join-Path $stateRoot 'runs/old'
        [void](New-Item -ItemType Directory -Path $run -Force)
        Write-WhinsetJsonFileAtomically -Path (Join-Path $run 'plan.json') -Value @{WhinsetVersion='2.2.0'}
        Write-WhinsetJsonFileAtomically -Path (Join-Path $run 'state.json') -Value @{RunId='old';Status='AwaitingReboot';OriginalUserSid='S-1-5-21-old'}
        $before=Get-WhinsetHashFile (Join-Path $run 'state.json')
        $report=Get-WhinsetMigrationReport -LegacyStateDirectory $stateRoot -Storage $settings.Storage
        Assert ($report.ReadOnly -and -not $report.AuthorizationTransferred -and -not $report.HistoricalRuns[0].ReplayAllowed)
        Assert ($report.HistoricalRuns[0].Version -eq '2.2.0' -and (Get-WhinsetHashFile (Join-Path $run 'state.json')) -ceq $before)
    }
} finally { Remove-Item -LiteralPath $testRoot -Recurse -Force -ErrorAction SilentlyContinue }
Write-Output "$script:passed passed; $script:failed failed; native Windows/UAC/ACL acceptance NOT RUN"
if ($script:failed) { exit 1 }
exit 0
