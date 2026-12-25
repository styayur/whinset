function Get-WhinsetVersionString { return $script:WhinsetVersion }

function Get-WhinsetRepositoryRoot {
    if ($script:WhinsetRoot) { return $script:WhinsetRoot }
    return (Split-Path (Split-Path $PSScriptRoot -Parent) -Parent)
}

function ConvertTo-WhinsetCanonicalValue {
    param([AllowNull()]$Value)
    if ($null -eq $Value) { return $null }
    if ($Value -is [string] -or $Value -is [char] -or $Value -is [bool] -or $Value -is [byte] -or $Value -is [int16] -or $Value -is [int32] -or $Value -is [int64] -or $Value -is [single] -or $Value -is [double] -or $Value -is [decimal] -or $Value -is [datetime] -or $Value -is [datetimeoffset]) { return $Value }
    if ($Value -is [System.Collections.IDictionary]) {
        $ordered = [ordered]@{}
        foreach ($key in @($Value.Keys | ForEach-Object { [string]$_ } | Sort-Object)) {
            $ordered[$key] = ConvertTo-WhinsetCanonicalValue -Value $Value[$key]
        }
        return [pscustomobject]$ordered
    }
    if ($Value -is [System.Management.Automation.PSCustomObject]) {
        $ordered = [ordered]@{}
        foreach ($name in @($Value.PSObject.Properties | ForEach-Object { $_.Name } | Sort-Object)) {
            $ordered[$name] = ConvertTo-WhinsetCanonicalValue -Value $Value.$name
        }
        return [pscustomobject]$ordered
    }
    if ($Value -is [System.Collections.IEnumerable]) {
        $items = @()
        foreach ($item in $Value) { $items += ,(ConvertTo-WhinsetCanonicalValue -Value $item) }
        # Preserve empty and single-item arrays in the schema 3 plan identity.
        return ,$items
    }
    return $Value
}

function ConvertTo-WhinsetJson {
    param([AllowNull()]$Value, [int]$Depth = 30, [switch]$Compress)
    $json = ConvertTo-Json -InputObject $Value -Depth $Depth -Compress:$Compress
    if ($null -eq $json) { return 'null' }
    return $json
}

function Get-WhinsetCanonicalJson {
    param([AllowNull()]$Value, [int]$Depth = 50)
    return (ConvertTo-WhinsetJson -Value (ConvertTo-WhinsetCanonicalValue -Value $Value) -Depth $Depth -Compress)
}

function Get-WhinsetHashText {
    param([AllowNull()][string]$Text)
    if ($null -eq $Text) { $Text = '' }
    $sha = [Security.Cryptography.SHA256]::Create()
    try { return ([BitConverter]::ToString($sha.ComputeHash([Text.Encoding]::UTF8.GetBytes($Text)))).Replace('-', '').ToLowerInvariant() }
    finally { $sha.Dispose() }
}

function Get-WhinsetHashFile {
    param([Parameter(Mandatory)][string]$Path)
    # Avoid autoloading a PS7-only Get-FileHash function in a nested PS5.1 host.
    $stream = [IO.File]::OpenRead($Path)
    $sha = [Security.Cryptography.SHA256]::Create()
    try { return ([BitConverter]::ToString($sha.ComputeHash($stream))).Replace('-', '').ToLowerInvariant() }
    finally { $sha.Dispose(); $stream.Dispose() }
}

function Write-WhinsetTextFile {
    param([Parameter(Mandatory)][string]$Path, [AllowEmptyString()][string]$Text)
    $parent = Split-Path $Path -Parent
    if ($parent -and -not (Test-Path -LiteralPath $parent)) { New-Item -ItemType Directory -Path $parent -Force | Out-Null }
    $encoding = New-Object Text.UTF8Encoding($false)
    [IO.File]::WriteAllText($Path, $Text, $encoding)
}

function Read-WhinsetJsonFile {
    param([Parameter(Mandatory)][string]$Path)
    if (-not (Test-Path -LiteralPath $Path)) { throw "JSON file not found: $Path" }
    $text = Get-Content -LiteralPath $Path -Raw -Encoding UTF8
    if ([string]::IsNullOrWhiteSpace($text)) { throw "JSON file is empty: $Path" }
    return ($text | ConvertFrom-Json)
}

