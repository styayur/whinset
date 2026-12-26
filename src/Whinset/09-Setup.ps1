# The desktop and ordinary CLI apply share this object-returning entry point.
# Formatting and JSON serialization belong to the outermost caller.
function New-WhinsetSetupTask {
    param([string]$Id,[string]$Name,[string]$Kind='configuration',[string]$Status='Failed',
        [string]$Phase='Configuration',[string]$InstallationStatus='',[string]$VerificationStatus='',
        [string]$Detail='',[string]$Error='',[AllowNull()]$ErrorDetails=$null)
    return [pscustomobject][ordered]@{
        Id=$Id;Name=$Name;Kind=$Kind;Status=$Status;Phase=$Phase
        InstallationStatus=$InstallationStatus;VerificationStatus=$VerificationStatus
        Detail=$Detail;Error=$Error;ErrorDetails=$ErrorDetails
    }
}

function ConvertTo-WhinsetFoundationTask {
    param([Parameter(Mandatory)]$Item)
    $key=[string](Get-WhinsetStorageValue $Item 'Key' 'WUTNet')
    $original=[string](Get-WhinsetStorageValue $Item 'Status' 'Unknown')
    $status='Failed';$installed='Unknown';$verified='NotRun';$phase='Configuration'
    switch ($original) {
        'InstalledVerified' { $status='Succeeded';$installed='Installed';$verified='Passed';$phase='Complete' }
        'AlreadyVerified' { $status='AlreadyInstalled';$installed='Existing';$verified='Passed';$phase='Complete' }
        'Blocked' { $status='Blocked' }
    }
    $detail=[string](Get-WhinsetStorageValue $Item 'Detail' '')
    $error=[string](Get-WhinsetStorageValue $Item 'Error' '')
    if ($status -in @('Failed','Blocked') -and -not $error) {
        $error=$detail
        if (-not $error) { $error="Deployment was not verified ($original)." }
    }
    $details=Get-WhinsetStorageValue $Item 'ErrorDetails' $null
    if ($error -and -not $details) { $details=ConvertTo-WhinsetErrorDetails -ErrorRecord $error -Phase $phase }
    return (New-WhinsetSetupTask -Id ('package:'+$key) -Name $key -Kind package -Status $status -Phase $phase -InstallationStatus $installed -VerificationStatus $verified -Detail $detail -Error $error -ErrorDetails $details)
}

