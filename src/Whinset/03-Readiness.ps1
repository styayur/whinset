function Test-WhinsetPackageManagerHost {
    return ([Environment]::OSVersion.Platform -eq [PlatformID]::Win32NT)
}

function Test-WhinsetPackageManagerVersion {
    param([Parameter(Mandatory)]$Observation)
    if (-not $Observation.Available -or -not $Observation.Version) { return $false }
    try { return ([version]$Observation.Version -ge [version]'1.8.0') } catch { return $false }
}

function Invoke-WhinsetPackageManagerRegistration {
    # Microsoft documents this registration request for a new user's first login.
    # Use inbox Windows PowerShell even when the CLI was launched under pwsh.
    $hostPath=Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
    if ($env:PROCESSOR_ARCHITEW6432) { $hostPath=Join-Path $env:SystemRoot 'Sysnative\WindowsPowerShell\v1.0\powershell.exe' }
    $command='$ErrorActionPreference="Stop"; try { Add-AppxPackage -RegisterByFamilyName -MainPackage Microsoft.DesktopAppInstaller_8wekyb3d8bbwe -ErrorAction Stop; exit 0 } catch { [Console]::Error.WriteLine($_.Exception.Message); exit 1 }'
    return (Invoke-WhinsetExternalCommand -FilePath $hostPath -ArgumentList @('-NoLogo','-NoProfile','-NonInteractive','-ExecutionPolicy','Bypass','-Command',$command) -TimeoutSeconds 120)
}

function Initialize-WhinsetPackageManager {
    if (-not (Test-WhinsetPackageManagerHost)) {
        return [pscustomobject]@{Ready=$false;Changed=$false;StopAll=$true;Detail='软件安装需要 Windows 11 桌面。';ErrorDetails=$null}
    }
    $initial=Get-WhinsetWingetVersion
    if (Test-WhinsetPackageManagerVersion -Observation $initial) {
        return [pscustomobject]@{Ready=$true;Changed=$false;StopAll=$false;Detail='WinGet is ready.';ErrorDetails=$null}
    }
    if ($env:WHINSET_PROGRESS -eq '1') { Write-Host '软件安装服务 · 正在准备' }
    $registration=$null;$details=$null
    try {
        $registration=Invoke-WhinsetPackageManagerRegistration
        Update-WhinsetSessionPath
        if ($env:LOCALAPPDATA) {
            $aliasDirectory=Join-Path $env:LOCALAPPDATA 'Microsoft\WindowsApps'
            if ((Test-Path -LiteralPath $aliasDirectory -PathType Container) -and $aliasDirectory -notin @($env:Path -split ';')) {
                $env:Path=$env:Path.TrimEnd(';')+';'+$aliasDirectory
            }
        }
        $current=Get-WhinsetWingetVersion
        # Registration and alias activation can complete asynchronously.
        if (-not (Test-WhinsetPackageManagerVersion -Observation $current) -and $registration.Success) {
            Start-Sleep -Seconds 2
            $current=Get-WhinsetWingetVersion
        }
        if (Test-WhinsetPackageManagerVersion -Observation $current) {
            return [pscustomobject]@{Ready=$true;Changed=$true;StopAll=$false;Detail='已恢复当前账户的软件安装服务。';ErrorDetails=$null}
        }
        $details=ConvertTo-WhinsetErrorDetails -ErrorRecord ([pscustomobject]@{
            Message='WinGet was not ready after requesting App Installer registration.'
            Command='Add-AppxPackage';Arguments='-RegisterByFamilyName -MainPackage Microsoft.DesktopAppInstaller_8wekyb3d8bbwe'
            ExitCode=$registration.ExitCode;Output=$registration.Output;ErrorOutput=$registration.Error
        }) -Phase Configuration
    } catch { $details=ConvertTo-WhinsetErrorDetails -ErrorRecord $_ -Phase Configuration }
    return [pscustomobject]@{
        Ready=$false;Changed=$false;StopAll=$false
        Detail='软件安装服务仍不可用。请在 Microsoft Store 安装或更新“应用安装程序”，完成后再次双击 Run.bat。https://apps.microsoft.com/detail/9NBLGGH4NNS1'
        ErrorDetails=$details
    }
}
