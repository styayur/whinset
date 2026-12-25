function New-WhinsetOperationResult {
    param(
        [Parameter(Mandatory)][string]$Status,
        [string]$Detail = '',
        [string]$Error = '',
        [AllowNull()]$ExitCode = $null,
        [switch]$RebootRequired,
        [switch]$StopAll,
        [AllowNull()]$RecoveryData = $null,
        [ValidateSet('','Discovery','Installation','Verification','Configuration','Complete')][string]$Phase='',
        [ValidateSet('','NotStarted','Existing','Installed','Unknown','Failed')][string]$InstallationStatus='',
        [ValidateSet('','NotRun','Passed','Failed')][string]$VerificationStatus='',
        [AllowNull()]$ErrorDetails=$null
    )
    if ($Status -eq 'AlreadyInstalled') {
        if (-not $Phase) { $Phase='Complete' }
        if (-not $InstallationStatus) { $InstallationStatus='Existing' }
        if (-not $VerificationStatus) { $VerificationStatus='Passed' }
    }
    if ($Status -eq 'Succeeded' -and -not $Phase) { $Phase='Complete' }
    if ($null -ne $ErrorDetails) { $ErrorDetails=ConvertTo-WhinsetErrorDetails -ErrorRecord $ErrorDetails -Phase $Phase }
    elseif ($Error) { $ErrorDetails=ConvertTo-WhinsetErrorDetails -ErrorRecord $Error -Phase $Phase }
    return [pscustomobject][ordered]@{ Status=$Status; Detail=$Detail; Error=$Error; ExitCode=$ExitCode; RebootRequired=[bool]$RebootRequired; StopAll=[bool]$StopAll; RecoveryData=$RecoveryData; Phase=$Phase; InstallationStatus=$InstallationStatus; VerificationStatus=$VerificationStatus; ErrorDetails=$ErrorDetails }
}

function Test-WhinsetWingetRebootCode {
    param([AllowNull()]$ExitCode)
    return ($null -ne $ExitCode -and [int]$ExitCode -in @(3010,1641,-1978334967,-1978334966,-1978334965))
}

function Get-WhinsetWingetInstallArguments {
    param([Parameter(Mandatory)]$Package, [string]$InstallLocation = '')
    $arguments = @('install','--id',$Package.Id,'--exact','--source',$Package.Source,'--accept-source-agreements','--accept-package-agreements','--silent','--disable-interactivity','--no-upgrade')
    if ($Package.Version) { $arguments += @('--version',[string]$Package.Version) }
    if ($Package.Scope -in @('user','machine')) { $arguments += @('--scope',[string]$Package.Scope) }
    if ($Package.Architecture -in @('x64','arm64')) { $arguments += @('--architecture',[string]$Package.Architecture) }
    if ($InstallLocation -and $Package.Key -ne 'Rustup') { $arguments += @('--location',$InstallLocation) }
    if ($Package.Key -eq 'Miniforge') { $arguments += @('--custom','/RegisterPython=0 /AddToPath=0') }
    return $arguments
}

function Update-WhinsetSessionPath {
    $machinePath = [Environment]::GetEnvironmentVariable('Path','Machine')
    $userPath = [Environment]::GetEnvironmentVariable('Path','User')
    if ($env:OS -ne 'Windows_NT') { return }
    $registered = @(("$machinePath;$userPath") -split ';' | Where-Object { $_ })
    $extras = @($env:Path -split ';' | Where-Object { $_ -and $_ -notin $registered })
    $env:Path = (@($registered + $extras | Select-Object -Unique) -join ';')
}

