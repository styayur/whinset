#requires -Version 5.1
[CmdletBinding()]
param([ValidateSet('wizard','plan','apply','inspect','prepare','recover','logs')][string]$Mode='wizard',[string]$SettingsPath='',[string]$HandoffPath='',[switch]$Legacy)

function Read-GenesisAnswer {
    param([Parameter(Mandatory)][string]$Prompt)
    $answer=Read-Host $Prompt
    if ($answer -ieq 'Q') { throw [OperationCanceledException]::new('Cancelled.') }
    return $answer
}

function Get-GenesisCoreArguments {
    param([Parameter(Mandatory)]$Settings)
    return @{
        Profile='Custom'; Package=[string[]]@($Settings.Selection.Packages | Where-Object { $_ -ne 'WUTNet' })
        Storage=$Settings.Storage; PythonVersion=[string]$Settings.Selection.PythonVersion
        ConfigureEnvironment=[bool]$Settings.Selection.ConfigureEnvironment; SkipCondaInit=[bool]$Settings.Selection.SkipCondaInit
    }
}

function Invoke-GenesisJson {
    param([Parameter(Mandatory)][hashtable]$Arguments,[switch]$AllowFailure)
    $global:LASTEXITCODE=0
    $text=@(Invoke-Whinset @Arguments -Json) -join [Environment]::NewLine
    try { $result=$text | ConvertFrom-Json -ErrorAction Stop }
    catch { throw '无法读取执行结果，请查看日志中的上一条错误。' }
    if (-not $AllowFailure -and $result.PSObject.Properties['Error'] -and $result.Error) { throw [string]$result.Error }
    return $result
}

function Open-WhinsetGenesisLogs {
    param([string]$StateRoot='D:\data\whinset',[string]$SourceRoot='')
    $active=Get-Variable -Name WhinsetSessionLog -Scope Global -ErrorAction SilentlyContinue
    $path=Join-Path $StateRoot 'logs'
    if ($active -and $active.Value -and $active.Value.Directory) { $path=Split-Path $active.Value.Directory -Parent }
    elseif (-not (Test-Path -LiteralPath $path -PathType Container) -and $SourceRoot) { $path=Join-Path $SourceRoot 'logs' }
    if (-not (Test-Path -LiteralPath $path -PathType Container)) { Write-Host '还没有日志。'; return }
    Write-Host ('日志目录：' + $path)
    if ([Environment]::OSVersion.Platform -eq [PlatformID]::Win32NT) {
        try { Invoke-Item -LiteralPath $path -ErrorAction Stop } catch { Write-Host ('可在资源管理器中打开：' + $path) }
    }
}

