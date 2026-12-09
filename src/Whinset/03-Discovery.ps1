# Discovery reads registration and executable metadata. It never starts a found
# executable, interprets an uninstall command, or adopts its installation folder.
function Get-WhinsetDiscoveryRule {
    param([Parameter(Mandatory)][string]$Key)
    $deployment=Get-WhinsetPackageDeployment -Key $Key
    if ($deployment) { return $deployment.Discovery }
    return $null
}

function Get-WhinsetDiscoveryProperty {
    param([AllowNull()]$InputObject,[Parameter(Mandatory)][string]$Name,[AllowNull()]$Default='')
    if ($null -eq $InputObject) { return $Default }
    if ($InputObject -is [Collections.IDictionary]) { if ($InputObject.Contains($Name)) { return $InputObject[$Name] }; return $Default }
    if ($InputObject.PSObject.Properties[$Name]) { return $InputObject.$Name }
    return $Default
}

function Test-WhinsetDiscoveryPath {
    param([Parameter(Mandatory)][string]$Path)
    # Registration values and PATH are observations, not executable instructions.
    if ($Path -notmatch '^[A-Za-z]:\\' -or $Path -match '[\x00-\x1f*?]' -or $Path.Substring(3) -match '(?:^|\\)\.\.(?:\\|$)') { return $false }
    $cursor=$Path
    try {
        while ($cursor) {
            if (Test-Path -LiteralPath $cursor) {
                $item=Get-Item -LiteralPath $cursor -Force -ErrorAction Stop
                if ($item.Attributes -band [IO.FileAttributes]::ReparsePoint) { return $false }
            }
            $cursor=Split-Path $cursor -Parent
        }
        return $true
    } catch { return $false }
}

function Get-WhinsetRegisteredApplicationLocations {
    param([Parameter(Mandatory)]$Rule)
    if ([Environment]::OSVersion.Platform -ne 'Win32NT') { return [pscustomobject]@{Locations=@();Errors=@('Native Windows application registration is unavailable.')} }
    $locations=@();$errors=@()
    foreach ($root in @('HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall','HKLM:\Software\Microsoft\Windows\CurrentVersion\Uninstall','HKLM:\Software\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall')) {
        try {
            if (-not (Test-Path -LiteralPath $root)) { continue }
            foreach ($key in @(Get-ChildItem -LiteralPath $root -ErrorAction Stop)) {
                $record=Get-ItemProperty -LiteralPath $key.PSPath -ErrorAction Stop
                $name=[string](Get-WhinsetDiscoveryProperty $record DisplayName)
                if ($name -notmatch $Rule.Registry) { continue }
                $directory=[string](Get-WhinsetDiscoveryProperty $record InstallLocation)
                if ($directory) { $directory=[Environment]::ExpandEnvironmentVariables($directory.Trim().Trim('"')); if (Test-WhinsetDiscoveryPath $directory) { $locations += [pscustomobject]@{Path=$directory;Origin='Registration';Version=[string](Get-WhinsetDiscoveryProperty $record DisplayVersion);DisplayName=$name} } }
                $icon=[string](Get-WhinsetDiscoveryProperty $record DisplayIcon)
                # Only a literal .exe path, with an optional numeric icon index.
                if ($icon -match '^\s*"?([A-Za-z]:\\[^"\r\n]+?\.exe)"?(?:,-?\d+)?\s*$') {
                    $iconPath=[Environment]::ExpandEnvironmentVariables($Matches[1])
                    if (Test-WhinsetDiscoveryPath $iconPath) { $locations += [pscustomobject]@{Path=$iconPath;Origin='Registration';Version=[string](Get-WhinsetDiscoveryProperty $record DisplayVersion);DisplayName=$name} }
                }
            }
        } catch { $errors += 'Could not completely read application registration.' }
    }
    return [pscustomobject]@{Locations=@($locations);Errors=@($errors)}
}

