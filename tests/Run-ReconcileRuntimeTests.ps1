#requires -Version 5.1
param([string]$EvidencePath='',[string]$UvPath='')
# Real uv tests use only an isolated temporary tree and never download Python.
# The Linux Python fixture copies the current interpreter and standard library.
# Native Windows path/registry checks are covered separately, not claimed here.
$ErrorActionPreference='Stop'
Set-StrictMode -Version Latest
$root=Split-Path $PSScriptRoot -Parent
$script:WhinsetRoot=$root
. (Join-Path $root 'src/Configuration.ps1')
. (Join-Path $root 'src/SetupNewPC.Core.ps1')
Get-ChildItem -LiteralPath (Join-Path $root 'src/Whinset') -Filter '*.ps1' -File | Sort-Object Name | ForEach-Object { . $_.FullName }
$script:runtimeNativeCommand=(Get-Command Invoke-WhinsetExternalCommand).ScriptBlock
$results=New-Object 'Collections.Generic.List[object]'
$testRoot=Join-Path ([IO.Path]::GetTempPath()) ('Whinset-runtime-reconcile-'+[guid]::NewGuid().ToString('N'))
[void](New-Item -ItemType Directory -Path $testRoot -Force)
$environmentNames=@('WHINSET_DATA_ROOT','WHINSET_STATE_ROOT','WHINSET_STORAGE_CONFIG','UV_CACHE_DIR','UV_PYTHON_CACHE_DIR','UV_PYTHON_INSTALL_DIR','UV_PYTHON_BIN_DIR','UV_TOOL_DIR','UV_TOOL_BIN_DIR','UV_PYTHON_PREFERENCE','UV_PYTHON_DOWNLOADS','UV_OFFLINE','UV_MANAGED_PYTHON','UV_NO_MANAGED_PYTHON','TMP','TEMP','TMPDIR')
$prior=@{};foreach($name in $environmentNames){$prior[$name]=[Environment]::GetEnvironmentVariable($name,'Process')}
$realUvVersion='';$realPythonVersion=''
function Assert($Value,[string]$Message='Assertion failed'){if(-not $Value){throw $Message}}
function Test([string]$Name,[scriptblock]$Action){
    try{& $Action;$results.Add([pscustomobject]@{Name=$Name;Status='PASS';Detail=''});Write-Output "PASS $Name"}
    catch{$results.Add([pscustomobject]@{Name=$Name;Status='FAIL';Detail=[string]$_});Write-Output "FAIL $Name : $_`n$($_.ScriptStackTrace)"}
}
function NotRun([string]$Name,[string]$Detail){$results.Add([pscustomobject]@{Name=$Name;Status='NOT RUN';Detail=$Detail});Write-Output "NOT RUN $Name : $Detail"}
function CommandResult([string]$Output='', [bool]$Success=$true,[string]$ErrorText='',[bool]$TimedOut=$false){
    return [pscustomobject]@{Success=$Success;ExitCode=$(if($Success){0}else{2});Output=$Output;Error=$ErrorText;TimedOut=$TimedOut}
}
try {
    $settings=Read-WhinsetGenesisSettings -Path (Join-Path $root 'config/genesis.json')
    $layout=Get-WhinsetStorageLayout -Storage $settings.Storage
    $plan=[pscustomobject]@{Request=[pscustomobject]@{Storage=$settings.Storage;DataRoot='';Packages=@('uv');PythonVersion='3.15'};Execution=[pscustomobject]@{InstallTimeoutSeconds=60}}
    Test 'Storage does not inject a Python preference or overwrite user policy' {
        $values=Get-WhinsetStorageEnvironment -Plan $plan
        Assert (-not $values.Contains('UV_PYTHON_PREFERENCE'))
        $legacy=@{UV_PYTHON_PREFERENCE='managed';WHINSET_STATE_ROOT=$layout.State;WHINSET_STORAGE_CONFIG=($layout.State+'\storage.json');UV_PYTHON_INSTALL_DIR=($layout.Runtime+'\Python');UV_CACHE_DIR=($layout.Cache+'\uv')}
        Assert (Test-WhinsetLegacyUvPreference -Storage $layout -Values $legacy)
        foreach($policy in @('only-managed','only-system','system','')){
            $legacy.UV_PYTHON_PREFERENCE=$policy
            Assert (-not (Test-WhinsetLegacyUvPreference -Storage $layout -Values $legacy)) "Explicit policy $policy was mistaken for old Whinset state."
        }
        $legacy.UV_PYTHON_PREFERENCE='managed';$legacy.WHINSET_STORAGE_CONFIG='D:\another\storage.json'
        Assert (-not (Test-WhinsetLegacyUvPreference -Storage $layout -Values $legacy)) 'An unrelated managed policy would be removed.'
    }
    Test 'Only an identified old managed process value is removed' {
        $values=@{UV_PYTHON_PREFERENCE='managed';WHINSET_STATE_ROOT=$layout.State;WHINSET_STORAGE_CONFIG=($layout.State+'\storage.json');UV_PYTHON_INSTALL_DIR=($layout.Runtime+'\Python');UV_CACHE_DIR=($layout.Cache+'\uv')}
        foreach($entry in $values.GetEnumerator()){[Environment]::SetEnvironmentVariable($entry.Key,$entry.Value,'Process')}
        Assert (Remove-WhinsetLegacyUvPreference -Storage $layout -Scope Process)
        Assert (-not (Test-Path Env:UV_PYTHON_PREFERENCE)) 'The old value must be absent, not an invalid empty option.'
        $env:UV_PYTHON_PREFERENCE='only-system'
        Assert (-not (Remove-WhinsetLegacyUvPreference -Storage $layout -Scope Process))
        Assert ($env:UV_PYTHON_PREFERENCE -ceq 'only-system')
    }

    $script:nodeCalls=New-Object 'Collections.Generic.List[string]'
    $script:nodeMode='default';$script:nodeVersion='v22.12.0'
    $script:nodeRoot=Join-Path $testRoot 'node-shell'
    [void](New-Item -ItemType Directory -Path $script:nodeRoot -Force)
    [IO.File]::WriteAllText((Join-Path $script:nodeRoot 'node.exe'),'mock executable; never started')
    function Invoke-NodeFixture {
        param([string]$Mode)
        $script:nodeMode=$Mode;$script:nodeCalls.Clear()
        function Get-WhinsetPlanStorage {param($Plan) return [pscustomobject]@{Enabled=$true;Runtime='D:\fixture-runtimes'}}
        function Find-WhinsetManagedExecutable {param($Plan,$PackageKey,$FileName) return 'fixture-fnm.exe'}
        function Initialize-WhinsetFnmSession {param($Plan,$FnmPath) return $script:nodeRoot}
        function Assert-WhinsetFnmShellTarget {param($Plan,$Multishell) return $script:nodeRoot}
        # This fixture tests selection and command outcomes. Windows path/link
        # handling is exercised without these substitutes in RuntimeLinkTests.
        function Resolve-WhinsetRuntimePath {param($Path,$Root,$PathType) Assert ($Path -ceq (Join-Path $script:nodeRoot 'node.exe'));Assert ($PathType -eq 'Leaf');return $Path}
        function Invoke-WhinsetExternalCommand {
            param($FilePath,$ArgumentList,$TimeoutSeconds)
            $command=$ArgumentList -join ' ';$script:nodeCalls.Add($command)
            switch($command){
                'use default' {return (CommandResult -Success ($script:nodeMode -in @('default','broken')) -ErrorText 'No default')}
                'list' {if($script:nodeMode -eq 'missing'){return (CommandResult 'system')};return (CommandResult "* v22.12.0`n  v24.1.0")}
                'use v24.1.0' {$script:nodeVersion='v24.1.0';return (CommandResult)}
                'current' {return (CommandResult $script:nodeVersion)}
                '--version' {if($script:nodeMode -eq 'broken'){return (CommandResult -Success $false -ErrorText 'Node executable cannot run')};return (CommandResult $script:nodeVersion)}
                'default v24.1.0' {return (CommandResult)}
                'install --lts --use' {return (CommandResult -Success $false -TimedOut $true -ErrorText 'simulated timeout')}
                default {throw "Unexpected fnm command: $command"}
            }
        }
        return (Invoke-WhinsetFnmOperation -Plan $plan)
    }
    Test 'A working Node default is reused without install, network inventory or default changes' {
        $result=Invoke-NodeFixture default
        Assert ($result.Status -eq 'Succeeded' -and $result.InstallationStatus -eq 'Existing' -and $result.VerificationStatus -eq 'Passed') ($result | ConvertTo-Json -Depth 12)
        Assert (($script:nodeCalls -join '|') -ceq 'use default|current|--version')
    }
    Test 'Missing Node default reuses an already installed version and repairs only the default' {
        $result=Invoke-NodeFixture no-default
        Assert ($result.Status -eq 'Succeeded' -and $result.InstallationStatus -eq 'Existing') ($result | ConvertTo-Json -Depth 12)
        Assert ($script:nodeCalls.Contains('default v24.1.0'))
        Assert (@($script:nodeCalls | Where-Object {$_ -like 'install*' -or $_ -like 'list-remote*'}).Count -eq 0)
    }
    Test 'A broken existing Node reports verification failure and is not replaced' {
        $result=Invoke-NodeFixture broken
        Assert ($result.Status -eq 'Failed' -and $result.Phase -eq 'Verification' -and $result.InstallationStatus -eq 'Existing') ($result | ConvertTo-Json -Depth 12)
        Assert ($result.ErrorDetails.Command -like '*node.exe' -and $result.ErrorDetails.ErrorOutput -eq 'Node executable cannot run')
        Assert (@($script:nodeCalls | Where-Object {$_ -like 'install*'}).Count -eq 0)
    }
    Test 'Node is installed only when local inventory is empty, and timeout remains unknown' {
        $result=Invoke-NodeFixture missing
        Assert ($result.Status -eq 'Failed' -and $result.Phase -eq 'Installation' -and $result.InstallationStatus -eq 'Unknown' -and $result.StopAll)
        Assert ($script:nodeCalls.Contains('install --lts --use'))
    }

    Test 'Python installer success does not assert installed when discovery cannot locate it' {
        function Get-WhinsetPlanStorage {param($Plan) return [pscustomobject]@{Enabled=$true}}
        function Find-WhinsetManagedExecutable {param($Plan,$PackageKey,$FileName) return 'fixture-uv.exe'}
        function Assert-WhinsetUvDirectories {param($Plan,$UvPath)}
        $script:findNumber=0
        function Find-WhinsetVerifiedManagedPython {
            param($Plan,$UvPath)
            $script:findNumber++
            return [pscustomobject]@{Status=$(if($script:findNumber -eq 1){'Missing'}else{'Failed'});Phase='Discovery';InstallationStatus='Unknown';Path='';Version='';Error='Discovery result unavailable';ErrorDetails=$null}
        }
        function Invoke-WhinsetExternalCommand {param($FilePath,$ArgumentList,$TimeoutSeconds) return (CommandResult)}
        $result=Invoke-WhinsetManagedPythonOperation -Plan $plan
        Assert ($result.Status -eq 'Failed' -and $result.Phase -eq 'Verification' -and $result.InstallationStatus -eq 'Unknown' -and $result.VerificationStatus -eq 'Failed')
    }

    if(-not $UvPath){
        $uvCommand=Get-Command uv.exe -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
        if(-not $uvCommand){$uvCommand=Get-Command uv -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1}
        if($uvCommand){$UvPath=$uvCommand.Source}
    }
    $script:runtimeUv=$UvPath
    $script:realRoot=Join-Path $testRoot 'real-uv'
    $script:realLayout=[pscustomobject]@{Enabled=$true;Runtime=(Join-Path $script:realRoot 'runtime');Tools=(Join-Path $script:realRoot 'tools');Cache=(Join-Path $script:realRoot 'cache');Temp=(Join-Path $script:realRoot 'temp')}
    $nativeDirs=@{
        UV_CACHE_DIR=(Join-Path $script:realLayout.Cache 'uv');UV_PYTHON_CACHE_DIR=(Join-Path $script:realLayout.Cache 'uv-python')
        UV_PYTHON_INSTALL_DIR=(Join-Path $script:realLayout.Runtime 'Python');UV_PYTHON_BIN_DIR=(Join-Path $script:realLayout.Tools 'python-bin')
        UV_TOOL_DIR=(Join-Path $script:realLayout.Tools 'uv');UV_TOOL_BIN_DIR=(Join-Path $script:realLayout.Tools 'uv-bin')
        TMP=$script:realLayout.Temp;TEMP=$script:realLayout.Temp;TMPDIR=$script:realLayout.Temp
    }
    foreach($entry in $nativeDirs.GetEnumerator()){[void](New-Item -ItemType Directory -Path $entry.Value -Force);[Environment]::SetEnvironmentVariable($entry.Key,$entry.Value,'Process')}
    $env:UV_OFFLINE='true';$env:UV_PYTHON_DOWNLOADS='never'
    [Environment]::SetEnvironmentVariable('UV_MANAGED_PYTHON',[NullString]::Value,'Process')
    [Environment]::SetEnvironmentVariable('UV_NO_MANAGED_PYTHON',[NullString]::Value,'Process')
    if($UvPath -and (Test-Path -LiteralPath $UvPath -PathType Leaf)){
        $version=Invoke-WhinsetExternalCommand -FilePath $UvPath -ArgumentList @('--version') -TimeoutSeconds 20
        $realUvVersion=([string]$version.Output).Trim()
        Test 'Real uv reproduces the old conflict and accepts managed flags without forced preference' {
            $env:UV_PYTHON_PREFERENCE='managed'
            $old=Invoke-WhinsetExternalCommand -FilePath $UvPath -ArgumentList @('python','find','--managed-python','--no-project','--no-config','--no-python-downloads','--offline','3.99') -TimeoutSeconds 20
            Assert (-not $old.Success -and $old.Error -like '*cannot be used with*--python-preference*') $old.Error
            [Environment]::SetEnvironmentVariable('UV_PYTHON_PREFERENCE',[NullString]::Value,'Process')
            foreach($flag in @('--managed-python','--no-managed-python')){
                $query=Invoke-WhinsetExternalCommand -FilePath $UvPath -ArgumentList @('python','find',$flag,'--no-project','--no-config','--no-python-downloads','--offline','3.99') -TimeoutSeconds 20
                Assert (-not $query.Success -and $query.Error -match 'No interpreter found' -and $query.Error -notmatch 'cannot be used with') $query.Error
            }
        }
    } else {NotRun 'Real uv mutual-option compatibility' 'No native uv executable was available; no simulated result is counted as real uv acceptance.'}

    $pythonCommand=Get-Command python3 -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    if(-not $pythonCommand){$pythonCommand=Get-Command python -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1}
    $fixtureAvailable=$UvPath -and $pythonCommand -and [Environment]::OSVersion.Platform -ne 'Win32NT'
    if($fixtureAvailable){
        $fixtureScript=@'
import sys,sysconfig,pathlib,shutil,json
root=pathlib.Path(sys.argv[1]);version='.'.join(map(str,sys.version_info[:3]));minor='.'.join(map(str,sys.version_info[:2]))
dist=root/('cpython-'+version+'-linux-x86_64-gnu');(dist/'bin').mkdir(parents=True)
exe=dist/'bin'/('python'+minor);shutil.copy2(sys.executable,exe)
(dist/'bin'/'python3').symlink_to(exe.name)
shutil.copytree(sysconfig.get_path('stdlib'),dist/'lib'/('python'+minor),ignore=shutil.ignore_patterns('site-packages','__pycache__'))
print(json.dumps({'Version':version,'Executable':str(exe)}))
'@
        $fixture=Invoke-WhinsetExternalCommand -FilePath $pythonCommand.Source -ArgumentList @('-c',$fixtureScript,$env:UV_PYTHON_INSTALL_DIR) -TimeoutSeconds 60
        if(-not $fixture.Success){throw "Could not create local Python fixture: $($fixture.Error)"}
        $fixtureInfo=$fixture.Output | ConvertFrom-Json
        $realPythonVersion=[string]$fixtureInfo.Version
        $script:realPython=[string]$fixtureInfo.Executable
        $script:realPlan=[pscustomobject]@{Request=[pscustomobject]@{Packages=@('uv');PythonVersion=$realPythonVersion};Execution=[pscustomobject]@{InstallTimeoutSeconds=60}}
        $script:realCommands=New-Object 'Collections.Generic.List[object]'
        function Invoke-RealPythonFixture {
            $script:realCommands.Clear()
            function Get-WhinsetPlanStorage {param($Plan) return $script:realLayout}
            function Find-WhinsetManagedExecutable {param($Plan,$PackageKey,$FileName) return $script:runtimeUv}
            function Assert-WhinsetUvDirectories {param($Plan,$UvPath) Assert ((Get-Item -LiteralPath $env:UV_PYTHON_INSTALL_DIR).PSIsContainer)}
            function Assert-WhinsetStoragePath {param($Path,[switch]$RequireExisting) Assert ($Path.StartsWith($script:realRoot,[StringComparison]::Ordinal));Assert (Test-Path -LiteralPath $Path -PathType Container);return $Path}
            # Actual Linux uv/Python integration, not NTFS link acceptance.
            function Resolve-WhinsetRuntimePath {param($Path,$Root,$PathType) Assert ($Path.StartsWith($Root.TrimEnd('/')+'/',[StringComparison]::Ordinal));Assert (Test-Path -LiteralPath $Path -PathType Leaf);return $Path}
            function Add-WhinsetUserPathEntry {param($PathEntry,[switch]$Prepend) Assert ($PathEntry.StartsWith($script:realRoot,[StringComparison]::Ordinal));return $true}
            function Invoke-WhinsetExternalCommand {
                param($FilePath,$ArgumentList,$TimeoutSeconds)
                $script:realCommands.Add([pscustomobject]@{FilePath=$FilePath;Arguments=@($ArgumentList)})
                if($FilePath -eq $script:runtimeUv -and $ArgumentList.Count -gt 1 -and $ArgumentList[0] -eq 'python' -and $ArgumentList[1] -eq 'install'){
                    Assert ('--offline' -in $ArgumentList -and '--no-python-downloads' -in $ArgumentList) 'A real runtime test attempted an online Python install.'
                }
                return (& $script:runtimeNativeCommand -FilePath $FilePath -ArgumentList $ArgumentList -TimeoutSeconds $TimeoutSeconds)
            }
            return (Invoke-WhinsetManagedPythonOperation -Plan $script:realPlan)
        }
        Test 'Real uv reuses local Python and repairs only missing command entries offline' {
            $before=(Get-FileHash -LiteralPath $script:realPython -Algorithm SHA256).Hash
            $env:UV_PYTHON_PREFERENCE='only-system'
            $result=Invoke-RealPythonFixture
            Assert ($result.Status -eq 'Succeeded' -and $result.InstallationStatus -eq 'Existing' -and $result.VerificationStatus -eq 'Passed') ($result | ConvertTo-Json -Depth 15)
            Assert ($env:UV_PYTHON_PREFERENCE -ceq 'only-system') 'The explicit user policy was changed.'
            Assert ($before -ceq (Get-FileHash -LiteralPath $script:realPython -Algorithm SHA256).Hash) 'Existing interpreter bytes changed.'
            $repairs=@($script:realCommands | Where-Object {($_.Arguments -join ' ') -like 'python install*'})
            Assert ($repairs.Count -eq 1 -and $repairs[0].Arguments[2] -ceq $realPythonVersion)
        }
        Test 'Real Python reconciliation repeated with ready entries executes no install command' {
            $result=Invoke-RealPythonFixture
            Assert ($result.Status -eq 'Succeeded' -and $result.InstallationStatus -eq 'Existing') ($result | ConvertTo-Json -Depth 15)
            Assert (@($script:realCommands | Where-Object {($_.Arguments -join ' ') -like 'python install*'}).Count -eq 0)
            Assert (@($script:realCommands | Where-Object {($_.Arguments -join ' ') -eq '--version'}).Count -ge 1) 'Existing Python was not executed for verification.'
        }
        Test 'Real uv parameter errors remain discovery failures and do not trigger installation' {
            $env:UV_MANAGED_PYTHON='true'
            try{
                $result=Invoke-RealPythonFixture
                Assert ($result.Status -eq 'Failed' -and $result.Phase -eq 'Discovery' -and $result.InstallationStatus -eq 'Unknown') ($result | ConvertTo-Json -Depth 15)
                Assert ($result.ErrorDetails.ErrorOutput -like '*cannot be used with*')
                Assert (@($script:realCommands | Where-Object {($_.Arguments -join ' ') -like 'python install*'}).Count -eq 0)
            }finally{[Environment]::SetEnvironmentVariable('UV_MANAGED_PYTHON',[NullString]::Value,'Process')}
        }
        Test 'Real uv preserves a broken existing managed interpreter without attempting reinstall' {
            $backup=$script:realPython+'.test-backup'
            Copy-Item -LiteralPath $script:realPython -Destination $backup
            try{
                [IO.File]::WriteAllText($script:realPython,"#!/bin/sh`necho 'existing interpreter is broken' >&2`nexit 1`n",(New-Object Text.UTF8Encoding($false)))
                $result=Invoke-RealPythonFixture
                Assert ($result.Status -eq 'Failed' -and $result.VerificationStatus -eq 'Failed') ($result | ConvertTo-Json -Depth 15)
                Assert ($result.ErrorDetails.ErrorOutput -like '*existing interpreter is broken*') 'The intended broken interpreter was not queried.'
                Assert (@($script:realCommands | Where-Object {($_.Arguments -join ' ') -like 'python install*'}).Count -eq 0)
                Assert ((Get-Content -LiteralPath $script:realPython -Raw) -like '*existing interpreter is broken*')
            }finally{Copy-Item -LiteralPath $backup -Destination $script:realPython -Force;Remove-Item -LiteralPath $backup -Force}
        }
    }else{
        foreach($name in @('Real local Python reuse and offline command repair','Real repeated Python reconciliation without install','Real uv parser error classification','Real broken Python preservation')){NotRun $name 'A real uv plus the Linux local-interpreter fixture was unavailable. Native Windows installation is not simulated as a pass.'}
    }
} finally {
    foreach($name in $prior.Keys){$value=$prior[$name];if($null -eq $value){$value=[NullString]::Value};[Environment]::SetEnvironmentVariable($name,$value,'Process')}
    if($EvidencePath){Write-WhinsetJsonFileAtomically -Path $EvidencePath -Value ([ordered]@{SchemaVersion=1;Suite='Runtime reconciliation: real offline uv plus portable Node and failure-state fixtures';PowerShellVersion=$PSVersionTable.PSVersion.ToString();NativeUvVersion=$realUvVersion;LocalPythonFixtureVersion=$realPythonVersion;WindowsNativeAcceptance=$false;Results=@($results.ToArray())})}
    if(Test-Path -LiteralPath $testRoot){Remove-Item -LiteralPath $testRoot -Recurse -Force -ErrorAction SilentlyContinue}
}
$failed=@($results | Where-Object Status -eq 'FAIL').Count
$notRun=@($results | Where-Object Status -eq 'NOT RUN').Count
$passed=@($results | Where-Object Status -eq 'PASS').Count
Write-Output "$passed passed; $failed failed; $notRun NOT RUN; native Windows installation not run"
if($failed){exit 1}
exit 0