function Write-GenesisResultErrors {
    param([Parameter(Mandatory)]$Result)
    $messages=New-Object 'Collections.Generic.List[string]'
    $detailsByMessage=@{}; $labelsByMessage=@{}
    function Add-GenesisResultError {
        param($Value,[string]$Prefix='',[string]$Fallback='')
        $details=$null
        if ($Value.PSObject.Properties['ErrorDetails']) { $details=$Value.ErrorDetails }
        $message=$Fallback
        if ($Value.PSObject.Properties['Error'] -and $Value.Error) { $message=[string]$Value.Error }
        elseif ($details -is [Collections.IDictionary] -and $details.Contains('Message')) { $message=[string]$details['Message'] }
        elseif ($details -and $details.PSObject.Properties['Message']) { $message=[string]$details.Message }
        if (-not $message) { return }
        $message=$Prefix+$message; $messages.Add($message)
        $phase=''; $installed=''; $verified=''
        if ($Value.PSObject.Properties['Phase']) { $phase=[string]$Value.Phase }
        elseif ($details -and $details.PSObject.Properties['Phase']) { $phase=[string]$details.Phase }
        if ($Value.PSObject.Properties['InstallationStatus']) { $installed=[string]$Value.InstallationStatus }
        if ($Value.PSObject.Properties['VerificationStatus']) { $verified=[string]$Value.VerificationStatus }
        $label='未完成'
        if ($verified -eq 'Failed' -or $phase -eq 'Verification') {
            $label='验证未通过'
            if ($installed -eq 'Installed') { $label='已安装，验证未通过' }
            elseif ($installed -eq 'Existing') { $label='已有软件，验证未通过' }
        } elseif ($phase -eq 'Installation') { $label='安装未完成' }
        elseif ($phase -eq 'Configuration') { $label='配置未完成' }
        $labelsByMessage[$message]=$label
        if ($details) {
            $copy=[ordered]@{Message=$message}
            foreach ($field in @('Stack','Position','Category','ExceptionType','Time','Phase','Command','Arguments','ExitCode','Output','ErrorOutput')) {
                if ($details -is [Collections.IDictionary]) { if ($details.Contains($field)) { $copy[$field]=$details[$field] } }
                elseif ($details.PSObject.Properties[$field]) { $copy[$field]=$details.$field }
            }
            $detailsByMessage[$message]=[pscustomobject]$copy
        }
    }
    Add-GenesisResultError -Value $Result
    if ($Result.PSObject.Properties['Results']) {
        # Results is authoritative for a normal setup. State is retained only
        # for compatibility; reading both would display/log a failure twice.
        foreach ($item in @($Result.Results)) {
            $fallback=''; $prefix=''
            if ($item.PSObject.Properties['Status'] -and $item.Status -notin @('Succeeded','AlreadyInstalled','InstalledVerified','AlreadyVerified','Installed','HashVerified') -and $item.PSObject.Properties['Detail']) { $fallback=[string]$item.Detail }
            foreach ($field in @('Name','Id','Key')) {
                if ($item.PSObject.Properties[$field] -and $item.$field) { $prefix=[string]$item.$field + ': '; break }
            }
            Add-GenesisResultError -Value $item -Prefix $prefix -Fallback $fallback
        }
    } elseif ($Result.PSObject.Properties['State'] -and $Result.State -and $Result.State.PSObject.Properties['Operations']) {
        foreach ($record in @($Result.State.Operations)) {
            if ($record.Status -in @('Failed','Blocked')) { Add-GenesisResultError -Value $record -Prefix ([string]$record.Id + ': ') }
        }
    }
    if ($Result.PSObject.Properties['Checks']) {
        foreach ($check in @($Result.Checks)) { if ($check.Status -in @('FAIL','BLOCKED') -and $check.Detail) { Add-GenesisResultError -Value $check -Fallback ([string]$check.Detail) } }
    }
    $active=Get-Variable -Name WhinsetSessionLog -Scope Global -ErrorAction SilentlyContinue
    foreach ($message in @($messages | Select-Object -Unique)) {
        Write-Host ($labelsByMessage[$message] + '：' + $message) -ForegroundColor Yellow
        if ($active -and $active.Value -and (Get-Command Write-WhinsetSessionError -ErrorAction SilentlyContinue)) {
            $errorValue=$message
            if ($detailsByMessage.ContainsKey($message)) { $errorValue=$detailsByMessage[$message] }
            Write-WhinsetSessionError -Context $active.Value -ErrorRecord $errorValue
        }
    }
}

