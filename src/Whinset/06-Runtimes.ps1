function Assert-WhinsetUvDirectories {
    param([Parameter(Mandatory)]$Plan, [Parameter(Mandatory)][string]$UvPath)
    Initialize-WhinsetStorageProcess -Plan $Plan -PackageKey uv
    $expected = Get-WhinsetStorageEnvironment -Plan $Plan
    $checks = @(
        @{ Args=@('cache','dir'); Variable='UV_CACHE_DIR' },
        @{ Args=@('python','dir'); Variable='UV_PYTHON_INSTALL_DIR' },
        @{ Args=@('python','dir','--bin'); Variable='UV_PYTHON_BIN_DIR' },
        @{ Args=@('tool','dir'); Variable='UV_TOOL_DIR' },
        @{ Args=@('tool','dir','--bin'); Variable='UV_TOOL_BIN_DIR' }
    )
    foreach ($check in $checks) {
        $result = Invoke-WhinsetExternalCommand -FilePath $UvPath -ArgumentList $check.Args -TimeoutSeconds 30
        if (-not $result.Success) { throw "uv directory verification failed ($($check.Variable)): $($result.Error) $($result.Output)" }
        $actual = ([string]$result.Output).Trim().TrimEnd('\')
        if ($actual -ine [string]$expected[$check.Variable]) { throw "uv resolved $($check.Variable) to an unexpected path: $actual. Downloads were not started." }
        [void](Assert-WhinsetStoragePath -Path $actual -RequireExisting)
    }
}

function Invoke-WhinsetUvGuardOperation {
    param([Parameter(Mandatory)]$Plan)
    $uv = Find-WhinsetManagedExecutable -Plan $Plan -PackageKey uv -FileName uv.exe
    if (-not $uv) { throw 'uv.exe was not found; the storage guard cannot be installed.' }
    Assert-WhinsetUvDirectories -Plan $Plan -UvPath $uv
    $layout = Get-WhinsetPlanStorage -Plan $Plan
    $launcher = $layout.Tools + '\uv-launcher'
    Initialize-WhinsetOwnedStorageDirectory -Path $launcher -Storage $layout -Role Tools
    # A local copy keeps the guard usable when the downloaded ZIP is removed.
    # These are the same reviewed PowerShell files, not a downloaded script.
    foreach ($directory in @('src','config')) { Copy-Item -LiteralPath (Join-Path (Get-WhinsetRepositoryRoot) $directory) -Destination $launcher -Recurse -Force }
    Copy-Item -LiteralPath (Join-Path (Get-WhinsetRepositoryRoot) 'scripts\Invoke-ManagedUv.ps1') -Destination $launcher -Force
    $storageRequest = ConvertTo-WhinsetStorageRequest -Storage $layout
    Write-WhinsetJsonFileAtomically -Path (Join-Path $launcher 'context.json') -Value ([ordered]@{ SchemaVersion=2; DataRoot=$layout.Root; Storage=$storageRequest; StorageHash=(Get-WhinsetHashText (Get-WhinsetCanonicalJson $storageRequest)); Executable=$uv })
    foreach ($tool in @('uv','uvx')) {
        $command = '@echo off' + "`r`nsetlocal DisableDelayedExpansion`r`n" + 'set "WHINSET_UV_PS=%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe"' + "`r`n" + 'if defined PROCESSOR_ARCHITEW6432 set "WHINSET_UV_PS=%SystemRoot%\Sysnative\WindowsPowerShell\v1.0\powershell.exe"' + "`r`n" + '"%WHINSET_UV_PS%" -NoLogo -NoProfile -ExecutionPolicy Bypass -File "%~dp0Invoke-ManagedUv.ps1" ' + $tool + ' %*' + "`r`nexit /b %errorlevel%`r`n"
        [IO.File]::WriteAllText((Join-Path $launcher ($tool + '.cmd')),$command,[Text.Encoding]::ASCII)
    }
    [void](Add-WhinsetUserPathEntry -PathEntry $launcher -Prepend)
    return (New-WhinsetOperationResult -Status 'Succeeded' -Detail 'uv/uvx command guards installed: validate non-C storage and scope TMP/TEMP for every invocation, including --no-cache.' -RecoveryData @{ Launcher=$launcher; UvExecutable=$uv })
}

function New-WhinsetRuntimeCommandError {
    param([Parameter(Mandatory)][string]$Message,[Parameter(Mandatory)][string]$Command,[string[]]$Arguments=@(),[Parameter(Mandatory)]$Result,[string]$Phase='')
    return (ConvertTo-WhinsetErrorDetails -ErrorRecord ([pscustomobject]@{
        Message=$Message; Command=$Command; Arguments=@($Arguments)
        ExitCode=$Result.ExitCode; Output=[string]$Result.Output; ErrorOutput=[string]$Result.Error
    }) -Phase $Phase)
}

function Get-WhinsetPythonVersion {
    param([Parameter(Mandatory)][string]$Path,[Parameter(Mandatory)][string]$RequestedVersion)
    try { $result=Invoke-WhinsetExternalCommand -FilePath $Path -ArgumentList @('--version') -TimeoutSeconds 30 }
    catch { return [pscustomobject]@{Success=$false;Version='';Text='';Error=$_.Exception.Message;ErrorDetails=(ConvertTo-WhinsetErrorDetails -ErrorRecord $_ -Phase Verification)} }
    $text=("$($result.Output) $($result.Error)").Trim()
    $version=''
    if ($text -match '^Python (3\.[0-9]+\.[0-9]+[A-Za-z0-9.+-]*)$') { $version=$Matches[1] }
    $versionMatches=$version -and ($version -ceq $RequestedVersion -or ($RequestedVersion.Split('.').Count -eq 2 -and $version.StartsWith($RequestedVersion+'.',[StringComparison]::Ordinal)))
    if (-not $result.Success -or -not $versionMatches) {
        $message="Python could not be verified as $RequestedVersion at $Path. $text"
        return [pscustomobject]@{Success=$false;Version=$version;Text=$text;Error=$message;ErrorDetails=(New-WhinsetRuntimeCommandError -Message $message -Command $Path -Arguments @('--version') -Result $result -Phase Verification)}
    }
    return [pscustomobject]@{Success=$true;Version=$version;Text=$text;Error='';ErrorDetails=$null}
}

function Get-WhinsetRuntimeLinkTarget {
    param([Parameter(Mandatory)]$Item, [Parameter(Mandatory)][string]$LinkPath)
    $value=Get-WhinsetStorageValue $Item 'Target' @()
    $targets=@($value)
    if ($targets.Count -eq 0 -or ($targets.Count -eq 1 -and [string]::IsNullOrWhiteSpace([string]$targets[0]))) {
        $value=Get-WhinsetStorageValue $Item 'LinkTarget' @()
        $targets=@($value)
    }
    if ($targets.Count -ne 1 -or [string]::IsNullOrWhiteSpace([string]$targets[0])) { throw "Runtime link target could not be identified: $LinkPath" }
    $target=([string]$targets[0]).Replace('/','\')
    # PowerShell 5.1 exposes Target; newer hosts may expose LinkTarget instead.
    # Accept native prefixes only when the remainder is an absolute local path.
    if ($target.StartsWith('\\?\',[StringComparison]::Ordinal) -or $target.StartsWith('\??\',[StringComparison]::Ordinal)) {
        $target=$target.Substring(4)
        if ($target -notmatch '^[A-Za-z]:\\') { throw "Runtime link has an unsupported native target: $LinkPath" }
    }
    if ($target -notmatch '^[A-Za-z]:\\') {
        if ($target.StartsWith('\') -or $target -match '^[A-Za-z]:') { throw "Runtime link target must be local and unambiguous: $LinkPath" }
        $target=(Get-WhinsetStorageParent $LinkPath) + '\' + $target
    }
    # Resolve relative link components without newer .NET path APIs. The base is
    # the link's parent, never the terminal's current working directory.
    $parts=New-Object 'Collections.Generic.List[string]'
    foreach ($part in @($target.Substring(3) -split '\\')) {
        if ($part -eq '.') { continue }
        if ($part -eq '..') {
            if ($parts.Count -eq 0) { throw "Runtime link target leaves its drive: $LinkPath" }
            $parts.RemoveAt($parts.Count-1)
        } else { $parts.Add($part) }
    }
    return (Resolve-WhinsetDataRoot ($target.Substring(0,3) + ($parts -join '\')))
}

function Resolve-WhinsetRuntimePath {
    param(
        [Parameter(Mandatory)][string]$Path,
        [Parameter(Mandatory)][string]$Root,
        [ValidateSet('Container','Leaf')][string]$PathType='Container'
    )
    $boundary=Resolve-WhinsetDataRoot $Root
    [void](Assert-WhinsetStoragePath -Path $boundary -RequireExisting)
    $pending=Resolve-WhinsetDataRoot $Path
    $visited=@{}
    for ($hop=0; $hop -le 40; $hop++) {
        if (-not (Test-WhinsetStorageContains -Path $pending -Root $boundary -AllowEqual)) { throw "Runtime link points outside the managed runtime: $pending" }
        if ($visited.ContainsKey($pending)) { throw "Runtime link cycle detected: $pending" }
        $visited[$pending]=$true
        if ($pending -ieq $boundary) {
            if ($PathType -eq 'Leaf') { throw "Runtime executable is a directory: $pending" }
            return $pending
        }
        $parts=@($pending.Substring($boundary.Length+1) -split '\\')
        $cursor=$boundary
        $followed=$false
        for ($index=0; $index -lt $parts.Count; $index++) {
            $cursor+='\' + $parts[$index]
            # Inspect each component before accessing its children, including
            # executable leaves. This also rejects missing or dangling targets.
            $item=Get-Item -LiteralPath $cursor -Force -ErrorAction Stop
            if ($item.Attributes -band [IO.FileAttributes]::ReparsePoint) {
                $target=Get-WhinsetRuntimeLinkTarget -Item $item -LinkPath $cursor
                if (-not (Test-WhinsetStorageContains -Path $target -Root $boundary -AllowEqual)) { throw "Runtime link points outside the managed runtime: $cursor -> $target" }
                $pending=$target
                if ($index+1 -lt $parts.Count) { $pending+='\' + ($parts[($index+1)..($parts.Count-1)] -join '\') }
                $followed=$true
                break
            }
            $last=($index -eq $parts.Count-1)
            if ((-not $last -or $PathType -eq 'Container') -and -not $item.PSIsContainer) { throw "Runtime path is not a directory: $cursor" }
            if ($last -and $PathType -eq 'Leaf' -and $item.PSIsContainer) { throw "Runtime executable is a directory: $cursor" }
        }
        if (-not $followed) { return $pending }
    }
    throw "Runtime link chain is too long: $Path"
}

function Find-WhinsetVerifiedManagedPython {
    param([Parameter(Mandatory)]$Plan,[Parameter(Mandatory)][string]$UvPath)
    # Use one preference option, including with an inherited 2.4 environment.
    # --system excludes active/project virtual environments; only-managed still
    # excludes system installations. This query cannot download a Python.
    $arguments=@('python','find','--python-preference','only-managed','--system','--no-project','--no-config','--no-python-downloads','--offline',[string]$Plan.Request.PythonVersion)
    $find=Invoke-WhinsetExternalCommand -FilePath $UvPath -ArgumentList $arguments -TimeoutSeconds 30
    $text=("$($find.Error) $($find.Output)").Trim()
    if (-not $find.Success) {
        $missing=-not $find.TimedOut -and $text -match '(?im)^(?:error:\s*)?No (?:interpreter found|managed Python installation found)\b'
        $message=if($missing){'The requested managed Python is not installed.'}else{"Managed Python discovery failed: $text"}
        return [pscustomobject]@{Status=$(if($missing){'Missing'}else{'Failed'});Phase='Discovery';InstallationStatus=$(if($missing){'NotStarted'}else{'Unknown'});Path='';Version='';Error=$message;ErrorDetails=(New-WhinsetRuntimeCommandError -Message $message -Command $UvPath -Arguments $arguments -Result $find -Phase Discovery)}
    }
    $path=([string]$find.Output).Trim()
    $layout=Get-WhinsetPlanStorage -Plan $Plan
    $pythonRoot=Join-Path $layout.Runtime 'Python'
    $prefix=$pythonRoot.TrimEnd('\','/')+[IO.Path]::DirectorySeparatorChar
    if (-not $path.StartsWith($prefix,[StringComparison]::OrdinalIgnoreCase) -or -not (Test-Path -LiteralPath $path -PathType Leaf)) {
        $message="Managed Python is outside the required directory or missing: $path"
        return [pscustomobject]@{Status='Failed';Phase='Verification';InstallationStatus='Unknown';Path=$path;Version='';Error=$message;ErrorDetails=(New-WhinsetRuntimeCommandError -Message $message -Command $UvPath -Arguments $arguments -Result $find -Phase Verification)}
    }
    try { [void](Resolve-WhinsetRuntimePath -Path $path -Root $pythonRoot -PathType Leaf) }
    catch { return [pscustomobject]@{Status='Failed';Phase='Verification';InstallationStatus='Unknown';Path=$path;Version='';Error=$_.Exception.Message;ErrorDetails=(ConvertTo-WhinsetErrorDetails -ErrorRecord $_ -Phase Verification)} }
    $version=Get-WhinsetPythonVersion -Path $path -RequestedVersion ([string]$Plan.Request.PythonVersion)
    return [pscustomobject]@{Status=$(if($version.Success){'Ready'}else{'Failed'});Phase='Verification';InstallationStatus='Existing';Path=$path;Version=$version.Version;Error=$version.Error;ErrorDetails=$version.ErrorDetails}
}

function Initialize-WhinsetPythonCommands {
    param([Parameter(Mandatory)]$Plan,[Parameter(Mandatory)][string]$UvPath,[Parameter(Mandatory)][string]$Version)
    $layout=Get-WhinsetPlanStorage -Plan $Plan
    $bin=Join-Path $layout.Tools 'python-bin'
    $suffix=if([Environment]::OSVersion.Platform -eq 'Win32NT'){'.exe'}else{''}
    $minor=($Version.Split('.') | Select-Object -First 2) -join '.'
    $commands=@('python','python3',('python'+$minor) | ForEach-Object { Join-Path $bin ($_+$suffix) })
    $ready=$true
    foreach ($path in $commands) {
        if (-not (Test-Path -LiteralPath $path -PathType Leaf)) { $ready=$false;break }
        if (-not (Get-WhinsetPythonVersion -Path $path -RequestedVersion $Version).Success) { $ready=$false;break }
    }
    if (-not $ready) {
        # Ask uv to repair its own command launchers for this exact, already
        # verified version. No download, upgrade, --reinstall or --force.
        $arguments=@('python','install',$Version,'--default','--offline','--no-python-downloads','--no-config')
        $repair=Invoke-WhinsetExternalCommand -FilePath $UvPath -ArgumentList $arguments -TimeoutSeconds 60
        if (-not $repair.Success) {
            $message="Python is available, but its command entries could not be configured: $($repair.Error) $($repair.Output)"
            return [pscustomobject]@{Success=$false;Error=$message;ErrorDetails=(New-WhinsetRuntimeCommandError -Message $message -Command $UvPath -Arguments $arguments -Result $repair -Phase Configuration);TimedOut=[bool]$repair.TimedOut}
        }
        foreach ($path in $commands) {
            if (-not (Test-Path -LiteralPath $path -PathType Leaf)) { throw "Python command entry was not created: $path" }
            $check=Get-WhinsetPythonVersion -Path $path -RequestedVersion $Version
            if (-not $check.Success) { return [pscustomobject]@{Success=$false;Error=$check.Error;ErrorDetails=$check.ErrorDetails;TimedOut=$false} }
        }
    }
    [void](Add-WhinsetUserPathEntry -PathEntry $bin -Prepend)
    [void](Add-WhinsetUserPathEntry -PathEntry (Join-Path $layout.Tools 'uv-bin'))
    return [pscustomobject]@{Success=$true;Error='';ErrorDetails=$null;TimedOut=$false}
}

function Invoke-WhinsetManagedPythonOperation {
    param([Parameter(Mandatory)]$Plan)
    $phase='Discovery';$installationStatus='NotStarted';$verificationStatus='NotRun'
    try {
        if (-not (Get-WhinsetPlanStorage -Plan $Plan).Enabled) { throw 'uv requires non-C storage; downloads are blocked.' }
        $uv=Find-WhinsetManagedExecutable -Plan $Plan -PackageKey uv -FileName uv.exe
        if (-not $uv) { throw 'uv.exe was not found after installation.' }
        Assert-WhinsetUvDirectories -Plan $Plan -UvPath $uv
        $python=Find-WhinsetVerifiedManagedPython -Plan $Plan -UvPath $uv
        if ($python.Status -eq 'Failed') { return (New-WhinsetOperationResult -Status Failed -Error $python.Error -Phase $python.Phase -InstallationStatus $python.InstallationStatus -VerificationStatus Failed -ErrorDetails $python.ErrorDetails) }
        if ($python.Status -eq 'Missing') {
            $phase='Installation'
            $arguments=@('python','install',[string]$Plan.Request.PythonVersion,'--default','--no-config')
            $install=Invoke-WhinsetExternalCommand -FilePath $uv -ArgumentList $arguments -TimeoutSeconds ([int]$Plan.Execution.InstallTimeoutSeconds)
            if (-not $install.Success) {
                $message="Python installation failed: $($install.Error) $($install.Output)"
                if ($install.TimedOut) { $message='Python installation timed out; its final installation state is unknown.' }
                return (New-WhinsetOperationResult -Status Failed -Error $message -ExitCode $install.ExitCode -StopAll:$install.TimedOut -Phase Installation -InstallationStatus $(if($install.TimedOut){'Unknown'}else{'Failed'}) -VerificationStatus NotRun -ErrorDetails (New-WhinsetRuntimeCommandError -Message $message -Command $uv -Arguments $arguments -Result $install -Phase Installation))
            }
            $installationStatus='Unknown';$phase='Verification'
            Assert-WhinsetUvDirectories -Plan $Plan -UvPath $uv
            $python=Find-WhinsetVerifiedManagedPython -Plan $Plan -UvPath $uv
            if ($python.Status -ne 'Ready') {
                $message='Python installation returned success, but its result still needs verification: '+$python.Error
                $installationStatus=if($python.InstallationStatus -eq 'Existing'){'Installed'}else{'Unknown'}
                return (New-WhinsetOperationResult -Status Failed -Error $message -Phase Verification -InstallationStatus $installationStatus -VerificationStatus Failed -ErrorDetails $python.ErrorDetails)
            }
            $installationStatus='Installed'
        } else { $installationStatus='Existing' }
        $verificationStatus='Passed';$phase='Configuration'
        $commands=Initialize-WhinsetPythonCommands -Plan $Plan -UvPath $uv -Version $python.Version
        if (-not $commands.Success) { return (New-WhinsetOperationResult -Status Failed -Error $commands.Error -StopAll:$commands.TimedOut -Phase Configuration -InstallationStatus $installationStatus -VerificationStatus Passed -ErrorDetails $commands.ErrorDetails) }
        return (New-WhinsetOperationResult -Status Succeeded -Detail "Python $($python.Version) verified; existing versions and project pins preserved. Commands and non-C paths are ready." -Phase Complete -InstallationStatus $installationStatus -VerificationStatus Passed -RecoveryData @{PythonPath=$python.Path;PythonVersion=$python.Version;UvPath=$uv;Cache=$env:UV_CACHE_DIR})
    } catch {
        return (New-WhinsetOperationResult -Status Failed -Error $_.Exception.Message -Phase $phase -InstallationStatus $installationStatus -VerificationStatus $(if($phase -eq 'Verification'){'Failed'}else{$verificationStatus}) -ErrorDetails (ConvertTo-WhinsetErrorDetails -ErrorRecord $_ -Phase $phase))
    }
}

function Initialize-WhinsetFnmSession {
    param([Parameter(Mandatory)]$Plan, [Parameter(Mandatory)][string]$FnmPath)
    Initialize-WhinsetStorageProcess -Plan $Plan -PackageKey fnm
    $result = Invoke-WhinsetExternalCommand -FilePath $FnmPath -ArgumentList @('env','--json') -TimeoutSeconds 30
    if (-not $result.Success) { throw "fnm environment initialization failed: $($result.Error) $($result.Output)" }
    $values = $result.Output | ConvertFrom-Json
    if ($null -eq $values -or $values -is [array] -or $values -isnot [pscustomobject]) { throw 'fnm env returned an invalid JSON object.' }
    $allowed = @('FNM_MULTISHELL_PATH','FNM_VERSION_FILE_STRATEGY','FNM_DIR','FNM_LOGLEVEL','FNM_NODE_DIST_MIRROR','FNM_COREPACK_ENABLED','FNM_RESOLVE_ENGINES','FNM_ARCH')
    foreach ($entry in $values.PSObject.Properties) {
        if ($entry.Name -notin $allowed -or $entry.Value -isnot [string]) { throw "Unexpected fnm environment field: $($entry.Name)" }
    }
    foreach ($required in @('FNM_DIR','FNM_MULTISHELL_PATH')) { if (-not $values.PSObject.Properties[$required]) { throw "fnm env is missing $required." } }
    if ($values.FNM_DIR.TrimEnd('\') -ine $env:FNM_DIR.TrimEnd('\')) { throw 'fnm ignored the configured non-C version directory.' }
    $layout = Get-WhinsetPlanStorage -Plan $Plan
    $multishell = Resolve-WhinsetDataRoot -DataRoot ([string]$values.FNM_MULTISHELL_PATH)
    if (-not $multishell.StartsWith("$($layout.Temp)\fnm\",[StringComparison]::OrdinalIgnoreCase)) { throw "fnm shell link is outside its controlled temporary directory: $multishell" }
    # The fnm-created leaf is intentionally a symlink. Its parent must be a real
    # non-C directory; the link points to fnm-managed Node on that same volume.
    [void](Assert-WhinsetStoragePath -Path (Split-Path $multishell -Parent) -RequireExisting)
    foreach ($entry in $values.PSObject.Properties) { [Environment]::SetEnvironmentVariable($entry.Name,[string]$entry.Value,'Process') }
    $env:Path = $multishell + ';' + $env:Path
    return $multishell
}

function Assert-WhinsetFnmShellTarget {
    param([Parameter(Mandatory)]$Plan, [Parameter(Mandatory)][string]$Multishell)
    $layout=Get-WhinsetPlanStorage -Plan $Plan
    $shell=Resolve-WhinsetDataRoot $Multishell
    if (-not (Test-WhinsetStorageContains -Path $shell -Root ($layout.Temp + '\fnm'))) { throw 'fnm shell link is outside its controlled temporary directory.' }
    [void](Assert-WhinsetStoragePath -Path (Get-WhinsetStorageParent $shell) -RequireExisting)
    $item=Get-Item -LiteralPath $shell -Force -ErrorAction Stop
    if (-not ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) { throw 'fnm did not create its expected shell link; the Node executable was not started.' }
    $target=Get-WhinsetRuntimeLinkTarget -Item $item -LinkPath $shell
    if (-not (Test-WhinsetStorageContains -Path $target -Root ($layout.Runtime + '\Node'))) { throw "fnm shell link points outside the managed Node runtime: $target" }
    return (Resolve-WhinsetRuntimePath -Path $target -Root ($layout.Runtime + '\Node'))
}

function Get-WhinsetVerifiedFnmNode {
    param([Parameter(Mandatory)]$Plan,[Parameter(Mandatory)][string]$FnmPath,[Parameter(Mandatory)][string]$Multishell)
    $installationStatus='Unknown';$version=''
    try {
    $current=Invoke-WhinsetExternalCommand -FilePath $FnmPath -ArgumentList @('current') -TimeoutSeconds 30
    $version=([string]$current.Output).Trim()
    if (-not $current.Success -or $version -notmatch '^v[0-9]+\.[0-9]+\.[0-9]+$') {
        $message="fnm could not identify a stable installed Node version: $version $($current.Error)"
        return [pscustomobject]@{Status='Failed';Phase='Verification';InstallationStatus='Unknown';Version=$version;DefaultPresent=$false;Error=$message;ErrorDetails=(New-WhinsetRuntimeCommandError -Message $message -Command $FnmPath -Arguments @('current') -Result $current -Phase Verification)}
    }
    $nodeDirectory=Assert-WhinsetFnmShellTarget -Plan $Plan -Multishell $Multishell
    $nodePath=Join-Path $Multishell 'node.exe'
    if (-not (Test-Path -LiteralPath $nodePath -PathType Leaf)) { throw "The selected Node executable is missing: $nodePath" }
    $layout=Get-WhinsetPlanStorage -Plan $Plan
    [void](Resolve-WhinsetRuntimePath -Path (Join-Path $nodeDirectory 'node.exe') -Root ($layout.Runtime + '\Node') -PathType Leaf)
    $installationStatus='Existing'
    $verify=Invoke-WhinsetExternalCommand -FilePath $nodePath -ArgumentList @('--version') -TimeoutSeconds 30
    if (-not $verify.Success -or ([string]$verify.Output).Trim() -cne $version) {
        $message="Existing Node $version could not run: $($verify.Error) $($verify.Output)"
        return [pscustomobject]@{Status='Failed';Phase='Verification';InstallationStatus='Existing';Version=$version;DefaultPresent=$false;Error=$message;ErrorDetails=(New-WhinsetRuntimeCommandError -Message $message -Command $nodePath -Arguments @('--version') -Result $verify -Phase Verification)}
    }
    return [pscustomobject]@{Status='Ready';Phase='Verification';InstallationStatus='Existing';Version=$version;DefaultPresent=$false;Error='';ErrorDetails=$null}
    } catch {
        return [pscustomobject]@{Status='Failed';Phase='Verification';InstallationStatus=$installationStatus;Version=$version;DefaultPresent=$false;Error=$_.Exception.Message;ErrorDetails=(ConvertTo-WhinsetErrorDetails -ErrorRecord $_ -Phase Verification)}
    }
}

function Select-WhinsetExistingFnmNode {
    param([Parameter(Mandatory)]$Plan,[Parameter(Mandatory)][string]$FnmPath,[Parameter(Mandatory)][string]$Multishell)
    # use without --install-if-missing never downloads or resolves a newer LTS.
    $use=Invoke-WhinsetExternalCommand -FilePath $FnmPath -ArgumentList @('use','default') -TimeoutSeconds 30
    if ($use.Success) {
        $node=Get-WhinsetVerifiedFnmNode -Plan $Plan -FnmPath $FnmPath -Multishell $Multishell
        $node.DefaultPresent=$true
        return $node
    }
    $list=Invoke-WhinsetExternalCommand -FilePath $FnmPath -ArgumentList @('list') -TimeoutSeconds 30
    if (-not $list.Success) {
        $message="Installed Node versions could not be read: $($list.Error) $($list.Output)"
        return [pscustomobject]@{Status='Failed';Phase='Discovery';InstallationStatus='Unknown';Version='';DefaultPresent=$false;Error=$message;ErrorDetails=(New-WhinsetRuntimeCommandError -Message $message -Command $FnmPath -Arguments @('list') -Result $list -Phase Discovery)}
    }
    $plain=[regex]::Replace([string]$list.Output,'\x1B\[[0-?]*[ -/]*[@-~]','')
    $versions=@([regex]::Matches($plain,'(?m)^\s*(?:\*\s*)?(v[0-9]+\.[0-9]+\.[0-9]+)(?=\s|$)') | ForEach-Object { $_.Groups[1].Value } | Sort-Object { [version]$_.Substring(1) } -Descending -Unique)
    if ($versions.Count -eq 0) { return [pscustomobject]@{Status='Missing';Phase='Discovery';InstallationStatus='NotStarted';Version='';DefaultPresent=$false;Error='No managed stable Node version is installed.';ErrorDetails=$null} }
    # With no usable default, reuse the newest version already on disk. Do not
    # consult list-remote or change/delete any of the other installed versions.
    $arguments=@('use',[string]$versions[0])
    $use=Invoke-WhinsetExternalCommand -FilePath $FnmPath -ArgumentList $arguments -TimeoutSeconds 30
    if (-not $use.Success) {
        $message="Installed Node $($versions[0]) could not be selected: $($use.Error) $($use.Output)"
        return [pscustomobject]@{Status='Failed';Phase='Verification';InstallationStatus='Existing';Version=$versions[0];DefaultPresent=$false;Error=$message;ErrorDetails=(New-WhinsetRuntimeCommandError -Message $message -Command $FnmPath -Arguments $arguments -Result $use -Phase Verification)}
    }
    return (Get-WhinsetVerifiedFnmNode -Plan $Plan -FnmPath $FnmPath -Multishell $Multishell)
}

function Invoke-WhinsetFnmOperation {
    param([Parameter(Mandatory)]$Plan)
    $phase='Discovery';$installationStatus='NotStarted';$verificationStatus='NotRun'
    try {
        if (-not (Get-WhinsetPlanStorage -Plan $Plan).Enabled) { throw 'fnm requires non-C storage; downloads are blocked.' }
        $fnm=Find-WhinsetManagedExecutable -Plan $Plan -PackageKey fnm -FileName fnm.exe
        if (-not $fnm) { throw 'fnm.exe was not found after installation.' }
        $phase='Configuration'
        $multishell=Initialize-WhinsetFnmSession -Plan $Plan -FnmPath $fnm
        $phase='Discovery'
        $node=Select-WhinsetExistingFnmNode -Plan $Plan -FnmPath $fnm -Multishell $multishell
        if ($node.Status -eq 'Failed') { return (New-WhinsetOperationResult -Status Failed -Error $node.Error -Phase $node.Phase -InstallationStatus $node.InstallationStatus -VerificationStatus Failed -ErrorDetails $node.ErrorDetails) }
        if ($node.Status -eq 'Missing') {
            $phase='Installation'
            $arguments=@('install','--lts','--use')
            $install=Invoke-WhinsetExternalCommand -FilePath $fnm -ArgumentList $arguments -TimeoutSeconds ([int]$Plan.Execution.InstallTimeoutSeconds)
            if (-not $install.Success) {
                $message="Node installation failed: $($install.Error) $($install.Output)"
                if ($install.TimedOut) { $message='Node installation timed out; its final installation state is unknown.' }
                return (New-WhinsetOperationResult -Status Failed -Error $message -ExitCode $install.ExitCode -StopAll:$install.TimedOut -Phase Installation -InstallationStatus $(if($install.TimedOut){'Unknown'}else{'Failed'}) -VerificationStatus NotRun -ErrorDetails (New-WhinsetRuntimeCommandError -Message $message -Command $fnm -Arguments $arguments -Result $install -Phase Installation))
            }
            $installationStatus='Unknown';$phase='Verification'
            $node=Get-WhinsetVerifiedFnmNode -Plan $Plan -FnmPath $fnm -Multishell $multishell
            if ($node.Status -ne 'Ready') { return (New-WhinsetOperationResult -Status Failed -Error ('Node installation returned success, but its result still needs verification: '+$node.Error) -Phase Verification -InstallationStatus $(if($node.InstallationStatus -eq 'Existing'){'Installed'}else{'Unknown'}) -VerificationStatus Failed -ErrorDetails $node.ErrorDetails) }
            $installationStatus='Installed'
        } else { $installationStatus='Existing' }
        $verificationStatus='Passed';$phase='Configuration'
        if (-not $node.DefaultPresent) {
            $arguments=@('default',$node.Version)
            $default=Invoke-WhinsetExternalCommand -FilePath $fnm -ArgumentList $arguments -TimeoutSeconds 30
            if (-not $default.Success) {
                $message="Node $($node.Version) is usable, but the default could not be configured: $($default.Error) $($default.Output)"
                return (New-WhinsetOperationResult -Status Failed -Error $message -Phase Configuration -InstallationStatus $installationStatus -VerificationStatus Passed -ErrorDetails (New-WhinsetRuntimeCommandError -Message $message -Command $fnm -Arguments $arguments -Result $default -Phase Configuration))
            }
        }
        return (New-WhinsetOperationResult -Status Succeeded -Detail "Node $($node.Version) verified; installed versions and project pins preserved. Open Open-DevShell.cmd to use it." -Phase Complete -InstallationStatus $installationStatus -VerificationStatus Passed -RecoveryData @{ResolvedNode=$node.Version;FnmPath=$fnm;FnmDirectory=$env:FNM_DIR})
    } catch {
        return (New-WhinsetOperationResult -Status Failed -Error $_.Exception.Message -Phase $phase -InstallationStatus $installationStatus -VerificationStatus $(if($phase -eq 'Verification'){'Failed'}else{$verificationStatus}) -ErrorDetails (ConvertTo-WhinsetErrorDetails -ErrorRecord $_ -Phase $phase))
    }
}