function Write-WhinsetJsonFileAtomically {
    param([Parameter(Mandatory)][string]$Path, [Parameter(Mandatory)]$Value, [int]$Depth = 40)
    $parent = Split-Path $Path -Parent
    if ($parent -and -not (Test-Path -LiteralPath $parent)) { New-Item -ItemType Directory -Path $parent -Force | Out-Null }
    $temp = "$Path.tmp-$([guid]::NewGuid().ToString('N'))"
    Write-WhinsetTextFile -Path $temp -Text ((ConvertTo-WhinsetJson -Value $Value -Depth $Depth) + [Environment]::NewLine)
    if (Test-Path -LiteralPath $Path) {
        [IO.File]::Replace($temp, $Path, "$Path.bak")
    } else {
        [IO.File]::Move($temp, $Path)
    }
}

function Append-WhinsetJsonLine {
    param([Parameter(Mandatory)][string]$Path, [Parameter(Mandatory)]$Value)
    $parent = Split-Path $Path -Parent
    if ($parent -and -not (Test-Path -LiteralPath $parent)) { New-Item -ItemType Directory -Path $parent -Force | Out-Null }
    $encoding = New-Object Text.UTF8Encoding($false)
    $line = (ConvertTo-WhinsetJson -Value $Value -Depth 30 -Compress) + [Environment]::NewLine
    [IO.File]::AppendAllText($Path, $line, $encoding)
}

function Get-WhinsetTimestamp { return (Get-Date).ToUniversalTime().ToString('o') }

function Protect-WhinsetLogText {
    param([AllowNull()][AllowEmptyString()][string]$Text)
    if ([string]::IsNullOrEmpty($Text)) { return $Text }
    $t = $Text
    $t = [Text.RegularExpressions.Regex]::Replace($t, '(?i)Authorization\s*:\s*[^\r\n]+', 'Authorization: [REDACTED]')
    $t = [Text.RegularExpressions.Regex]::Replace($t, '(?i)\bBearer\s+[A-Za-z0-9._~+/=-]+', 'Bearer [REDACTED]')
    $t = [Text.RegularExpressions.Regex]::Replace($t, '(?i)("(?:token|password|passwd|secret|api[_-]?key|access[_-]?token|refresh[_-]?token|client[_-]?secret)"\s*:\s*")((?:\\.|[^"\\])*)(")', '${1}[REDACTED]${3}')
    $t = [Text.RegularExpressions.Regex]::Replace($t, '(?i)\b(token|password|passwd|secret|api[_-]?key|access[_-]?token|refresh[_-]?token|client[_-]?secret)(\s*[=:]\s*)(["''])((?:\\.|(?!\3).)*)\3', '${1}${2}${3}[REDACTED]${3}')
    $t = [Text.RegularExpressions.Regex]::Replace($t, '(?i)\b(token|password|passwd|secret|api[_-]?key|access[_-]?token|refresh[_-]?token|client[_-]?secret)(\s*[=:]\s*)([^\s,;"}''\]\]&]+)', '${1}${2}[REDACTED]')
    $t = [Text.RegularExpressions.Regex]::Replace($t, '\bgithub_pat_[A-Za-z0-9_]{16,}\b', '[REDACTED]')
    $t = [Text.RegularExpressions.Regex]::Replace($t, '\bgh[opsur]_[A-Za-z0-9]{16,}\b', '[REDACTED]')
    $t = [Text.RegularExpressions.Regex]::Replace($t, '\bsk-[A-Za-z0-9_-]{16,}\b', '[REDACTED]')
    $t = [Text.RegularExpressions.Regex]::Replace($t, '\bAKIA[0-9A-Z]{16}\b', '[REDACTED]')
    $t = [Text.RegularExpressions.Regex]::Replace($t, '\beyJ[A-Za-z0-9_-]{10,}\.[A-Za-z0-9_-]{10,}\.[A-Za-z0-9_-]{10,}\b', '[REDACTED]')
    return $t
}

function Test-WhinsetSensitiveLogKey {
    param([AllowNull()][string]$Name)
    return ($Name -match '^(?i:token|password|passwd|secret|api[_-]?key|access[_-]?token|refresh[_-]?token|client[_-]?secret|authorization)$')
}

function Protect-WhinsetLogField {
    param([AllowNull()][string]$Name, [AllowNull()]$Value, [int]$Depth = 8)
    if (Test-WhinsetSensitiveLogKey -Name $Name) { return '[REDACTED]' }
    return (Protect-WhinsetLogValue -Value $Value -Depth $Depth)
}

