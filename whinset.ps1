#requires -Version 5.1
<#
.SYNOPSIS
    Whinset command entry point.
.DESCRIPTION
    Run 'whinset help' for usage. Plan inspects the selected work; apply starts it and requests normal UAC only when administrator permissions are needed.
#>
[CmdletBinding()]
param(
    [Parameter(Position=0)]
    [ArgumentCompleter({
        param($commandName,$parameterName,$wordToComplete,$commandAst,$fakeBoundParameters)
        $word = if ($null -eq $wordToComplete) { '' } else { [string]$wordToComplete }
        foreach ($candidate in @('help','plan','apply','status','doctor','resolve','recover','storage','workspace','install-cli','version','foundation','update','genesis','migration','cancel','contract')) {
            if (-not $word -or $candidate -like "$word*") { [System.Management.Automation.CompletionResult]::new($candidate,$candidate,[System.Management.Automation.CompletionResultType]::ParameterValue,$candidate) }
        }
    })]
    [string]$Command = 'help',
    [Parameter(Position=1)][string]$Topic = '',
    [ArgumentCompleter({
        param($commandName,$parameterName,$wordToComplete,$commandAst,$fakeBoundParameters)
        $word = if ($null -eq $wordToComplete) { '' } else { [string]$wordToComplete }
        foreach ($candidate in @('Custom','Minimal','Developer','AI','Engineering','Full','Foundation')) {
            if (-not $word -or $candidate -like "$word*") { [System.Management.Automation.CompletionResult]::new($candidate,$candidate,[System.Management.Automation.CompletionResultType]::ParameterValue,$candidate) }
        }
    })]
    [string]$Profile = '',
    [ArgumentCompleter({
        param($commandName,$parameterName,$wordToComplete,$commandAst,$fakeBoundParameters)
        $word = if ($null -eq $wordToComplete) { '' } else { [string]$wordToComplete }
        try {
            $catalogPath = Join-Path $env:LOCALAPPDATA 'Whinset\current\config\packages.json'
            if (-not (Test-Path -LiteralPath $catalogPath)) {
                $resolved = Get-Command $commandName -ErrorAction SilentlyContinue | Select-Object -First 1
                if ($resolved -and $resolved.Source) { $catalogPath = Join-Path (Split-Path $resolved.Source -Parent) 'config\packages.json' }
            }
            if (-not (Test-Path -LiteralPath $catalogPath)) { $catalogPath = Join-Path (Get-Location) 'config\packages.json' }
            if (Test-Path -LiteralPath $catalogPath) {
                $catalog = Get-Content -LiteralPath $catalogPath -Raw -Encoding UTF8 | ConvertFrom-Json
                foreach ($package in @($catalog.Packages)) {
                    if (-not $word -or $package.Key -like "$word*" -or $package.Id -like "$word*") { [System.Management.Automation.CompletionResult]::new($package.Key,$package.Key,[System.Management.Automation.CompletionResultType]::ParameterValue,"$($package.Name) [$($package.Source):$($package.Id)]") }
                }
            }
        } catch { }
    })]
    [string[]]$Package = @(),
    [ArgumentCompleter({
        param($commandName,$parameterName,$wordToComplete,$commandAst,$fakeBoundParameters)
        $word = if ($null -eq $wordToComplete) { '' } else { [string]$wordToComplete }
        try {
            $catalogPath = Join-Path $env:LOCALAPPDATA 'Whinset\current\config\packages.json'
            if (-not (Test-Path -LiteralPath $catalogPath)) {
                $resolved = Get-Command $commandName -ErrorAction SilentlyContinue | Select-Object -First 1
                if ($resolved -and $resolved.Source) { $catalogPath = Join-Path (Split-Path $resolved.Source -Parent) 'config\packages.json' }
            }
            if (-not (Test-Path -LiteralPath $catalogPath)) { $catalogPath = Join-Path (Get-Location) 'config\packages.json' }
            if (Test-Path -LiteralPath $catalogPath) {
                $catalog = Get-Content -LiteralPath $catalogPath -Raw -Encoding UTF8 | ConvertFrom-Json
                foreach ($package in @($catalog.Packages)) {
                    if (-not $word -or $package.Key -like "$word*" -or $package.Id -like "$word*") { [System.Management.Automation.CompletionResult]::new($package.Key,$package.Key,[System.Management.Automation.CompletionResultType]::ParameterValue,"$($package.Name) [$($package.Source):$($package.Id)]") }
                }
            }
        } catch { }
    })]
    [string[]]$Exclude = @(),
    [ArgumentCompleter({
        param($commandName,$parameterName,$wordToComplete,$commandAst,$fakeBoundParameters)
        $word = if ($null -eq $wordToComplete) { '' } else { [string]$wordToComplete }
        foreach ($candidate in @('Core','Developer','AI','Engineering','Personal','Optional','Foundation')) {
            if (-not $word -or $candidate -like "$word*") { [System.Management.Automation.CompletionResult]::new($candidate,$candidate,[System.Management.Automation.CompletionResultType]::ParameterValue,$candidate) }
        }
    })]
    [string[]]$Group = @(),
    [switch]$IncludePersonal,
    [switch]$SkipStoreApps,
    [ArgumentCompleter({
        param($commandName,$parameterName,$wordToComplete,$commandAst,$fakeBoundParameters)
        $word = if ($null -eq $wordToComplete) { '' } else { [string]$wordToComplete }
        foreach ($candidate in @('Auto','WindowsBase','Development')) {
            if (-not $word -or $candidate -like "$word*") { [System.Management.Automation.CompletionResult]::new($candidate,$candidate,[System.Management.Automation.CompletionResultType]::ParameterValue,$candidate) }
        }
    })]
    [string]$Stage = 'Auto',
    [switch]$ConfigureEnvironment,
    [string]$DataRoot = '',
    [string]$SettingsPath = '',
    [string]$HandoffPath = '',
    [AllowNull()]$Storage = $null,
    [switch]$AllowSystemInstall,
    [ValidatePattern('^3\.[0-9]+(?:\.[0-9]+)?$')][string]$PythonVersion = '3.15',
    [switch]$SkipCondaInit,
    [switch]$EnableWsl,
    [switch]$EnableDocker,
    [switch]$DockerSmokeTest,
    [switch]$ApplicationsOnly,
    [int]$MaxAttempts = 2,
    [int]$InstallTimeoutSeconds = 3600,
    [switch]$AcceptAgreements,
    [switch]$Json,
    [switch]$Offline,
    [switch]$Detailed,
    [Alias('WhatIf')][switch]$PlanOnly,
    [string]$ConfigPath = '',
    [string]$StateDirectory = '',
    [string]$RunId = '',
    [string]$ArtifactDirectory = '',
    [switch]$Retry,
    [string]$EventsPath = '',
    [string]$ExpectedReviewHash = '',
    [string]$BlueprintPath = '',
    [string]$OutputPath = '',
    [string]$Drive = '',
    [string]$Role = '',
    [switch]$ConfirmCreate,
    [Alias('?')][switch]$Help
)
$ErrorActionPreference = 'Stop'
# A stable pipe encoding is part of the -Json contract, including PowerShell 5.1.
[Console]::OutputEncoding = New-Object Text.UTF8Encoding($false)
$cliArguments=@{}
foreach ($name in $PSBoundParameters.Keys) { $cliArguments[$name]=$PSBoundParameters[$name] }
$context=$null
$code=2
$priorProgress=$env:WHINSET_PROGRESS
try {
    . (Join-Path $PSScriptRoot 'scripts\Session-Log.ps1')
    if ($Command -ne 'workspace' -or ($Topic -eq 'apply' -and $ConfirmCreate -and !$PlanOnly)) {
        $context=Start-WhinsetSessionLog -SourceRoot $PSScriptRoot -Purpose ('cli:' + $Command) -Quiet:$Json
    }
    if ($Json) { $env:WHINSET_PROGRESS='0' } else { $env:WHINSET_PROGRESS='1' }
    Import-Module (Join-Path $PSScriptRoot 'src\Whinset.psd1') -Force -ErrorAction Stop
    # Preserve which settings were explicitly supplied, including switch:$false.
    Invoke-Whinset @cliArguments
    $code=[int]$global:LASTEXITCODE
} catch {
    if ($context) { Write-WhinsetSessionError -Context $context -ErrorRecord $_ }
    if ($Json) { [ordered]@{ Ok=$false; Command=$Command; ExitCode=2; Error=$_.Exception.Message } | ConvertTo-Json -Depth 8 -Compress } else { [Console]::Error.WriteLine("whinset: $($_.Exception.Message)") }
} finally {
    if ($context) { Stop-WhinsetSessionLog -Context $context -ExitCode $code }
    if ($null -eq $priorProgress) { Remove-Item Env:WHINSET_PROGRESS -ErrorAction SilentlyContinue } else { $env:WHINSET_PROGRESS=$priorProgress }
}
exit $code
