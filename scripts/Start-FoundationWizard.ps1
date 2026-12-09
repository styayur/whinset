#requires -Version 5.1
[CmdletBinding()]
param([ValidateSet('wizard','plan','apply')][string]$Mode='wizard',[string]$SettingsPath='')
$ErrorActionPreference='Stop'
$root=Split-Path $PSScriptRoot -Parent
# Explicit legacy flags retain the old wizard behavior.
if ($PSBoundParameters.ContainsKey('Mode') -or $SettingsPath) {
    & (Join-Path $PSScriptRoot 'Start-Reinstall.ps1') -Mode $Mode -SettingsPath $SettingsPath
    exit $LASTEXITCODE
}
try {
    if ([Environment]::OSVersion.Platform -ne 'Win32NT' -or -not [Environment]::Is64BitProcess) { throw '请使用 64 位 Windows 11。' }
    Import-Module (Join-Path $root 'src\Whinset.psd1') -Force
    Write-Host 'Whinset 2.2.0 — Foundation' -ForegroundColor Cyan
    Write-Host '本地构建，尚未完成 Windows 实机验收。请先查看计划。'
    Write-Host '  1  L0 Foundation（通用：PowerShell 7、Clash Verge Rev、Bitwarden）'
    Write-Host '  2  L0 WHUT（通用 + WUTNet）'
    Write-Host '  3  L0 自选（可单独安装每项）'
    Write-Host '  4  原重装向导（开发环境；要求非 C 盘）'
    Write-Host '  5  L0 Doctor（只读诊断）'
    Write-Host '  6  L0 更新检查（只读）'
    Write-Host '  7  App Installer 注册恢复（明确确认后执行）'
    Write-Host '  8  准备 / 校验离线救援文件（不执行安装器）'
    $choice=Read-Host '请选择 [1-8]，Q 退出'
    if ($choice -eq '4') { & (Join-Path $PSScriptRoot 'Start-Reinstall.ps1'); exit $LASTEXITCODE }
    if ($choice -eq '5') { Invoke-Whinset foundation doctor | Out-Host; exit $global:LASTEXITCODE }
    if ($choice -eq '6') { Invoke-Whinset update check -Detailed | Out-Host; exit $global:LASTEXITCODE }
    if ($choice -eq '7') {
        Write-Host '仅尝试重新注册当前用户已有的 Microsoft App Installer，不自动下载或修改系统安全策略。'
        if ((Read-Host '输入 APPLY 执行') -cne 'APPLY') { exit 3 }
        Invoke-Whinset foundation repair -AcceptAgreements | Out-Host; exit $global:LASTEXITCODE
    }
    if ($choice -eq '8') {
        Write-Host '救援包均为 x64 固定版本；Bitwarden 为便携版，完整下载约 539 MB。'
        $dir=Read-Host '输入救援文件目录（完整路径，Q 退出）'
        if (-not $dir -or $dir -eq 'Q') { exit 3 }
        $raw=Read-Host '输入 Key（逗号分隔）[PowerShell7,ClashVerge,Bitwarden,WUTNet]'
        if (-not $raw) { $raw='PowerShell7,ClashVerge,Bitwarden,WUTNet' }
        $fetchKeys=@($raw -split ',' | ForEach-Object { $_.Trim() })
        $verify=(Read-Host '输入 FETCH 下载，或 VERIFY 只校验已有文件')
        if ($verify -cnotin @('FETCH','VERIFY')) { exit 3 }
        Invoke-Whinset foundation fetch -Package $fetchKeys -ArtifactDirectory $dir -Offline:($verify -ceq 'VERIFY') | Out-Host
        exit $global:LASTEXITCODE
    }
    if ($choice -notin @('1','2','3')) { exit 3 }
    $selection=@{Profile='Foundation'}
    if ($choice -eq '2') { $selection.Profile='WHUT' }
    if ($choice -eq '3') {
        $raw=Read-Host '输入 Key（PowerShell7,ClashVerge,Bitwarden,WUTNet；逗号分隔）'
        if (-not $raw) { exit 3 }
        $selection.Profile='Custom'; $selection.Package=@($raw -split ',' | ForEach-Object { $_.Trim() })
    }
    $folder=Read-Host '已有离线救援文件目录？输入完整路径；留空联网；Q 退出'
    if ($folder -eq 'Q') { exit 3 }
    if ($folder) { $selection.ArtifactDirectory=$folder; $selection.Offline=$true }
    Invoke-Whinset foundation plan @selection | Out-Host
    if ($global:LASTEXITCODE -ne 0) { exit $global:LASTEXITCODE }
    Write-Host 'L0 不要求 D 盘。软件可以使用系统盘；WinGet 正常安装可能请求 UAC。Bitwarden、代理及校园网凭据必须自行配置。'
    if ((Read-Host '核对计划与厂商协议后输入 APPLY；其他内容取消') -cne 'APPLY') { exit 3 }
    Invoke-Whinset foundation apply @selection -AcceptAgreements | Out-Host
    $code=$global:LASTEXITCODE
    Write-Host '配置与恢复说明：docs\FOUNDATION.zh-CN.md。没有自动重启或常驻 Whinset 服务。'
    exit $code
} catch { [Console]::Error.WriteLine(('Foundation: ' + $_.Exception.Message)); exit 2 }