function Find-WhinsetDiscoveryExecutables {
    param([Parameter(Mandatory)][AllowEmptyCollection()][string[]]$Roots,[Parameter(Mandatory)][string[]]$FileNames,[int]$MaxDepth=3,[int]$MaxEntries=4096)
    $files=@();$errors=@();$count=0
    $pending=New-Object 'Collections.Generic.Queue[object]'
    $seen=@{}
    foreach ($root in @($Roots | Where-Object { $_ } | Select-Object -Unique)) { $pending.Enqueue([pscustomobject]@{Path=$root;Depth=0}) }
    while ($pending.Count -gt 0) {
        $entry=$pending.Dequeue()
        if ($seen.ContainsKey($entry.Path)) { continue };$seen[$entry.Path]=$true
        if (-not (Test-WhinsetDiscoveryPath $entry.Path)) { $errors+='A candidate path is redirected or invalid.';continue }
        try {
            if (-not (Test-Path -LiteralPath $entry.Path)) { continue }
            $item=Get-Item -LiteralPath $entry.Path -Force -ErrorAction Stop
            if (-not $item.PSIsContainer) { if ($item.Name -in $FileNames) { $files+=$item.FullName };continue }
            foreach ($child in @(Get-ChildItem -LiteralPath $item.FullName -Force -ErrorAction Stop)) {
                $count++
                if ($count -gt $MaxEntries) { $errors+='Discovery limit reached; remaining files were not examined.';return [pscustomobject]@{Paths=@($files | Select-Object -Unique);Errors=$errors} }
                if ($child.Attributes -band [IO.FileAttributes]::ReparsePoint) { $errors+='A redirected discovery entry was skipped; its identity remains unknown.';continue }
                if ($child.PSIsContainer) { if ($entry.Depth -lt $MaxDepth) { $pending.Enqueue([pscustomobject]@{Path=$child.FullName;Depth=($entry.Depth+1)}) } }
                elseif ($child.Name -in $FileNames) { $files+=$child.FullName }
            }
        } catch { $errors+='A candidate directory could not be read completely.' }
    }
    return [pscustomobject]@{Paths=@($files | Select-Object -Unique);Errors=@($errors)}
}

function Get-WhinsetExecutableObservation {
    param([Parameter(Mandatory)][string]$Path,[Parameter(Mandatory)]$Rule,[string]$Origin='DeclaredApps')
    $result=[ordered]@{Path=$Path;Origin=$Origin;ProductName='';CompanyName='';Version='';IdentityMatched=$false;Sha256='';Signature='NotChecked';Management='ExternalReadOnly';Detail=''}
    try {
        if (-not (Test-WhinsetDiscoveryPath $Path)) { throw 'Executable path is invalid or redirected.' }
        $file=Get-Item -LiteralPath $Path -Force -ErrorAction Stop
        if ($file.PSIsContainer -or $file.Name -notin @($Rule.Files) -or $file.Length -gt 1GB) { throw 'Candidate executable is not an expected bounded file.' }
        $metadata=$file.VersionInfo
        $result.ProductName=[string]$metadata.ProductName
        $result.CompanyName=[string]$metadata.CompanyName
        $result.Version=[string]$metadata.ProductVersion
        if (-not $result.Version) { $result.Version=[string]$metadata.FileVersion }
        $result.IdentityMatched=([bool]($result.ProductName -match $Rule.Product -or [string]$metadata.FileDescription -match $Rule.Product) -and $result.Version -match '\d')
        $result.Sha256=Get-WhinsetHashFile -Path $Path
        # Hashes preserve observation identity; metadata is not a trusted signature.
        # No candidate file is executed by discovery, even when metadata matches.
        $result.Detail=if($result.IdentityMatched){'Existing product and version found.'}else{'The file name matched, but product/version information is incomplete.'}
    } catch { $result.Detail=$_.Exception.Message }
    return [pscustomobject]$result
}

