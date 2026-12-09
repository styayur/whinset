#requires -Version 5.1
<#
.SYNOPSIS
Runs the existing non-installer suites on Windows PowerShell 5.1 and PowerShell 7.
.DESCRIPTION
Creates a new private run below a non-system NTFS validation directory. Each
suite gets a separate child process, TMP/TEMP, stdout/stderr and result files.
No software is installed, no UAC prompt is requested, and no Windows feature is
repaired. Full Hardening uses real temporary NTFS ACLs while keeping UAC and
operations simulated. This is not the G01-G33 native installation acceptance.
.EXAMPLE
powershell.exe -NoProfile -File .\scripts\Test-GenesisWindows.ps1
.EXAMPLE
pwsh.exe -NoProfile -File .\scripts\Test-GenesisWindows.ps1 -ShellTests Skip
.EXAMPLE
powershell.exe -NoProfile -File .\scripts\Test-GenesisWindows.ps1 -PowerShell7Path D:\apps\PowerShell\pwsh.exe
#>
[CmdletBinding()]
param(
    [string]$ValidationRoot='D:\temp\whinset-validation',
    [ValidateSet('Auto','Skip','Require')][string]$ShellTests='Auto',
    [string]$PowerShell7Path='',
    [string]$GitBashPath='',
    [ValidateRange(30,3600)][int]$SuiteTimeoutSeconds=900
)
$ErrorActionPreference='Stop'
Set-StrictMode -Version Latest
$repository=Split-Path $PSScriptRoot -Parent
$utf8=New-Object Text.UTF8Encoding($false)
$runDirectory=''
$boundVolumeId=''
$userSid=''
$stopRemaining=$false
$hostResults=New-Object Collections.Generic.List[object]
$suiteResults=New-Object Collections.Generic.List[object]
$notRun=New-Object Collections.Generic.List[object]
$startedAt=[DateTimeOffset]::UtcNow.ToString('o')

function Write-GenesisValidationJson {
    param([Parameter(Mandatory)][string]$Path,[Parameter(Mandatory)]$Value)
    $parent=Split-Path $Path -Parent
    [void](Assert-GenesisValidationPath -Path $parent -ExpectedVolumeId $script:boundVolumeId)
    $temporary=$Path + '.tmp-' + [guid]::NewGuid().ToString('N')
    [IO.File]::WriteAllText($temporary,($Value | ConvertTo-Json -Depth 30),$script:utf8)
    if (Test-Path -LiteralPath $Path) { [IO.File]::Replace($temporary,$Path,$null) }
    else { [IO.File]::Move($temporary,$Path) }
}

