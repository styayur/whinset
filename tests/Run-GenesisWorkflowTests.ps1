#requires -Version 5.1
# Real PowerShell parser/configuration/file-copy tests plus explicitly mocked
# platform/volume/ACL boundaries. No download, installer, UAC, OOBE or reboot.
[CmdletBinding()]
param()
$ErrorActionPreference='Stop'
Set-StrictMode -Version Latest
$script:WhinsetRoot=Split-Path $PSScriptRoot -Parent
. (Join-Path $script:WhinsetRoot 'src/Configuration.ps1')
. (Join-Path $script:WhinsetRoot 'src/SetupNewPC.Core.ps1')
Get-ChildItem -LiteralPath (Join-Path $script:WhinsetRoot 'src/Whinset') -Filter '*.ps1' -File | Sort-Object Name | ForEach-Object { . $_.FullName }
$count=0
function Assert-GenesisTest([bool]$Condition,[string]$Name) { if (-not $Condition) { throw "FAIL: $Name" }; $script:count++; Write-Output "PASS: $Name" }
function Assert-GenesisThrows([scriptblock]$Body,[string]$Name) { $failed=$false;try { & $Body | Out-Null } catch { $failed=$true }; Assert-GenesisTest $failed $Name }
$root=Join-Path ([IO.Path]::GetTempPath()) ('whinset-genesis-workflow-' + [guid]::NewGuid().ToString('N'))
[void](New-Item -ItemType Directory -Path $root)
try {
    $workflowSettingsPath=Join-Path $script:WhinsetRoot 'config/genesis.json'
    $settings=Read-WhinsetGenesisSettings -Path $workflowSettingsPath
    Assert-GenesisTest ($settings.Storage.Roots.Apps -ceq 'D:\apps' -and $settings.Storage.Roots.State -ceq 'D:\data\whinset') 'split program and state defaults'
    Assert-GenesisTest (($settings.Selection.Packages -join ',') -ceq 'Notepad3,SevenZip,Git,GitHubCLI,fnm,uv') 'default six package choices remain independent'
    Assert-GenesisTest ($settings.ArtifactSources[0].Path -ceq 'E:\setup\whinset' -and -not $settings.ArtifactSources[0].RequiredForDailyUse) 'E is an optional material source only'
    Assert-GenesisTest ((@(Resolve-WhinsetGenesisPackageKeys -Keys @('wutnet')) -join ',') -ceq 'WUTNet') 'WUTNet selection does not add PowerShell or proxy'
    $baseline=Get-Content -LiteralPath $workflowSettingsPath -Raw -Encoding UTF8
    function Assert-BadGenesisJson([string]$Text,[string]$Name) {
        $file=Join-Path $root 'invalid.json'
        [IO.File]::WriteAllText($file,$Text,[Text.UTF8Encoding]::new($false))
        Assert-GenesisThrows { Read-WhinsetGenesisSettings -Path $file } $Name
    }
    Assert-BadGenesisJson ('[' + $baseline + ']') 'one-object root array rejected on PS5 and PS7'
    Assert-BadGenesisJson 'null' 'null root rejected'
    Assert-BadGenesisJson ($baseline.Replace('"Selection"','"selection"')) 'incorrectly cased settings field rejected'
    $bad=$baseline | ConvertFrom-Json; $bad | Add-Member NoteProperty Command 'never execute'; Assert-BadGenesisJson ($bad | ConvertTo-Json -Depth 30) 'commands cannot enter configuration'
    $bad=$baseline | ConvertFrom-Json; $bad.Selection.Packages=@('uv','UV'); Assert-BadGenesisJson ($bad | ConvertTo-Json -Depth 30) 'duplicate case-insensitive package rejected'
    $bad=$baseline | ConvertFrom-Json; $bad.Selection.Packages=@('uv;bad'); Assert-BadGenesisJson ($bad | ConvertTo-Json -Depth 30) 'injected package selector rejected'
    $bad=$baseline | ConvertFrom-Json; $bad.Selection.ConfigureEnvironment='false'; Assert-BadGenesisJson ($bad | ConvertTo-Json -Depth 30) 'string boolean rejected'
    $bad=$baseline | ConvertFrom-Json; $bad.Selection.PythonVersion='3.16a1'; Assert-BadGenesisJson ($bad | ConvertTo-Json -Depth 30) 'preview Python version rejected'
    $bad=$baseline | ConvertFrom-Json; $bad.ArtifactSources[0].RequiredForDailyUse=$true; Assert-BadGenesisJson ($bad | ConvertTo-Json -Depth 30) 'removable source cannot become daily dependency'
    $bad=$baseline | ConvertFrom-Json; $bad.ArtifactSources[0].Path='E:\setup\..\private'; Assert-BadGenesisJson ($bad | ConvertTo-Json -Depth 30) 'source traversal rejected'
    $bad=$baseline | ConvertFrom-Json; $bad.Selection | Add-Member NoteProperty Password 'never saved'; Assert-BadGenesisJson ($bad | ConvertTo-Json -Depth 30) 'credentials are outside the settings schema'
    foreach ($relative in @('src/Whinset/09-Genesis.ps1','scripts/Start-GenesisWizard.ps1','scripts/Prepare-Genesis.ps1')) {
        $path=Join-Path $script:WhinsetRoot $relative
        $tokens=$null; $errors=$null
        $ast=[Management.Automation.Language.Parser]::ParseFile($path,[ref]$tokens,[ref]$errors)
        Assert-GenesisTest ($errors.Count -eq 0) ($relative + ' actual PowerShell parser')
        $commands=@($ast.FindAll({param($node) $node -is [Management.Automation.Language.CommandAst]},$true) | ForEach-Object { $_.GetCommandName() })
        Assert-GenesisTest (@($commands | Where-Object { $_ -in @('Invoke-Expression','iex','Start-Process','Set-ExecutionPolicy','Register-ScheduledTask','Add-AppxPackage') }).Count -eq 0) ($relative + ' no evaluated input or hidden install/elevation/autostart')
        $bytes=[IO.File]::ReadAllBytes($path)
        Assert-GenesisTest ($bytes[0] -eq 239 -and $bytes[1] -eq 187 -and $bytes[2] -eq 191) ($relative + ' PS5.1 UTF-8 BOM')
    }
    foreach ($relative in @('Run.bat','Start-Whinset.cmd','Prepare-Whinset.cmd')) {
        $bytes=[IO.File]::ReadAllBytes((Join-Path $script:WhinsetRoot $relative))
        Assert-GenesisTest (@($bytes | Where-Object { $_ -gt 127 }).Count -eq 0) ($relative + ' ASCII')
    }
    $layoutForLocation=Get-WhinsetStorageLayout -Storage $settings.Storage
    $oobeLocation=Get-WhinsetGenesisPreparationLocation -Storage $layoutForLocation -Phase OOBE -RunId ('a'*32)
    $desktopLocation=Get-WhinsetGenesisPreparationLocation -Storage $layoutForLocation -Phase Desktop -RunId ('b'*32)
    Assert-GenesisTest ($oobeLocation.Root -ceq 'D:\Whinset-Prepare' -and $oobeLocation.PreDesktop) 'OOBE uses a separate container on the bound artifact volume'
    Assert-GenesisTest ($desktopLocation.Root -ceq 'D:\cache\whinset\artifacts' -and -not $desktopLocation.PreDesktop) 'real desktop account uses the normal private artifact role'
    Assert-GenesisTest (-not (Test-WhinsetStorageContains -Path $oobeLocation.Directory -Root $layoutForLocation.Artifacts -AllowEqual)) 'OOBE preparation never pre-creates future-user Artifacts ancestors'
    $colliding=Get-WhinsetStorageLayout -Storage $settings.Storage; $colliding.Apps='D:\Whinset-Prepare'
    Assert-GenesisThrows { Get-WhinsetGenesisPreparationLocation -Storage $colliding -Phase OOBE -RunId ('a'*32) } 'preparation container cannot take over a configured application role'
    $colliding=Get-WhinsetStorageLayout -Storage $settings.Storage; $colliding.Policy.ProtectedPaths+= 'D:\Whinset-Prepare'
    Assert-GenesisThrows { Get-WhinsetGenesisPreparationLocation -Storage $colliding -Phase OOBE -RunId ('a'*32) } 'protected existing preparation-name content is never adopted'
    # Capability guard is a real function with a mocked phase. It must exit
    # before storage writes or material acquisition when used in WinPE.
    $script:genesisPhase='WinPE'
    function Get-WhinsetGenesisEnvironment {
        [pscustomobject]@{Phase=$script:genesisPhase;IsWindows=$true;Is64BitProcess=$true;IsRealUser=($script:genesisPhase -eq 'Desktop');UserSid='S-1-5-21-100-200-300-1001';SystemVolumeKnown=($script:genesisPhase -ne 'WinPE');Capabilities=[pscustomobject]@{StorageInspection=$true;HttpsDownload=$true}}
    }
    $script:stageWrites=0
    function Initialize-WhinsetGenesisStagingDirectory { param($Path,$Storage,$Phase) $script:stageWrites++; [void](New-Item -ItemType Directory -Path $Path -ErrorAction Stop) }
    $unattendedPreparation=Invoke-WhinsetGenesis -Verb prepare -SettingsPath $workflowSettingsPath
    Assert-GenesisTest ($unattendedPreparation.Status -eq 'AwaitingDesktop' -and $script:stageWrites -eq 0) 'explicit preparation needs no second acknowledgement and still respects the actual phase'
    $report=Invoke-WhinsetGenesis -Verb prepare -SettingsPath $workflowSettingsPath -AcceptAgreements
    Assert-GenesisTest ($report.Status -eq 'AwaitingDesktop' -and $script:stageWrites -eq 0) 'WinPE without future system volume does not write or download'
    Assert-GenesisThrows { Get-WhinsetGenesisResume -HandoffPath 'unused' } 'resume refuses installation-stage identity before reading handoff'
    # Use harmless local bytes as a reviewed-pin fixture. All file copying and
    # digest checks below are real; volume identity and ACL setup are mocked.
    $source=Join-Path $root 'external-source'; $cache=Join-Path $root 'local-cache'
    [void](New-Item -ItemType Directory -Path $source); [void](New-Item -ItemType Directory -Path $cache)
    $fixturePath=Join-Path $source 'whut-net.ps1'
    [IO.File]::WriteAllText($fixturePath,'fixture; never executed',[Text.UTF8Encoding]::new($false))
    $script:genesisPin=[pscustomobject]@{Key='WUTNet';Version='1.5.0';FileName='whut-net.ps1';Sha256=(Get-WhinsetHashFile -Path $fixturePath);Size=(Get-Item -LiteralPath $fixturePath).Length;Kind='PinnedScript';Url='https://invalid.invalid/never-requested'}
    function Get-WhinsetFoundationSpec { [pscustomobject]@{Artifacts=@($script:genesisPin)} }
    $script:currentGenesisBinding=[pscustomobject]@{DriveLetter='D';VolumeUniqueId='fixture-volume';DiskUniqueId='fixture-disk';PartitionGuid='fixture-partition';PartitionOffset='1048576';FileSystem='NTFS';BusType='NVMe'}
    function Get-WhinsetStorageBindings { param($Storage) $script:currentGenesisBinding }
    function Assert-WhinsetStorageBindings { param($Storage) if (@($Storage.Bindings).Count -ne 1) { throw 'Fixture expected one bound volume.' } }
    function Get-WhinsetGenesisBoundStorage {
        param($Settings)
        $layout=Get-WhinsetStorageLayout -Storage $Settings.Storage
        $layout.Bindings=@($script:currentGenesisBinding)
        return $layout
    }
    $script:actualPreparationLocation=${function:Get-WhinsetGenesisPreparationLocation}
    function Get-WhinsetGenesisPreparationLocation {
        param($Storage,$Phase,$RunId)
        $script:lastDeclaredPreparation=& $script:actualPreparationLocation -Storage $Storage -Phase $Phase -RunId $RunId
        # Map the already-validated declared location to a Linux scratch fixture.
        # This isolates native volume/ACL behavior without skipping actual hashes.
        return [pscustomobject]@{Root=$cache;Directory=(Join-Path $cache ('genesis-'+$RunId));PreDesktop=($Phase -eq 'OOBE')}
    }
    $script:genesisPhase='OOBE'
    $report=Invoke-WhinsetGenesis -Verb prepare -SettingsPath $workflowSettingsPath -Package WUTNet -ArtifactDirectory $source -Offline -AcceptAgreements
    Assert-GenesisTest ($report.Ok -and $report.Status -eq 'AwaitingDesktop' -and $script:stageWrites -eq 1) 'OOBE mocked environment stages real verified local bytes'
    Assert-GenesisTest ($script:lastDeclaredPreparation.Root -ceq 'D:\Whinset-Prepare' -and $report.PreparationDirectory -ceq $report.ArtifactDirectory) 'prepared report identifies its separate OOBE source directory'
    Assert-GenesisTest (Test-Path -LiteralPath $report.HandoffPath -PathType Leaf) 'data handoff persisted after staging'
    Assert-GenesisTest ((Get-WhinsetHashFile -Path (Join-Path $report.ArtifactDirectory 'whut-net.ps1')) -ceq $script:genesisPin.Sha256) 'copied material hash rechecked on local cache'
    $handoff=Read-WhinsetGenesisHandoff -Path $report.HandoffPath
    Assert-GenesisTest (@($handoff.Settings.ArtifactSources).Count -eq 0) 'handoff drops E dependency after local copy'
    $raw=Get-Content -LiteralPath $report.HandoffPath -Raw -Encoding UTF8
    Assert-GenesisTest ($raw -notmatch 'UserSid|Password|Command|AcceptAgreements|Authorization') 'handoff never carries credentials commands identity or approval'
    $script:genesisPhase='Desktop'
    $resume=Get-WhinsetGenesisResume -HandoffPath $report.HandoffPath
    Assert-GenesisTest ($resume.Ok -and $resume.Status -eq 'ReadyForReview' -and -not $resume.DriveLettersChanged) 'real hashes plus mocked original volume permit fresh desktop review'
    Assert-GenesisTest ($resume.Environment.UserSid -ceq 'S-1-5-21-100-200-300-1001' -and $script:stageWrites -eq 1) 'resume binds present desktop account and stays read-only'
    Remove-Item -LiteralPath $source -Recurse -Force
    $resume=Get-WhinsetGenesisResume -HandoffPath $report.HandoffPath
    Assert-GenesisTest $resume.Ok 'unplugged external source does not affect complete staged materials'
    $script:currentGenesisBinding.VolumeUniqueId='replacement-volume'
    Assert-GenesisThrows { Get-WhinsetGenesisResume -HandoffPath $report.HandoffPath } 'same drive letter on another volume rejected'
    $script:currentGenesisBinding.VolumeUniqueId='fixture-volume'
    $mapped=$baseline.Replace('D:\\','F:\\') | ConvertFrom-Json
    $script:currentGenesisBinding.DriveLetter='F'
    $resume=Get-WhinsetGenesisResume -HandoffPath $report.HandoffPath -Settings $mapped
    Assert-GenesisTest ($resume.Ok -and $resume.DriveLettersChanged -and $resume.Settings.Storage.Roots.Apps -ceq 'F:\apps') 'same full volume identity under new drive letter creates reviewable new settings'
    $mapped.Storage.Roots.State='F:\data\another-state'
    Assert-GenesisThrows { Get-WhinsetGenesisResume -HandoffPath $report.HandoffPath -Settings $mapped } 'resume refuses changed relative directory role'
    $script:currentGenesisBinding.DriveLetter='D'
    $bad=$raw | ConvertFrom-Json; $bad | Add-Member NoteProperty Command 'never execute'
    $badPath=Join-Path $root 'bad-handoff.json'; [IO.File]::WriteAllText($badPath,($bad | ConvertTo-Json -Depth 40))
    Assert-GenesisThrows { Read-WhinsetGenesisHandoff -Path $badPath } 'arbitrary handoff command rejected'
    $bad=$raw | ConvertFrom-Json; $bad.Artifacts[0].FileName='..\whut-net.ps1'; [IO.File]::WriteAllText($badPath,($bad | ConvertTo-Json -Depth 40))
    Assert-GenesisThrows { Read-WhinsetGenesisHandoff -Path $badPath } 'handoff path traversal rejected by exact fixed manifest'
    $bad=$raw | ConvertFrom-Json; $bad.Artifacts[0].Sha256=('0'*64); [IO.File]::WriteAllText($badPath,($bad | ConvertTo-Json -Depth 40))
    Assert-GenesisThrows { Read-WhinsetGenesisHandoff -Path $badPath } 'handoff cannot replace trusted digest'
    $bad=$raw | ConvertFrom-Json; $bad.WhinsetVersion='2.2.0'; [IO.File]::WriteAllText($badPath,($bad | ConvertTo-Json -Depth 40))
    Assert-GenesisThrows { Read-WhinsetGenesisHandoff -Path $badPath } 'cross-version handoff replay rejected'
    $copied=Join-Path $report.ArtifactDirectory 'whut-net.ps1'; [IO.File]::WriteAllText($copied,'changed')
    $resume=Get-WhinsetGenesisResume -HandoffPath $report.HandoffPath
    Assert-GenesisTest (-not $resume.Ok -and $resume.Results[0].Status -eq 'MissingOrChanged') 'material changed after preparation blocks ready state'
    Assert-GenesisTest (@(Get-ChildItem -LiteralPath $report.ArtifactDirectory -Filter '*.partial' -Force).Count -eq 0) 'completed staging leaves no partial artifacts'
    # Shared preparation containers use Windows access, not ACL policy scanning.
    function Get-Acl { throw 'An ordinary preparation directory must not trigger ACL inspection.' }
    function Set-Acl { throw 'Existing preparation permissions must not be edited.' }
    Assert-WhinsetGenesisPreparationDirectory -Path $root
    Assert-GenesisTest $true 'ordinary preparation containers are accepted without inspecting or editing ACLs'
    $notDirectory=Join-Path $root 'preparation-file'; [IO.File]::WriteAllText($notDirectory,'preserved')
    Assert-GenesisThrows { Assert-WhinsetGenesisPreparationDirectory -Path $notDirectory } 'a file cannot masquerade as a preparation directory'
    Assert-GenesisTest ([IO.File]::ReadAllText($notDirectory) -ceq 'preserved') 'invalid existing preparation content is preserved'
    Remove-Item Function:\Get-Acl,Function:\Set-Acl -ErrorAction SilentlyContinue
    # Exercise the real desktop menu with a finite answer queue. The setup
    # coordinator boundary returns native objects; its installation, WUTNet,
    # persistence and stop semantics are tested by Run-SetupTests.ps1.
    . (Join-Path $script:WhinsetRoot 'scripts/Start-GenesisWizard.ps1')
    $script:wizardModule=Import-Module (Join-Path $script:WhinsetRoot 'src/Whinset.psd1') -Force -PassThru
    $script:uiFixture=[pscustomobject]@{
        Calls=(New-Object 'Collections.Generic.List[object]')
        Result=[pscustomobject]@{Ok=$true;ExitCode=0;Status='Complete';StopAll=$false;Results=@();Error='';ErrorDetails=$null}
        Throw=''; SaveCalls=0; ResolvedPaths=(New-Object 'Collections.Generic.List[string]')
        UseSavedDefaults=$false
    }
    & $script:wizardModule {
        param($fixture)
        $script:wizardFixture=$fixture
        function script:Get-WhinsetGenesisEnvironment { [pscustomobject]@{IsRealUser=$true;Phase='Desktop'} }
        function script:Invoke-WhinsetSetup {
            param($Settings,[string]$ArtifactDirectory='',[switch]$SkipPreferenceSave)
            $script:wizardFixture.Calls.Add([pscustomobject]@{
                Settings=$Settings; ArtifactDirectory=$ArtifactDirectory
                SkipPreferenceSave=[bool]$SkipPreferenceSave; Progress=$env:WHINSET_PROGRESS
            })
            if ($script:wizardFixture.Throw) { throw $script:wizardFixture.Throw }
            return $script:wizardFixture.Result
        }
        function script:Save-WhinsetDesktopSettings {
            $script:wizardFixture.SaveCalls++
            throw 'The desktop must not save preferences outside its single setup call.'
        }
        function script:Resolve-WhinsetDesktopSettings {
            param([string]$SettingsPath='')
            $script:wizardFixture.ResolvedPaths.Add($SettingsPath)
            $value=Read-WhinsetGenesisSettings -Path $SettingsPath
            if (-not $SettingsPath -and $script:wizardFixture.UseSavedDefaults) {
                $value.Storage.Roots.Apps='D:\existing-apps'
                $value.Selection.Packages=@('Git')
            }
            return $value
        }
    } $script:uiFixture
    function Import-Module { [CmdletBinding()]param($Name,[switch]$Force,[switch]$PassThru) return $script:wizardModule }
    $script:hostOutput=@()
    function Write-Host { param([Parameter(Position=0,ValueFromRemainingArguments=$true)][object[]]$Object,$ForegroundColor) $script:hostOutput+=($Object -join ' ') }
    $script:answers=New-Object 'Collections.Generic.Queue[string]'
    $script:prompts=@(); $script:advancedCalls=@(); $script:logsOpened=0
    $script:latestRun='selected-run'; $script:recoveryRuns=@(); $script:resumeSettingsArgument='not-called'
    function Read-GenesisAnswer {
        param([string]$Prompt)
        $script:prompts+=$Prompt
        if ($script:answers.Count -eq 0) { throw 'Unexpected additional prompt.' }
        $answer=$script:answers.Dequeue()
        if ($answer -ieq 'Q') { throw [OperationCanceledException]::new('Cancelled.') }
        return $answer
    }
    function Open-WhinsetGenesisLogs { param($StateRoot,$SourceRoot) $script:logsOpened++ }
    function Invoke-Whinset {
        param([Parameter(Position=0)]$Command,[Parameter(Position=1)]$Topic,$SettingsPath,$StateDirectory,$Storage,$HandoffPath,$ArtifactDirectory,$Package,$Profile,$PythonVersion,$ConfigureEnvironment,$SkipCondaInit,$RunId,[switch]$Offline,[switch]$Json,[switch]$AcceptAgreements,[switch]$Retry)
        if ($Command -eq 'apply' -or ($Command -eq 'foundation' -and $Topic -eq 'apply')) { throw 'Normal setup must not re-enter the text/JSON CLI or split WUTNet into a second UI call.' }
        $global:LASTEXITCODE=0
        $script:advancedCalls+=[pscustomobject]@{Command=$Command;Topic=$Topic;SettingsPath=$SettingsPath;Package=$Package;RunId=$RunId;Retry=[bool]$Retry}
        if ($Command -eq 'genesis' -and $Topic -eq 'resume') {
            $script:resumeSettingsArgument=[string]$SettingsPath
            $restored=Read-WhinsetGenesisSettings -Path $workflowSettingsPath
            $restored.Selection.Packages=@('WUTNet')
            return ([pscustomobject]@{Ok=$true;ExitCode=0;Settings=$restored;ArtifactDirectory='D:\cache\whinset\prepared-fixture';DriveLettersChanged=$false} | ConvertTo-Json -Depth 30)
        }
        if ($Command -eq 'genesis' -and $Topic -in @('inspect','prepare')) { return }
        if ($Command -eq 'status') {
            $value=[pscustomobject]@{HasRun=$true;Latest=[pscustomobject]@{RunId=$script:latestRun}}
            $script:latestRun='another-newer-run'
            return ($value | ConvertTo-Json -Depth 10)
        }
        if ($Command -eq 'recover') { $script:recoveryRuns+=$RunId; return }
        if ($Command -eq 'plan' -or ($Command -eq 'foundation' -and $Topic -eq 'plan')) { return }
        throw 'Unexpected command in desktop fixture.'
    }
    $script:answers.Enqueue('Q')
    Assert-GenesisThrows { Start-WhinsetGenesisWizard -ConfigurationPath $workflowSettingsPath } 'quit at selection does not deploy'
    Assert-GenesisTest ($script:uiFixture.Calls.Count -eq 0 -and $script:advancedCalls.Count -eq 0) 'selection cancellation invokes neither setup nor the CLI'
    $script:answers.Enqueue('')
    $before=$script:prompts.Count
    $uiCode=Start-WhinsetGenesisWizard -ConfigurationPath $workflowSettingsPath
    Assert-GenesisTest ($uiCode -eq 0 -and $script:uiFixture.Calls.Count -eq 1 -and $script:prompts.Count-$before -eq 1 -and $script:advancedCalls.Count -eq 0) 'Enter calls setup exactly once with one selection prompt and no JSON or planning round'
    Assert-GenesisTest (($script:uiFixture.Calls[-1].Settings.Selection.Packages -join ',') -ceq 'Notepad3,SevenZip,Git,GitHubCLI,fnm,uv') 'default launch preserves exactly the six independent choices'
    Assert-GenesisTest (($script:hostOutput -join "`n").Contains('安装 / 整理当前选择（回车）') -and ($script:hostOutput -join "`n").Contains('保留已有软件，补齐缺项。')) 'main menu describes installation and retaining existing software concisely'
    foreach ($answer in @('2','uv,WUTNet')) { $script:answers.Enqueue($answer) }
    $before=$script:uiFixture.Calls.Count
    $uiCode=Start-WhinsetGenesisWizard -ConfigurationPath $workflowSettingsPath
    Assert-GenesisTest ($uiCode -eq 0 -and $script:uiFixture.Calls.Count -eq ($before+1) -and $script:advancedCalls.Count -eq 0 -and $script:answers.Count -eq 0) 'mixed software and WUTNet choice uses one native setup call without APPLY'
    Assert-GenesisTest (($script:uiFixture.Calls[-1].Settings.Selection.Packages -join ',') -ceq 'uv,WUTNet' -and -not $script:uiFixture.Calls[-1].SkipPreferenceSave) 'the complete selected list reaches the shared coordinator and normal preference saving'
    $orderedKeys=@((& $script:wizardModule { Read-WhinsetCatalog -Path (Join-Path (Get-WhinsetRepositoryRoot) 'config/packages.json') }).Packages | Sort-Object Key | ForEach-Object Key)
    $gitNumber=[array]::IndexOf($orderedKeys,'Git')+1
    foreach ($answer in @('2',[string]$gitNumber)) { $script:answers.Enqueue($answer) }
    $uiCode=Start-WhinsetGenesisWizard -ConfigurationPath $workflowSettingsPath
    Assert-GenesisTest ($uiCode -eq 0 -and ($script:uiFixture.Calls[-1].Settings.Selection.Packages -join ',') -ceq 'Git') 'a displayed numeric choice resolves to exactly its software key'
    foreach ($answer in @('2','7-Zip，GitHub CLI，Git.Git')) { $script:answers.Enqueue($answer) }
    $uiCode=Start-WhinsetGenesisWizard -ConfigurationPath $workflowSettingsPath
    Assert-GenesisTest ($uiCode -eq 0 -and ($script:uiFixture.Calls[-1].Settings.Selection.Packages -join ',') -ceq 'SevenZip,GitHubCLI,Git') 'Chinese commas preserve complete display names with spaces and exact package IDs'
    Assert-GenesisTest (@($script:uiFixture.Calls | Where-Object { $_.Settings.Storage.Roots.Apps -cne 'D:\apps' -or $_.Settings.Storage.Roots.State -cne 'D:\data\whinset' -or $_.Settings.Storage.Roots.Cache -cne 'D:\cache' }).Count -eq 0) 'all choices receive the same separate program, state and cache locations'
    foreach ($input in @('Q','9999','does-not-exist')) {
        $script:answers.Enqueue('2'); $script:answers.Enqueue($input)
        $before=$script:uiFixture.Calls.Count
        Assert-GenesisThrows { Start-WhinsetGenesisWizard -ConfigurationPath $workflowSettingsPath } ('cancelled or invalid custom selection stops before setup: '+$input)
        Assert-GenesisTest ($script:uiFixture.Calls.Count -eq $before) ('no software operation starts for custom input '+$input)
    }
    foreach ($case in @(
        @{Code=1;Stop=$false;Expected='部分任务未完成'},
        @{Code=3;Stop=$true;Expected='已取消'},
        @{Code=4;Stop=$true;Expected='未获得管理员权限'},
        @{Code=3010;Stop=$true;Expected='请重启 Windows'},
        @{Code=1;Stop=$true;Expected='任务已停止'}
    )) {
        $script:uiFixture.Result=[pscustomobject]@{Ok=$false;ExitCode=$case.Code;Status='FixtureIncomplete';StopAll=$case.Stop;Results=@();Error='fixture setup failure';ErrorDetails=$null}
        $script:hostOutput=@(); $script:answers.Enqueue('2'); $script:answers.Enqueue('uv,WUTNet')
        $before=$script:uiFixture.Calls.Count
        $uiCode=Start-WhinsetGenesisWizard -ConfigurationPath $workflowSettingsPath
        Assert-GenesisTest ($uiCode -eq $case.Code -and $script:uiFixture.Calls.Count -eq ($before+1) -and $script:advancedCalls.Count -eq 0 -and ($script:hostOutput -join "`n").Contains($case.Expected)) ('the UI preserves shared setup exit and stop facts without launching another stage: '+$case.Code+'/'+$case.Stop)
    }
    $script:uiFixture.Result=[pscustomobject]@{Ok=$true;ExitCode=0;Status='Complete';StopAll=$false;Results=@();Error='';ErrorDetails=$null}
    $script:answers.Enqueue('2'); $script:answers.Enqueue('WUTNet')
    $before=$script:uiFixture.Calls.Count
    $uiCode=Start-WhinsetGenesisWizard -ConfigurationPath $workflowSettingsPath
    Assert-GenesisTest ($uiCode -eq 0 -and $script:uiFixture.Calls.Count -eq ($before+1) -and ($script:uiFixture.Calls[-1].Settings.Selection.Packages -join ',') -ceq 'WUTNet') 'standalone WUTNet is passed without injecting development or PowerShell packages'
    $script:hostOutput=@(); $script:answers.Enqueue('2'); $script:answers.Enqueue('Chrome')
    $uiCode=Start-WhinsetGenesisWizard -ConfigurationPath $workflowSettingsPath
    Assert-GenesisTest ($uiCode -eq 0 -and ($script:hostOutput -join "`n").Contains('完成。') -and -not ($script:hostOutput -join "`n").Contains('开发环境入口')) 'ordinary application-only setup has a concise completion message'
    $before=$script:uiFixture.Calls.Count
    $uiCode=Start-WhinsetGenesisWizard -ConfigurationPath $workflowSettingsPath -RunMode recover
    Assert-GenesisTest ($uiCode -eq 0 -and $script:uiFixture.Calls.Count -eq $before -and $script:latestRun -ceq 'another-newer-run' -and ($script:recoveryRuns -join ',') -ceq 'selected-run' -and $script:advancedCalls[-1].Retry) 'explicit recovery keeps the chosen run and requires no typed acknowledgement'
    $before=$script:uiFixture.Calls.Count
    $uiCode=Start-WhinsetGenesisWizard -ResumePath 'fixture-handoff.json'
    Assert-GenesisTest ($uiCode -eq 0 -and $script:resumeSettingsArgument -ceq '' -and $script:uiFixture.Calls.Count -eq ($before+1) -and ($script:uiFixture.Calls[-1].Settings.Selection.Packages -join ',') -ceq 'WUTNet') 'handoff selection enters the same setup function without another acknowledgement'
    Assert-GenesisTest ($script:uiFixture.Calls[-1].SkipPreferenceSave -and $script:uiFixture.Calls[-1].ArtifactDirectory -ceq 'D:\cache\whinset\prepared-fixture') 'handoff passes its prepared materials and does not overwrite everyday preferences'
    $script:answers.Enqueue('3'); $before=$script:uiFixture.Calls.Count
    $uiCode=Start-WhinsetGenesisWizard -ConfigurationPath $workflowSettingsPath
    Assert-GenesisTest ($uiCode -eq 0 -and $script:logsOpened -eq 1 -and $script:uiFixture.Calls.Count -eq $before) 'menu 3 opens logs without installing anything'
    $before=$script:uiFixture.Calls.Count; $beforePrompts=$script:prompts.Count
    $uiCode=Start-WhinsetGenesisWizard -ConfigurationPath $workflowSettingsPath -RunMode plan
    Assert-GenesisTest ($uiCode -eq 0 -and $script:uiFixture.Calls.Count -eq $before -and $script:prompts.Count -eq $beforePrompts -and $script:advancedCalls[-1].Command -ceq 'plan') 'explicit plan remains read-only without prompting or invoking setup'
    $oldProgress=[Environment]::GetEnvironmentVariable('WHINSET_PROGRESS','Process')
    try {
        $env:WHINSET_PROGRESS='prior-value'
        $uiCode=Start-WhinsetGenesisWizard -ConfigurationPath $workflowSettingsPath -RunMode apply
        Assert-GenesisTest ($env:WHINSET_PROGRESS -ceq 'prior-value' -and $script:uiFixture.Calls[-1].Progress -ceq '1') 'progress is enabled during the setup call and restored afterwards'
        $script:uiFixture.Throw='fixture coordinator exception'
        Assert-GenesisThrows { Start-WhinsetGenesisWizard -ConfigurationPath $workflowSettingsPath -RunMode apply } 'an uncaught coordinator exception reaches the early logging wrapper'
        Assert-GenesisTest ($env:WHINSET_PROGRESS -ceq 'prior-value') 'progress environment is also restored after a thrown exception'
    } finally { $script:uiFixture.Throw=''; [Environment]::SetEnvironmentVariable('WHINSET_PROGRESS',$oldProgress,'Process') }
    Assert-GenesisTest (@($script:prompts | Where-Object { $_ -match 'APPLY|PREPARE|RETRY|许可|风险' }).Count -eq 0) 'runtime prompts contain no acknowledgement tokens or risk wall'
    foreach ($example in @(
        @{Phase='Verification';InstallationStatus='Existing';VerificationStatus='Failed';Expected='已有软件，验证未通过'},
        @{Phase='Verification';InstallationStatus='Installed';VerificationStatus='Failed';Expected='已安装，验证未通过'},
        @{Phase='Installation';InstallationStatus='Failed';VerificationStatus='NotRun';Expected='安装未完成'},
        @{Phase='Configuration';InstallationStatus='';VerificationStatus='NotRun';Expected='配置未完成'}
    )) {
        $script:hostOutput=@()
        $operation=[pscustomobject]@{Id='fixture:operation';Name='FixtureApp';Status='Failed';Error='fixture operation error';Phase=$example.Phase;InstallationStatus=$example.InstallationStatus;VerificationStatus=$example.VerificationStatus}
        $result=[pscustomobject]@{Results=@($operation);State=[pscustomobject]@{Operations=@($operation)}}
        Write-GenesisResultErrors -Result $result
        Assert-GenesisTest ($script:hostOutput.Count -eq 1 -and ($script:hostOutput -join "`n").Contains($example.Expected+'：FixtureApp:')) ('one authoritative result describes its actual '+$example.Phase+'/'+$example.InstallationStatus+' phase')
    }
    $script:uiFixture.UseSavedDefaults=$true
    $before=$script:uiFixture.Calls.Count; $beforeRecovery=$script:recoveryRuns.Count
    $uiCode=Start-WhinsetGenesisWizard -RunMode apply
    Assert-GenesisTest ($uiCode -eq 0 -and $script:uiFixture.Calls.Count -eq ($before+1) -and $script:recoveryRuns.Count -eq $beforeRecovery -and ($script:uiFixture.Calls[-1].Settings.Selection.Packages -join ',') -ceq 'Git' -and $script:uiFixture.Calls[-1].Settings.Storage.Roots.Apps -ceq 'D:\existing-apps') 'implicit desktop launch uses saved paths and choices through normal setup, not old run recovery'
    $uiCode=Start-WhinsetGenesisWizard -RunMode apply -ConfigurationPath $workflowSettingsPath
    Assert-GenesisTest ($uiCode -eq 0 -and ($script:uiFixture.Calls[-1].Settings.Selection.Packages -join ',') -ceq 'Notepad3,SevenZip,Git,GitHubCLI,fnm,uv' -and $script:uiFixture.Calls[-1].Settings.Storage.Roots.Apps -ceq 'D:\apps') 'explicit settings override saved desktop defaults'
    $beforeResolved=$script:uiFixture.ResolvedPaths.Count
    $uiCode=Start-WhinsetGenesisWizard -ResumePath 'fixture-handoff.json'
    Assert-GenesisTest ($uiCode -eq 0 -and $script:uiFixture.ResolvedPaths.Count -eq $beforeResolved -and $script:uiFixture.Calls[-1].SkipPreferenceSave) 'handoff remains independent of saved desktop defaults and preference writes'
    $before=$script:uiFixture.Calls.Count; $beforeResolved=$script:uiFixture.ResolvedPaths.Count
    $script:hostOutput=@()
    $uiCode=Start-WhinsetGenesisWizard -RunMode inspect
    Assert-GenesisTest ($uiCode -eq 0 -and $script:uiFixture.Calls.Count -eq $before -and $script:uiFixture.ResolvedPaths.Count -eq $beforeResolved -and $script:advancedCalls[-1].SettingsPath -ceq $workflowSettingsPath -and ($script:hostOutput -join "`n").Contains('软件：D:\apps')) 'explicit inspection consistently uses bundled configuration without loading or saving everyday defaults'
    $advancedPath=Join-Path $root 'prepare-settings.json'
    $advancedSettings=Read-WhinsetGenesisSettings -Path $workflowSettingsPath; $advancedSettings.Storage.Roots.Apps='D:\materials-apps'
    [IO.File]::WriteAllText($advancedPath,($advancedSettings | ConvertTo-Json -Depth 20),(New-Object Text.UTF8Encoding($false)))
    $script:hostOutput=@(); $script:answers.Enqueue(''); $script:answers.Enqueue('')
    $uiCode=Start-WhinsetGenesisWizard -RunMode prepare -ConfigurationPath $advancedPath
    Assert-GenesisTest ($uiCode -eq 0 -and $script:uiFixture.Calls.Count -eq $before -and $script:uiFixture.ResolvedPaths.Count -eq $beforeResolved -and $script:advancedCalls[-1].SettingsPath -ceq $advancedPath -and ($script:hostOutput -join "`n").Contains('软件：D:\materials-apps')) 'explicit preparation uses its chosen configuration and remains outside ordinary setup'
    $wutSettings=Read-WhinsetGenesisSettings -Path $workflowSettingsPath; $wutSettings.Selection.Packages=@('WUTNet')
    $wutSettingsPath=Join-Path $root 'wut-only-settings.json'
    [IO.File]::WriteAllText($wutSettingsPath,($wutSettings | ConvertTo-Json -Depth 30),(New-Object Text.UTF8Encoding($false)))
    $before=$script:uiFixture.Calls.Count
    $uiCode=Start-WhinsetGenesisWizard -RunMode plan -ConfigurationPath $wutSettingsPath
    Assert-GenesisTest ($uiCode -eq 0 -and $script:uiFixture.Calls.Count -eq $before -and $script:advancedCalls[-1].Command -ceq 'foundation' -and $script:advancedCalls[-1].Topic -ceq 'plan') 'WUTNet-only plan does not execute setup or initialize storage'
    Assert-GenesisTest ($script:uiFixture.SaveCalls -eq 0) 'desktop UI never performs a second independent preference save'
    Remove-Item Function:\Import-Module,Function:\Write-Host -ErrorAction SilentlyContinue
    Write-Output ("PASS: $count Genesis workflow checks. Native Windows/OOBE/NTFS ACL/CMD/UAC/reboot and vendor downloads NOT RUN.")
} finally { Remove-Item -LiteralPath $root -Recurse -Force -ErrorAction SilentlyContinue }
