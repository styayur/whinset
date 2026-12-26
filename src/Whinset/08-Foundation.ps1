# Foundation is a separate, finite user-context coordinator. Only the original
# allowlisted DAG worker installs WinGet packages; rescue files are never run here.
function Get-WhinsetFoundationSpec {
    $path = Join-Path (Get-WhinsetRepositoryRoot) 'config\foundation.json'
    $spec = Get-Content -LiteralPath $path -Raw -Encoding UTF8 | ConvertFrom-Json
    if ($spec.SchemaVersion -ne 1 -or $spec.Version -ne $script:WhinsetVersion) { throw 'Foundation manifest version mismatch.' }
    $identities = @{ PowerShell7='PowerShell/PowerShell'; ClashVerge='clash-verge-rev/clash-verge-rev'; Bitwarden='bitwarden/clients'; WUTNet='styayur/wutnet' }
    $seen = @{}
    foreach ($item in @($spec.Artifacts)) {
        $key = [string]$item.Key
        if (-not $identities.ContainsKey($key) -or $seen.ContainsKey($key) -or $item.Repository -cne $identities[$key]) { throw 'Invalid Foundation artifact identity.' }
        $seen[$key] = $true
        if ($item.Tag -notmatch '^[A-Za-z0-9][A-Za-z0-9.-]+$' -or $item.FileName -notmatch '^[A-Za-z0-9][A-Za-z0-9._-]+$' -or $item.Sha256 -cnotmatch '^[a-f0-9]{64}$' -or [long]$item.Size -le 0 -or [long]$item.Size -gt 1GB) { throw 'Invalid Foundation artifact metadata.' }
        if ($item.Url -cne "https://github.com/$($item.Repository)/releases/download/$($item.Tag)/$($item.FileName)") { throw 'Foundation artifact URL must be pinned to its official repository and tag.' }
        if ($key -eq 'WUTNet') { if ($item.Kind -cne 'PinnedScript' -or $item.FileName -cne 'whut-net.ps1') { throw 'Invalid WUTNet script identity.' } }
        elseif ($item.Kind -notin @('ManualInstaller','ManualPortable')) { throw 'Only manual rescue installers/portable files are supported.' }
    }
    $wut = @($spec.Artifacts | Where-Object Key -eq 'WUTNet')[0]
    foreach ($prior in @($wut.Previous)) { if ($prior.Version -notmatch '^\d+\.\d+\.\d+$' -or $prior.Sha256 -cnotmatch '^[a-f0-9]{64}$' -or [long]$prior.Size -le 0) { throw 'Invalid previous WUTNet pin.' } }
    if ($seen.Count -ne 4) { throw 'Foundation manifest must define four capabilities.' }
    return $spec
}

function Resolve-WhinsetFoundationKeys {
    param([string]$Profile='', [string[]]$Package=@(), [string[]]$Exclude=@(), [switch]$Maintenance)
    $known = @('PowerShell7','ClashVerge','Bitwarden','WUTNet')
    if (-not $Profile) { if ($Package.Count -gt 0) { $Profile='Custom' } elseif ($Maintenance) { $Profile='WHUT' } else { $Profile='Foundation' } }
    if ($Profile -notin @('Custom','Foundation','WHUT')) { throw 'Foundation profile must be Custom, Foundation or WHUT.' }
    $wanted = @()
    if ($Profile -in @('Foundation','WHUT')) { $wanted += @('PowerShell7','ClashVerge','Bitwarden') }
    if ($Profile -eq 'WHUT') { $wanted += 'WUTNet' }
    foreach ($key in @($Package)+@($Exclude)) { if ($key -notin $known) { throw "Unknown Foundation key: $key" } }
    $wanted += @($Package)
    foreach ($key in $known) { if ($key -in $wanted -and $key -notin $Exclude) { Write-Output $key } }
}

function Resolve-WhinsetFoundationStorage {
    param([AllowNull()]$Storage=$null,[string]$DataRoot='')
    if ($Storage -and $DataRoot) { throw 'Choose split Storage or legacy DataRoot, not both.' }
    if (-not $Storage -and -not $DataRoot) {
        $configuration=Join-Path (Get-WhinsetRepositoryRoot) 'config\genesis.json'
        $settings=Get-Content -LiteralPath $configuration -Raw -Encoding UTF8 | ConvertFrom-Json
        if ($settings.SchemaVersion -ne 1 -or -not $settings.PSObject.Properties['Storage']) { throw 'Genesis storage configuration is unavailable or unsupported. No system-drive fallback.' }
        $Storage=$settings.Storage
    }
    if ($Storage -and $Storage.PSObject.Properties['Enabled']) { $Storage=ConvertTo-WhinsetStorageRequest -Storage $Storage }
    return (Get-WhinsetStorageLayout -DataRoot $DataRoot -Storage $Storage)
}

function Get-WhinsetFoundationRoot {
    param([AllowNull()]$Storage=$null,[string]$DataRoot='')
    $layout=Resolve-WhinsetFoundationStorage -Storage $Storage -DataRoot $DataRoot
    return ($layout.State + '\Foundation')
}

function Test-WhinsetFoundationArtifact {
    param([string]$Path, [Parameter(Mandatory)]$Artifact)
    if (-not $Path -or -not (Test-Path -LiteralPath $Path -PathType Leaf)) { return $false }
    $file = Get-Item -LiteralPath $Path -Force
    if (($file.Attributes -band [IO.FileAttributes]::ReparsePoint) -or $file.Length -ne [long]$Artifact.Size) { return $false }
    return ((Get-WhinsetHashFile -Path $Path) -ceq [string]$Artifact.Sha256)
}

