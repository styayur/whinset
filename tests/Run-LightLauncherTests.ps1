#requires -Version 5.1
# Real process, transcript and file tests. No installer, UAC or reboot is invoked.
[CmdletBinding()]
param()
$ErrorActionPreference='Stop'
Set-StrictMode -Version Latest
$repository=Split-Path $PSScriptRoot -Parent
. (Join-Path $repository 'scripts/Session-Log.ps1')
$testBase=[IO.Path]::GetTempPath()
if ([Environment]::OSVersion.Platform -eq [PlatformID]::Win32NT -and -not (Test-WhinsetSessionLogPath $testBase)) {
    $testBase='D:\temp\whinset-validation'
    if (-not (Test-Path -LiteralPath 'D:\' -PathType Container) -or -not (Test-WhinsetSessionLogPath $testBase)) { throw 'Logging tests require a writable non-system drive. Run Test-GenesisWindows.ps1 with a non-C ValidationRoot.' }
}
$root=Join-Path $testBase ('whinset light tests 中文 ['+[guid]::NewGuid().ToString('N')+']')
[void][IO.Directory]::CreateDirectory($root)
$originalLogRoot=[Environment]::GetEnvironmentVariable('WHINSET_SESSION_LOG_ROOT','Process')
$env:WHINSET_SESSION_LOG_ROOT=Join-Path $root 'fallback logs'
$count=0
function Assert-LightLauncher([bool]$Condition,[string]$Name) { if (-not $Condition) { throw ('FAIL: '+$Name) }; $script:count++; Write-Output ('PASS: '+$Name) }
function Invoke-LightChild {
    param([Parameter(Mandatory)][string]$File,[string[]]$Arguments=@(),[Parameter(Mandatory)][string]$LogRoot)
    $start=New-Object Diagnostics.ProcessStartInfo
    $start.FileName=(Get-Process -Id $PID).Path; $start.UseShellExecute=$false
    $start.RedirectStandardOutput=$true; $start.RedirectStandardError=$true
    if ((Split-Path $start.FileName -Leaf) -like 'pwsh*') {
        # pwsh writes redirected stdout as UTF-8; decode it as such even on a non-UTF-8 console codepage.
        $utf8=New-Object Text.UTF8Encoding $false
        $start.StandardOutputEncoding=$utf8; $start.StandardErrorEncoding=$utf8
    }
    $args=@('-NoLogo','-NoProfile','-ExecutionPolicy','Bypass','-File',$File)+$Arguments
    if ($start.PSObject.Properties['ArgumentList']) { foreach($value in $args){$start.ArgumentList.Add($value)} }
    else { $start.Arguments=(@($args | ForEach-Object {'"'+$_.Replace('"','\"')+'"'}) -join ' ') }
    $start.EnvironmentVariables['WHINSET_SESSION_LOG_ROOT']=$LogRoot
    $start.EnvironmentVariables.Remove('WHINSET_STORAGE_CONFIG')
    $process=New-Object Diagnostics.Process; $process.StartInfo=$start
    try {
        [void]$process.Start()
        $stdout=$process.StandardOutput.ReadToEndAsync(); $stderr=$process.StandardError.ReadToEndAsync()
        if (-not $process.WaitForExit(30000)) { $process.Kill(); throw 'Fixture child timed out.' }
        return [pscustomobject]@{ExitCode=$process.ExitCode;Output=$stdout.Result;Error=$stderr.Result}
    } finally { $process.Dispose() }
}
function New-LightFixture {
    param([Parameter(Mandatory)][string]$Name)
    $directory=Join-Path $root $Name
    [void][IO.Directory]::CreateDirectory((Join-Path $directory 'scripts'))
    [void][IO.Directory]::CreateDirectory((Join-Path $directory 'config'))
    foreach($name in @('Session-Log.ps1','Start-Whinset.ps1','Start-GenesisWizard.ps1')) {
        [IO.File]::Copy((Join-Path (Join-Path $repository 'scripts') $name),(Join-Path (Join-Path $directory 'scripts') $name))
    }
    [IO.File]::Copy((Join-Path $repository 'config/genesis.json'),(Join-Path $directory 'config/genesis.json'))
    return $directory
}
try {
    foreach($relative in @('scripts/Session-Log.ps1','scripts/Start-Whinset.ps1','scripts/Start-GenesisWizard.ps1')) {
        $tokens=$null; $errors=$null
        [void][Management.Automation.Language.Parser]::ParseFile((Join-Path $repository $relative),[ref]$tokens,[ref]$errors)
        Assert-LightLauncher ($errors.Count -eq 0) ($relative+' parses with the actual PowerShell parser')
        $bytes=[IO.File]::ReadAllBytes((Join-Path $repository $relative))
        Assert-LightLauncher ($bytes[0] -eq 239 -and $bytes[1] -eq 187 -and $bytes[2] -eq 191) ($relative+' keeps PS5.1 UTF-8 BOM')
    }
    Assert-LightLauncher (-not (Test-WhinsetSessionLogPath 'C:\logs')) 'diagnostics never select a C path'
    Assert-LightLauncher (-not (Test-WhinsetSessionLogPath '\\server\logs')) 'diagnostics do not redirect to a network path'
    $logRoot=Join-Path $root 'direct logs'
    $context=Start-WhinsetSessionLog -PreferredRoot $logRoot -SourceRoot $root -Quiet -Purpose test
    Assert-LightLauncher ((Test-Path -LiteralPath $context.LogPath -PathType Leaf) -and (Test-Path -LiteralPath $context.SummaryPath -PathType Leaf)) 'session and Running summary exist before work starts'
    # The active transcript holds the file open; read it without taking an exclusive handle.
    $logStream=[IO.File]::Open($context.LogPath,[IO.FileMode]::Open,[IO.FileAccess]::Read,[IO.FileShare]::ReadWrite)
    try {
        $logBytes=New-Object byte[] $logStream.Length
        [void]$logStream.Read($logBytes,0,$logBytes.Length)
    } finally { $logStream.Dispose() }
    Assert-LightLauncher ($logBytes.Length -ge 3 -and $logBytes[0] -eq 239 -and $logBytes[1] -eq 187 -and $logBytes[2] -eq 191) 'new transcript starts with UTF-8 BOM for Windows PowerShell 5.1 append'
    Write-Host 'visible-output-fixture'
    Write-Host '中文日志：已有软件，验证未通过。'
    try { throw 'fixture-error-before-run-state' } catch { Write-WhinsetSessionError -Context $context -ErrorRecord $_ }
    $pending=Get-Content -LiteralPath $context.SummaryPath -Raw -Encoding UTF8 | ConvertFrom-Json
    Assert-LightLauncher ($pending.Status -eq 'Running' -and @($pending.Errors).Count -eq 1 -and $pending.Errors[0].Stack -and $pending.Errors[0].Position -and $pending.Errors[0].Category -and $pending.Errors[0].ExceptionType) 'native error location and category persist immediately, before Stop/finally'
    Stop-WhinsetSessionLog -Context $context -ExitCode 2
    $report=Get-Content -LiteralPath $context.SummaryPath -Raw -Encoding UTF8 | ConvertFrom-Json
    $log=Get-Content -LiteralPath $context.LogPath -Raw -Encoding UTF8
    Assert-LightLauncher ($report.Status -eq 'Failed' -and $report.ExitCode -eq 2) 'actual failure is retained in final session result'
    Assert-LightLauncher ($log.Contains('visible-output-fixture') -and $log.Contains('fixture-error-before-run-state')) 'live console output and the complete error reach session.log'

    Assert-LightLauncher ($log.Contains('中文日志：已有软件，验证未通过。')) 'actual transcript preserves Chinese console text as Unicode bytes'

    # Simulate the same JSON boundary used by core/worker results, retaining
    # the original failure location rather than a later summary-call stack.
    . (Join-Path $repository 'scripts/Start-GenesisWizard.ps1')
    $context=Start-WhinsetSessionLog -PreferredRoot (Join-Path $root 'structured logs') -SourceRoot $root -Quiet -Purpose structured-errors
    try { throw '中文运行校验失败' } catch {
        $originalDetails=[ordered]@{
            Message=$_.Exception.Message; Stack=$_.ScriptStackTrace; Position=$_.InvocationInfo.PositionMessage
            Category=$_.FullyQualifiedErrorId; ExceptionType=$_.Exception.GetType().FullName
            Time='2026-12-08T13:08:28+08:00'; Phase='Verification'
            Command='uv'; Arguments=@('python','find','3.15'); ExitCode=2
            Output=''; ErrorOutput='fixture verifier output'
        }
    }
    $coreResult=([pscustomobject]@{State=[pscustomobject]@{Operations=@([pscustomobject]@{
        Id='config:uv-python'; Status='Failed'; Error=$originalDetails.Message; ErrorDetails=$originalDetails
        Phase='Verification'; InstallationStatus='Installed'; VerificationStatus='Failed'
    })}} | ConvertTo-Json -Depth 12) | ConvertFrom-Json
    $display=@(Write-GenesisResultErrors -Result $coreResult 6>&1 | ForEach-Object { [string]$_ }) -join "`n"
    $pending=Get-Content -LiteralPath $context.SummaryPath -Raw -Encoding UTF8 | ConvertFrom-Json
    $detail=$pending.Errors[0]
    Assert-LightLauncher ($detail.Stack -ceq $originalDetails.Stack -and $detail.Position -ceq $originalDetails.Position -and $detail.Category -ceq $originalDetails.Category -and $detail.ExceptionType -ceq $originalDetails.ExceptionType) 'core operation ErrorDetails survive JSON and wizard forwarding with their original stack'
    Assert-LightLauncher ($detail.Time -ceq $originalDetails.Time -and $detail.Phase -ceq 'Verification' -and $detail.Command -ceq 'uv' -and ($detail.Arguments -join ',') -ceq 'python,find,3.15' -and $detail.ExitCode -eq 2 -and $detail.ErrorOutput -ceq 'fixture verifier output') 'structured error time, phase and process diagnostics reach result.json unchanged'
    Assert-LightLauncher ($display.Contains('已安装，验证未通过：config:uv-python:') -and -not $display.Contains('安装未完成：')) 'verification failure is not displayed as an installation failure'
    $topResult=([pscustomobject]@{Error=$originalDetails.Message;ErrorDetails=$originalDetails} | ConvertTo-Json -Depth 10) | ConvertFrom-Json
    Write-GenesisResultErrors -Result $topResult
    Stop-WhinsetSessionLog -Context $context -ExitCode 1
    $summary=Get-Content -LiteralPath $context.SummaryPath -Raw -Encoding UTF8 | ConvertFrom-Json
    $text=Get-Content -LiteralPath $context.LogPath -Raw -Encoding UTF8
    Assert-LightLauncher ($summary.Errors.Count -eq 2 -and $summary.Errors[1].Position -ceq $originalDetails.Position -and $text.Contains($originalDetails.Stack) -and $text.Contains('Phase: Verification') -and $text.Contains('中文运行校验失败')) 'top-level ErrorDetails and operation details persist in both final logs'

    # The normal desktop/CLI coordinator returns one object. Persist and render
    # that object directly; the compatibility State copy must not duplicate it.
    $context=Start-WhinsetSessionLog -PreferredRoot (Join-Path $root 'unified result logs') -SourceRoot $root -Quiet -Purpose unified-results
    $operation=[pscustomobject]@{
        Id='package:Notepad3'; Name='Notepad3'; Kind='package'; Status='Failed'
        Error=$originalDetails.Message; ErrorDetails=$originalDetails; Detail=''
        Phase='Verification'; InstallationStatus='Installed'; VerificationStatus='Failed'
    }
    $unified=[pscustomobject]@{
        Ok=$false; ExitCode=1; Status='CompletedWithFailures'; StopAll=$false; Error=''; ErrorDetails=$null
        Results=@($operation,[pscustomobject]@{Id='package:Git';Name='Git';Kind='package';Status='AlreadyInstalled';Phase='Complete';InstallationStatus='Existing';VerificationStatus='Passed';Detail='Preserved';Error='';ErrorDetails=$null})
        State=[pscustomobject]@{Operations=@($operation)}
    }
    Set-WhinsetSessionResult -Context $context -Result $unified
    $pending=Get-Content -LiteralPath $context.SummaryPath -Raw -Encoding UTF8 | ConvertFrom-Json
    Assert-LightLauncher ($pending.Status -ceq 'Running' -and $pending.Results.Count -eq 2 -and $pending.Results[0].InstallationStatus -ceq 'Installed' -and $pending.Results[1].Status -ceq 'AlreadyInstalled') 'one native setup result reaches the session record without changing its success or installation facts'
    $display=@(Write-GenesisResultErrors -Result $unified 6>&1 | ForEach-Object { [string]$_ }) -join "`n"
    Stop-WhinsetSessionLog -Context $context -ExitCode $unified.ExitCode
    $summary=Get-Content -LiteralPath $context.SummaryPath -Raw -Encoding UTF8 | ConvertFrom-Json
    Assert-LightLauncher ($summary.Errors.Count -eq 1 -and $display.Contains('已安装，验证未通过：Notepad3:') -and -not $display.Contains('package:Notepad3:')) 'the authoritative task result is named and displayed once even when legacy State also carries it'
    Assert-LightLauncher ($summary.ExitCode -eq 1 -and $summary.Results.Count -eq 2 -and $summary.Results[0].ErrorDetails.Stack -ceq $originalDetails.Stack -and $summary.Results[1].VerificationStatus -ceq 'Passed') 'final session results preserve both failure evidence and successful existing software'

    foreach ($scenario in @('malformed-config','missing-module','invalid-wizard')) {
        $fixture=New-LightFixture $scenario
        if ($scenario -eq 'malformed-config') { [IO.File]::WriteAllText((Join-Path $fixture 'config/genesis.json'),'{"Storage":') }
        if ($scenario -eq 'invalid-wizard') { [IO.File]::WriteAllText((Join-Path $fixture 'scripts/Start-GenesisWizard.ps1'),'function never-parses {') }
        $logs=Join-Path $fixture 'captured logs'
        $child=Invoke-LightChild -File (Join-Path $fixture 'scripts/Start-Whinset.ps1') -Arguments @('-Mode','apply') -LogRoot $logs
        $summaries=@(Get-ChildItem -LiteralPath $logs -Filter result.json -Recurse -File)
        Assert-LightLauncher ($child.ExitCode -eq 2 -and $summaries.Count -eq 1) ($scenario+' is caught by the outer bootstrap and has a result file')
        $value=Get-Content -LiteralPath $summaries[0].FullName -Raw -Encoding UTF8 | ConvertFrom-Json
        Assert-LightLauncher ($value.Status -eq 'Failed' -and $value.Errors.Count -ge 1 -and $value.ExitCode -eq 2) ($scenario+' records the actual startup error')
        $text=Get-Content -LiteralPath $value.LogPath -Raw -Encoding UTF8
        Assert-LightLauncher ($text.Contains([string]$value.Errors[0].Message)) ($scenario+' error text is present in session.log, not only JSON')
    }
    $fixture=New-LightFixture 'bootstrap-arguments'
    $receiver=@'
param([string]$Mode='wizard',[string]$SettingsPath='',[string]$HandoffPath='',[switch]$Legacy)
function Start-WhinsetGenesisWizard {
    param([string]$RunMode='wizard',[string]$ConfigurationPath='',[string]$ResumePath='',[switch]$UseLegacy)
    $value=[ordered]@{Mode=$RunMode;SettingsPath=$ConfigurationPath;HandoffPath=$ResumePath;Legacy=[bool]$UseLegacy}
    [IO.File]::WriteAllText((Join-Path $PSScriptRoot 'received.json'),($value | ConvertTo-Json),(New-Object Text.UTF8Encoding($false)))
    return 0
}
'@
    [IO.File]::WriteAllText((Join-Path $fixture 'scripts/Start-GenesisWizard.ps1'),$receiver,(New-Object Text.UTF8Encoding($true)))
    $chosenSettings=Join-Path $fixture 'chosen settings.json'; $chosenHandoff=Join-Path $fixture 'chosen handoff.json'
    $child=Invoke-LightChild -File (Join-Path $fixture 'scripts/Start-Whinset.ps1') -Arguments @('-Mode','plan','-SettingsPath',$chosenSettings,'-HandoffPath',$chosenHandoff,'-Legacy') -LogRoot (Join-Path $fixture 'captured logs')
    $received=Get-Content -LiteralPath (Join-Path $fixture 'scripts/received.json') -Raw -Encoding UTF8 | ConvertFrom-Json
    Assert-LightLauncher ($child.ExitCode -eq 0 -and $received.Mode -ceq 'plan' -and $received.SettingsPath -ceq $chosenSettings -and $received.HandoffPath -ceq $chosenHandoff -and $received.Legacy) 'real bootstrap preserves explicit mode, configuration, handoff and legacy flags across dot-sourcing'

    $quiet=Join-Path $root 'quiet-json.ps1'
    $helper=(Join-Path $repository 'scripts/Session-Log.ps1').Replace("'","''")
    $quietCode=@'
$ErrorActionPreference='Stop'
. '__HELPER__'
$context=Start-WhinsetSessionLog -Quiet -Purpose json-test
try { throw 'quiet-fixture-error' } catch { Write-WhinsetSessionError -Context $context -ErrorRecord $_ }
Write-Output '{"Ok":false,"ExitCode":2}'
Stop-WhinsetSessionLog -Context $context -ExitCode 2
exit 2
'@.Replace('__HELPER__',$helper)
    [IO.File]::WriteAllText($quiet,$quietCode,(New-Object Text.UTF8Encoding($true)))
    $quietLogs=Join-Path $root 'quiet logs'
    $child=Invoke-LightChild -File $quiet -LogRoot $quietLogs
    $value=$child.Output | ConvertFrom-Json
    Assert-LightLauncher ($child.ExitCode -eq 2 -and -not $value.Ok -and $value.ExitCode -eq 2) 'Quiet logging leaves stdout as one valid CLI JSON result'
    $summary=Get-ChildItem -LiteralPath $quietLogs -Filter result.json -Recurse -File | Select-Object -First 1
    $value=Get-Content -LiteralPath $summary.FullName -Raw -Encoding UTF8 | ConvertFrom-Json
    Assert-LightLauncher ((Get-Content -LiteralPath $value.LogPath -Raw -Encoding UTF8).Contains('quiet-fixture-error')) 'Quiet CLI errors still reach the human-readable session log'

    $cliLogs=Join-Path $root 'real cli logs'
    $child=Invoke-LightChild -File (Join-Path $repository 'whinset.ps1') -Arguments @('plan','-SettingsPath',(Join-Path $root 'missing-settings.json'),'-Json') -LogRoot $cliLogs
    $value=$child.Output | ConvertFrom-Json
    Assert-LightLauncher ($child.ExitCode -eq 2 -and -not $value.Ok -and $value.Error) 'actual public CLI reports a settings failure as valid JSON'
    $summary=Get-ChildItem -LiteralPath $cliLogs -Filter result.json -Recurse -File | Select-Object -First 1
    $session=Get-Content -LiteralPath $summary.FullName -Raw -Encoding UTF8 | ConvertFrom-Json
    Assert-LightLauncher ($session.Errors.Count -gt 0 -and (Get-Content -LiteralPath $session.LogPath -Raw -Encoding UTF8).Contains([string]$value.Error)) 'module-caught CLI failure still persists in the outer session log'

    # A real apply child rejects offline ordinary packages before readiness or
    # installers. Its coordinator-level error must reach the same session file
    # even though it has no failed operation and no outer uncaught exception.
    $offlineLogs=Join-Path $root 'real offline apply logs'
    $child=Invoke-LightChild -File (Join-Path $repository 'whinset.ps1') -Arguments @('apply','-Offline','-Package','Git','-Json') -LogRoot $offlineLogs
    $value=$child.Output | ConvertFrom-Json
    Assert-LightLauncher ($child.ExitCode -eq 2 -and -not $value.Ok -and $value.ExitCode -eq 2 -and $value.Error -like '*live package source*' -and @($value.Results).Count -eq 0) 'actual offline apply returns the pre-installation error as one valid JSON result'
    $summaries=@(Get-ChildItem -LiteralPath $offlineLogs -Filter result.json -Recurse -File)
    Assert-LightLauncher ($summaries.Count -eq 1) 'actual offline apply writes exactly one result in its isolated log directory'
    $session=Get-Content -LiteralPath $summaries[0].FullName -Raw -Encoding UTF8 | ConvertFrom-Json
    Assert-LightLauncher ($session.Status -ceq 'Failed' -and $session.ExitCode -eq 2 -and $session.Error -ceq $value.Error -and $session.ErrorDetails.Message -ceq $value.ErrorDetails.Message -and $session.ErrorDetails.Stack -and $session.ErrorDetails.Stack -ceq $value.ErrorDetails.Stack -and $session.ErrorDetails.Stack -like '*Invoke-WhinsetSetup*' -and $session.ErrorDetails.Position -ceq $value.ErrorDetails.Position -and $session.ErrorDetails.Category -ceq $value.ErrorDetails.Category -and $session.ErrorDetails.Phase -ceq 'Configuration') 'actual coordinator failure keeps the original top-level error and stack in result.json'

    $obstacle=Join-Path $root 'not-a-directory'; [IO.File]::WriteAllText($obstacle,'existing content')
    $context=Start-WhinsetSessionLog -PreferredRoot $obstacle -SourceRoot $root -Quiet -Purpose fallback
    Assert-LightLauncher ($context.LogPath -and (Test-Path -LiteralPath $context.LogPath -PathType Leaf) -and ([IO.File]::ReadAllText($obstacle) -ceq 'existing content')) 'unusable preferred log location falls back without changing existing content'
    Stop-WhinsetSessionLog -Context $context -ExitCode 0
    $actualPathTest=${function:Test-WhinsetSessionLogPath}
    try {
        function Test-WhinsetSessionLogPath { param($Path) return $false }
        $context=Start-WhinsetSessionLog -SourceRoot $root -Quiet -Purpose unavailable
        Assert-LightLauncher (-not $context.LogPath -and -not $context.SummaryPath) 'no writable permitted destination never fabricates a log path'
        Stop-WhinsetSessionLog -Context $context -ExitCode 2
    } finally { Set-Item Function:\Test-WhinsetSessionLogPath $actualPathTest }
    Write-Output ("PASS: $count lightweight launcher checks; native Windows CMD/UAC/desktop UI NOT RUN.")
} finally {
    $active=Get-Variable -Name WhinsetSessionLog -Scope Global -ErrorAction SilentlyContinue
    if($active -and $active.Value -and -not $active.Value.Closed){Stop-WhinsetSessionLog -Context $active.Value -ExitCode 1}
    [Environment]::SetEnvironmentVariable('WHINSET_SESSION_LOG_ROOT',$originalLogRoot,'Process')
    Remove-Item -LiteralPath $root -Recurse -Force -ErrorAction SilentlyContinue
}
