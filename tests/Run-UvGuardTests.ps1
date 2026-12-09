#requires -Version 5.1
param([string]$EvidencePath = '')
# Execute the copied guard in child PowerShell processes against a harmless
# argument-recording uv/uvx executable. Only native volume/ACL probes are mocked.
# A Linux result does not validate Windows PowerShell 5.1 or the CMD wrappers.
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
$root = Split-Path $PSScriptRoot -Parent
$script:WhinsetRoot = $root
. (Join-Path $root 'src/Configuration.ps1')
. (Join-Path $root 'src/SetupNewPC.Core.ps1')
Get-ChildItem -LiteralPath (Join-Path $root 'src/Whinset') -Filter '*.ps1' -File | Sort-Object Name | ForEach-Object { . $_.FullName }
$results = New-Object Collections.Generic.List[object]
$testRoot = Join-Path ([IO.Path]::GetTempPath()) ('Whinset-uv-guard-' + [guid]::NewGuid().ToString('N'))
$launcher = Join-Path $testRoot 'installed launcher'
$bin = Join-Path $testRoot 'official binary fixture'
$pwshPath = [Diagnostics.Process]::GetCurrentProcess().MainModule.FileName
$environmentKeys = @('UV_CACHE_DIR','UV_PYTHON_CACHE_DIR','UV_PYTHON_INSTALL_DIR','UV_PYTHON_BIN_DIR','UV_TOOL_DIR','UV_TOOL_BIN_DIR','TMP','TEMP','UV_PROJECT_ENVIRONMENT')

