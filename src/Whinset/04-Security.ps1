function Assert-WhinsetSameUser {
    param([Parameter(Mandatory)][string]$OriginalUserSid, [Parameter(Mandatory)][string]$CurrentUserSid)
    if ($OriginalUserSid -ne $CurrentUserSid) {
        throw 'Different-user UAC credentials are unsupported. No worker operations were started. Run as the intended user with same-user elevation.'
    }
}

function Assert-WhinsetSameMachine {
    param([Parameter(Mandatory)]$Plan)
    $current = Get-WhinsetMachineIdentity
    if ([string]::IsNullOrWhiteSpace([string]$current.ComputerName) -or [string]$current.ComputerName -ine [string]$Plan.Environment.ComputerName) {
        throw 'The saved plan belongs to a different computer identity. Review historical evidence and generate a new plan on this Windows installation.'
    }
}

function Assert-WhinsetStateMatchesPlan {
    param([Parameter(Mandatory)]$State, [Parameter(Mandatory)]$Plan)
    if ($State.PlanHash -ne $Plan.PlanHash -or $State.RunId -ne $Plan.RunId -or $State.OriginalUserSid -ne $Plan.Environment.UserSid -or $State.MachineIdentity.ComputerName -ne $Plan.Environment.ComputerName) { throw 'State identity does not match the plan.' }
    $expected = @($Plan.Operations.Id | Sort-Object)
    $actual = @($State.Operations.Id | Sort-Object)
    if (($expected -join "`n") -cne ($actual -join "`n")) { throw 'State operations do not match the plan.' }
    foreach ($record in $State.Operations) {
        $operation = @($Plan.Operations | Where-Object { $_.Id -eq $record.Id })[0]
        if ($record.Kind -ne $operation.Kind -or $record.Privilege -ne $operation.Privilege -or $record.Status -notin @('Pending','Running','Succeeded','AlreadyInstalled','Skipped','Warning','Failed','AwaitingReboot','Blocked')) { throw 'State operation metadata is inconsistent.' }
    }
}

function Assert-WhinsetPrivateAncestors {
    param([Parameter(Mandatory)][string]$Path, [string]$UserSid='')
    # Compatibility name: normal Windows inheritance is accepted in 2.4.
    # This only checks actual paths, not ancestor owners or access-rule policy.
    $cursor = Split-Path ([IO.Path]::GetFullPath($Path)) -Parent
    while ($cursor) {
        if (Test-Path -LiteralPath $cursor) {
            $item = Get-Item -LiteralPath $cursor -Force -ErrorAction Stop
            if ($item.Attributes -band [IO.FileAttributes]::ReparsePoint) { throw "The path redirects through a junction or symbolic link: $cursor" }
        }
        $cursor = Split-Path $cursor -Parent
    }
}

function Assert-WhinsetPrivatePath {
    param([Parameter(Mandatory)][string]$Path, [string]$UserSid='')
    # Historical callers use this name for both files and directories. File
    # access is governed by Windows; ordinary inherited ACLs are not a gate.
    $full = [IO.Path]::GetFullPath($Path)
    $item = Get-Item -LiteralPath $full -Force -ErrorAction Stop
    if ($item.Attributes -band [IO.FileAttributes]::ReparsePoint) { throw "The path redirects through a junction or symbolic link: $full" }
    Assert-WhinsetPrivateAncestors -Path $full
}

function Initialize-WhinsetPrivateRunDirectory {
    param([Parameter(Mandatory)][string]$Path)
    # Use inherited permissions. Never rewrite an existing shared directory or
    # require a special owner. Local multi-user isolation is not claimed.
    Assert-WhinsetPrivateAncestors -Path $Path
    if (-not (Test-Path -LiteralPath $Path)) { New-Item -ItemType Directory -Path $Path -Force -ErrorAction Stop | Out-Null }
    Assert-WhinsetPrivatePath -Path $Path
    if (-not (Get-Item -LiteralPath $Path -Force -ErrorAction Stop).PSIsContainer) { throw "A file occupies the directory path: $Path" }
}