function Start-WhinsetGenesisWizard {
    param([string]$RunMode='wizard',[string]$ConfigurationPath='',[string]$ResumePath='',[switch]$UseLegacy,[switch]$LegacyModeOnly)
    Set-StrictMode -Version 2.0
    $ErrorActionPreference='Stop'
    $repository=Split-Path $PSScriptRoot -Parent
    if ($RunMode -eq 'logs') { Open-WhinsetGenesisLogs -SourceRoot $repository; return 0 }
    if ($UseLegacy) {
        & (Join-Path $PSScriptRoot 'Start-Reinstall.ps1') -Mode $RunMode -SettingsPath $ConfigurationPath
        return [int]$global:LASTEXITCODE
    }
    $configurationWasExplicit=-not [string]::IsNullOrWhiteSpace($ConfigurationPath)
    if (-not $ConfigurationPath) { $ConfigurationPath=Join-Path $repository 'config/genesis.json' }
    $probe=Get-Content -LiteralPath $ConfigurationPath -Raw -Encoding UTF8 -ErrorAction Stop | ConvertFrom-Json -ErrorAction Stop
    if ($probe.PSObject.Properties['DataRoot'] -and -not $probe.PSObject.Properties['SchemaVersion']) {
        & (Join-Path $PSScriptRoot 'Start-Reinstall.ps1') -Mode $RunMode -SettingsPath $ConfigurationPath
        return [int]$global:LASTEXITCODE
    }
    $module=Import-Module (Join-Path $repository 'src/Whinset.psd1') -Force -PassThru -ErrorAction Stop
    if ($RunMode -in @('inspect','prepare') -or ($ResumePath -and -not $configurationWasExplicit)) {
        $settings=& $module { param($path) Read-WhinsetGenesisSettings -Path $path } $ConfigurationPath
    } else {
        $requestedPath=''
        if ($configurationWasExplicit) { $requestedPath=$ConfigurationPath }
        $settings=& $module { param($path) Resolve-WhinsetDesktopSettings -SettingsPath $path } $requestedPath
    }
    $environment=& $module { Get-WhinsetGenesisEnvironment }
    Write-Host ('Whinset ' + $module.Version) -ForegroundColor Cyan
    if (-not $environment.IsRealUser -or $environment.Phase -ne 'Desktop') { Write-Host '请完成 Windows 设置，进入日常账户桌面后启动。'; return 5 }
    if (-not [Environment]::Is64BitProcess) { throw '请使用 Run.bat 启动 64 位 PowerShell。' }
    Write-Host ('软件：' + $settings.Storage.Roots.Apps + '    缓存：' + $settings.Storage.Roots.Cache)
    $artifactDirectory=''
    if ($ResumePath) { $choice='5' }
    elseif ($RunMode -in @('plan','apply')) { $choice='1' }
    elseif ($RunMode -eq 'inspect') { $choice='inspect' }
    elseif ($RunMode -eq 'prepare') { $choice='4' }
    elseif ($RunMode -eq 'recover') { $choice='6' }
    else {
        Write-Host ('当前选择：' + ($settings.Selection.Packages -join ', '))
        Write-Host '  1  安装 / 整理当前选择（回车）    2  自选软件    3  查看日志    Q  退出'
        Write-Host '保留已有软件，补齐缺项。'
        $choice=Read-GenesisAnswer '选择'
        if (-not $choice) { $choice='1' }
    }
    switch ($choice) {
        '3' { Open-WhinsetGenesisLogs -StateRoot $settings.Storage.Roots.State -SourceRoot $repository; return 0 }
        'inspect' { Invoke-Whinset genesis inspect -SettingsPath $ConfigurationPath | Out-Host; return [int]$global:LASTEXITCODE }
        '4' {
            $raw=Read-GenesisAnswer '准备材料：PowerShell7、ClashVerge、Bitwarden、WUTNet [WUTNet]'
            if (-not $raw) { $raw='WUTNet' }
            $keys=[string[]]@($raw -split '[,，\s]+' | Where-Object { $_ })
            $source=Read-GenesisAnswer '已有材料目录（回车在线下载）'
            Invoke-Whinset genesis prepare -SettingsPath $ConfigurationPath -Package $keys -ArtifactDirectory $source -Offline:([bool]$source) -AcceptAgreements | Out-Host
            return [int]$global:LASTEXITCODE
        }
        '5' {
            if (-not $ResumePath) { $ResumePath=Read-GenesisAnswer 'handoff.json 路径' }
            if (-not $ResumePath) { return 3 }
            $arguments=@{Command='genesis';Topic='resume';HandoffPath=$ResumePath}
            if ($configurationWasExplicit) { $arguments.SettingsPath=$ConfigurationPath }
            $resume=Invoke-GenesisJson -Arguments $arguments
            if (-not $resume.Ok) { Write-GenesisResultErrors -Result $resume; return [int]$resume.ExitCode }
            $settings=$resume.Settings; $artifactDirectory=[string]$resume.ArtifactDirectory
        }
        '6' {
            $status=Invoke-GenesisJson -Arguments @{Command='status';StateDirectory=$settings.Storage.Roots.State}
            if (-not $status.HasRun) { Write-Host '没有需要接续的任务。'; return 0 }
            $runId=[string]$status.Latest.RunId
            if (-not $runId) { throw '恢复记录缺少任务编号。' }
            Invoke-Whinset recover -Retry -StateDirectory $settings.Storage.Roots.State -RunId $runId | Out-Host
            return [int]$global:LASTEXITCODE
        }
        '7' { & (Join-Path $PSScriptRoot 'Start-Reinstall.ps1'); return [int]$global:LASTEXITCODE }
        '2' {
            $catalog=& $module { Read-WhinsetCatalog -Path (Join-Path (Get-WhinsetRepositoryRoot) 'config/packages.json') }
            $items=@($catalog.Packages | Sort-Object Key) + @([pscustomobject]@{Key='WUTNet';Name='WUTNet'})
            for ($i=0;$i -lt $items.Count;$i++) { Write-Host ('  {0,2}  {1} — {2}' -f ($i+1),$items[$i].Key,$items[$i].Name) }
            $raw=Read-GenesisAnswer '输入编号或名称，逗号分隔（回车使用当前选择）'
            if ($raw) {
                $keys=@(foreach ($part in @($raw -split '[,，]' | Where-Object { $_.Trim() })) {
                    $part=$part.Trim()
                    # Match each comma-delimited display name as a whole before
                    # accepting the old whitespace-separated list of exact keys.
                    $whole=@($items | Where-Object { $_.Key -ieq $part -or $_.Name -ieq $part -or ($_.PSObject.Properties['Id'] -and $_.Id -ieq $part) })
                    $values=if($whole.Count){@($part)}else{@($part -split '\s+' | Where-Object { $_ })}
                    foreach ($value in $values) {
                        $number=0
                        if ([int]::TryParse($value,[ref]$number)) {
                            if ($number -lt 1 -or $number -gt $items.Count) { throw ('没有这个软件编号：' + $value) }
                            $items[$number-1].Key
                        } else {
                            $matched=@($items | Where-Object { $_.Key -ieq $value -or $_.Name -ieq $value -or ($_.PSObject.Properties['Id'] -and $_.Id -ieq $value) })
                            if ($matched.Count -ne 1) { throw ('请使用唯一的软件编号或完整名称：' + $value) }
                            $matched[0].Key
                        }
                    }
                })
                $settings.Selection.Packages=[string[]]@(& $module { param($values) Resolve-WhinsetGenesisPackageKeys -Keys $values } $keys)
            }
        }
        '1' { }
        default { return 3 }
    }
    $core=Get-GenesisCoreArguments -Settings $settings
    if ($RunMode -eq 'plan') {
        if ($core.Package.Count -gt 0) { Invoke-Whinset plan @core | Out-Host; if ($global:LASTEXITCODE -ne 0) { return [int]$global:LASTEXITCODE } }
        if ('WUTNet' -in $settings.Selection.Packages) { Invoke-Whinset foundation plan -Package WUTNet -Storage $settings.Storage -ArtifactDirectory $artifactDirectory -Offline:([bool]$artifactDirectory) | Out-Host }
        return [int]$global:LASTEXITCODE
    }
    $priorProgress=[Environment]::GetEnvironmentVariable('WHINSET_PROGRESS','Process')
    try {
        $env:WHINSET_PROGRESS='1'
        Write-Host ('正在部署：' + ($settings.Selection.Packages -join ', '))
        # The menu and CLI share the same coordinator and native result object.
        # Only explicit legacy inspection/recovery paths use the JSON CLI above.
        $result=& $module {
            param($value,[string]$artifacts,[bool]$handoff)
            Invoke-WhinsetSetup -Settings $value -ArtifactDirectory $artifacts -SkipPreferenceSave:$handoff
        } $settings $artifactDirectory ([bool]$ResumePath)
        $exitCode=[int]$result.ExitCode
        $stopWork=($exitCode -in @(3,4,3010) -or ($result.PSObject.Properties['StopAll'] -and $result.StopAll))
        if ($exitCode -ne 0) { Write-GenesisResultErrors -Result $result }
    } finally {
        [Environment]::SetEnvironmentVariable('WHINSET_PROGRESS',$priorProgress,'Process')
    }
    if ($exitCode -eq 0) {
        Write-Host '完成。' -ForegroundColor Green
        if ($settings.Selection.ConfigureEnvironment -and @($settings.Selection.Packages | Where-Object { $_ -in @('uv','fnm','Miniforge') }).Count -gt 0) { Write-Host '开发环境入口：Open-DevShell.cmd' }
    }
    elseif ($exitCode -eq 3010) { Write-Host '请重启 Windows，然后再次双击 Run.bat 继续整理。' -ForegroundColor Yellow }
    elseif ($exitCode -eq 3) { Write-Host '已取消。' }
    elseif ($exitCode -eq 4) { Write-Host '未获得管理员权限，已停止；再次运行可继续。' -ForegroundColor Yellow }
    elseif (-not $stopWork) { Write-Host '部分任务未完成，详情见日志；再次运行可继续整理。' -ForegroundColor Yellow }
    else { Write-Host '任务已停止，具体原因见上方结果与日志。' -ForegroundColor Yellow }
    return $exitCode
}

if ($MyInvocation.InvocationName -ne '.') {
    $ErrorActionPreference='Stop'
    . (Join-Path $PSScriptRoot 'Session-Log.ps1')
    $context=Start-WhinsetSessionLog -SourceRoot (Split-Path $PSScriptRoot -Parent) -Purpose desktop
    $code=2
    try { $code=Start-WhinsetGenesisWizard -RunMode $Mode -ConfigurationPath $SettingsPath -ResumePath $HandoffPath -UseLegacy:$Legacy }
    catch [OperationCanceledException] { Write-Host '已取消。'; $code=3 }
    catch { Write-WhinsetSessionError -Context $context -ErrorRecord $_; Write-Host ('未完成：' + $_.Exception.Message) -ForegroundColor Red }
    finally { Stop-WhinsetSessionLog -Context $context -ExitCode $code }
    exit ([int]$code)
}