function Protect-WhinsetLogValue {
    param([AllowNull()]$Value, [int]$Depth = 8)
    if ($null -eq $Value -or $Depth -le 0) { return $null }
    if ($Value -is [string]) { return (Protect-WhinsetLogText -Text $Value) }
    if ($Value -is [bool] -or $Value -is [byte] -or $Value -is [int16] -or $Value -is [int32] -or $Value -is [int64] -or $Value -is [double] -or $Value -is [single] -or $Value -is [decimal]) { return $Value }
    if ($Value -is [System.Collections.IDictionary]) {
        $map = [ordered]@{}
        foreach ($k in $Value.Keys) { $map[[string]$k] = Protect-WhinsetLogField -Name ([string]$k) -Value $Value[$k] -Depth ($Depth - 1) }
        return [pscustomobject]$map
    }
    if ($Value -is [System.Management.Automation.PSCustomObject]) {
        $map = [ordered]@{}
        foreach ($p in $Value.PSObject.Properties) { $map[$p.Name] = Protect-WhinsetLogField -Name $p.Name -Value $p.Value -Depth ($Depth - 1) }
        return [pscustomobject]$map
    }
    if ($Value -is [System.Collections.IEnumerable]) {
        $items = @()
        foreach ($item in $Value) { $items += ,(Protect-WhinsetLogValue -Value $item -Depth ($Depth - 1)) }
        return ,$items
    }
    return $Value
}

function ConvertTo-WhinsetErrorDetails {
    param([Parameter(Mandatory)][AllowEmptyString()]$ErrorRecord,[string]$Phase='')
    $detail=[ordered]@{ Time=[DateTimeOffset]::Now.ToString('o'); Message=''; Stack=''; Position=''; Category=''; ExceptionType=''; Phase=$Phase }
    if ($ErrorRecord -is [Management.Automation.ErrorRecord]) {
        $detail.Message=[string]$ErrorRecord.Exception.Message
        $detail.Stack=[string]$ErrorRecord.ScriptStackTrace
        if ($null -ne $ErrorRecord.InvocationInfo) { $detail.Position=[string]$ErrorRecord.InvocationInfo.PositionMessage }
        $detail.Category=[string]$ErrorRecord.FullyQualifiedErrorId
        $detail.ExceptionType=$ErrorRecord.Exception.GetType().FullName
    } elseif ($ErrorRecord -is [Exception]) {
        $detail.Message=$ErrorRecord.Message
        $detail.Stack=[string]$ErrorRecord.StackTrace
        $detail.ExceptionType=$ErrorRecord.GetType().FullName
    } elseif ($ErrorRecord -is [string]) {
        $detail.Message=$ErrorRecord
    } else {
        foreach ($name in @('Time','Message','Stack','Position','Category','ExceptionType','Phase','Command','Arguments','ExitCode','Output','ErrorOutput')) {
            $hasValue=if ($ErrorRecord -is [Collections.IDictionary]) { $ErrorRecord.Contains($name) } else { $null -ne $ErrorRecord.PSObject.Properties[$name] }
            if ($hasValue) { $detail[$name]=$ErrorRecord.$name }
        }
        if (-not $detail.Message) { $detail.Message=[string]$ErrorRecord }
    }
    if ($Phase) { $detail.Phase=$Phase }
    foreach ($key in @($detail.Keys)) { if ($detail[$key] -is [string]) { $detail[$key] = Protect-WhinsetLogText -Text $detail[$key] } }
    return [pscustomobject]$detail
}

function Get-WhinsetHostArchitecture {
    $arch = $env:PROCESSOR_ARCHITECTURE
    if ($env:PROCESSOR_ARCHITEW6432) { $arch = $env:PROCESSOR_ARCHITEW6432 }
    switch -Regex ($arch) {
        '^(AMD64|x64)$' { return 'x64' }
        '^(ARM64)$' { return 'arm64' }
        '^(x86)$' { return 'x86' }
        default { return ([string]$arch).ToLowerInvariant() }
    }
}

function Get-WhinsetBootId {
    if ($env:WHINSET_BOOT_ID) { return [string]$env:WHINSET_BOOT_ID }
    try { return (Get-CimInstance Win32_OperatingSystem).LastBootUpTime.ToFileTimeUtc().ToString() }
    catch { return 'unknown' }
}