function Expand-WhinsetSafeZipArchive {
    param(
        [Parameter(Mandatory)][string]$ArchivePath,
        [Parameter(Mandatory)][string]$Destination,
        [int]$MaxEntries=12000,
        [long]$MaxExpandedBytes=2147483648
    )
    Add-Type -AssemblyName System.IO.Compression.FileSystem -ErrorAction Stop
    $archive=[IO.Compression.ZipFile]::OpenRead($ArchivePath)
    try {
        if ($archive.Entries.Count -eq 0 -or $archive.Entries.Count -gt $MaxEntries) { throw 'Archive entry count is outside the accepted range.' }
        $total=[long]0; $seen=@{}
        foreach ($entry in $archive.Entries) {
            $name=([string]$entry.FullName).Replace('\','/')
            if (-not $name -or $name.StartsWith('/') -or $name.Contains(':') -or $name -match '(^|/)\.{1,2}(/|$)' -or $name.Contains([char]0)) { throw "Archive contains an unsafe path: $name" }
            $key=$name.TrimEnd('/').ToLowerInvariant()
            if ($key -and $seen.ContainsKey($key)) { throw "Archive contains a duplicate path: $name" }
            if ($key) { $seen[$key]=$true }
            $unixType=(([int]$entry.ExternalAttributes -shr 16) -band 0xF000)
            if ($unixType -eq 0xA000) { throw "Archive contains a symbolic link: $name" }
            $total += [long]$entry.Length
            if ($total -gt $MaxExpandedBytes) { throw 'Archive expands beyond the accepted size limit.' }
        }
    } finally { $archive.Dispose() }
    if (Test-Path -LiteralPath $Destination) { throw "Extraction destination already exists: $Destination" }
    New-Item -ItemType Directory -Path $Destination -Force -ErrorAction Stop | Out-Null
    Expand-Archive -LiteralPath $ArchivePath -DestinationPath $Destination -Force -ErrorAction Stop
    foreach ($item in @(Get-ChildItem -LiteralPath $Destination -Force -Recurse -ErrorAction Stop)) {
        if ($item.Attributes -band [IO.FileAttributes]::ReparsePoint) { throw "Extracted archive contains a redirected item: $($item.FullName)" }
    }
}

function Get-WhinsetDownloadDirectory {
    param([Parameter(Mandatory)]$Plan)
    $storage=Get-WhinsetPlanStorage -Plan $Plan
    Initialize-WhinsetStorageProcess -Plan $Plan
    $directory=Join-Path $storage.Artifacts 'downloads'
    Initialize-WhinsetOwnedStorageDirectory -Path $directory -Storage $storage -Role Artifacts
    return $directory
}

function Invoke-WhinsetOfficialDownload {
    param(
        [Parameter(Mandatory)][string]$Uri,
        [Parameter(Mandatory)][string]$Destination,
        [int]$TimeoutSeconds=1800,
        [long]$MinimumBytes=1048576,
        [ValidateRange(1,8)][int]$MaxAttempts=4
    )
    if ($Uri -notmatch '^https://(?:aka\.ms|download\.sysinternals\.com)/') { throw 'Download source is not an approved HTTPS Microsoft endpoint.' }
    [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
    [Net.ServicePointManager]::Expect100Continue = $false
    $partial = $Destination + '.partial'
    $partialMeta = $Destination + '.meta.json'
    $partialValidator = $null
    $parent = Split-Path -Parent $Destination
    if ($parent -and -not (Test-Path -LiteralPath $parent -PathType Container)) { New-Item -ItemType Directory -Path $parent -Force -ErrorAction Stop | Out-Null }
    if ((Test-Path -LiteralPath $Destination -PathType Leaf) -and -not (Test-Path -LiteralPath $partial -PathType Leaf)) {
        Move-Item -LiteralPath $Destination -Destination $partial -Force -ErrorAction Stop | Out-Null
    } elseif (Test-Path -LiteralPath $Destination -PathType Leaf) {
        Remove-Item -LiteralPath $Destination -Force -ErrorAction Stop
    }
    if (Test-Path -LiteralPath $partial -PathType Leaf) {
        if (Test-Path -LiteralPath $partialMeta -PathType Leaf) {
            try {
                $partialValidator = Get-Content -LiteralPath $partialMeta -Raw -ErrorAction Stop | ConvertFrom-Json -ErrorAction Stop
                $hasStrongEtag = ([string]$partialValidator.ETag -and [string]$partialValidator.ETag -notmatch '^W/')
                $hasLastModified = [bool][string]$partialValidator.LastModified
                if ([string]$partialValidator.Uri -ne $Uri -or (-not $hasStrongEtag -and -not $hasLastModified)) { throw 'No matching stable validator for the partial download.' }
            } catch {
                Remove-Item -LiteralPath $partial -Force -ErrorAction SilentlyContinue
                Remove-Item -LiteralPath $partialMeta -Force -ErrorAction SilentlyContinue
                $partialValidator = $null
            }
        } else {
            Remove-Item -LiteralPath $partial -Force -ErrorAction SilentlyContinue
        }
    } elseif (Test-Path -LiteralPath $partialMeta -PathType Leaf) {
        Remove-Item -LiteralPath $partialMeta -Force -ErrorAction SilentlyContinue
    }

    $clock = [Diagnostics.Stopwatch]::StartNew()
    $lastError = 'No download attempt completed.'
    $permanentHttpError = $false
    for ($attempt = 1; $attempt -le $MaxAttempts; $attempt++) {
        $request = $null
        $response = $null
        $responseStream = $null
        $fileStream = $null
        $stopRetries = $false
        try {
            if ($clock.Elapsed.TotalSeconds -ge $TimeoutSeconds) { throw "Download exceeded the $TimeoutSeconds-second time limit." }
            $offset = [long]0
            if (Test-Path -LiteralPath $partial -PathType Leaf) { $offset = [long](Get-Item -LiteralPath $partial -ErrorAction Stop).Length }

            # Redirects are followed hop-by-hop: every hop must be HTTPS and on
            # the approved Microsoft endpoint list, not just the final response.
            $approvedHosts = @('aka.ms','download.sysinternals.com','download.microsoft.com','download.visualstudio.microsoft.com','downsys.microsoft.com')
            $currentUri = $Uri
            $hop = 0
            while ($true) {
                $hop++
                $candidate = [Net.HttpWebRequest]::Create($currentUri)
                $candidate.Method = 'GET'
                $candidate.AllowAutoRedirect = $false
                $candidate.Timeout = 60000
                $candidate.ReadWriteTimeout = 120000
                $candidate.KeepAlive = $false
                $candidate.UserAgent = 'Whinset/3.0.0-beta.2'
                $candidate.AutomaticDecompression = [Net.DecompressionMethods]::None
                $defaultProxy = [Net.WebRequest]::DefaultWebProxy
                if ($null -ne $defaultProxy) { $candidate.Proxy = $defaultProxy }
                if ($offset -gt 0 -and $partialValidator) {
                    $ifRange = [string]$partialValidator.ETag
                    if (-not $ifRange -or $ifRange -match '^W/') { $ifRange = [string]$partialValidator.LastModified }
                    if ($ifRange) { $candidate.Headers['If-Range'] = $ifRange }
                    $candidate.AddRange([long]$offset)
                }
                $hopResponse = $null
                $hopWebException = $null
                try {
                    $response = [Net.HttpWebResponse]$candidate.GetResponse()
                    break
                } catch [Net.WebException] {
                    $hopWebException = $_.Exception
                    if ($hopWebException.Response) { $hopResponse = [Net.HttpWebResponse]$hopWebException.Response }
                }
                $hopStatus = if ($hopResponse) { [int]$hopResponse.StatusCode } else { 0 }
                if ($hopResponse -and $hopStatus -in @(301,302,303,307,308)) {
                    $location = [string]$hopResponse.Headers['Location']
                    $hopResponse.Close()
                    $next = $null
                    if ($location) { try { $next = New-Object Uri([Uri]$currentUri, $location) } catch { $next = $null } }
                    if (-not $next) { $permanentHttpError = $true; throw 'The Microsoft download sent an invalid redirect Location header.' }
                    if ($next.Scheme -ne 'https' -or $next.Host -notin $approvedHosts) { $permanentHttpError = $true; throw "The Microsoft download redirected to an unapproved endpoint at hop $hop : $($next.Host)" }
                    if ($hop -gt 10) { $permanentHttpError = $true; throw 'The Microsoft download exceeded 10 redirect hops.' }
                    $currentUri = $next.AbsoluteUri
                    continue
                }
                if ($hopResponse) { $hopResponse.Close() }
                throw $hopWebException
            }
            $finalHost = [string]$response.ResponseUri.Host
            if ($response.ResponseUri.Scheme -ne 'https' -or $finalHost -notin @('aka.ms','download.sysinternals.com','download.microsoft.com','download.visualstudio.microsoft.com')) {
                throw "The approved Microsoft download redirected to an unapproved endpoint: $($response.ResponseUri.Host)"
            }
            $status = [int]$response.StatusCode
            $responseEtag = [string]$response.Headers['ETag']
            $responseLastModified = [string]$response.Headers['Last-Modified']
            if ($offset -gt 0 -and $status -eq 206) {
                $validatorMatches = $false
                if ($partialValidator.ETag -and ([string]$partialValidator.ETag -notmatch '^W/') -and $responseEtag) { $validatorMatches = ($responseEtag -ceq [string]$partialValidator.ETag) }
                elseif ($partialValidator.LastModified -and $responseLastModified) { $validatorMatches = ($responseLastModified -ceq [string]$partialValidator.LastModified) }
                if (-not $validatorMatches) {
                    Remove-Item -LiteralPath $partial -Force -ErrorAction SilentlyContinue
                    Remove-Item -LiteralPath $partialMeta -Force -ErrorAction SilentlyContinue
                    $partialValidator = $null
                    throw 'The Microsoft download changed between attempts; the partial file was discarded and will restart safely.'
                }
            }
            if ($responseEtag -or $responseLastModified) {
                $partialValidator = [pscustomobject]@{ Uri=$Uri; ETag=$responseEtag; LastModified=$responseLastModified }
                $metaJson = ConvertTo-Json -InputObject $partialValidator -Compress -Depth 3
                [IO.File]::WriteAllText($partialMeta,$metaJson,[Text.UTF8Encoding]::new($false))
            } else {
                $partialValidator = $null
                if (Test-Path -LiteralPath $partialMeta -PathType Leaf) { Remove-Item -LiteralPath $partialMeta -Force -ErrorAction SilentlyContinue }
            }
            $append = $false
            $expectedTotal = [long]-1
            if ($status -eq 206) {
                $rangeHeader = [string]$response.Headers['Content-Range']
                $rangeMatch = [regex]::Match($rangeHeader,'(?i)^bytes\s+(\d+)-(\d+)/(\d+|\*)$')
                if (-not $rangeMatch.Success -or [long]$rangeMatch.Groups[1].Value -ne $offset) {
                    if (Test-Path -LiteralPath $partial -PathType Leaf) { Remove-Item -LiteralPath $partial -Force -ErrorAction SilentlyContinue }
                    if (Test-Path -LiteralPath $partialMeta -PathType Leaf) { Remove-Item -LiteralPath $partialMeta -Force -ErrorAction SilentlyContinue }
                    $partialValidator = $null
                    throw "The server returned an invalid byte range while resuming the download: $rangeHeader"
                }
                $declaredStart = [long]$rangeMatch.Groups[1].Value
                $declaredEnd = [long]$rangeMatch.Groups[2].Value
                if ($response.ContentLength -ge 0 -and $declaredEnd -ne ($declaredStart + [long]$response.ContentLength - 1)) {
                    if (Test-Path -LiteralPath $partial -PathType Leaf) { Remove-Item -LiteralPath $partial -Force -ErrorAction SilentlyContinue }
                    if (Test-Path -LiteralPath $partialMeta -PathType Leaf) { Remove-Item -LiteralPath $partialMeta -Force -ErrorAction SilentlyContinue }
                    $partialValidator = $null
                    throw "The resumed byte range end does not match the response body length ($rangeHeader; Content-Length $($response.ContentLength))."
                }
                if ($rangeMatch.Groups[3].Value -ne '*') {
                    $declaredTotal = [long]$rangeMatch.Groups[3].Value
                    if ($declaredTotal -le $declaredEnd) {
                        if (Test-Path -LiteralPath $partial -PathType Leaf) { Remove-Item -LiteralPath $partial -Force -ErrorAction SilentlyContinue }
                        if (Test-Path -LiteralPath $partialMeta -PathType Leaf) { Remove-Item -LiteralPath $partialMeta -Force -ErrorAction SilentlyContinue }
                        $partialValidator = $null
                        throw "The resumed Content-Range total ($declaredTotal) is inconsistent with the served window."
                    }
                    $expectedTotal = $declaredTotal
                }
                elseif ($response.ContentLength -ge 0) { $expectedTotal = $offset + [long]$response.ContentLength }
                $append = ($offset -gt 0)
            } elseif ($status -eq 200) {
                $expectedTotal = [long]$response.ContentLength
                $append = $false
            } else {
                throw "Unexpected HTTP status $status while downloading the approved Microsoft file."
            }

            $responseStream = $response.GetResponseStream()
            $mode = if ($append) { [IO.FileMode]::Append } else { [IO.FileMode]::Create }
            $fileStream = [IO.FileStream]::new($partial,$mode,[IO.FileAccess]::Write,[IO.FileShare]::None,1048576,[IO.FileOptions]::SequentialScan)
            $buffer = New-Object byte[] 1048576
            while (($read = $responseStream.Read($buffer,0,$buffer.Length)) -gt 0) {
                $fileStream.Write($buffer,0,$read)
                if ($clock.Elapsed.TotalSeconds -ge $TimeoutSeconds) { throw "Download exceeded the $TimeoutSeconds-second time limit." }
            }
            $fileStream.Flush()
            $fileStream.Dispose(); $fileStream = $null
            $actualBytes = [long](Get-Item -LiteralPath $partial -ErrorAction Stop).Length
            if ($expectedTotal -ge 0 -and $actualBytes -ne $expectedTotal) {
                throw "The download ended early ($actualBytes of $expectedTotal bytes); Whinset will resume it."
            }
            if ($actualBytes -lt $MinimumBytes) { throw "The downloaded file is unexpectedly small ($actualBytes bytes; minimum $MinimumBytes)." }
            if ([IO.Path]::GetExtension($Destination) -ieq '.zip') {
                Add-Type -AssemblyName System.IO.Compression.FileSystem -ErrorAction Stop
                $zipCheck = [IO.Compression.ZipFile]::OpenRead($partial)
                try { if ($zipCheck.Entries.Count -eq 0) { throw 'The downloaded ZIP archive is empty.' } }
                finally { $zipCheck.Dispose() }
            }
            if (Test-Path -LiteralPath $Destination -PathType Leaf) { Remove-Item -LiteralPath $Destination -Force -ErrorAction Stop }
            Move-Item -LiteralPath $partial -Destination $Destination -Force -ErrorAction Stop | Out-Null
            if (Test-Path -LiteralPath $partialMeta -PathType Leaf) { Remove-Item -LiteralPath $partialMeta -Force -ErrorAction SilentlyContinue }
            Write-Verbose ("Download completed via HTTP range/resume ({0} bytes)." -f $actualBytes)
            return
        } catch {
            $lastError = $_.Exception.Message
            $webResponse = $null
            if ($_.Exception -is [Net.WebException]) { $webResponse = $_.Exception.Response }
            if ($webResponse) {
                try {
                    $httpCode = [int]$webResponse.StatusCode
                    if ($httpCode -eq 416) {
                        $rangeHeader = [string]$webResponse.Headers['Content-Range']
                        $rangeMatch = [regex]::Match($rangeHeader,'(?i)^bytes\s+\*/(\d+)$')
                        $partialBytes = if (Test-Path -LiteralPath $partial -PathType Leaf) { [long](Get-Item -LiteralPath $partial).Length } else { [long]0 }
                        $validatorMatches = $false
                        $rangeEtag = [string]$webResponse.Headers['ETag']
                        $rangeLastModified = [string]$webResponse.Headers['Last-Modified']
                        if ($partialValidator.ETag -and ([string]$partialValidator.ETag -notmatch '^W/') -and $rangeEtag) { $validatorMatches = ($rangeEtag -ceq [string]$partialValidator.ETag) }
                        elseif ($partialValidator.LastModified -and $rangeLastModified) { $validatorMatches = ($rangeLastModified -ceq [string]$partialValidator.LastModified) }
                        if ($rangeMatch.Success -and $validatorMatches -and $partialBytes -eq [long]$rangeMatch.Groups[1].Value -and $partialBytes -ge $MinimumBytes) {
                            $retainedZipValid = $true
                            if ([IO.Path]::GetExtension($Destination) -ieq '.zip') {
                                try {
                                    Add-Type -AssemblyName System.IO.Compression.FileSystem -ErrorAction Stop
                                    $zipCheck = [IO.Compression.ZipFile]::OpenRead($partial)
                                    try { if ($zipCheck.Entries.Count -eq 0) { $retainedZipValid = $false } }
                                    finally { $zipCheck.Dispose() }
                                } catch { $retainedZipValid = $false }
                            }
                            if ($retainedZipValid) {
                                if (Test-Path -LiteralPath $Destination -PathType Leaf) { Remove-Item -LiteralPath $Destination -Force -ErrorAction Stop }
                                Move-Item -LiteralPath $partial -Destination $Destination -Force -ErrorAction Stop | Out-Null
                                if (Test-Path -LiteralPath $partialMeta -PathType Leaf) { Remove-Item -LiteralPath $partialMeta -Force -ErrorAction SilentlyContinue }
                                Write-Verbose ("Download completed from a retained partial file ({0} bytes)." -f $partialBytes)
                                return
                            }
                            $lastError = 'The retained ZIP is incomplete; restarting the download from byte zero.'
                        }
                        if (Test-Path -LiteralPath $partial -PathType Leaf) { Remove-Item -LiteralPath $partial -Force -ErrorAction SilentlyContinue }
                        if (Test-Path -LiteralPath $partialMeta -PathType Leaf) { Remove-Item -LiteralPath $partialMeta -Force -ErrorAction SilentlyContinue }
                        $partialValidator = $null
                    } elseif ($httpCode -ge 400 -and $httpCode -lt 500 -and $httpCode -notin @(408,429)) {
                        $permanentHttpError = $true
                        $stopRetries = $true
                    }
                } finally { $webResponse.Dispose() }
            }
            Write-Verbose ("Microsoft download attempt {0}/{1} failed: {2}" -f $attempt,$MaxAttempts,$lastError)
        } finally {
            if ($fileStream) { $fileStream.Dispose() }
            if ($responseStream) { $responseStream.Dispose() }
            if ($response) { $response.Dispose() }
        }
        if ($stopRetries -or $permanentHttpError -or $attempt -ge $MaxAttempts -or $clock.Elapsed.TotalSeconds -ge $TimeoutSeconds) { break }
        Start-Sleep -Seconds ([Math]::Min(12,[int][Math]::Pow(2,$attempt)))
    }

    $partialBytes = [long]0
    if (Test-Path -LiteralPath $partial -PathType Leaf) { $partialBytes = [long](Get-Item -LiteralPath $partial).Length }
    throw "Microsoft download failed after $MaxAttempts attempts; $partialBytes partial bytes were retained at $partial for the next run. Last error: $lastError"
}
function Test-WhinsetJdk21Home {
    param([Parameter(Mandatory)][string]$Path)
    $release=Join-Path $Path 'release'; $java=Join-Path $Path 'bin\java.exe'
    if (-not (Test-Path -LiteralPath $release -PathType Leaf) -or -not (Test-Path -LiteralPath $java -PathType Leaf)) { return $false }
    return ([IO.File]::ReadAllText($release) -match '(?m)^JAVA_VERSION="21(?:[.+"]|$)')
}

function Test-WhinsetNeedsManagedJava21Copy {
    param([Parameter(Mandatory)][string]$PackageKey,[Parameter(Mandatory)]$Storage)
    if ($PackageKey -ne 'OpenJDK21' -or -not $Storage.Enabled -or $Storage.Layout -ne 'SplitRoots') { return $false }
    $target=Get-WhinsetPackageLocation -Key 'OpenJDK21' -Storage $Storage
    if (-not $target) { return $true }
    try { return (-not (Test-WhinsetJdk21Home -Path $target)) } catch { return $true }
}

function Install-WhinsetOpenJdk21Portable {
    param([Parameter(Mandatory)]$Plan,[Parameter(Mandatory)]$Storage)
    Initialize-WhinsetStorageProcess -Plan $Plan -PackageKey OpenJDK21
    $target=Get-WhinsetPackageLocation -Key 'OpenJDK21' -Storage $Storage
    if (-not $target) { return (New-WhinsetOperationResult -Status 'Failed' -Error 'The D-drive OpenJDK destination is not configured.') }
    Assert-WhinsetManagedDirectory -Path $target -Storage $Storage -Role Apps
    if (Test-Path -LiteralPath $target -PathType Container) { [void](Assert-WhinsetStoragePath -Path $target -RequireExisting) }
    if (Test-WhinsetJdk21Home -Path $target) {
        return (New-WhinsetOperationResult -Status 'AlreadyInstalled' -Detail "Microsoft OpenJDK 21 already works at $target; existing files were preserved." -Phase Complete -InstallationStatus Existing -VerificationStatus Passed -RecoveryData @{ JavaHome=$target; Source='Microsoft official ZIP' })
    }
    if (Test-Path -LiteralPath $target) { return (New-WhinsetOperationResult -Status 'Failed' -Error "The OpenJDK destination already exists but is not a verified JDK; it was left untouched: $target") }
    $downloadRoot=Get-WhinsetDownloadDirectory -Plan $Plan
    $version='21.0.13.1-1'
    $arch=if ($env:PROCESSOR_ARCHITECTURE -eq 'ARM64' -or $env:PROCESSOR_ARCHITEW6432 -eq 'ARM64') { 'aarch64' } else { 'x64' }
    $file="microsoft-jdk-$version-windows-$arch.zip"
    $uri="https://aka.ms/download-jdk/$file"
    $checksumUri="$uri.sha256sum.txt"
    $archive=Join-Path $downloadRoot $file
    $checksumFile=Join-Path $downloadRoot ($file+'.sha256sum.txt')
    Invoke-WhinsetOfficialDownload -Uri $checksumUri -Destination $checksumFile -TimeoutSeconds 120 -MinimumBytes 1
    $checksumText=[IO.File]::ReadAllText($checksumFile)
    $checksumMatch=[regex]::Match($checksumText,'(?i)\b([a-f0-9]{64})\b')
    if (-not $checksumMatch.Success) { throw 'Microsoft OpenJDK checksum sidecar did not contain a SHA-256 value.' }
    $expected=$checksumMatch.Groups[1].Value.ToLowerInvariant()
    if (-not (Test-Path -LiteralPath $archive) -or (Get-FileHash -LiteralPath $archive -Algorithm SHA256).Hash.ToLowerInvariant() -cne $expected) {
        if (Test-Path -LiteralPath $archive) { Remove-Item -LiteralPath $archive -Force }
        Invoke-WhinsetOfficialDownload -Uri $uri -Destination $archive -TimeoutSeconds 1800
    }
    $actual=(Get-FileHash -LiteralPath $archive -Algorithm SHA256).Hash.ToLowerInvariant()
    if ($actual -cne $expected) { throw 'Microsoft OpenJDK ZIP SHA-256 verification failed; the archive was not extracted.' }
    $stage=Join-Path $Storage.Temp ('openjdk21-'+[guid]::NewGuid().ToString('N'))
    $targetInstalledThisRun=$false
    $targetVerified=$false
    try {
        Assert-WhinsetManagedDirectory -Path $stage -Storage $Storage -Role Temp
        Expand-WhinsetSafeZipArchive -ArchivePath $archive -Destination $stage -MaxEntries 20000 -MaxExpandedBytes 2147483648
        $homes=@(Get-ChildItem -LiteralPath $stage -Filter release -File -Recurse -ErrorAction Stop | Where-Object { Test-Path -LiteralPath (Join-Path $_.DirectoryName 'bin\java.exe') -PathType Leaf } | ForEach-Object { $_.DirectoryName })
        if ($homes.Count -ne 1 -or -not (Test-WhinsetJdk21Home -Path $homes[0])) { throw 'The Microsoft OpenJDK archive did not contain one valid Java 21 runtime.' }
        Assert-WhinsetManagedDirectory -Path $target -Storage $Storage -Role Apps
        Move-Item -LiteralPath $homes[0] -Destination $target -ErrorAction Stop | Out-Null
        $targetInstalledThisRun=$true
        if (-not (Test-WhinsetJdk21Home -Path $target)) { throw 'OpenJDK 21 failed its post-extraction directory check.' }
        $java=Invoke-WhinsetExternalCommand -FilePath (Join-Path $target 'bin\java.exe') -ArgumentList @('-version') -TimeoutSeconds 30
        if (-not $java.Success) { throw "OpenJDK 21 java.exe did not run: $($java.Error) $($java.Output)" }
        $targetVerified=$true
        return (New-WhinsetOperationResult -Status 'Succeeded' -Detail "Microsoft OpenJDK 21 installed and verified at $target." -Phase Complete -InstallationStatus Installed -VerificationStatus Passed -RecoveryData @{ JavaHome=$target; DownloadUri=$uri; Sha256=$actual; Version=$version })
    } catch {
        if ($targetInstalledThisRun -and -not $targetVerified -and (Test-Path -LiteralPath $target -PathType Container)) { Remove-Item -LiteralPath $target -Recurse -Force -ErrorAction SilentlyContinue }
        throw
    } finally {
        if (Test-Path -LiteralPath $stage) { Remove-Item -LiteralPath $stage -Recurse -Force -ErrorAction SilentlyContinue }
    }
}

function Test-WhinsetSysinternalsDirectory {
    param([Parameter(Mandatory)][string]$Path)
    if (-not (Test-Path -LiteralPath $Path -PathType Container)) { return $false }
    $executables=@(Get-ChildItem -LiteralPath $Path -Filter '*.exe' -File -Recurse -ErrorAction SilentlyContinue)
    if ($executables.Count -lt 40) { return $false }
    $binaries=@(Get-ChildItem -LiteralPath $Path -File -Recurse -ErrorAction SilentlyContinue | Where-Object { $_.Extension -in @('.exe','.dll','.sys','.cpl','.ocx') })
    $names=@($executables | ForEach-Object { $_.Name })
    foreach ($pattern in @('(?i)^procexp(64|64a)?\.exe$','(?i)^procmon(64|64a)?\.exe$','(?i)^autoruns(64|64a)?\.exe$','(?i)^psexec(64|64a)?\.exe$','(?i)^sigcheck(64|64a)?\.exe$')) {
        if (-not ($names | Where-Object { $_ -match $pattern })) { return $false }
    }
    foreach ($executable in $binaries) {
        $signature=Get-AuthenticodeSignature -LiteralPath $executable.FullName
        if ($signature.Status -ne 'Valid' -or -not $signature.SignerCertificate -or -not (Test-WhinsetMicrosoftSignerSubject -Subject $signature.SignerCertificate.Subject)) { return $false }
    }
    return $true
}

function Install-WhinsetSysinternalsPortable {
    param([Parameter(Mandatory)]$Plan,[Parameter(Mandatory)]$Storage)
    Initialize-WhinsetStorageProcess -Plan $Plan -PackageKey SysinternalsSuite
    $target=Get-WhinsetPackageLocation -Key 'SysinternalsSuite' -Storage $Storage
    if (-not $target) { return (New-WhinsetOperationResult -Status 'Failed' -Error 'The D-drive Sysinternals destination is not configured.') }
    Assert-WhinsetManagedDirectory -Path $target -Storage $Storage -Role Apps
    if (Test-Path -LiteralPath $target -PathType Container) { [void](Assert-WhinsetStoragePath -Path $target -RequireExisting) }
    if (Test-WhinsetSysinternalsDirectory -Path $target) {
        [void](Add-WhinsetUserPathEntry -PathEntry $target)
        return (New-WhinsetOperationResult -Status 'AlreadyInstalled' -Detail "The existing Microsoft-signed Sysinternals Suite was preserved at $target." -Phase Complete -InstallationStatus Existing -VerificationStatus Passed)
    }
    if (Test-Path -LiteralPath $target) { return (New-WhinsetOperationResult -Status 'Failed' -Error "The Sysinternals destination already exists but is not a verified suite; it was left untouched: $target") }
    $downloadRoot=Get-WhinsetDownloadDirectory -Plan $Plan
    $archive=Join-Path $downloadRoot 'SysinternalsSuite.zip'
    $uri='https://download.sysinternals.com/files/SysinternalsSuite.zip'
    Invoke-WhinsetOfficialDownload -Uri $uri -Destination $archive -TimeoutSeconds 1800 -MinimumBytes 67108864 -MaxAttempts 5
    $stage=Join-Path $Storage.Temp ('sysinternals-'+[guid]::NewGuid().ToString('N'))
    $targetInstalledThisRun = $false
    $targetVerified = $false
    try {
        Assert-WhinsetManagedDirectory -Path $stage -Storage $Storage -Role Temp
        Expand-WhinsetSafeZipArchive -ArchivePath $archive -Destination $stage -MaxEntries 2000 -MaxExpandedBytes 1073741824
        if (-not (Test-WhinsetSysinternalsDirectory -Path $stage)) { throw 'The official Sysinternals archive did not pass Microsoft Authenticode checks for the complete executable set.' }
        Assert-WhinsetManagedDirectory -Path $target -Storage $Storage -Role Apps
        Move-Item -LiteralPath $stage -Destination $target -ErrorAction Stop | Out-Null
        $targetInstalledThisRun = $true
        if (-not (Test-WhinsetSysinternalsDirectory -Path $target)) { throw 'Sysinternals Suite failed its post-install Microsoft signature verification.' }
        $targetVerified = $true
        [void](Add-WhinsetUserPathEntry -PathEntry $target)
        return (New-WhinsetOperationResult -Status 'Succeeded' -Detail "Sysinternals Suite installed from Microsoft's official HTTPS archive; all executable and library signatures verified at $target." -Phase Complete -InstallationStatus Installed -VerificationStatus Passed -RecoveryData @{ InstallPath=$target; DownloadUri=$uri; ExecutableCount=@(Get-ChildItem -LiteralPath $target -Filter '*.exe' -File -Recurse).Count; BinaryCount=@(Get-ChildItem -LiteralPath $target -File -Recurse | Where-Object { $_.Extension -in @('.exe','.dll','.sys','.cpl','.ocx') }).Count; Trust='Microsoft Authenticode signatures' })
    } catch {
        if (-not $targetVerified) {
            if ($targetInstalledThisRun -and (Test-Path -LiteralPath $target -PathType Container)) { Remove-Item -LiteralPath $target -Recurse -Force -ErrorAction SilentlyContinue }
            if (Test-Path -LiteralPath $archive -PathType Leaf) { Remove-Item -LiteralPath $archive -Force -ErrorAction SilentlyContinue }
        }
        throw
    } finally {
        if (Test-Path -LiteralPath $stage) { Remove-Item -LiteralPath $stage -Recurse -Force -ErrorAction SilentlyContinue }
    }
}

function Invoke-WhinsetPackageOperation {
    param(
        [Parameter(Mandatory)]$Plan,
        [Parameter(Mandatory)]$State,
        [Parameter(Mandatory)]$Operation,
        [Parameter(Mandatory)]$Paths
    )
    $storage=Get-WhinsetPlanStorage -Plan $Plan
    $split=($storage.Enabled -and $storage.Layout -eq 'SplitRoots')
    if($split -and [string](Get-WhinsetStorageValue $Operation 'PlannedAction' '') -eq 'none' -and $Operation.Action -ne 'none' -and $Operation.PackageKey -notin @('OpenJDK21','SysinternalsSuite')){return (New-WhinsetOperationResult -Status 'Failed' -Error 'The existing application changed during setup. Run Whinset again to refresh this item.')}
    if ($Operation.Action -eq 'none' -and -not $split) { return (New-WhinsetOperationResult -Status 'AlreadyInstalled' -Detail 'Detected by the plan; no installer was started.' -ExitCode 0) }
    if ($Operation.Action -eq 'fail-review' -and -not ($split -and $Operation.PackageKey -in @('OpenJDK21','SysinternalsSuite'))) { return (New-WhinsetOperationResult -Status 'Failed' -Error 'The existing installation could not be identified. This item was left unchanged.') }
    if ($Operation.Action -eq 'fail-conflict') { return (New-WhinsetOperationResult -Status 'Failed' -Error 'Installed version differs from the pinned request. Resolve manually; no upgrade or downgrade was attempted.') }
    $package = [pscustomobject][ordered]@{
        Key = $Operation.PackageKey
        Id = $Operation.PackageId
        Source = $Operation.Source
        Architecture = $Operation.Architecture
        Scope = $Operation.Scope
        Version = $Operation.Version
        VersionPolicy = $Operation.VersionPolicy
    }
    if ($split -and $package.Key -eq 'OpenJDK21') {
        # The WinGet MSI uses the vendor's system install location. In split-root
        # mode use Microsoft's checksum-published ZIP so Java stays on D:.
        return (Install-WhinsetOpenJdk21Portable -Plan $Plan -Storage $storage)
    }
    if ($split -and $package.Key -eq 'SysinternalsSuite') {
        # The WinGet manifest points at a rolling ZIP whose hash can lag the
        # vendor file. Use the official archive and verify every executable's
        # Microsoft Authenticode signature instead of bypassing WinGet hashing.
        return (Install-WhinsetSysinternalsPortable -Plan $Plan -Storage $storage)
    }
    if ($split) { Assert-WhinsetStorageBindings -Storage $storage }
    $probe = Test-WhinsetPackageInstalled -Package $package -AcceptAgreements
    if ($split) {
        $observation=Get-WhinsetPackageDiscovery -Package $package -Storage $storage -Probe $probe
        if ($observation.Status -eq 'Installed' -and $observation.Reusable) {
            $record=Get-WhinsetOperationRecord -State $State -OperationId $Operation.Id
            $requested=Get-WhinsetPackageLocation -Key $package.Key -Storage $storage
            if ($requested -and $record -and $record.Attempts -gt 0 -and $Operation.Action -ne 'none') { Assert-WhinsetPackageLocation -Key $package.Key -Location $requested -Storage $storage }
            return (New-WhinsetOperationResult -Status 'AlreadyInstalled' -Detail 'Existing application found and kept at its current location.' -ExitCode 0 -RecoveryData (New-WhinsetDiscoveryRecovery -Discovery $observation))
        }
        if ($observation.Status -ne 'Missing') { return (New-WhinsetOperationResult -Status 'Failed' -Error $observation.Detail -RecoveryData (New-WhinsetDiscoveryRecovery -Discovery $observation)) }
        if ($Operation.Action -eq 'none') { return (New-WhinsetOperationResult -Status 'Failed' -Error 'The existing application disappeared during setup. Run Whinset again to refresh this item.') }
    }
    if ($probe.Installed) {
        if ($package.VersionPolicy -eq 'pinned' -and -not $probe.VersionVerified) {
            return (New-WhinsetOperationResult -Status 'Failed' -Error "Installed package exists but the pinned version $($package.Version) could not be verified. No change was made." -ExitCode $probe.ExitCode)
        }
        $existingStorage = Get-WhinsetPlanStorage -Plan $Plan
        $existingTarget = Get-WhinsetPackageLocation -Key $package.Key -Storage $existingStorage
        $record = Get-WhinsetOperationRecord -State $State -OperationId $Operation.Id
        if ($existingTarget -and $record -and $record.Attempts -gt 0) { Assert-WhinsetPackageLocation -Key $package.Key -Location $existingTarget -Storage $existingStorage }
        return (New-WhinsetOperationResult -Status 'AlreadyInstalled' -Detail 'Verified through exact WinGet identity before installation.' -ExitCode 0)
    }
    if ($probe.Error) {
        return (New-WhinsetOperationResult -Status 'Failed' -Error $probe.Error -ExitCode $probe.ExitCode)
    }
    $storage = Get-WhinsetPlanStorage -Plan $Plan
    $installLocation = Get-WhinsetPackageLocation -Key $package.Key -Storage $storage
    if ($storage.Enabled -and -not $installLocation -and -not $split) {
        # Legacy DataRoot callers retain their explicit strict policy.
        if (-not [bool](Get-WhinsetStorageValue $Plan.Request 'AllowSystemInstall' $false)) { return (New-WhinsetOperationResult -Status 'Blocked' -Error "No supported non-system installation location is available for $($package.Key). This item was not installed.") }
    }
    if ($storage.Enabled) {
        Initialize-WhinsetStorageProcess -Plan $Plan
        if ($installLocation) { $role=if($package.Key -eq 'Rustup'){'Tools'}else{'Apps'}; Initialize-WhinsetOwnedStorageDirectory -Path $installLocation -Storage $storage -Role $role }
    }
    $maxAttempts = [int]$Plan.Execution.MaxAttempts
    $timeout = [int]$Plan.Execution.InstallTimeoutSeconds
    $lastError = ''
    $lastErrorDetails=$null
    $lastExitCode=$null
    $sourceRefreshAttempted=$false
    $sourceRefreshDetails=$null
    for ($attempt = 1; $attempt -le $maxAttempts; $attempt++) {
        if ($attempt -gt 1) {
            $recheck = Test-WhinsetPackageInstalled -Package $package -AcceptAgreements
            if ($split) {
                $retryObservation=Get-WhinsetPackageDiscovery -Package $package -Storage $storage -Probe $recheck
                if ($retryObservation.Status -eq 'Installed' -and $retryObservation.Reusable -and (-not $installLocation -or $retryObservation.DirectoryCompliance -in @('Compliant','Exception'))) {
                    if ($installLocation) { Assert-WhinsetPackageLocation -Key $package.Key -Location $installLocation -Storage $storage }
                    return (New-WhinsetOperationResult -Status 'AlreadyInstalled' -Detail 'Live identity and location confirmed after the previous attempt; no duplicate installer was started.' -ExitCode 0 -RecoveryData (New-WhinsetDiscoveryRecovery -Discovery $retryObservation -ManagedInstallation))
                }
                if ($retryObservation.Status -ne 'Missing') { return (New-WhinsetOperationResult -Status 'Failed' -Error 'The previous attempt left uncertain or conflicting application state; inspect it before retrying.' -RecoveryData (New-WhinsetDiscoveryRecovery -Discovery $retryObservation)) }
            }
            if ($recheck.Installed -and ($package.VersionPolicy -ne 'pinned' -or $recheck.VersionVerified)) {
                if ($installLocation) { Assert-WhinsetPackageLocation -Key $package.Key -Location $installLocation -Storage $storage }
                return (New-WhinsetOperationResult -Status 'AlreadyInstalled' -Detail 'Verified after an interrupted installer attempt; no duplicate install was started.' -ExitCode 0)
            }
            if ($recheck.Error) { return (New-WhinsetOperationResult -Status 'Failed' -Error $recheck.Error -ExitCode $recheck.ExitCode) }
            Set-WhinsetOperationRecord -State $State -OperationId $Operation.Id -Status 'Running' -Detail "Retry attempt $attempt of $maxAttempts" -IncrementAttempt
            Save-WhinsetRunState -State $State -Paths $Paths
        }
        Write-WhinsetRunEvent -RunDirectory $Paths.RunDirectory -Type 'install.start' -Data @{ OperationId=$Operation.Id; Package=$Operation.PackageId; Source=$Operation.Source; Attempt=$attempt; InstallLocation=$installLocation; LocationPolicy=$(if($installLocation){'Requested'}else{'VendorManaged'}) }
        # WinGet exposes no install percentage; report an indeterminate stage instead of a fabricated number.
        Write-WhinsetEvent -Name 'package.progress' -RunId $State.RunId -Phase 'Installation' -Data @{ OperationId=$Operation.Id; PackageKey=$Operation.PackageKey; Stage='Installing'; Attempt=$attempt; MaxAttempts=$maxAttempts } -Progress ([ordered]@{ Indeterminate = $true })
        try {
            $result = Invoke-WhinsetExternalCommand -FilePath 'winget.exe' -ArgumentList (Get-WhinsetWingetInstallArguments -Package $package -InstallLocation $installLocation) -TimeoutSeconds $timeout
        } catch {
            $lastError = $_.Exception.Message
            $lastErrorDetails=ConvertTo-WhinsetErrorDetails -ErrorRecord $_ -Phase Installation
            Write-WhinsetRunEvent -RunDirectory $Paths.RunDirectory -Type 'install.exception' -Data @{ OperationId=$Operation.Id; Attempt=$attempt; Error=$lastError; ErrorDetails=$lastErrorDetails }
            if ($sourceRefreshAttempted) { break }
            if ($attempt -lt $maxAttempts) { Start-Sleep -Seconds ([Math]::Min(10, $attempt * 3)) }
            continue
        }
        $combined = "$($result.Output)`n$($result.Error)".Trim()
        $lastExitCode=$result.ExitCode
        if ($combined.Length -gt 12000) { $combined = $combined.Substring(0,12000) + '...[truncated]' }
        Write-WhinsetRunEvent -RunDirectory $Paths.RunDirectory -Type 'install.end' -Data @{ OperationId=$Operation.Id; Attempt=$attempt; ExitCode=$result.ExitCode; TimedOut=$result.TimedOut; Output=$combined }
        if (Test-WhinsetWingetRebootCode -ExitCode $result.ExitCode) {
            return (New-WhinsetOperationResult -Status 'AwaitingReboot' -Detail "WinGet requested a restart (exit $($result.ExitCode))." -ExitCode $result.ExitCode -RebootRequired -Phase Installation -InstallationStatus Unknown -VerificationStatus NotRun)
        }
        if ($result.TimedOut) {
            return (New-WhinsetOperationResult -Status 'Failed' -Error 'Installer timed out. No later installer will be started until you inspect running processes and retry.' -ExitCode $result.ExitCode -StopAll -Phase Installation -InstallationStatus Unknown -VerificationStatus NotRun -ErrorDetails ([pscustomobject]@{Message='Installer timed out.';Command='winget.exe';Arguments=(Get-WhinsetWingetInstallArguments -Package $package -InstallLocation $installLocation);ExitCode=$result.ExitCode;Output=$result.Output;ErrorOutput=$result.Error}))
        }
        if ($result.Success -or [int]$result.ExitCode -in @(-1978335135,-1978335189)) {
            $installationStatus='Unknown'
            $actual=$null
            try {
                $verified = Test-WhinsetPackageInstalled -Package $package -AcceptAgreements
                if ($verified.Installed) { $installationStatus='Installed' }
                if ($verified.Installed -and ($package.VersionPolicy -ne 'pinned' -or $verified.VersionVerified)) {
                    if ($installLocation) { Assert-WhinsetPackageLocation -Key $package.Key -Location $installLocation -Storage $storage }
                    if ($split) {
                        $actual=Get-WhinsetPackageDiscovery -Package $package -Storage $storage -Probe $verified
                        if ($actual.Status -ne 'Installed' -or ($installLocation -and $actual.DirectoryCompliance -notin @('Compliant','Exception'))) { throw 'Installer returned success but live identity or requested actual location was not verified.' }
                    }
                    return (New-WhinsetOperationResult -Status 'Succeeded' -Detail $(if($installLocation){'Installed and verified through exact WinGet identity and requested actual location.'}else{'Installed and verified through exact WinGet identity; installation location is vendor-managed.'}) -ExitCode $result.ExitCode -Phase Complete -InstallationStatus Installed -VerificationStatus Passed -RecoveryData $(if($actual){New-WhinsetDiscoveryRecovery -Discovery $actual -ManagedInstallation}else{$null}))
                }
                throw "Installer exited but exact package verification failed. $($verified.Error)"
            } catch {
                # A completed installer is never run again just because discovery
                # failed. The next normal run inspects the actual system afresh.
                return (New-WhinsetOperationResult -Status Failed -Error $_.Exception.Message -ExitCode $result.ExitCode -Phase Verification -InstallationStatus $installationStatus -VerificationStatus Failed -ErrorDetails $_ -RecoveryData $(if($actual){New-WhinsetDiscoveryRecovery -Discovery $actual -ManagedInstallation}else{$null}))
            }
        } else {
            $lastError = "WinGet exit $($result.ExitCode): $combined"
            $lastErrorDetails=[pscustomobject]@{Message=$lastError;Command='winget.exe';Arguments=(Get-WhinsetWingetInstallArguments -Package $package -InstallLocation $installLocation);ExitCode=$result.ExitCode;Output=$result.Output;ErrorOutput=$result.Error}
            if ([int]$result.ExitCode -eq -1978335215) {
                # A rolling vendor URL can change before the local catalog does.
                # Refresh its existing source once, without bypassing the hash.
                $lastError='下载文件与软件源的校验信息不一致，当前软件未完成安装。'
                if ($sourceRefreshAttempted) { $lastError='刷新软件源后，下载文件的校验仍未通过，当前软件未完成安装。' }
                $lastErrorDetails.Message=$lastError
                if ($sourceRefreshAttempted -or $package.Source -ne 'winget' -or $attempt -ge $maxAttempts) { break }
                $sourceRefreshAttempted=$true
                $refreshArguments=@('source','update','--name','winget','--disable-interactivity')
                Write-WhinsetRunEvent -RunDirectory $Paths.RunDirectory -Type 'source.refresh.start' -Data @{OperationId=$Operation.Id;Source='winget';Reason='InstallerHashMismatch';Attempt=$attempt}
                if ($env:WHINSET_PROGRESS -eq '1') { Write-Host (([string](Get-WhinsetStorageValue $Operation 'Name' $package.Key))+' · 正在刷新软件源后重试') }
                try {
                    $refresh=Invoke-WhinsetExternalCommand -FilePath 'winget.exe' -ArgumentList $refreshArguments -TimeoutSeconds 120
                    $sourceRefreshDetails=[pscustomobject]@{Command='winget.exe';Arguments=$refreshArguments;Success=[bool]$refresh.Success;ExitCode=$refresh.ExitCode;TimedOut=[bool]$refresh.TimedOut;Output=$refresh.Output;ErrorOutput=$refresh.Error;ErrorDetails=$null}
                    Write-WhinsetRunEvent -RunDirectory $Paths.RunDirectory -Type 'source.refresh.end' -Data @{OperationId=$Operation.Id;Source='winget';Success=[bool]$refresh.Success;ExitCode=$refresh.ExitCode;TimedOut=[bool]$refresh.TimedOut;Output=$refresh.Output;ErrorOutput=$refresh.Error}
                    if (-not $refresh.Success -or $refresh.TimedOut) {
                        $lastError=if($refresh.TimedOut){'下载校验未通过，软件源刷新超时；当前软件未完成安装，其他独立项目继续。'}else{'下载校验未通过，软件源刷新失败；当前软件未完成安装，其他独立项目继续。'}
                        $lastErrorDetails.Message=$lastError
                        break
                    }
                } catch {
                    $refreshError=ConvertTo-WhinsetErrorDetails -ErrorRecord $_ -Phase Installation
                    $sourceRefreshDetails=[pscustomobject]@{Command='winget.exe';Arguments=$refreshArguments;Success=$false;ExitCode=$null;TimedOut=$false;Output='';ErrorOutput=$_.Exception.Message;ErrorDetails=$refreshError}
                    Write-WhinsetRunEvent -RunDirectory $Paths.RunDirectory -Type 'source.refresh.exception' -Data @{OperationId=$Operation.Id;Source='winget';Error=$_.Exception.Message;ErrorDetails=$refreshError}
                    $lastError='下载校验未通过，软件源刷新发生错误；当前软件未完成安装，其他独立项目继续。'
                    $lastErrorDetails.Message=$lastError
                    break
                }
                continue
            }
            # A source refresh grants one retry within the existing limit.
            if ($sourceRefreshAttempted) { break }
        }
        if ($attempt -lt $maxAttempts) { Start-Sleep -Seconds ([Math]::Min(10, $attempt * 3)) }
    }
    if ($lastError.Length -gt 3000) { $lastError = $lastError.Substring(0,3000) + '...[truncated]' }
    return (New-WhinsetOperationResult -Status 'Failed' -Error $lastError -ExitCode $lastExitCode -Phase Installation -InstallationStatus Failed -VerificationStatus NotRun -ErrorDetails $lastErrorDetails -RecoveryData $(if($sourceRefreshDetails){[pscustomobject]@{SourceRefresh=$sourceRefreshDetails}}else{$null}))
}

function Get-WhinsetOptionalFeatureState {
    param([Parameter(Mandatory)][string]$Name)
    try { return [string](Get-WindowsOptionalFeature -Online -FeatureName $Name -ErrorAction Stop).State }
    catch { return 'Unknown' }
}

function Get-WhinsetVirtualizationSnapshot {
    $cpu = Get-CimInstance Win32_Processor -ErrorAction SilentlyContinue | Select-Object -First 1
    $computer = Get-CimInstance Win32_ComputerSystem -ErrorAction SilentlyContinue
    $hypervisor = $false
    if ($computer -and $null -ne $computer.HypervisorPresent) { $hypervisor = [bool]$computer.HypervisorPresent }
    $firmware = $null; $extensions = $null; $slat = $null
    if ($cpu) {
        if ($null -ne $cpu.VirtualizationFirmwareEnabled) { $firmware = [bool]$cpu.VirtualizationFirmwareEnabled }
        if ($null -ne $cpu.VMMonitorModeExtensions) { $extensions = [bool]$cpu.VMMonitorModeExtensions }
        if ($null -ne $cpu.SecondLevelAddressTranslationExtensions) { $slat = [bool]$cpu.SecondLevelAddressTranslationExtensions }
    }
    return [pscustomobject][ordered]@{ HypervisorPresent=$hypervisor; VirtualizationFirmwareEnabled=$firmware; VMMonitorModeExtensions=$extensions; SecondLevelAddressTranslation=$slat }
}

function Test-WhinsetVirtualizationBlocker {
    param([Parameter(Mandatory)]$Report)
    if ($Report.HypervisorPresent) { return $false }
    return ($Report.VirtualizationFirmwareEnabled -eq $false -or $Report.VMMonitorModeExtensions -eq $false -or $Report.SecondLevelAddressTranslation -eq $false)
}

function Invoke-WhinsetWslFeaturesOperation {
    $virtualization = Get-WhinsetVirtualizationSnapshot
    if (Test-WhinsetVirtualizationBlocker -Report $virtualization) {
        return (New-WhinsetOperationResult -Status 'Failed' -Error 'CPU virtualization, VT-x/AMD-V or SLAT is unavailable. Enable virtualization in UEFI/BIOS before retrying.' -RecoveryData $virtualization)
    }
    $features = @('VirtualMachinePlatform','Microsoft-Windows-Subsystem-Linux')
    $states = [ordered]@{}
    $reboot = $false
    foreach ($feature in $features) {
        $state = Get-WhinsetOptionalFeatureState -Name $feature
        $states[$feature] = $state
        if ($state -in @('Enabled','EnablePending')) {
            if ($state -eq 'EnablePending') { $reboot = $true }
            continue
        }
        try {
            $activation = Enable-WindowsOptionalFeature -Online -FeatureName $feature -All -NoRestart -ErrorAction Stop
            if ($activation.RestartNeeded) { $reboot = $true }
            $states[$feature] = Get-WhinsetOptionalFeatureState -Name $feature
        } catch {
            return (New-WhinsetOperationResult -Status 'Failed' -Error "Failed to enable $feature`: $($_.Exception.Message)" -RecoveryData $states)
        }
    }
    if ($reboot -or @($states.Values | Where-Object { $_ -eq 'EnablePending' }).Count -gt 0) {
        return (New-WhinsetOperationResult -Status 'AwaitingReboot' -Detail 'Windows feature activation requires a restart before WSL can be configured.' -RebootRequired -RecoveryData $states)
    }
    return (New-WhinsetOperationResult -Status 'Succeeded' -Detail 'WSL optional features are enabled.' -RecoveryData $states)
}

function Get-WhinsetWslDistros {
    try { $result = Invoke-WhinsetExternalCommand -FilePath 'wsl.exe' -ArgumentList @('--list','--verbose') -TimeoutSeconds 30 }
    catch { return [pscustomobject][ordered]@{ Success=$false; Distros=@(); Output=''; Error=$_.Exception.Message } }
    if (-not $result.Success) { return [pscustomobject][ordered]@{ Success=$false; Distros=@(); Output=$result.Output; Error=$result.Error } }
    $distros = @()
    foreach ($line in @($result.Output -split "`r?`n")) {
        $trimmed = $line.Trim()
        if (-not $trimmed -or $trimmed -match '^NAME\s+STATE\s+VERSION') { continue }
        $isDefault = $trimmed.StartsWith('*')
        $clean = $trimmed.TrimStart('*').Trim()
        $parts = @($clean -split '\s+' | Where-Object { $_ })
        if ($parts.Count -lt 3) { continue }
        $distros += [pscustomobject][ordered]@{ Name=$parts[0]; State=$parts[$parts.Count-2]; Version=$parts[$parts.Count-1]; IsDefault=$isDefault }
    }
    return [pscustomobject][ordered]@{ Success=$true; Distros=$distros; Output=$result.Output; Error=$result.Error }
}

function Invoke-WhinsetWslRuntimeOperation {
    $vmp = Get-WhinsetOptionalFeatureState -Name 'VirtualMachinePlatform'
    $wslFeature = Get-WhinsetOptionalFeatureState -Name 'Microsoft-Windows-Subsystem-Linux'
    if ($vmp -in @('EnablePending','DisablePending') -or $wslFeature -in @('EnablePending','DisablePending')) {
        return (New-WhinsetOperationResult -Status 'AwaitingReboot' -Detail 'WSL feature changes are still pending a restart.' -RebootRequired -RecoveryData ([ordered]@{ VirtualMachinePlatform=$vmp; WSL=$wslFeature }))
    }
    if ($vmp -ne 'Enabled' -or $wslFeature -ne 'Enabled') {
        return (New-WhinsetOperationResult -Status 'Failed' -Error "WSL prerequisites are not enabled (VirtualMachinePlatform=$vmp; WSL=$wslFeature).")
    }
    $update = Invoke-WhinsetExternalCommand -FilePath 'wsl.exe' -ArgumentList @('--update') -TimeoutSeconds 900
    if (Test-WhinsetWingetRebootCode -ExitCode $update.ExitCode) { return (New-WhinsetOperationResult -Status 'AwaitingReboot' -Detail 'wsl --update requested a restart.' -ExitCode $update.ExitCode -RebootRequired) }
    if (-not $update.Success) { return (New-WhinsetOperationResult -Status 'Failed' -Error "wsl --update failed: $($update.Error) $($update.Output)" -ExitCode $update.ExitCode) }
    return (New-WhinsetOperationResult -Status 'Succeeded' -Detail 'Machine WSL runtime updated; distribution registration remains in the original user phase.' -ExitCode 0)
}

function Invoke-WhinsetWslDistributionOperation {
    $default = Invoke-WhinsetExternalCommand -FilePath 'wsl.exe' -ArgumentList @('--set-default-version','2') -TimeoutSeconds 60
    if (-not $default.Success) { return (New-WhinsetOperationResult -Status 'Failed' -Error "wsl --set-default-version 2 failed: $($default.Error) $($default.Output)" -ExitCode $default.ExitCode) }
    $report = Get-WhinsetWslDistros
    if (-not $report.Success) { return (New-WhinsetOperationResult -Status 'Failed' -Error "wsl --list --verbose failed: $($report.Error)") }
    $ubuntu = @($report.Distros | Where-Object { $_.Name -match '^Ubuntu' } | Select-Object -First 1)
    if ($ubuntu.Count -eq 0) {
        $install = Invoke-WhinsetExternalCommand -FilePath 'wsl.exe' -ArgumentList @('--install','--distribution','Ubuntu','--no-launch') -TimeoutSeconds 1800
        if (Test-WhinsetWingetRebootCode -ExitCode $install.ExitCode) { return (New-WhinsetOperationResult -Status 'AwaitingReboot' -Detail 'Ubuntu installation requested a restart.' -ExitCode $install.ExitCode -RebootRequired) }
        if (-not $install.Success) { return (New-WhinsetOperationResult -Status 'Failed' -Error "Ubuntu installation failed: $($install.Error) $($install.Output)" -ExitCode $install.ExitCode) }
        $report = Get-WhinsetWslDistros
        $ubuntu = @($report.Distros | Where-Object { $_.Name -match '^Ubuntu' } | Select-Object -First 1)
    }
    if ($ubuntu.Count -eq 0) { return (New-WhinsetOperationResult -Status 'Failed' -Error 'Ubuntu was not detected after installation.') }
    if ([int]$ubuntu[0].Version -ne 2) {
        $convert = Invoke-WhinsetExternalCommand -FilePath 'wsl.exe' -ArgumentList @('--set-version',$ubuntu[0].Name,'2') -TimeoutSeconds 1800
        if (Test-WhinsetWingetRebootCode -ExitCode $convert.ExitCode) { return (New-WhinsetOperationResult -Status 'AwaitingReboot' -Detail 'WSL version conversion requested a restart.' -ExitCode $convert.ExitCode -RebootRequired) }
        if (-not $convert.Success) { return (New-WhinsetOperationResult -Status 'Failed' -Error "WSL2 conversion failed: $($convert.Error) $($convert.Output)" -ExitCode $convert.ExitCode) }
        $report = Get-WhinsetWslDistros
        $ubuntu = @($report.Distros | Where-Object { $_.Name -match '^Ubuntu' } | Select-Object -First 1)
    }
    if ($ubuntu.Count -eq 0 -or [int]$ubuntu[0].Version -ne 2) { return (New-WhinsetOperationResult -Status 'Failed' -Error 'WSL2 Ubuntu validation did not pass.') }
    return (New-WhinsetOperationResult -Status 'Succeeded' -Detail "WSL2 runtime ready: $($ubuntu[0].Name)." -RecoveryData $report.Distros)
}

function Invoke-WhinsetDockerOperation {
    param([Parameter(Mandatory)]$Plan, [Parameter(Mandatory)]$State, [Parameter(Mandatory)]$Operation, [Parameter(Mandatory)]$Paths)
    $package = [pscustomobject][ordered]@{ Key='Docker'; Id='Docker.DockerDesktop'; Source='winget'; Architecture='auto'; Scope='machine'; Version=$null; VersionPolicy='latest' }
    $probe = Test-WhinsetPackageInstalled -Package $package -AcceptAgreements
    if ($probe.Error) { return (New-WhinsetOperationResult -Status 'Failed' -Error $probe.Error -ExitCode $probe.ExitCode) }
    if (-not $probe.Installed) {
        $arguments = Get-WhinsetWingetInstallArguments -Package $package
        $lastError = ''
        for ($attempt=1; $attempt -le [int]$Plan.Execution.MaxAttempts; $attempt++) {
            if ($attempt -gt 1) {
                Set-WhinsetOperationRecord -State $State -OperationId $Operation.Id -Status 'Running' -Detail "Docker install retry $attempt" -IncrementAttempt
                Save-WhinsetRunState -State $State -Paths $Paths
            }
            $result = Invoke-WhinsetExternalCommand -FilePath 'winget.exe' -ArgumentList $arguments -TimeoutSeconds ([int]$Plan.Execution.InstallTimeoutSeconds)
            if (Test-WhinsetWingetRebootCode -ExitCode $result.ExitCode) { return (New-WhinsetOperationResult -Status 'AwaitingReboot' -Detail 'Docker Desktop requested a restart.' -ExitCode $result.ExitCode -RebootRequired) }
            if ($result.TimedOut) { return (New-WhinsetOperationResult -Status 'Failed' -Error 'Docker Desktop installation timed out.' -StopAll -ExitCode $result.ExitCode) }
            if ($result.Success -or [int]$result.ExitCode -in @(-1978335135,-1978335189)) {
                $verified = Test-WhinsetPackageInstalled -Package $package -AcceptAgreements
                if ($verified.Installed) { break }
                $lastError = "Docker installation could not be verified. $($verified.Error)"
            } else { $lastError = "WinGet exit $($result.ExitCode): $($result.Error) $($result.Output)" }
        }
        if (-not (Test-WhinsetPackageInstalled -Package $package -AcceptAgreements).Installed) { return (New-WhinsetOperationResult -Status 'Failed' -Error $lastError) }
    }
    return (New-WhinsetOperationResult -Status 'Succeeded' -Detail 'Machine Docker Desktop installation verified; user daemon verification is separate.' -ExitCode 0)
}

function Invoke-WhinsetDockerUserOperation {
    param([Parameter(Mandatory)]$Plan)
    Update-WhinsetSessionPath
    $docker = Get-Command docker.exe -ErrorAction SilentlyContinue
    if (-not $docker) {
        $known = 'C:\Program Files\Docker\Docker\resources\bin\docker.exe'
        if (Test-Path -LiteralPath $known) { $dockerPath = $known } elseif ($Plan.Request.DockerSmokeTest) { return (New-WhinsetOperationResult -Status 'Failed' -Error 'docker.exe is unavailable; the explicitly requested smoke test did not run.') } else { return (New-WhinsetOperationResult -Status 'Warning' -Detail 'Docker is installed but docker.exe is not yet available in this session. Sign out or open a new terminal and rerun verification.') }
    } else { $dockerPath = $docker.Source }
    $info = Invoke-WhinsetExternalCommand -FilePath $dockerPath -ArgumentList @('info','--format','{{.ServerVersion}}') -TimeoutSeconds 60
    if (-not $info.Success) {
        if ($Plan.Request.DockerSmokeTest) { return (New-WhinsetOperationResult -Status 'Failed' -Error 'Docker daemon is not ready; the requested smoke test could not run.') }
        return (New-WhinsetOperationResult -Status 'Warning' -Detail 'Docker Desktop is installed. Open it, complete first-run setup, and rerun whinset doctor/apply to verify the daemon.')
    }
    if ($Plan.Request.DockerSmokeTest) {
        $smoke = Invoke-WhinsetExternalCommand -FilePath $dockerPath -ArgumentList @('run','--rm','hello-world') -TimeoutSeconds 300
        if (-not $smoke.Success) { return (New-WhinsetOperationResult -Status 'Failed' -Error "Docker hello-world smoke test failed: $($smoke.Error) $($smoke.Output)" -ExitCode $smoke.ExitCode) }
        return (New-WhinsetOperationResult -Status 'Succeeded' -Detail "Docker daemon ready ($($info.Output)) and hello-world passed." -RecoveryData @{ ServerVersion=$info.Output })
    }
    return (New-WhinsetOperationResult -Status 'Succeeded' -Detail "Docker daemon ready ($($info.Output))." -RecoveryData @{ ServerVersion=$info.Output })
}

function Find-WhinsetCondaExecutable {
    param([AllowNull()]$Plan = $null)
    if ($Plan) {
        $layout=Get-WhinsetPlanStorage -Plan $Plan
        if ($layout.Enabled) {
            $root=Get-WhinsetPackageLocation -Key Miniforge -Storage $layout
            if (-not $root) { return $null }
            # Never recurse through pkgs: package-cache entry points can contain
            # launchers hard-coded to a temporary package extraction directory.
            $candidates=@(
                (Join-Path $root 'Scripts\conda.exe'),
                (Join-Path $root 'condabin\conda.exe'),
                (Join-Path $root 'conda.exe')
            )
            foreach ($candidate in $candidates) {
                if (-not (Test-Path -LiteralPath $candidate -PathType Leaf)) { continue }
                $full=[IO.Path]::GetFullPath($candidate)
                if (-not $full.StartsWith($root.TrimEnd('\')+'\',[StringComparison]::OrdinalIgnoreCase) -or $full -match '(?i)\\pkgs\\') { continue }
                $probe=Invoke-WhinsetExternalCommand -FilePath $full -ArgumentList @('--version') -TimeoutSeconds 45
                if ($probe.Success) { return $full }
            }
            return $null
        }
    }
    $candidates = @()
    $candidates += (Join-Path $env:USERPROFILE 'miniforge3\Scripts\conda.exe')
    $command = Get-Command conda.exe -ErrorAction SilentlyContinue
    if ($command) { $candidates += $command.Source }
    $candidates += @(
        (Join-Path $env:USERPROFILE 'anaconda3\Scripts\conda.exe'),
        (Join-Path $env:USERPROFILE 'miniconda3\Scripts\conda.exe'),
        'C:\ProgramData\Anaconda3\Scripts\conda.exe',
        'C:\ProgramData\Miniconda3\Scripts\conda.exe'
    )
    return ($candidates | Where-Object { $_ -and (Test-Path -LiteralPath $_) } | Select-Object -First 1)
}

function Invoke-WhinsetGitLfsOperation {
    Update-WhinsetSessionPath
    $git = Get-Command git.exe -ErrorAction SilentlyContinue
    if (-not $git) { return (New-WhinsetOperationResult -Status 'Failed' -Error 'git.exe not found.') }
    $install = Invoke-WhinsetExternalCommand -FilePath $git.Source -ArgumentList @('lfs','install') -TimeoutSeconds 120
    $verify = Invoke-WhinsetExternalCommand -FilePath $git.Source -ArgumentList @('lfs','version') -TimeoutSeconds 60
    if (-not $install.Success -or -not $verify.Success) { return (New-WhinsetOperationResult -Status 'Failed' -Error "Git LFS failed: $($install.Error) $($verify.Error)" -ExitCode $install.ExitCode) }
    return (New-WhinsetOperationResult -Status 'Succeeded' -Detail $verify.Output -ExitCode 0)
}

function Invoke-WhinsetCondaOperation {
    param([Parameter(Mandatory)]$Plan)
    if ((Get-WhinsetPlanStorage -Plan $Plan).Enabled) { Initialize-WhinsetStorageProcess -Plan $Plan -PackageKey Miniforge }
    $conda = $null
    $condaPrefix=@()
    $layout=Get-WhinsetPlanStorage -Plan $Plan
    if ($layout.Enabled) {
        $root=Get-WhinsetPackageLocation -Key Miniforge -Storage $layout
        $python=Join-Path $root 'python.exe'
        if (Test-Path -LiteralPath $python -PathType Leaf) {
            $probe=Invoke-WhinsetExternalCommand -FilePath $python -ArgumentList @('-m','conda','--version') -TimeoutSeconds 45
            if ($probe.Success) { $conda=$python; $condaPrefix=@('-m','conda') }
        }
    }
    if (-not $conda) { $conda = Find-WhinsetCondaExecutable -Plan $Plan }
    if (-not $conda) { return (New-WhinsetOperationResult -Status 'Failed' -Error 'No runnable Miniforge root launcher was found. Package-cache launchers under pkgs are intentionally ignored.') }
    $profilePath = $null
    $profileHash = $null
    $profileSnapshotError = ''
    if (-not $Plan.Request.SkipCondaInit) {
        # Package -Profile parameters shadow the automatic variable by name.
        # The optional profile snapshot must not prevent conda configuration.
        try {
            $hostProfile = Get-Variable -Name PROFILE -Scope Global -ValueOnly -ErrorAction SilentlyContinue
            if ($hostProfile -and $hostProfile.PSObject.Properties['CurrentUserAllHosts']) {
                $profilePath = [string]$hostProfile.CurrentUserAllHosts
                if ($profilePath -and (Test-Path -LiteralPath $profilePath)) { $profileHash = Get-WhinsetHashFile -Path $profilePath }
            } else { $profileSnapshotError = 'Host profile does not expose CurrentUserAllHosts; conda init determines its own profile targets.' }
        } catch { $profileSnapshotError = $_.Exception.Message }
        $init = Invoke-WhinsetExternalCommand -FilePath $conda -ArgumentList ($condaPrefix + @('init','powershell')) -TimeoutSeconds 300
        if (-not $init.Success) { return (New-WhinsetOperationResult -Status 'Failed' -Error "conda init failed: $($init.Error) $($init.Output)" -ExitCode $init.ExitCode -RecoveryData @{ ProfilePath=$profilePath; PriorProfileSha256=$profileHash; ProfileSnapshotError=$profileSnapshotError; CondaPath=$conda }) }
    }
    $config = Invoke-WhinsetExternalCommand -FilePath $conda -ArgumentList ($condaPrefix + @('config','--set','auto_activate_base','false')) -TimeoutSeconds 120
    if (-not $config.Success) { return (New-WhinsetOperationResult -Status 'Failed' -Error "conda config failed: $($config.Error) $($config.Output)" -ExitCode $config.ExitCode -RecoveryData @{ ProfilePath=$profilePath; PriorProfileSha256=$profileHash; ProfileSnapshotError=$profileSnapshotError; CondaPath=$conda }) }
    $version = Invoke-WhinsetExternalCommand -FilePath $conda -ArgumentList ($condaPrefix + @('--version')) -TimeoutSeconds 60
    if (-not $version.Success) { return (New-WhinsetOperationResult -Status 'Failed' -Error "conda --version failed: $($version.Error) $($version.Output)" -ExitCode $version.ExitCode -RecoveryData @{ ProfilePath=$profilePath; PriorProfileSha256=$profileHash; ProfileSnapshotError=$profileSnapshotError; CondaPath=$conda }) }
    return (New-WhinsetOperationResult -Status 'Succeeded' -Detail "auto_activate_base=false; $($version.Output)" -RecoveryData @{ ProfilePath=$profilePath; PriorProfileSha256=$profileHash; ProfileSnapshotError=$profileSnapshotError; CondaPath=$conda; PrefixArguments=$condaPrefix })
}

function Invoke-WhinsetGoOperation {
    param([Parameter(Mandatory)]$Plan)
    if ((Get-WhinsetPlanStorage -Plan $Plan).Enabled) { Initialize-WhinsetStorageProcess -Plan $Plan -PackageKey Go }
    Update-WhinsetSessionPath
    $go = Get-Command go.exe -ErrorAction SilentlyContinue
    if (-not $go) { return (New-WhinsetOperationResult -Status 'Failed' -Error 'go.exe not found.') }
    $prior = Invoke-WhinsetExternalCommand -FilePath $go.Source -ArgumentList @('env','GOPATH') -TimeoutSeconds 30
    $layout=Get-WhinsetPlanStorage -Plan $Plan
    $target = if ($layout.Enabled) { $layout.Tools + '\go' } else { Join-Path $env:USERPROFILE 'go' }
    $set = Invoke-WhinsetExternalCommand -FilePath $go.Source -ArgumentList @('env','-w',"GOPATH=$target") -TimeoutSeconds 60
    if (-not $set.Success) { return (New-WhinsetOperationResult -Status 'Failed' -Error "go env -w failed: $($set.Error) $($set.Output)" -ExitCode $set.ExitCode) }
    $version = Invoke-WhinsetExternalCommand -FilePath $go.Source -ArgumentList @('version') -TimeoutSeconds 30
    if (-not $version.Success) { return (New-WhinsetOperationResult -Status 'Failed' -Error "go version verification failed: $($version.Error) $($version.Output)" -ExitCode $version.ExitCode -Phase Verification -InstallationStatus Installed -VerificationStatus Failed -RecoveryData @{ PriorGopath=$prior.Output; NewGopath=$target }) }
    return (New-WhinsetOperationResult -Status 'Succeeded' -Detail $version.Output -Phase Complete -InstallationStatus Installed -VerificationStatus Passed -RecoveryData @{ PriorGopath=$prior.Output; NewGopath=$target })
}

function Test-WhinsetMicrosoftSignerSubject {
    param([AllowNull()][string]$Subject)
    if ([string]::IsNullOrWhiteSpace($Subject)) { return $false }
    return [bool]($Subject -match '(?i)(?:^|,\s*)(?:CN|O)=Microsoft Corporation(?:,|$)')
}

function Send-WhinsetEnvironmentChangeBroadcast {
    if ($env:OS -ne 'Windows_NT') { return }
    try {
        if (-not ('WhinsetNative.EnvironmentBroadcast' -as [type])) {
            Add-Type -Namespace WhinsetNative -Name EnvironmentBroadcast -MemberDefinition @'
[System.Runtime.InteropServices.DllImport("user32.dll", CharSet = System.Runtime.InteropServices.CharSet.Unicode, SetLastError = false)]
public static extern System.IntPtr SendMessageTimeout(System.IntPtr hWnd, uint Msg, System.UIntPtr wParam, string lParam, uint fuFlags, uint uTimeout, out System.UIntPtr lpdwResult);
'@ -ErrorAction Stop
        }
        $result = [System.UIntPtr]::Zero
        # HWND_BROADCAST=0xffff, WM_SETTINGCHANGE=0x001A, SMTO_ABORTIFHUNG=0x0002
        [void][WhinsetNative.EnvironmentBroadcast]::SendMessageTimeout([IntPtr]0xffff, 0x001A, [UIntPtr]::Zero, 'Environment', 2, 2000, [ref]$result)
    } catch { }
}

function Merge-WhinsetJavaBinPathEntries {
    param([AllowNull()][string]$ExistingPath, [AllowEmptyCollection()][string[]]$OldHomes = @(), [Parameter(Mandatory)][string]$NewBin)
    $entries = @($ExistingPath -split ';' | Where-Object { $_ } | ForEach-Object { $_.Trim().TrimEnd('\') })
    foreach ($oldHome in @($OldHomes | Where-Object { $_ })) {
        $oldBin = (Join-Path $oldHome 'bin').TrimEnd('\')
        $entries = @($entries | Where-Object { $_ -ine $oldBin })
    }
    $binNormalized = $NewBin.Trim().TrimEnd('\')
    if (-not ($entries | Where-Object { $_ -ieq $binNormalized })) { $entries += $binNormalized }
    return ,@($entries)
}

function Add-WhinsetUserPathEntry {
    param([Parameter(Mandatory)][string]$PathEntry, [switch]$Prepend)
    $priorEntry = Get-WhinsetRawEnvironmentEntry -Scope User -Name Path
    $prior = [string]$priorEntry.Value
    $kind = if ($priorEntry.Kind -in @('String','ExpandString')) { $priorEntry.Kind } else { 'ExpandString' }
    $entries = @($prior -split ';' | Where-Object { $_ } | ForEach-Object { $_.Trim().TrimEnd('\') })
    $normalized = $PathEntry.Trim().TrimEnd('\')
    if ($Prepend) {
        $entries = @($normalized) + @($entries | Where-Object { $_ -ine $normalized })
        Set-WhinsetRawEnvironmentEntry -Scope User -Name Path -Value ($entries -join ';') -Kind $kind
    } elseif (-not ($entries | Where-Object { $_ -ieq $normalized })) { $entries += $normalized; Set-WhinsetRawEnvironmentEntry -Scope User -Name Path -Value ($entries -join ';') -Kind $kind }
    Update-WhinsetSessionPath
    Send-WhinsetEnvironmentChangeBroadcast
    return $prior
}

function Invoke-WhinsetRustOperation {
    param([Parameter(Mandatory)]$Plan)
    if ((Get-WhinsetPlanStorage -Plan $Plan).Enabled) { Initialize-WhinsetStorageProcess -Plan $Plan -PackageKey Rustup }
    $cargoBin = if ($env:CARGO_HOME) { Join-Path $env:CARGO_HOME 'bin' } else { Join-Path $env:USERPROFILE '.cargo\bin' }
    $priorPath = Add-WhinsetUserPathEntry -PathEntry $cargoBin
    $rustup = Join-Path $cargoBin 'rustup.exe'
    if (-not (Test-Path -LiteralPath $rustup)) {
        $command = Get-Command rustup.exe -ErrorAction SilentlyContinue
        if ($command) { $rustup = $command.Source }
    }
    if (-not (Test-Path -LiteralPath $rustup)) {
        $init = Get-Command rustup-init.exe -ErrorAction SilentlyContinue
        if ($init) {
            $initResult = Invoke-WhinsetExternalCommand -FilePath $init.Source -ArgumentList @('-y','--no-modify-path') -TimeoutSeconds 1200
            if (-not $initResult.Success) { return (New-WhinsetOperationResult -Status 'Failed' -Error "rustup-init failed: $($initResult.Error) $($initResult.Output)") }
        }
    }
    if (-not (Test-Path -LiteralPath $rustup)) { return (New-WhinsetOperationResult -Status 'Failed' -Error 'rustup.exe was not found after installation.') }
    $default = Invoke-WhinsetExternalCommand -FilePath $rustup -ArgumentList @('default','stable') -TimeoutSeconds 1200
    $rustc = Invoke-WhinsetExternalCommand -FilePath (Join-Path $cargoBin 'rustc.exe') -ArgumentList @('--version') -TimeoutSeconds 30
    $cargo = Invoke-WhinsetExternalCommand -FilePath (Join-Path $cargoBin 'cargo.exe') -ArgumentList @('--version') -TimeoutSeconds 30
    if (-not $default.Success -or -not $rustc.Success -or -not $cargo.Success) { return (New-WhinsetOperationResult -Status 'Failed' -Error 'Rust stable toolchain validation failed.') }
    return (New-WhinsetOperationResult -Status 'Succeeded' -Detail "$($rustc.Output); $($cargo.Output)" -RecoveryData @{ CargoBin=$cargoBin; PriorUserPath=$priorPath })
}

function Find-WhinsetJavaHome {
    param([AllowNull()]$Plan = $null)
    if ($Plan) {
        $layout=Get-WhinsetPlanStorage -Plan $Plan
        if ($layout.Enabled -and $layout.Layout -eq 'SplitRoots') {
            $target=Get-WhinsetPackageLocation -Key 'OpenJDK21' -Storage $layout
            if ($target -and (Test-WhinsetJdk21Home -Path $target)) { return $target }
            # Split-root policy never adopts an existing C: JDK as the active
            # runtime. The package operation prepares the portable D: copy.
            return $null
        }
    }
    $candidates = @()
    $root = Join-Path $env:ProgramFiles 'Microsoft'
    $candidates += @(Get-ChildItem -Path (Join-Path $root 'jdk-21*') -Directory -ErrorAction SilentlyContinue | Sort-Object LastWriteTime -Descending | ForEach-Object { $_.FullName })
    if ($env:JAVA_HOME) { $candidates += $env:JAVA_HOME }
    foreach ($candidate in $candidates) {
        $release = Join-Path $candidate 'release'
        if ((Test-Path -LiteralPath $release) -and (Test-Path -LiteralPath (Join-Path $candidate 'bin\java.exe'))) {
            if ((Get-Content -LiteralPath $release -Raw) -match '(?m)^JAVA_VERSION="21(?:[.+"]|$)') { return $candidate }
        }
    }
    return $null
}

function Invoke-WhinsetJavaHomeOperation {
    param([Parameter(Mandatory)]$Plan)
    $jdk = Find-WhinsetJavaHome -Plan $Plan
    if (-not $jdk) { return (New-WhinsetOperationResult -Status 'Failed' -Error 'A verified Java 21 runtime in the configured location could not be found. The existing C: installation was left untouched.') }
    $priorMachineJava = [Environment]::GetEnvironmentVariable('JAVA_HOME','Machine')
    $priorUserJava = [Environment]::GetEnvironmentVariable('JAVA_HOME','User')
    $priorMachinePathEntry = Get-WhinsetRawEnvironmentEntry -Scope Machine -Name Path
    $priorUserPathEntry = Get-WhinsetRawEnvironmentEntry -Scope User -Name Path
    $priorMachinePath = [string]$priorMachinePathEntry.Value
    $priorUserPath = [string]$priorUserPathEntry.Value
    $machineKind = if ($priorMachinePathEntry.Kind -in @('String','ExpandString')) { $priorMachinePathEntry.Kind } else { 'ExpandString' }
    $userKind = if ($priorUserPathEntry.Kind -in @('String','ExpandString')) { $priorUserPathEntry.Kind } else { 'ExpandString' }
    $bin = (Join-Path $jdk 'bin').TrimEnd('\')
    $machineEntries = @(Merge-WhinsetJavaBinPathEntries -ExistingPath $priorMachinePath -OldHomes @($priorMachineJava,$priorUserJava) -NewBin $bin)
    $userEntries = @(Merge-WhinsetJavaBinPathEntries -ExistingPath $priorUserPath -OldHomes @($priorMachineJava,$priorUserJava) -NewBin $bin)
    [Environment]::SetEnvironmentVariable('JAVA_HOME',$jdk,'Machine')
    [Environment]::SetEnvironmentVariable('JAVA_HOME',$jdk,'User')
    Set-WhinsetRawEnvironmentEntry -Scope Machine -Name Path -Value ($machineEntries -join ';') -Kind $machineKind
    Set-WhinsetRawEnvironmentEntry -Scope User -Name Path -Value ($userEntries -join ';') -Kind $userKind
    Update-WhinsetSessionPath
    Send-WhinsetEnvironmentChangeBroadcast
    $env:JAVA_HOME = $jdk
    $verify = Invoke-WhinsetExternalCommand -FilePath (Join-Path $jdk 'bin\java.exe') -ArgumentList @('-version') -TimeoutSeconds 30
    if (-not $verify.Success) { return (New-WhinsetOperationResult -Status 'Failed' -Error "java -version failed: $($verify.Error)") }
    return (New-WhinsetOperationResult -Status 'Succeeded' -Detail $jdk -RecoveryData @{ PriorMachineJavaHome=$priorMachineJava; PriorUserJavaHome=$priorUserJava; PriorMachinePath=$priorMachinePath; PriorUserPath=$priorUserPath; NewJavaHome=$jdk })
}

function Invoke-WhinsetOperationInternal {
    param([Parameter(Mandatory)]$Plan, [Parameter(Mandatory)]$State, [Parameter(Mandatory)]$Operation, [Parameter(Mandatory)]$Paths)
    if ($Operation.Privilege -eq 'user' -or ($Operation.Kind -eq 'package' -and $Operation.Scope -ne 'machine')) {
        Assert-WhinsetSameUser -OriginalUserSid $State.OriginalUserSid -CurrentUserSid ([string](Get-WhinsetMachineIdentity).UserSid)
    }
    switch ([string]$Operation.Kind) {
        'package' { return (Invoke-WhinsetPackageOperation -Plan $Plan -State $State -Operation $Operation -Paths $Paths) }
        'wsl-features' { return (Invoke-WhinsetWslFeaturesOperation) }
        'wsl-distribution' { return (Invoke-WhinsetWslDistributionOperation) }
        'docker-user' { return (Invoke-WhinsetDockerUserOperation -Plan $Plan) }
        'wsl-runtime' { return (Invoke-WhinsetWslRuntimeOperation) }
        'docker' { return (Invoke-WhinsetDockerOperation -Plan $Plan -State $State -Operation $Operation -Paths $Paths) }
        'config-git-lfs' { return (Invoke-WhinsetGitLfsOperation) }
        'config-storage' { return (Invoke-WhinsetStorageOperation -Plan $Plan) }
        'config-uv-guard' { return (Invoke-WhinsetUvGuardOperation -Plan $Plan) }
        'config-fnm' { return (Invoke-WhinsetFnmOperation -Plan $Plan) }
        'config-uv' { return (Invoke-WhinsetManagedPythonOperation -Plan $Plan) }
        'config-conda' { return (Invoke-WhinsetCondaOperation -Plan $Plan) }
        'config-go' { return (Invoke-WhinsetGoOperation -Plan $Plan) }
        'config-rust' { return (Invoke-WhinsetRustOperation -Plan $Plan) }
        'config-java-home' { return (Invoke-WhinsetJavaHomeOperation -Plan $Plan) }
        default { return (New-WhinsetOperationResult -Status 'Failed' -Error "Unsupported operation kind: $($Operation.Kind)") }
    }
}

function Test-WhinsetOperationTerminalSuccess {
    param([Parameter(Mandatory)][string]$Status)
    return ($Status -in @('Succeeded','AlreadyInstalled','Skipped','Warning'))
}

function Write-WhinsetOperationProgress {
    param([Parameter(Mandatory)]$Operation,[Parameter(Mandatory)][string]$Status,[string]$ErrorText='',[string]$Phase='',[string]$InstallationStatus='',[string]$VerificationStatus='')
    if ($env:WHINSET_PROGRESS -ne '1') { return }
    $kind=[string](Get-WhinsetStorageValue $Operation 'Kind' '')
    $name=[string](Get-WhinsetStorageValue $Operation 'Name' '')
    if (-not $name) { $name=[string](Get-WhinsetStorageValue $Operation 'PackageKey' (Get-WhinsetStorageValue $Operation 'Id' 'Whinset')) }
    $labels=@{'config-storage'='安装目录';'config-uv-guard'='Python 命令';'config-uv'='Python 环境';'config-fnm'='Node.js 环境';'config-conda'='Conda 环境';'config-go'='Go 环境';'config-rust'='Rust 环境';'config-java-home'='Java 环境'}
    if ($labels.ContainsKey($kind)) { $name=$labels[$kind] }
    $message=switch ($Status) {
        'Running' { if($kind -eq 'package'){'正在检查 / 安装'}else{'正在整理配置'} }
        'Succeeded' { if($InstallationStatus -eq 'Existing'){'已整理，保留现有版本'}else{'已完成'} }
        'AlreadyInstalled' { '已安装，保留现有版本' }
        'Skipped' { '已跳过' }
        'Warning' { '已完成，有提示' }
        'Failed' {
            if ($InstallationStatus -in @('Existing','Installed') -and $Phase -eq 'Verification') { '已安装，检查未完成' }
            elseif ($InstallationStatus -in @('Existing','Installed') -and $Phase -eq 'Configuration') { '已安装，配置未完成' }
            elseif ($Phase -eq 'Verification') { '安装结果待确认，检查未完成' }
            elseif ($Phase -eq 'Installation') { '安装失败' }
            else { '未完成' }
        }
        'Blocked' { '前置项目未完成' }
        'AwaitingReboot' { '等待重启' }
        default { $Status }
    }
    Write-Host ('  {0}  ·  {1}' -f $name,$message)
    if ($ErrorText -and $Status -in @('Failed','Blocked')) {
        $brief=($ErrorText -replace '[\r\n]+',' ').Trim()
        if ($brief.Length -gt 240) { $brief=$brief.Substring(0,240)+'…' }
        Write-Host ('    ' + $brief)
    }
}

function Invoke-WhinsetOperationGraph {
    param(
        [Parameter(Mandatory)]$Plan,
        [Parameter(Mandatory)]$State,
        [Parameter(Mandatory)]$Paths,
        [Parameter(Mandatory)][ValidateSet('user','elevated')][string]$Privilege
    )
    $stopAll = $false
    foreach ($operationId in @($Plan.Order)) {
        if ($stopAll) { break }
        if (Test-WhinsetCancellationRequested -RunDirectory $Paths.RunDirectory) {
            $State.Status = 'Canceled'
            $State.Detail = 'Cancellation requested. Later operations were not scheduled. An installer already running is left to finish; Whinset never force-kills installer processes.'
            Save-WhinsetRunState -State $State -Paths $Paths
            Write-WhinsetRunEvent -RunDirectory $Paths.RunDirectory -Type 'cancellation.observed' -Data @{ Phase=$Privilege }
            Write-WhinsetEvent -Name 'cancellation.requested' -RunId $State.RunId -Phase $Privilege -Severity 'warning' -Message 'Later operations were not scheduled; running installers may still finish.'
            return [pscustomobject][ordered]@{ Privilege=$Privilege; StopAll=$true; Summary=(Get-WhinsetStateSummary -State $State) }
        }
        $operation = @($Plan.Operations | Where-Object { $_.Id -eq $operationId })[0]
        if ($null -eq $operation -or $operation.Privilege -ne $Privilege) { continue }
        $record = Get-WhinsetOperationRecord -State $State -OperationId $operation.Id
        if ((Test-WhinsetOperationTerminalSuccess -Status $record.Status) -or $record.Status -in @('Failed','Blocked','AwaitingReboot')) { continue }
        $crossPrivilegePending = $false
        $dependencyFailed = $false
        foreach ($dependencyId in @($operation.DependsOn)) {
            $dependencyRecord = Get-WhinsetOperationRecord -State $State -OperationId $dependencyId
            $dependencyOperation = @($Plan.Operations | Where-Object { $_.Id -eq $dependencyId })[0]
            if ($null -eq $dependencyRecord) { $dependencyFailed = $true; break }
            if (Test-WhinsetOperationTerminalSuccess -Status $dependencyRecord.Status) { continue }
            if ($dependencyRecord.Status -in @('Failed','Blocked','AwaitingReboot')) { $dependencyFailed = $true; break }
            if ($dependencyOperation -and $dependencyOperation.Privilege -ne $Privilege) { $crossPrivilegePending = $true; continue }
        }
        if ($dependencyFailed) {
            Set-WhinsetOperationRecord -State $State -OperationId $operation.Id -Status 'Blocked' -Error 'A dependency did not complete successfully.'
            Save-WhinsetRunState -State $State -Paths $Paths
            Write-WhinsetRunEvent -RunDirectory $Paths.RunDirectory -Type 'operation.end' -Data @{ OperationId=$operation.Id; Name=[string](Get-WhinsetStorageValue $operation 'Name' $operation.Id); Status='Blocked'; Error='A dependency did not complete successfully.' }
            if ($operation.Kind -eq 'package') { Write-WhinsetEvent -Name 'package.failed' -RunId $State.RunId -Phase 'Dependency' -Severity 'warning' -Data @{ OperationId=$operation.Id; PackageKey=[string]$operation.PackageKey; PackageId=[string]$operation.PackageId; Status='Blocked'; Error='A dependency did not complete successfully.' } }
            Write-WhinsetOperationProgress -Operation $operation -Status 'Blocked'
            continue
        }
        if ($crossPrivilegePending) { continue }
        Set-WhinsetOperationRecord -State $State -OperationId $operation.Id -Status 'Running' -Detail 'Operation started.' -IncrementAttempt
        Save-WhinsetRunState -State $State -Paths $Paths
        Write-WhinsetRunEvent -RunDirectory $Paths.RunDirectory -Type 'operation.start' -Data @{ OperationId=$operation.Id; Name=[string](Get-WhinsetStorageValue $operation 'Name' $operation.Id); Kind=$operation.Kind; Privilege=$Privilege }
        if ($operation.Kind -eq 'package') {
            Write-WhinsetEvent -Name 'package.started' -RunId $State.RunId -Phase 'Installation' -Data @{ OperationId=$operation.Id; PackageKey=[string]$operation.PackageKey; PackageId=[string]$operation.PackageId; Name=[string]$operation.Name; Source=[string]$operation.Source; Privilege=$Privilege }
        }
        Write-WhinsetOperationProgress -Operation $operation -Status 'Running'
        try {
            $result = Invoke-WhinsetOperationInternal -Plan $Plan -State $State -Operation $operation -Paths $Paths
            if ($null -eq $result) { $result = New-WhinsetOperationResult -Status 'Failed' -Error 'Operation returned no result.' }
        } catch {
            $phase=if($operation.Kind -eq 'package'){'Discovery'}else{'Configuration'}
            $result = New-WhinsetOperationResult -Status 'Failed' -Error $_.Exception.Message -Phase $phase -ErrorDetails $_
        }
        $metadata=@{Phase=[string](Get-WhinsetStorageValue $result 'Phase' '');InstallationStatus=[string](Get-WhinsetStorageValue $result 'InstallationStatus' '');VerificationStatus=[string](Get-WhinsetStorageValue $result 'VerificationStatus' '')}
        $errorDetails=Get-WhinsetStorageValue $result 'ErrorDetails' $null
        Set-WhinsetOperationRecord -State $State -OperationId $operation.Id -Status $result.Status -Detail $result.Detail -Error $result.Error -ExitCode $result.ExitCode -RecoveryData $result.RecoveryData -RebootRequired:$result.RebootRequired @metadata -ErrorDetails $errorDetails
        Save-WhinsetRunState -State $State -Paths $Paths
        Write-WhinsetRunEvent -RunDirectory $Paths.RunDirectory -Type 'operation.end' -Data @{ OperationId=$operation.Id; Name=[string](Get-WhinsetStorageValue $operation 'Name' $operation.Id); Status=$result.Status; ExitCode=$result.ExitCode; RebootRequired=$result.RebootRequired; Error=$result.Error; Phase=$metadata.Phase; InstallationStatus=$metadata.InstallationStatus; VerificationStatus=$metadata.VerificationStatus; ErrorDetails=$errorDetails }
        if ($operation.Kind -eq 'package') {
            if ($result.Status -in @('Failed','Blocked')) {
                Write-WhinsetEvent -Name 'package.failed' -RunId $State.RunId -Phase $metadata.Phase -Severity 'error' -Data @{ OperationId=$operation.Id; PackageKey=[string]$operation.PackageKey; PackageId=[string]$operation.PackageId; Status=$result.Status; InstallationStatus=$metadata.InstallationStatus; VerificationStatus=$metadata.VerificationStatus; Error=$result.Error }
            } else {
                Write-WhinsetEvent -Name 'package.completed' -RunId $State.RunId -Phase $metadata.Phase -Data @{ OperationId=$operation.Id; PackageKey=[string]$operation.PackageKey; PackageId=[string]$operation.PackageId; Status=$result.Status; InstallationStatus=$metadata.InstallationStatus; VerificationStatus=$metadata.VerificationStatus }
            }
        }
        Write-WhinsetOperationProgress -Operation $operation -Status $result.Status -ErrorText $result.Error @metadata
        if ($result.RebootRequired -or $result.Status -eq 'AwaitingReboot') { $State.RebootRequired = $true; Save-WhinsetRunState -State $State -Paths $Paths; break }
        if ($result.StopAll) { $stopAll = $true }
    }
    return [pscustomobject][ordered]@{ Privilege=$Privilege; StopAll=$stopAll; Summary=(Get-WhinsetStateSummary -State $State) }
}