function Get-WhinsetFoundationWutPath {
    param([AllowNull()]$Storage=$null,[string]$DataRoot='')
    $layout=Resolve-WhinsetFoundationStorage -Storage $Storage -DataRoot $DataRoot
    return ($layout.Tools + '\WUTNet\whut-net.ps1')
}

function Get-WhinsetFoundationWutState {
    param([Parameter(Mandatory)]$Artifact,[AllowNull()]$Storage=$null,[string]$DataRoot='')
    $path = Get-WhinsetFoundationWutPath -Storage $Storage -DataRoot $DataRoot
    if (-not $path) { return 'Unknown' }
    if (-not (Test-Path -LiteralPath $path)) { return 'Missing' }
    try { Assert-WhinsetFoundationNoLinks -Path $path; if (Test-WhinsetFoundationArtifact -Path $path -Artifact $Artifact) { return 'VerifiedPinned' }; foreach ($prior in @($Artifact.Previous)) { if (Test-WhinsetFoundationArtifact -Path $path -Artifact $prior) { return 'ReviewedPrevious' } } } catch { return 'UnmanagedOrChanged' }
    return 'UnmanagedOrChanged'
}

function Get-WhinsetLegacyFoundationObservation {
    param([Parameter(Mandatory)]$Artifact)
    if (-not $env:LOCALAPPDATA) { return $null }
    $path=$env:LOCALAPPDATA.TrimEnd('\')+'\Whinset\Foundation\Tools\WUTNet\whut-net.ps1'
    if (-not (Test-Path -LiteralPath $path -PathType Leaf)) { return $null }
    $status='UnmanagedOrChanged'
    try {
        Assert-WhinsetFoundationNoLinks -Path $path
        if (Test-WhinsetFoundationArtifact -Path $path -Artifact $Artifact) { $status='VerifiedPinned' }
        else { foreach ($prior in @($Artifact.Previous)) { if (Test-WhinsetFoundationArtifact -Path $path -Artifact $prior) { $status='ReviewedPrevious';break } } }
    } catch { $status='UnmanagedOrChanged' }
    return [pscustomobject]@{Key='WUTNet';Path=$path;Status=$status;Management='ExternalReadOnly';Action='ReviewCopyAndScheduledTaskSeparately';Detail='Legacy Foundation file preserved. A script copy does not update an existing scheduled task or transfer old-user authorization.'}
}

function Assert-WhinsetFoundationWindows {
    if ([Environment]::OSVersion.Platform -ne 'Win32NT' -or -not [Environment]::Is64BitProcess) { throw 'Foundation changes require 64-bit Windows 11.' }
    $os = Get-CimInstance Win32_OperatingSystem -ErrorAction Stop
    if ([int]$os.BuildNumber -lt 22000 -or [int]$os.ProductType -ne 1) { throw 'Foundation changes require Windows 11 client build 22000+.' }
    $session=Get-WhinsetGenesisEnvironment
    if ($session.Phase -ne 'Desktop' -or -not $session.IsRealUser) { throw 'Foundation deployment requires the real daily-user desktop. Use Genesis prepare for installation-stage material staging.' }
}

function Assert-WhinsetFoundationNoLinks {
    param([Parameter(Mandatory)][string]$Path)
    $cursor = [IO.Path]::GetFullPath($Path)
    while ($cursor) {
        if ((Test-Path -LiteralPath $cursor) -and ((Get-Item -LiteralPath $cursor -Force).Attributes -band [IO.FileAttributes]::ReparsePoint)) { throw 'Foundation artifact paths may not traverse reparse points.' }
        $cursor = Split-Path $cursor -Parent
    }
}

function Invoke-WhinsetFoundationRedirectCheckedGet {
    param(
        [Parameter(Mandatory)][string]$Uri,
        [Parameter(Mandatory)][string]$OutFile,
        [int]$TimeoutSeconds = 300
    )
    # Pinned hosts plus the GitHub asset CDN; every redirect hop is checked, HTTPS-only.
    $originHost = ([Uri]$Uri).Host
    $approvedHosts = @($originHost, 'github.com', 'raw.githubusercontent.com', 'objects.githubusercontent.com') | Select-Object -Unique
    $currentUri = $Uri
    for ($hop = 0; $hop -le 5; $hop++) {
        $request = [Net.HttpWebRequest]::Create($currentUri)
        $request.Method = 'GET'
        $request.AllowAutoRedirect = $false
        $request.Timeout = 60000
        $request.ReadWriteTimeout = [Math]::Max(60000, [Math]::Min($TimeoutSeconds, 1200) * 1000)
        $request.KeepAlive = $false
        $request.UserAgent = 'Whinset/3.1.0-beta.1'
        $defaultProxy = [Net.WebRequest]::DefaultWebProxy
        if ($null -ne $defaultProxy) { $request.Proxy = $defaultProxy }
        $response = $null
        try {
            $response = [Net.HttpWebResponse]$request.GetResponse()
            $stream = $response.GetResponseStream()
            $target = [IO.File]::Create($OutFile)
            try { $stream.CopyTo($target) } finally { $target.Dispose(); $stream.Dispose() }
            return
        } catch [Net.WebException] {
            $webEx = $_.Exception
            $redirect = $null
            if ($webEx.Response) { $redirect = [Net.HttpWebResponse]$webEx.Response }
            $status = if ($redirect) { [int]$redirect.StatusCode } else { 0 }
            if ($redirect -and $status -in @(301, 302, 303, 307, 308)) {
                $location = [string]$redirect.Headers['Location']
                $redirect.Close(); $redirect = $null
                $next = $null
                if ($location) { try { $next = New-Object Uri([Uri]$currentUri, $location) } catch { $next = $null } }
                if (-not $next) { throw 'Foundation artifact download returned an invalid redirect Location.' }
                if ($next.Scheme -ne 'https' -or $next.Host -notin $approvedHosts) { throw "Foundation artifact download redirected to an unapproved endpoint at hop $($hop + 1): $($next.Host)" }
                $currentUri = $next.AbsoluteUri
                continue
            }
            if ($redirect) { $redirect.Close() }
            throw
        } finally {
            if ($response) { $response.Dispose() }
        }
    }
    throw 'Foundation artifact download exceeded 5 redirect hops.'
}

function Save-WhinsetFoundationArtifact {
    param([Parameter(Mandatory)]$Artifact, [Parameter(Mandatory)][string]$Directory, [switch]$Offline)
    # Paths are data only; downloads and verification do not execute any file.
    $dir = [IO.Path]::GetFullPath($Directory)
    $target = Join-Path $dir ([string]$Artifact.FileName)
    Assert-WhinsetFoundationNoLinks -Path $target
    if (Test-Path -LiteralPath $target) {
        if (-not (Test-WhinsetFoundationArtifact -Path $target -Artifact $Artifact)) { throw 'Existing artifact failed verification. It was not overwritten.' }
        return $target
    }
    if ($Offline) { throw 'Pinned local artifact is missing; no network requested.' }
    if (-not (Test-Path -LiteralPath $dir -PathType Container)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
    Assert-WhinsetFoundationNoLinks -Path $target
    $temporary = Join-Path $dir ('.whinset-download-' + [guid]::NewGuid().ToString('N') + '.tmp')
    $previousTls = [Net.ServicePointManager]::SecurityProtocol
    try {
        if ($PSVersionTable.PSVersion.Major -lt 6) { [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12 }
        Invoke-WhinsetFoundationRedirectCheckedGet -Uri $Artifact.Url -OutFile $temporary
        if (-not (Test-WhinsetFoundationArtifact -Path $temporary -Artifact $Artifact)) { throw 'Downloaded artifact size or SHA-256 did not match the reviewed pin.' }
        [IO.File]::Move($temporary,$target)
        return $target
    } finally {
        [Net.ServicePointManager]::SecurityProtocol = $previousTls
        if (Test-Path -LiteralPath $temporary -PathType Leaf) { Remove-Item -LiteralPath $temporary -Force -ErrorAction SilentlyContinue }
    }
}

function Install-WhinsetFoundationWutNet {
    param([Parameter(Mandatory)]$Artifact, [string]$ArtifactDirectory='', [switch]$Offline, [switch]$Upgrade,[AllowNull()]$Storage=$null,[string]$DataRoot='')
    Assert-WhinsetFoundationWindows
    $layout=Resolve-WhinsetFoundationStorage -Storage $Storage -DataRoot $DataRoot
    Assert-WhinsetStorageBindings -Storage $layout
    $target = Get-WhinsetFoundationWutPath -Storage $layout
    $root = Get-WhinsetFoundationRoot -Storage $layout
    [void](Assert-WhinsetStoragePath -Path $layout.Tools)
    [void](Assert-WhinsetStoragePath -Path $layout.State)
    Assert-WhinsetFoundationNoLinks -Path $target
    Assert-WhinsetFoundationNoLinks -Path $root
    $dir = Split-Path $target -Parent
    $sid = [string](Get-WhinsetMachineIdentity).UserSid
    if($layout.Layout -eq 'LegacyDataRoot'){Initialize-WhinsetPrivateRunDirectory -Path $layout.Root}
    Initialize-WhinsetOwnedStorageDirectory -Path $layout.State -Storage $layout -Role State
    Initialize-WhinsetOwnedStorageDirectory -Path $root -Storage $layout -Role State
    Initialize-WhinsetOwnedStorageDirectory -Path $dir -Storage $layout -Role Tools
    Assert-WhinsetPrivatePath -Path $dir -UserSid $sid
    # Do not adopt, overwrite or downgrade an independently installed/modified script.
    $mutex = New-Object Threading.Mutex($false,('Local\Whinset-Foundation-WUTNet-' + $sid))
    $held = $false
    try {
        try { $held = $mutex.WaitOne(0) } catch [Threading.AbandonedMutexException] { $held=$true }
        if (-not $held) { throw 'Another Foundation WUTNet operation is active.' }
        $status = Get-WhinsetFoundationWutState -Artifact $Artifact -Storage $layout
        if ($status -eq 'VerifiedPinned') { Assert-WhinsetPrivatePath -Path $target -UserSid $sid; return 'AlreadyVerified' }
        if ($status -ne 'Missing' -and -not ($Upgrade -and $status -eq 'ReviewedPrevious')) { throw 'Existing WUTNet script preserved; only explicit update may replace a reviewed previous hash.' }
        if ($Upgrade -and $status -eq 'Missing') { throw 'Update does not install missing WUTNet. Use foundation apply.' }
        if ($status -eq 'ReviewedPrevious') { Assert-WhinsetPrivatePath -Path $target -UserSid $sid }
        $download = Join-Path $dir ('staging-' + [guid]::NewGuid().ToString('N'))
        try {
            if ($ArtifactDirectory) { $source = Join-Path ([IO.Path]::GetFullPath($ArtifactDirectory)) $Artifact.FileName; Assert-WhinsetFoundationNoLinks -Path $source; if (-not (Test-WhinsetFoundationArtifact -Path $source -Artifact $Artifact)) { throw 'Local WUTNet artifact missing or failed hash verification.' } }
            else { if ($Offline) { throw 'Offline WUTNet install requires -ArtifactDirectory.' }; $source = Save-WhinsetFoundationArtifact -Artifact $Artifact -Directory $download }
            if (-not (Test-Path -LiteralPath $download -PathType Container)) { New-Item -ItemType Directory -Path $download | Out-Null }
            Assert-WhinsetPrivatePath -Path $download -UserSid $sid
            $staged = Join-Path $download 'verified.ps1'
            Copy-Item -LiteralPath $source -Destination $staged
            if (-not (Test-WhinsetFoundationArtifact -Path $staged -Artifact $Artifact)) { throw 'Staged WUTNet digest mismatch.' }
            Assert-WhinsetPrivatePath -Path $staged -UserSid $sid
            if ($status -eq 'ReviewedPrevious') {
                if ((Get-WhinsetFoundationWutState -Artifact $Artifact -Storage $layout) -ne 'ReviewedPrevious') { throw 'WUTNet changed during staging; refusing replacement.' }
                $backup = Join-Path $dir ('whut-net.previous-' + [guid]::NewGuid().ToString('N') + '.ps1.bak')
                [IO.File]::Replace($staged,$target,$backup)
                return 'UpdatedVerified'
            }
            [IO.File]::Move($staged,$target)
            return 'InstalledVerified'
        } finally { if (Test-Path -LiteralPath $download -PathType Container) { Remove-Item -LiteralPath $download -Recurse -Force -ErrorAction SilentlyContinue } }
    } finally { if ($held) { $mutex.ReleaseMutex() }; $mutex.Dispose() }
}

function Get-WhinsetFoundationNetworkChecks {
    param([switch]$Offline,[switch]$Detailed)
    $checks = @()
    $checks += [pscustomobject]@{ Name='Windows time'; Status='OBSERVED'; Detail=([DateTimeOffset]::Now.ToString('o') + '; compare with trusted time if TLS fails') }
    if ([Environment]::OSVersion.Platform -eq 'Win32NT') {
        try {
            $up=@(Get-NetAdapter -ErrorAction Stop | Where-Object Status -eq 'Up').Count
            $defaults=@(Get-NetRoute -DestinationPrefix '0.0.0.0/0' -ErrorAction Stop).Count
            $checks += [pscustomobject]@{Name='Adapters/default IPv4 routes';Status=$(if($up -gt 0 -and $defaults -gt 0){'OBSERVED'}else{'WARN'});Detail=("Up adapters: $up; default routes: $defaults; does not establish Internet access")}
        } catch { $checks += [pscustomobject]@{Name='Adapters/default IPv4 routes';Status='UNKNOWN';Detail='Native network inventory unavailable.'} }
        try {
            $proxy=Get-ItemProperty -LiteralPath 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Internet Settings' -ErrorAction Stop
            $enabled=$proxy.PSObject.Properties['ProxyEnable'] -and [int]$proxy.ProxyEnable -ne 0
            $pac=$proxy.PSObject.Properties['AutoConfigURL'] -and -not [string]::IsNullOrWhiteSpace([string]$proxy.AutoConfigURL)
            $checks += [pscustomobject]@{Name='Current-user Windows proxy';Status='OBSERVED';Detail=("Static proxy enabled: $enabled; PAC present: $pac; no addresses or credentials printed")}
        } catch { $checks += [pscustomobject]@{Name='Current-user Windows proxy';Status='UNKNOWN';Detail='Registry proxy state unavailable.'} }
    }
    if ($Offline -or -not $Detailed) { $checks += [pscustomobject]@{ Name='Public HTTPS'; Status='NOT RUN'; Detail='Use -Detailed (without -Offline) for public endpoint checks.' }; return $checks }
    $previousTls = [Net.ServicePointManager]::SecurityProtocol
    try {
        if ($PSVersionTable.PSVersion.Major -lt 6) { [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12 }
        foreach ($endpoint in @('https://github.com/','https://vault.bitwarden.com/','https://vault.bitwarden.eu/')) {
            try { $r=Invoke-WebRequest -Uri $endpoint -Method Head -UseBasicParsing -TimeoutSec 10 -MaximumRedirection 3 -ErrorAction Stop; $checks += [pscustomobject]@{Name=$endpoint; Status='PASS'; Detail=('HTTP ' + $r.StatusCode + '; endpoint only, not vault authentication')} }
            catch { $checks += [pscustomobject]@{Name=$endpoint; Status='WARN'; Detail='HTTPS probe failed; inspect DNS, time, proxy and network manually.'} }
        }
    } finally { [Net.ServicePointManager]::SecurityProtocol=$previousTls }
    return $checks
}

function Invoke-WhinsetFoundation {
    param([Parameter(Mandatory)][string]$Verb,[string]$Profile='', [string[]]$Package=@(), [string[]]$Exclude=@(), [string]$ArtifactDirectory='', [switch]$Offline, [switch]$Detailed, [switch]$AcceptAgreements, [int]$MaxAttempts=2,[int]$InstallTimeoutSeconds=3600,[AllowNull()]$Storage=$null,[string]$DataRoot='',[string]$StateDirectory='')
    $verb=$Verb.ToLowerInvariant()
    if ($verb -notin @('plan','apply','doctor','fetch','repair','update-check','update-plan','update-apply')) { throw 'Foundation supports plan, apply, doctor, fetch, repair; update supports check, plan, apply.' }
    $layout=Resolve-WhinsetFoundationStorage -Storage $Storage -DataRoot $DataRoot
    $bindingError=''
    if ($verb -ne 'repair' -and -not ($verb -eq 'fetch' -and $ArtifactDirectory)) {
        try {
            if($layout.Layout -eq 'SplitRoots' -and @($layout.Bindings).Count -eq 0){$bound=ConvertTo-WhinsetStorageRequest -Storage $layout;$bound.Bindings=@(Get-WhinsetStorageBindings -Storage $layout);$layout=Get-WhinsetStorageLayout -Storage $bound}
            Assert-WhinsetStorageBindings -Storage $layout
        } catch { $bindingError=$_.Exception.Message }
    }
    $storageRequest=ConvertTo-WhinsetStorageRequest -Storage $layout
    if ($StateDirectory -and $StateDirectory.TrimEnd('\') -ine $layout.State) { throw 'Foundation state must use the configured storage State role.' }
    $spec=Get-WhinsetFoundationSpec
    $maintenance=$verb -like 'update-*' -or $verb -eq 'doctor'
    $keys=@(Resolve-WhinsetFoundationKeys -Profile $Profile -Package $Package -Exclude $Exclude -Maintenance:$maintenance)
    $report=[ordered]@{ Version=$script:WhinsetVersion; Command=$verb; Packages=$keys; ExitCode=0; Ok=$true; Results=@(); Checks=@(); CorePlan=$null; Storage=$layout; LegacySources=@(); Notes=@('Foundation uses the same storage layout as applications and development tools. In SplitRoots, supported custom targets use the configured drive; other software uses its vendor-managed location.','No vault, subscription, portal credentials, VPN or TUN configuration is read or changed.','WUTNet v1.5.0 Clash Verge adaptation is not implemented; configure clients manually.') }
    if ($bindingError) {
        $report.Checks += [pscustomobject]@{Name='Storage volume bindings';Status='BLOCKED';Detail=$bindingError}
        $report.ExitCode=2
        if($verb -in @('apply','update-apply','fetch')){$report.Results=@($keys | ForEach-Object {[pscustomobject]@{Key=$_;Status='Blocked';Action='ReviewStorage';Detail='Storage binding could not be confirmed. No runtime or artifact write was started.'}});$report.Ok=$false;return [pscustomobject]$report}
    } elseif($verb -ne 'repair' -and -not($verb -eq 'fetch' -and $ArtifactDirectory)) { $report.Checks += [pscustomobject]@{Name='Storage volume bindings';Status='PASS';Detail='Configured roles bound to current volume identity; reviewed existing bindings were preserved.'} }
    if ('WUTNet' -in $keys) { $legacy=Get-WhinsetLegacyFoundationObservation -Artifact @($spec.Artifacts | Where-Object Key -eq 'WUTNet')[0]; if($legacy){$report.LegacySources=@($legacy)} }
    if ($verb -eq 'repair') {
        if ($Offline) { throw 'App Installer registration repair is not part of offline artifact verification.' }
        Assert-WhinsetFoundationWindows
        if ($Package.Count -or $Exclude.Count -or $Profile -or $ArtifactDirectory) { throw 'foundation repair only repairs current-user App Installer registration.' }
        try {
            Add-AppxPackage -RegisterByFamilyName -MainPackage Microsoft.DesktopAppInstaller_8wekyb3d8bbwe -ErrorAction Stop | Out-Null
            $wg=Get-WhinsetWingetVersion
            $ok=$wg.Available -and $wg.Version -and ([version]$wg.Version -ge [version]'1.8.0')
            $report.Results=@([pscustomobject]@{Key='WinGet';Status=$(if($ok){'Available'}else{'ManualRequired'});Detail='Registration requested; open a new shell or install App Installer from the official Microsoft Store if still missing.'})
            if (-not $ok) { $report.ExitCode=5 }
        } catch { $report.Results=@([pscustomobject]@{Key='WinGet';Status='ManualRequired';Detail='Registration failed. Microsoft Store App Installer: https://apps.microsoft.com/detail/9NBLGGH4NNS1'}); $report.ExitCode=5 }
    } elseif ($verb -eq 'fetch') {
        if (-not $ArtifactDirectory -and -not $Offline -and $env:OS -eq 'Windows_NT') { Assert-WhinsetFoundationWindows }
        if (-not $ArtifactDirectory) { $ArtifactDirectory=$layout.Artifacts; Assert-WhinsetStorageBindings -Storage $layout; [void](Assert-WhinsetStoragePath -Path $ArtifactDirectory); if(-not $Offline){if($layout.Layout -eq 'LegacyDataRoot'){Initialize-WhinsetPrivateRunDirectory -Path $layout.Root};Initialize-WhinsetOwnedStorageDirectory -Path $ArtifactDirectory -Storage $layout -Role Artifacts} }
        foreach ($key in $keys) {
            $artifact=@($spec.Artifacts | Where-Object Key -eq $key)[0]
            try {
                $path=Save-WhinsetFoundationArtifact -Artifact $artifact -Directory $ArtifactDirectory -Offline:$Offline
                $sig='NotApplicable'
                if ($artifact.Kind -ne 'PinnedScript') { if ($Offline) { $sig='NotCheckedOffline' } elseif ([Environment]::OSVersion.Platform -eq 'Win32NT') { try { $sig=[string](Get-AuthenticodeSignature -LiteralPath $path).Status } catch { $sig='Unknown' } } else { $sig='UnknownNonWindows' } }
                $report.Results+= [pscustomobject]@{Key=$key;Status='HashVerified';Detail=$path;Signature=$sig;Kind=$artifact.Kind}
            } catch { $report.Results+= [pscustomobject]@{Key=$key;Status='Failed';Detail=$_.Exception.Message};$report.ExitCode=1 }
        }
        $report.Notes+= 'Files are x64 rescue artifacts. Bitwarden is portable, not installed browser integration. Authenticode result is independent of hash verification; review before manual use. Nothing was launched.'
    } else {
        if ($verb -in @('apply','update-apply')) { Assert-WhinsetFoundationWindows }
        $catalogPath=Join-Path (Get-WhinsetRepositoryRoot) 'config\packages.json'
        $appKeys=@($keys | Where-Object { $_ -ne 'WUTNet' })
        $wg=Get-WhinsetWingetVersion
        $wingetOk=$false
        if ($wg.Available -and $wg.Version) { try { $wingetOk=([version]$wg.Version -ge [version]'1.8.0') } catch {} }
        $report.Checks+= [pscustomobject]@{Name='WinGet';Status=$(if($wingetOk){'PASS'}else{'WARN'});Detail=$(if($wingetOk){$wg.Version}else{'Use foundation repair or fetch verified rescue files; no global L0 block.'})}
        $report.Checks+= [pscustomobject]@{Name='PowerShell session';Status='OBSERVED';Detail=$PSVersionTable.PSVersion.ToString()}
        if ($verb -eq 'doctor') {
            try { Assert-WhinsetFoundationWindows; $report.Checks+= [pscustomobject]@{Name='Windows 11 client';Status='PASS';Detail='64-bit process and supported build observed.'} } catch { $report.Checks+= [pscustomobject]@{Name='Windows 11 client';Status='FAIL';Detail=$_.Exception.Message}; $report.ExitCode=5 }
            $report.Checks+= @(Get-WhinsetFoundationNetworkChecks -Offline:$Offline -Detailed:$Detailed)
        }
        if ($appKeys.Count -gt 0) {
            try { $report.CorePlan=New-WhinsetPlan -CatalogPath $catalogPath -Profile Custom -Package $appKeys -ApplicationsOnly -Offline:($Offline -or -not $wingetOk) -MaxAttempts $MaxAttempts -InstallTimeoutSeconds $InstallTimeoutSeconds -Storage $storageRequest -AcceptAgreements:($verb -eq 'apply') }
            catch { $report.Notes+= 'Could not build WinGet plan: ' + $_.Exception.Message; if ($verb -eq 'apply') { $report.ExitCode=1 } }
        }
        if ($report.CorePlan -and @($report.CorePlan.Blockers).Count -gt 0) { $report.Notes+='Core plan is blocked: ' + (@($report.CorePlan.Blockers) -join '; '); if($verb -in @('plan','apply')){$report.ExitCode=2} }
        $applyResult=$null
        if ($verb -eq 'apply' -and $appKeys.Count -gt 0 -and -not $Offline -and $wingetOk -and $report.CorePlan -and @($report.CorePlan.Blockers).Count -eq 0) {
            try {
                $stateRoot=$layout.State
                $applyResult=Invoke-WhinsetApplyPlan -Plan $report.CorePlan -StateRoot $stateRoot -AcceptAgreements
                $report.ExitCode=[int]$applyResult.ExitCode
                $report.Notes+= ('Core run ID: ' + $applyResult.Plan.RunId + '; state: ' + $stateRoot)
            } catch { $report.ExitCode=1; $report.Notes+= 'WinGet batch failed: ' + $_.Exception.Message }
        }
        foreach ($key in $keys) {
            $artifact=@($spec.Artifacts | Where-Object Key -eq $key)[0]
            $status='Unknown'; $detail=''; $inventory='Unknown'; $versionEvidence=''; $ops=@(); $actualPath=''; $directoryCompliance='Unknown'
            if ($key -eq 'WUTNet') {
                $inventory=if($bindingError){'Unknown'}else{Get-WhinsetFoundationWutState -Artifact $artifact -Storage $layout}
                $status=$inventory
                if($inventory -in @('VerifiedPinned','ReviewedPrevious')){$actualPath=Get-WhinsetFoundationWutPath -Storage $layout;$directoryCompliance='Compliant'}
                $detail='Pinned v' + $artifact.Version + '; requires PowerShell 7.2+ for execution, not for copying. Configure and register auto-login using WUTNet itself.'
                if ($verb -eq 'apply' -and $report.ExitCode -ne 3010 -and $report.ExitCode -ne 4 -and -not ($applyResult -and $applyResult.PSObject.Properties['StopAll'] -and $applyResult.StopAll)) {
                    try { $status=Install-WhinsetFoundationWutNet -Artifact $artifact -ArtifactDirectory $ArtifactDirectory -Offline:$Offline -Storage $layout; $actualPath=Get-WhinsetFoundationWutPath -Storage $layout; $directoryCompliance='Compliant'; $detail=$actualPath + '; setup/login/install are manual.' }
                    catch { $status='Failed';$detail=$_.Exception.Message; if ($report.ExitCode -eq 0) { $report.ExitCode=1 } }
                } elseif ($verb -eq 'update-apply') {
                    if ($inventory -eq 'VerifiedPinned') { $status='CurrentReviewedPin' }
                    elseif ($inventory -eq 'Missing') { $status='NotInstalled' }
                    elseif ($inventory -eq 'ReviewedPrevious') {
                        try { $status=Install-WhinsetFoundationWutNet -Artifact $artifact -ArtifactDirectory $ArtifactDirectory -Offline:$Offline -Upgrade -Storage $layout; $detail='Updated stable script path; backup retained. Validate WUTNet and reinstall its scheduled task manually if required.' } catch { $status='Failed';$detail=$_.Exception.Message;$report.ExitCode=1 }
                    } else { $status='ManualReview'; $detail='Unrecognized existing script; preserved. Upgrade only from a reviewed new Foundation pin.'; $report.ExitCode=1 }
                } elseif ($verb -eq 'apply') { $status='Deferred';$detail='Complete reboot or review UAC cancellation, then rerun.' }
                if ($Detailed -and -not $Offline -and $verb -in @('update-check','update-plan')) {
                    try { $latest=Invoke-RestMethod -Uri 'https://api.github.com/repos/styayur/wutnet/releases/latest' -UseBasicParsing -TimeoutSec 15 -Headers @{'User-Agent'='Whinset-Foundation'} -ErrorAction Stop; if ([string]$latest.tag_name -match '^v\d+\.\d+\.\d+$') { $detail+=' Official latest tag: ' + $latest.tag_name + ' (metadata only; never executed).'} } catch { $detail+=' Latest-tag lookup unavailable.' }
                }
            } else {
                if ($report.CorePlan) {
                    $ops=@($report.CorePlan.Operations | Where-Object { $_.Kind -eq 'package' -and $_.PackageKey -eq $key })
                    if ($ops.Count) { $inventory=[string]$ops[0].InventoryStatus; if($ops[0].PSObject.Properties['Observation']){$actualPath=[string]$ops[0].Observation.Path;$directoryCompliance=[string]$ops[0].Observation.DirectoryCompliance} }
                }
                $status=$inventory; $detail='Existing software is observed without taking ownership; manual verified rescue: ' + $artifact.FileName
                if ($report.CorePlan -and $ops.Count -and $ops[0].PSObject.Properties['Observation']) { $detail+='; actual path: ' + [string]$ops[0].Observation.Path + '; directory: ' + [string]$ops[0].Observation.DirectoryCompliance }
                if ($verb -eq 'apply') {
                    if ($applyResult) {
                        $records=@($applyResult.State.Operations | Where-Object { $_.Id -eq "package:$key" })
                        if ($records.Count) { $status=[string]$records[0].Status; if($records[0].PSObject.Properties['RecoveryData'] -and $records[0].RecoveryData -and $records[0].RecoveryData.PSObject.Properties['ActualPath']){$actualPath=[string]$records[0].RecoveryData.ActualPath;$directoryCompliance=[string]$records[0].RecoveryData.DirectoryCompliance} }
                    } elseif ($inventory -ne 'Installed') { $status='Failed'; $detail='WinGet is unavailable or this application could not be identified. Other selected tools continue.'; if ($report.ExitCode -eq 0) { $report.ExitCode=1 } }
                } elseif ($verb -like 'update-*') {
                    if ($verb -in @('update-check','update-plan') -and $wingetOk -and -not $Offline -and $inventory -eq 'Installed') {
                        $ids=@{PowerShell7='Microsoft.PowerShell';ClashVerge='ClashVergeRev.ClashVergeRev';Bitwarden='Bitwarden.Bitwarden'}
                        try { $v=Invoke-WhinsetExternalCommand -FilePath 'winget.exe' -ArgumentList @('list','--id',$ids[$key],'--exact','--source','winget','--disable-interactivity') -TimeoutSeconds 60; if ($v.Success) { $versionEvidence=[string]$v.Output } else { $versionEvidence='WinGet version inventory unavailable.' } } catch { $versionEvidence='WinGet version inventory unavailable.' }
                    }
                    if ($key -eq 'PowerShell7') {
                        $detail='Use Microsoft Update or exact WinGet upgrade; recheck the actual directory. No automatic downgrade.'
                        if ($verb -eq 'update-apply') {
                            if ($inventory -eq 'Installed' -and $wingetOk -and -not $Offline -and ($layout.Layout -eq 'SplitRoots' -or $key -in @($layout.Policy.SystemInstallExceptions))) {
                                Assert-WhinsetStorageBindings -Storage $layout
                                try { $r=Invoke-WhinsetExternalCommand -FilePath 'winget.exe' -ArgumentList @('upgrade','--id','Microsoft.PowerShell','--exact','--source','winget','--accept-source-agreements','--accept-package-agreements','--disable-interactivity') -TimeoutSeconds $InstallTimeoutSeconds; if ($r.Success) {
                                    $catalog=Read-WhinsetCatalog -Path $catalogPath
                                    $package=@($catalog.Packages | Where-Object Key -eq $key)[0]
                                    $probe=Test-WhinsetPackageInstalled -Package $package -AcceptAgreements
                                    $observation=Get-WhinsetPackageDiscovery -Package $package -Storage $layout -Probe $probe
                                    if ($observation.Status -eq 'Installed' -and ($layout.Layout -eq 'SplitRoots' -or $observation.DirectoryCompliance -in @('Compliant','Exception'))) { $status='UpgradedVerified';$detail+=' Actual path: ' + $observation.Path + '; directory: ' + $observation.DirectoryCompliance } else { $status='UpgradeNeedsReview';$detail='Upgrade returned success but actual package/path validation needs review.';$report.ExitCode=1 }
                                } elseif (-not $r.TimedOut -and $r.ExitCode -eq -1978335189) { $status='NoApplicableUpgrade' } else { $status='UpgradeNeedsReview';$detail='WinGet exit ' + $r.ExitCode; $report.ExitCode=1 } } catch { $status='Failed';$detail='WinGet upgrade could not be completed.';$report.ExitCode=1 }
                            } elseif ($inventory -eq 'Missing') { $status='NotInstalled' } else { $status='ManualReview';$detail='PowerShell upgrade needs a verified installation and an available package source.';$report.ExitCode=1 }
                        }
                    } else { $status='NativeUpdater'; $detail='Use the application native stable updater; no subscriptions, vault data or configuration changes.' }
                }
            }
            $action = 'Review'
            if ($verb -eq 'plan') { if ($inventory -in @('Installed','VerifiedPinned')) { $action='Keep' } elseif ($key -eq 'WUTNet' -and $inventory -eq 'Missing') { $action='VerifyAndCopy' } elseif ($key -ne 'WUTNet' -and $wingetOk -and -not $Offline -and $report.CorePlan -and @($report.CorePlan.Blockers).Count -eq 0) { $action='WinGetInstall' } else { $action='ManualReview' } }
            if ($verb -like 'update-*') { if ($key -eq 'WUTNet' -and $inventory -eq 'ReviewedPrevious') { $action='ReplaceReviewedScript' } elseif ($key -eq 'PowerShell7' -and $inventory -eq 'Installed') { $action='ExactWinGetUpgrade' } elseif ($key -in @('Bitwarden','ClashVerge')) { $action='NativeUpdater' } else { $action='KeepOrReview' } }
            $report.Results+= [pscustomobject][ordered]@{Key=$key;Status=$status;Action=$action;Inventory=$inventory;Detail=$detail;VersionEvidence=$versionEvidence;ActualPath=$actualPath;DirectoryCompliance=$directoryCompliance;TargetPath=$(if($key -eq 'WUTNet'){Get-WhinsetFoundationWutPath -Storage $layout}else{Get-WhinsetPackageLocation -Key $key -Storage $layout});Initialization=$(if($key -eq 'WUTNet'){'ManualCampusSetup'}elseif($key -eq 'Bitwarden'){'ManualLoginAndSync'}elseif($key -eq 'ClashVerge'){'ManualSubscriptionAndConnectivity'}else{'NotVerifiedByInstallation'});RescueVersion=$artifact.Version;RescueUrl=$artifact.Url;Sha256=$artifact.Sha256}
        }
        if ($verb -eq 'doctor') { $report.Checks+= @([pscustomobject]@{Name='Bitwarden vault';Status='MANUAL';Detail='Login, sync and Windows Hello are user-verified only.'},[pscustomobject]@{Name='Clash subscription/TUN';Status='MANUAL';Detail='Verify startup, subscription refresh and last working profile in the application.'},[pscustomobject]@{Name='WUTNet portal/compatibility';Status='MANUAL';Detail='No campus request or credential read. Run WUTNet diagnose/status yourself; those may write its own logs.'}) }
        if ($verb -eq 'doctor' -and @($report.Results | Where-Object { $_.Status -eq 'UnmanagedOrChanged' }).Count -gt 0) { $report.ExitCode=5 }
        if ($verb -eq 'apply' -and $report.ExitCode -eq 0 -and @($report.Results | Where-Object { $_.Status -notin @('Succeeded','AlreadyInstalled','InstalledVerified','AlreadyVerified','Installed') }).Count -gt 0) { $report.ExitCode=1 }
    }
    $report.Ok=($report.ExitCode -eq 0)
    return [pscustomobject]$report
}

function Write-WhinsetFoundationHuman {
    param([Parameter(Mandatory)]$Report)
    Write-Output ('Whinset ' + $Report.Version + ' Foundation / ' + $Report.Command + ' | exit ' + $Report.ExitCode)
    foreach ($row in @($Report.Results)) { Write-Output ('  [' + $row.Status + '] ' + $row.Key + ': ' + $row.Detail); if ($row.PSObject.Properties['Action']) { Write-Output ('    Action: ' + $row.Action) }; if ($row.PSObject.Properties['Signature']) { Write-Output ('    Authenticode: ' + $row.Signature) }; if ($row.PSObject.Properties['VersionEvidence'] -and $row.VersionEvidence) { Write-Output $row.VersionEvidence } }
    foreach ($row in @($Report.Checks)) { Write-Output ('  [' + $row.Status + '] ' + $row.Name + ': ' + $row.Detail) }
    if ($Report.CorePlan -and $Report.Command -eq 'plan') { Write-WhinsetPlanHuman -Plan $Report.CorePlan }
}