function Assert($Value, [string]$Message = 'Assertion failed') { if (-not $Value) { throw $Message } }
function Test([string]$Name, [scriptblock]$Action) {
    try { & $Action; $results.Add([pscustomobject]@{ Name=$Name; Status='PASS'; Detail='' }); Write-Output "PASS $Name" }
    catch { $results.Add([pscustomobject]@{ Name=$Name; Status='FAIL'; Detail=[string]$_ }); Write-Output "FAIL $Name : $_`n$($_.ScriptStackTrace)" }
}
function Invoke-TestProcess {
    param([string]$FilePath, [string[]]$ArgumentList = @(), [hashtable]$EnvironmentValues = @{}, [string]$InputText = '')
    $start = New-Object Diagnostics.ProcessStartInfo
    $start.FileName = $FilePath
    $start.UseShellExecute = $false
    $start.RedirectStandardOutput = $true
    $start.RedirectStandardError = $true
    if ($PSBoundParameters.ContainsKey('InputText')) { $start.RedirectStandardInput = $true }
    $start.WorkingDirectory = $testRoot
    if ($start.PSObject.Properties['ArgumentList']) {
        foreach ($argument in $ArgumentList) { $start.ArgumentList.Add([string]$argument) }
    } else { $start.Arguments = (@($ArgumentList | ForEach-Object { ConvertTo-NativeArgument -Argument $_ }) -join ' ') }
    foreach ($key in $EnvironmentValues.Keys) { $start.EnvironmentVariables[$key] = [string]$EnvironmentValues[$key] }
    $process = New-Object Diagnostics.Process
    $process.StartInfo = $start
    try {
        [void]$process.Start()
        $output = $process.StandardOutput.ReadToEndAsync()
        $errorText = $process.StandardError.ReadToEndAsync()
        if ($start.RedirectStandardInput) { $process.StandardInput.WriteLine($InputText); $process.StandardInput.Close() }
        if (-not $process.WaitForExit(30000)) { $process.Kill(); throw 'Guard fixture process timed out.' }
        $process.WaitForExit()
        return [pscustomobject]@{ ExitCode=$process.ExitCode; Output=$output.Result; Error=$errorText.Result }
    } finally { $process.Dispose() }
}
function Read-NulRecord([string]$Path) {
    $parts = [IO.File]::ReadAllText($Path).Split([char]0)
    Assert ($parts[$parts.Length - 1] -ceq '') 'The fake executable record was incomplete.'
    return ,@($parts | Select-Object -SkipLast 1)
}
function Invoke-GuardFixture {
    param([string[]]$ArgumentList = @(), [string]$Tool = 'uv', [string]$DataRoot = 'D:\Whinset', [int]$ChildExitCode = 0, [string]$NativeFailure = '', [switch]$MissingExecutable, [string]$InputText = '')
    $token = [guid]::NewGuid().ToString('N')
    $recordPath = Join-Path $testRoot ($token + '.arguments')
    $environmentPath = Join-Path $testRoot ($token + '.environment')
    $checksPath = Join-Path $testRoot ($token + '.native-checks')
    $executable = Join-Path $bin 'uv.exe'
    if ($MissingExecutable) { $executable = Join-Path $bin 'missing.exe' }
    Write-WhinsetJsonFileAtomically -Path (Join-Path $launcher 'context.json') -Value ([ordered]@{ DataRoot=$DataRoot; Executable=$executable })
    $childEnvironment = @{
        WHINSET_GUARD_RECORD=$recordPath; WHINSET_GUARD_ENV_RECORD=$environmentPath; WHINSET_GUARD_CHECKS=$checksPath
        WHINSET_GUARD_EXIT=[string]$ChildExitCode; WHINSET_GUARD_NATIVE_FAILURE=$NativeFailure
        WHINSET_GUARD_READ_STDIN=$(if ($PSBoundParameters.ContainsKey('InputText')) { '1' } else { '' })
        UV_CACHE_DIR='C:\previous-cache'; UV_PYTHON_INSTALL_DIR='C:\previous-python'; UV_TOOL_DIR='C:\previous-tools'
        TMP='C:\previous-temp'; TEMP='C:\previous-temp'; UV_PROJECT_ENVIRONMENT='unchanged-project-setting'
    }
    $childArgs = @('-NoLogo','-NoProfile','-ExecutionPolicy','Bypass','-File',(Join-Path $launcher 'Invoke-ManagedUv.ps1'),$Tool) + $ArgumentList
    $processArguments = @{ FilePath=$pwshPath; ArgumentList=$childArgs; EnvironmentValues=$childEnvironment }
    if ($PSBoundParameters.ContainsKey('InputText')) { $processArguments['InputText'] = $InputText }
    $result = Invoke-TestProcess @processArguments
    $invoked = Test-Path -LiteralPath $recordPath
    $record = @()
    $environmentRecord = @()
    if ($invoked) { $record = Read-NulRecord $recordPath; $environmentRecord = Read-NulRecord $environmentPath }
    return [pscustomobject]@{
        ExitCode=$result.ExitCode; Output=$result.Output; Error=$result.Error; Invoked=$invoked
        Record=$record; Environment=$environmentRecord; ChecksPath=$checksPath
    }
}
function Assert-Forwarded($Result, [string[]]$Expected, [string]$Tool = 'uv', [int]$ExitCode = 0) {
    Assert ($Result.ExitCode -eq $ExitCode -and $Result.Invoked) "Guard did not forward: exit $($Result.ExitCode), $($Result.Error)"
    Assert ([IO.Path]::GetFileName($Result.Record[0]) -ceq ($Tool + '.exe')) 'Wrong executable selected.'
    Assert ($Result.Record.Count -eq $Expected.Count + 1) "Argument count changed: expected $($Expected.Count), got $($Result.Record.Count - 1)."
    for ($i=0; $i -lt $Expected.Count; $i++) { Assert ($Result.Record[$i+1] -ceq $Expected[$i]) "Argument $i changed: expected <$($Expected[$i])>, got <$($Result.Record[$i+1])>." }
}
function Assert-Blocked($Result, [string]$Pattern = '*Whinset uv storage guard*') {
    Assert ($Result.ExitCode -eq 2 -and -not $Result.Invoked) "Unsafe invocation reached uv: exit $($Result.ExitCode), $($Result.Error)"
    Assert ($Result.Error -like $Pattern) "Unexpected guard error: $($Result.Error)"
}

