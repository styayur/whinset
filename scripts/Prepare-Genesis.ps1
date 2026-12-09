#requires -Version 5.1
[CmdletBinding()]
param([ValidateSet('inspect','prepare')][string]$Mode='inspect',[string]$SettingsPath='',[string[]]$Package=@('WUTNet'),[string]$ArtifactDirectory='',[switch]$Offline,[switch]$AcceptAgreements)
$ErrorActionPreference='Stop'
$root=Split-Path $PSScriptRoot -Parent
. (Join-Path $PSScriptRoot 'Session-Log.ps1')
$context=Start-WhinsetSessionLog -SourceRoot $root -Purpose ('prepare:' + $Mode)
$code=2
try {
    Import-Module (Join-Path $root 'src/Whinset.psd1') -Force -ErrorAction Stop
    Invoke-Whinset genesis $Mode -SettingsPath $SettingsPath -Package $Package -ArtifactDirectory $ArtifactDirectory -Offline:$Offline -AcceptAgreements:$AcceptAgreements | Out-Host
    $code=[int]$global:LASTEXITCODE
} catch { Write-WhinsetSessionError -Context $context -ErrorRecord $_; Write-Host ('未完成：' + $_.Exception.Message) -ForegroundColor Red }
finally { Stop-WhinsetSessionLog -Context $context -ExitCode $code }
exit $code
