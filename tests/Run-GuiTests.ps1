#requires -Version 5.1
# GUI model, XAML and GUI/CLI consistency tests. No real installers, UAC prompts or user settings mutations are used.
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
$root = Split-Path $PSScriptRoot -Parent
$testRoot = Join-Path ([IO.Path]::GetTempPath()) ('Whinset-gui-tests-' + [guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $testRoot -Force | Out-Null
$script:oldMutexName = $env:WHINSET_MUTEX_NAME
$script:oldStateRoot = $env:WHINSET_STATE_ROOT
$script:oldStorageConfig = $env:WHINSET_STORAGE_CONFIG
$env:WHINSET_MUTEX_NAME = 'Local\Whinset-gui-tests-' + $PID + '-' + [guid]::NewGuid().ToString('N')
$script:passed = 0
$script:failed = 0
$script:skipped = 0
$script:isWindowsHost = [Environment]::OSVersion.Platform -eq [PlatformID]::Win32NT
. (Join-Path $root 'ui/Whinset.Gui.Model.ps1')
function Assert($Condition, [string]$Message = 'Assertion failed') { if (-not $Condition) { throw $Message } }
function Assert-Throws([scriptblock]$Action, [string]$Pattern = '*') {
    $caught = $false
    try { & $Action | Out-Null } catch { $caught = $true; Assert ($_.Exception.Message -like $Pattern) "Unexpected error: $_" }
    Assert $caught 'Expected an exception'
}
function Test([string]$Name, [scriptblock]$Action) {
    try { & $Action; $script:passed++; Write-Output "PASS $Name" }
    catch {
        if ($_.Exception.Data.Contains('WhinsetTestSkip')) {
            $script:skipped++; Write-Output "SKIP $Name : $($_.Exception.Message)"
        } else {
            $script:failed++; Write-Output "FAIL $Name : $_`n$($_.ScriptStackTrace)"
        }
    }
}
function Skip-Test([string]$Reason) {
    $exception = New-Object InvalidOperationException($Reason)
    $exception.Data['WhinsetTestSkip'] = $true
    throw $exception
}
function Write-TestUtf8([string]$Path, [string]$Text, [bool]$Bom = $false) {
    [IO.File]::WriteAllText($Path, $Text, (New-Object Text.UTF8Encoding($Bom)))
}

try {
    $viewPath = Join-Path $root 'ui/Whinset.Gui.ps1'
    $modelPath = Join-Path $root 'ui/Whinset.Gui.Model.ps1'
    $xamlPath = Join-Path $root 'ui/Whinset.Gui.xaml'
    $launcherPath = Join-Path $root 'Whinset-GUI.cmd'

    Test 'Selection presets are strict data, distinct from settings and combined by catalog groups' {
        $catalog=Get-WhinsetGuiCatalog (Join-Path $root 'config/packages.json')
        $descriptions=Get-Content (Join-Path $root 'ui/descriptions.json') -Encoding UTF8 -Raw | ConvertFrom-Json
        foreach ($key in $catalog.Packages.Key) { Assert ($descriptions.$key.Split('|').Count -eq 2) $key }
        Assert ('Git' -in @(Get-WhinsetGuiProfileKeys $catalog developer))
        Assert ('SevenZip' -in @(Get-WhinsetGuiProfileKeys $catalog minimal))
        $dest=Join-Path $testRoot 'selection.json'
        Save-WhinsetSelectionPreset $dest @('Git','uv')
        Assert ((@(Read-WhinsetSelectionPreset $dest $catalog) -join ',') -eq 'Git,uv')
        foreach ($bad in @('["Git","Git"]','["Unlisted"]','"Git"','["Git"],"Command":"bad"')) {
            Write-TestUtf8 $dest ('{"SchemaVersion":1,"Packages":'+$bad+'}')
            Assert-Throws { Read-WhinsetSelectionPreset $dest $catalog }
        }
        $summary=Get-WhinsetGuiContractSummary -FailureReason 'sensitive' -LogPath 'private' -Items @([pscustomobject]@{State='InstallFailed'})
        $text=Get-WhinsetGuiDiagnostics $summary
        Assert ($text -notmatch 'sensitive|private' -and ($text|ConvertFrom-Json).Counts.InstallFailed -eq 1)
    }

    Test 'Consent changes with actions, warnings and location but tolerates fresh run identity' {
        Import-Module (Join-Path $root 'src/Whinset.psd1') -Force
        & (Get-Module Whinset) {
            $p=[pscustomobject]@{ Identity=[ordered]@{SessionId='a';Request='D:\apps'}; Summary=@{}; Warnings=@(); Blockers=@()
                Operations=@([pscustomobject]@{Id='Git';Action='none';InventoryStatus='Installed'}) }
            $h=Get-WhinsetReviewHash $p
            $p.Identity.SessionId='b'
            if ($h -ne (Get-WhinsetReviewHash $p)) { throw 'Session affects consent' }
            $p.Identity.Request='E:\apps'
            if ($h -eq (Get-WhinsetReviewHash $p)) { throw 'Storage ignored' }
            $p.Identity.Request='D:\apps'
            $p.Operations[0].Action='install'
            if ($h -eq (Get-WhinsetReviewHash $p)) { throw 'Action ignored' }
            $p.Operations[0].Action='none'
            $p.Warnings=@('changed')
            if ($h -eq (Get-WhinsetReviewHash $p)) { throw 'Warning ignored' }
        }
    }

    Test 'GUI view and model scripts parse without errors' {
        foreach ($path in @($viewPath, $modelPath)) {
            $tokens = $null; $errors = $null
            [void][System.Management.Automation.Language.Parser]::ParseFile($path, [ref]$tokens, [ref]$errors)
            Assert ($errors.Count -eq 0) "Parse errors in ${path}: $($errors | Out-String)"
        }
    }

    Test 'GUI view drives whinset.ps1 through the CLI and never imports the module' {
        $viewText = Get-Content -LiteralPath $viewPath -Raw -Encoding UTF8
        Assert ($viewText -notmatch 'Import-Module') 'View must not import Whinset.psm1 directly'
        Assert ($viewText.Contains('whinset.ps1')) 'View should reference whinset.ps1 CLI entrypoint'
        Assert ($viewText.Contains('$script:UiTimer.Start()')) 'The stale-review timer must actually start'
        Assert ($viewText.Contains('events.jsonl')) 'View should tail the events.jsonl realtime protocol'
        $modelText = Get-Content -LiteralPath $modelPath -Raw -Encoding UTF8
        Assert ($modelText -notmatch 'XamlReader|PresentationFramework') 'Model must stay free of WPF dependencies'
    }

    Test 'Launcher script targets Windows PowerShell with STA and the GUI entrypoint' {
        Assert (Test-Path -LiteralPath $launcherPath) 'Whinset-GUI.cmd missing'
        $cmd = Get-Content -LiteralPath $launcherPath -Raw
        Assert ($cmd -match '-STA') 'Launcher must request -STA'
        Assert ($cmd.Contains('ui\Whinset.Gui.ps1')) 'Launcher must run ui\Whinset.Gui.ps1'
    }

    Test 'XAML is well-formed and free of inline code-behind attributes' {
        $xamlText = [IO.File]::ReadAllText($xamlPath, (New-Object Text.UTF8Encoding($false)))
        [void][xml]$xamlText
        foreach ($token in @('Click=', 'TextChanged=', 'MouseDoubleClick=', 'x:Class')) {
            Assert (-not $xamlText.Contains($token)) "XAML must not contain $token (handlers belong in the view script)"
        }
    }

    Test 'XAML loads via XamlReader and exposes every control referenced by the view' {
        if (-not $script:isWindowsHost) { Skip-Test 'WPF requires Windows' }
        if ([Threading.Thread]::CurrentThread.GetApartmentState() -ne 'STA') { Skip-Test 'XamlReader.Load requires an STA thread' }
        Add-Type -AssemblyName WindowsBase, PresentationFramework, PresentationCore
        $xamlText = [IO.File]::ReadAllText($xamlPath, (New-Object Text.UTF8Encoding($false)))
        $window = [System.Windows.Markup.XamlReader]::Load((New-Object System.Xml.XmlNodeReader ([xml]$xamlText)))
        $viewText = Get-Content -LiteralPath $viewPath -Raw -Encoding UTF8
        $match = [regex]::Match($viewText, "foreach \(\`$name in @\(([^)]+)\)\)")
        Assert $match.Success 'Could not find control name list in view'
        $names = @($match.Groups[1].Value -split ',' | ForEach-Object { $_.Trim().Trim("'") })
        Assert ($names.Count -ge 25) "Expected at least 25 named controls, found $($names.Count)"
        foreach ($name in $names) {
            Assert ($null -ne $window.FindName($name)) "Control $name missing from loaded XAML"
        }
    }

    Test 'Catalog loads schema 2 with the six default packages' {
        $raw = Get-Content -LiteralPath (Join-Path $root 'config/packages.json') -Raw -Encoding UTF8 | ConvertFrom-Json
        $catalog = Get-WhinsetGuiCatalog -Path (Join-Path $root 'config/packages.json')
        Assert ($catalog.SchemaVersion -eq 2) 'SchemaVersion'
        Assert ($catalog.Packages.Count -eq @($raw.Packages).Count) 'Package count mismatch'
        Assert ($catalog.Packages.Count -ge 6) 'Catalog too small'
        foreach ($key in @('Notepad3','SevenZip','Git','GitHubCLI','fnm','uv')) {
            Assert (@($catalog.Packages | Where-Object { $_.Key -eq $key }).Count -eq 1) "Default package $key missing"
        }
    }

    Test 'Catalog rejects unsupported schema versions' {
        $bad = Join-Path $testRoot 'bad-catalog.json'
        Write-TestUtf8 $bad '{"SchemaVersion":99,"Packages":[]}'
        Assert-Throws { Get-WhinsetGuiCatalog -Path $bad } '*Unsupported catalog schema*'
    }

    Test 'Settings path resolution honors WHINSET_STORAGE_CONFIG then WHINSET_STATE_ROOT' {
        try {
            $env:WHINSET_STORAGE_CONFIG = Join-Path $testRoot 'custom.json'
            $env:WHINSET_STATE_ROOT = Join-Path $testRoot 'state'
            Assert ((Get-WhinsetGuiSettingsPath) -eq $env:WHINSET_STORAGE_CONFIG) 'WHINSET_STORAGE_CONFIG priority'
            Remove-Item Env:WHINSET_STORAGE_CONFIG
            Assert ((Get-WhinsetGuiSettingsPath) -eq (Join-Path ([IO.Path]::GetFullPath($env:WHINSET_STATE_ROOT)) 'settings.json')) 'WHINSET_STATE_ROOT path'
        } finally {
            $env:WHINSET_STORAGE_CONFIG = $script:oldStorageConfig
            $env:WHINSET_STATE_ROOT = $script:oldStateRoot
        }
    }

    Test 'Valid settings documents pass validation' {
        $doc = '{"SchemaVersion":1,"Selection":{"Packages":["Git","uv"]},"Storage":{"Layout":"SplitRoots","Roots":{"Apps":"D:\\apps"}}}' | ConvertFrom-Json
        $result = Test-WhinsetGuiSettingsDocument -Document $doc
        Assert $result.Ok ("Valid document rejected: " + ($result.Errors -join '; '))
    }

    Test 'Invalid settings documents are rejected with specific reasons' {
        $cases = @(
            @{ Json = '{"SchemaVersion":2,"Selection":{"Packages":["Git"]}}'; Pattern = '*SchemaVersion*' },
            @{ Json = '{"SchemaVersion":1,"Selection":{"Packages":[]}}'; Pattern = '*empty*' },
            @{ Json = ('{"SchemaVersion":1,"Selection":{"Packages":["Git' + [char]10 + 'whoami"]}}'); Pattern = '*selector*' },
            @{ Json = '{"SchemaVersion":1,"Selection":{"Packages":["   "]}}'; Pattern = '*selector*' },
            @{ Json = '{"SchemaVersion":1,"Selection":{"Packages":["Git"]},"Storage":{"Layout":"Temp","Roots":{}}}'; Pattern = '*Layout*' },
            @{ Json = '{"SchemaVersion":1,"Selection":{"Packages":["Git"]},"Storage":{"Layout":"SplitRoots"}}'; Pattern = '*Roots*' },
            @{ Json = '{"SchemaVersion":1,"Selection":{"Packages":["Git"]},"ArtifactSources":["not-an-object"]}'; Pattern = '*ArtifactSources*' }
        )
        foreach ($case in $cases) {
            $doc = $case.Json | ConvertFrom-Json
            $result = Test-WhinsetGuiSettingsDocument -Document $doc
            Assert (-not $result.Ok) "Expected rejection for $($case.Json)"
            Assert ((($result.Errors -join '; ') -like $case.Pattern)) "Expected $($case.Pattern) in $($result.Errors -join '; ')"
        }
        Assert (-not (Test-WhinsetGuiSettingsDocument -Document $null).Ok) '$null document must be rejected'
    }

    Test 'Non-JSON settings files fail validation without execution' {
        $marker = Join-Path $testRoot 'should-not-exist.txt'
        $psFile = Join-Path $testRoot 'evil.json'
        Write-TestUtf8 $psFile ("`$x = New-Item -ItemType File -Path '$marker' -Force`n" + '{"SchemaVersion":1}')
        $result = Test-WhinsetGuiSettingsFile -Path $psFile
        Assert (-not $result.Ok) 'Script content must fail JSON validation'
        Assert (-not (Test-Path -LiteralPath $marker)) 'Settings file was executed!'
        Assert-Throws { Import-WhinsetGuiSettings -SourcePath $psFile -DestinationPath (Join-Path $testRoot 'imported/settings.json') } '*Import validation failed*'
    }

    Test 'Import copies validated bytes verbatim, keeps inert payload text unexecuted and backs up existing settings' {
        $destDir = Join-Path $testRoot 'dest'
        New-Item -ItemType Directory -Path $destDir -Force | Out-Null
        $dest = Join-Path $destDir 'settings.json'
        Write-TestUtf8 $dest '{"SchemaVersion":1,"Selection":{"Packages":["Git"]}}'
        $marker = Join-Path $testRoot 'payload-marker.txt'
        $payload = 'Write text `" & New-Item ' + $marker + ' #'
        $src = Join-Path $testRoot 'incoming.json'
        $doc = [ordered]@{ SchemaVersion = 1; Selection = [ordered]@{ Packages = @('Git'); Note = $payload } }
        Write-TestUtf8 $src ($doc | ConvertTo-Json -Depth 5)
        $r = Import-WhinsetGuiSettings -SourcePath $src -DestinationPath $dest
        Assert ($null -ne $r.Backup -and (Test-Path -LiteralPath $r.Backup)) 'Existing settings backup missing'
        Assert ((Get-FileHash -LiteralPath $src -Algorithm SHA256).Hash -eq (Get-FileHash -LiteralPath $dest -Algorithm SHA256).Hash) 'Import must be a byte-identical copy'
        Assert (-not (Test-Path -LiteralPath $marker)) 'Imported string field was executed'
        $reloaded = Test-WhinsetGuiSettingsFile -Path $dest
        Assert $reloaded.Ok 'Imported file still valid'
        # Unknown extra fields are tolerated by the validator as inert data.
    }

    Test 'Export enforces settings.json leaf name and writes UTF-8 without BOM' {
        $src = Join-Path $testRoot 'export-src.json'
        Write-TestUtf8 $src ('{"SchemaVersion":1,"Selection":{"Packages":["uv"]}}' + "`n")
        Assert-Throws { Export-WhinsetGuiSettings -SourcePath $src -DestinationPath (Join-Path $testRoot 'out/whinset-config.json') } '*settings.json*'
        $target = Join-Path $testRoot 'out/settings.json'
        Export-WhinsetGuiSettings -SourcePath $src -DestinationPath $target | Out-Null
        $bytes = [IO.File]::ReadAllBytes($target)
        Assert (-not ($bytes.Length -ge 3 -and $bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF)) 'Export must not write a UTF-8 BOM'
        Assert ((Get-Content -LiteralPath $target -Raw).Trim() -eq '{"SchemaVersion":1,"Selection":{"Packages":["uv"]}}') 'Export content mismatch'
    }

    Test 'Get-WhinsetGuiSettings returns null for missing files and parses existing JSON' {
        $missing = Join-Path $testRoot 'no-such-settings.json'
        Assert ($null -eq (Get-WhinsetGuiSettings -Path $missing)) 'Missing file must return $null'
        $existing = Join-Path $testRoot 'present-settings.json'
        Write-TestUtf8 $existing '{"SchemaVersion":1,"Selection":{"Packages":["7zip"]}}'
        Assert (@((Get-WhinsetGuiSettings -Path $existing).Selection.Packages)[0] -eq '7zip') 'Parsed packages'
    }

    Test 'ConvertFrom-WhinsetGuiJson tolerates leading session log lines' {
        $doc = ConvertFrom-WhinsetGuiJson -Text ("[2026-12-25] session log: started`n" + '{"Ok":true,"Value":42}')
        Assert $doc.Ok 'Ok'
        Assert ($doc.Value -eq 42) 'Value'
    }

    Test 'Convert-WhinsetGuiDoctor maps health status and checks' {
        $json = '{"Ok":true,"Status":"Healthy","Checks":[{"Name":"WinGet","Status":"PASS","Detail":"1.30"},{"Name":"Reboot","Status":"WARN","Detail":"pending"}],"Failures":[]}'
        $d = Convert-WhinsetGuiDoctor -Json $json
        Assert $d.Ok 'Doctor Ok'
        Assert ($d.Checks.Count -eq 2 -and $d.Checks[1].Status -eq 'WARN') 'Doctor checks'
    }

    Test 'Convert-WhinsetGuiPlan maps keys, statuses, elevation and storage' {
        $json = @'
{"PlanHash":"abc123","RunId":"r1","CatalogVersion":"3.0.0-alpha.1",
 "Selection":{"SelectedCount":2,"MissingCount":1,"AlreadyInstalledCount":1,"UnknownCount":0},
 "Summary":{"RequiresElevation":true},
 "Storage":{"Layout":"SplitRoots","Roots":{"Apps":"D:\\apps"}},
 "Operations":[
   {"Id":"package:Git","PackageKey":"Git","Name":"Git","PlannedAction":"Install","Version":"2.50.0","InstallLocation":"D:\\apps\\Git","Observation":{"Status":"Missing","Detail":"not found"}},
   {"Id":"config:storage","Name":"Storage","Action":"VerifyStorage","InventoryStatus":"Known","Kind":"Config","Observation":null}
 ],
 "Blockers":[],"Warnings":["w1"]}
'@
        $p = Convert-WhinsetGuiPlan -Json $json
        Assert ($p.PlanHash -eq 'abc123' -and $p.RequiresElevation) 'Plan metadata'
        Assert ($p.SelectedCount -eq 2 -and $p.MissingCount -eq 1 -and $p.AlreadyInstalledCount -eq 1) 'Selection counts'
        Assert ($p.Operations.Count -eq 2) 'Operation count'
        Assert ($p.Operations[0].Key -eq 'Git' -and $p.Operations[0].Status -eq 'Missing' -and $p.Operations[0].InstallLocation -eq 'D:\apps\Git') 'Package op mapping'
        $pv = Convert-WhinsetGuiPlan -Json '{"Operations":[{"PackageKey":"Git","Observation":{"Status":"Installed","Version":"2.56.1"}}]}'
        Assert ($pv.Operations[0].Version -eq '2.56.1') 'Version should fall back to Observation.Version'
        Assert ($p.Operations[1].Key -eq 'config:storage' -and $p.Operations[1].PlannedAction -eq 'VerifyStorage' -and $p.Operations[1].Status -eq 'Known') 'Fallback op mapping'
        Assert ($p.Warnings.Count -eq 1) 'Warnings'
    }

    Test 'Convert-WhinsetGuiApplyResult preserves contract states distinct from installer exit facts' {
        $json = @'
{"Ok":false,"ExitCode":1,"Status":"OperationFailed","RunId":"r2","PlanHash":"def",
 "Contract":{"Items":[
   {"Id":"package:A","Name":"A","State":"Verified","Location":"D:\\a","FailureReason":"","RestartRequired":false},
   {"Id":"package:B","Name":"B","State":"InstallFailed","Location":"D:\\b","FailureReason":"hash mismatch","RestartRequired":false},
   {"Id":"package:C","Name":"C","State":"InstalledUnverified","Location":"","FailureReason":"verification not confirmed","RestartRequired":true}
 ]}}
'@
        $r = Convert-WhinsetGuiApplyResult -Json $json
        Assert (-not $r.Ok -and $r.ExitCode -eq 1) 'Apply result metadata'
        Assert ($r.Items.Count -eq 3) 'Contract item count'
        Assert ($r.Items[1].State -eq 'InstallFailed' -and $r.Items[1].FailureReason -eq 'hash mismatch') 'Failure mapping'
        Assert ($r.Items[2].State -eq 'InstalledUnverified' -and $r.Items[2].RestartRequired) 'Unverified state and restart flag'
    }

    Test 'Get-WhinsetGuiNewEvents tails incrementally and skips malformed lines' {
        $evPath = Join-Path $testRoot 'events-tail.jsonl'
        Write-TestUtf8 $evPath ("`n" + '{"Event":"session.started","RunId":"r1"}' + "`nnot-json`n")
        $first = Get-WhinsetGuiNewEvents -Path $evPath -StartLine 0
        Assert ($first.Events.Count -eq 1 -and $first.Events[0].Event -eq 'session.started') 'First batch'
        Assert ($first.NextLine -eq 3) "NextLine should be 3, got $($first.NextLine)"
        Add-Content -LiteralPath $evPath -Value ('{"Event":"package.completed","RunId":"r1"}') -Encoding UTF8
        $second = Get-WhinsetGuiNewEvents -Path $evPath -StartLine $first.NextLine
        Assert ($second.Events.Count -eq 1 -and $second.Events[0].Event -eq 'package.completed') 'Second batch'
        $none = Get-WhinsetGuiNewEvents -Path (Join-Path $testRoot 'missing-events.jsonl') -StartLine 0
        Assert ($none.Events.Count -eq 0 -and $none.NextLine -eq 0) 'Missing events file'
    }

    Test 'Drive report returns local fixed disks with consistent numbers on Windows' {
        if (-not $script:isWindowsHost) { Skip-Test 'Windows drive report' }
        $drives = @(Get-WhinsetGuiDriveReport)
        Assert ($drives.Count -ge 1) 'Expected at least one fixed disk'
        foreach ($d in $drives) {
            Assert ($d.Letter -match '^[A-Z]:$') "Drive letter format: $($d.Letter)"
            Assert ($d.SizeGB -gt 0 -and $d.FreeGB -le $d.SizeGB) 'Drive sizes'
        }
    }

    Test 'GUI plan model matches live whinset.ps1 CLI plan output (comma-separated -Package)' {
        if (-not $script:isWindowsHost) { Skip-Test 'CLI child process requires Windows host in this suite' }
        $stateRoot = Join-Path $testRoot ('state-' + [guid]::NewGuid().ToString('N'))
        New-Item -ItemType Directory -Path $stateRoot -Force | Out-Null
        $previousState = $env:WHINSET_STATE_ROOT
        try {
            $env:WHINSET_STATE_ROOT = $stateRoot
            $hostExe = (Get-Process -Id $PID).Path
            $outPath = Join-Path $stateRoot 'plan-stdout.txt'
            $errPath = Join-Path $stateRoot 'plan-stderr.txt'
            $argString = '-NoLogo -NoProfile -ExecutionPolicy Bypass -File "' + (Join-Path $root 'whinset.ps1') + '" plan -Package Git,Notepad3 -Json'
            $proc = Start-Process -FilePath $hostExe -ArgumentList $argString -WindowStyle Hidden -Wait -PassThru -RedirectStandardOutput $outPath -RedirectStandardError $errPath
            $exit = $proc.ExitCode
            $rawOut = [IO.File]::ReadAllText($outPath, [Text.Encoding]::UTF8)
            $errText = if (Test-Path -LiteralPath $errPath) { [IO.File]::ReadAllText($errPath, [Text.Encoding]::UTF8) } else { '' }
            $raw = ConvertFrom-WhinsetGuiJson -Text $rawOut
            Assert ($null -ne $raw.PlanHash) "CLI did not return a plan JSON (exit $exit): $rawOut $errText"
            $mapped = Convert-WhinsetGuiPlan -Json $rawOut
            Assert ($mapped.PlanHash -eq [string]$raw.PlanHash) 'PlanHash mismatch between GUI model and CLI'
            Assert ($mapped.SelectedCount -eq 2) "Comma-separated -Package must select 2 packages, got $($mapped.SelectedCount)"
            Assert ($mapped.CatalogVersion -eq [string]$raw.CatalogVersion) 'CatalogVersion mismatch'
            $pkgOps = @($mapped.Operations | Where-Object { $_.Key -in @('Git','Notepad3') })
            Assert ($pkgOps.Count -eq 2) "Expected Git and Notepad3 package operations, got $($pkgOps.Count)"
            foreach ($key in @('Git','Notepad3')) {
                $rawOp = @($raw.Operations | Where-Object { $_.PackageKey -eq $key })[0]
                $guiOp = @($pkgOps | Where-Object { $_.Key -eq $key })[0]
                Assert ([string]$guiOp.InstallLocation -eq [string]$rawOp.InstallLocation) "InstallLocation mismatch for $key"
            }
            $rawRoots = Get-WhinsetStorageValueSafe (Get-WhinsetStorageValueSafe $raw 'Storage' $null) 'Roots' $null
            if ($null -ne $rawRoots) {
                Assert (@($mapped.Storage.Roots.PSObject.Properties).Count -eq 10) 'Storage roots should expose 10 roles'
            }
        } finally {
            $env:WHINSET_STATE_ROOT = $previousState
        }
    }

    Test 'Four workflow tabs and unified settings include recovery with honest initial banners' {
        if (-not $script:isWindowsHost) { Skip-Test 'WPF requires Windows' }
        if ([Threading.Thread]::CurrentThread.GetApartmentState() -ne 'STA') { Skip-Test 'XamlReader.Load requires an STA thread' }
        Add-Type -AssemblyName WindowsBase, PresentationFramework, PresentationCore
        $xamlText = [IO.File]::ReadAllText($xamlPath, (New-Object Text.UTF8Encoding($false)))
        $window = [System.Windows.Markup.XamlReader]::Load((New-Object System.Xml.XmlNodeReader ([xml]$xamlText)))
        $tabs = $window.FindName('MainTabs')
        Assert ($null -ne $tabs) 'MainTabs missing'
        $headers = @($tabs.Items | ForEach-Object { [string]$_.Header })
        Assert ($headers.Count -eq 5)
        Assert (($headers -join ',') -like '1*Select*,2*Review*,3*Deploy*,4*Result*,Settings*')
        $aux = $window.FindName('SettingsTabs')
        Assert (($aux.Items.Header -join ',') -like 'Recovery*,Overview*,Storage*,Workspace*,Configuration*')
        Assert ($window.FindName('WorkspaceDrive').SelectedIndex -eq -1)
        Assert (!$window.FindName('InitializeBtn').IsEnabled)
        $resultText = [string]$window.FindName('ResultBannerText').Text
        Assert ($resultText -match 'Not run' -and $resultText -match '尚未执行') "Initial Result banner must be honest: $resultText"
        $recoveryText = [string]$window.FindName('RecoveryBannerText').Text
        Assert ($recoveryText -match 'Not checked' -and $recoveryText -match '尚未检测') "Initial Recovery banner must be honest: $recoveryText"
        Assert (-not $window.FindName('RecoverRetryBtn').IsEnabled) 'Retry must start disabled until a run is detected'
        Assert (-not $window.FindName('StorageSaveBtn').IsEnabled) 'Storage save must start disabled until the draft is dirty'
        Assert ($window.FindName('ContractGrid').Parent.Parent.Tag -ne 'Execute')
        $execPanel = $window.FindName('RunProgressBar')
        Assert ($execPanel.IsIndeterminate) 'Progress bar must be indeterminate (never fabricate percent)'
    }

    Test 'Package filter model handles All, Default, Installed, NotInstalled and text without losing selections' {
        $rows = @(
            [pscustomobject]@{ Key='Git'; Name='Git'; StatusText='Missing' },
            [pscustomobject]@{ Key='Notepad3'; Name='Notepad3'; StatusText='Installed' },
            [pscustomobject]@{ Key='GitHubCLI'; Name='GitHub CLI'; StatusText='' }
        )
        Assert (@($rows | Where-Object { Test-WhinsetGuiPackageFilter -Row $_ -Filter 'All' }).Count -eq 3)
        Assert (@($rows | Where-Object { Test-WhinsetGuiPackageFilter -Row $_ -Filter 'Default' }).Count -eq 3)
        Assert (@($rows | Where-Object { Test-WhinsetGuiPackageFilter -Row $_ -Filter 'Installed' }).Count -eq 1)
        Assert (@($rows | Where-Object { Test-WhinsetGuiPackageFilter -Row $_ -Filter 'NotInstalled' }).Count -eq 2)
        Assert (@($rows | Where-Object { Test-WhinsetGuiPackageFilter -Row $_ -Filter 'Missing' }).Count -eq 1)
        Assert ((Get-Content $viewPath -Raw -Encoding UTF8).Contains("3 { 'Missing' }"))
        Assert (@($rows | Where-Object { Test-WhinsetGuiPackageFilter -Row $_ -Filter 'Unknown' }).Count -eq 1)
        Assert (@($rows | Where-Object { Test-WhinsetGuiPackageFilter -Row $_ -Text 'github' -Filter 'Default' }).Count -eq 1)
        Assert (@($rows | Where-Object { Test-WhinsetGuiPackageFilter -Row $_ -Text 'zzz-none' }).Count -eq 0)
    }

    Test 'Selector validation rejects leading-dash and path traversal keys' {
        foreach ($bad in @('-evil', '..\evil', 'a/b', 'a b')) {
            $doc = [pscustomobject]@{ SchemaVersion=1; Selection=[pscustomobject]@{ Packages=@($bad) } }
            Assert (-not (Test-WhinsetGuiSettingsDocument -Document $doc).Ok) "Selector '$bad' must be rejected"
        }
    }

    Test 'Event progress model summarizes started, completed, failed and banner states' {
        $events = @(
            [pscustomobject]@{ Event='package.started'; OperationId='a' },
            [pscustomobject]@{ Event='package.started'; OperationId='b' },
            [pscustomobject]@{ Event='package.completed'; OperationId='a' },
            [pscustomobject]@{ Event='package.failed'; OperationId='b' },
            [pscustomobject]@{ Event='restart.required' }
        )
        $ep = Get-WhinsetGuiEventProgress -Events $events
        Assert ($ep.StartedCount -eq 2 -and $ep.CompletedCount -eq 1 -and $ep.FailedCount -eq 1 -and $ep.FinishedCount -eq 2 -and $ep.Indeterminate)
        Assert (-not [string]::IsNullOrWhiteSpace($ep.BannerText))
    }

    Test 'Contract summary model and result export produce honest JSON' {
        $items = @([pscustomobject]@{ Name='Git'; State='Verified'; Location='D:\apps\Git'; FailureReason='' }, [pscustomobject]@{ Name='A'; State='InstallFailed'; Location=''; FailureReason='token=exportsecret123' })
        $cs = Get-WhinsetGuiContractSummary -Items $items -ExitCode 1 -Status 'OperationFailed' -FailureReason 'token=exportsecret123'
        Assert (-not $cs.Ok -and $cs.ExitCode -eq 1 -and $cs.Counts.Verified -eq 1 -and $cs.Counts.InstallFailed -eq 1)
        $text = ConvertTo-WhinsetGuiResultExportText -Summary $cs
        $back = $text | ConvertFrom-Json
        Assert ($back.ExitCode -eq 1 -and @($back.Items).Count -eq 2 -and $back.Counts.Verified -eq 1)
        $cs0 = Get-WhinsetGuiContractSummary -Items @() -ExitCode 3 -Status 'Canceled'
        Assert ($cs0.Cancelled -and -not $cs0.Ok)
    }

    Test 'GUI view drives every CLI verb through the background engine without blocking the dispatcher' {
        $viewText = Get-Content -LiteralPath $viewPath -Raw -Encoding UTF8
        Assert ($viewText -notmatch 'Invoke-WhinsetCliSync') 'Synchronous blocking CLI helper must be removed from the view'
        Assert ($viewText -notmatch 'Start-Process.*-Wait') 'View must not wait on child processes synchronously'
        foreach ($token in @('Start-WhinsetGuiOperation','Complete-WhinsetGuiOperation','Invalidate-WhinsetGuiOperations','WaitForExit(2000)','Stale')) {
            Assert ($viewText.Contains($token)) "Async engine token missing from view: $token"
        }
        Assert ($viewText.Contains("`$op.Outcome = 'timeout'")) 'Timeout outcome marker missing from view'
        Assert (-not $viewText.Contains('$op.Done = $true; $script:Ops = @($script:Ops | Where-Object { $_ -ne $op }); continue')) 'Timed-out operations must complete through Complete-WhinsetGuiOperation, never be dropped silently'
        Assert ($viewText -match 'Invalidate-WhinsetGuiPlan') 'Plan invalidation hook missing'
        foreach ($verb in @("'plan'","'doctor'","'status'","'cancel'","'recover'","'storage'","'version'")) {
            Assert ($viewText.Contains($verb.Trim("'"))) "View never references the $verb verb"
        }
    }

    Test 'Storage path shape validator enforces absolute managed paths' {
        Assert (Test-WhinsetGuiStoragePathShape -Path 'D:\Whinset\Apps').Ok 'Normal path should pass'
        Assert (-not (Test-WhinsetGuiStoragePathShape -Path 'D:\').Ok) 'Bare drive root must be rejected'
        Assert (-not (Test-WhinsetGuiStoragePathShape -Path 'relative\apps').Ok) 'Relative path must be rejected'
        Assert (-not (Test-WhinsetGuiStoragePathShape -Path 'D:\Whinset\..\evil').Ok) 'Traversal must be rejected'
        Assert (-not (Test-WhinsetGuiStoragePathShape -Path 'D:\bad<>name').Ok) 'Invalid characters must be rejected'
        Assert (-not (Test-WhinsetGuiStoragePathShape -Path '').Ok) 'Empty path must be rejected'
        Assert (-not (Test-WhinsetGuiStoragePathShape -Path ('D:\' + ('x' * 300))).Ok) 'Overlong path must be rejected'
    }

    Test 'Re-rooting the storage draft replaces only drive letters and keeps subpaths' {
        $roots = @{ Apps = 'D:\Whinset\Apps'; State = 'E:\WhinsetState'; Odd = 'subpath' }
        $updated = Set-WhinsetGuiStorageRootsDrive -Roots $roots -Letter 'F:'
        Assert ($updated.Apps -eq 'F:\Whinset\Apps') "Apps re-root: $($updated.Apps)"
        Assert ($updated.State -eq 'F:\WhinsetState') "State re-root: $($updated.State)"
        Assert ($updated.Odd -eq 'subpath') 'Non-absolute values must stay untouched'
        Assert-Throws { Set-WhinsetGuiStorageRootsDrive -Roots $roots -Letter '??' } '*single A-Z letter*'
    }

    Test 'Storage draft JSON requires all ten roles, omits absent selection and never carries bindings' {
        $roles = @('Apps','Runtime','Tools','Data','Cache','Temp','Projects','State','Artifacts','Cli')
        Assert-Throws { New-WhinsetGuiStorageDraftJson -Roots @{ Apps = 'D:\Whinset\Apps' } -DestinationPath (Join-Path $testRoot 'draft-missing.json') } '*Missing draft path for role*'
        $full = @{}
        foreach ($role in $roles) { $full[$role] = 'D:\Whinset\' + $role }
        $base = '{"SchemaVersion":1,"Selection":{"Packages":["Git"]},"Storage":{"Layout":"SplitRoots","Roots":{"Apps":"D:\\Whinset\\Apps"},"Policy":{"UvLinkMode":"auto","SystemInstallExceptions":[],"ProtectedPaths":[]}}}' | ConvertFrom-Json
        $dest = Join-Path $testRoot 'draft-full.json'
        $written = New-WhinsetGuiStorageDraftJson -Roots $full -BaseDocument $base -DestinationPath $dest
        Assert ($written -eq [IO.Path]::GetFullPath($dest)) 'Draft should be written to the resolved destination'
        $bytes = [IO.File]::ReadAllBytes($dest)
        Assert (-not ($bytes.Length -ge 3 -and $bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF)) 'Draft must be UTF-8 without BOM'
        $doc = (Get-Content -LiteralPath $dest -Raw -Encoding UTF8) | ConvertFrom-Json
        Assert ($doc.SchemaVersion -eq 1 -and $doc.Storage.Layout -eq 'SplitRoots') 'Draft schema/layout'
        Assert (@($doc.Storage.Roots.PSObject.Properties).Count -eq 10) 'Draft must carry all ten role roots'
        Assert ([string]$doc.Storage.Roots.Cli -eq 'D:\Whinset\Cli') 'Draft role value mismatch'
        Assert (@($doc.Selection.Packages)[0] -eq 'Git') 'Draft must preserve the base selection'
        Assert (@($doc.Storage.Bindings).Count -eq 0) 'Draft must never carry stale bindings'
        $noSelDest = Join-Path $testRoot 'draft-nosel.json'
        [void](New-WhinsetGuiStorageDraftJson -Roots $full -DestinationPath $noSelDest)
        $doc2 = (Get-Content -LiteralPath $noSelDest -Raw -Encoding UTF8) | ConvertFrom-Json
        Assert ($doc2.PSObject.Properties.Name -contains 'Selection') 'Draft must always carry a Selection block for CLI schema resolution'
        Assert (@($doc2.Selection.Packages).Count -eq 0 -and $doc2.Selection.PythonVersion -eq '3.15') 'Absent base selection normalizes to an explicit empty package list with defaults'
    }

    Test 'Storage report model parses the report envelope and the outer CLI error envelope' {
        $reportJson = '{"Version":"3.0.0","Command":"storage","Action":"inspect","Ok":true,"ExitCode":0,"TargetPath":"D:\\WhinsetState\\settings.json","TargetSource":"SavedSettings","TargetExists":true,"SavedReadable":true,"Editable":true,"Layout":"SplitRoots","Storage":{"Roots":{"Apps":"D:\\Whinset\\Apps","State":"D:\\WhinsetState"}},"VolumesVerified":true,"Issues":[],"Notes":[]}'
        $r = Convert-WhinsetGuiStorageReport -Json $reportJson
        Assert ($r.Ok -and $r.Editable -and $r.VolumesVerified -and $r.Action -eq 'inspect') 'Report fields'
        Assert ($r.TargetSource -eq 'SavedSettings' -and $r.TargetExists) 'Target fields'
        Assert (@($r.Rows).Count -eq 2) "Rows should map each root, got $(@($r.Rows).Count)"
        $errJson = '{"Ok":false,"Command":"storage","ExitCode":2,"Error":"storage supports inspect, validate, save and defaults."}'
        $e = Convert-WhinsetGuiStorageReport -Json $errJson
        Assert (-not $e.Ok -and $e.ExitCode -eq 2 -and $e.Error -like '*supports inspect*') 'Outer envelope'
        $issueOnly = '{"Ok":false,"Action":"validate","ExitCode":2,"Issues":["Only SplitRoots storage can be validated or saved here."]}'
        $i = Convert-WhinsetGuiStorageReport -Json $issueOnly
        Assert (-not $i.Ok -and $i.Error -like '*SplitRoots*') 'Issue-only failure must surface as Error'
    }

    Test 'Recover report model exposes pending operations, reboot gates and incompatibility guidance' {
        $json = '{"Ok":false,"ExitCode":3010,"RunId":"r9","RunDirectory":"D:\\WhinsetState\\runs\\r9","Recovery":{"RebootRequired":true,"SameBoot":true,"RetryCommand":"whinset recover -Retry","PendingOperations":[{"Name":"Git","Status":"Pending","Privilege":"Admin","Error":"","Recovery":{"Class":"Reboot"}}]},"State":{},"Error":"restart required"}'
        $rep = Convert-WhinsetGuiRecoverReport -Json $json
        Assert ($rep.HasRun -and $rep.RebootRequired -and $rep.SameBoot -and $rep.RetryCommand -eq 'whinset recover -Retry') 'Recovery gates'
        Assert ($rep.RunDirectory -eq 'D:\WhinsetState\runs\r9') 'Run directory'
        Assert (@($rep.Pending).Count -eq 1 -and $rep.Pending[0].RecoveryClass -eq 'Reboot') 'Pending rows'
        $empty = Convert-WhinsetGuiRecoverReport -Json '{"Ok":true,"ExitCode":0,"Recovery":{"RebootRequired":false,"PendingOperations":[]}}'
        Assert (-not $empty.HasRun -and @($empty.Pending).Count -eq 0) 'No-run document'
        Assert ((Get-WhinsetGuiRecoveryGuidance -Text 'Saved plan hash cannot be verified').Length -gt 0) 'Incompatible run must advise a fresh plan'
        Assert ((Get-WhinsetGuiRecoveryGuidance -Text 'transient network failure') -eq '') 'Transient failures must not claim incompatibility'
    }

    Test 'storage CLI verb returns report envelopes for inspect, defaults, validate drafts and bad input' {
        if (-not $script:isWindowsHost) { Skip-Test 'CLI child process requires Windows host in this suite' }
        $stateRoot = Join-Path $testRoot ('storage-state-' + [guid]::NewGuid().ToString('N'))
        New-Item -ItemType Directory -Path $stateRoot -Force | Out-Null
        $previousState = $env:WHINSET_STATE_ROOT
        $previousConfig = $env:WHINSET_STORAGE_CONFIG
        try {
            $env:WHINSET_STATE_ROOT = $stateRoot
            $env:WHINSET_STORAGE_CONFIG = Join-Path $stateRoot 'settings.json'
            $hostExe = (Get-Process -Id $PID).Path
            function Invoke-StorageVerb([string[]]$CliArgs, [string]$Tag) {
                $outPath = Join-Path $stateRoot ("$Tag-out.txt")
                $errPath = Join-Path $stateRoot ("$Tag-err.txt")
                $argString = '-NoLogo -NoProfile -ExecutionPolicy Bypass -File "' + (Join-Path $root 'whinset.ps1') + '" ' + ($CliArgs -join ' ')
                $proc = Start-Process -FilePath $hostExe -ArgumentList $argString -WindowStyle Hidden -Wait -PassThru -RedirectStandardOutput $outPath -RedirectStandardError $errPath
                $out = [IO.File]::ReadAllText($outPath, [Text.Encoding]::UTF8)
                return @{ Exit = [int]$proc.ExitCode; Document = (ConvertFrom-WhinsetGuiJson -Text $out) }
            }
            $inspect = Invoke-StorageVerb @('storage','inspect','-Json') 'inspect'
            Assert ($inspect.Document.Command -eq 'storage' -and $inspect.Document.Action -eq 'inspect') "inspect envelope: $($inspect.Document | Out-String)"
            Assert (([IO.Path]::GetFullPath($inspect.Document.TargetPath) -ieq [IO.Path]::GetFullPath($env:WHINSET_STORAGE_CONFIG)) -and $inspect.Document.TargetSource -eq 'Environment' -and -not $inspect.Document.TargetExists) "inspect must follow the WHINSET_STORAGE_CONFIG pointer: $($inspect.Document.TargetPath)"
            $defaults = Invoke-StorageVerb @('storage','defaults','-Json') 'defaults'
            Assert ($defaults.Document.Ok -and @($defaults.Document.Storage.Roots.PSObject.Properties).Count -eq 10) 'defaults must return ten role roots'
            $legacyDraft = Join-Path $stateRoot 'legacy-draft.json'
            $legacyRoots = [ordered]@{
                Apps = 'D:\OldWhinset\Programs'; Runtime = 'D:\OldWhinset\Runtime'; Tools = 'D:\OldWhinset\Tools'
                Data = 'D:\OldWhinset\Data'; Cache = 'D:\OldWhinset\Cache'; Temp = 'D:\OldWhinset\Temp'
                Projects = 'D:\OldWhinset\Projects'; State = 'D:\OldWhinset\State'
                Artifacts = 'D:\OldWhinset\Cache\whinset\artifacts'; Cli = 'D:\OldWhinset\Whinset'
            }
            $legacyDoc = [ordered]@{
                SchemaVersion = 1
                Selection = [ordered]@{ Packages = @('Git'); PythonVersion = '3.15'; ConfigureEnvironment = $true; SkipCondaInit = $true }
                Storage = [ordered]@{ SchemaVersion = 1; Layout = 'LegacyDataRoot'; LegacyDataRoot = 'D:\OldWhinset'; Roots = $legacyRoots; Bindings = @() }
            }
            Write-TestUtf8 $legacyDraft ($legacyDoc | ConvertTo-Json -Depth 8)
            $legacy = Invoke-StorageVerb @('storage','validate','-SettingsPath', ('"' + $legacyDraft + '"'), '-Json') 'legacy'
            Assert (-not $legacy.Document.Ok -and (($legacy.Document.Issues -join ' ') -like '*Only SplitRoots storage*')) "legacy draft must be refused via issues: $($legacy.Document | Out-String)"
            $badDraft = Join-Path $stateRoot 'badvol-draft.json'
            $badRoots = [ordered]@{}
            foreach ($role in @('Apps','Runtime','Tools','Data','Cache','Temp','Projects','State','Artifacts','Cli')) { $badRoots[$role] = 'Q:\NoSuchVolume\' + $role }
            $badDoc = [ordered]@{
                SchemaVersion = 1
                Selection = [ordered]@{ Packages = @('Git'); PythonVersion = '3.15'; ConfigureEnvironment = $true; SkipCondaInit = $true }
                Storage = [ordered]@{ SchemaVersion = 1; Layout = 'SplitRoots'; Roots = $badRoots; Bindings = @() }
            }
            Write-TestUtf8 $badDraft ($badDoc | ConvertTo-Json -Depth 8)
            $badvol = Invoke-StorageVerb @('storage','validate','-SettingsPath', ('"' + $badDraft + '"'), '-Json') 'badvol'
            Assert (-not $badvol.Document.Ok -and @($badvol.Document.Issues).Count -ge 1 -and $badvol.Document.ExitCode -eq 2) "missing volume draft must fail live rebinding: $($badvol.Document | Out-String)"
            $badVerb = Invoke-StorageVerb @('storage','destroy','-Json') 'badverb'
            Assert ($badVerb.Exit -eq 2 -and -not $badVerb.Document.Ok -and $badVerb.Document.Error -like '*supports inspect*') 'unknown storage verb must exit 2 with an error envelope'
        } finally {
            $env:WHINSET_STATE_ROOT = $previousState
            $env:WHINSET_STORAGE_CONFIG = $previousConfig
        }
    }

} finally {
    if ($null -ne $script:oldMutexName) { $env:WHINSET_MUTEX_NAME = $script:oldMutexName } else { Remove-Item Env:WHINSET_MUTEX_NAME -ErrorAction SilentlyContinue }
    $env:WHINSET_STATE_ROOT = $script:oldStateRoot
    $env:WHINSET_STORAGE_CONFIG = $script:oldStorageConfig
    Remove-Item -LiteralPath $testRoot -Recurse -Force -ErrorAction SilentlyContinue
}
Write-Output ''
Write-Output "Whinset GUI tests: $script:passed passed, $script:failed failed, $script:skipped skipped."
if ($script:failed -gt 0) { exit 1 }
exit 0
