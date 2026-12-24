#requires -Version 5.1
# A module-independent session log: configuration/import failures must be visible.
if (-not (Get-Command Protect-WhinsetLogText -ErrorAction SilentlyContinue)) {
    . (Join-Path $PSScriptRoot '..\src\Whinset\01-Utilities.ps1')
}
function Test-WhinsetSessionLogPath {
    param([Parameter(Mandatory)][string]$Path)
    try {
        $windows=[Environment]::OSVersion.Platform -eq [PlatformID]::Win32NT
        if ($windows) {
            if ($Path -notmatch '^[A-Za-z]:[\\/]') { return $false }
            $drive=$Path.Substring(0,2)
            if ($drive -ieq 'C:' -or ($env:SystemDrive -and $drive -ieq $env:SystemDrive)) { return $false }
        } elseif (-not [IO.Path]::IsPathRooted($Path) -or $Path -match '^[A-Za-z]:') { return $false }
        $cursor=[IO.Path]::GetFullPath($Path)
        while ($cursor) {
            if (Test-Path -LiteralPath $cursor) {
                $item=Get-Item -LiteralPath $cursor -Force -ErrorAction Stop
                if (-not $item.PSIsContainer -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) { return $false }
            }
            $next=Split-Path $cursor -Parent
            if ($next -eq $cursor) { break }
            $cursor=$next
        }
        return $true
    } catch { return $false }
}

function Save-WhinsetSessionSummary {
    param([Parameter(Mandatory)]$Context)
    if (-not $Context.SummaryPath) { return }
    $report=[ordered]@{
        SchemaVersion=1; Purpose=$Context.Purpose; StartedAt=$Context.StartedAt
        FinishedAt=$Context.FinishedAt; Status=$Context.Status; ExitCode=$Context.ExitCode
        LogPath=$Context.LogPath; TranscriptAvailable=$Context.TranscriptStarted
        Errors=@($Context.Errors.ToArray()); LogSetupErrors=@($Context.LogSetupErrors)
        Results=@($Context.Results)
        Error=$(if ($Context.PSObject.Properties['Error']) { $Context.Error } else { '' })
        ErrorDetails=$(if ($Context.PSObject.Properties['ErrorDetails']) { $Context.ErrorDetails } else { $null })
    }
    [IO.File]::WriteAllText($Context.SummaryPath,(Protect-WhinsetLogText -Text ($report | ConvertTo-Json -Depth 10)),(New-Object Text.UTF8Encoding($false)))
}

function Set-WhinsetSessionResult {
    param([Parameter(Mandatory)]$Context,[Parameter(Mandatory)]$Result)
    if ($Context.Closed) { return }
    if ($Result.PSObject.Properties['Results']) { $Context.Results=@($Result.Results) }
    $message=if ($Result.PSObject.Properties['Error']) { [string]$Result.Error } else { '' }
    $details=if ($Result.PSObject.Properties['ErrorDetails']) { $Result.ErrorDetails } else { $null }
    $Context | Add-Member -NotePropertyName Error -NotePropertyValue $message -Force
    $Context | Add-Member -NotePropertyName ErrorDetails -NotePropertyValue $details -Force
    # This is the same result the caller displays, with no new success inference.
    # Stop-WhinsetSessionLog owns the actual process exit and finish timestamp.
    try { Save-WhinsetSessionSummary -Context $Context }
    catch { [Console]::Error.WriteLine('Whinset: 执行结果无法写入：' + $_.Exception.Message) }
}