function Resolve-GenesisValidationPath {
    param([Parameter(Mandatory)][string]$Path)
    $value=$Path.Trim().Replace('/','\').TrimEnd('\')
    if ($value -notmatch '^[A-Za-z]:\\[^\\]') { throw 'ValidationRoot must be an absolute local directory below a drive, not a drive root, UNC path or relative path.' }
    $drive=$value.Substring(0,2).ToUpperInvariant()
    if ($drive -eq 'C:' -or ($env:SystemDrive -and $drive -ieq $env:SystemDrive)) { throw 'Validation files must not use C: or the Windows system drive. No fallback is provided.' }
    foreach ($part in @($value.Substring(3) -split '\\')) {
        if (-not $part -or $part -in @('.','..') -or $part -match '[<>:"|?*\x00-\x1f]' -or $part -match '[. ]$' -or $part -match '^(?i:CON|PRN|AUX|NUL|COM[1-9]|LPT[1-9])(?:\.|$)') { throw "Unsupported validation path component: $part" }
    }
    return $drive + $value.Substring(2)
}

function Assert-GenesisValidationPath {
    param([Parameter(Mandatory)][string]$Path,[string]$ExpectedVolumeId='')
    $value=Resolve-GenesisValidationPath $Path
    $letter=$value.Substring(0,1)
    $volumes=@(Get-Volume -DriveLetter $letter -ErrorAction Stop | Where-Object DriveLetter -eq $letter)
    $partitions=@(Get-Partition -DriveLetter $letter -ErrorAction Stop | Where-Object DriveLetter -eq $letter)
    if ($volumes.Count -ne 1 -or $partitions.Count -ne 1 -or $volumes[0].FileSystem -ne 'NTFS') { throw 'Validation requires a real local NTFS partition; SUBST, network paths and other filesystems are unsupported.' }
    $identity=[string]$volumes[0].UniqueId
    if ([string]::IsNullOrWhiteSpace($identity)) { throw 'The validation volume identity could not be read.' }
    if ($ExpectedVolumeId -and $identity -ine $ExpectedVolumeId) { throw 'The validation drive now refers to another volume. Tests and evidence writes have stopped.' }
    $systemLetter='C'; if ($env:SystemDrive) { $systemLetter=$env:SystemDrive.Substring(0,1) }
    foreach ($system in @('C',$systemLetter) | Select-Object -Unique) {
        $systemVolume=Get-Volume -DriveLetter $system -ErrorAction SilentlyContinue
        if ($systemVolume -and [string]$systemVolume.UniqueId -ieq $identity) { throw 'The validation path resolves to the Windows/C: volume.' }
    }
    $cursor=$value
    while ($cursor) {
        if (Test-Path -LiteralPath $cursor) {
            $item=Get-Item -LiteralPath $cursor -Force -ErrorAction Stop
            if (-not $item.PSIsContainer -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) { throw "Validation paths may not traverse files, junctions or symbolic links: $cursor" }
        }
        $cursor=Split-Path $cursor -Parent
    }
    return $identity
}

function New-GenesisValidationDirectory {
    param([Parameter(Mandatory)][string]$Path,[switch]$RequireNew)
    [void](Assert-GenesisValidationPath -Path $Path -ExpectedVolumeId $script:boundVolumeId)
    if (Test-Path -LiteralPath $Path) {
        if ($RequireNew) { throw "The dedicated validation leaf already exists and will not be reused: $Path" }
        return
    }
    $parent=Split-Path $Path -Parent
    if ($parent -and $parent.Length -gt 3 -and -not (Test-Path -LiteralPath $parent)) { New-GenesisValidationDirectory -Path $parent }
    # No -Force: a competing creator never grants this launcher ownership of an
    # existing directory. Existing shared ancestors are never chmod/chowned.
    New-Item -ItemType Directory -Path $Path -ErrorAction Stop | Out-Null
    $acl=New-Object Security.AccessControl.DirectorySecurity
    $acl.SetAccessRuleProtection($true,$false)
    $acl.SetOwner((New-Object Security.Principal.SecurityIdentifier($script:userSid)))
    foreach ($sid in @($script:userSid,'S-1-5-18','S-1-5-32-544')) {
        $identity=New-Object Security.Principal.SecurityIdentifier($sid)
        $rule=New-Object Security.AccessControl.FileSystemAccessRule($identity,'FullControl','ContainerInherit,ObjectInherit','None','Allow')
        $acl.AddAccessRule($rule)
    }
    Set-Acl -LiteralPath $Path -AclObject $acl
    [void](Assert-GenesisValidationPath -Path $Path -ExpectedVolumeId $script:boundVolumeId)
}

function ConvertTo-GenesisValidationArgument {
    param([AllowEmptyString()][string]$Argument)
    # Windows CRT quoting for ProcessStartInfo.Arguments on .NET Framework.
    $builder=New-Object Text.StringBuilder
    [void]$builder.Append('"')
    $slashes=0
    foreach ($character in $Argument.ToCharArray()) {
        if ($character -eq [char]92) { $slashes++; continue }
        if ($character -eq [char]34) { [void]$builder.Append(('\' * (2*$slashes+1))); [void]$builder.Append('"'); $slashes=0; continue }
        if ($slashes) { [void]$builder.Append(('\' * $slashes)); $slashes=0 }
        [void]$builder.Append($character)
    }
    if ($slashes) { [void]$builder.Append(('\' * (2*$slashes))) }
    [void]$builder.Append('"')
    return $builder.ToString()
}

function Find-WhinsetValidationGitBash {
    param([string]$ExplicitPath='')
    $requested=$ExplicitPath
    if (-not $requested) { $requested=[string]$env:WHINSET_TEST_GIT_BASH }
    if ($requested) {
        $full=[IO.Path]::GetFullPath($requested)
        if ((Split-Path $full -Leaf) -ieq 'bash.exe' -and (Test-Path -LiteralPath $full -PathType Leaf)) { return $full }
        return ''
    }
    $git=Get-Command git.exe -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($git) {
        $bin=Split-Path $git.Source -Parent
        if ((Split-Path $bin -Leaf) -in @('bin','cmd')) {
            $candidate=Join-Path (Split-Path $bin -Parent) 'bin/bash.exe'
            if (Test-Path -LiteralPath $candidate -PathType Leaf) { return [IO.Path]::GetFullPath($candidate) }
        }
    }
    if ($env:ProgramFiles) {
        $candidate=Join-Path $env:ProgramFiles 'Git/bin/bash.exe'
        if (Test-Path -LiteralPath $candidate -PathType Leaf) { return [IO.Path]::GetFullPath($candidate) }
    }
    return ''
}

function Invoke-GenesisValidationProcess {
    param([Parameter(Mandatory)][string]$FilePath,[string[]]$Arguments=@(),[Parameter(Mandatory)][string]$TemporaryDirectory,[int]$TimeoutSeconds=900,[string]$Ps7Directory='')
    [void](Assert-GenesisValidationPath -Path $TemporaryDirectory -ExpectedVolumeId $script:boundVolumeId)
    $start=New-Object Diagnostics.ProcessStartInfo
    $start.FileName=$FilePath; $start.UseShellExecute=$false; $start.CreateNoWindow=$true
    $start.RedirectStandardOutput=$true; $start.RedirectStandardError=$true
    $start.WorkingDirectory=$script:repository
    if ($start.PSObject.Properties['ArgumentList']) { foreach ($argument in $Arguments) { $start.ArgumentList.Add([string]$argument) } }
    else { $start.Arguments=(@($Arguments | ForEach-Object { ConvertTo-GenesisValidationArgument $_ }) -join ' ') }
    foreach ($name in @($start.EnvironmentVariables.Keys)) { if ([string]$name -like 'WHINSET_*') { $start.EnvironmentVariables.Remove([string]$name) } }
    # These overrides exist only in the child environment. The caller's process,
    # User/Machine environment, PATH and saved Whinset configuration are untouched.
    $start.EnvironmentVariables['TMP']=$TemporaryDirectory
    $start.EnvironmentVariables['TEMP']=$TemporaryDirectory
    $start.EnvironmentVariables['WHINSET_STATE_ROOT']=Join-Path $TemporaryDirectory 'state'
    $start.EnvironmentVariables['WHINSET_LEGACY_STATE_ROOT']=Join-Path $TemporaryDirectory 'legacy-state'
    $start.EnvironmentVariables['WHINSET_INSTALL_ROOT']=Join-Path $TemporaryDirectory 'cli'
    $start.EnvironmentVariables['WHINSET_MUTEX_NAME']='Local\Whinset-validation-' + [guid]::NewGuid().ToString('N')
    $start.EnvironmentVariables['PSModuleAnalysisCachePath']=Join-Path $TemporaryDirectory 'module-analysis-cache'
    $start.EnvironmentVariables['POWERSHELL_TELEMETRY_OPTOUT']='1'
    if ($Ps7Directory) { $start.EnvironmentVariables['PATH']=$Ps7Directory + ';' + $start.EnvironmentVariables['PATH'] }
    $process=New-Object Diagnostics.Process; $process.StartInfo=$start
    $watch=[Diagnostics.Stopwatch]::StartNew()
    $timedOut=$false; $termination='NotNeeded'; $exitCode=$null; $output=''; $errorText=''; $captureComplete=$true
    try {
        if (-not $process.Start()) { throw 'The validation process did not start.' }
        $stdout=$process.StandardOutput.ReadToEndAsync(); $stderr=$process.StandardError.ReadToEndAsync()
        $nextNotice=30
        while (-not $process.WaitForExit(1000)) {
            if ($watch.Elapsed.TotalSeconds -ge $TimeoutSeconds) {
                $timedOut=$true
                try {
                    $killTree=$process.GetType().GetMethod('Kill',[type[]]@([bool]))
                    if ($null -ne $killTree) { $process.Kill($true); $termination='ProcessTree' }
                    else { $process.Kill(); $termination='ParentOnly; inspect descendants before retrying' }
                } catch { $termination='TerminationFailed; inspect the process tree' }
                [void]$process.WaitForExit(5000)
                break
            }
            if ($watch.Elapsed.TotalSeconds -ge $nextNotice) { Write-Host ('  Still running ({0}s)...' -f [int]$watch.Elapsed.TotalSeconds); $nextNotice+=30 }
        }
        if ($process.HasExited) { $exitCode=$process.ExitCode }
        if (-not $stdout.IsCompleted) { [void]$stdout.Wait(5000) }
        if (-not $stderr.IsCompleted) { [void]$stderr.Wait(5000) }
        if ($stdout.IsCompleted) { $output=$stdout.Result } else { $captureComplete=$false; $output='Output stream did not close; inspect remaining descendants.' }
        if ($stderr.IsCompleted) { $errorText=$stderr.Result } else { $captureComplete=$false; $errorText='Error stream did not close; inspect remaining descendants.' }
    } catch { $errorText=[string]$_; $captureComplete=$false }
    finally { $watch.Stop(); $process.Dispose() }
    return [pscustomobject]@{ ExitCode=$exitCode; TimedOut=$timedOut; DurationSeconds=[Math]::Round($watch.Elapsed.TotalSeconds,3); Output=$output; Error=$errorText; CaptureComplete=$captureComplete; Termination=$termination }
}

function Save-GenesisValidationProcessLogs {
    param([Parameter(Mandatory)][string]$Directory,[Parameter(Mandatory)]$Result)
    [void](Assert-GenesisValidationPath -Path $Directory -ExpectedVolumeId $script:boundVolumeId)
    $stdout=Join-Path $Directory 'stdout.log'; $stderr=Join-Path $Directory 'stderr.log'
    [IO.File]::WriteAllText($stdout,[string]$Result.Output,$script:utf8)
    [IO.File]::WriteAllText($stderr,[string]$Result.Error,$script:utf8)
    return [pscustomobject]@{ Stdout=$stdout; Stderr=$stderr }
}

function New-GenesisValidationSummary {
    param([string]$Status,[int]$ExitCode,[bool]$MandatoryReady,[bool]$ShellReady,[string]$Detail='')
    return [pscustomobject][ordered]@{
        SchemaVersion=1; Suite='Whinset Genesis Windows non-installer validation'; StartedAt=$script:startedAt; UpdatedAt=[DateTimeOffset]::UtcNow.ToString('o')
        Status=$Status; ExitCode=$ExitCode; Detail=$Detail; Directory=$script:runDirectory
        MandatorySuitesReady=$MandatoryReady; ShellMatrixReady=$ShellReady; ValidationReady=($MandatoryReady -and $ShellReady)
        NativeWindowsAcceptance='NOT RUN'; G01_G33='NOT RUN; this launcher does not establish the full acceptance matrix'
        Scope='Deterministic suites under actual Windows PowerShell hosts; full Hardening uses real temporary NTFS ACLs with simulated UAC and operations'
        NoInstaller=$true; UacRequested=$false; PersistentEnvironmentChanges=$false; ShellTestsMode=$ShellTests
        Caller=[pscustomobject]@{PowerShellVersion=$PSVersionTable.PSVersion.ToString();Edition=$PSVersionTable.PSEdition;Platform=[Environment]::OSVersion.Platform.ToString();Is64BitProcess=[Environment]::Is64BitProcess}
        VolumeUniqueId=$script:boundVolumeId; Hosts=@($script:hostResults.ToArray()); Suites=@($script:suiteResults.ToArray()); NotRun=@($script:notRun.ToArray())
    }
}

foreach ($item in @('Vendor installers and real application updates','Actual UAC approval/cancellation and privilege transition','WinPE/OOBE preparation and desktop handoff','Real reboot and interrupted installation recovery','Physical drive removal/reassignment during an operation','Installed uv/fnm downloads and real cache-placement observation','Full G01-G33 manual acceptance')) {
    $notRun.Add([pscustomobject]@{ Name=$item; Status='NOT RUN'; Reason='Outside this non-installer launcher scope.' })
}

if ([Environment]::OSVersion.Platform -ne [PlatformID]::Win32NT) {
    $unsupported=New-GenesisValidationSummary -Status Unsupported -ExitCode 5 -MandatoryReady $false -ShellReady $false -Detail 'Actual Windows is required. No validation directory or file was created.'
    Write-Output ($unsupported | ConvertTo-Json -Depth 10)
    exit 5
}

try {
    if (-not [Environment]::Is64BitProcess) { throw 'Use a 64-bit PowerShell host. No elevation or host installation is attempted.' }
    $identity=[Security.Principal.WindowsIdentity]::GetCurrent()
    $userSid=$identity.User.Value
    if ($userSid -in @('S-1-5-18','S-1-5-19','S-1-5-20')) { throw 'Run this launcher in the signed-in desktop user session, not SYSTEM or a service account.' }
    if (Test-Path -LiteralPath 'HKLM:\SYSTEM\CurrentControlSet\Control\MiniNT') { throw 'WinPE is outside this validation launcher. Continue after Windows desktop sign-in.' }
    $setup=Get-ItemProperty -LiteralPath 'HKLM:\SYSTEM\Setup' -ErrorAction Stop
    foreach ($flag in @('SystemSetupInProgress','OOBEInProgress')) { if ($setup.PSObject.Properties[$flag] -and [int]$setup.$flag -ne 0) { throw 'Windows setup/OOBE is still in progress. Continue after desktop sign-in.' } }
    $os=Get-CimInstance Win32_OperatingSystem -ErrorAction Stop
    if ([int]$os.BuildNumber -lt 22000 -or [int]$os.ProductType -ne 1) { throw 'This acceptance launcher requires a Windows 11 client installation.' }
    $ValidationRoot=Resolve-GenesisValidationPath $ValidationRoot
    $boundVolumeId=Assert-GenesisValidationPath $ValidationRoot
    New-GenesisValidationDirectory -Path $ValidationRoot
    $runId=[DateTimeOffset]::UtcNow.ToString('yyyyMMdd-HHmmss') + '-' + [guid]::NewGuid().ToString('N')
    $runDirectory=Join-Path $ValidationRoot $runId
    New-GenesisValidationDirectory -Path $runDirectory -RequireNew
    $summaryPath=Join-Path $runDirectory 'summary.json'
    Write-Host "Validation evidence: $runDirectory"
    Write-Host 'No installers, UAC prompts, reboots or Windows feature repair will run.'

    $ps51=Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
    if (-not $PowerShell7Path) {
        $command=Get-Command pwsh.exe -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
        if ($command) { $PowerShell7Path=$command.Source }
        else { $candidate=Join-Path $env:ProgramFiles 'PowerShell\7\pwsh.exe'; if (Test-Path -LiteralPath $candidate -PathType Leaf) { $PowerShell7Path=$candidate } }
    }
    if ($PowerShell7Path) { $PowerShell7Path=[IO.Path]::GetFullPath($PowerShell7Path) }
    $hostSpecs=@([pscustomobject]@{Key='powershell51';Name='Windows PowerShell 5.1';Path=$ps51;Major=5;Minor=1;Edition='Desktop'},[pscustomobject]@{Key='powershell7';Name='PowerShell 7';Path=$PowerShell7Path;Major=7;Minor=-1;Edition='Core'})
    $probeCode='[pscustomobject]@{Version=$PSVersionTable.PSVersion.ToString();Edition=$PSVersionTable.PSEdition;Is64BitProcess=[Environment]::Is64BitProcess;Platform=[Environment]::OSVersion.Platform.ToString();UserSid=[Security.Principal.WindowsIdentity]::GetCurrent().User.Value;TemporaryDirectory=[IO.Path]::GetTempPath()} | ConvertTo-Json -Compress'
    foreach ($hostSpec in $hostSpecs) {
        $hostDirectory=Join-Path $runDirectory $hostSpec.Key
        New-GenesisValidationDirectory -Path $hostDirectory -RequireNew
        $probeDirectory=Join-Path $hostDirectory 'host-probe'
        New-GenesisValidationDirectory -Path $probeDirectory -RequireNew
        $probeTemp=Join-Path $probeDirectory 'tmp'
        New-GenesisValidationDirectory -Path $probeTemp -RequireNew
        $record=[ordered]@{Key=$hostSpec.Key;Name=$hostSpec.Name;Path=$hostSpec.Path;Status='NOT RUN';Version='';Edition='';ExitCode=$null;Detail='Executable unavailable';Stdout='';Stderr=''}
        if ($hostSpec.Path -and (Test-Path -LiteralPath $hostSpec.Path -PathType Leaf)) {
            $probeResult=Invoke-GenesisValidationProcess -FilePath $hostSpec.Path -Arguments @('-NoLogo','-NoProfile','-ExecutionPolicy','Bypass','-Command',$probeCode) -TemporaryDirectory $probeTemp -TimeoutSeconds 30
            $logs=Save-GenesisValidationProcessLogs -Directory $probeDirectory -Result $probeResult
            $record.ExitCode=$probeResult.ExitCode; $record.Stdout=$logs.Stdout; $record.Stderr=$logs.Stderr
            try {
                if ($probeResult.ExitCode -ne 0 -or $probeResult.TimedOut -or -not $probeResult.CaptureComplete) { throw 'Host probe could not complete.' }
                $probe=$probeResult.Output | ConvertFrom-Json
                $version=[version]$probe.Version
                if ($version.Major -ne $hostSpec.Major -or ($hostSpec.Minor -ge 0 -and $version.Minor -ne $hostSpec.Minor) -or $probe.Edition -cne $hostSpec.Edition -or -not $probe.Is64BitProcess -or $probe.Platform -cne 'Win32NT' -or $probe.UserSid -cne $userSid) { throw 'Host version, architecture, platform or user identity did not match the required host.' }
                if ([string]$probe.TemporaryDirectory.TrimEnd('\') -ine $probeTemp) { throw 'The host ignored its dedicated non-C temporary directory.' }
                $record.Status='Available'; $record.Version=$probe.Version; $record.Edition=$probe.Edition; $record.Detail='Actual host probe succeeded.'
            } catch { $record.Status='FAIL'; $record.Detail=[string]$_ }
        }
        $hostResults.Add([pscustomobject]$record)
    }
    $ps7Available=@($hostResults | Where-Object { $_.Key -eq 'powershell7' -and $_.Status -eq 'Available' }).Count -eq 1
    $ps7Directory=''; if ($ps7Available) { $ps7Directory=Split-Path $PowerShell7Path -Parent }

    # Fixed, reviewed non-installer suite list. DisposablePackageTest is excluded.
    $suites=@(
        [pscustomobject]@{Name='legacy';File='Run-Tests.ps1';Evidence=$false},
        [pscustomobject]@{Name='whinset';File='Run-WhinsetTests.ps1';Evidence=$false},
        [pscustomobject]@{Name='selection';File='Run-SelectionRegressionTests.ps1';Evidence=$false},
        [pscustomobject]@{Name='execution';File='Run-ExecutionRegressionTests.ps1';Evidence=$true},
        [pscustomobject]@{Name='storage';File='Run-StorageRegressionTests.ps1';Evidence=$true},
        [pscustomobject]@{Name='uv-guard';File='Run-UvGuardTests.ps1';Evidence=$true},
        [pscustomobject]@{Name='reinstall-wizard';File='Run-ReinstallWizardTests.ps1';Evidence=$false},
        [pscustomobject]@{Name='foundation';File='Run-FoundationTests.ps1';Evidence=$false},
        [pscustomobject]@{Name='genesis-storage';File='Run-GenesisStorageTests.ps1';Evidence=$true},
        [pscustomobject]@{Name='genesis-plan';File='Run-GenesisPlanTests.ps1';Evidence=$false},
        [pscustomobject]@{Name='genesis-discovery';File='Run-GenesisDiscoveryTests.ps1';Evidence=$false},
        [pscustomobject]@{Name='genesis-workflow';File='Run-GenesisWorkflowTests.ps1';Evidence=$false},
        [pscustomobject]@{Name='genesis-security';File='Run-GenesisSecurityTests.ps1';Evidence=$false},
        [pscustomobject]@{Name='light-launcher';File='Run-LightLauncherTests.ps1';Evidence=$false},
        [pscustomobject]@{Name='light-execution';File='Run-LightExecutionTests.ps1';Evidence=$false},
        [pscustomobject]@{Name='hardening-full';File='Run-HardeningTests.ps1';Evidence=$true}
    )
    $cmd=Join-Path $env:SystemRoot 'System32\cmd.exe'
    $bash=Find-WhinsetValidationGitBash -ExplicitPath $GitBashPath
    $nu=Get-Command nu.exe -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    $missingShells=@()
    foreach ($h in $hostResults) { if ($h.Status -ne 'Available') { $missingShells+=$h.Name } }
    if (-not (Test-Path -LiteralPath $cmd -PathType Leaf)) { $missingShells+='CMD' }
    if (-not $bash) { $missingShells+='Git Bash (set -GitBashPath or WHINSET_TEST_GIT_BASH, or expose the real Git bin/cmd directory on PATH)' }
    if (-not $nu) { $notRun.Add([pscustomobject]@{Name='Optional Nushell adapter';Status='NOT RUN';Reason='nu.exe unavailable; no installation is requested and the required shell matrix may still pass.'}) }
    if ($ShellTests -eq 'Skip') { $shellReason='Skipped explicitly by -ShellTests Skip.' }
    elseif ($missingShells.Count) { $shellReason='Required shell unavailable: ' + ($missingShells -join '; ') }
    else { $shellReason='' }

    foreach ($hostRecord in $hostResults) {
        $hostSuites=@($suites) + @([pscustomobject]@{Name='shells';File='Run-ShellTests.ps1';Evidence=$true})
        foreach ($suite in $hostSuites) {
            $reason=''
            if ($hostRecord.Status -ne 'Available') { $reason='Required PowerShell host unavailable or failed its version probe.' }
            elseif ($stopRemaining) { $reason='A previous child timed out; remaining tests are deferred until its process tree is inspected.' }
            elseif ($suite.Name -eq 'shells') { $reason=$shellReason }
            if ($reason) {
                $suiteResults.Add([pscustomobject]@{Host=$hostRecord.Key;Suite=$suite.Name;File=$suite.File;Status='NOT RUN';ExitCode=$null;Detail=$reason;Stdout='';Stderr='';Evidence='';DurationSeconds=0;TimedOut=$false})
                continue
            }
            $directory=Join-Path (Join-Path $runDirectory $hostRecord.Key) $suite.Name
            New-GenesisValidationDirectory -Path $directory -RequireNew
            $temporary=Join-Path $directory 'tmp'
            New-GenesisValidationDirectory -Path $temporary -RequireNew
            $testFile=Join-Path (Join-Path $repository 'tests') $suite.File
            if (-not (Test-Path -LiteralPath $testFile -PathType Leaf)) { throw "The reviewed test file is missing: $testFile" }
            $hash=(Get-FileHash -LiteralPath $testFile -Algorithm SHA256).Hash.ToLowerInvariant()
            $evidence=''; $arguments=@('-NoLogo','-NoProfile','-ExecutionPolicy','Bypass','-File',$testFile)
            if ($suite.Evidence) { $evidence=Join-Path $directory 'results.json'; $arguments+=@('-EvidencePath',$evidence) }
            if ($suite.Name -eq 'shells') { $arguments+=@('-RequireGitBash','-GitBashPath',$bash) }
            # Never pass -PortableOnly to full Hardening; native ACL cases must run.
            Write-Host ("Running {0}: {1}" -f $hostRecord.Name,$suite.Name)
            $result=Invoke-GenesisValidationProcess -FilePath $hostRecord.Path -Arguments $arguments -TemporaryDirectory $temporary -TimeoutSeconds $SuiteTimeoutSeconds -Ps7Directory $ps7Directory
            $logs=Save-GenesisValidationProcessLogs -Directory $directory -Result $result
            $status='PASS'; $detail='The existing test process completed successfully.'
            if ($result.ExitCode -ne 0 -or $result.TimedOut -or -not $result.CaptureComplete) { $status='FAIL'; $detail='Test process failed, timed out or did not close its output streams.' }
            if ($result.TimedOut) { $stopRemaining=$true; $detail+=' ' + $result.Termination }
            if ($suite.Evidence -and $status -eq 'PASS') {
                try {
                    if (-not (Test-Path -LiteralPath $evidence -PathType Leaf)) { throw 'The suite did not write its required evidence file.' }
                    $payload=Get-Content -LiteralPath $evidence -Raw -Encoding UTF8 | ConvertFrom-Json
                    if (-not $payload.PSObject.Properties['Results'] -or @($payload.Results).Count -eq 0) { throw 'The suite evidence contains no result records.' }
                    if (@($payload.Results | Where-Object { $_.Status -eq 'FAIL' }).Count) { throw 'The suite evidence reports failed cases.' }
                    if ($suite.Name -eq 'hardening-full') {
                        if (-not $payload.PSObject.Properties['PortableOnly'] -or $payload.PortableOnly -ne $false -or @($payload.Results | Where-Object { $_.Status -ne 'PASS' }).Count) { throw 'Full Hardening did not execute every native ACL and deterministic case.' }
                    }
                    if ($suite.Name -eq 'shells') {
                        $required=@('PowerShell 5.1','PowerShell 7','CMD launcher','Git Bash adapter')
                        foreach ($name in $required) {
                            $cases=@($payload.Results | Where-Object { $_.Shell -eq $name })
                            if ($cases.Count -ne 4 -or @($cases | Where-Object { $_.Status -ne 'PASS' }).Count) { throw "The required shell matrix is incomplete: $name" }
                        }
                    }
                } catch { $status='FAIL'; $detail=[string]$_ }
            }
            $suiteResults.Add([pscustomobject]@{Host=$hostRecord.Key;Suite=$suite.Name;File=$suite.File;SourceSha256=$hash;Status=$status;ExitCode=$result.ExitCode;Detail=$detail;Stdout=$logs.Stdout;Stderr=$logs.Stderr;Evidence=$evidence;DurationSeconds=$result.DurationSeconds;TimedOut=$result.TimedOut})
            Write-Host ("  {0}; exit={1}; {2}s" -f $status,$result.ExitCode,$result.DurationSeconds)
            Write-GenesisValidationJson -Path $summaryPath -Value (New-GenesisValidationSummary -Status Running -ExitCode 5 -MandatoryReady $false -ShellReady $false)
        }
    }
    $mandatory=@($suiteResults | Where-Object Suite -ne 'shells')
    $shellRecords=@($suiteResults | Where-Object Suite -eq 'shells')
    $mandatoryReady=(@($hostResults | Where-Object Status -eq 'Available').Count -eq 2 -and $mandatory.Count -eq (2*$suites.Count) -and @($mandatory | Where-Object Status -ne 'PASS').Count -eq 0)
    $shellReady=($shellRecords.Count -eq 2 -and @($shellRecords | Where-Object Status -ne 'PASS').Count -eq 0)
    $failed=@($hostResults | Where-Object Status -eq 'FAIL').Count + @($suiteResults | Where-Object Status -eq 'FAIL').Count
    $exitCode=5; $status='Incomplete'
    if ($failed) { $exitCode=1; $status='Failed' }
    elseif ($mandatoryReady -and $shellReady) { $exitCode=0; $status='ValidationReady' }
    $report=New-GenesisValidationSummary -Status $status -ExitCode $exitCode -MandatoryReady $mandatoryReady -ShellReady $shellReady -Detail 'Native installation, UAC, OOBE, reboot and G01-G33 acceptance remain NOT RUN regardless of these results.'
    Write-GenesisValidationJson -Path $summaryPath -Value $report
    Write-Host "Summary: $summaryPath"
    Write-Host ("MandatorySuitesReady={0}; ShellMatrixReady={1}; ValidationReady={2}; exit={3}" -f $mandatoryReady,$shellReady,$report.ValidationReady,$exitCode)
    Write-Host 'NativeWindowsAcceptance: NOT RUN. Temporary fixtures and all evidence remain inside this dedicated run.'
    exit $exitCode
} catch {
    $failure=[string]$_
    $report=New-GenesisValidationSummary -Status Failed -ExitCode 1 -MandatoryReady $false -ShellReady $false -Detail $failure
    if ($runDirectory -and (Test-Path -LiteralPath $runDirectory -PathType Container)) {
        try { Write-GenesisValidationJson -Path (Join-Path $runDirectory 'summary.json') -Value $report }
        catch { [Console]::Error.WriteLine('The verified evidence location is no longer writable; no fallback location was used.') }
    }
    [Console]::Error.WriteLine("Genesis Windows validation stopped: $failure")
    Write-Output ($report | ConvertTo-Json -Depth 12)
    exit 1
}