function Get-WhinsetDiscoveryCompliance {
    param([Parameter(Mandatory)][string]$Key,[AllowEmptyString()][string]$Path,[AllowNull()]$Storage)
    if (-not $Storage -or -not $Storage.Enabled) { return 'NotRequested' }
    if ($Path) {
        foreach ($root in @($Storage.Programs,$Storage.Runtime,$Storage.Tools)) {
            if ($root -and ($Path -ieq $root -or $Path.StartsWith($root.TrimEnd('\')+'\',[StringComparison]::OrdinalIgnoreCase))) { return 'Compliant' }
        }
    }
    $policy=Get-WhinsetDiscoveryProperty $Storage Policy $null
    if ($Key -in @(Get-WhinsetDiscoveryProperty $policy SystemInstallExceptions @())) { return 'Exception' }
    if ($Path) { return 'OutsidePolicy' }
    return 'Unknown'
}

function Get-WhinsetPackageDiscovery {
    param([Parameter(Mandatory)]$Package,[AllowNull()]$Storage=$null,[AllowNull()]$Probe=$null)
    $key=[string]$Package.Key
    $result=[ordered]@{Key=$key;Status='Unknown';Origin='Unknown';Path='';Version='';VersionVerified=$false;Reusable=$false;DirectoryCompliance='Unknown';Management='ExternalReadOnly';Detail='';Candidates=@();Errors=@()}
    $rule=Get-WhinsetDiscoveryRule -Key $key
    $registration=[pscustomobject]@{Locations=@();Errors=@()}
    $commandPaths=@()
    $candidateScanIncomplete=$false
    if ($rule) {
        $registration=Get-WhinsetRegisteredApplicationLocations -Rule $rule
        $roots=@($registration.Locations | ForEach-Object { $_.Path })
        if ($Storage -and $Storage.Enabled) {
            # A package's declared target may be outside Programs\Key (Rustup
            # uses Tools\cargo). Search that small root directly so unrelated
            # applications cannot exhaust the shared-folder discovery limit.
            $requested=Get-WhinsetPackageLocation -Key $key -Storage $Storage
            if ($requested) { $roots=@($requested)+$roots }
            $roots += $Storage.Programs.TrimEnd('\')+'\'+$key
        }
        if ([Environment]::OSVersion.Platform -eq 'Win32NT') {
            foreach ($name in @($rule.Files)) {
                $command=Get-Command -Name $name -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
                if ($command -and $command.Source) { $roots += [string]$command.Source; $commandPaths += [string]$command.Source }
            }
        }
        $targeted=Find-WhinsetDiscoveryExecutables -Roots $roots -FileNames $rule.Files
        $candidateScanIncomplete=@($targeted.Errors).Count -gt 0
        $broad=[pscustomobject]@{Paths=@();Errors=@()}
        if ($Storage -and $Storage.Enabled) { $broad=Find-WhinsetDiscoveryExecutables -Roots @([string]$Storage.Programs) -FileNames $rule.Files }
        # Shared Apps can contain unrelated protected folders and junctions.
        # Keep broad-scan notes without making every missing package depend on
        # reading those folders. Errors in this package's own roots still matter.
        foreach ($path in @(@($targeted.Paths)+@($broad.Paths) | Select-Object -Unique)) {
            $origin=if($path -in $commandPaths){'Path'}else{'DeclaredApps'}
            foreach ($registered in @($registration.Locations)) { if ($path -ieq $registered.Path -or $path.StartsWith($registered.Path.TrimEnd('\')+'\',[StringComparison]::OrdinalIgnoreCase)) { $origin='Registration';break } }
            $result.Candidates += Get-WhinsetExecutableObservation -Path $path -Rule $rule -Origin $origin
        }
        $result.Errors=@($registration.Errors)+@($targeted.Errors)+@($broad.Errors)
    }
    $installedValue=Get-WhinsetDiscoveryProperty $Probe Installed $null
    $inventoryKnown=($null -ne $installedValue)
    $installed=[bool]$installedValue
    # Prefer a verified Whinset-managed portable target over an additional
    # vendor registration outside the selected D: layout. This is important
    # for Java, where the user's pre-existing C: JDK is intentionally retained.
    if ($Storage -and $Storage.Enabled -and $Storage.Layout -eq 'SplitRoots' -and $key -eq 'OpenJDK21') {
        $managedTarget=Get-WhinsetPackageLocation -Key $key -Storage $Storage
        $managedValid=$false
        $managedExecutable=''
        if ($key -eq 'OpenJDK21' -and $managedTarget -and (Test-WhinsetJdk21Home -Path $managedTarget)) {
            $managedValid=$true
            $managedExecutable=Join-Path $managedTarget 'bin\java.exe'
            $releaseText=[IO.File]::ReadAllText((Join-Path $managedTarget 'release'))
            $versionMatch=[regex]::Match($releaseText,'(?m)^JAVA_VERSION="([^"]+)"')
            if ($versionMatch.Success) { $result.Version=$versionMatch.Groups[1].Value }
        }
        if ($managedValid) {
            $result.Status='Installed'; $result.Origin='WhinsetManaged'; $result.Path=$managedExecutable
            $result.VersionVerified=$true; $result.Reusable=$true; $result.DirectoryCompliance='Compliant'
            $result.Management='WhinsetManaged'
            $result.Detail="Verified Whinset-managed Microsoft portable deployment found at $managedTarget; other registered copies were preserved."
            return [pscustomobject]$result
        }
    }
    # PowerShell uses automatic $Matches for regex captures (case-insensitive name).
    # Registration filtering below may match a DisplayIcon ending in .exe.
    $identityCandidates=@($result.Candidates | Where-Object IdentityMatched)
    $all=@($result.Candidates)
    if ($installed -and $Storage -and $Storage.Enabled) {
        $expected=Get-WhinsetPackageLocation -Key $key -Storage $Storage
        # Go/Rust-built CLI binaries may have no PE version resource. A successful
        # exact WinGet probe plus a real expected filename inside its requested
        # package directory provides location evidence without executing it.
        foreach ($candidate in $all) {
            $knownLocation=($expected -and $candidate.Path.StartsWith($expected.TrimEnd('\')+'\',[StringComparison]::OrdinalIgnoreCase)) -or $candidate.Origin -in @('Registration','Path')
            if ($candidate.Sha256 -and $knownLocation -and $candidate.Path -notin @($identityCandidates | ForEach-Object { $_.Path })) { $identityCandidates+=$candidate }
        }
    }
    $probeError=[string](Get-WhinsetDiscoveryProperty $Probe Error)
    $versionPolicy=[string](Get-WhinsetDiscoveryProperty $Package VersionPolicy)
    # A single registration can expose two binaries, such as 7z.exe and 7zFM.exe.
    $installDirs=@($identityCandidates | ForEach-Object {
        $parent=Split-Path $_.Path -Parent
        $candidatePath=[string]$_.Path
        # Git exposes bin/git.exe and cmd/git.exe in one installation. Use the
        # observed registration root, not each executable's immediate parent.
        $registeredRoots=@($registration.Locations | Where-Object { $_.Path -notmatch '\.exe$' -and $candidatePath.StartsWith($_.Path.TrimEnd('\')+'\',[StringComparison]::OrdinalIgnoreCase) } | Sort-Object { $_.Path.Length })
        if ($registeredRoots.Count) { $parent=[string]$registeredRoots[0].Path.TrimEnd('\') }
        if ($installed -and $Storage -and $Storage.Enabled) {
            $expected=Get-WhinsetPackageLocation -Key $key -Storage $Storage
            if ($expected -and $_.Path.StartsWith($expected.TrimEnd('\')+'\',[StringComparison]::OrdinalIgnoreCase)) { $parent=$expected }
        }
        $parent
    } | Select-Object -Unique)
    $nativeRegistered = ($installed -and $Storage -and $Storage.Enabled -and $Storage.Layout -eq 'SplitRoots' -and -not (Get-WhinsetPackageLocation -Key $key -Storage $Storage))
    if ($installDirs.Count -gt 1 -and -not $nativeRegistered) {
        $result.Status='Conflict'
        $result.Detail='Multiple installation locations found; existing copies were kept.'
    } elseif ($installed) {
        $result.Status='Installed';$result.Origin='WinGet';$result.Reusable=$true
        $result.VersionVerified=[bool](Get-WhinsetDiscoveryProperty $Probe VersionVerified $false)
        if ($identityCandidates.Count -and $installDirs.Count -eq 1) { $result.Path=$identityCandidates[0].Path;$result.Version=$identityCandidates[0].Version }
        $result.Detail='Exact WinGet registration observed; existing application is preserved.'
        if ($nativeRegistered -and $installDirs.Count -gt 1) { $result.Detail='Exact WinGet registration observed; multiple local copies were preserved and the active installation path remains unconfirmed.' }
        if ($versionPolicy -eq 'pinned' -and -not $result.VersionVerified) { $result.Status='Conflict';$result.Reusable=$false;$result.Detail='The exact requested version could not be verified.' }
    } elseif ($all.Count -gt $identityCandidates.Count -and $all.Count -gt 0) {
        $result.Detail='An executable name matched but its identity could not be established; no duplicate was installed.'
    } elseif ($identityCandidates.Count -gt 0) {
        $result.Path=$identityCandidates[0].Path;$result.Version=$identityCandidates[0].Version;$result.Origin=$identityCandidates[0].Origin
        if ($versionPolicy -ne 'pinned') {
            $result.Status='Installed';$result.Reusable=$true
            $result.Detail='Matching local application preserved at its existing location.'
        } else { $result.Detail='Existing executable found, but its exact requested version is not established.' }
    } elseif ($probeError -or $candidateScanIncomplete -or -not $inventoryKnown) {
        $result.Detail='Installed-software information could not be read completely. This item was left unchanged.'
    } else { $result.Status='Missing';$result.Detail='Exact package inventory and bounded local discovery found no existing copy.' }
    $result.DirectoryCompliance=Get-WhinsetDiscoveryCompliance -Key $key -Path $result.Path -Storage $Storage
    return [pscustomobject]$result
}

function Get-WhinsetExistingTools {
    param([Parameter(Mandatory)]$Storage)
    foreach ($key in @('ClashVerge','Geek')) {
        $package=[pscustomobject]@{Key=$key;VersionPolicy='latest'}
        Get-WhinsetPackageDiscovery -Package $package -Storage $Storage
    }
}

function Get-WhinsetPackageCapabilities {
    param([Parameter(Mandatory)][string]$Key,[AllowNull()]$Storage=$null)
    $location=if($Storage){Get-WhinsetPackageLocation -Key $Key -Storage $Storage}else{''}
    $managed= $Key -in @('uv','fnm','Miniforge','Rustup','Go')
    return [pscustomobject][ordered]@{
        Key=$Key;InstallLocation=if($location){'InstallerLocationWithPostcheck'}else{'SystemManagedOrUnverified'}
        Target=$location;ApplicationData=if($managed){'SelectedRuntimeVariables'}else{'VendorManagedUnverified'}
        Cache=if($managed){'SelectedRuntimeVariables'}else{'VendorManagedUnverified'}
        Discovery=if(Get-WhinsetDiscoveryRule $Key){'ExactWinGetAndReadOnlyExecutableMetadata'}else{'ExactWinGetOnly'}
        Verification='Exact package registration plus actual location when a location was requested'
        UpdateResponsibility=if($Key -in @('ClashVerge','Bitwarden')){'NativeUpdater; recheck location afterwards'}else{'Explicit vendor/package-manager update; recheck location afterwards'}
    }
}

function New-WhinsetDiscoveryRecovery {
    param([Parameter(Mandatory)]$Discovery,[switch]$ManagedInstallation)
    return [pscustomobject][ordered]@{Discovery=$Discovery;ActualPath=[string]$Discovery.Path;DirectoryCompliance=[string]$Discovery.DirectoryCompliance;Management=$(if($ManagedInstallation){'WhinsetInstalled'}else{'ExternalReadOnly'})}
}

function Get-WhinsetDriverArchiveIndex {
    param([string]$Path='D:\driver',[ValidateRange(1,4096)][int]$MaxFiles=512)
    $result=[ordered]@{Path=$Path;Status='Unknown';Files=@();Errors=@();Note='Read-only archive index. EXE installers do not prove WinPE has a loadable network/INF driver. No installer was started or deleted.'}
    if (-not (Test-WhinsetDiscoveryPath $Path)) { $result.Errors+='Driver archive path is unavailable, invalid or redirected.';return [pscustomobject]$result }
    if (-not (Test-Path -LiteralPath $Path -PathType Container)) { $result.Status='Missing';return [pscustomobject]$result }
    $queue=New-Object 'Collections.Generic.Queue[object]'
    $queue.Enqueue([pscustomobject]@{Path=$Path;Depth=0})
    $entries=0
    while ($queue.Count) {
        $node=$queue.Dequeue()
        try {
            foreach ($item in @(Get-ChildItem -LiteralPath $node.Path -Force -ErrorAction Stop)) {
                $entries++
                if ($entries -gt ($MaxFiles*4) -or $result.Files.Count -ge $MaxFiles) { $result.Errors+='Index limit reached; no further files examined.';$queue.Clear();break }
                if ($item.Attributes -band [IO.FileAttributes]::ReparsePoint) { $result.Errors+='A redirected archive entry was skipped.';continue }
                if ($item.PSIsContainer) { if ($node.Depth -lt 3) { $queue.Enqueue([pscustomobject]@{Path=$item.FullName;Depth=($node.Depth+1)}) };continue }
                if ($item.Extension -notin @('.exe','.msi','.inf','.cab','.zip','.7z')) { continue }
                $version=''
                if ($item.Extension -eq '.exe') { try { $version=[string]$item.VersionInfo.ProductVersion } catch {} }
                $result.Files += [pscustomobject]@{Name=$item.Name;Path=$item.FullName;Extension=$item.Extension;Bytes=[long]$item.Length;ProductVersion=$version}
            }
        } catch { $result.Errors+='An archive directory could not be read.' }
    }
    $result.Status=if($result.Errors.Count){'Partial'}else{'Observed'}
    return [pscustomobject]$result
}

function Get-WhinsetUserFolderMap {
    param([string]$ExpectedRoot='D:\user')
    $result=[ordered]@{Status='Unknown';ExpectedRoot=$ExpectedRoot;Folders=@();Errors=@()}
    if ([Environment]::OSVersion.Platform -ne 'Win32NT') { $result.Errors+='Native current-user shell-folder registry is unavailable.';return [pscustomobject]$result }
    try {
        $record=Get-ItemProperty -LiteralPath 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\User Shell Folders' -ErrorAction Stop
        $names=[ordered]@{Desktop='Desktop';Documents='Personal';Downloads='{374DE290-123F-4565-9164-39C4925E467B}';Pictures='My Pictures';Music='My Music';Videos='My Video'}
        foreach ($name in $names.Keys) {
            $value=[string](Get-WhinsetDiscoveryProperty $record $names[$name])
            if ($value) { $value=[Environment]::ExpandEnvironmentVariables($value) }
            $matches=$value -and ($value -ieq $ExpectedRoot -or $value.StartsWith($ExpectedRoot.TrimEnd('\')+'\',[StringComparison]::OrdinalIgnoreCase))
            $result.Folders += [pscustomobject]@{Name=$name;Path=$value;UnderExpectedRoot=[bool]$matches}
        }
        $result.Status='Observed'
    } catch { $result.Errors+='Current-user shell-folder registry could not be read.' }
    return [pscustomobject]$result
}
