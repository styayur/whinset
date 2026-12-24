#requires -Version 5.1
param(
    [Parameter(Mandatory)][string]$PlanPath,
    [Parameter(Mandatory)][string]$PlanHash,
    [Parameter(Mandatory)][string]$Nonce,
    [string]$ManifestSha256 = ''
)
$ErrorActionPreference = 'Stop'
try {
    if ($ManifestSha256) {
        . (Join-Path $PSScriptRoot 'Whinset\01-Utilities.ps1')
        . (Join-Path $PSScriptRoot 'Whinset\04-Security.ps1')
        Assert-WhinsetWorkerSnapshotIntegrity -SnapshotRoot (Split-Path $PSScriptRoot -Parent) -ExpectedManifestSha256 $ManifestSha256 | Out-Null
    }
    Import-Module (Join-Path $PSScriptRoot 'Whinset.psd1') -Force -ErrorAction Stop
    $result = & (Get-Module Whinset) { param($p,$h,$n) Invoke-WhinsetElevatedWorker -PlanPath $p -PlanHash $h -Nonce $n } $PlanPath $PlanHash $Nonce
    exit ([int]$result.ExitCode)
} catch {
    Write-Error $_.Exception.Message
    exit 1
}
