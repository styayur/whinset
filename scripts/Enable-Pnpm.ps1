#requires -Version 5.1
[CmdletBinding()]
param([string]$DataRoot = '', [string]$ConfigPath = '', [switch]$AcceptAgreements)
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
$root = Split-Path $PSScriptRoot -Parent
Import-Module (Join-Path $root 'src\Whinset.psd1') -Force
& (Get-Module Whinset) {
    param($ChosenRoot,$ChosenConfig)
    $context = Get-WhinsetDevelopmentStorageContext -DataRoot $ChosenRoot -ConfigPath $ChosenConfig
    $layout = $context.Storage
    $plan = $context.Plan
    $plan.Request.Packages = @('fnm')
    Initialize-WhinsetStorageProcess -Plan $plan -PackageKey fnm
    $fnm = Find-WhinsetManagedExecutable -Plan $plan -PackageKey fnm -FileName fnm.exe
    if (-not $fnm) { throw 'fnm must be selected and configured before this optional pnpm setup.' }
    $multishell = Initialize-WhinsetFnmSession -Plan $plan -FnmPath $fnm
    $node = Select-WhinsetExistingFnmNode -Plan $plan -FnmPath $fnm -Multishell $multishell
    if ($node.Status -ne 'Ready') { throw ($node.Error + ' Run Whinset to finish the selected Node environment.') }
    $npm = Join-Path $multishell 'npm.cmd'
    # The default npm prefix can be a fnm shell link or an old .npmrc override.
    # Supply an explicit non-C prefix for this optional tool, without changing
    # every project's/global npm prefix or depending on a transient shell link.
    $prefix = $layout.Tools + '\pnpm'
    Initialize-WhinsetOwnedStorageDirectory -Path $prefix -Storage $layout -Role Tools
    $pnpm = Join-Path $prefix 'pnpm.cmd'
    $existing=$false
    if (Test-Path -LiteralPath $pnpm -PathType Leaf) {
        $version=& $pnpm --version
        $existing=$LASTEXITCODE -eq 0 -and ([string]$version).Trim() -match '^[0-9]+\.[0-9]+\.[0-9]+'
    }
    if (-not $existing) {
        & $npm install --global --prefix $prefix pnpm
        if ($LASTEXITCODE -ne 0) { throw 'pnpm installation failed.' }
    }
    if (-not (Test-Path -LiteralPath $pnpm)) { throw 'pnpm.cmd was not found in the active Node runtime.' }
    $store = $layout.Cache + '\pnpm'
    Initialize-WhinsetOwnedStorageDirectory -Path $store -Storage $layout -Role Cache
    & $pnpm config set store-dir $store --global
    if ($LASTEXITCODE -ne 0) { throw 'pnpm store configuration failed.' }
    $reported = & $pnpm store path
    $reportedPath = ([string]$reported).Trim().TrimEnd('\')
    if ($LASTEXITCODE -ne 0 -or ($reportedPath -ine $store -and -not $reportedPath.StartsWith($store + '\',[StringComparison]::OrdinalIgnoreCase))) { throw "pnpm did not use the required store: $reported" }
    [void](Add-WhinsetUserPathEntry -PathEntry $prefix)
    Write-Host "pnpm configured. Shared store: $reported"
    Write-Host 'Existing npm/yarn projects retain their lockfiles. This command does not migrate projects.'
} $DataRoot $ConfigPath
