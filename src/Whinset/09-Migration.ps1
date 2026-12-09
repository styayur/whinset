function Get-WhinsetHistoricalRuns {
    param([Parameter(Mandatory)][string]$StateDirectory)
    $runs = Join-Path $StateDirectory 'runs'
    if (-not (Test-Path -LiteralPath $runs -PathType Container)) { return @() }
    if ((Get-Item -LiteralPath $runs -Force).Attributes -band [IO.FileAttributes]::ReparsePoint) { throw 'Historical state discovery does not follow linked directories.' }
    $directories = @(Get-ChildItem -LiteralPath $runs -Directory -Force -ErrorAction Stop | Select-Object -First 201)
    if ($directories.Count -gt 200) { throw 'More than 200 historical runs exist. Select a smaller read-only state archive for review.' }
    foreach ($directory in $directories) {
        if ($directory.Attributes -band [IO.FileAttributes]::ReparsePoint) { continue }
        $planPath = Join-Path $directory.FullName 'plan.json'
        $statePath = Join-Path $directory.FullName 'state.json'
        $entry = [ordered]@{ RunDirectory=$directory.FullName; RunId=''; Version='Unknown'; Status='Unreadable'; SameUser=$false; ReplayAllowed=$false; Detail='Historical evidence only; generate a new reviewed 2.5.3 plan.' }
        try {
            foreach ($path in @($planPath,$statePath)) {
                $file = Get-Item -LiteralPath $path -Force -ErrorAction Stop
                if ($file.Attributes -band [IO.FileAttributes]::ReparsePoint -or $file.Length -gt 4194304) { throw 'Historical control file is linked or exceeds the 4 MiB inspection limit.' }
            }
            $plan = Read-WhinsetJsonFile -Path $planPath
            $state = Read-WhinsetJsonFile -Path $statePath
            $entry.RunId = [string](Get-WhinsetStorageValue $state 'RunId' '')
            $entry.Version = [string](Get-WhinsetStorageValue $plan 'WhinsetVersion' 'Unknown')
            $entry.Status = [string](Get-WhinsetStorageValue $state 'Status' 'Unknown')
            $entry.SameUser = ([string](Get-WhinsetStorageValue $state 'OriginalUserSid' '') -ceq [string](Get-WhinsetMachineIdentity).UserSid)
        } catch { $entry.Detail = $_.Exception.Message }
        [pscustomobject]$entry
    }
}

function Get-WhinsetMigrationReport {
    param([string]$LegacyDataRoot = '', [string]$LegacyStateDirectory = '', [Parameter(Mandatory)]$Storage)
    $destination = Get-WhinsetStorageLayout -Storage $Storage
    if (-not $destination.Enabled) { throw 'Migration review requires a destination storage configuration.' }
    $source = Get-WhinsetStorageLayout -DataRoot $LegacyDataRoot
    if (-not $LegacyStateDirectory -and $source.Enabled) { $LegacyStateDirectory = $source.State }
    $actions = @()
    if ($source.Enabled) {
        foreach ($role in @('Apps','Runtime','Tools','Data','Cache','Temp','Projects','State','Artifacts','Cli')) {
            $from = [string]$source.Roots.$role
            $to = [string]$destination.Roots.$role
            $action = 'Review'
            $detail = ''
            switch ($role) {
                'Apps' { $action='DiscoverOrReinstall'; $detail='Keep the original installation. Reuse verified packages where supported; registered applications need their own installer to change location.' }
                'Runtime' { $action='RecreateAfterReview'; $detail='Record requested Python/Node/toolchain versions, then recreate environments at the destination. Do not move runtime trees or project virtual environments.' }
                'Tools' { $action='RegenerateEntrypoints'; $detail='Generate new uv guards and shell entries from the destination settings; old guards keep their old root and volume bindings.' }
                'Data' { $action='ReviewApplicationData'; $detail='Export/import application data using each application. No automatic credential, subscription or account-data copy.' }
                'Cache' { $action='RebuildWhenNeeded'; $detail='New downloads use the destination cache. The old cache is preserved until separately reviewed for cleanup.' }
                'Temp' { $action='LeaveOriginal'; $detail='Do not migrate temporary or partially downloaded files.' }
                'Projects' { $action='KeepUserContent'; $detail='Projects and personal folders remain in place. Project relocation is a separate user decision.' }
                'State' { $action='ArchiveEvidenceOnly'; $detail='Preserve historical plan/state/log files read-only. Never import their authorization or replay them with the new engine.' }
                'Artifacts' { $action='ReverifyBeforeCopy'; $detail='Only exact reviewed Foundation assets may be staged through genesis prepare; hashes are verified again after copying.' }
                'Cli' { $action='InstallVerifiedCopy'; $detail='Use install-cli with the new settings; it verifies a parallel staging copy before switching current and retains the prior copy.' }
            }
            if ($from -ieq $to) { $action='KeepLocation'; $detail='The role already uses the requested location; no tree move is needed. Recheck software and volume identity before execution.' }
            $actions += [pscustomobject]@{ Role=$role; Source=$from; Destination=$to; SourceExists=(Test-Path -LiteralPath $from); Action=$action; Detail=$detail; AutomaticDelete=$false }
        }
    }
    $history = @()
    if ($LegacyStateDirectory) { $history = @(Get-WhinsetHistoricalRuns -StateDirectory $LegacyStateDirectory) }
    return [pscustomobject][ordered]@{
        Ok=$true; ExitCode=0; WhinsetVersion=$script:WhinsetVersion; Status='ReviewOnly'; ReadOnly=$true
        Source=$source; Destination=$destination; Actions=$actions; HistoricalRuns=$history
        AuthorizationTransferred=$false; AutomaticSoftwareRelocation=$false; CleanupPerformed=$false
        NextStep='Review this inventory, then run the desktop launcher with the new settings to discover current software and generate a fresh plan. Preserve originals until the new locations are verified.'
    }
}

function Write-WhinsetMigrationHuman {
    param([Parameter(Mandatory)]$Report)
    Write-Output 'Whinset 2.5.3 migration review (read-only)'
    if (@($Report.Actions).Count -gt 0) { $Report.Actions | Select-Object Role,Source,Destination,Action | Format-Table -AutoSize | Out-String -Width 240 | Write-Output }
    if (@($Report.HistoricalRuns).Count -gt 0) { $Report.HistoricalRuns | Select-Object RunId,Version,Status,SameUser,ReplayAllowed | Format-Table -AutoSize | Out-String -Width 180 | Write-Output }
    Write-Output $Report.NextStep
}
