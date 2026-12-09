#requires -Version 5.1
<#
.SYNOPSIS
    First-run wizard for the reviewed Whinset reinstall package.
.DESCRIPTION
    Uses Windows PowerShell 5.1. All input remains data. Plan mode is read-only;
    wizard/apply modes still require a typed APPLY after a successful plan.
#>
[CmdletBinding()]
param(
    [ValidateSet('wizard','plan','apply')][string]$Mode = 'wizard',
    [string]$SettingsPath = ''
)

function Resolve-ReinstallDataRoot {
    param([Parameter(Mandatory)][string]$Path)
    if ([string]::IsNullOrWhiteSpace($Path)) { throw 'DataRoot 不能为空。请输入例如 D:\Whinset 的完整路径。' }
    $value = $Path.Trim().Replace('/','\').TrimEnd('\')
    if ($value -notmatch '^[A-Za-z]:\\[^\\]') { throw 'DataRoot 必须是本地盘符下的独立目录，例如 D:\Whinset；不能是盘符根目录、网络路径或环境变量。' }
    $drive = $value.Substring(0,2).ToUpperInvariant()
    if ($drive -eq 'C:' -or ($env:SystemDrive -and $drive -ieq $env:SystemDrive)) { throw 'DataRoot 不能位于 C 盘或 Windows 系统盘；不会退回 C 盘。' }
    foreach ($part in @($value.Substring(3) -split '\\')) {
        if (-not $part -or $part -in @('.','..') -or $part -match '[<>:"|?*\x00-\x1f]' -or $part -match '[. ]$' -or $part -match '^(?i:CON|PRN|AUX|NUL|COM[1-9]|LPT[1-9])(?:\.|$)') {
            throw "DataRoot 包含不支持的目录名：$part"
        }
    }
    return $drive + $value.Substring(2)
}

function Read-ReinstallSettings {
    param([Parameter(Mandatory)][string]$Path)
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { throw "找不到设置文件：$Path。请重新完整解压安装包。" }
    $file = Get-Item -LiteralPath $Path -Force -ErrorAction Stop
    if ($file.Attributes -band [IO.FileAttributes]::ReparsePoint) { throw '设置文件不能是符号链接或目录联接。' }
    if ($file.Length -gt 65536) { throw 'reinstall.json 超过 64 KiB，请仅保留文档中的设置字段。' }
    $raw = Get-Content -LiteralPath $Path -Raw -Encoding UTF8 -ErrorAction Stop
    if ([string]::IsNullOrWhiteSpace($raw) -or -not $raw.TrimStart().StartsWith('{')) { throw 'reinstall.json 的最外层必须是 JSON 对象，不能是数组或标量。' }
    try { $settings = $raw | ConvertFrom-Json -ErrorAction Stop }
    catch { throw "reinstall.json 不是有效 JSON：$($_.Exception.Message)" }
    if ($null -eq $settings -or $settings -isnot [pscustomobject] -or $settings -is [array]) { throw 'reinstall.json 的最外层必须是 JSON 对象。' }
    $fields = @('DataRoot','Packages','PythonVersion','ConfigureEnvironment','AllowSystemInstall','SkipCondaInit')
    foreach ($property in $settings.PSObject.Properties) {
        if ($property.Name -cnotin $fields) { throw "reinstall.json 存在未知字段或字段大小写不正确：$($property.Name)" }
    }
    foreach ($field in $fields) {
        if (-not $settings.PSObject.Properties[$field]) { throw "reinstall.json 缺少字段：$field" }
    }
    if ($settings.DataRoot -isnot [string]) { throw 'DataRoot 必须是字符串；首次运行可设为 ""。' }
    $root = $settings.DataRoot
    if ($root.Length -gt 0) { $root = Resolve-ReinstallDataRoot -Path $root }
    if ($settings.Packages -isnot [array] -or $settings.Packages.Count -eq 0) { throw 'Packages 必须是非空 JSON 数组，例如 ["Notepad3","SevenZip"]。' }
    $seen = @{}
    foreach ($key in $settings.Packages) {
        if ($key -isnot [string] -or $key -notmatch '^[A-Za-z0-9][A-Za-z0-9._+-]*$') { throw 'Packages 每一项必须是软件目录中的完整 Key 字符串，不能包含空白或命令。' }
        if ($seen.ContainsKey($key)) { throw "Packages 中存在重复 Key：$key" }
        $seen[$key] = $true
    }
    if ($settings.PythonVersion -isnot [string] -or $settings.PythonVersion -notmatch '^3\.[0-9]+(?:\.[0-9]+)?$') { throw 'PythonVersion 必须是稳定版本字符串，例如 "3.15" 或 "3.15.2"。' }
    foreach ($field in @('ConfigureEnvironment','AllowSystemInstall','SkipCondaInit')) {
        if ($settings.$field -isnot [bool]) { throw "$field 必须是 JSON 布尔值 true 或 false，不能加引号。" }
    }
    return [pscustomobject][ordered]@{
        DataRoot = $root
        Packages = [string[]]@($settings.Packages)
        PythonVersion = [string]$settings.PythonVersion
        ConfigureEnvironment = [bool]$settings.ConfigureEnvironment
        AllowSystemInstall = [bool]$settings.AllowSystemInstall
        SkipCondaInit = [bool]$settings.SkipCondaInit
    }
}

function Get-ReinstallPackageOptions {
    param([Parameter(Mandatory)][string]$Path)
    $catalog = Get-Content -LiteralPath $Path -Raw -Encoding UTF8 -ErrorAction Stop | ConvertFrom-Json -ErrorAction Stop
    if ($null -eq $catalog -or $catalog.Packages -isnot [array]) { throw '软件目录 packages.json 无效，请重新完整解压安装包。' }
    $seen = @{}
    foreach ($item in $catalog.Packages) {
        if ($null -eq $item -or $item.Key -isnot [string] -or $item.Key -notmatch '^[A-Za-z0-9][A-Za-z0-9._+-]*$' -or $seen.ContainsKey($item.Key)) { throw '软件目录包含无效或重复的 Key。' }
        $seen[$item.Key] = $true
        [pscustomobject]@{ Key = $item.Key; Name = [string]$item.Name; Id = [string]$item.Id }
    }
}

function Resolve-ReinstallPackageKeys {
    param([Parameter(Mandatory)][string[]]$Keys, [Parameter(Mandatory)][object[]]$Catalog)
    $byKey = @{}
    foreach ($item in $Catalog) { $byKey[$item.Key] = $item.Key }
    $seen = @{}
    foreach ($key in $Keys) {
        if ([string]::IsNullOrWhiteSpace($key) -or $key -notmatch '^[A-Za-z0-9][A-Za-z0-9._+-]*$' -or -not $byKey.ContainsKey($key)) { throw "未知的软件 Key：$key。请选择菜单中列出的完整 Key。" }
        $canonical = [string]$byKey[$key]
        if ($seen.ContainsKey($canonical)) { throw "重复的软件 Key：$canonical" }
        $seen[$canonical] = $true
        Write-Output $canonical
    }
    if ($seen.Count -eq 0) { throw '至少选择一个软件 Key。' }
}

function Read-ReinstallAnswer {
    param([Parameter(Mandatory)][string]$Prompt)
    $answer = Read-Host $Prompt
    if ($null -eq $answer -or $answer.Trim() -match '^(?i:q|quit|exit)$') { throw [OperationCanceledException]::new('用户取消了向导。') }
    return $answer.Trim()
}

function Get-ReinstallVolumes {
    $systemIds = @()
    $systemLetters = @('C')
    if ($env:SystemDrive) { $systemLetters += $env:SystemDrive.Substring(0,1) }
    foreach ($letter in @($systemLetters | Select-Object -Unique)) {
        $systemVolume = Get-Volume -DriveLetter $letter -ErrorAction SilentlyContinue
        if ($systemVolume) { $systemIds += [string]$systemVolume.UniqueId }
    }
    foreach ($volume in @(Get-Volume -ErrorAction Stop | Sort-Object DriveLetter)) {
        $letter = [string]$volume.DriveLetter
        if ($letter -notmatch '^[A-Za-z]$' -or $letter -in $systemLetters -or $volume.DriveType -ne 'Fixed' -or $volume.FileSystem -ne 'NTFS' -or [string]$volume.UniqueId -in $systemIds) { continue }
        # A drive-letter partition is required: SUBST and mapped drives are not eligible.
        $partitions = @(Get-Partition -DriveLetter $letter -ErrorAction SilentlyContinue | Where-Object { [string]$_.DriveLetter -ieq $letter })
        if ($partitions.Count -ne 1) { continue }
        [pscustomobject]@{
            Letter = $letter.ToUpperInvariant()
            Label = [string]$volume.FileSystemLabel
            FreeGiB = [math]::Round(([double]$volume.SizeRemaining / 1GB),1)
            UniqueId = [string]$volume.UniqueId
        }
    }
}

function Assert-ReinstallDirectory {
    param([Parameter(Mandatory)][string]$Path, [Parameter(Mandatory)][object[]]$Volumes)
    $root = Resolve-ReinstallDataRoot -Path $Path
    if ($root.Substring(0,1) -notin @($Volumes | ForEach-Object { $_.Letter })) { throw '所选目录不在可用的非系统固定 NTFS 卷上。' }
    $cursor = $root
    while ($cursor) {
        if (Test-Path -LiteralPath $cursor) {
            $item = Get-Item -LiteralPath $cursor -Force -ErrorAction Stop
            if ($item.Attributes -band [IO.FileAttributes]::ReparsePoint) { throw "目录经过符号链接或目录联接，不能用作 DataRoot：$cursor" }
            if (-not $item.PSIsContainer) { throw "路径被文件占用：$cursor" }
        }
        $cursor = Split-Path -Path $cursor -Parent
    }
    if (Test-Path -LiteralPath $root -PathType Container) {
        $existing = @(Get-ChildItem -LiteralPath $root -Force -ErrorAction Stop | Select-Object -First 1)
        $runs = Join-Path (Join-Path $root 'State') 'runs'
        if ($existing.Count -gt 0 -and -not (Test-Path -LiteralPath $runs -PathType Container)) {
            throw '该目录已有其他内容。请选择新的独立目录；向导不迁移或接管现有文件夹。已建立 State\runs 的 Whinset 目录可以复用。'
        }
    }
    return $root
}

function Select-ReinstallDataRoot {
    param([Parameter(Mandatory)]$Settings)
    $volumes = @(Get-ReinstallVolumes)
    if ($volumes.Count -eq 0) { throw '没有可用的非 C、非系统固定 NTFS 盘。请先准备一个符合条件的现有本地卷，再运行向导；向导不会分区、格式化或迁移目录。' }
    Write-Host ''
    Write-Host '可用数据盘（固定 NTFS 卷）：'
    foreach ($volume in $volumes) { Write-Host ('  {0}:  {1}  可用 {2} GiB' -f $volume.Letter,$volume.Label,$volume.FreeGiB) }
    $defaultLetter = [string]$volumes[0].Letter
    if ('D' -in @($volumes.Letter)) { $defaultLetter = 'D' }
    if ($Settings.DataRoot -and $Settings.DataRoot.Substring(0,1) -in @($volumes.Letter)) { $defaultLetter = $Settings.DataRoot.Substring(0,1) }
    while ($true) {
        $choice = Read-ReinstallAnswer -Prompt "选择盘符 [$defaultLetter]，输入 Q 退出"
        if (-not $choice) { $choice = $defaultLetter }
        if ($choice -match '^([A-Za-z])(?::\\?)?$') { $choice = $Matches[1].ToUpperInvariant() }
        if ($choice -notin @($volumes.Letter)) { Write-Host '请从上方可用盘符中选择。' -ForegroundColor Yellow; continue }
        $suggested = $choice + ':\Whinset'
        if ($Settings.DataRoot -and $Settings.DataRoot.Substring(0,1) -ieq $choice) { $suggested = $Settings.DataRoot }
        while ($true) {
            $answer = Read-ReinstallAnswer -Prompt "输入独立目录的完整路径 [$suggested]（不用加引号；Q 退出）"
            if (-not $answer) { $answer = $suggested }
            try {
                $root = Assert-ReinstallDirectory -Path $answer -Volumes $volumes
                if ($root.Substring(0,1) -ine $choice) { throw "请使用刚选择的 $choice 盘，或重新运行向导更换盘符。" }
                return $root
            } catch { Write-Host $_.Exception.Message -ForegroundColor Yellow }
        }
    }
}

function Select-ReinstallPackages {
    param([Parameter(Mandatory)]$Settings, [Parameter(Mandatory)][object[]]$Catalog)
    $configured = @(Resolve-ReinstallPackageKeys -Keys $Settings.Packages -Catalog $Catalog)
    Write-Host ''
    Write-Host ('1. 使用 JSON 清单（默认）：' + ($configured -join ', '))
    Write-Host '2. 仅基础：Notepad3, SevenZip'
    Write-Host '3. 自定义软件 Key'
    while ($true) {
        $choice = Read-ReinstallAnswer -Prompt '选择 [1]，输入 Q 退出'
        if (-not $choice) { $choice = '1' }
        switch ($choice) {
            '1' { return $configured }
            '2' { return @(Resolve-ReinstallPackageKeys -Keys @('Notepad3','SevenZip') -Catalog $Catalog) }
            '3' {
                Write-Host ''
                Write-Host '可选 Key（只安装你明确选择的项目）：'
                foreach ($item in @($Catalog | Sort-Object Key)) { Write-Host ('  {0}  — {1}  ({2})' -f $item.Key,$item.Name,$item.Id) }
                while ($true) {
                    $answer = Read-ReinstallAnswer -Prompt '输入 Key，用逗号或空格分隔；输入 Q 退出'
                    if (-not $answer) { Write-Host '至少选择一个 Key。' -ForegroundColor Yellow; continue }
                    $keys = @($answer -split '[,，\s]+' | Where-Object { $_ })
                    try { return @(Resolve-ReinstallPackageKeys -Keys $keys -Catalog $Catalog) }
                    catch { Write-Host $_.Exception.Message -ForegroundColor Yellow }
                }
            }
            default { Write-Host '请输入 1、2 或 3。' -ForegroundColor Yellow }
        }
    }
}

function Show-ReinstallAppInstallerHelp {
    Write-Host '请安装或更新微软「应用安装程序 / App Installer」：' -ForegroundColor Yellow
    Write-Host '  按 Win+R，粘贴以下官方 Microsoft Store 地址后回车：'
    Write-Host '  ms-windows-store://pdp/?ProductId=9NBLGGH4NNS1'
    Write-Host '  网页：https://apps.microsoft.com/detail/9NBLGGH4NNS1'
    Write-Host '完成后重新打开 Start-Whinset.cmd。可在新终端运行 winget --version，要求 1.8 或更高。'
    Write-Host '本向导由 Windows 自带 PowerShell 5.1 启动，无需先安装 PowerShell 7、Python 或 Git。'
}

function Show-ReinstallBlockers {
    param([Parameter(Mandatory)][string[]]$Blockers)
    Write-Host ''
    Write-Host '计划存在阻断项，未开始安装：' -ForegroundColor Red
    foreach ($blocker in $Blockers) { Write-Host ('  - ' + $blocker) }
    $text = $Blockers -join ' '
    if ($text -match '(?i:winget|app installer|appinstaller)') { Show-ReinstallAppInstallerHelp }
    if ($text -match '(?i:DataRoot|NTFS|volume|junction|symbolic|storage)') { Write-Host '请检查数据盘是否在线，并使用真实的非系统固定 NTFS 卷下的独立目录；不使用 SUBST、联接或符号链接。' }
    if ($text -match '(?i:AllowSystemInstall|vendor-managed|System/vendor)') {
        Write-Host '请从 Packages 移除位置不受控的软件；如确需安装，先阅读 README.md，再自行修改 JSON 的 AllowSystemInstall 并重新查看计划。向导不会自动开启例外。'
    }
    Write-Host '解决以上问题后重新运行。详细操作见 README.md。'
}

function Show-ReinstallPlan {
    param([Parameter(Mandatory)]$Plan, [Parameter(Mandatory)]$Settings)
    Write-Host ''
    Write-Host '========== 安装计划 ==========' -ForegroundColor Cyan
    Write-Host ('DataRoot：' + $Settings.DataRoot)
    Write-Host ('软件 Key：' + ($Settings.Packages -join ', '))
    Write-Host ('PythonVersion：{0}；ConfigureEnvironment：{1}；SkipCondaInit：{2}；AllowSystemInstall：{3}' -f $Settings.PythonVersion,$Settings.ConfigureEnvironment,$Settings.SkipCondaInit,$Settings.AllowSystemInstall)
    Write-Host ('PlanHash：' + $Plan.PlanHash)
    foreach ($operation in @($Plan.Operations)) {
        Write-Host ('  [{0}] {1} — {2}；权限：{3}' -f $operation.Id,$operation.Name,$operation.Action,$operation.Privilege)
        if ($operation.Kind -eq 'package') {
            Write-Host ('      {0}:{1}' -f $operation.Source,$operation.PackageId)
            if ($operation.PSObject.Properties['InstallLocation'] -and $operation.InstallLocation) { Write-Host ('      程序目录：' + $operation.InstallLocation) }
        }
    }
    foreach ($warning in @($Plan.Warnings)) { Write-Host ('  提示：' + $warning) -ForegroundColor Yellow }
    Write-Host ''
    Write-Host '非 C 策略覆盖指定程序目录和受管理的运行时、缓存。Windows、WinGet 元数据、VC++ 等真实系统组件仍可能使用系统盘；已安装程序会复用，不会迁移。'
    Write-Host '环境配置可能更新当前用户的环境变量和 PATH。需要管理员权限的操作由 Whinset 核心统一请求 UAC，向导不会自行提升。'
    Write-Host '请确认计划和软件/下载源的许可。安装不会自动回滚；已成功的项目在后续失败时仍会保留。'
}

function Save-ReinstallSettings {
    param([Parameter(Mandatory)][string]$Path, [Parameter(Mandatory)]$Settings)
    $data = [ordered]@{
        DataRoot = [string]$Settings.DataRoot
        Packages = [string[]]@($Settings.Packages)
        PythonVersion = [string]$Settings.PythonVersion
        ConfigureEnvironment = [bool]$Settings.ConfigureEnvironment
        AllowSystemInstall = [bool]$Settings.AllowSystemInstall
        SkipCondaInit = [bool]$Settings.SkipCondaInit
    }
    $target = [IO.Path]::GetFullPath($Path)
    $temporary = $target + '.' + [guid]::NewGuid().ToString('N') + '.tmp'
    try {
        $encoding = New-Object System.Text.UTF8Encoding($false)
        [IO.File]::WriteAllText($temporary,((ConvertTo-Json -InputObject $data -Depth 6) + [Environment]::NewLine),$encoding)
        if (Test-Path -LiteralPath $target -PathType Leaf) {
            $existing = Get-Item -LiteralPath $target -Force -ErrorAction Stop
            if ($existing.Attributes -band [IO.FileAttributes]::ReparsePoint) { throw '设置文件已变为链接，停止写入。' }
            [IO.File]::Replace($temporary,$target,[NullString]::Value)
        } else { [IO.File]::Move($temporary,$target) }
    } finally {
        if (Test-Path -LiteralPath $temporary) { Remove-Item -LiteralPath $temporary -Force -ErrorAction SilentlyContinue }
    }
}

function Start-WhinsetReinstall {
    param([ValidateSet('wizard','plan','apply')][string]$RunMode = 'wizard', [string]$ConfigurationPath = '')
    Set-StrictMode -Version 2.0
    $ErrorActionPreference = 'Stop'
    $repository = Split-Path -Parent $PSScriptRoot
    if (-not $ConfigurationPath) { $ConfigurationPath = Join-Path (Join-Path $repository 'config') 'reinstall.json' }
    $settings = Read-ReinstallSettings -Path $ConfigurationPath
    if ([Environment]::OSVersion.Platform -ne 'Win32NT') { throw '本向导仅在 Windows 11 上运行。Linux 上可进行解析与设置验证，不能安装 Windows 软件。' }
    if (-not [Environment]::Is64BitProcess) { throw '请使用安装包根目录的 Start-Whinset.cmd，以 Windows 64 位 PowerShell 启动。' }
    if (-not (Get-Command 'winget.exe' -CommandType Application -ErrorAction SilentlyContinue)) {
        Show-ReinstallAppInstallerHelp
        return 5
    }
    Write-Host 'Whinset 重装向导' -ForegroundColor Cyan
    Write-Host '先选择目录和软件，再查看计划。确认前不会安装软件、分区或迁移目录。输入 Q 可退出。'
    Write-Host ('设置文件：' + [IO.Path]::GetFullPath($ConfigurationPath))
    $catalog = @(Get-ReinstallPackageOptions -Path (Join-Path (Join-Path $repository 'config') 'packages.json'))
    $settings.Packages = [string[]]@(Select-ReinstallPackages -Settings $settings -Catalog $catalog)
    $settings.DataRoot = Select-ReinstallDataRoot -Settings $settings
    $parameters = @{
        Profile = 'Custom'
        Package = [string[]]@($settings.Packages)
        DataRoot = [string]$settings.DataRoot
        PythonVersion = [string]$settings.PythonVersion
        ConfigureEnvironment = [bool]$settings.ConfigureEnvironment
        SkipCondaInit = [bool]$settings.SkipCondaInit
        AllowSystemInstall = [bool]$settings.AllowSystemInstall
    }
    Import-Module (Join-Path (Join-Path $repository 'src') 'Whinset.psd1') -Force -ErrorAction Stop
    Write-Host ''
    Write-Host '正在生成只读计划并核对 WinGet 状态……'
    $global:LASTEXITCODE = 0
    $json = @(Invoke-Whinset -Command plan @parameters -Json) -join [Environment]::NewLine
    $planExit = [int]$global:LASTEXITCODE
    try { $plan = $json | ConvertFrom-Json -ErrorAction Stop }
    catch { throw "核心没有返回有效的计划 JSON：$($_.Exception.Message)" }
    if ($planExit -ne 0 -or ($plan.PSObject.Properties['Ok'] -and -not $plan.Ok)) {
        $problem = 'Whinset 无法生成计划。'
        if ($plan.PSObject.Properties['Error']) { $problem = [string]$plan.Error }
        Show-ReinstallBlockers -Blockers @($problem)
        if ($planExit -ne 0) { return $planExit }
        return 2
    }
    if (-not $plan.PSObject.Properties['Blockers'] -or $plan.Blockers -isnot [array] -or -not $plan.PSObject.Properties['Request'] -or -not $plan.PSObject.Properties['Operations']) { throw '核心返回的计划缺少必需字段，未开始安装。' }
    $blockers = @($plan.Blockers)
    $extraPackages = @($plan.Request.Packages | Where-Object { $_ -notin $settings.Packages })
    if ($extraPackages.Count -gt 0) { $blockers += '计划含有尚未明确选择的软件：' + ($extraPackages -join ', ') + '。请将需要的 Key 明确加入 Packages 后重新运行。' }
    if ($blockers.Count -gt 0) { Show-ReinstallBlockers -Blockers $blockers; return 2 }
    Show-ReinstallPlan -Plan $plan -Settings $settings
    if ($RunMode -eq 'plan') {
        Write-Host '只读计划完成。未保存选择，也未安装软件；重新运行普通向导后输入 APPLY 才会执行。'
        return 0
    }
    $confirmation = Read-ReinstallAnswer -Prompt '输入大写 APPLY 执行上述计划并接受相应协议；其他内容取消'
    if ($confirmation -cne 'APPLY') { Write-Host '已取消，未保存选择或开始安装。'; return 3 }
    # Recheck the selected real volume after user review, before any persistent write.
    [void](Assert-ReinstallDirectory -Path $settings.DataRoot -Volumes @(Get-ReinstallVolumes))
    try { Save-ReinstallSettings -Path $ConfigurationPath -Settings $settings }
    catch { throw "设置保存失败，未开始安装。请将安装包解压到可写目录后重试：$($_.Exception.Message)" }
    Write-Host '选择已保存。正在执行计划……'
    $global:LASTEXITCODE = 0
    Invoke-Whinset -Command apply @parameters -AcceptAgreements | Out-Host
    $applyExit = [int]$global:LASTEXITCODE
    if ($applyExit -eq 0) {
        Write-Host ''
        Write-Host '安装完成。可运行根目录的 Open-DevShell.cmd 打开开发终端。' -ForegroundColor Green
        Write-Host '使用说明与重装步骤：README.md'
    } elseif ($applyExit -eq 3010) {
        Write-Host 'Windows 要求重新启动。请保存工作后手动重启，再按 README.md 继续。' -ForegroundColor Yellow
    } else {
        Write-Host ("运行未全部完成，退出码：$applyExit。请保留上方日志信息并阅读 README.md。") -ForegroundColor Yellow
    }
    return $applyExit
}

# Dot-sourcing exposes the pure validators for local tests without starting a wizard.
if ($MyInvocation.InvocationName -ne '.') {
    $reinstallExit = 2
    try { $reinstallExit = Start-WhinsetReinstall -RunMode $Mode -ConfigurationPath $SettingsPath }
    catch [OperationCanceledException] { Write-Host '已取消，未开始新的安装。'; $reinstallExit = 3 }
    catch { [Console]::Error.WriteLine(('Whinset 向导：' + $_.Exception.Message)); $reinstallExit = 2 }
    exit ([int]$reinstallExit)
}