function Assert-WhinsetWorkerSnapshotIntegrity {
    param([Parameter(Mandatory)][string]$SnapshotRoot, [Parameter(Mandatory)][string]$ExpectedManifestSha256)
    if ($ExpectedManifestSha256 -cnotmatch '^[a-f0-9]{64}$') { throw 'Elevated engine manifest hash parameter must be 64 lowercase hex characters.' }
    $rootPath = [IO.Path]::GetFullPath($SnapshotRoot).TrimEnd('\')
    $manifestPath = Join-Path $rootPath 'engine-manifest.json'
    if (-not (Test-Path -LiteralPath $manifestPath)) { throw 'Elevated engine manifest is missing.' }
    $manifestItem = Get-Item -LiteralPath $manifestPath -Force
    if (($manifestItem.Attributes -band [IO.FileAttributes]::ReparsePoint)) { throw 'Elevated engine manifest must not be a link.' }
    if ((Get-WhinsetHashFile -Path $manifestPath) -cne $ExpectedManifestSha256) { throw 'Elevated engine manifest hash mismatch.' }
    $manifest = Get-Content -LiteralPath $manifestPath -Raw -Encoding UTF8 | ConvertFrom-Json
    if ([int]$manifest.SchemaVersion -ne 1 -or @($manifest.Files).Count -eq 0) { throw 'Elevated engine manifest format is invalid.' }
    $expectedRel = @{}
    foreach ($entry in @($manifest.Files)) {
        $rel = [string]$entry.Path
        $hash = [string]$entry.Sha256
        if ([string]::IsNullOrWhiteSpace($rel) -or $rel -match '^[A-Za-z]:' -or $rel.StartsWith('\') -or $rel -match '(^|[\\/])\.\.?([\\/]|$)' -or $hash -cnotmatch '^[a-f0-9]{64}$') { throw "Invalid elevated engine manifest entry: $rel" }
        if ($expectedRel.ContainsKey($rel.ToLowerInvariant())) { throw "Duplicate elevated engine manifest entry: $rel" }
        $expectedRel[$rel.ToLowerInvariant()] = $rel
        $filePath = Join-Path $rootPath $rel
        if (-not (Test-Path -LiteralPath $filePath -PathType Leaf)) { throw "Elevated engine file is missing: $rel" }
        if (((Get-Item -LiteralPath $filePath -Force).Attributes -band [IO.FileAttributes]::ReparsePoint)) { throw "Elevated engine file is a link: $rel" }
        if ((Get-WhinsetHashFile -Path $filePath) -cne $hash) { throw "Elevated engine file hash mismatch: $rel" }
    }
    foreach ($dir in @('src','config','scripts')) {
        $dirPath = Join-Path $rootPath $dir
        if (-not (Test-Path -LiteralPath $dirPath)) { continue }
        foreach ($file in @(Get-ChildItem -LiteralPath $dirPath -File -Recurse -Force)) {
            if ($file.Attributes -band [IO.FileAttributes]::ReparsePoint) { throw "Linked file in elevated engine snapshot: $($file.FullName)" }
            $rel = $file.FullName.Substring($rootPath.Length + 1)
            if (-not $expectedRel.ContainsKey($rel.ToLowerInvariant())) { throw "Unmanifested file in elevated engine snapshot: $rel" }
        }
    }
    return $true
}

function New-WhinsetWorkerSnapshot {
    param([Parameter(Mandatory)][string]$RunDirectory)
    $source = Get-WhinsetRepositoryRoot
    Assert-WhinsetPrivatePath -Path $source
    $expectedFiles = @{}
    # The user-selected local source is trusted. Snapshot its fixed engine
    # directories and freeze hashes so later edits cannot alter this run.
    foreach ($directory in @('src','config','scripts')) {
        $sourceDirectory = Join-Path $source $directory
        $entries = @((Get-Item -LiteralPath $sourceDirectory -Force)) + @(Get-ChildItem -LiteralPath $sourceDirectory -Recurse -Force)
        foreach ($entry in $entries) {
            if ($entry.Attributes -band [IO.FileAttributes]::ReparsePoint) { throw 'Linked files are unsupported in the elevated engine snapshot.' }
            Assert-WhinsetPrivatePath -Path $entry.FullName
            if (-not $entry.PSIsContainer) {
                $relative = $entry.FullName.Substring($source.TrimEnd([IO.Path]::DirectorySeparatorChar).Length + 1)
                $expectedFiles[$relative] = Get-WhinsetHashFile -Path $entry.FullName
            }
        }
    }
    $target = Join-Path $RunDirectory ('engine-' + [guid]::NewGuid().ToString('N'))
    Initialize-WhinsetPrivateRunDirectory -Path $target
    foreach ($directory in @('src','config','scripts')) {
        Copy-Item -LiteralPath (Join-Path $source $directory) -Destination (Join-Path $target $directory) -Recurse
    }
    $manifest = @()
    $copiedFiles = @(Get-ChildItem -LiteralPath $target -File -Recurse)
    if ($copiedFiles.Count -ne $expectedFiles.Count) { throw 'The elevated engine source changed while being copied.' }
    foreach ($file in $copiedFiles) {
        $relative = $file.FullName.Substring($target.Length + 1)
        if ($file.Attributes -band [IO.FileAttributes]::ReparsePoint -or -not $expectedFiles.ContainsKey($relative)) { throw 'Unexpected file in the elevated engine snapshot.' }
        $expected = $expectedFiles[$relative]
        if ((Get-WhinsetHashFile -Path $file.FullName) -cne $expected) { throw "Elevated engine copy verification failed: $relative" }
        $manifest += [pscustomobject]@{ Path=$relative; Sha256=$expected }
    }
    Write-WhinsetJsonFileAtomically -Path (Join-Path $target 'engine-manifest.json') -Value ([ordered]@{ SchemaVersion=1; Version=$script:WhinsetVersion; Files=@($manifest | Sort-Object Path) })
    return (Join-Path $target 'src\Whinset.ElevatedWorker.ps1')
}

function Get-WhinsetNativeErrorCode {
    param([Parameter(Mandatory)][Exception]$Exception)
    $current = $Exception
    while ($null -ne $current) {
        if ($current -is [ComponentModel.Win32Exception]) { return [int]$current.NativeErrorCode }
        if (($current.HResult -band 0x7fff0000) -eq 0x00070000) { return [int]($current.HResult -band 0xffff) }
        $current = $current.InnerException
    }
    return $null
}

function Assert-WhinsetElevationRequest {
    param($Request, $Plan, $State, [string]$PlanPath, [string]$PlanHash, [string]$Nonce)
    if ($Nonce -cnotmatch '^[a-f0-9]{32}$' -or $Request.SchemaVersion -ne 1 -or $Request.Nonce -cne $Nonce -or $Request.PlanHash -cne $PlanHash) { throw 'Elevation request nonce or plan hash does not match.' }
    if ([IO.Path]::GetFullPath([string]$Request.PlanPath) -ine [IO.Path]::GetFullPath($PlanPath) -or $Request.RunId -ne $Plan.RunId -or $Request.OriginalUserSid -ne $Plan.Environment.UserSid) { throw 'Elevation request identity or path does not match.' }
    # PS7 ConvertFrom-Json materializes ISO timestamps as DateTime; PS5.1 leaves strings.
    if ($Request.CreatedAt -is [datetime]) { $created = [DateTimeOffset]$Request.CreatedAt }
    else { $created = [DateTimeOffset]::Parse([string]$Request.CreatedAt, [Globalization.CultureInfo]::InvariantCulture) }
    $age = ([DateTimeOffset]::UtcNow - $created.ToUniversalTime()).TotalSeconds
    if ($age -lt -30 -or $age -gt 600) { throw 'Elevation request is stale or has a future timestamp.' }
    Assert-WhinsetSameUser -OriginalUserSid $Request.OriginalUserSid -CurrentUserSid ([string](Get-WhinsetMachineIdentity).UserSid)
    Assert-WhinsetSameMachine -Plan $Plan
    Assert-WhinsetStateMatchesPlan -State $State -Plan $Plan
}