try {
    New-Item -ItemType Directory -Path $launcher,$bin -Force | Out-Null
    foreach ($directory in @('src','config')) { Copy-Item -LiteralPath (Join-Path $root $directory) -Destination $launcher -Recurse -Force }
    Copy-Item -LiteralPath (Join-Path $root 'scripts/Invoke-ManagedUv.ps1') -Destination $launcher -Force
    # These mocks exist only inside the temporary copied module. The real
    # Initialize-WhinsetStorageProcess and managed-path boundary checks still run.
    $nativeMocks = @'
function Assert-WhinsetStoragePath {
    param([string]$Path,[switch]$RequireExisting)
    $normalized = Resolve-WhinsetDataRoot -DataRoot $Path
    [IO.File]::AppendAllText($env:WHINSET_GUARD_CHECKS,$normalized + "`n")
    if ($env:WHINSET_GUARD_NATIVE_FAILURE) { throw ('Simulated native storage rejection: ' + $env:WHINSET_GUARD_NATIVE_FAILURE) }
    return $normalized
}
function Get-WhinsetMachineIdentity { return [pscustomobject]@{ ComputerName='GUARD-TEST'; UserSid='S-1-5-21-GUARD-TEST' } }
function Assert-WhinsetPrivatePath { param($Path,$UserSid) if (-not $UserSid) { throw 'Missing mock identity.' } }
function Test-Path {
    [CmdletBinding()]
    param([string[]]$LiteralPath,[string[]]$Path,[string]$PathType='Any')
    $candidate = $LiteralPath
    if (-not $candidate) { $candidate = $Path }
    if ($candidate.Count -eq 1 -and $candidate[0] -match '^[A-Za-z]:\\') { return $true }
    return (Microsoft.PowerShell.Management\Test-Path @PSBoundParameters)
}
function New-Item { param($Path,$ItemType,[switch]$Force) throw 'Portable guard fixture must not create managed Windows directories.' }
'@
    Write-WhinsetTextFile -Path (Join-Path $launcher 'src/Whinset/99-UvGuardTestMocks.ps1') -Text $nativeMocks
    if ($env:OS -eq 'Windows_NT') {
        # Compile only this harmless local probe with the in-box .NET Framework
        # compiler. It records arguments/environment and returns a chosen code.
        $source = @'
using System;
using System.IO;
using System.Text;
public static class WhinsetUvGuardProbe {
    public static int Main(string[] args) {
        var all = new string[args.Length + 1];
        all[0] = Environment.GetCommandLineArgs()[0];
        Array.Copy(args, 0, all, 1, args.Length);
        File.WriteAllText(Environment.GetEnvironmentVariable("WHINSET_GUARD_RECORD"), string.Join("\0", all) + "\0", new UTF8Encoding(false));
        string[] names = { "UV_CACHE_DIR", "UV_PYTHON_CACHE_DIR", "UV_PYTHON_INSTALL_DIR", "UV_PYTHON_BIN_DIR", "UV_TOOL_DIR", "UV_TOOL_BIN_DIR", "TMP", "TEMP", "UV_PROJECT_ENVIRONMENT" };
        for (int i = 0; i < names.Length; i++) names[i] = Environment.GetEnvironmentVariable(names[i]) ?? "";
        File.WriteAllText(Environment.GetEnvironmentVariable("WHINSET_GUARD_ENV_RECORD"), string.Join("\0", names) + "\0", new UTF8Encoding(false));
        Console.WriteLine("fake uv stdout"); Console.Error.WriteLine("fake uv stderr");
        if (Environment.GetEnvironmentVariable("WHINSET_GUARD_READ_STDIN") == "1") Console.WriteLine("stdin:" + Console.ReadLine());
        return int.Parse(Environment.GetEnvironmentVariable("WHINSET_GUARD_EXIT"));
    }
}
'@
        $sourcePath = Join-Path $testRoot 'probe.cs'
        $compilePath = Join-Path $testRoot 'compile-probe.ps1'
        Write-WhinsetTextFile -Path $sourcePath -Text $source
        Write-WhinsetTextFile -Path $compilePath -Text 'param($Source,$Destination) $ErrorActionPreference="Stop"; Add-Type -TypeDefinition (Get-Content -LiteralPath $Source -Raw) -OutputAssembly $Destination -OutputType ConsoleApplication'
        $compiler = Join-Path $env:SystemRoot 'System32/WindowsPowerShell/v1.0/powershell.exe'
        # The fixture probe must run even when the machine policy is Restricted.
        $compiled = Invoke-TestProcess -FilePath $compiler -ArgumentList @('-NoProfile','-ExecutionPolicy','Bypass','-File',$compilePath,$sourcePath,(Join-Path $bin 'uv.exe'))
        Assert ($compiled.ExitCode -eq 0) "Could not compile local guard probe: $($compiled.Error)"
        Copy-Item -LiteralPath (Join-Path $bin 'uv.exe') -Destination (Join-Path $bin 'uvx.exe')
    } else {
        $probe = @'
#!/bin/sh
printf '%s\0' "$0" "$@" > "$WHINSET_GUARD_RECORD"
printf '%s\0' "$UV_CACHE_DIR" "$UV_PYTHON_CACHE_DIR" "$UV_PYTHON_INSTALL_DIR" "$UV_PYTHON_BIN_DIR" "$UV_TOOL_DIR" "$UV_TOOL_BIN_DIR" "$TMP" "$TEMP" "$UV_PROJECT_ENVIRONMENT" > "$WHINSET_GUARD_ENV_RECORD"
printf 'fake uv stdout\n'
printf 'fake uv stderr\n' >&2
if [ "$WHINSET_GUARD_READ_STDIN" = 1 ]; then IFS= read -r input_line; printf 'stdin:%s\n' "$input_line"; fi
exit "$WHINSET_GUARD_EXIT"
'@
        foreach ($name in @('uv.exe','uvx.exe')) {
            $path = Join-Path $bin $name
            Write-WhinsetTextFile -Path $path -Text ($probe.Replace("`r`n","`n") + "`n")
            $chmod = Invoke-TestProcess -FilePath '/bin/chmod' -ArgumentList @('+x',$path)
            Assert ($chmod.ExitCode -eq 0) 'Could not make the harmless local probe executable.'
        }
    }

    Test 'uv guard is mandatory even when optional environment configuration is off' {
        $environment = [pscustomobject]@{ ComputerName='GUARD-TEST'; UserSid='S-1-5-21-GUARD-TEST'; Architecture='x64'; BuildNumber=26100; ProductType=1; PowerShellVersion='5.1'; WingetAvailable=$true; IsAdministrator=$false; PendingReboot=@(); Blockers=@(); Warnings=@() }
        $plan = New-WhinsetPlan -CatalogPath (Join-Path $root 'config/packages.json') -Profile Custom -Package uv -DataRoot 'D:\Whinset' -Offline -Environment $environment
        $guard = @($plan.Operations | Where-Object Id -eq 'config:uv-guard')
        Assert ($guard.Count -eq 1 -and $guard[0].Privilege -eq 'user' -and @($guard[0].DependsOn) -contains 'package:uv')
        Assert (@($plan.Operations | Where-Object Id -eq 'config:uv-python').Count -eq 0)
        Assert ((Test-WhinsetPlanTrust -Plan $plan).Valid)
    }
    Test 'Raw flags including -v and --no-cache reach uv unchanged' {
        $arguments = @('-v','-vv','--no-cache','--help')
        Assert-Forwarded (Invoke-GuardFixture -ArgumentList $arguments) $arguments
    }
    Test 'uvx selects its sibling executable and preserves arguments' {
        $arguments = @('--from','ruff==0.12.0','ruff','check','project with spaces')
        Assert-Forwarded (Invoke-GuardFixture -Tool uvx -ArgumentList $arguments) $arguments -Tool uvx
    }
    Test 'Child whitespace, quotes, Unicode and empty arguments survive the PowerShell entrypoint' {
        $arguments = @('run','--','python','script with spaces.py','','quote"inside','trailing\','a;b','$(not-executed)','中文路径','--index=https://example.invalid/simple','-ErrorAction','Stop')
        Assert-Forwarded (Invoke-GuardFixture -ArgumentList $arguments) $arguments
    }
    Test 'Guard preserves child stdout, stderr and a nonzero exit code' {
        $arguments = @('--version')
        $result = Invoke-GuardFixture -ArgumentList $arguments -ChildExitCode 23
        Assert-Forwarded $result $arguments -ExitCode 23
        Assert ($result.Output -like '*fake uv stdout*' -and $result.Error -like '*fake uv stderr*')
    }
    Test 'Interactive child input is inherited rather than consumed by the wrapper' {
        $arguments = @('run','python')
        $result = Invoke-GuardFixture -ArgumentList $arguments -InputText 'hello from parent input'
        Assert-Forwarded $result $arguments
        Assert ($result.Output -like '*stdin:hello from parent input*') 'Child standard input did not survive the wrapper.'
    }
    Test 'Every invocation applies managed directories and temporary paths only to its child' {
        $before = @{}
        foreach ($key in $environmentKeys) { $before[$key] = [Environment]::GetEnvironmentVariable($key,'Process') }
        $result = Invoke-GuardFixture -ArgumentList @('--no-cache','cache','dir')
        Assert-Forwarded $result @('--no-cache','cache','dir')
        $expected = @('D:\Whinset\Cache\uv','D:\Whinset\Cache\uv-python','D:\Whinset\Runtime\Python','D:\Whinset\Tools\python-bin','D:\Whinset\Tools\uv','D:\Whinset\Tools\uv-bin','D:\Whinset\Temp','D:\Whinset\Temp','unchanged-project-setting')
        Assert ($result.Environment.Count -eq $expected.Count)
        for ($i=0; $i -lt $expected.Count; $i++) { Assert ($result.Environment[$i] -ceq $expected[$i]) "Incorrect child environment for $($environmentKeys[$i])." }
        foreach ($key in $environmentKeys) { Assert ([Environment]::GetEnvironmentVariable($key,'Process') -ceq $before[$key]) 'The guard changed its parent process environment.' }
        Assert (Test-Path -LiteralPath $result.ChecksPath) 'Native storage validation was bypassed.'
    }
    Test 'uv cache overrides on C are blocked before executing uv or uvx' {
        foreach ($arguments in @(
            @('--cache-dir','C:\cache','sync'), @('sync','--cache-dir=C:\cache'),
            @('run','--python','3.15','--cache-dir','C:\cache','python'),
            @('tool','run','--from','ruff','--cache-dir=C:\cache','ruff')
        )) { Assert-Blocked (Invoke-GuardFixture -ArgumentList $arguments) }
        Assert-Blocked (Invoke-GuardFixture -Tool uvx -ArgumentList @('--from','ruff','--cache-dir','C:\cache','ruff'))
    }
    Test 'Both cache override syntaxes allow a validated directory within DataRoot' {
        foreach ($arguments in @(@('sync','--cache-dir','D:\Whinset\Cache\custom'), @('--cache-dir=D:\Whinset\Cache\custom','sync'))) {
            Assert-Forwarded (Invoke-GuardFixture -ArgumentList $arguments) $arguments
        }
    }
    Test 'Cache overrides reject root escapes, traversal, UNC and missing values' {
        foreach ($path in @('D:\Whinset-other\cache','E:\cache','D:\Whinset\..\outside','\\server\cache','relative-cache','')) {
            Assert-Blocked (Invoke-GuardFixture -ArgumentList @('sync',('--cache-dir=' + $path)))
        }
        Assert-Blocked (Invoke-GuardFixture -ArgumentList @('sync','--cache-dir')) '*requires*non-C*'
    }
    Test 'An explicit separator leaves child cache options untouched' {
        foreach ($arguments in @(@('run','--','python','script.py','--cache-dir','C:\child-cache'), @('tool','run','--','tool-name','--cache-dir=C:\child-cache'))) {
            Assert-Forwarded (Invoke-GuardFixture -ArgumentList $arguments) $arguments
        }
        $arguments = @('--','tool-name','--cache-dir','C:\child-cache')
        Assert-Forwarded (Invoke-GuardFixture -Tool uvx -ArgumentList $arguments) $arguments -Tool uvx
    }
    Test 'Known run options identify the child boundary without requiring a separator' {
        foreach ($arguments in @(
            @('run','python','script.py','--cache-dir','C:\child-cache'),
            @('run','--python','3.15','python','--cache-dir=C:\child-cache'),
            @('run','-p3.15','--with','httpx','python','--cache-dir','C:\child-cache'),
            @('run','-m','module_name','--cache-dir','C:\child-cache'),
            @('tool','run','--from','tool-package','tool-name','--cache-dir','C:\child-cache')
        )) { Assert-Forwarded (Invoke-GuardFixture -ArgumentList $arguments) $arguments }
        $arguments = @('--from','tool-package','tool-name','--cache-dir=C:\child-cache')
        Assert-Forwarded (Invoke-GuardFixture -Tool uvx -ArgumentList $arguments) $arguments -Tool uvx
    }
    Test 'Unknown option arity cannot disguise a later uv cache override as a child argument' {
        foreach ($arguments in @(
            @('run','--future-option','possible-value','--cache-dir','C:\cache','python'),
            @('run','--future-option','possible-value','--cache-dir=D:\Whinset\Cache\custom','python')
        )) { Assert-Blocked (Invoke-GuardFixture -ArgumentList $arguments) '*Put -- before the child command*' }
        $arguments = @('run','--future-option','possible-value','--','python','--cache-dir','C:\child-cache')
        Assert-Forwarded (Invoke-GuardFixture -ArgumentList $arguments) $arguments
    }
    Test 'Empty or C context roots, unavailable storage and missing uv fail closed' {
        foreach ($badRoot in @('','C:\Whinset')) { Assert-Blocked (Invoke-GuardFixture -DataRoot $badRoot -ArgumentList @('--version')) }
        Assert-Blocked (Invoke-GuardFixture -NativeFailure 'volume unavailable' -ArgumentList @('--version')) '*Simulated native storage rejection*'
        Assert-Blocked (Invoke-GuardFixture -MissingExecutable -ArgumentList @('--version')) '*executable is missing*'
    }
} finally {
    if ($EvidencePath) {
        Write-WhinsetJsonFileAtomically -Path $EvidencePath -Value ([ordered]@{
            SchemaVersion=1; Suite='Managed uv guard; real child PowerShell and fake native uv, simulated Windows storage validation'
            PowerShellVersion=$PSVersionTable.PSVersion.ToString(); WindowsCmdWrapperTested=$false; WindowsNativeStorageTested=$false
            Results=@($results.ToArray())
        })
    }
    if (Test-Path -LiteralPath $testRoot) { Remove-Item -LiteralPath $testRoot -Recurse -Force -ErrorAction SilentlyContinue }
}
$failed = @($results | Where-Object Status -eq 'FAIL').Count
Write-Output "$($results.Count - $failed) passed; $failed failed; native Windows CMD/volume/ACL acceptance not run"
if ($failed) { exit 1 }
exit 0