function Start-WhinsetSessionLog {
    [CmdletBinding()]
    param([string]$SourceRoot='',[string]$PreferredRoot='',[string]$Purpose='desktop',[switch]$Quiet)
    $active=Get-Variable -Name WhinsetSessionLog -Scope Global -ErrorAction SilentlyContinue
    if ($active -and $active.Value -and -not $active.Value.Closed) {
        $active.Value.References++
        return $active.Value
    }
    $failures=New-Object 'Collections.Generic.List[string]'
    $context=[pscustomobject]@{
        Directory=''; LogPath=''; SummaryPath=''; Purpose=$Purpose
        StartedAt=[DateTimeOffset]::Now.ToString('o'); FinishedAt=$null
        Status='Running'; ExitCode=$null; TranscriptStarted=$false
        Errors=(New-Object 'Collections.Generic.List[object]'); LogSetupErrors=@(); Results=@(); Error=''; ErrorDetails=$null
        Closed=$false; References=1; Quiet=[bool]$Quiet
    }
    $preDesktop=$false
    if ([Environment]::OSVersion.Platform -eq [PlatformID]::Win32NT) {
        try {
            $preDesktop=([Security.Principal.WindowsIdentity]::GetCurrent().User.Value -in @('S-1-5-18','S-1-5-19','S-1-5-20'))
            $setup=Get-ItemProperty -LiteralPath 'HKLM:\SYSTEM\Setup' -ErrorAction SilentlyContinue
            foreach ($flag in @('SystemSetupInProgress','OOBEInProgress')) { if ($setup -and $setup.PSObject.Properties[$flag] -and [int]$setup.$flag -ne 0) { $preDesktop=$true } }
        } catch { }
    }
    $candidates=@($PreferredRoot,$env:WHINSET_SESSION_LOG_ROOT)
    if ($preDesktop) {
        if ($SourceRoot) { $candidates+=Join-Path $SourceRoot 'logs' }
        $candidates+='D:\Whinset-Prepare\logs'
    } else {
        $candidates+='D:\data\whinset\logs'
        if ($SourceRoot) { $candidates+=Join-Path $SourceRoot 'logs' }
    }
    $candidates+=Join-Path ([IO.Path]::GetTempPath()) 'whinset-logs'
    foreach ($candidate in @($candidates | Where-Object { $_ } | Select-Object -Unique)) {
        if (-not (Test-WhinsetSessionLogPath -Path $candidate)) { continue }
        try {
            $name=[DateTimeOffset]::Now.ToString('yyyyMMdd-HHmmss') + '-' + [guid]::NewGuid().ToString('N').Substring(0,8)
            $directory=Join-Path ([IO.Path]::GetFullPath($candidate)) $name
            [void][IO.Directory]::CreateDirectory($directory)
            $log=Join-Path $directory 'session.log'
            # Windows PowerShell 5.1 appends transcripts as ASCII when an
            # existing file has no BOM. Mark this file before transcription.
            [IO.File]::WriteAllText($log,('Whinset session started ' + $context.StartedAt + [Environment]::NewLine),(New-Object Text.UTF8Encoding($true)))
            $context.Directory=$directory; $context.LogPath=$log; $context.SummaryPath=Join-Path $directory 'result.json'
            break
        } catch { $failures.Add($candidate + ': ' + $_.Exception.Message) }
    }
    $context.LogSetupErrors=@($failures.ToArray())
    if ($context.LogPath) {
        try { Start-Transcript -LiteralPath $context.LogPath -Append -Force -ErrorAction Stop | Out-Null; $context.TranscriptStarted=$true }
        catch { $context.LogSetupErrors+= 'Transcript: ' + $_.Exception.Message }
        try { Save-WhinsetSessionSummary -Context $context }
        catch { $context.LogSetupErrors+= 'Summary: ' + $_.Exception.Message }
        if (-not $Quiet) { Write-Host ('日志：' + $context.LogPath) }
    } else { [Console]::Error.WriteLine('Whinset: 无法写入日志，请保留当前窗口的错误信息。') }
    $global:WhinsetSessionLog=$context
    return $context
}

