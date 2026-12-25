$script:WhinsetValidatedStorageVolumes = @{}

function Get-WhinsetStorageValue {
    param([AllowNull()]$Object, [Parameter(Mandatory)][string]$Name, [AllowNull()]$Default = $null)
    if ($null -eq $Object) { return ,$Default }
    if ($Object -is [Collections.IDictionary]) { if ($Object.Contains($Name)) { return ,$Object[$Name] }; return ,$Default }
    if ($Object.PSObject.Properties[$Name]) { return ,$Object.$Name }
    return ,$Default
}

function Assert-WhinsetStorageFields {
    param([Parameter(Mandatory)]$Object, [Parameter(Mandatory)][string[]]$Allowed, [Parameter(Mandatory)][string]$Context)
    if ($Object -is [Collections.IDictionary]) { $names = @($Object.Keys) }
    elseif ($Object -is [pscustomobject]) { $names = @($Object.PSObject.Properties.Name) }
    else { throw "$Context must be an object." }
    foreach ($name in $names) { if ($name -cnotin $Allowed) { throw "Unknown $Context field: $name" } }
}

function Resolve-WhinsetDataRoot {
    param([AllowEmptyString()][string]$DataRoot = '')
    if ([string]::IsNullOrWhiteSpace($DataRoot)) { return '' }
    if ($DataRoot -cne $DataRoot.Trim()) { throw 'Storage paths must not have leading or trailing whitespace.' }
    $value = $DataRoot.Trim().Replace('/','\').TrimEnd('\')
    if ($value -notmatch '^[A-Za-z]:\\[^\\]') { throw 'DataRoot/storage paths must be absolute local directories, for example D:\apps. Drive roots and network paths are unsupported.' }
    $drive = $value.Substring(0,2).ToUpperInvariant()
    if ($drive -eq 'C:' -or ($env:SystemDrive -and $drive -ieq $env:SystemDrive)) { throw 'Storage must not be on C: or the Windows system drive. There is no fallback to C:.' }
    foreach ($part in @($value.Substring(3) -split '\\')) {
        if (-not $part -or $part -in @('.','..') -or $part -match '[<>:"|?*\x00-\x1f]' -or $part -match '[. ]$' -or $part -match '^(?i:CON|PRN|AUX|NUL|COM[1-9]|LPT[1-9])(?:\.|$)') { throw "Unsupported storage path component: $part" }
    }
    return $drive + $value.Substring(2)
}

function Test-WhinsetStorageContains {
    param([Parameter(Mandatory)][string]$Path, [Parameter(Mandatory)][string]$Root, [switch]$AllowEqual)
    if ($AllowEqual -and $Path -ieq $Root) { return $true }
    return $Path.StartsWith($Root.TrimEnd('\') + '\',[StringComparison]::OrdinalIgnoreCase)
}

function Get-WhinsetStorageParent {
    param([Parameter(Mandatory)][string]$Path)
    $value=$Path.TrimEnd('\')
    if ($value.Length -le 2) { return '' }
    $separator=$value.LastIndexOf('\')
    if ($separator -lt 0) { return '' }
    if ($separator -eq 2) { return $value.Substring(0,3) }
    return $value.Substring(0,$separator)
}

function Get-WhinsetStorageLayout {
    param([AllowEmptyString()][string]$DataRoot = '', [AllowNull()]$Storage = $null)
    $root = Resolve-WhinsetDataRoot -DataRoot $DataRoot
    $roles = @('Apps','Runtime','Tools','Data','Cache','Temp','Projects','State','Artifacts','Cli')
    $roots = [ordered]@{}
    $policy = [ordered]@{ SystemInstallExceptions=@(); ProtectedPaths=@(); UvLinkMode='auto' }
    $bindings = @()
    $layoutName = 'Disabled'
    if ($null -eq $Storage) {
        if ($root) {
            $layoutName = 'LegacyDataRoot'
            $roots = [ordered]@{ Apps="$root\Programs"; Runtime="$root\Runtime"; Tools="$root\Tools"; Data="$root\Data"; Cache="$root\Cache"; Temp="$root\Temp"; Projects="$root\Projects"; State="$root\State"; Artifacts="$root\Cache\whinset\artifacts"; Cli="$root\Whinset" }
        }
    } else {
        Assert-WhinsetStorageFields -Object $Storage -Allowed @('SchemaVersion','Layout','LegacyDataRoot','Roots','Policy','Bindings') -Context 'Storage'
        $schema = Get-WhinsetStorageValue $Storage 'SchemaVersion' 1
        if ($schema -isnot [int] -and $schema -isnot [long]) { throw 'Storage.SchemaVersion must be integer 1.' }
        if ([int]$schema -ne 1) { throw 'Unsupported Storage.SchemaVersion.' }
        $layoutName = [string](Get-WhinsetStorageValue $Storage 'Layout' 'SplitRoots')
        if ($layoutName -cnotin @('SplitRoots','LegacyDataRoot')) { throw 'Storage.Layout must be SplitRoots or LegacyDataRoot.' }
        $legacy = [string](Get-WhinsetStorageValue $Storage 'LegacyDataRoot' '')
        if ($layoutName -eq 'LegacyDataRoot') {
            if (-not $legacy) { $legacy = $root }
            $legacy = Resolve-WhinsetDataRoot $legacy
            if (-not $legacy -or ($root -and $legacy -ine $root)) { throw 'Conflicting or missing legacy DataRoot.' }
            $root = $legacy
        } elseif ($root -or $legacy) { throw 'Specify Storage or DataRoot, not a conflicting combination.' }
        $providedRoots = Get-WhinsetStorageValue $Storage 'Roots'
        if ($null -eq $providedRoots) { throw 'Storage.Roots is required.' }
        Assert-WhinsetStorageFields -Object $providedRoots -Allowed $roles -Context 'Storage.Roots'
        foreach ($role in $roles) {
            $value = Get-WhinsetStorageValue $providedRoots $role
            if ($value -isnot [string] -or [string]::IsNullOrWhiteSpace($value)) { throw "Storage.Roots.$role must be a nonempty path." }
            $roots[$role] = Resolve-WhinsetDataRoot $value
        }
        if ($layoutName -eq 'LegacyDataRoot') {
            $legacyLayout = Get-WhinsetStorageLayout -DataRoot $root
            foreach ($role in $roles) { if ($roots[$role] -ine $legacyLayout.Roots.$role) { throw 'LegacyDataRoot paths must preserve the original layout. Use SplitRoots for independent paths.' } }
        }
        $providedPolicy = Get-WhinsetStorageValue $Storage 'Policy'
        if ($null -ne $providedPolicy) {
            Assert-WhinsetStorageFields -Object $providedPolicy -Allowed @('SystemInstallExceptions','ProtectedPaths','UvLinkMode') -Context 'Storage.Policy'
            $exceptions = Get-WhinsetStorageValue $providedPolicy 'SystemInstallExceptions' @()
            if ($null -eq $exceptions -or $exceptions -is [string] -or $exceptions -isnot [Collections.IEnumerable]) { throw 'SystemInstallExceptions must be an array of exact package keys.' }
            foreach ($exception in @($exceptions)) { if ($exception -isnot [string] -or $exception -cnotmatch '^[A-Za-z][A-Za-z0-9]*$') { throw 'SystemInstallExceptions must contain exact package keys, not paths, wildcards or a global flag.' } }
            $policy.SystemInstallExceptions = @($exceptions | Sort-Object -Unique)
            $protected = Get-WhinsetStorageValue $providedPolicy 'ProtectedPaths' @()
            if ($null -eq $protected -or $protected -is [string] -or $protected -isnot [Collections.IEnumerable]) { throw 'ProtectedPaths must be an array.' }
            $protectedPaths = @()
            foreach ($path in @($protected)) { if ($path -isnot [string]) { throw 'ProtectedPaths entries must be paths.' }; $protectedPaths += Resolve-WhinsetDataRoot $path }
            $policy.ProtectedPaths = @($protectedPaths | Sort-Object -Unique)
            $policy.UvLinkMode = [string](Get-WhinsetStorageValue $providedPolicy 'UvLinkMode' 'auto')
            if ($policy.UvLinkMode -cnotin @('auto','copy')) { throw 'UvLinkMode must be auto or copy; hardlink cannot be forced across volumes.' }
        }
        $providedBindings = Get-WhinsetStorageValue $Storage 'Bindings' @()
        if ($null -eq $providedBindings -or $providedBindings -is [string] -or $providedBindings -isnot [Collections.IEnumerable]) { throw 'Storage.Bindings must be an array.' }
        $seenBindings = @{}
        foreach ($binding in @($providedBindings)) {
            Assert-WhinsetStorageFields -Object $binding -Allowed @('DriveLetter','VolumeUniqueId','DiskUniqueId','PartitionGuid','PartitionOffset','FileSystem','BusType') -Context 'Storage.Bindings'
            $letter = [string](Get-WhinsetStorageValue $binding 'DriveLetter' '')
            $volumeId = [string](Get-WhinsetStorageValue $binding 'VolumeUniqueId' '')
            if ($letter -notmatch '^[A-Za-z]$' -or [string]::IsNullOrWhiteSpace($volumeId)) { throw 'Each volume binding requires DriveLetter and VolumeUniqueId.' }
            $letter = $letter.ToUpperInvariant()
            if ($seenBindings.ContainsKey($letter)) { throw "Duplicate volume binding: $letter" }
            $seenBindings[$letter] = $true
            $bindings += [pscustomobject][ordered]@{ DriveLetter=$letter; VolumeUniqueId=$volumeId; DiskUniqueId=[string](Get-WhinsetStorageValue $binding 'DiskUniqueId' ''); PartitionGuid=[string](Get-WhinsetStorageValue $binding 'PartitionGuid' ''); PartitionOffset=[string](Get-WhinsetStorageValue $binding 'PartitionOffset' ''); FileSystem=[string](Get-WhinsetStorageValue $binding 'FileSystem' 'NTFS'); BusType=[string](Get-WhinsetStorageValue $binding 'BusType' '') }
        }
        $bindings = @($bindings | Sort-Object DriveLetter)
    }
    if ($layoutName -ne 'Disabled') {
        # Only these intentional parent/child relationships are allowed. Shared
        # containers are never considered recursive ownership or cleanup grants.
        $allowedParents = @{ Apps=@('Runtime','Tools','Cli'); Data=@('State','Artifacts'); Cache=@('Artifacts') }
        for ($i=0; $i -lt $roles.Count; $i++) {
            for ($j=$i+1; $j -lt $roles.Count; $j++) {
                $a=$roles[$i]; $b=$roles[$j]
                if ($roots[$a] -ieq $roots[$b]) { throw "Storage roles $a and $b cannot share the same directory." }
                foreach ($pair in @(@($a,$b),@($b,$a))) {
                    if (Test-WhinsetStorageContains -Path $roots[$pair[1]] -Root $roots[$pair[0]]) {
                        if (-not $allowedParents.ContainsKey($pair[0]) -or $pair[1] -notin $allowedParents[$pair[0]]) { throw "Storage role $($pair[1]) may not be nested inside $($pair[0])." }
                    }
                }
            }
        }
        foreach ($protectedPath in @($policy.ProtectedPaths)) {
            foreach ($role in $roles) {
                if ((Test-WhinsetStorageContains -Path $roots[$role] -Root $protectedPath -AllowEqual) -or (Test-WhinsetStorageContains -Path $protectedPath -Root $roots[$role] -AllowEqual)) { throw "Storage role $role overlaps protected user content: $protectedPath" }
            }
        }
    }
    $result = [ordered]@{ Enabled=($layoutName -ne 'Disabled'); Layout=$layoutName; Root=$root; Roots=[pscustomobject]$roots; Policy=[pscustomobject]$policy; Bindings=@($bindings) }
    foreach ($role in $roles) { $result[$role] = $(if ($roots.Contains($role)) { $roots[$role] } else { '' }) }
    $result['Programs'] = $result.Apps
    return [pscustomobject]$result
}

function ConvertTo-WhinsetStorageRequest {
    param([Parameter(Mandatory)]$Storage)
    $layout = $Storage
    if (-not $layout.PSObject.Properties['Enabled']) { $layout = Get-WhinsetStorageLayout -Storage $Storage }
    if (-not $layout.Enabled) { return $null }
    return [pscustomobject][ordered]@{ SchemaVersion=1; Layout=$layout.Layout; LegacyDataRoot=$layout.Root; Roots=$layout.Roots; Policy=$layout.Policy; Bindings=@($layout.Bindings) }
}

function Get-WhinsetPlanStorage {
    param([Parameter(Mandatory)]$Plan)
    $request = Get-WhinsetStorageValue $Plan 'Request'
    return (Get-WhinsetStorageLayout -DataRoot ([string](Get-WhinsetStorageValue $request 'DataRoot' '')) -Storage (Get-WhinsetStorageValue $request 'Storage'))
}

function Get-WhinsetDevelopmentStorageContext {
    param([string]$DataRoot='', [string]$ConfigPath='')
    $chosenStorage=$null; $packages=@('Notepad3','SevenZip','Git','GitHubCLI','fnm','uv'); $source='explicit DataRoot'; $hasExplicitSelection=$false
    if (-not $ConfigPath -and -not $DataRoot -and $env:WHINSET_STORAGE_CONFIG) { $ConfigPath=[string]$env:WHINSET_STORAGE_CONFIG }
    if ($ConfigPath) {
        if ($ConfigPath -match '(?i)(?:^|[\\/])storage\.json$') {
            $parent=if ($ConfigPath -match '^[A-Za-z]:\\') { Get-WhinsetStorageParent -Path $ConfigPath } else { Split-Path $ConfigPath -Parent }
            $currentPath=if ($ConfigPath -match '^[A-Za-z]:\\') { $parent + '\settings.json' } else { Join-Path $parent 'settings.json' }
            if (Test-Path -LiteralPath $currentPath -PathType Leaf) { $ConfigPath=$currentPath }
        }
        if (-not (Test-Path -LiteralPath $ConfigPath -PathType Leaf)) { throw "Storage configuration is unavailable: $ConfigPath. No fallback to C: or another drive is permitted." }
        $settings=Read-WhinsetJsonFile -Path $ConfigPath
        if ($null -ne (Get-WhinsetStorageValue $settings 'Storage') -and $null -ne (Get-WhinsetStorageValue $settings 'Selection')) { $settings=ConvertTo-WhinsetGenesisSettings -Value $settings }
        $source=$ConfigPath
        if ($null -ne (Get-WhinsetStorageValue $settings 'Roots')) { $chosenStorage=$settings }
        else {
            $chosenStorage=Get-WhinsetStorageValue $settings 'Storage'
            if (-not $DataRoot) { $DataRoot=[string](Get-WhinsetStorageValue $settings 'DataRoot' '') }
            $selection=Get-WhinsetStorageValue $settings 'Selection' $settings
            $configuredPackages=Get-WhinsetStorageValue $selection 'Packages'
            if ($null -ne $configuredPackages) { $packages=@($configuredPackages); $hasExplicitSelection=$true }
        }
    } elseif (-not $DataRoot) {
        if ($env:WHINSET_DATA_ROOT) { $DataRoot=[string]$env:WHINSET_DATA_ROOT; $source='legacy environment' }
        else {
            $settings=Resolve-WhinsetDesktopSettings
            $chosenStorage=$settings.Storage
            $packages=@($settings.Selection.Packages)
            $hasExplicitSelection=$true
            $source='saved desktop settings'
        }
    }
    $layout=Get-WhinsetStorageLayout -DataRoot $DataRoot -Storage $chosenStorage
    if (-not $layout.Enabled) { throw 'Finish the Whinset storage setup first, or pass -ConfigPath / -DataRoot explicitly.' }
    if ($layout.Layout -eq 'SplitRoots' -and -not $hasExplicitSelection) {
        $currentPath=$layout.State + '\settings.json'
        $selectionPath=$layout.State + '\development.json'
        if (Test-Path -LiteralPath $currentPath -PathType Leaf) {
            $saved=ConvertTo-WhinsetGenesisSettings -Value (Read-WhinsetJsonFile -Path $currentPath)
            $layout=Get-WhinsetStorageLayout -Storage $saved.Storage
            $packages=@($saved.Selection.Packages)
            $source=$currentPath
        } elseif (Test-Path -LiteralPath $selectionPath -PathType Leaf) {
            $savedSelection=Read-WhinsetJsonFile -Path $selectionPath
            if ([int](Get-WhinsetStorageValue $savedSelection 'SchemaVersion' 0) -ne 1) { throw 'Unsupported saved development selection.' }
            $configuredPackages=Get-WhinsetStorageValue $savedSelection 'Packages' $packages
            $packages=@($configuredPackages)
        }
    }
    # WUTNet remains in the saved user selection, but it is a separate deployed
    # script and must never be passed to the development shell's WinGet catalog.
    $packages=@($packages | Where-Object { $_ -ne 'WUTNet' })
    return [pscustomobject]@{ Source=$source; Storage=$layout; Plan=[pscustomobject]@{ Request=[pscustomobject]@{ DataRoot=$layout.Root; Storage=(ConvertTo-WhinsetStorageRequest -Storage $layout); Packages=@($packages) } } }
}

function Get-WhinsetStorageVolume {
    param([Parameter(Mandatory)][string]$DriveLetter)
    if ($env:OS -ne 'Windows_NT') { throw 'Storage validation requires Windows; no installation was started.' }
    $letter = $DriveLetter.ToUpperInvariant()
    $volumes = @(Get-Volume -DriveLetter $letter -ErrorAction Stop | Where-Object { $_.DriveLetter -eq $letter })
    $partitions = @(Get-Partition -DriveLetter $letter -ErrorAction Stop | Where-Object { $_.DriveLetter -eq $letter })
    if ($volumes.Count -ne 1 -or $partitions.Count -ne 1 -or $volumes[0].DriveType -ne 'Fixed' -or $volumes[0].FileSystem -ne 'NTFS') { throw "Use a real fixed NTFS volume for ${letter}:; SUBST, removable, network and mounted redirection are unsupported." }
    $volume=$volumes[0]; $partition=$partitions[0]
    $disk=Get-Disk -Number $partition.DiskNumber -ErrorAction Stop
    $bus=[string]$disk.BusType
    if ($bus -notin @('ATA','SATA','NVMe','RAID','SAS','SCSI','Virtual','File Backed Virtual','FileBackedVirtual','Storage Spaces','Spaces')) { throw "Storage ${letter}: uses unsupported or removable bus '$bus'. E: rescue sources are separate from runtime storage." }
    $systemLetter='C'; if ($env:SystemDrive) { $systemLetter=$env:SystemDrive.Substring(0,1) }
    foreach ($system in @('C',$systemLetter) | Select-Object -Unique) {
        $systemVolume=Get-Volume -DriveLetter $system -ErrorAction SilentlyContinue
        if ($systemVolume -and [string]$systemVolume.UniqueId -eq [string]$volume.UniqueId) { throw 'Storage resolves to the Windows/C: volume. No fallback is permitted.' }
    }
    if ([string]::IsNullOrWhiteSpace([string]$volume.UniqueId) -or [string]::IsNullOrWhiteSpace([string]$disk.UniqueId)) { throw 'Windows did not provide a stable volume/disk identity.' }
    return [pscustomobject][ordered]@{ DriveLetter=$letter; VolumeUniqueId=[string]$volume.UniqueId; DiskUniqueId=[string]$disk.UniqueId; PartitionGuid=[string](Get-WhinsetStorageValue $partition 'Guid' ''); PartitionOffset=[string]$partition.Offset; FileSystem='NTFS'; BusType=$bus }
}

function Get-WhinsetStorageBindings {
    param([Parameter(Mandatory)]$Storage)
    if (-not $Storage.Enabled) { return @() }
    $letters = @($Storage.Roots.PSObject.Properties | ForEach-Object { ([string]$_.Value).Substring(0,1) } | Sort-Object -Unique)
    foreach ($letter in $letters) { Get-WhinsetStorageVolume -DriveLetter $letter }
}

function Assert-WhinsetStorageBindings {
    param([Parameter(Mandatory)]$Storage)
    $script:WhinsetValidatedStorageVolumes = @{}
    if (-not $Storage.Enabled) { return }
    $letters = @($Storage.Roots.PSObject.Properties | ForEach-Object { ([string]$_.Value).Substring(0,1) } | Sort-Object -Unique)
    if ($Storage.Layout -eq 'SplitRoots' -and @($Storage.Bindings).Count -ne $letters.Count) { throw 'Storage volume bindings are missing. Generate a fresh plan on the target Windows machine before applying it; no fallback to C:.' }
    foreach ($letter in $letters) {
        $actual=Get-WhinsetStorageVolume -DriveLetter $letter
        $bound=@($Storage.Bindings | Where-Object DriveLetter -eq $letter)
        if ($bound.Count -gt 1 -or ($Storage.Layout -eq 'SplitRoots' -and $bound.Count -ne 1)) { throw "Storage has no unique binding for ${letter}:; generate a fresh plan." }
        if ($bound.Count -eq 1) {
            foreach ($field in @('VolumeUniqueId','DiskUniqueId','PartitionGuid','PartitionOffset','FileSystem','BusType')) {
                $expected=[string](Get-WhinsetStorageValue $bound[0] $field '')
                if ($expected -and $expected -ine [string](Get-WhinsetStorageValue $actual $field '')) { throw "Storage volume identity changed at ${letter}: ($field). No drive-letter substitution or C: fallback is allowed; generate a fresh plan." }
            }
        }
        $script:WhinsetValidatedStorageVolumes[$letter]=$actual
    }
}

function Assert-WhinsetStoragePath {
    param([Parameter(Mandatory)][string]$Path, [switch]$RequireExisting)
    $normalized=Resolve-WhinsetDataRoot -DataRoot $Path
    if (-not $normalized) { throw 'Storage path must not be empty.' }
    if ($env:OS -ne 'Windows_NT') { throw 'Storage validation requires Windows; no installation was started.' }
    $letter=$normalized.Substring(0,1)
    if (-not $script:WhinsetValidatedStorageVolumes.ContainsKey($letter)) { $script:WhinsetValidatedStorageVolumes[$letter]=Get-WhinsetStorageVolume -DriveLetter $letter }
    else {
        # A hot-swapped or re-formatted volume must not keep passing on the stale
        # in-process cache; re-read the live volume identity before trusting it.
        $cached=$script:WhinsetValidatedStorageVolumes[$letter]
        $live=@()
        try { $live=@(Get-Volume -DriveLetter $letter -ErrorAction Stop | Where-Object { $_.DriveLetter -eq $letter }) } catch { $live=@() }
        if ($live.Count -ne 1 -or [string]$live[0].UniqueId -cne [string](Get-WhinsetStorageValue $cached 'VolumeUniqueId' '')) {
            $fresh=Get-WhinsetStorageVolume -DriveLetter $letter
            if ([string]$fresh.VolumeUniqueId -cne [string](Get-WhinsetStorageValue $cached 'VolumeUniqueId' '')) { throw "Storage volume identity changed at ${letter}: since the last validation. No drive-letter substitution or C: fallback is allowed; generate a fresh plan." }
            $script:WhinsetValidatedStorageVolumes[$letter]=$fresh
        }
    }
    $cursor=$normalized
    while ($cursor) {
        if (Test-Path -LiteralPath $cursor) {
            $item=Get-Item -LiteralPath $cursor -Force -ErrorAction Stop
            if ($item.Attributes -band [IO.FileAttributes]::ReparsePoint) { throw "Storage redirects through a junction or symbolic link: $cursor" }
            if (-not $item.PSIsContainer) { throw "Storage path is not a directory: $cursor" }
        }
        $cursor=Get-WhinsetStorageParent $cursor
    }
    if ($RequireExisting -and -not (Test-Path -LiteralPath $normalized -PathType Container)) { throw "Storage directory is unavailable: $normalized. No fallback to C:." }
    return $normalized
}

function Get-WhinsetManagedBoundary {
    param([Parameter(Mandatory)][string]$Path, [Parameter(Mandatory)]$Storage, [Parameter(Mandatory)][string]$Role)
    if ($Role -notin @('Apps','Runtime','Tools','Data','Cache','Temp','Projects','State','Artifacts','Cli')) { throw "Unknown storage role: $Role" }
    $pathValue=Resolve-WhinsetDataRoot $Path; $roleRoot=[string]$Storage.$Role
    if (-not (Test-WhinsetStorageContains -Path $pathValue -Root $roleRoot -AllowEqual)) { throw "Managed path is outside storage role ${Role}: $pathValue" }
    foreach ($protected in @($Storage.Policy.ProtectedPaths)) { if (Test-WhinsetStorageContains -Path $pathValue -Root $protected -AllowEqual) { throw "Managed path targets protected user content: $pathValue" } }
    foreach ($other in @('Apps','Runtime','Tools','Data','Cache','Temp','Projects','State','Artifacts','Cli')) {
        if ($other -eq $Role) { continue }
        $otherRoot=[string]$Storage.$other
        if ((Test-WhinsetStorageContains -Path $otherRoot -Root $roleRoot) -and (Test-WhinsetStorageContains -Path $pathValue -Root $otherRoot -AllowEqual)) { throw "Task for $Role cannot enter the nested $other role." }
    }
    if ($Storage.Layout -eq 'LegacyDataRoot') { return $Storage.Root }
    if ($Role -in @('State','Temp','Cli','Artifacts')) { return $roleRoot }
    if ($pathValue -ieq $roleRoot) { throw "The shared $Role container is not an owned task directory." }
    $relative=$pathValue.Substring($roleRoot.Length+1)
    $boundary=$roleRoot + '\' + ($relative -split '\\')[0]
    foreach ($other in @('Apps','Runtime','Tools','Data','Cache','Temp','Projects','State','Artifacts','Cli')) {
        if ($other -eq $Role) { continue }
        if (Test-WhinsetStorageContains -Path ([string]$Storage.$other) -Root $boundary -AllowEqual) { throw "The owned $Role task directory would contain the $other role." }
    }
    return $boundary
}

function Assert-WhinsetManagedDirectory {
    param([Parameter(Mandatory)][string]$Path, [string]$Root='', [AllowNull()]$Storage=$null, [string]$Role='')
    $normalized=Resolve-WhinsetDataRoot $Path
    if ($null -ne $Storage) { [void](Get-WhinsetManagedBoundary -Path $normalized -Storage $Storage -Role $Role) }
    else {
        $boundary=Resolve-WhinsetDataRoot $Root
        if (-not $boundary -or -not (Test-WhinsetStorageContains -Path $normalized -Root $boundary -AllowEqual)) { throw 'Managed storage path is outside DataRoot.' }
    }
    # Scope and real paths matter; ordinary inherited folder permissions do not
    # require rewriting, ownership changes or manual acknowledgement.
    [void](Assert-WhinsetStoragePath -Path $normalized)
}

function Initialize-WhinsetOwnedStorageDirectory {
    param([Parameter(Mandatory)][string]$Path, [Parameter(Mandatory)]$Storage, [Parameter(Mandatory)][string]$Role)
    Assert-WhinsetManagedDirectory -Path $Path -Storage $Storage -Role $Role
    if (-not (Test-Path -LiteralPath $Path)) { New-Item -ItemType Directory -Path $Path -Force -ErrorAction Stop | Out-Null }
    [void](Assert-WhinsetStoragePath -Path $Path -RequireExisting)
}

function Get-WhinsetStorageEnvironment {
    param([Parameter(Mandatory)]$Plan, [string]$PackageKey='')
    $layout=Get-WhinsetPlanStorage -Plan $Plan
    $values=[ordered]@{}
    if (-not $layout.Enabled) { return $values }
    $values['WHINSET_DATA_ROOT']=$layout.Root
    $values['WHINSET_STATE_ROOT']=$layout.State
    $values['WHINSET_INSTALL_ROOT']=$layout.Cli
    $values['WHINSET_STORAGE_CONFIG']=$(if ($layout.Layout -eq 'SplitRoots') { $layout.State + '\settings.json' } else { '' })
    $keys=if ($PackageKey) { @($PackageKey) } else { @($Plan.Request.Packages) }
    if ('uv' -in $keys -or 'Miniforge' -in $keys) { $values['PIP_CACHE_DIR']=$layout.Cache + '\pip' }
    if ('uv' -in $keys) {
        $values['UV_CACHE_DIR']=$layout.Cache + '\uv'; $values['UV_PYTHON_CACHE_DIR']=$layout.Cache + '\uv-python'
        $values['UV_PYTHON_INSTALL_DIR']=$layout.Runtime + '\Python'; $values['UV_PYTHON_BIN_DIR']=$layout.Tools + '\python-bin'
        $values['UV_TOOL_DIR']=$layout.Tools + '\uv'; $values['UV_TOOL_BIN_DIR']=$layout.Tools + '\uv-bin'
        # uv already prefers managed Python by default. Setting the deprecated
        # preference environment option also conflicts with its managed flags.
        $linkDrives=@($layout.Cache,$layout.Runtime,$layout.Tools,$layout.Projects | ForEach-Object { $_.Substring(0,1) } | Sort-Object -Unique)
        $values['UV_LINK_MODE']=$(if ($layout.Policy.UvLinkMode -eq 'copy' -or $linkDrives.Count -ne 1) { 'copy' } else { 'hardlink' })
    }
    if ('fnm' -in $keys) { $values['FNM_DIR']=$layout.Runtime + '\Node'; $values['NPM_CONFIG_CACHE']=$layout.Cache + '\npm'; $values['COREPACK_HOME']=$layout.Cache + '\corepack'; $values['PNPM_HOME']=$layout.Tools + '\pnpm' }
    if ('Miniforge' -in $keys) { $values['CONDA_ENVS_PATH']=$layout.Runtime + '\conda-envs'; $values['CONDA_PKGS_DIRS']=$layout.Cache + '\conda-pkgs' }
    if ('Go' -in $keys) { $values['GOPATH']=$layout.Tools + '\go'; $values['GOMODCACHE']=$layout.Cache + '\go-mod'; $values['GOCACHE']=$layout.Cache + '\go-build' }
    if ('Rustup' -in $keys) { $values['CARGO_HOME']=$layout.Tools + '\cargo'; $values['RUSTUP_HOME']=$layout.Runtime + '\Rust' }
    return $values
}

function Test-WhinsetLegacyUvPreference {
    param([Parameter(Mandatory)]$Storage, [Parameter(Mandatory)]$Values)
    if (-not $Storage.Enabled -or [string]$Values['UV_PYTHON_PREFERENCE'] -cne 'managed') { return $false }
    # Recognize only the value and path markers written by older Whinset.
    # Explicit user choices such as only-system are never removed.
    $expected=[ordered]@{
        WHINSET_STATE_ROOT=$Storage.State
        UV_PYTHON_INSTALL_DIR=$Storage.Runtime + '\Python'
        UV_CACHE_DIR=$Storage.Cache + '\uv'
    }
    if ($Storage.Layout -eq 'SplitRoots') {
        if ([string]$Values['WHINSET_STORAGE_CONFIG'] -notin @(($Storage.State+'\storage.json'),($Storage.State+'\settings.json'))) { return $false }
    } else { $expected['WHINSET_DATA_ROOT']=$Storage.Root }
    foreach ($entry in $expected.GetEnumerator()) {
        if ([string]$Values[$entry.Key] -ine [string]$entry.Value) { return $false }
    }
    return $true
}

function Remove-WhinsetLegacyUvPreference {
    param([Parameter(Mandatory)]$Storage, [ValidateSet('Process','User')][string]$Scope='Process')
    $values=@{}
    foreach ($name in @('UV_PYTHON_PREFERENCE','WHINSET_STATE_ROOT','WHINSET_STORAGE_CONFIG','WHINSET_DATA_ROOT','UV_PYTHON_INSTALL_DIR','UV_CACHE_DIR')) {
        $values[$name]=[Environment]::GetEnvironmentVariable($name,$Scope)
    }
    if (-not (Test-WhinsetLegacyUvPreference -Storage $Storage -Values $values)) { return $false }
    # A plain PowerShell $null can bind as an empty string on newer .NET hosts;
    # uv rejects an empty preference. Pass an actual null to remove the value.
    [Environment]::SetEnvironmentVariable('UV_PYTHON_PREFERENCE',[NullString]::Value,$Scope)
    return $true
}

function Initialize-WhinsetStorageProcess {
    param([Parameter(Mandatory)]$Plan, [string]$PackageKey='')
    $layout=Get-WhinsetPlanStorage -Plan $Plan
    if (-not $layout.Enabled) { return }
    if ($layout.Layout -eq 'LegacyDataRoot' -and @($layout.Bindings).Count -eq 0) {
        $script:WhinsetValidatedStorageVolumes=@{}
        [void](Assert-WhinsetStoragePath -Path $layout.Root -RequireExisting)
    } else { Assert-WhinsetStorageBindings -Storage $layout }
    # Only common state/temporary storage is needed before installing packages.
    # No optional application/runtime/cache/project tree is eagerly created.
    foreach ($role in @('State','Temp')) {
        Initialize-WhinsetOwnedStorageDirectory -Path ([string]$layout.$role) -Storage $layout -Role $role
    }
    if ($PackageKey -eq 'uv' -or 'uv' -in @($Plan.Request.Packages)) {
        [void](Remove-WhinsetLegacyUvPreference -Storage $layout -Scope Process)
    }
    foreach ($entry in (Get-WhinsetStorageEnvironment -Plan $Plan).GetEnumerator()) {
        [Environment]::SetEnvironmentVariable($entry.Key,[string]$entry.Value,'Process')
    }
    if ($PackageKey) {
        $directoryRoles=@{ PIP_CACHE_DIR='Cache'; UV_CACHE_DIR='Cache'; UV_PYTHON_CACHE_DIR='Cache'; UV_PYTHON_INSTALL_DIR='Runtime'; UV_PYTHON_BIN_DIR='Tools'; UV_TOOL_DIR='Tools'; UV_TOOL_BIN_DIR='Tools'; FNM_DIR='Runtime'; NPM_CONFIG_CACHE='Cache'; COREPACK_HOME='Cache'; PNPM_HOME='Tools'; CONDA_ENVS_PATH='Runtime'; CONDA_PKGS_DIRS='Cache'; GOPATH='Tools'; GOMODCACHE='Cache'; GOCACHE='Cache'; CARGO_HOME='Tools'; RUSTUP_HOME='Runtime' }
        foreach ($entry in (Get-WhinsetStorageEnvironment -Plan $Plan -PackageKey $PackageKey).GetEnumerator()) {
            if ($directoryRoles.ContainsKey($entry.Key) -and $entry.Value -match '^[A-Za-z]:\\') {
                Initialize-WhinsetOwnedStorageDirectory -Path $entry.Value -Storage $layout -Role $directoryRoles[$entry.Key]
            }
        }
    }
    $env:TMP=$layout.Temp; $env:TEMP=$layout.Temp
    if ($PackageKey -eq 'fnm') {
        $env:XDG_RUNTIME_DIR=$layout.Temp + '\fnm'
        Initialize-WhinsetOwnedStorageDirectory -Path $env:XDG_RUNTIME_DIR -Storage $layout -Role Temp
    }
}

function Prepare-WhinsetStorageForApply {
    param([Parameter(Mandatory)]$Plan, [Parameter(Mandatory)][string]$StateRoot)
    $layout=Get-WhinsetPlanStorage -Plan $Plan
    if (-not $layout.Enabled) { return $StateRoot }
    if ($layout.Layout -eq 'LegacyDataRoot' -and @($layout.Bindings).Count -eq 0) {
        $script:WhinsetValidatedStorageVolumes=@{}
        [void](Assert-WhinsetStoragePath -Path $layout.Root)
        Initialize-WhinsetPrivateRunDirectory -Path $layout.Root
    } else { Assert-WhinsetStorageBindings -Storage $layout }
    if ($StateRoot -ine $layout.State) { throw 'The run state directory must match Storage.State.' }
    Initialize-WhinsetStorageProcess -Plan $Plan
    $probe=$layout.Temp + '\whinset-write-' + [guid]::NewGuid().ToString('N') + '.tmp'
    try { [IO.File]::WriteAllText($probe,'storage probe'); Remove-Item -LiteralPath $probe -Force -ErrorAction Stop }
    catch { throw "The non-C temporary directory is not writable: $($_.Exception.Message)" }
    return $StateRoot
}

function Invoke-WhinsetStorageOperation {
    param([Parameter(Mandatory)]$Plan)
    Initialize-WhinsetStorageProcess -Plan $Plan
    $layout=Get-WhinsetPlanStorage -Plan $Plan
    $prior=[ordered]@{}
    if ($layout.Layout -eq 'SplitRoots') {
        Assert-WhinsetManagedDirectory -Path $layout.State -Storage $layout -Role State
        Save-WhinsetDesktopSettings -Plan $Plan -StorageOnly
    }
    if ('uv' -in @($Plan.Request.Packages) -and (Remove-WhinsetLegacyUvPreference -Storage $layout -Scope User)) {
        $prior['UV_PYTHON_PREFERENCE']='managed'
    }
    foreach ($entry in (Get-WhinsetStorageEnvironment -Plan $Plan).GetEnumerator()) {
        $prior[$entry.Key]=[Environment]::GetEnvironmentVariable($entry.Key,'User')
        [Environment]::SetEnvironmentVariable($entry.Key,[string]$entry.Value,'User')
        if ([string][Environment]::GetEnvironmentVariable($entry.Key,'User') -cne [string]$entry.Value) { throw "Environment setting did not persist: $($entry.Key)" }
    }
    return (New-WhinsetOperationResult -Status 'Succeeded' -Detail "Non-C storage configured using $($layout.Layout); shared roots preserved and temporary settings scoped to Whinset processes." -RecoveryData $prior)
}

function Get-WhinsetPackageLocation {
    param([Parameter(Mandatory)][string]$Key, [Parameter(Mandatory)]$Storage)
    if (-not $Storage.Enabled) { return '' }
    $deployment=Get-WhinsetPackageDeployment -Key $Key
    if (-not $deployment -or $deployment.LocationRole -eq 'Native') { return '' }
    $parent=if ($deployment.LocationRole -eq 'Tools') { $Storage.Tools } else { $Storage.Programs }
    return ($parent + '\' + $deployment.Subdirectory)
}

function Find-WhinsetManagedExecutable {
    param([Parameter(Mandatory)]$Plan, [Parameter(Mandatory)][string]$PackageKey, [Parameter(Mandatory)][string]$FileName)
    $layout=Get-WhinsetPlanStorage -Plan $Plan
    $location=Get-WhinsetPackageLocation -Key $PackageKey -Storage $layout
    if ($location -and (Test-Path -LiteralPath $location)) {
        $found=@(Get-ChildItem -LiteralPath $location -Filter $FileName -File -Recurse -ErrorAction SilentlyContinue | Sort-Object FullName | Select-Object -First 1)
        if ($found.Count -gt 0) { return $found[0].FullName }
    }
    Update-WhinsetSessionPath
    $command=Get-Command $FileName -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($command) { return $command.Source }
    # Reuse a live, identity-confirmed installation even when it is outside the
    # requested package leaf and is not on PATH. Never execute a saved plan path.
    if ($layout.Enabled) {
        $catalog=Read-WhinsetCatalog -Path (Join-Path (Get-WhinsetRepositoryRoot) 'config/packages.json')
        $packages=@($catalog.Packages | Where-Object { $_.Key -eq $PackageKey })
        if ($packages.Count -eq 1) {
            $probe=Test-WhinsetPackageInstalled -Package $packages[0] -AcceptAgreements
            $live=Get-WhinsetPackageDiscovery -Package $packages[0] -Storage $layout -Probe $probe
            if ($live.Status -eq 'Installed' -and $live.Reusable -and $live.Path -and (Split-Path $live.Path -Leaf) -ieq $FileName -and (Test-WhinsetDiscoveryPath -Path $live.Path) -and (Test-Path -LiteralPath $live.Path -PathType Leaf)) {
                $file=Get-Item -LiteralPath $live.Path -Force -ErrorAction Stop
                if (-not $file.PSIsContainer -and -not ($file.Attributes -band [IO.FileAttributes]::ReparsePoint)) { return $file.FullName }
            }
        }
    }
    return $null
}

function Assert-WhinsetPackageLocation {
    param([Parameter(Mandatory)][string]$Key, [Parameter(Mandatory)][string]$Location, [Parameter(Mandatory)]$Storage)
    if ($Storage.Layout -eq 'LegacyDataRoot') { Assert-WhinsetManagedDirectory -Path $Location -Root $Storage.Root }
    else { $role=$(if ($Key -eq 'Rustup') { 'Tools' } else { 'Apps' }); Assert-WhinsetManagedDirectory -Path $Location -Storage $Storage -Role $role }
    if (-not (Test-Path -LiteralPath $Location -PathType Container)) { throw "Installer did not create the requested location: $Location. Inspect it before retrying; automatic relocation is not performed." }
    $deployment=Get-WhinsetPackageDeployment -Key $Key
    if (-not $deployment -or -not $deployment.Executable) { throw "No location verifier is defined for $Key." }
    $found=@(Get-ChildItem -LiteralPath $Location -Filter $deployment.Executable -File -Recurse -ErrorAction Stop | Select-Object -First 1)
    if ($found.Count -eq 0) { throw "Package $Key was registered but its executable was not found under $Location. Non-C installation has not been verified." }
    [void](Assert-WhinsetStoragePath -Path $found[0].DirectoryName -RequireExisting)
    Assert-WhinsetPrivatePath -Path $found[0].FullName -UserSid ([string](Get-WhinsetMachineIdentity).UserSid)
}
