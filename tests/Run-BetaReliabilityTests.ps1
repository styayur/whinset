#requires -Version 5.1
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
$root = Split-Path $PSScriptRoot -Parent
$script:WhinsetRoot = $root
. (Join-Path $root 'src/Configuration.ps1')
. (Join-Path $root 'src/SetupNewPC.Core.ps1')
Get-ChildItem (Join-Path $root 'src/Whinset') -Filter '*.ps1' | Sort-Object Name | ForEach-Object { . $_.FullName }
. (Join-Path $root 'ui/Whinset.Gui.Model.ps1')

$testRoot = Join-Path ([IO.Path]::GetTempPath()) ('Whinset-beta-rel-' + [guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $testRoot -Force | Out-Null
$results = New-Object Collections.Generic.List[object]
function Assert($Value, [string]$Message = 'Assertion failed') { if (-not $Value) { throw $Message } }
function Reject([scriptblock]$Action, [string]$Pattern = '*') {
    $caught = $false
    try { & $Action | Out-Null } catch { $caught = $true; Assert ($_.Exception.Message -like $Pattern) "Unexpected error: $($_.Exception.Message)" }
    Assert $caught 'Expected rejection'
}
function Test([string]$Name, [scriptblock]$Action) {
    try { & $Action; $results.Add([pscustomobject]@{ Name=$Name; Status='PASS'; Detail='' }); Write-Output "PASS $Name" }
    catch { $results.Add([pscustomobject]@{ Name=$Name; Status='FAIL'; Detail=[string]$_ }); Write-Output "FAIL $Name : $_" }
}

$script:mockMode = 'default'
$script:mockCalls = New-Object 'Collections.Generic.List[object]'
$script:mockSleeps = @()
$script:probeInstalled = $false
$script:probeVersionVerified = $true
$script:probeError = ''
$script:probeMode = 'normal'
$script:probeCalls = 0

function Invoke-WhinsetExternalCommand {
    param([Parameter(Mandatory)][string]$FilePath, [string[]]$ArgumentList = @(), [int]$TimeoutSeconds = 300, [string]$WorkingDirectory = '')
    $script:mockCalls.Add([pscustomobject]@{ FilePath=$FilePath; Arguments=@($ArgumentList) })
    switch ($script:mockMode) {
        'version-anchored' { return [pscustomobject]@{ Success=$true; ExitCode=0; Output="Windows Package Manager`nv1.30.320`nInternal 9.9.9"; Error=''; TimedOut=$false } }
        'version-banner-noise' { return [pscustomobject]@{ Success=$true; ExitCode=0; Output="Build 9.9.9.12345 revision`nv1.28.190`n"; Error=''; TimedOut=$false } }
        'version-fallback' { return [pscustomobject]@{ Success=$true; ExitCode=0; Output="WinGet version: v1.9.25200 (build 42)"; Error=''; TimedOut=$false } }
        'throw-launch' { throw 'network interrupted during winget launch' }
        'hash-mismatch' {
            if (@($ArgumentList)[0] -eq 'source') { return [pscustomobject]@{ Success=$true; ExitCode=0; Output='source updated'; Error=''; TimedOut=$false } }
            return [pscustomobject]@{ Success=$false; ExitCode=-1978335215; Output='hash mismatch'; Error=''; TimedOut=$false }
        }
        'go-version-fail' {
            if (@($ArgumentList) -contains 'version') { return [pscustomobject]@{ Success=$false; ExitCode=1; Output=''; Error='go runtime broken'; TimedOut=$false } }
            return [pscustomobject]@{ Success=$true; ExitCode=0; Output='D:\data\go'; Error=''; TimedOut=$false }
        }
        default { return [pscustomobject]@{ Success=$true; ExitCode=0; Output='ok'; Error=''; TimedOut=$false } }
    }
}
function Test-WhinsetPackageInstalled {
    param($Package, [switch]$AcceptAgreements)
    if ($script:probeMode -eq 'unverified-pinned') {
        $script:probeCalls++
        if ($script:probeCalls -le 1) { return [pscustomobject]@{ Installed=$false; VersionVerified=$false; Error=''; ExitCode=0; Version='' } }
        return [pscustomobject]@{ Installed=$true; VersionVerified=$false; Error=''; ExitCode=0; Version='1.0.0' }
    }
    return [pscustomobject]@{ Installed=$script:probeInstalled; VersionVerified=$script:probeVersionVerified; Error=$script:probeError; ExitCode=0; Version='1.0.0' }
}
function Get-WhinsetPlanStorage { param($Plan) return [pscustomobject]@{ Enabled=$false; Layout='Disabled' } }
function Get-WhinsetPackageLocation { param([string]$Key, $Storage) return '' }
function Start-Sleep { param([int]$Seconds = 0, [double]$Milliseconds = 0) $script:mockSleeps += $Seconds }

$sid = [string](Get-WhinsetMachineIdentity).UserSid
$environment = [pscustomobject]@{
    Caption='Windows 11 deterministic fixture'; OsVersion='10.0.26100'; BuildNumber=26100; ProductType=1; IsWindows11=$true
    PowerShellVersion='5.1'; PowerShellEdition='Desktop'; Is64BitProcess=$true; Architecture='x64'
    IsAdministrator=$false; ComputerName=$env:COMPUTERNAME; UserSid=$sid
    UserProfile=$env:USERPROFILE; LocalAppData=$env:LOCALAPPDATA; Temp=$testRoot
    WingetAvailable=$true; WingetVersion='1.9.0'; WingetVersionOk=$true; PendingReboot=@(); Blockers=@(); Warnings=@(); BootId='boot-1'
}
$catalogPath = Join-Path $root 'config/packages.json'
$plan = New-WhinsetPlan -CatalogPath $catalogPath -Profile Minimal -Offline -Environment $environment

function New-MockPackageRun([int]$MaxAttempts = 2) {
    $context = Get-WhinsetRunContext -Plan $plan -Environment $environment -StateRoot (Join-Path $testRoot ([guid]::NewGuid().ToString('N')))
    $localPlan = ($plan | ConvertTo-Json -Depth 30 | ConvertFrom-Json)
    $localPlan.Execution.MaxAttempts = $MaxAttempts
    $op = $localPlan.Operations | Where-Object { $_.Kind -eq 'package' } | Select-Object -First 1
    $op | Add-Member -NotePropertyName Action -NotePropertyValue 'install' -Force
    $script:probeInstalled = $false
    $script:probeVersionVerified = $true
    $script:probeError = ''
    $script:mockCalls.Clear()
    $script:mockSleeps = @()
    return [pscustomobject]@{ Plan=$localPlan; State=$context.State; Operation=$op; Paths=$context.Paths }
}

try {
    Test 'WinGet install argument matrix pins flags and Miniforge/Rustup special handling' {
        $mf = [pscustomobject]@{ Key='Miniforge'; Id='CondaForge.Miniforge3'; Source='winget'; Version='24.7.1'; VersionPolicy='pinned'; Scope='machine'; Architecture='x64' }
        $a1 = @(Get-WhinsetWingetInstallArguments -Package $mf -InstallLocation 'D:\apps\miniforge3')
        Assert ($a1 -contains '--custom') 'Miniforge needs --custom'
        Assert ($a1 -contains '/RegisterPython=0 /AddToPath=0') 'Miniforge must disable PATH/Python registration'
        Assert ($a1 -contains '--version' -and $a1 -contains '24.7.1') 'Pinned version missing'
        Assert ($a1 -contains '--scope' -and $a1 -contains '--architecture' -and $a1 -contains '--location') 'Scope/arch/location flags missing'

        $ru = [pscustomobject]@{ Key='Rustup'; Id='Rustlang.Rustup'; Source='winget'; Version=''; VersionPolicy='latest'; Scope='auto'; Architecture='auto' }
        $a2 = @(Get-WhinsetWingetInstallArguments -Package $ru -InstallLocation 'D:\apps\rustup')
        Assert ($a2 -notcontains '--location') 'Rustup must not receive --location'
        Assert ($a2 -notcontains '--version') 'Empty version must omit --version'
        Assert ($a2 -notcontains '--scope') 'auto scope must omit --scope'
        foreach ($list in @($a1, $a2)) {
            foreach ($bad in @('--force','--ignore-security-hash','uninstall')) { Assert ($list -notcontains $bad) "Forbidden flag $bad" }
        }
    }

    Test 'Get-WhinsetWingetVersion prefers anchored version line over banner numbers' {
        $script:mockMode = 'version-banner-noise'
        $v = Get-WhinsetWingetVersion
        Assert ($v.Available -and $v.Version -eq '1.28.190') "Expected 1.28.190, got $($v.Version)"
        $script:mockMode = 'version-anchored'
        $v2 = Get-WhinsetWingetVersion
        Assert ($v2.Version -eq '1.30.320') "Expected 1.30.320, got $($v2.Version)"
        $script:mockMode = 'version-fallback'
        $v3 = Get-WhinsetWingetVersion
        Assert ($v3.Version -eq '1.9.25200') "Expected fallback 1.9.25200, got $($v3.Version)"
        $script:mockMode = 'default'
    }

    Test 'Retry loop backs off on launcher exceptions and never disables safety flags' {
        $script:mockMode = 'throw-launch'
        $r1 = New-MockPackageRun -MaxAttempts 3
        $res = Invoke-WhinsetPackageOperation -Plan $r1.Plan -State $r1.State -Operation $r1.Operation -Paths $r1.Paths
        Assert ($res.Status -eq 'Failed') "Expected Failed, got $($res.Status)"
        Assert ($script:mockSleeps.Count -eq 2 -and $script:mockSleeps[0] -eq 3 -and $script:mockSleeps[1] -eq 6) "Unexpected backoff sleeps: $($script:mockSleeps -join ',')"
        $installCalls = @($script:mockCalls | Where-Object { $_.Arguments[0] -eq 'install' })
        Assert ($installCalls.Count -eq 3) "Expected 3 install attempts, got $($installCalls.Count)"
        foreach ($c in $installCalls) { Assert ($c.Arguments -notcontains '--force' -and $c.Arguments -notcontains '--ignore-security-hash') }
        $script:mockMode = 'default'
    }

    Test 'Exit code 0 without version/identity verification maps to InstalledUnverified or InstallFailed' {
        $run = New-MockPackageRun -MaxAttempts 1
        $run.Operation.VersionPolicy = 'pinned'
        $run.Operation.Version = '9.9.9'
        $script:probeMode = 'unverified-pinned'
        $script:probeCalls = 0
        $res = Invoke-WhinsetPackageOperation -Plan $run.Plan -State $run.State -Operation $run.Operation -Paths $run.Paths
        Assert ($res.Status -eq 'Failed' -and $res.Phase -eq 'Verification' -and $res.VerificationStatus -eq 'Failed') "Expected verification failure, got $($res.Status)/$($res.Phase)"
        Assert ((Get-WhinsetContractItemState -Status $res.Status -InstallationStatus $res.InstallationStatus -VerificationStatus $res.VerificationStatus) -eq 'InstalledUnverified')

        $run2 = New-MockPackageRun -MaxAttempts 1
        $script:probeMode = 'normal'
        $script:probeInstalled = $false
        $script:probeVersionVerified = $true
        $res2 = Invoke-WhinsetPackageOperation -Plan $run2.Plan -State $run2.State -Operation $run2.Operation -Paths $run2.Paths
        Assert ($res2.Status -eq 'Failed' -and $res2.Phase -eq 'Verification') "Exit 0 with still-missing package must fail verification: $($res2.Status)/$($res2.Phase)"
        Assert ((Get-WhinsetContractItemState -Status $res2.Status -InstallationStatus $res2.InstallationStatus -VerificationStatus $res2.VerificationStatus) -eq 'InstallFailed')
        $script:probeMode = 'normal'
    }

    Test 'Hash mismatch refreshes winget source once and never retries bypass' {
        $script:mockMode = 'hash-mismatch'
        $run = New-MockPackageRun -MaxAttempts 3
        $res = Invoke-WhinsetPackageOperation -Plan $run.Plan -State $run.State -Operation $run.Operation -Paths $run.Paths
        Assert ($res.Status -eq 'Failed') "Expected hash mismatch failure, got $($res.Status)"
        $refreshCalls = @($script:mockCalls | Where-Object { $_.Arguments[0] -eq 'source' })
        $installCalls = @($script:mockCalls | Where-Object { $_.Arguments[0] -eq 'install' })
        Assert ($refreshCalls.Count -eq 1) "Expected exactly one source refresh, got $($refreshCalls.Count)"
        Assert ($installCalls.Count -eq 2) "Expected initial + one post-refresh install, got $($installCalls.Count)"
        foreach ($c in $installCalls) { Assert ($c.Arguments -notcontains '--ignore-security-hash' -and $c.Arguments -notcontains '--force') }
        $script:mockMode = 'default'
    }

    Test 'Reboot exit code maps to AwaitingReboot and AwaitingRestart contract state' {
        $script:mockMode = 'default'
        $run = New-MockPackageRun -MaxAttempts 1
        # Override per-test via local child scope function
        & {
            function Invoke-WhinsetExternalCommand { param($FilePath, $ArgumentList, $TimeoutSeconds, $WorkingDirectory)
                return [pscustomobject]@{ Success=$false; ExitCode=3010; Output='reboot needed'; Error=''; TimedOut=$false }
            }
            $script:childRes = Invoke-WhinsetPackageOperation -Plan $run.Plan -State $run.State -Operation $run.Operation -Paths $run.Paths
        }
        Assert ($script:childRes.Status -eq 'AwaitingReboot' -and $script:childRes.RebootRequired) "Expected AwaitingReboot, got $($script:childRes.Status)"
        Assert ((Get-WhinsetContractItemState -Status $script:childRes.Status) -eq 'AwaitingRestart')
    }

    Test 'Java PATH merge removes old JDK bin and appends new JDK bin once to both user and machine lists' {
        $newBin = 'D:\apps\runtimes\jdk-21\bin'
        $oldHomes = @('C:\Program Files\Microsoft\jdk-21', 'D:\old\java17\')
        $machine = @(Merge-WhinsetJavaBinPathEntries -ExistingPath 'C:\Windows\System32;C:\Program Files\Microsoft\jdk-21\bin;C:\tools' -OldHomes $oldHomes -NewBin $newBin)
        $user = @(Merge-WhinsetJavaBinPathEntries -ExistingPath 'D:\old\java17\bin;D:\userbin' -OldHomes $oldHomes -NewBin $newBin)
        Assert ($machine -notcontains 'C:\Program Files\Microsoft\jdk-21\bin') "Old machine JDK bin not removed: $($machine -join ';')"
        Assert ($user -notcontains 'D:\old\java17\bin') "Old user JDK bin not removed: $($user -join ';')"
        Assert ($machine[-1] -ceq $newBin -and $user[-1] -ceq $newBin) 'New JDK bin must be appended to both Machine and User PATH lists.'
        $again = @(Merge-WhinsetJavaBinPathEntries -ExistingPath ($user -join ';') -OldHomes $oldHomes -NewBin $newBin.ToUpperInvariant())
        Assert ($again.Count -eq $user.Count) 'Merge must be idempotent and case-insensitively deduplicated.'
    }

    Test 'Go operation fails verification when go version fails' {
        $fakeBin = Join-Path $testRoot 'fake-go-bin'
        New-Item -ItemType Directory -Path $fakeBin -Force | Out-Null
        [IO.File]::WriteAllText((Join-Path $fakeBin 'go.exe'), '')
        $priorPath = $env:PATH
        $env:PATH = $fakeBin + ';' + $env:PATH
        $script:mockMode = 'go-version-fail'
        try {
            $r = Invoke-WhinsetGoOperation -Plan $plan
            Assert ($r.Status -eq 'Failed' -and $r.Phase -eq 'Verification' -and $r.InstallationStatus -eq 'Installed' -and $r.VerificationStatus -eq 'Failed') "Go verification failure misreported: $($r.Status)"
        } finally {
            $env:PATH = $priorPath
            $script:mockMode = 'default'
        }
    }

    Test 'Microsoft signer subject check anchors full organization or CN token' {
        Assert (Test-WhinsetMicrosoftSignerSubject -Subject 'CN=Microsoft Corporation, O=Microsoft Corporation, L=Redmond, S=Washington, C=US')
        Assert (Test-WhinsetMicrosoftSignerSubject -Subject 'O=Microsoft Corporation')
        Assert (Test-WhinsetMicrosoftSignerSubject -Subject 'CN=Contoso, O=Microsoft Corporation')
        Assert (-not (Test-WhinsetMicrosoftSignerSubject -Subject 'CN=Microsoft Corporation Fraud, O=Evil Corp'))
        Assert (-not (Test-WhinsetMicrosoftSignerSubject -Subject 'O=Microsoft Corporation Fraud'))
        Assert (-not (Test-WhinsetMicrosoftSignerSubject -Subject 'CN=Contoso'))
        Assert (-not (Test-WhinsetMicrosoftSignerSubject -Subject ''))
    }

    Test 'Help topics version, install-cli, exit-codes and automation render and CLI -Help exits 0' {
        foreach ($t in @('version','install-cli','exit-codes','automation')) {
            $h = Show-WhinsetHelp -Topic $t
            Assert (-not [string]::IsNullOrWhiteSpace($h)) "Help topic $t empty"
        }
        Assert ((Show-WhinsetHelp -Topic 'exit-codes') -match '3010')
        $whinsetPs1 = Join-Path $root 'whinset.ps1'
        foreach ($cmd in @(@('version','-Help'), @('install-cli','-Help'))) {
            $outFile = Join-Path $testRoot ('help-' + $cmd[0] + '.out')
            $errFile = Join-Path $testRoot ('help-' + $cmd[0] + '.err')
            $p = Start-Process -FilePath 'powershell.exe' -ArgumentList (@('-NoLogo','-NoProfile','-ExecutionPolicy','Bypass','-File',$whinsetPs1) + $cmd) -PassThru -Wait -WindowStyle Hidden -RedirectStandardOutput $outFile -RedirectStandardError $errFile
            Assert ($p.ExitCode -eq 0) "help -Help for $($cmd[0]) exited $($p.ExitCode): $([IO.File]::ReadAllText($errFile))"
        }
        $uOut = Join-Path $testRoot 'help-unknown.out'
        $uErr = Join-Path $testRoot 'help-unknown.err'
        $pu = Start-Process -FilePath 'powershell.exe' -ArgumentList @('-NoLogo','-NoProfile','-ExecutionPolicy','Bypass','-File',$whinsetPs1,'help','nonexistent-topic-xyz') -PassThru -Wait -WindowStyle Hidden -RedirectStandardOutput $uOut -RedirectStandardError $uErr
        Assert ($pu.ExitCode -eq 2) "Unknown help topic must exit 2, got $($pu.ExitCode)"
    }

    Test 'CLI exit codes match documented contract constants' {
        $codes = $script:WhinsetExitCodes
        Assert ($codes.Success -eq 0 -and $codes.OperationFailed -eq 1 -and $codes.InvalidInput -eq 2 -and $codes.Canceled -eq 3 -and $codes.ElevationDenied -eq 4 -and $codes.Unhealthy -eq 5 -and $codes.RebootRequired -eq 3010) "Unexpected exit code table: $($codes | ConvertTo-Json -Compress)"
    }

    Test 'Settings JSON Schema is well-formed and validates on PowerShell 7' {
        $schemaPath = Join-Path $root 'config/settings.schema.json'
        $schemaText = [IO.File]::ReadAllText($schemaPath)
        $schema = $schemaText | ConvertFrom-Json
        Assert ($schema.additionalProperties -eq $false) 'Top-level additionalProperties must be false'
        Assert (@($schema.required) -contains 'Storage' -and @($schema.required) -contains 'Selection') 'Schema must require Storage and Selection'
        Assert (@($schema.'$defs'.rootPath.type) -contains 'string')
        if ($PSVersionTable.PSVersion.Major -ge 7) {
            $genesisRaw = [IO.File]::ReadAllText((Join-Path $root 'config/genesis.json'))
            Assert ($genesisRaw | Test-Json -Schema $schemaText -ErrorAction SilentlyContinue) 'config/genesis.json must pass its published JSON Schema.'
            $bad = $genesisRaw | ConvertFrom-Json
            $bad.Storage.Layout = 'splitroots'
            Assert (-not (($bad | ConvertTo-Json -Depth 20) | Test-Json -Schema $schemaText -ErrorAction SilentlyContinue)) 'Lowercase layout must be rejected by schema enum.'
            $bad2 = $genesisRaw | ConvertFrom-Json
            $bad2.Selection.PSObject.Properties.Remove('ConfigureEnvironment')
            Assert (-not (($bad2 | ConvertTo-Json -Depth 20) | Test-Json -Schema $schemaText -ErrorAction SilentlyContinue)) 'Missing ConfigureEnvironment must fail schema validation.'
        }
    }

    Test 'Genesis settings runtime validation rejects extra fields, bad keys and bad Python versions' {
        $genesisPath = Join-Path $root 'config/genesis.json'
        $base = Read-WhinsetGenesisJson -Path $genesisPath
        $ok = ConvertTo-WhinsetGenesisSettings -Value $base
        Assert (@($ok.Selection.Packages).Count -gt 0)

        $b1 = Read-WhinsetGenesisJson -Path $genesisPath
        $b1.Selection | Add-Member -NotePropertyName ExtraField -NotePropertyValue 1
        Reject { ConvertTo-WhinsetGenesisSettings -Value $b1 } '*'

        $b2 = Read-WhinsetGenesisJson -Path $genesisPath
        $b2.Selection.Packages = @('-evil')
        Reject { ConvertTo-WhinsetGenesisSettings -Value $b2 } '*'

        $b3 = Read-WhinsetGenesisJson -Path $genesisPath
        $b3.Selection.PythonVersion = '2.7'
        Reject { ConvertTo-WhinsetGenesisSettings -Value $b3 } '*'
    }

    Test 'Preset document round-trips through JSON and Genesis validator and export enforces .json' {
        $preset = Get-WhinsetGuiPresetDocument -PackageKeys @('Git','Notepad3')
        Assert ($preset.PSObject.Properties.Name.Count -eq 4) 'Preset must only contain Genesis-allowed top-level properties.'
        $round = $preset | ConvertTo-Json -Depth 20 | ConvertFrom-Json
        $checked = ConvertTo-WhinsetGenesisSettings -Value $round
        Assert ((@($checked.Selection.Packages) -join ',') -ceq 'Git,Notepad3' -or (@($checked.Selection.Packages).Count -eq 2))

        $outPath = Join-Path $testRoot 'presets\preset.json'
        $written = Export-WhinsetGuiPreset -Document $preset -DestinationPath $outPath
        $bytes = [IO.File]::ReadAllBytes($written)
        Assert (-not ($bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF)) 'Preset JSON must be UTF-8 without BOM.'
        $fromDisk = ConvertTo-WhinsetGenesisSettings -Value (Get-Content -LiteralPath $written -Raw -Encoding UTF8 | ConvertFrom-Json)
        Assert (@($fromDisk.Selection.Packages).Count -eq 2)
        Reject { Export-WhinsetGuiPreset -Document $preset -DestinationPath (Join-Path $testRoot 'preset.txt') } '*.json*'
        Reject { Get-WhinsetGuiPresetDocument -PackageKeys @('Git','git') } '*Duplicate*'
        Reject { Get-WhinsetGuiPresetDocument -PackageKeys @() } '*'
    }

    Test 'GUI package filter, event progress and contract summary models behave deterministically' {
        $rows = @(
            [pscustomobject]@{ Key='Git'; Name='Git'; StatusText='Missing' },
            [pscustomobject]@{ Key='Notepad3'; Name='Notepad3'; StatusText='Installed' },
            [pscustomobject]@{ Key='Weird.Name'; Name='Other Tool'; StatusText='Unknown' }
        )
        Assert (@($rows | Where-Object { Test-WhinsetGuiPackageFilter -Row $_ -Filter 'Default' }).Count -eq 2)
        Assert (@($rows | Where-Object { Test-WhinsetGuiPackageFilter -Row $_ -Filter 'Installed' }).Count -eq 1)
        Assert (@($rows | Where-Object { Test-WhinsetGuiPackageFilter -Row $_ -Filter 'NotInstalled' }).Count -eq 2)
        Assert (@($rows | Where-Object { Test-WhinsetGuiPackageFilter -Row $_ -Text 'other' }).Count -eq 1)

        $events = @(
            [pscustomobject]@{ Event='package.started'; OperationId='op1' },
            [pscustomobject]@{ Event='package.started'; OperationId='op2' },
            [pscustomobject]@{ Event='package.completed'; OperationId='op1' },
            [pscustomobject]@{ Event='elevation.denied' }
        )
        $ep = Get-WhinsetGuiEventProgress -Events $events
        Assert ($ep.StartedCount -eq 2 -and $ep.CompletedCount -eq 1 -and $ep.FinishedCount -eq 1 -and $ep.Indeterminate -and $ep.BannerText -match 'UAC')

        $items = @(
            [pscustomobject]@{ State='Verified' }, [pscustomobject]@{ State='Verified' },
            [pscustomobject]@{ State='AwaitingRestart' }, [pscustomobject]@{ State='InstallFailed' }
        )
        $cs = Get-WhinsetGuiContractSummary -Items $items -ExitCode 3010 -Status 'RestartRequired'
        Assert ($cs.RestartRequired -and -not $cs.Ok -and $cs.Counts.Verified -eq 2 -and $cs.Counts.AwaitingRestart -eq 1 -and $cs.SummaryText -match 'Verified 2')
        Assert ((Get-WhinsetGuiContractSummary -Items $items -ExitCode 4).ElevationDenied)
    }
    Test 'Bootstrap generator and manifest honor release asset suffix without weakening URL pinning' {
        if (-not (Get-Command New-WhinsetBootstrapFile -ErrorAction SilentlyContinue)) {
            . (Join-Path $script:WhinsetRoot 'scripts/Bootstrap.ps1')
        }
        $sha = 'a' * 64
        $bPath = Join-Path $testRoot 'beatwin-beta.txt'
        $null = New-WhinsetBootstrapFile -TemplatePath (Join-Path $script:WhinsetRoot 'bootstrap/beatwin.template.txt') -Version 'v3.0.0-beta.1' -Sha256 $sha -OutputPath $bPath -AssetSuffix '-windows'
        $m = Get-WhinsetBootstrapManifest -Path $bPath
        Assert ($m.AssetUrl -eq 'https://github.com/styayur/whinset/releases/download/v3.0.0-beta.1/Whinset-v3.0.0-beta.1-windows.zip') "Unexpected asset url: $($m.AssetUrl)"
        foreach ($bad in @(
            'https://github.com/styayur/whinset/releases/download/v3.0.0-alpha.1/Whinset-v3.0.0-alpha.1.zip',
            'https://github.com/styayur/whinset/releases/download/v3.0.0-beta.1/Whinset-v3.0.0-beta.1.zip?x=1',
            'https://evil.example.com/styayur/whinset/releases/download/v3.0.0-beta.1/Whinset-v3.0.0-beta.1.zip',
            'https://github.com/styayur/whinset/releases/download/v3.0.0-beta.1/Whinset-v3.0.0-beta.1-.zip',
            'https://github.com/styayur/whinset/releases/download/v3.0.0-beta.1/Whinset-other.zip'
        )) {
            $pBad = Join-Path $testRoot ('beatwin-bad-' + [guid]::NewGuid().ToString('N') + '.txt')
            [IO.File]::WriteAllText($pBad, ($m.Text.Replace($m.AssetUrl, $bad)), (New-Object Text.UTF8Encoding($false)))
            $threw = $false
            try { $null = Get-WhinsetBootstrapManifest -Path $pBad } catch { $threw = $true }
            Assert $threw "Unsafe URL accepted: $bad"
        }
    }
    Test 'Legacy transcript redaction mirrors credential shapes before raw log persistence' {
        $sample = @(
            'Authorization: Bearer abc123.def456',
            'password=hunter2 secret: "s3cr3t" api_key=AKIAABCDEFGHIJKLMNOP',
            '{"token":"eyJhbGciOiJIUzI1NiJ9.eyJzdWIiOiIxMjM0NTY3ODkwIn0.dozjgNryP4J3jVmNHl0w5NLg"}',
            'ghp_abcdefghijklmnopqrstuvwxyz0123456789 github_pat_11aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa sk-abcdefghijklmnopqrstuvwx'
        ) -join [Environment]::NewLine
        $clean = Protect-SetupNewPCLogText -Text $sample
        foreach ($secret in @('hunter2','s3cr3t','AKIAABCDEFGHIJKLMNOP','dozjgNryP4J3jVmNHl0w5NLg','ghp_abcdefghijklmnopqrstuvwxyz','github_pat_11aaaa','sk-abcdefghijklmnopqrstuvwx','abc123.def456')) {
            Assert (-not $clean.Contains($secret)) "Secret survived SetupNewPC redaction: $secret"
        }
        Assert ($clean.Contains('[REDACTED]')) 'Expected redaction marker'
        $benign = 'winget install 7zip.7zip --silent; D:\\apps kept'
        Assert ((Protect-SetupNewPCLogText -Text $benign) -ceq $benign) 'Benign text must pass through unchanged'
        Assert ([string]::IsNullOrEmpty((Protect-SetupNewPCLogText -Text $null)))
    }

    Test 'Raw environment entries keep expandable tokens and value kind; oversized writes are refused' {
        Reject { Set-WhinsetRawEnvironmentEntry -Scope User -Name 'WHINSET_TEST_OVERSIZED' -Value ('a' * 32768) } '*32767*'
        if ($env:OS -ne 'Windows_NT') { return }
        $name = 'WHINSET_REL_TEST_' + [guid]::NewGuid().ToString('N').Substring(0, 8)
        try {
            Set-WhinsetRawEnvironmentEntry -Scope User -Name $name -Value '%USERPROFILE%\\tools' -Kind ExpandString
            $raw = Get-WhinsetRawEnvironmentEntry -Scope User -Name $name
            Assert ($raw.Value -ceq '%USERPROFILE%\\tools') "Expandable token was expanded on read: $($raw.Value)"
            Assert ($raw.Kind -eq 'ExpandString') "REG_EXPAND_SZ kind lost: $($raw.Kind)"
            Set-WhinsetRawEnvironmentEntry -Scope User -Name $name -Value 'C:\\literal\\path' -Kind String
            $raw2 = Get-WhinsetRawEnvironmentEntry -Scope User -Name $name
            Assert ($raw2.Kind -eq 'String' -and $raw2.Value -ceq 'C:\\literal\\path') "REG_SZ round-trip broken: $($raw2.Kind)/$($raw2.Value)"
        } finally {
            $baseKey = [Microsoft.Win32.RegistryKey]::OpenBaseKey([Microsoft.Win32.RegistryHive]::CurrentUser, [Microsoft.Win32.RegistryView]::Default)
            try {
                $envKey = $baseKey.OpenSubKey('Environment', $true)
                if ($envKey) { try { $envKey.DeleteValue($name, $false) } finally { $envKey.Close() } }
            } finally { $baseKey.Close() }
        }
    }

} finally {
    $script:mockMode = 'default'
    if (Test-Path -LiteralPath $testRoot) { Remove-Item -LiteralPath $testRoot -Recurse -Force -ErrorAction SilentlyContinue }
}
$passed = @($results | Where-Object { $_.Status -eq 'PASS' }).Count
$failed = @($results | Where-Object { $_.Status -eq 'FAIL' }).Count
Write-Output ("Beta reliability tests: {0} passed, {1} failed" -f $passed, $failed)
if ($failed -gt 0) { exit 1 }
exit 0
