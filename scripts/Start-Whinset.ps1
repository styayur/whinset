#requires -Version 5.1
[CmdletBinding()]
param(
    [ValidateSet('wizard','plan','apply','inspect','prepare','recover','logs')][string]$Mode='wizard',
    [string]$SettingsPath='', [string]$HandoffPath='', [switch]$Legacy
)
$ErrorActionPreference='Stop'
. (Join-Path $PSScriptRoot 'Session-Log.ps1')
$context=Start-WhinsetSessionLog -SourceRoot (Split-Path $PSScriptRoot -Parent) -Purpose desktop
$code=2
try {
    . (Join-Path $PSScriptRoot 'Start-GenesisWizard.ps1') -Mode $Mode -SettingsPath $SettingsPath -HandoffPath $HandoffPath -Legacy:$Legacy
    $code=Start-WhinsetGenesisWizard -RunMode $Mode -ConfigurationPath $SettingsPath -ResumePath $HandoffPath -UseLegacy:$Legacy
} catch [OperationCanceledException] {
    Write-Host '已取消。'; $code=3
} catch {
    Write-WhinsetSessionError -Context $context -ErrorRecord $_
    Write-Host ('未完成：' + $_.Exception.Message) -ForegroundColor Red
} finally { Stop-WhinsetSessionLog -Context $context -ExitCode $code }
exit ([int]$code)