function Get-WhinsetMachineIdentity {
    $computer = $env:COMPUTERNAME
    $sid = $null
    try { $sid = [Security.Principal.WindowsIdentity]::GetCurrent().User.Value }
    catch { $sid = "$env:USERDOMAIN\$env:USERNAME" }
    return [ordered]@{ ComputerName = $computer; UserSid = $sid }
}

function Test-WhinsetIsAdministrator {
    try {
        $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
        return ([Security.Principal.WindowsPrincipal]$identity).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
    } catch { return $false }
}

function Resolve-WhinsetAbsolutePath {
    param([Parameter(Mandatory)][string]$Path, [string]$BasePath = (Get-Location).Path)
    if ([IO.Path]::IsPathRooted($Path)) { return [IO.Path]::GetFullPath($Path) }
    return [IO.Path]::GetFullPath((Join-Path $BasePath $Path))
}

function Get-WhinsetRawEnvironmentEntry {
    # Reads the persisted registry value without expanding %VAR% tokens so PATH
    # edits round-trip expandable entries instead of freezing expanded copies.
    param([Parameter(Mandatory)][ValidateSet('Machine','User')][string]$Scope, [Parameter(Mandatory)][string]$Name)
    if ($env:OS -ne 'Windows_NT') { return [pscustomobject][ordered]@{ Value=[Environment]::GetEnvironmentVariable($Name,$Scope); Kind='ExpandString' } }
    $hive = if ($Scope -eq 'Machine') { [Microsoft.Win32.RegistryHive]::LocalMachine } else { [Microsoft.Win32.RegistryHive]::CurrentUser }
    $subkey = if ($Scope -eq 'Machine') { 'SYSTEM\CurrentControlSet\Control\Session Manager\Environment' } else { 'Environment' }
    $baseKey = [Microsoft.Win32.RegistryKey]::OpenBaseKey($hive, [Microsoft.Win32.RegistryView]::Default)
    try {
        $envKey = $baseKey.OpenSubKey($subkey, $false)
        if (-not $envKey) { return [pscustomobject][ordered]@{ Value=[string][Environment]::GetEnvironmentVariable($Name,$Scope); Kind='ExpandString' } }
        try {
            $raw = [string]$envKey.GetValue($Name, '', [Microsoft.Win32.RegistryValueOptions]::DoNotExpandEnvironmentNames)
            $kind = 'ExpandString'
            try { if ([string]$envKey.GetValueKind($Name) -eq 'String') { $kind = 'String' } } catch { }
            return [pscustomobject][ordered]@{ Value=$raw; Kind=$kind }
        } finally { $envKey.Close() }
    } finally { $baseKey.Close() }
}

function Set-WhinsetRawEnvironmentEntry {
    param(
        [Parameter(Mandatory)][ValidateSet('Machine','User')][string]$Scope,
        [Parameter(Mandatory)][string]$Name,
        [AllowEmptyString()][string]$Value,
        [ValidateSet('String','ExpandString')][string]$Kind = 'ExpandString'
    )
    if ($Value.Length -gt 32767) { throw "The updated '$Name' environment value would exceed the 32767-character registry limit; the existing value was preserved unchanged." }
    if ($env:OS -ne 'Windows_NT') { [Environment]::SetEnvironmentVariable($Name,$Value,$Scope); return }
    $hive = if ($Scope -eq 'Machine') { [Microsoft.Win32.RegistryHive]::LocalMachine } else { [Microsoft.Win32.RegistryHive]::CurrentUser }
    $subkey = if ($Scope -eq 'Machine') { 'SYSTEM\CurrentControlSet\Control\Session Manager\Environment' } else { 'Environment' }
    $registryKind = if ($Kind -eq 'String') { [Microsoft.Win32.RegistryValueKind]::String } else { [Microsoft.Win32.RegistryValueKind]::ExpandString }
    $baseKey = [Microsoft.Win32.RegistryKey]::OpenBaseKey($hive, [Microsoft.Win32.RegistryView]::Default)
    try {
        $envKey = $baseKey.OpenSubKey($subkey, $true)
        if (-not $envKey) { throw "The $Scope environment registry key could not be opened for writing." }
        try { $envKey.SetValue($Name, $Value, $registryKind) } finally { $envKey.Close() }
    } finally { $baseKey.Close() }
}
