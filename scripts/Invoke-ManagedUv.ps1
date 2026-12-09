#requires -Version 5.1
# Keep raw arguments: CmdletBinding consumes uv's -v as PowerShell -Verbose.
# The -File binder also splits --option=C:\path at the colon even without a
# param block. Our CMD launcher uses -File, so recover that native argument
# array only when it names this exact script. In-process & calls use $args.
[string[]]$invocationArguments = @($args)
$nativeArguments = [Environment]::GetCommandLineArgs()
for ($nativeIndex = 1; $nativeIndex -lt $nativeArguments.Length - 1; $nativeIndex++) {
    if ($nativeArguments[$nativeIndex] -ieq '-File') {
        try {
            if ([IO.Path]::GetFullPath($nativeArguments[$nativeIndex + 1]) -ieq [IO.Path]::GetFullPath($PSCommandPath)) {
                $invocationArguments = @($nativeArguments | Select-Object -Skip ($nativeIndex + 2))
            }
        } catch { }
        break
    }
}
$Tool = 'uv'
if ($invocationArguments.Count -gt 0) { $Tool = [string]$invocationArguments[0] }
[string[]]$UvArguments = @($invocationArguments | Select-Object -Skip 1)
$ErrorActionPreference = 'Stop'

function Get-ManagedUvCacheOverrides {
    param([string]$CommandTool, [string[]]$Arguments = @())
    # uv run, uv tool run and uvx stop parsing uv options at their command.
    # Only consume values for known uv options. An unknown option can take a
    # value, so guessing that the next word is a command could bypass the guard.
    # An explicit -- resolves that ambiguity without inspecting child arguments.
    $valueOptions = @(
        '--cache-dir','--color','--config-file','--directory','--project',
        '--python','-p','--python-preference','--from','--with','-w','--with-editable','--with-requirements',
        '--extra','--no-extra','--group','--no-group','--only-group','--package','--env-file',
        '--index','--default-index','--index-url','-i','--extra-index-url','--find-links','-f',
        '--allow-insecure-host','--trusted-host','--keyring-provider','--index-strategy',
        '--resolution','--prerelease','--fork-strategy','--exclude-newer','--exclude-newer-package',
        '--link-mode','--python-platform','--python-version','--config-setting','-C',
        '--config-settings-package','--no-build-isolation-package','--upgrade-package','-P',
        '--reinstall-package','--no-binary-package','--no-build-package','--refresh-package',
        '--constraint','-c','--build-constraint','--build-constraints','-b'
    )
    $flagOptions = @(
        '-v','--verbose','-q','--quiet','-h','--help','-V','--version','-n','--no-cache',
        '--offline','--no-progress','--no-config','--native-tls','--system-certs',
        '--managed-python','--no-managed-python','--no-python-downloads',
        '--active','--all-extras','--all-groups','--all-packages','--no-default-groups',
        '--dev','--no-dev','--only-dev','--no-editable','--exact','--isolated',
        '--locked','--frozen','--no-sync','--no-project','--no-env-file',
        '--no-index','--no-sources','--no-build','--no-binary','--no-build-isolation',
        '--refresh','--upgrade','-U','--reinstall','--compile-bytecode','--compile',
        '--strict','--require-hashes','--verify-hashes','--module','-m','--script','--gui-script'
    )
    $mode = 'root'
    if ($CommandTool -ceq 'uvx') { $mode = 'command' }
    $uncertain = $false
    $paths = New-Object Collections.Generic.List[string]
    for ($i = 0; $i -lt $Arguments.Count; $i++) {
        $argument = [string]$Arguments[$i]
        if ($argument -ceq '--') { break }
        if ($argument -ceq '--cache-dir' -or $argument.StartsWith('--cache-dir=',[StringComparison]::Ordinal)) {
            if ($uncertain) { throw 'Cannot distinguish uv --cache-dir from child arguments after an unrecognized option. Put -- before the child command, for example uv run [uv options] -- python script.py [child options].' }
            if ($argument -ceq '--cache-dir') {
                if ($i + 1 -ge $Arguments.Count) { throw '--cache-dir requires an absolute non-C path inside the managed cache boundary.' }
                $i++
                $cache = [string]$Arguments[$i]
            } else { $cache = $argument.Substring(12) }
            if ([string]::IsNullOrWhiteSpace($cache)) { throw '--cache-dir requires an absolute non-C path inside the managed cache boundary.' }
            $paths.Add($cache)
            continue
        }
        if ($argument.StartsWith('-',[StringComparison]::Ordinal) -and $argument.Length -gt 1) {
            if ($valueOptions -ccontains $argument) {
                if ($i + 1 -ge $Arguments.Count) { throw "uv option $argument requires a value." }
                $i++
            } elseif ($flagOptions -ccontains $argument -or $argument -cmatch '^-[vq]+$') {
                continue
            } elseif ($argument -cmatch '^--[^=]+=') {
                # An attached value cannot consume the following command token.
                continue
            } elseif ($argument -cmatch '^-[pwifCPcb].+') {
                # Common short options also support attached values (-p3.15).
                continue
            } else {
                $uncertain = $true
            }
            continue
        }
        if ($uncertain) { continue }
        if ($mode -ceq 'command') { break }
        if ($mode -ceq 'root') {
            if ($argument -ceq 'run') { $mode = 'command' }
            elseif ($argument -ceq 'tool') { $mode = 'tool' }
            else { $mode = 'ordinary' }
        } elseif ($mode -ceq 'tool') {
            if ($argument -ceq 'run') { $mode = 'command' }
            else { $mode = 'ordinary' }
        }
    }
    return $paths.ToArray()
}

