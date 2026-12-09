#requires -Version 5.1
# Production operation graph and real temporary state/event files. Installers,
# registry, Windows volumes and UAC are replaced by fixtures and are NOT RUN.
$ErrorActionPreference='Stop'
Set-StrictMode -Version Latest
$script:WhinsetRoot=Split-Path $PSScriptRoot -Parent
. (Join-Path $script:WhinsetRoot 'src/Configuration.ps1')
. (Join-Path $script:WhinsetRoot 'src/SetupNewPC.Core.ps1')
Get-ChildItem -LiteralPath (Join-Path $script:WhinsetRoot 'src/Whinset') -Filter '*.ps1' -File | Sort-Object Name | ForEach-Object { . $_.FullName }
$testRoot=Join-Path ([IO.Path]::GetTempPath()) ('Whinset-light-execution-'+[guid]::NewGuid().ToString('N'))
$oldProgress=$env:WHINSET_PROGRESS
$env:WHINSET_PROGRESS='0'
$script:passed=0;$script:failed=0
function Assert-LightExecution([bool]$Value,[string]$Message='Assertion failed') { if(-not $Value){throw $Message} }
function Test-LightExecution([string]$Name,[scriptblock]$Action) {
    try { & $Action; $script:passed++; Write-Output ('PASS '+$Name) }
    catch { $script:failed++; Write-Output ('FAIL '+$Name+': '+[string]$_+' '+$_.ScriptStackTrace) }
}
function New-LightOperation([string]$Id,[string]$Privilege='user',[string[]]$DependsOn=@()) {
    return [pscustomobject]@{Id=$Id;Name=$Id;Kind='package';Action='install';Privilege=$Privilege;DependsOn=$DependsOn;Recovery=[pscustomobject]@{Class='automatic';Instructions='fixture'};PackageKey=$Id}
}
function New-LightContext([object[]]$Operations) {
    $identity=[pscustomobject]@{ComputerName='fixture';UserSid='S-1-5-21-fixture';BootId='boot';PendingReboot=@()}
    $plan=[pscustomobject]@{RunId=[guid]::NewGuid().ToString('N');PlanHash=([guid]::NewGuid().ToString('N')+'a'*32);Operations=$Operations;Order=@($Operations | ForEach-Object Id);Summary=[pscustomobject]@{RequiresElevation=(@($Operations | Where-Object Privilege -eq 'elevated').Count -gt 0)}}
    $paths=Get-WhinsetRunPaths -StateRoot $testRoot -PlanHash $plan.PlanHash
    New-Item -ItemType Directory -Path $paths.RunDirectory -Force | Out-Null
    $state=New-WhinsetRunState -Plan $plan -Environment $identity -Paths $paths
    return [pscustomobject]@{Plan=$plan;State=$state;Paths=$paths}
}
# Keep the real CLI, setup coordinator, readiness and preference writer. These
# CLI fixtures replace native observations and redirect only the two simulated
# Windows state directories; parsing, selection and atomic JSON writes stay real.
$script:lightAtomicJsonWriter=${function:Write-WhinsetJsonFileAtomically}
$script:lightGenesisJsonReader=${function:Read-WhinsetGenesisJson}
$script:lightCliBoundaries={
    $script:cliWindowsFiles=Join-Path $testRoot ('cli-windows-files-'+[guid]::NewGuid().ToString('N'))
    $script:cliReadyProbes=0;$script:cliPreferenceWrites=@();$script:cliApplyContexts=@()
    function Convert-LightCliFilePath([string]$Path) {
        if ($Path -match '(?i)^D:[\\/](data[\\/]whinset(?:-managed)?(?:[\\/].*)?)$') {
            return (Join-Path $script:cliWindowsFiles ($Matches[1] -replace '[\\/]',[IO.Path]::DirectorySeparatorChar))
        }
        return $Path
    }
    function Test-Path {
        [CmdletBinding(DefaultParameterSetName='Path')]
        param([Parameter(Position=0,ParameterSetName='Path')][string[]]$Path,
            [Parameter(ParameterSetName='LiteralPath')][string[]]$LiteralPath,[string]$PathType='Any')
        $values=if ($PSCmdlet.ParameterSetName -eq 'LiteralPath') { $LiteralPath } else { $Path }
        $mapped=@($values | ForEach-Object { Convert-LightCliFilePath $_ })
        return (Microsoft.PowerShell.Management\Test-Path -LiteralPath $mapped -PathType $PathType)
    }
    function Read-WhinsetGenesisJson {
        param([string]$Path)
        return (& $script:lightGenesisJsonReader -Path (Convert-LightCliFilePath $Path))
    }
    function Write-WhinsetJsonFileAtomically {
        param([string]$Path,$Value,[int]$Depth=40)
        $mapped=Convert-LightCliFilePath $Path
        if ($mapped -cne $Path) { $script:cliPreferenceWrites+=[pscustomobject]@{Path=$Path;Value=$Value} }
        & $script:lightAtomicJsonWriter -Path $mapped -Value $Value -Depth $Depth
    }
    function Test-WhinsetPackageManagerHost { return $true }
    function Get-WhinsetWingetVersion {
        $script:cliReadyProbes++
        return [pscustomobject]@{Available=$true;Version='1.12.0';Output='fixture';ExitCode=0}
    }
    function Invoke-WhinsetPackageManagerRegistration { throw 'Ready WinGet must not request native registration.' }
    function Get-WhinsetStorageVolume {
        param([string]$DriveLetter)
        Assert-LightExecution ($DriveLetter -ceq 'D') 'The fixture must not access another Windows volume.'
        return [pscustomobject]@{DriveLetter='D';VolumeUniqueId='fixture-volume-d';DiskUniqueId='fixture-disk-d';PartitionGuid='';PartitionOffset='';FileSystem='NTFS';BusType='SATA'}
    }
    function Assert-WhinsetStoragePath {
        param([string]$Path,[switch]$RequireExisting)
        $mapped=Convert-LightCliFilePath $Path
        Assert-LightExecution ($mapped -cne $Path -and (Microsoft.PowerShell.Management\Test-Path -LiteralPath $mapped -PathType Container)) 'Preference writes must stay in the simulated bound state directory.'
        return $Path
    }
}
function New-LightCliContext {
    param($Storage,$DataRoot,$Profile,$Package,[bool]$ConfigureEnvironment,[bool]$SkipCondaInit,$PythonVersion)
    $layout=Get-WhinsetStorageLayout -Storage $Storage
    if (@($layout.Bindings).Count -eq 0) { $layout.Bindings=@(Get-WhinsetStorageVolume -DriveLetter D) }
    $selection=Resolve-WhinsetSelection -Catalog (Read-WhinsetCatalog -Path (Join-Path $script:WhinsetRoot 'config/packages.json')) -Profile $Profile -Package $Package
    $request=[pscustomobject]@{Storage=(ConvertTo-WhinsetStorageRequest -Storage $layout);DataRoot=$DataRoot;Packages=@($selection.Packages | ForEach-Object Key);ConfigureEnvironment=$ConfigureEnvironment;SkipCondaInit=$SkipCondaInit;PythonVersion=$PythonVersion}
    $context=New-LightContext @((New-LightOperation Git))
    $context.Plan | Add-Member -NotePropertyName Request -NotePropertyValue $request
    Set-WhinsetOperationRecord -State $context.State -OperationId Git -Status AlreadyInstalled
    $context.State.Status='Succeeded'
    # The mocked core supplies the bound settings that a completed storage
    # operation would have written. The coordinator then saves through the real
    # Save-WhinsetDesktopSettings, including its live-binding comparison.
    $saved=Read-WhinsetGenesisSettings
    $saved.Storage=$request.Storage
    $saved.Selection.Packages=[string[]]$request.Packages
    $saved.Selection.ConfigureEnvironment=$ConfigureEnvironment;$saved.Selection.SkipCondaInit=$SkipCondaInit;$saved.Selection.PythonVersion=$PythonVersion
    & $script:lightAtomicJsonWriter -Path (Convert-LightCliFilePath ($layout.State+'\settings.json')) -Value $saved
    $script:cliApplyContexts+=$context
    return $context
}
# Hash recovery exercises the real package runner, exact inventory probe,
# operation graph and append-only event/state files. Only WinGet and the
# Windows identity observation are simulated; no downloaded code is executed.
function New-LightHashContext {
    param([int]$MaxAttempts=2,[switch]$IncludeIndependent)
    $catalog=Read-WhinsetCatalog -Path (Join-Path $script:WhinsetRoot 'config/packages.json')
    $keys=@('SysinternalsSuite')
    if ($IncludeIndependent) { $keys+='Chrome' }
    $operations=@()
    foreach ($key in $keys) {
        $item=@($catalog.Packages | Where-Object Key -eq $key)[0]
        $operations+=[pscustomobject]@{
            Id=('package:'+$key);Name=$item.Name;Kind='package';Action='install';Privilege='elevated'
            DependsOn=@();Recovery=$item.Recovery;PackageKey=$key;PackageId=$item.Id
            Source=$item.Source;Architecture=$item.Architecture;Scope=$item.Scope;Version=$null;VersionPolicy='latest'
        }
    }
    $context=New-LightContext $operations
    $context.Plan | Add-Member -NotePropertyName Request -NotePropertyValue ([pscustomobject]@{DataRoot='';Storage=$null;Packages=$keys})
    $context.Plan | Add-Member -NotePropertyName Execution -NotePropertyValue ([pscustomobject]@{MaxAttempts=$MaxAttempts;InstallTimeoutSeconds=30})
    $script:lightHashTargetId=$operations[0].PackageId
    return $context
}
function New-LightHashCommandResult {
    param([int]$Code=0,[string]$Output='fixture',[string]$ErrorText='',[switch]$TimedOut)
    return [pscustomobject]@{ExitCode=$Code;Success=($Code -eq 0 -and -not $TimedOut);TimedOut=[bool]$TimedOut;Output=$Output;Error=$ErrorText}
}
function Get-LightHashEvents($Context) {
    return @(Get-Content -LiteralPath $Context.Paths.EventsPath -Encoding UTF8 | ForEach-Object { $_ | ConvertFrom-Json })
}
$script:lightHashBoundaries={
    $script:lightHashMode='recover';$script:lightHashTargetId='';$script:lightHashVersion='2026-10-15'
    $script:lightHashCalls=New-Object 'Collections.Generic.List[object]'
    $script:lightHashInstalled=@{};$script:lightHashInstallCounts=@{};$script:lightHashRefreshed=$false
    function Get-WhinsetMachineIdentity { return [pscustomobject]@{ComputerName='fixture';UserSid='S-1-5-21-fixture'} }
    function Start-Sleep { param($Seconds) }
    function Invoke-WhinsetExternalCommand {
        param($FilePath,$ArgumentList,$TimeoutSeconds)
        Assert-LightExecution ($FilePath -ceq 'winget.exe') 'Hash recovery must not launch a second downloader or unverified executable.'
        $arguments=[string[]]@($ArgumentList)
        $script:lightHashCalls.Add([pscustomobject]@{Arguments=$arguments;Timeout=$TimeoutSeconds})
        Assert-LightExecution ($arguments -notcontains '--ignore-security-hash' -and $arguments -notcontains '--force') 'Hash recovery must preserve validation.'
        switch ($arguments[0]) {
            'source' {
                Assert-LightExecution (($arguments -join '|') -ceq 'source|update|--name|winget|--disable-interactivity') 'Only the named WinGet source may be refreshed.'
                Assert-LightExecution ($TimeoutSeconds -eq 120) 'Source refresh needs its bounded timeout.'
                switch ($script:lightHashMode) {
                    'refresh-failure' { return (New-LightHashCommandResult -Code 55 -Output 'source refresh failed' -ErrorText 'source fixture stderr') }
                    'refresh-timeout' { return (New-LightHashCommandResult -Code -1 -Output 'source refresh timed out' -TimedOut) }
                    'refresh-exception' { throw 'source refresh fixture exception' }
                }
                $script:lightHashRefreshed=$true
                return (New-LightHashCommandResult -Output 'source refreshed')
            }
            'export' {
                $path=$arguments[[array]::IndexOf($arguments,'--output')+1]
                Write-WhinsetJsonFileAtomically -Path $path -Value ([pscustomobject]@{Sources=@([pscustomobject]@{Packages=@([pscustomobject]@{PackageIdentifier=$script:lightHashTargetId;Version=$script:lightHashVersion})})})
                return (New-LightHashCommandResult)
            }
            { $_ -in @('list','install') } {
                $id=$arguments[[array]::IndexOf($arguments,'--id')+1]
                Assert-LightExecution ($arguments -contains '--exact' -and $arguments -contains '--source') 'Exact package identity must be retained.'
                if ($arguments[0] -eq 'list') {
                    if ($script:lightHashInstalled.ContainsKey($id)) { return (New-LightHashCommandResult -Output 'exact installed fixture') }
                    return (New-LightHashCommandResult -Code -1978335212 -Output 'No installed package found')
                }
                if (-not $script:lightHashInstallCounts.ContainsKey($id)) { $script:lightHashInstallCounts[$id]=0 }
                $script:lightHashInstallCounts[$id]++
                if ($id -eq $script:lightHashTargetId) {
                    if ($script:lightHashMode -eq 'ordinary-error') { return (New-LightHashCommandResult -Code -1 -Output 'ordinary install fixture failure') }
                    if ($script:lightHashMode -ne 'recover' -or -not $script:lightHashRefreshed) {
                        return (New-LightHashCommandResult -Code -1978335215 -Output 'Installer hash does not match; hash fixture output' -ErrorText 'hash fixture stderr')
                    }
                }
                $script:lightHashInstalled[$id]=$true
                return (New-LightHashCommandResult -Output 'installed fixture')
            }
            default { throw ('Unexpected WinGet command: '+($arguments -join ' ')) }
        }
    }
}
try {
    Test-LightExecution 'One failed package leaves independent packages runnable and only blocks its dependent' {
        $context=New-LightContext @((New-LightOperation bad),(New-LightOperation good),(New-LightOperation dependent elevated @('bad')))
        $script:executed=@()
        function Invoke-WhinsetOperationInternal { param($Plan,$State,$Operation,$Paths) $script:executed+=$Operation.Id;if($Operation.Id -eq 'bad'){return (New-WhinsetOperationResult -Status Failed -Error 'one-package failure')};return (New-WhinsetOperationResult -Status Succeeded -ExitCode 0) }
        $first=Invoke-WhinsetOperationGraph -Plan $context.Plan -State $context.State -Paths $context.Paths -Privilege user
        $second=Invoke-WhinsetOperationGraph -Plan $context.Plan -State $context.State -Paths $context.Paths -Privilege elevated
        Assert-LightExecution (-not $first.StopAll -and -not $second.StopAll)
        Assert-LightExecution (($script:executed -join ',') -eq 'bad,good')
        Assert-LightExecution ((Get-WhinsetOperationRecord $context.State good).Status -eq 'Succeeded')
        Assert-LightExecution ((Get-WhinsetOperationRecord $context.State dependent).Status -eq 'Blocked')
        $saved=Read-WhinsetRunState $context.Paths.StatePath
        Assert-LightExecution ($saved.Summary.Failed -eq 1 -and $saved.Summary.Succeeded -eq 1 -and $saved.Summary.Blocked -eq 1 -and $saved.ExitCode -eq 1)
        $events=@(Get-Content -LiteralPath $context.Paths.EventsPath | ForEach-Object { $_ | ConvertFrom-Json })
        Assert-LightExecution (@($events | Where-Object { $_.Type -eq 'operation.end' -and $_.OperationId -eq 'dependent' -and $_.Name -eq 'dependent' }).Count -eq 1)
    }
    Test-LightExecution 'A pending foreign-privilege dependency does not hide another failed dependency' {
        $context=New-LightContext @((New-LightOperation foreign elevated),(New-LightOperation failed),(New-LightOperation dependent user @('foreign','failed')),(New-LightOperation independent))
        Set-WhinsetOperationRecord -State $context.State -OperationId failed -Status Failed -Error fixture
        $script:executed=@()
        function Invoke-WhinsetOperationInternal { param($Plan,$State,$Operation,$Paths) $script:executed+=$Operation.Id;return (New-WhinsetOperationResult -Status Succeeded -ExitCode 0) }
        [void](Invoke-WhinsetOperationGraph -Plan $context.Plan -State $context.State -Paths $context.Paths -Privilege user)
        Assert-LightExecution ((Get-WhinsetOperationRecord $context.State dependent).Status -eq 'Blocked')
        Assert-LightExecution (($script:executed -join ',') -eq 'independent')
    }
    Test-LightExecution 'A later graph phase never retries an already failed package' {
        $context=New-LightContext @((New-LightOperation bad),(New-LightOperation good))
        $script:executed=@()
        function Invoke-WhinsetOperationInternal { param($Plan,$State,$Operation,$Paths) $script:executed+=$Operation.Id;return (New-WhinsetOperationResult -Status Failed -Error fixture) }
        [void](Invoke-WhinsetOperationGraph -Plan $context.Plan -State $context.State -Paths $context.Paths -Privilege user)
        [void](Invoke-WhinsetOperationGraph -Plan $context.Plan -State $context.State -Paths $context.Paths -Privilege user)
        Assert-LightExecution (($script:executed -join ',') -eq 'bad,good')
        Assert-LightExecution ((Get-WhinsetOperationRecord $context.State bad).Attempts -eq 1)
    }
    Test-LightExecution 'An installer timeout still stops later installers' {
        $context=New-LightContext @((New-LightOperation timeout),(New-LightOperation later))
        function Invoke-WhinsetOperationInternal { param($Plan,$State,$Operation,$Paths) return (New-WhinsetOperationResult -Status Failed -Error 'process timed out' -StopAll) }
        $phase=Invoke-WhinsetOperationGraph -Plan $context.Plan -State $context.State -Paths $context.Paths -Privilege user
        Assert-LightExecution ($phase.StopAll -and (Get-WhinsetOperationRecord $context.State later).Status -eq 'Pending')
        Assert-LightExecution ((Read-WhinsetRunState $context.Paths.StatePath).Summary.Failed -eq 1)
    }
    Test-LightExecution 'A real reboot result is retained and later installation waits' {
        $context=New-LightContext @((New-LightOperation restart),(New-LightOperation later))
        function Invoke-WhinsetOperationInternal { param($Plan,$State,$Operation,$Paths) return (New-WhinsetOperationResult -Status AwaitingReboot -RebootRequired -ExitCode 3010) }
        [void](Invoke-WhinsetOperationGraph -Plan $context.Plan -State $context.State -Paths $context.Paths -Privilege user)
        Assert-LightExecution ($context.State.RebootRequired -and (Get-WhinsetOperationRecord $context.State later).Status -eq 'Pending')
        Assert-LightExecution ((Read-WhinsetRunState $context.Paths.StatePath).ExitCode -eq 3010)
    }
    Test-LightExecution 'Default progress emits no records and cannot pollute JSON stdout' {
        $env:WHINSET_PROGRESS='0'
        $capture=@(& {Write-WhinsetOperationProgress -Operation (New-LightOperation Git) -Status Running} 6>&1)
        Assert-LightExecution ($capture.Count -eq 0)
    }
    Test-LightExecution 'Interactive progress names the item and reports start and failure through host output' {
        $env:WHINSET_PROGRESS='1'
        $capture=@(& {Write-WhinsetOperationProgress -Operation (New-LightOperation Git) -Status Running;Write-WhinsetOperationProgress -Operation (New-LightOperation Git) -Status Failed -ErrorText "one error`nwith detail"} 6>&1)
        Assert-LightExecution ($capture.Count -eq 3 -and ($capture -join '|') -match 'Git' -and ($capture -join '|') -match 'one error with detail')
        $env:WHINSET_PROGRESS='0'
    }
    Test-LightExecution 'Native desktop packages install without exceptions and verify by exact inventory' {
        $settings=Get-Content -LiteralPath (Join-Path $script:WhinsetRoot 'config/genesis.json') -Raw | ConvertFrom-Json
        $catalog=Get-Content -LiteralPath (Join-Path $script:WhinsetRoot 'config/packages.json') -Raw | ConvertFrom-Json
        $settings.Storage.Policy.SystemInstallExceptions=@()
        function Assert-WhinsetStorageBindings { param($Storage) }
        function Test-WhinsetPackageInstalled { param($Package,[switch]$AcceptAgreements) return [pscustomobject]@{Installed=($script:nativeInstalls -gt 0);VersionVerified=$true;Error='';ExitCode=0} }
        function Get-WhinsetPackageDiscovery { param($Package,$Storage,$Probe) return [pscustomobject]@{Status=$(if($Probe.Installed){'Installed'}else{'Missing'});Reusable=[bool]$Probe.Installed;DirectoryCompliance='Unknown';Path='';Detail='fixture'} }
        function Initialize-WhinsetStorageProcess { param($Plan) }
        function Assert-WhinsetPackageLocation { throw 'Native package must not fabricate a requested path.' }
        function Invoke-WhinsetExternalCommand { param($FilePath,$ArgumentList,$TimeoutSeconds) $script:nativeInstalls++;Assert-LightExecution ($FilePath -eq 'winget.exe' -and $ArgumentList -contains $script:nativeId -and $ArgumentList -notcontains '--location');return [pscustomobject]@{Success=$true;ExitCode=0;TimedOut=$false;Output='fixture';Error=''} }
        foreach($key in @('Chrome','PowerShell7','Bitwarden','ClashVerge','PixPin','PotPlayer','CrystalDiskInfo')) {
            $item=@($catalog.Packages | Where-Object Key -eq $key)[0]
            $script:nativeInstalls=0;$script:nativeId=$item.Id
            $plan=[pscustomobject]@{Request=[pscustomobject]@{DataRoot='';Storage=$settings.Storage;Packages=@($key)};Execution=[pscustomobject]@{MaxAttempts=1;InstallTimeoutSeconds=30}}
            $operation=[pscustomobject]@{Id="package:$key";Action='install';PlannedAction='install';PackageKey=$key;PackageId=$item.Id;Source=$item.Source;Architecture=$item.Architecture;Scope=$item.Scope;Version=$null;VersionPolicy='latest'}
            $paths=[pscustomobject]@{RunDirectory=$testRoot}
            $result=Invoke-WhinsetPackageOperation -Plan $plan -State ([pscustomobject]@{}) -Operation $operation -Paths $paths
            Assert-LightExecution ($result.Status -eq 'Succeeded' -and $script:nativeInstalls -eq 1 -and $result.RecoveryData.DirectoryCompliance -eq 'Unknown') "$key must install through native location and exact identity."
        }
    }
    Test-LightExecution 'A previously requested installation in the wrong directory is not mislabeled as already installed' {
        $settings=Get-Content -LiteralPath (Join-Path $script:WhinsetRoot 'config/genesis.json') -Raw | ConvertFrom-Json
        $plan=[pscustomobject]@{Request=[pscustomobject]@{DataRoot='';Storage=$settings.Storage;Packages=@('uv')}}
        $operation=[pscustomobject]@{Id='package:uv';Action='install';PlannedAction='install';PackageKey='uv';PackageId='astral-sh.uv';Source='winget';Architecture='auto';Scope='user';Version=$null;VersionPolicy='latest'}
        function Assert-WhinsetStorageBindings { param($Storage) }
        function Test-WhinsetPackageInstalled { param($Package,[switch]$AcceptAgreements) return [pscustomobject]@{Installed=$true;VersionVerified=$true;Error='';ExitCode=0} }
        function Get-WhinsetPackageDiscovery { param($Package,$Storage,$Probe) return [pscustomobject]@{Status='Installed';Reusable=$true;DirectoryCompliance='Compliant';Path='D:\apps\wrong-leaf\uv.exe';Detail='fixture'} }
        function Get-WhinsetOperationRecord { param($State,$OperationId) return [pscustomobject]@{Attempts=1} }
        function Assert-WhinsetPackageLocation { param($Key,$Location,$Storage) if($Location -ne 'D:\apps\uv'){throw 'Incorrect requested target'};throw 'Requested location is missing' }
        function Invoke-WhinsetExternalCommand { throw 'A duplicate installer must not start.' }
        $errorText=''
        try { $null=Invoke-WhinsetPackageOperation -Plan $plan -State ([pscustomobject]@{}) -Operation $operation -Paths ([pscustomobject]@{}) } catch { $errorText=$_.Exception.Message }
        Assert-LightExecution ($errorText -eq 'Requested location is missing')
    }
    Test-LightExecution 'Existing named system-location exceptions remain compatible' {
        $settings=Get-Content -LiteralPath (Join-Path $script:WhinsetRoot 'config/genesis.json') -Raw | ConvertFrom-Json
        $settings.Storage.Policy.SystemInstallExceptions=@('PowerShell7')
        $plan=[pscustomobject]@{Request=[pscustomobject]@{DataRoot='';Storage=$settings.Storage;Packages=@('PowerShell7')};Execution=[pscustomobject]@{MaxAttempts=1;InstallTimeoutSeconds=30}}
        $operation=[pscustomobject]@{Id='package:PowerShell7';Action='install';PlannedAction='install';PackageKey='PowerShell7';PackageId='Microsoft.PowerShell';Source='winget';Architecture='auto';Scope='machine';Version=$null;VersionPolicy='latest'}
        $script:probes=0;$script:installs=0
        function Assert-WhinsetStorageBindings { param($Storage) }
        function Test-WhinsetPackageInstalled { param($Package,[switch]$AcceptAgreements) $script:probes++;return [pscustomobject]@{Installed=($script:probes -gt 1);VersionVerified=$true;Error='';ExitCode=0} }
        function Get-WhinsetPackageDiscovery { param($Package,$Storage,$Probe) return [pscustomobject]@{Status=$(if($Probe.Installed){'Installed'}else{'Missing'});Reusable=[bool]$Probe.Installed;DirectoryCompliance='Exception';Path=$(if($Probe.Installed){'C:\Program Files\PowerShell\7\pwsh.exe'}else{''});Detail='fixture'} }
        function Initialize-WhinsetStorageProcess { param($Plan) }
        function Assert-WhinsetPackageLocation { throw 'An explicit native-location package has no fabricated D target.' }
        function Invoke-WhinsetExternalCommand { param($FilePath,$ArgumentList,$TimeoutSeconds) $script:installs++;Assert-LightExecution ($FilePath -eq 'winget.exe' -and $ArgumentList -contains 'Microsoft.PowerShell' -and $ArgumentList -notcontains '--location');return [pscustomobject]@{Success=$true;ExitCode=0;TimedOut=$false;Output='fixture';Error=''} }
        $paths=[pscustomobject]@{RunDirectory=$testRoot}
        $result=Invoke-WhinsetPackageOperation -Plan $plan -State ([pscustomobject]@{}) -Operation $operation -Paths $paths
        Assert-LightExecution ($result.Status -eq 'Succeeded' -and $script:installs -eq 1 -and $result.RecoveryData.DirectoryCompliance -eq 'Exception')
    }
    Test-LightExecution 'Hash mismatch refreshes one source and retries the exact pinned install before real verification' {
        . $script:lightHashBoundaries
        $context=New-LightHashContext
        $operation=$context.Plan.Operations[0]
        $operation.Version=$script:lightHashVersion;$operation.VersionPolicy='pinned';$operation.Scope='auto';$operation.Architecture='arm64'
        $oldTemp=$env:TEMP;$env:TEMP=$testRoot
        try {
            $phase=Invoke-WhinsetOperationGraph -Plan $context.Plan -State $context.State -Paths $context.Paths -Privilege elevated
            $record=Get-WhinsetOperationRecord $context.State $operation.Id
            Assert-LightExecution ($record.Status -eq 'Succeeded' -and $record.InstallationStatus -eq 'Installed' -and $record.VerificationStatus -eq 'Passed' -and -not $phase.StopAll) 'A recovered download still needs exact live identity/version verification.'
            $installs=@($script:lightHashCalls | Where-Object { $_.Arguments[0] -eq 'install' })
            $refreshes=@($script:lightHashCalls | Where-Object { $_.Arguments[0] -eq 'source' })
            Assert-LightExecution ($installs.Count -eq 2 -and $refreshes.Count -eq 1)
            Assert-LightExecution (($installs[0].Arguments -join '|') -ceq ($installs[1].Arguments -join '|')) 'Retry must retain all original installation parameters.'
            Assert-LightExecution ($installs[1].Arguments -contains '--version' -and $installs[1].Arguments -contains $script:lightHashVersion -and $installs[1].Arguments -contains 'arm64' -and $installs[1].Arguments -contains '--no-upgrade')
            Assert-LightExecution ($installs[0].Timeout -eq 30 -and $installs[1].Timeout -eq 30)
            Assert-LightExecution (@($script:lightHashCalls | Where-Object { $_.Arguments[0] -eq 'export' }).Count -eq 1) 'The real pinned-version inventory check must run after installation.'
            $events=Get-LightHashEvents $context
            Assert-LightExecution (@($events | Where-Object Type -eq 'source.refresh.start').Count -eq 1 -and @($events | Where-Object Type -eq 'source.refresh.end').Count -eq 1)
            $ends=@($events | Where-Object Type -eq 'install.end')
            Assert-LightExecution ($ends.Count -eq 2 -and $ends[0].ExitCode -eq -1978335215 -and $ends[1].ExitCode -eq 0)
        } finally { [Environment]::SetEnvironmentVariable('TEMP',$oldTemp,'Process') }
    }
    Test-LightExecution 'Persistent hash mismatch stops after one refreshed retry even when five attempts are allowed' {
        . $script:lightHashBoundaries
        $script:lightHashMode='persistent'
        $context=New-LightHashContext -MaxAttempts 5 -IncludeIndependent
        $phase=Invoke-WhinsetOperationGraph -Plan $context.Plan -State $context.State -Paths $context.Paths -Privilege elevated
        $record=Get-WhinsetOperationRecord $context.State 'package:SysinternalsSuite'
        Assert-LightExecution ($record.Status -eq 'Failed' -and $record.Phase -eq 'Installation' -and $record.ExitCode -eq -1978335215 -and -not $phase.StopAll)
        Assert-LightExecution ($script:lightHashInstallCounts[$script:lightHashTargetId] -eq 2 -and @($script:lightHashCalls | Where-Object { $_.Arguments[0] -eq 'source' }).Count -eq 1) 'A second mismatch must not repeat the same failed download through all generic retries.'
        Assert-LightExecution ($record.ErrorDetails.ExitCode -eq -1978335215 -and $record.ErrorDetails.Output -like '*hash fixture output*' -and $record.ErrorDetails.ErrorOutput -ceq 'hash fixture stderr') 'Installer diagnostics must survive the source-refresh branch.'
        Assert-LightExecution ((Get-WhinsetOperationRecord $context.State 'package:Chrome').Status -eq 'Succeeded') 'An independent software item must continue after hash mismatch.'
    }
    Test-LightExecution 'Source refresh failure preserves the original hash error and does not start another installer' {
        . $script:lightHashBoundaries
        $script:lightHashMode='refresh-failure'
        $context=New-LightHashContext -MaxAttempts 5
        $phase=Invoke-WhinsetOperationGraph -Plan $context.Plan -State $context.State -Paths $context.Paths -Privilege elevated
        $record=Get-WhinsetOperationRecord $context.State 'package:SysinternalsSuite'
        Assert-LightExecution ($record.Status -eq 'Failed' -and $record.ExitCode -eq -1978335215 -and -not $phase.StopAll -and $script:lightHashInstallCounts[$script:lightHashTargetId] -eq 1)
        Assert-LightExecution ($record.ErrorDetails.Command -ceq 'winget.exe' -and $record.ErrorDetails.Arguments[0] -ceq 'install' -and $record.ErrorDetails.Output -like '*hash fixture output*')
        $events=Get-LightHashEvents $context
        $refresh=@($events | Where-Object Type -eq 'source.refresh.end')
        Assert-LightExecution ($refresh.Count -eq 1 -and $refresh[0].ExitCode -eq 55 -and -not $refresh[0].TimedOut)
        Assert-LightExecution (@($events | Where-Object Type -eq 'install.end').Count -eq 1)
    }
    Test-LightExecution 'Source refresh timeout is separate from installer timeout and permits independent software' {
        . $script:lightHashBoundaries
        $script:lightHashMode='refresh-timeout'
        $context=New-LightHashContext -MaxAttempts 5 -IncludeIndependent
        $phase=Invoke-WhinsetOperationGraph -Plan $context.Plan -State $context.State -Paths $context.Paths -Privilege elevated
        $record=Get-WhinsetOperationRecord $context.State 'package:SysinternalsSuite'
        Assert-LightExecution ($record.Status -eq 'Failed' -and $record.ExitCode -eq -1978335215 -and -not $phase.StopAll -and $script:lightHashInstallCounts[$script:lightHashTargetId] -eq 1)
        Assert-LightExecution ($record.ErrorDetails.Output -like '*hash fixture output*' -and (Get-WhinsetOperationRecord $context.State 'package:Chrome').Status -eq 'Succeeded')
        $events=Get-LightHashEvents $context
        $refresh=@($events | Where-Object Type -eq 'source.refresh.end')
        Assert-LightExecution ($refresh.Count -eq 1 -and $refresh[0].TimedOut -and $refresh[0].ExitCode -eq -1)
        Assert-LightExecution (@($events | Where-Object { $_.Type -eq 'install.end' -and $_.TimedOut }).Count -eq 0) 'A source refresh must not create a false installer-timeout reboot gate.'
    }
    Test-LightExecution 'Source refresh exception is recorded separately without replacing installer diagnostics' {
        . $script:lightHashBoundaries
        $script:lightHashMode='refresh-exception'
        $context=New-LightHashContext -MaxAttempts 5
        $phase=Invoke-WhinsetOperationGraph -Plan $context.Plan -State $context.State -Paths $context.Paths -Privilege elevated
        $record=Get-WhinsetOperationRecord $context.State 'package:SysinternalsSuite'
        Assert-LightExecution ($record.Status -eq 'Failed' -and $record.ExitCode -eq -1978335215 -and -not $phase.StopAll -and $script:lightHashInstallCounts[$script:lightHashTargetId] -eq 1)
        Assert-LightExecution ($record.ErrorDetails.Output -like '*hash fixture output*' -and $record.ErrorDetails.Arguments[0] -ceq 'install')
        $events=Get-LightHashEvents $context
        $exceptions=@($events | Where-Object Type -eq 'source.refresh.exception')
        Assert-LightExecution ($exceptions.Count -eq 1 -and ($exceptions[0] | ConvertTo-Json -Depth 10 -Compress) -like '*source refresh fixture exception*')
        Assert-LightExecution (@($events | Where-Object Type -eq 'source.refresh.start').Count -eq 1 -and @($events | Where-Object Type -eq 'install.end').Count -eq 1)
    }
    Test-LightExecution 'Ordinary installer failures retain their retry limit and never refresh software sources' {
        . $script:lightHashBoundaries
        $script:lightHashMode='ordinary-error'
        $context=New-LightHashContext -MaxAttempts 3
        $phase=Invoke-WhinsetOperationGraph -Plan $context.Plan -State $context.State -Paths $context.Paths -Privilege elevated
        $record=Get-WhinsetOperationRecord $context.State 'package:SysinternalsSuite'
        Assert-LightExecution ($record.Status -eq 'Failed' -and $record.ExitCode -eq -1 -and -not $phase.StopAll -and $script:lightHashInstallCounts[$script:lightHashTargetId] -eq 3)
        Assert-LightExecution (@($script:lightHashCalls | Where-Object { $_.Arguments[0] -eq 'source' }).Count -eq 0)
        Assert-LightExecution (@(Get-LightHashEvents $context | Where-Object { $_.Type -like 'source.refresh.*' }).Count -eq 0)
    }
    Test-LightExecution 'Explicit one-attempt requests do not trigger an extra hash refresh or install' {
        . $script:lightHashBoundaries
        $context=New-LightHashContext -MaxAttempts 1
        $phase=Invoke-WhinsetOperationGraph -Plan $context.Plan -State $context.State -Paths $context.Paths -Privilege elevated
        $record=Get-WhinsetOperationRecord $context.State 'package:SysinternalsSuite'
        Assert-LightExecution ($record.Status -eq 'Failed' -and $record.ExitCode -eq -1978335215 -and -not $phase.StopAll -and $script:lightHashInstallCounts[$script:lightHashTargetId] -eq 1)
        Assert-LightExecution (@($script:lightHashCalls | Where-Object { $_.Arguments[0] -eq 'source' }).Count -eq 0)
    }
    Test-LightExecution 'Elevated progress reads real flat events once and ignores unrelated event records' {
        $context=New-LightContext @((New-LightOperation Git elevated))
        $script:progressRecords=@()
        function Write-WhinsetOperationProgress { param($Operation,$Status,$ErrorText) $script:progressRecords+=[pscustomobject]@{Id=$Operation.Id;Name=$Operation.Name;Status=$Status;Error=$ErrorText} }
        Write-WhinsetRunEvent -RunDirectory $context.Paths.RunDirectory -Type elevation.start
        Write-WhinsetRunEvent -RunDirectory $context.Paths.RunDirectory -Type operation.start -Data @{OperationId='Git';Name='untrusted event name'}
        Write-WhinsetRunEvent -RunDirectory $context.Paths.RunDirectory -Type install.end -Data @{OperationId='Git';Status='Succeeded'}
        Write-WhinsetRunEvent -RunDirectory $context.Paths.RunDirectory -Type operation.end -Data @{OperationId='unknown';Status='Failed'}
        Write-WhinsetRunEvent -RunDirectory $context.Paths.RunDirectory -Type operation.end -Data @{OperationId='Git';Status='Failed';Error='磁盘写入失败'}
        $cursor=@{Index=0};$env:WHINSET_PROGRESS='1'
        try {
            Write-WhinsetElevatedProgress -Plan $context.Plan -Paths $context.Paths -Cursor $cursor
            Write-WhinsetElevatedProgress -Plan $context.Plan -Paths $context.Paths -Cursor $cursor
            Assert-LightExecution ($cursor.Index -eq 5 -and $script:progressRecords.Count -eq 2)
            Assert-LightExecution (($script:progressRecords.Status -join ',') -eq 'Running,Failed')
            Assert-LightExecution ($script:progressRecords[0].Name -eq 'Git' -and $script:progressRecords[1].Error -eq '磁盘写入失败')
        } finally { $env:WHINSET_PROGRESS='0' }
    }
    Test-LightExecution 'Elevated progress retries a partial final line after completion without repeating prior output' {
        $context=New-LightContext @((New-LightOperation Git elevated))
        $script:progressRecords=@()
        function Write-WhinsetOperationProgress { param($Operation,$Status,$ErrorText) $script:progressRecords+=[pscustomobject]@{Status=$Status;Error=$ErrorText} }
        Write-WhinsetRunEvent -RunDirectory $context.Paths.RunDirectory -Type operation.start -Data @{OperationId='Git'}
        $line=ConvertTo-WhinsetJson -Value ([ordered]@{Type='operation.end';OperationId='Git';Status='Failed';Error='安装失败，稍后重试'}) -Compress
        $split=[int][Math]::Floor($line.Length/2)
        $encoding=New-Object Text.UTF8Encoding($false)
        [IO.File]::AppendAllText($context.Paths.EventsPath,$line.Substring(0,$split),$encoding)
        $cursor=@{Index=0};$env:WHINSET_PROGRESS='1'
        try {
            Write-WhinsetElevatedProgress -Plan $context.Plan -Paths $context.Paths -Cursor $cursor
            Assert-LightExecution ($cursor.Index -eq 1 -and $script:progressRecords.Count -eq 1 -and $script:progressRecords[0].Status -eq 'Running')
            [IO.File]::AppendAllText($context.Paths.EventsPath,($line.Substring($split)+[Environment]::NewLine),$encoding)
            Write-WhinsetElevatedProgress -Plan $context.Plan -Paths $context.Paths -Cursor $cursor
            Write-WhinsetElevatedProgress -Plan $context.Plan -Paths $context.Paths -Cursor $cursor
            Assert-LightExecution ($cursor.Index -eq 2 -and $script:progressRecords.Count -eq 2)
            Assert-LightExecution ($script:progressRecords[1].Status -eq 'Failed' -and $script:progressRecords[1].Error -eq '安装失败，稍后重试')
        } finally { $env:WHINSET_PROGRESS='0' }
    }
    Test-LightExecution 'A damaged middle event does not hide later elevated progress' {
        $context=New-LightContext @((New-LightOperation Git elevated))
        $script:progressRecords=@()
        function Write-WhinsetOperationProgress { param($Operation,$Status,$ErrorText) $script:progressRecords+=$Status }
        Write-WhinsetRunEvent -RunDirectory $context.Paths.RunDirectory -Type operation.start -Data @{OperationId='Git'}
        [IO.File]::AppendAllText($context.Paths.EventsPath,('{invalid'+[Environment]::NewLine),(New-Object Text.UTF8Encoding($false)))
        Write-WhinsetRunEvent -RunDirectory $context.Paths.RunDirectory -Type operation.end -Data @{OperationId='Git';Status='Succeeded'}
        $cursor=@{Index=0};$env:WHINSET_PROGRESS='1'
        try {
            Write-WhinsetElevatedProgress -Plan $context.Plan -Paths $context.Paths -Cursor $cursor
            Assert-LightExecution ($cursor.Index -eq 3 -and ($script:progressRecords -join ',') -eq 'Running,Succeeded')
        } finally { $env:WHINSET_PROGRESS='0' }
    }
    Test-LightExecution 'Missing logs and disabled progress preserve the cursor until the next enabled read' {
        $context=New-LightContext @((New-LightOperation Git elevated))
        $script:progressRecords=@()
        function Write-WhinsetOperationProgress { param($Operation,$Status,$ErrorText) $script:progressRecords+=$Status }
        $cursor=@{Index=0};$env:WHINSET_PROGRESS='1'
        try {
            Write-WhinsetElevatedProgress -Plan $context.Plan -Paths $context.Paths -Cursor $cursor
            Assert-LightExecution ($cursor.Index -eq 0 -and $script:progressRecords.Count -eq 0)
            Write-WhinsetRunEvent -RunDirectory $context.Paths.RunDirectory -Type operation.start -Data @{OperationId='Git'}
            $env:WHINSET_PROGRESS='0'
            Write-WhinsetElevatedProgress -Plan $context.Plan -Paths $context.Paths -Cursor $cursor
            Assert-LightExecution ($cursor.Index -eq 0 -and $script:progressRecords.Count -eq 0)
            $env:WHINSET_PROGRESS='1'
            Write-WhinsetElevatedProgress -Plan $context.Plan -Paths $context.Paths -Cursor $cursor
            Assert-LightExecution ($cursor.Index -eq 1 -and ($script:progressRecords -join ',') -eq 'Running')
        } finally { $env:WHINSET_PROGRESS='0' }
    }
    Test-LightExecution 'CLI apply uses bundled split storage and default packages without a second agreement switch' {
        . $script:lightCliBoundaries
        $oldStorage=$env:WHINSET_STORAGE_CONFIG;$oldDataRoot=$env:WHINSET_DATA_ROOT
        $env:WHINSET_STORAGE_CONFIG=$null;$env:WHINSET_DATA_ROOT=$null
        $script:cliApplyRequest=$null
        function Invoke-WhinsetApply {
            param($Storage,$DataRoot,$StateDirectory,$Profile,$Package,[switch]$AcceptAgreements,[switch]$ConfigureEnvironment,[switch]$SkipCondaInit,$PythonVersion,[switch]$FreshRun)
            $script:cliApplyRequest=[pscustomobject]@{Storage=$Storage;DataRoot=$DataRoot;StateDirectory=$StateDirectory;Profile=$Profile;Packages=$Package;Accepted=[bool]$AcceptAgreements;ConfigureEnvironment=[bool]$ConfigureEnvironment;SkipCondaInit=[bool]$SkipCondaInit;PythonVersion=$PythonVersion;FreshRun=[bool]$FreshRun}
            $context=New-LightCliContext -Storage $Storage -DataRoot $DataRoot -Profile $Profile -Package $Package -ConfigureEnvironment ([bool]$ConfigureEnvironment) -SkipCondaInit ([bool]$SkipCondaInit) -PythonVersion $PythonVersion
            return [pscustomobject]@{ExitCode=0;Status='Succeeded';State=$context.State;Plan=$context.Plan;Paths=$context.Paths}
        }
        try {
            $output=@(Invoke-Whinset apply -Json)
            Assert-LightExecution ($output.Count -eq 1) 'CLI JSON output must contain one JSON document.'
            $result=$output[0] | ConvertFrom-Json
            Assert-LightExecution ($global:LASTEXITCODE -eq 0 -and $result.Ok) ('CLI apply failed: '+$output[0])
            Assert-LightExecution ($null -ne $script:cliApplyRequest -and $script:cliApplyRequest.Accepted)
            Assert-LightExecution ($script:cliApplyRequest.Profile -eq 'Custom' -and ($script:cliApplyRequest.Packages -join ',') -eq 'Notepad3,SevenZip,Git,GitHubCLI,fnm,uv')
            Assert-LightExecution ($script:cliApplyRequest.Storage.Roots.Apps -eq 'D:\apps' -and $script:cliApplyRequest.StateDirectory -eq 'D:\data\whinset' -and -not $script:cliApplyRequest.DataRoot)
            Assert-LightExecution ($script:cliApplyRequest.ConfigureEnvironment -and $script:cliApplyRequest.SkipCondaInit -and $script:cliApplyRequest.PythonVersion -eq '3.15')
            Assert-LightExecution ($script:cliApplyRequest.FreshRun -and $script:cliReadyProbes -eq 1 -and $script:cliApplyContexts.Count -eq 1)
            Assert-LightExecution ($result.Results.Count -eq 1 -and $result.Results[0].Status -ceq 'AlreadyInstalled' -and (Get-WhinsetCanonicalJson $result.Results) -ceq (Get-WhinsetCanonicalJson $result.State.Operations)) 'Unified CLI Results must preserve the core operation records.'
            Assert-LightExecution ($script:cliPreferenceWrites.Count -eq 1 -and $script:cliPreferenceWrites[0].Path -ceq 'D:\data\whinset\settings.json' -and $script:cliPreferenceWrites[0].Value.Storage.Bindings[0].VolumeUniqueId -ceq 'fixture-volume-d') 'The real preference saver must retain the bound storage in its isolated file.'
        } finally {
            [Environment]::SetEnvironmentVariable('WHINSET_STORAGE_CONFIG',$oldStorage,'Process')
            [Environment]::SetEnvironmentVariable('WHINSET_DATA_ROOT',$oldDataRoot,'Process')
        }
    }
    Test-LightExecution 'Managed CLI storage keeps its bindings and default selection while explicit selectors retain priority' {
        . $script:lightCliBoundaries
        $oldStorage=$env:WHINSET_STORAGE_CONFIG;$oldDataRoot=$env:WHINSET_DATA_ROOT
        $settings=Read-WhinsetGenesisSettings -Path (Join-Path $script:WhinsetRoot 'config/genesis.json')
        $settings.Storage.Roots.State='D:\data\whinset-managed'
        $settings.Storage.Bindings=@([pscustomobject]@{DriveLetter='D';VolumeUniqueId='fixture-volume-d';DiskUniqueId='fixture-disk-d';PartitionGuid='';PartitionOffset='';FileSystem='NTFS';BusType='SATA'})
        $managedPath=Join-Path $testRoot 'managed-storage.json'
        Write-WhinsetJsonFileAtomically -Path $managedPath -Value $settings.Storage
        $env:WHINSET_STORAGE_CONFIG=$managedPath;$env:WHINSET_DATA_ROOT=$null
        $script:cliApplyRequests=@()
        function Invoke-WhinsetApply {
            param($Storage,$DataRoot,$StateDirectory,$Profile,$Package,[switch]$AcceptAgreements,[switch]$ConfigureEnvironment,[switch]$SkipCondaInit,$PythonVersion,[switch]$FreshRun)
            $script:cliApplyRequests+=[pscustomobject]@{Storage=$Storage;StateDirectory=$StateDirectory;Profile=$Profile;Packages=@($Package);Accepted=[bool]$AcceptAgreements;ConfigureEnvironment=[bool]$ConfigureEnvironment;SkipCondaInit=[bool]$SkipCondaInit;PythonVersion=$PythonVersion;FreshRun=[bool]$FreshRun}
            $context=New-LightCliContext -Storage $Storage -DataRoot $DataRoot -Profile $Profile -Package $Package -ConfigureEnvironment ([bool]$ConfigureEnvironment) -SkipCondaInit ([bool]$SkipCondaInit) -PythonVersion $PythonVersion
            return [pscustomobject]@{ExitCode=0;Status='Succeeded';State=$context.State;Plan=$context.Plan;Paths=$context.Paths}
        }
        try {
            $first=Invoke-Whinset apply -Json | ConvertFrom-Json
            Assert-LightExecution ($global:LASTEXITCODE -eq 0 -and $first.Ok -and $script:cliApplyRequests.Count -eq 1)
            $default=$script:cliApplyRequests[0]
            Assert-LightExecution ($default.Profile -eq 'Custom' -and ($default.Packages -join ',') -eq 'Notepad3,SevenZip,Git,GitHubCLI,fnm,uv')
            Assert-LightExecution ($default.Accepted -and $default.ConfigureEnvironment -and $default.SkipCondaInit -and $default.PythonVersion -eq '3.15')
            Assert-LightExecution ($default.StateDirectory -eq 'D:\data\whinset-managed' -and $default.Storage.Bindings.Count -eq 1 -and $default.Storage.Bindings[0].VolumeUniqueId -eq 'fixture-volume-d')
            $second=Invoke-Whinset apply -Package Git -ConfigureEnvironment:$false -Json | ConvertFrom-Json
            Assert-LightExecution ($global:LASTEXITCODE -eq 0 -and $second.Ok -and $script:cliApplyRequests.Count -eq 2)
            Assert-LightExecution (($script:cliApplyRequests[1].Packages -join ',') -eq 'Git' -and -not $script:cliApplyRequests[1].ConfigureEnvironment)
            $third=Invoke-Whinset apply -Profile Minimal -ConfigureEnvironment:$false -Json | ConvertFrom-Json
            Assert-LightExecution ($global:LASTEXITCODE -eq 0 -and $third.Ok -and $script:cliApplyRequests.Count -eq 3)
            Assert-LightExecution ($script:cliApplyRequests[2].Profile -eq 'Minimal' -and $script:cliApplyRequests[2].Packages.Count -eq 0 -and -not $script:cliApplyRequests[2].ConfigureEnvironment)
            Assert-LightExecution ($script:cliReadyProbes -eq 3 -and @($script:cliApplyRequests | Where-Object { -not $_.FreshRun }).Count -eq 0 -and $script:cliPreferenceWrites.Count -eq 3)
            foreach ($value in @($first,$second,$third)) {
                Assert-LightExecution ($value.Results.Count -eq 1 -and (Get-WhinsetCanonicalJson $value.Results) -ceq (Get-WhinsetCanonicalJson $value.State.Operations)) 'Every CLI response must expose the same core operation results.'
            }
            $persisted=Read-WhinsetGenesisSettings -Path 'D:\data\whinset-managed\settings.json'
            Assert-LightExecution (($persisted.Selection.Packages -join ',') -ceq 'Notepad3,SevenZip' -and -not $persisted.Selection.ConfigureEnvironment -and $persisted.Storage.Bindings[0].VolumeUniqueId -ceq 'fixture-volume-d') 'Explicit profile and environment choices must survive the real settings save.'
        } finally {
            [Environment]::SetEnvironmentVariable('WHINSET_STORAGE_CONFIG',$oldStorage,'Process')
            [Environment]::SetEnvironmentVariable('WHINSET_DATA_ROOT',$oldDataRoot,'Process')
        }
    }
    Test-LightExecution 'CLI installation defaults to the bundled D location and honors an explicit install root' {
        $oldStorage=$env:WHINSET_STORAGE_CONFIG;$oldDataRoot=$env:WHINSET_DATA_ROOT;$oldInstallRoot=$env:WHINSET_INSTALL_ROOT
        $env:WHINSET_STORAGE_CONFIG=$null;$env:WHINSET_DATA_ROOT=$null;$env:WHINSET_INSTALL_ROOT=$null
        $script:cliInstallRequests=@()
        function Install-WhinsetCli {
            param($Storage,$DataRoot)
            $script:cliInstallRequests+=[pscustomobject]@{Storage=$Storage;DataRoot=$DataRoot;InstallRoot=$env:WHINSET_INSTALL_ROOT}
            return [pscustomobject]@{InstallRoot='fixture';CommandHint='fixture';PathAdded=$false}
        }
        try {
            $first=@(Invoke-Whinset install-cli -Json)
            Assert-LightExecution ($global:LASTEXITCODE -eq 0 -and $first.Count -eq 1 -and $script:cliInstallRequests.Count -eq 1) ($first -join '')
            Assert-LightExecution ($script:cliInstallRequests[0].Storage.Roots.Cli -eq 'D:\apps\whinset' -and -not $script:cliInstallRequests[0].DataRoot)
            $env:WHINSET_INSTALL_ROOT='E:\tools\whinset'
            $second=@(Invoke-Whinset install-cli -Json)
            Assert-LightExecution ($global:LASTEXITCODE -eq 0 -and $second.Count -eq 1 -and $script:cliInstallRequests.Count -eq 2) ($second -join '')
            Assert-LightExecution ($null -eq $script:cliInstallRequests[1].Storage -and $script:cliInstallRequests[1].InstallRoot -eq 'E:\tools\whinset')
        } finally {
            [Environment]::SetEnvironmentVariable('WHINSET_STORAGE_CONFIG',$oldStorage,'Process')
            [Environment]::SetEnvironmentVariable('WHINSET_DATA_ROOT',$oldDataRoot,'Process')
            [Environment]::SetEnvironmentVariable('WHINSET_INSTALL_ROOT',$oldInstallRoot,'Process')
        }
    }
} finally {
    [Environment]::SetEnvironmentVariable('WHINSET_PROGRESS',$oldProgress,'Process')
    if(Test-Path -LiteralPath $testRoot){Remove-Item -LiteralPath $testRoot -Recurse -Force}
}
Write-Output "$script:passed passed; $script:failed failed; actual Windows installation/UAC/reboot NOT RUN"
if($script:failed){exit 1}
