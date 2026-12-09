#requires -Version 5.1
[CmdletBinding()]
param([string]$DataRoot = '', [string]$ConfigPath = '')
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
$root = Split-Path $PSScriptRoot -Parent
try {
    if ($env:OS -ne 'Windows_NT') { throw 'Open-DevShell requires Windows.' }
    Import-Module (Join-Path $root 'src\Whinset.psd1') -Force
    $sessionInfo = & (Get-Module Whinset) {
        param($ChosenRoot,$ChosenConfig)
        $context = Get-WhinsetDevelopmentStorageContext -DataRoot $ChosenRoot -ConfigPath $ChosenConfig
        $layout = $context.Storage
        $catalog = Read-WhinsetCatalog -Path (Join-Path (Get-WhinsetRepositoryRoot) 'config\packages.json')
        $selection = Resolve-WhinsetSelection -Catalog $catalog -Profile Custom -Package @($context.Plan.Request.Packages)
        $sessionPlan = $context.Plan
        $sessionPlan.Request.Packages = @($selection.Packages.Key)
        Initialize-WhinsetStorageProcess -Plan $sessionPlan
        $verifiedMultishell = ''
        foreach ($key in @('fnm','uv')) {
            if ($key -notin @($selection.Packages.Key)) { continue }
            $priorPath = $env:Path
            $priorMultishell = $env:FNM_MULTISHELL_PATH
            try {
            Initialize-WhinsetStorageProcess -Plan $sessionPlan -PackageKey $key
            $executable = Find-WhinsetManagedExecutable -Plan $sessionPlan -PackageKey $key -FileName ($key + '.exe')
            if (-not $executable) { throw "$key is selected but not installed. Finish Start-Whinset.cmd first." }
            $env:Path = (Split-Path $executable -Parent) + ';' + $env:Path
            if ($key -eq 'fnm') {
                $multishell = Initialize-WhinsetFnmSession -Plan $sessionPlan -FnmPath $executable
                $node = Select-WhinsetExistingFnmNode -Plan $sessionPlan -FnmPath $executable -Multishell $multishell
                if ($node.Status -ne 'Ready') { throw ($node.Error + ' Run Whinset to finish the selected Node environment.') }
                $verifiedMultishell = $multishell
            } else { Assert-WhinsetUvDirectories -Plan $sessionPlan -UvPath $executable }
            } catch {
                if ($key -eq 'fnm') {
                    $env:Path = $priorPath
                    [Environment]::SetEnvironmentVariable('FNM_MULTISHELL_PATH',$priorMultishell,'Process')
                }
                Write-Host ("$key 未就绪：" + $_.Exception.Message) -ForegroundColor Yellow
            }
        }
        # A later PATH refresh must not discard the shell-specific fnm directory.
        if ($verifiedMultishell) { $env:Path = $verifiedMultishell + ';' + $env:Path }
        $uvGuard = $layout.Tools + '\uv-launcher'
        if (Test-Path -LiteralPath (Join-Path $uvGuard 'uv.cmd')) { $env:Path = $uvGuard + ';' + $env:Path }
        return [pscustomobject]@{ Layout=$layout.Layout; Projects=$layout.Projects; Temp=$layout.Temp }
    } $DataRoot $ConfigPath
    if (Test-Path -LiteralPath $sessionInfo.Projects -PathType Container) { Set-Location -LiteralPath $sessionInfo.Projects }
    Write-Host "Whinset development shell: $($sessionInfo.Layout)"
    Write-Host "Projects: $($sessionInfo.Projects)"
    Write-Host "This shell and child processes use non-C TMP/TEMP: $($sessionInfo.Temp)"
    Write-Host 'After entering an existing Node project, run fnm use to respect its .node-version/.nvmrc.'
    Write-Host 'For Python projects use uv sync / uv run; each project keeps its own .venv.'
    $global:LASTEXITCODE = 0
} catch {
    [Console]::Error.WriteLine("Whinset development shell was not initialized: $($_.Exception.Message)")
    $global:LASTEXITCODE = 2
}