try {
    if ($Tool -cnotin @('uv','uvx')) { throw 'Unknown managed uv command.' }
    $context = Get-Content -LiteralPath (Join-Path $PSScriptRoot 'context.json') -Raw -Encoding UTF8 | ConvertFrom-Json
    Import-Module (Join-Path $PSScriptRoot 'src\Whinset.psd1') -Force
    $executable = [string]$context.Executable
    if ($Tool -eq 'uvx') { $executable = Join-Path (Split-Path $executable -Parent) 'uvx.exe' }
    $cacheOverrides = @(Get-ManagedUvCacheOverrides -CommandTool $Tool -Arguments $UvArguments)
    & (Get-Module Whinset) {
        param($Context,$CacheOverrides)
        $schema = Get-WhinsetStorageValue $Context 'SchemaVersion' 1
        if ([int]$schema -notin @(1,2)) { throw 'Unsupported managed uv context version. Re-run Whinset for uv.' }
        $storage = Get-WhinsetStorageValue $Context 'Storage'
        if ([int]$schema -eq 2) {
            if ($null -eq $storage -or [string](Get-WhinsetStorageValue $Context 'StorageHash' '') -cne (Get-WhinsetHashText (Get-WhinsetCanonicalJson $storage))) { throw 'Managed uv storage context hash does not match. Re-run Whinset for uv.' }
        } elseif ($null -ne $storage) { throw 'Legacy uv contexts cannot include an unversioned Storage override.' }
        $layout = Get-WhinsetStorageLayout -DataRoot ([string](Get-WhinsetStorageValue $Context 'DataRoot' '')) -Storage $storage
        if (-not $layout.Enabled) { throw 'Managed uv context requires non-C storage. Re-run Whinset for uv.' }
        $plan = [pscustomobject]@{ Request=[pscustomobject]@{ DataRoot=$layout.Root; Storage=(ConvertTo-WhinsetStorageRequest -Storage $layout); Packages=@('uv') } }
        Initialize-WhinsetStorageProcess -Plan $plan -PackageKey uv
        foreach ($cache in $CacheOverrides) {
            $cachePath = Resolve-WhinsetDataRoot -DataRoot ([string]$cache)
            if ($layout.Layout -eq 'LegacyDataRoot') { Assert-WhinsetManagedDirectory -Path $cachePath -Root $layout.Root }
            else { Initialize-WhinsetOwnedStorageDirectory -Path $cachePath -Storage $layout -Role Cache }
        }
        # Existing 2.2 contexts remain readable; new split-root contexts also
        # check uv's effective directory answers before any download command.
        if ($layout.Layout -eq 'SplitRoots') { Assert-WhinsetUvDirectories -Plan $plan -UvPath ([string]$Context.Executable) }
    } $context $cacheOverrides
    if (-not (Test-Path -LiteralPath $executable -PathType Leaf)) { throw "Managed $Tool executable is missing. Re-run Whinset for uv." }
    # Windows PowerShell 5.1's native & invocation can discard empty arguments
    # and embedded quotes. Use the existing CRT quoting helper on that host;
    # newer .NET hosts can pass a native argument array directly. Inherit the
    # console handles so uv run and interactive tools keep stdin/stdout/stderr.
    $start = New-Object Diagnostics.ProcessStartInfo
    $start.FileName = $executable
    $start.UseShellExecute = $false
    $start.WorkingDirectory = (Get-Location).ProviderPath
    if ($start.PSObject.Properties['ArgumentList']) {
        foreach ($argument in $UvArguments) { $start.ArgumentList.Add([string]$argument) }
    } else {
        $start.Arguments = & (Get-Module Whinset) {
            param($NativeArguments)
            return (@($NativeArguments | ForEach-Object { ConvertTo-NativeArgument -Argument $_ }) -join ' ')
        } $UvArguments
    }
    $process = New-Object Diagnostics.Process
    $process.StartInfo = $start
    try {
        if (-not $process.Start()) { throw "Managed $Tool could not start." }
        $process.WaitForExit()
        $exitCode = $process.ExitCode
    } finally { $process.Dispose() }
    exit $exitCode
} catch {
    [Console]::Error.WriteLine("Whinset uv storage guard: $($_.Exception.Message)")
    exit 2
}