function Write-WhinsetSessionError {
    param([Parameter(Mandatory)]$Context,[Parameter(Mandatory)]$ErrorRecord)
    $entry=[ordered]@{
        Time=[DateTimeOffset]::Now.ToString('o'); Message=[string]$ErrorRecord
        Stack=''; Position=''; Category=''; ExceptionType=''; Phase=''
    }
    if ($ErrorRecord -is [Management.Automation.ErrorRecord]) {
        $entry.Message=$ErrorRecord.Exception.Message; $entry.Stack=[string]$ErrorRecord.ScriptStackTrace
        if ($null -ne $ErrorRecord.InvocationInfo) { $entry.Position=[string]$ErrorRecord.InvocationInfo.PositionMessage }
        $entry.Category=[string]$ErrorRecord.FullyQualifiedErrorId
        $entry.ExceptionType=$ErrorRecord.Exception.GetType().FullName
    } elseif ($ErrorRecord -is [Exception]) {
        $entry.Message=$ErrorRecord.Message; $entry.Stack=$ErrorRecord.StackTrace; $entry.ExceptionType=$ErrorRecord.GetType().FullName
    } else {
        # ErrorDetails crosses the worker/CLI JSON boundary as plain data.
        foreach ($field in @('Message','Stack','Position','Category','ExceptionType','Time','Phase','Command','Arguments','ExitCode','Output','ErrorOutput')) {
            $present=$false; $value=$null
            if ($ErrorRecord -is [Collections.IDictionary]) {
                $present=$ErrorRecord.Contains($field); if ($present) { $value=$ErrorRecord[$field] }
            } elseif ($ErrorRecord.PSObject.Properties[$field]) { $present=$true; $value=$ErrorRecord.$field }
            if ($present -and ($field -ne 'Time' -or $value)) { $entry[$field]=$value }
        }
    }
    foreach ($fieldName in @($entry.Keys)) { if ($entry[$fieldName] -is [string]) { $entry[$fieldName] = Protect-WhinsetLogText -Text $entry[$fieldName] } }
    $Context.Errors.Add([pscustomobject]$entry)
    if ($Context.LogPath -and -not $Context.TranscriptStarted) {
        try { [IO.File]::AppendAllText($Context.LogPath,("ERROR: $($entry.Message)`n$($entry.Position)`n$($entry.Stack)`n"),(New-Object Text.UTF8Encoding($false))) } catch { }
    }
    try { Save-WhinsetSessionSummary -Context $Context } catch { [Console]::Error.WriteLine('Whinset: 错误记录无法写入：' + $_.Exception.Message) }
}

function Stop-WhinsetSessionLog {
    param([Parameter(Mandatory)]$Context,[int]$ExitCode=0,[string]$Status='')
    if ($Context.Closed) { return }
    $Context.References--
    if ($Context.References -gt 0) { return }
    if (-not $Status) {
        $Status=switch ($ExitCode) { 0 {'Complete'} 3 {'Cancelled'} 4 {'ElevationDenied'} 3010 {'RestartRequired'} default {'Failed'} }
    }
    $Context.ExitCode=$ExitCode; $Context.Status=$Status; $Context.FinishedAt=[DateTimeOffset]::Now.ToString('o')
    if ($Context.LogPath -and -not $Context.Quiet) { Write-Host ('日志：' + $Context.LogPath) }
    if ($Context.TranscriptStarted) {
        try { Stop-Transcript -ErrorAction Stop | Out-Null } catch { $Context.LogSetupErrors+= 'Stop transcript: ' + $_.Exception.Message }
    }
    # Console.Error and captured JSON output can bypass PowerShell transcription.
    # Append complete errors after closing the transcript, without writing Host
    # output that could corrupt a public CLI -Json response.
    if ($Context.LogPath -and $Context.Errors.Count) {
        try {
            $lines=@('','--- Error details ---')
            foreach ($errorEntry in $Context.Errors) {
                $lines+=@($errorEntry.Time,$errorEntry.Message)
                foreach ($field in @('Phase','Category','ExceptionType','Command','Arguments','ExitCode')) {
                    if ($errorEntry.PSObject.Properties[$field] -and $null -ne $errorEntry.$field -and [string]$errorEntry.$field -ne '') { $lines+=($field + ': ' + ($errorEntry.$field -join ' ')) }
                }
                $lines+=@($errorEntry.Position,$errorEntry.Stack)
                foreach ($field in @('Output','ErrorOutput')) {
                    if ($errorEntry.PSObject.Properties[$field] -and $errorEntry.$field) { $lines+=($field + ': ' + $errorEntry.$field) }
                }
            }
            $cleanLogText = Protect-WhinsetLogText -Text (($lines -join [Environment]::NewLine)+[Environment]::NewLine)
            [IO.File]::AppendAllText($Context.LogPath, $cleanLogText, (New-Object Text.UTF8Encoding($false)))
        } catch { [Console]::Error.WriteLine('Whinset: 错误详情无法写入日志：' + $_.Exception.Message) }
    }
    try { Save-WhinsetSessionSummary -Context $Context } catch { [Console]::Error.WriteLine('Whinset: 结果记录无法写入：' + $_.Exception.Message) }
    $Context.Closed=$true
}