function Invoke-WhinsetSetup {
    [CmdletBinding()]
    param([AllowNull()]$Settings=$null,[hashtable]$ApplyArguments=@{},
        [string]$ArtifactDirectory='',[switch]$Offline,[switch]$SkipPreferenceSave)
    $summary=[pscustomobject][ordered]@{
        Ok=$false;ExitCode=0;Status='Running';StopAll=$false;Results=@()
        Error='';ErrorDetails=$null;Plan=$null;State=$null;Paths=$null;Report=$null
    }
    $tasks=New-Object 'Collections.Generic.List[object]'
    $arguments=@{}
    foreach ($entry in $ApplyArguments.GetEnumerator()) { $arguments[$entry.Key]=$entry.Value }
    $preferences=$null;$hasCore=$false;$hasWut=$false;$executed=$false;$initializeStorage=$false
    try {
        if ($null -ne $Settings) {
            $preferences=ConvertTo-WhinsetGenesisSettings -Value $Settings
            $defaults=@{
                Profile='Custom';Package=[string[]]@($preferences.Selection.Packages)
                Storage=$preferences.Storage;PythonVersion=$preferences.Selection.PythonVersion
                ConfigureEnvironment=[bool]$preferences.Selection.ConfigureEnvironment
                SkipCondaInit=[bool]$preferences.Selection.SkipCondaInit
            }
            foreach ($entry in $defaults.GetEnumerator()) {
                if (-not $arguments.ContainsKey($entry.Key)) { $arguments[$entry.Key]=$entry.Value }
            }
        }
        $selected=@()
        if ($arguments.ContainsKey('Package')) { $selected=@($arguments.Package) }
        $excluded=@()
        if ($arguments.ContainsKey('Exclude')) { $excluded=@($arguments.Exclude) }
        $hasWut=('WUTNet' -in $selected -and 'WUTNet' -notin $excluded)
        $arguments.Package=[string[]]@($selected | Where-Object { $_ -ne 'WUTNet' })
        $arguments.Exclude=[string[]]@($excluded | Where-Object { $_ -ne 'WUTNet' })
        $profile=[string](Get-WhinsetStorageValue $arguments 'Profile' '')
        $groups=Get-WhinsetStorageValue $arguments 'Group' @()
        $groups=@($groups | Where-Object { $null -ne $_ })
        $hasCore=($arguments.Package.Count -gt 0 -or $groups.Count -gt 0 -or ($profile -and $profile -ne 'Custom') -or (-not $hasWut -and -not $profile))
        if ($preferences -and $hasWut -and -not $hasCore) { $preferences.Selection.Packages=[string[]]@('WUTNet') }
        if ($preferences -and $hasCore) {
            $catalogPath=[string](Get-WhinsetStorageValue $arguments 'CatalogPath' '')
            if (-not $catalogPath) { $catalogPath=Join-Path (Get-WhinsetRepositoryRoot) 'config/packages.json' }
            $selectionArguments=@{Catalog=(Read-WhinsetCatalog -Path $catalogPath)}
            foreach ($name in @('Profile','Package','Exclude','Group','IncludePersonal','SkipStoreApps')) {
                if ($arguments.ContainsKey($name)) { $selectionArguments[$name]=$arguments[$name] }
            }
            $selection=Resolve-WhinsetSelection @selectionArguments
            $wanted=@($selection.Packages)
            $stage=[string](Get-WhinsetStorageValue $arguments 'Stage' 'Auto')
            if ($stage -ne 'Auto') { $wanted=@($wanted | Where-Object Stage -eq $stage) }
            $remembered=[string[]]@($wanted | ForEach-Object Key)
            if ($hasWut) { $remembered+='WUTNet' }
            if ($remembered.Count) { $preferences.Selection.Packages=$remembered }
        }
        if ($arguments.ContainsKey('ExpectedReviewHash') -and ($hasWut -or -not $hasCore)) { throw 'Only reviewed core operations are supported.' }
        $arguments.AcceptAgreements=$true
        # Explicit legacy DataRoot calls retain their compatibility behavior.
        $arguments.FreshRun=(-not [bool](Get-WhinsetStorageValue $arguments 'DataRoot' ''))
        if ($hasCore -and $Offline) { throw 'Software installation needs a live package source. Prepared WUTNet material can be used offline.' }
        if (-not $hasCore -and -not $hasWut) { throw 'Select at least one software item.' }
    } catch {
        $summary.ExitCode=2;$summary.StopAll=$true
        $summary.Error=$_.Exception.Message
        $summary.ErrorDetails=ConvertTo-WhinsetErrorDetails -ErrorRecord $_ -Phase Configuration
    }

    if (-not $summary.StopAll -and $hasCore) {
        $ready=$null
        try {
            # A reviewed run must not bootstrap or repair WinGet before consent is checked.
            if ($arguments.ContainsKey('ExpectedReviewHash')) { $ready=[pscustomobject]@{Ready=$true;Changed=$false} }
            else { $ready=Initialize-WhinsetPackageManager }
        }
        catch {
            $ready=[pscustomobject]@{Ready=$false;Changed=$false;StopAll=$true;Detail=$_.Exception.Message;ErrorDetails=(ConvertTo-WhinsetErrorDetails -ErrorRecord $_ -Phase Configuration)}
        }
        if (-not $ready.Ready) {
            $summary.ExitCode=5;$summary.StopAll=[bool](Get-WhinsetStorageValue $ready 'StopAll' $false)
            $tasks.Add((New-WhinsetSetupTask -Id 'config:winget' -Name '软件安装服务' -Error ([string]$ready.Detail) -ErrorDetails (Get-WhinsetStorageValue $ready 'ErrorDetails' $null)))
        } else {
            if ([bool](Get-WhinsetStorageValue $ready 'Changed' $false)) {
                $tasks.Add((New-WhinsetSetupTask -Id 'config:winget' -Name '软件安装服务' -Status Succeeded -Phase Complete -Detail ([string]$ready.Detail)))
            }
            try {
                $core=Invoke-WhinsetApply @arguments
                $executed=$true
                foreach ($field in @('Plan','State','Paths','Report')) { $summary.$field=Get-WhinsetStorageValue $core $field $null }
                if ($summary.State) {
                    foreach ($item in @($summary.State.Operations)) { $tasks.Add($item) }
                }
                $summary.ExitCode=[int]$core.ExitCode
                $summary.StopAll=($summary.ExitCode -in @(3,4,3010) -or [bool](Get-WhinsetStorageValue $core 'StopAll' $false))
                $summary.Error=[string](Get-WhinsetStorageValue $core 'Error' '')
                $summary.ErrorDetails=Get-WhinsetStorageValue $core 'ErrorDetails' $null
                if ($summary.Plan -and $preferences) {
                    $preferences.Storage=ConvertTo-WhinsetStorageRequest -Storage (Get-WhinsetPlanStorage -Plan $summary.Plan)
                    $actualKeys=@($summary.Plan.Request.Packages)
                    if ($hasWut) { $actualKeys+='WUTNet' }
                    $preferences.Selection.Packages=[string[]]$actualKeys
                    foreach ($name in @('PythonVersion','ConfigureEnvironment','SkipCondaInit')) {
                        $preferences.Selection.$name=Get-WhinsetStorageValue $summary.Plan.Request $name $preferences.Selection.$name
                    }
                }
            } catch {
                $summary.ExitCode=1
                if ($_.Exception.Message -like 'ReviewChanged:*') {
                    $summary.ExitCode=2
                    $summary.Error=$_.Exception.Message
                }
                $details=ConvertTo-WhinsetErrorDetails -ErrorRecord $_ -Phase Configuration
                $tasks.Add((New-WhinsetSetupTask -Id 'setup:applications' -Name '软件安装' -Error $details.Message -ErrorDetails $details))
                # A thrown core error may be a mutex or storage/identity failure.
                $summary.StopAll=$true
            }
        }
    }
    if (-not $summary.StopAll -and $hasWut) {
        try {
            if ($env:WHINSET_PROGRESS -eq '1') { Write-Host 'WUTNet · 正在部署' }
            $wutArguments=@{Verb='apply';Profile='Custom';Package=[string[]]@('WUTNet');ArtifactDirectory=$ArtifactDirectory;Offline=[bool]($Offline -or $ArtifactDirectory);AcceptAgreements=$true}
            if ($arguments.ContainsKey('Storage') -and $arguments.Storage) { $wutArguments.Storage=$arguments.Storage }
            elseif ($arguments.ContainsKey('DataRoot')) { $wutArguments.DataRoot=$arguments.DataRoot }
            $executed=$true
            $wut=Invoke-WhinsetFoundation @wutArguments
            $wutItems=Get-WhinsetStorageValue $wut 'Results' @()
            $wutItems=@($wutItems | Where-Object { $null -ne $_ })
            foreach ($item in $wutItems) { $tasks.Add((ConvertTo-WhinsetFoundationTask -Item $item)) }
            if ($wutItems.Count -eq 0) {
                $tasks.Add((New-WhinsetSetupTask -Id 'package:WUTNet' -Name WUTNet -Kind package -Error 'WUTNet did not return a verified deployment result.'))
            }
            $verified=@($wutItems | Where-Object { $_.Key -eq 'WUTNet' -and $_.Status -in @('InstalledVerified','AlreadyVerified') })
            $wutCode=[int]$wut.ExitCode
            if ($verified.Count -ne 1 -and $wutCode -eq 0) { $wutCode=1 }
            if ($wutCode -ne 0 -and $summary.ExitCode -eq 0) { $summary.ExitCode=$wutCode }
            if ($wutCode -in @(3,4,3010) -or [bool](Get-WhinsetStorageValue $wut 'StopAll' $false)) { $summary.StopAll=$true }
            if ($env:WHINSET_PROGRESS -eq '1') {
                if ($wutCode -eq 0) { Write-Host 'WUTNet · 已完成' }
                else { Write-Host 'WUTNet · 未完成' -ForegroundColor Yellow }
            }
            # A verified independent WUTNet deployment also establishes a valid
            # bound state directory when WinGet was unavailable on a first run.
            if ($wutCode -eq 0 -and $preferences) {
                $storage=Get-WhinsetStorageValue $wut 'Storage' $null
                if (-not $storage) { throw 'Verified WUTNet deployment did not return its storage layout.' }
                $preferences.Storage=ConvertTo-WhinsetStorageRequest -Storage $storage
                $initializeStorage=$true
            }
        } catch {
            if ($summary.ExitCode -eq 0) { $summary.ExitCode=1 }
            $details=ConvertTo-WhinsetErrorDetails -ErrorRecord $_ -Phase Configuration
            $tasks.Add((New-WhinsetSetupTask -Id 'package:WUTNet' -Name WUTNet -Kind package -Error $details.Message -ErrorDetails $details))
        }
    }
    if (-not $SkipPreferenceSave -and $executed -and $preferences) {
        try { Save-WhinsetDesktopSettings -Settings $preferences -InitializeStorage:$initializeStorage | Out-Null }
        catch {
            if ($summary.ExitCode -eq 0) { $summary.ExitCode=1 }
            $details=ConvertTo-WhinsetErrorDetails -ErrorRecord $_ -Phase Configuration
            $tasks.Add((New-WhinsetSetupTask -Id 'config:preferences' -Name '保存选择' -Error $details.Message -ErrorDetails $details))
        }
    }
    $summary.Results=@($tasks.ToArray())
    $summary.Ok=($summary.ExitCode -eq 0)
    $summary.Status=switch ([int]$summary.ExitCode) {
        0 {'Complete'} 3 {'Cancelled'} 4 {'ElevationDenied'} 3010 {'AwaitingReboot'} default {'CompletedWithFailures'}
    }
    $active=Get-Variable -Name WhinsetSessionLog -Scope Global -ErrorAction SilentlyContinue
    if ($active -and $active.Value -and -not $active.Value.Closed -and (Get-Command Set-WhinsetSessionResult -ErrorAction SilentlyContinue)) {
        Set-WhinsetSessionResult -Context $active.Value -Result $summary
    }
    return $summary
}

function Write-WhinsetSetupHuman {
    param([Parameter(Mandatory)]$Result)
    foreach ($item in @($Result.Results)) {
        $label=switch ($item.Status) {
            'Succeeded' {'已完成'} 'AlreadyInstalled' {'已存在，保留'} 'Skipped' {'已跳过'}
            'AwaitingReboot' {'重启后继续'} 'Warning' {'已完成，有提示'} default {'未完成'}
        }
        if ($item.VerificationStatus -eq 'Failed' -and $item.InstallationStatus -in @('Installed','Existing')) { $label='已安装，检查未完成' }
        Write-Output ($item.Name+'：'+$label)
        if ($item.Error) { Write-Output ('  '+$item.Error) }
    }
    if ($Result.Error) { Write-Output ('未完成：'+$Result.Error) }
    if ($Result.ExitCode -eq 0) { Write-Output '完成。' }
    elseif ($Result.ExitCode -eq 3010) { Write-Output '请重启 Windows 后再次运行。' }
    else { Write-Output '部分任务未完成，可查看日志后再次运行。' }
}
