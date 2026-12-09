#requires -Version 5.1
param([string]$EvidencePath = '')
# Portable storage-policy regression tests. The real planner, trust checks,
# dependency scheduler and runtime directory guards run. Windows volumes, ACLs,
# installers, persistent environment writes and uv/fnm processes are simulated.
# This suite does not certify actual Windows 11 installation or non-C placement.
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
$root = Split-Path $PSScriptRoot -Parent
$script:WhinsetRoot = $root
. (Join-Path $root 'src/Configuration.ps1')
. (Join-Path $root 'src/SetupNewPC.Core.ps1')
Get-ChildItem -LiteralPath (Join-Path $root 'src/Whinset') -Filter '*.ps1' -File | Sort-Object Name | ForEach-Object { . $_.FullName }

$script:testRoot = Join-Path ([IO.Path]::GetTempPath()) ('Whinset-storage-' + [guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $script:testRoot -Force | Out-Null
$results = New-Object Collections.Generic.List[object]
$catalogPath = Join-Path $root 'config/packages.json'
$environment = [pscustomobject]@{
    Caption='Windows 11 simulated storage fixture'; OsVersion='10.0.26100'; BuildNumber=26100; ProductType=1; IsWindows11=$true
    PowerShellVersion='5.1'; PowerShellEdition='Desktop'; Is64BitProcess=$true; Architecture='x64'
    IsAdministrator=$false; ComputerName='STORAGE-TEST'; UserSid='S-1-5-21-STORAGE-TEST'
    UserProfile=$script:testRoot; LocalAppData=$script:testRoot; Temp=$script:testRoot
    WingetAvailable=$true; WingetVersion='1.9.0'; WingetVersionOk=$true; PendingReboot=@(); Blockers=@(); Warnings=@(); BootId='storage-test-boot'
}

function Assert($Value, [string]$Message = 'Assertion failed') { if (-not $Value) { throw $Message } }
function Reject([scriptblock]$Action, [string]$Pattern = '*') {
    $caught = $false
    try { & $Action | Out-Null } catch { $caught = $true; Assert ($_.Exception.Message -like $Pattern) "Unexpected rejection: $_" }
    Assert $caught 'Expected rejection'
}
function Test([string]$Name, [scriptblock]$Action) {
    try {
        & $Action
        $results.Add([pscustomobject]@{ Name=$Name; Status='PASS'; Detail='' })
        Write-Output "PASS $Name"
    } catch {
        $results.Add([pscustomobject]@{ Name=$Name; Status='FAIL'; Detail=[string]$_ })
        Write-Output "FAIL $Name : $_`n$($_.ScriptStackTrace)"
    }
}
function New-StorageFixture {
    param([string[]]$Package = @('uv','fnm','Go'), [string]$DataRoot = 'D:\Whinset', [switch]$AllowSystemInstall)
    return (New-WhinsetPlan -CatalogPath $catalogPath -Profile Custom -Package $Package -DataRoot $DataRoot -AllowSystemInstall:$AllowSystemInstall -ConfigureEnvironment -Offline -Environment $environment)
}
function Copy-StorageFixture($Plan) { return (ConvertTo-WhinsetJson -Value $Plan -Depth 60 | ConvertFrom-Json) }
function Assert-StoredPlanRejected($Plan, [string]$ExpectedPlanHash, [string]$Pattern) {
    $path = Join-Path $script:testRoot ([guid]::NewGuid().ToString('N') + '.json')
    Write-WhinsetJsonFileAtomically -Path $path -Value $Plan
    Reject { Get-WhinsetTrustedPlan -PlanPath $path -ExpectedPlanHash $ExpectedPlanHash } $Pattern
}
function New-SimulatedCommandResult {
    param([string]$Output = '', [bool]$Success = $true, [bool]$TimedOut = $false)
    return [pscustomobject]@{ Success=$Success; ExitCode=$(if ($Success) { 0 } else { 1 }); TimedOut=$TimedOut; Output=$Output; Error='' }
}

# Any unexpected subprocess invocation fails closed, even if a runtime test
# accidentally misses a more specific local mock.
function Invoke-WhinsetExternalCommand { param($FilePath,$ArgumentList,$TimeoutSeconds,$WorkingDirectory) throw "Unmocked external command: $FilePath $($ArgumentList -join ' ')" }
function Invoke-WhinsetStorageOperation { param($Plan) throw 'Persistent environment writes are outside this portable suite.' }

try {
    Test 'DataRoot normalizes a non-system local directory without touching a filesystem' {
        Assert ((Resolve-WhinsetDataRoot -DataRoot 'd:/Whinset/Development/') -ceq 'D:\Whinset\Development')
        Assert ((Resolve-WhinsetDataRoot -DataRoot '') -ceq '')
        $layout = Get-WhinsetStorageLayout -DataRoot 'D:\Whinset'
        Assert ($layout.Enabled -and $layout.State -ceq 'D:\Whinset\State' -and $layout.Temp -ceq 'D:\Whinset\Temp')
        Assert (-not (Get-WhinsetStorageLayout -DataRoot '').Enabled)
    }
    Test 'DataRoot rejects C, another system drive, UNC, drive roots and unsafe components' {
        foreach ($invalid in @('C:\Whinset','c:/Whinset','D:\','D:Whinset','Whinset','\\server\share\Whinset','\\?\D:\Whinset','D:\parent\..\Whinset','D:\.\Whinset','D:\Whinset:stream','D:\bad\\child','D:\bad.\child','D:\bad \child','D:\CON','D:\nul.txt','D:\COM1','D:\a?b')) {
            Reject { Resolve-WhinsetDataRoot -DataRoot $invalid }
        }
        $prior = [Environment]::GetEnvironmentVariable('SystemDrive','Process')
        try { $env:SystemDrive = 'Z:'; Reject { Resolve-WhinsetDataRoot -DataRoot 'Z:\Whinset' } '*system drive*' }
        finally { [Environment]::SetEnvironmentVariable('SystemDrive',$prior,'Process') }
    }
    Test 'uv and fnm plans require explicit non-C storage before any runtime download' {
        foreach ($key in @('uv','fnm')) {
            $plan = New-StorageFixture -Package @($key) -DataRoot ''
            Assert (@($plan.Blockers | Where-Object { $_ -like '*require validated non-C Storage or an explicit legacy -DataRoot*' }).Count -eq 1) "$key was permitted without an explicit storage target."
            Assert (@($plan.Operations | Where-Object Kind -eq 'config-storage').Count -eq 0)
        }
        $valid = New-StorageFixture -Package @('uv','fnm')
        Assert (@($valid.Blockers).Count -eq 0) ($valid.Blockers -join '; ')
    }
    Test 'uv-managed Python has no separate system Python package or dependency' {
        $plan = New-StorageFixture -Package @('uv')
        Assert (@($plan.Request.Packages).Count -eq 1 -and $plan.Request.Packages[0] -eq 'uv')
        Assert (@($plan.Operations | Where-Object { $_.Id -like '*SystemPython*' -or $_.PackageId -like 'Python.Python.*' }).Count -eq 0)
        $config = @($plan.Operations | Where-Object Id -eq 'config:uv-python')
        Assert ($config.Count -eq 1 -and $config[0].Privilege -eq 'user')
        Assert (@($config[0].DependsOn) -contains 'package:uv')
        Assert (@($config[0].DependsOn) -contains 'config:uv-guard') 'Managed Python must wait for the ordinary-command storage guard.'
        Assert (@($config[0].DependsOn | Where-Object { $_ -like '*SystemPython*' }).Count -eq 0)
    }
    Test 'An explicit empty Custom plan creates and verifies an empty operation graph' {
        $plan = New-StorageFixture -Package @() -DataRoot ''
        Assert ($plan.Request.Profile -eq 'custom' -and @($plan.Request.Packages).Count -eq 0)
        Assert (@($plan.Operations).Count -eq 0 -and @($plan.Order).Count -eq 0)
        Assert (@($plan.Identity.Packages).Count -eq 0 -and @($plan.Identity.Operations).Count -eq 0)
        Assert ($plan.Summary.OperationCount -eq 0 -and -not $plan.Summary.RequiresElevation -and $plan.Summary.UacPromptsExpected -eq 0)
        Assert (@($plan.Blockers).Count -eq 0) ($plan.Blockers -join '; ')
        $trust = Test-WhinsetPlanTrust -Plan $plan
        Assert $trust.Valid ($trust.Errors -join '; ')
        Assert (@(Get-WhinsetTopologicalOrder -Nodes @($plan.Operations)).Count -eq 0)
        $path = Join-Path $script:testRoot 'empty-custom-plan.json'
        Write-WhinsetJsonFileAtomically -Path $path -Value $plan
        $rebuilt = Get-WhinsetTrustedPlan -PlanPath $path -ExpectedPlanHash $plan.PlanHash
        Assert ($rebuilt.PlanHash -ceq $plan.PlanHash -and @($rebuilt.Operations).Count -eq 0 -and @($rebuilt.Order).Count -eq 0)
    }
    Test 'Preflight keeps failed non-C placement unsatisfied while reusing pre-existing external packages' {
        $script:preflightProbes = 0
        $script:preflightLocationChecks = 0
        function Test-WhinsetPackageInstalled {
            param($Package,[switch]$AcceptAgreements)
            Assert ($Package.Key -eq 'Go' -and $AcceptAgreements) 'Unexpected package probe in the preflight fixture.'
            $script:preflightProbes++
            return [pscustomobject]@{ Installed=$true; VersionVerified=$true; Error=''; ExitCode=0 }
        }
        function Assert-WhinsetPackageLocation {
            param($Key,$Location,$Storage)
            $script:preflightLocationChecks++
            Assert ($Key -eq 'Go' -and $Location -ceq 'D:\Whinset\Programs\Go' -and $Storage.Root -ceq 'D:\Whinset') 'Preflight checked a different location than the plan requested.'
            throw 'Simulated registered package is outside its required non-C install location.'
        }
        # Recovery changes a failed operation back to Pending before preflight;
        # neither that state nor the original Failed state may erase the attempt.
        foreach ($priorStatus in @('Failed','Pending')) {
            $plan = New-StorageFixture -Package @('Go')
            $paths = Get-WhinsetRunPaths -StateRoot (Join-Path $script:testRoot ('preflight-' + $priorStatus)) -PlanHash $plan.PlanHash
            $state = New-WhinsetRunState -Plan $plan -Environment $environment -Paths $paths
            $record = Get-WhinsetOperationRecord -State $state -OperationId 'package:Go'
            $record.Status = $priorStatus
            $record.Attempts = 1
            $operation = @($plan.Operations | Where-Object Id -eq 'package:Go')[0]
            $operation.Action = 'none'
            Invoke-WhinsetPackagePreflightRecheck -Plan $plan -State $state -Paths $paths
            Assert ($record.Status -eq 'Failed' -and $record.Attempts -eq 1 -and $operation.Action -eq 'install') 'Registered-but-misplaced software was converted into completed work.'
            Assert ($record.Error -like '*outside its required non-C install location*') 'Placement failure was not retained in the operation record.'
            Assert (-not (Test-WhinsetOperationTerminalSuccess -Status $record.Status)) 'A failed placement satisfied its dependents.'
            # 2.3 preserves failed evidence but does not retry it in another
            # phase of the same apply. Explicit recovery resets it to Pending.
            Assert (@(Get-WhinsetActionableOperations -Plan $plan -State $state | Where-Object Id -eq 'package:Go').Count -eq 0) 'Failed placement was queued for an unreviewed same-run retry.'
            Assert ((Get-WhinsetExitCodeFromState -State $state) -eq 1) 'Failed placement must remain a failing outcome.'
            $saved = Read-WhinsetRunState -Path $paths.StatePath
            Assert ((Get-WhinsetOperationRecord -State $saved -OperationId 'package:Go').Status -eq 'Failed') 'Saved state lost the placement failure.'
        }
        Assert ($script:preflightLocationChecks -eq 2)
        $plan = New-StorageFixture -Package @('Go')
        $paths = Get-WhinsetRunPaths -StateRoot (Join-Path $script:testRoot 'preflight-existing') -PlanHash $plan.PlanHash
        $state = New-WhinsetRunState -Plan $plan -Environment $environment -Paths $paths
        $record = Get-WhinsetOperationRecord -State $state -OperationId 'package:Go'
        Assert ($record.Attempts -eq 0)
        Invoke-WhinsetPackagePreflightRecheck -Plan $plan -State $state -Paths $paths
        Assert ($record.Status -eq 'AlreadyInstalled' -and $record.Attempts -eq 0) 'A pre-existing external installation was no longer reusable.'
        Assert ((@($plan.Operations | Where-Object Id -eq 'package:Go')[0]).Action -eq 'none')
        Assert ($script:preflightLocationChecks -eq 2 -and $script:preflightProbes -eq 3) 'Pre-existing software was subjected to the failed-attempt placement policy.'
    }
    Test 'Install locations are part of plan identity and change with the data root' {
        $first = New-StorageFixture -Package @('Git')
        $second = New-StorageFixture -Package @('Git') -DataRoot 'D:\Other-Whinset'
        Assert ($first.PlanHash -cne $second.PlanHash) 'Different locations shared a plan identity.'
        $operation = @($first.Operations | Where-Object Id -eq 'package:Git')[0]
        $hashed = @($first.Identity.Operations | Where-Object Id -eq 'package:Git')[0]
        Assert ($operation.InstallLocation -ceq 'D:\Whinset\Programs\Git' -and $hashed.InstallLocation -ceq $operation.InstallLocation)
        $changed = Copy-StorageFixture $first
        (@($changed.Identity.Operations | Where-Object Id -eq 'package:Git')[0]).InstallLocation = 'D:\Other-Whinset\Programs\Git'
        Assert ((Get-WhinsetHashText -Text (Get-WhinsetCanonicalJson $changed.Identity)) -cne $first.PlanHash) 'InstallLocation was excluded from the identity hash.'
        Assert ((Test-WhinsetPlanTrust -Plan $first).Valid)
    }
    Test 'Trust rejects tampered executable locations and storage dependencies' {
        $original = New-StorageFixture -Package @('Git')
        foreach ($change in @('location','dependency','storage-privilege')) {
            $plan = Copy-StorageFixture $original
            $package = @($plan.Operations | Where-Object Id -eq 'package:Git')[0]
            switch ($change) {
                'location' { $package.InstallLocation = 'C:\untrusted-target' }
                'dependency' { $package.DependsOn = @() }
                'storage-privilege' { (@($plan.Operations | Where-Object Id -eq 'config:storage')[0]).Privilege = 'elevated' }
            }
            $trust = Test-WhinsetPlanTrust -Plan $plan
            Assert (-not $trust.Valid -and @($trust.Errors | Where-Object { $_ -like '*hashed identity*' }).Count -gt 0) "Trust accepted changed $change."
            Assert-StoredPlanRejected -Plan $plan -ExpectedPlanHash $original.PlanHash -Pattern '*graph differs*'
        }
    }
    Test 'Trust rejects storage and runtime request changes independently of the identity' {
        $original = New-StorageFixture
        foreach ($change in @('root','system-exception','python-version')) {
            $plan = Copy-StorageFixture $original
            switch ($change) {
                'root' { $plan.Request.DataRoot = 'D:\Other-Whinset' }
                'system-exception' { $plan.Request.AllowSystemInstall = $true }
                'python-version' { $plan.Request.PythonVersion = '3.14' }
            }
            Assert (-not (Test-WhinsetPlanTrust -Plan $plan).Valid) "Trust accepted a changed $change request."
            Assert-StoredPlanRejected -Plan $plan -ExpectedPlanHash $original.PlanHash -Pattern '*hash verification failed*'
        }
    }
    Test 'Storage precedes packages and mixed user/elevated configuration finishes in three phases' {
        $plan = New-StorageFixture
        Assert (@($plan.Blockers).Count -eq 0) ($plan.Blockers -join '; ')
        $ordered = @(Get-WhinsetTopologicalOrder -Nodes $plan.Operations)
        Assert ($ordered.Count -eq $plan.Operations.Count) 'The mixed privilege graph could not be ordered.'
        $storageIndex = [array]::IndexOf($plan.Order,'config:storage')
        $storage = @($plan.Operations | Where-Object Id -eq 'config:storage')[0]
        Assert ($storage.Privilege -eq 'user' -and @($storage.DependsOn).Count -eq 0)
        foreach ($package in @($plan.Operations | Where-Object Kind -eq 'package')) {
            Assert (@($package.DependsOn) -contains 'config:storage') "Package $($package.Id) bypasses storage configuration."
            Assert ([array]::IndexOf($plan.Order,$package.Id) -gt $storageIndex)
        }
        Assert (@($plan.Operations | Where-Object { $_.Kind -eq 'package' -and $_.Privilege -eq 'elevated' }).Count -gt 0)
        Assert ((@($plan.Operations | Where-Object Id -eq 'config:uv-python')[0]).Privilege -eq 'user')
        $paths = [pscustomobject]@{ RunDirectory='simulated'; PlanPath='simulated'; EventsPath='simulated'; ReportPath='simulated' }
        $state = New-WhinsetRunState -Plan $plan -Environment $environment -Paths $paths
        $script:graphCalls = New-Object Collections.Generic.List[object]
        function Save-WhinsetRunState { param($State,$Paths) }
        function Write-WhinsetRunEvent { param($RunDirectory,$Type,$Data) }
        function Invoke-WhinsetOperationInternal {
            param($Plan,$State,$Operation,$Paths)
            foreach ($id in @($Operation.DependsOn)) { Assert ((Get-WhinsetOperationRecord -State $State -OperationId $id).Status -eq 'Succeeded') "Ran $($Operation.Id) before $id."
            }
            $script:graphCalls.Add([pscustomobject]@{ Id=$Operation.Id; Phase=$script:graphPhase })
            return (New-WhinsetOperationResult -Status Succeeded)
        }
        foreach ($phase in @('user','elevated','user')) {
            $script:graphPhase = $phase
            $result = Invoke-WhinsetOperationGraph -Plan $plan -State $state -Paths $paths -Privilege $phase
            Assert (-not $result.StopAll)
        }
        Assert ($script:graphCalls.Count -eq $plan.Operations.Count) 'A graph operation was skipped or executed twice.'
        Assert ($script:graphCalls[0].Id -eq 'config:storage' -and $script:graphCalls[0].Phase -eq 'user')
        Assert (@($state.Operations | Where-Object Status -ne 'Succeeded').Count -eq 0) 'The mixed privilege graph left unfinished work.'
    }
    Test 'Managed runtime directories and caches are on D without a global project environment' {
        $plan = New-StorageFixture -Package @('uv','fnm')
        $values = Get-WhinsetStorageEnvironment -Plan $plan
        $expected = @{
            WHINSET_DATA_ROOT='D:\Whinset'; WHINSET_STATE_ROOT='D:\Whinset\State'; WHINSET_INSTALL_ROOT='D:\Whinset\Whinset'
            UV_CACHE_DIR='D:\Whinset\Cache\uv'; UV_PYTHON_CACHE_DIR='D:\Whinset\Cache\uv-python'
            UV_PYTHON_INSTALL_DIR='D:\Whinset\Runtime\Python'; UV_PYTHON_BIN_DIR='D:\Whinset\Tools\python-bin'
            UV_TOOL_DIR='D:\Whinset\Tools\uv'; UV_TOOL_BIN_DIR='D:\Whinset\Tools\uv-bin'
            FNM_DIR='D:\Whinset\Runtime\Node'; NPM_CONFIG_CACHE='D:\Whinset\Cache\npm'; PNPM_HOME='D:\Whinset\Tools\pnpm'
        }
        foreach ($key in $expected.Keys) { Assert ($values.Contains($key) -and $values[$key] -ceq $expected[$key]) "Incorrect $key directory." }
        Assert (-not $values.Contains('UV_PYTHON_PREFERENCE')) 'Whinset must not force a preference that conflicts with uv managed flags.'
        Assert (-not $values.Contains('UV_PROJECT_ENVIRONMENT')) 'Whinset must not choose a shared project .venv.'
        Assert (-not $values.Contains('TEMP') -and -not $values.Contains('TMP') -and -not $values.Contains('XDG_RUNTIME_DIR')) 'Temporary process paths must not be persisted as user environment settings.'
    }
    Test 'Process initialization uses D temporary paths and validates fnm temporary storage' {
        $plan = New-StorageFixture -Package @('uv','fnm')
        $values = Get-WhinsetStorageEnvironment -Plan $plan
        $prior = @{}
        foreach ($key in @($values.Keys) + @('TEMP','TMP','XDG_RUNTIME_DIR','UV_PROJECT_ENVIRONMENT')) { $prior[$key] = [Environment]::GetEnvironmentVariable($key,'Process') }
        $script:validatedPaths = New-Object Collections.Generic.List[string]
        function Assert-WhinsetStoragePath { param($Path,[switch]$RequireExisting) $script:validatedPaths.Add($Path); return (Resolve-WhinsetDataRoot -DataRoot $Path) }
        function Assert-WhinsetManagedDirectory {
            param($Path,$Root,$Storage,$Role)
            if ($Storage) { $Root=$Storage.Root }
            Assert ($Path -ieq $Root -or $Path.StartsWith($Root + '\',[StringComparison]::OrdinalIgnoreCase)) 'A mocked directory escaped DataRoot.'
            [void](Assert-WhinsetStoragePath -Path $Path)
        }
        function Test-Path { param($LiteralPath,$PathType) Assert ($LiteralPath -like 'D:\Whinset*') 'Unexpected filesystem probe.'; return $true }
        function New-Item { param($ItemType,$Path,[switch]$Force) throw 'The mocked existing filesystem must not be modified.' }
        try {
            $env:UV_PROJECT_ENVIRONMENT = 'existing-project-local-setting'
            Initialize-WhinsetStorageProcess -Plan $plan
            Assert (@($script:validatedPaths | Where-Object { $_ -like '*\Cache\*' -or $_ -like '*\Runtime\*' -or $_ -like '*\Tools\*' }).Count -eq 0) 'General initialization eagerly touched an optional runtime or cache.'
            Initialize-WhinsetStorageProcess -Plan $plan -PackageKey fnm
            foreach ($key in $values.Keys) { Assert ([Environment]::GetEnvironmentVariable($key,'Process') -ceq $values[$key]) "Process setting $key was not applied." }
            Assert ($env:TEMP -ceq 'D:\Whinset\Temp' -and $env:TMP -ceq 'D:\Whinset\Temp')
            Assert ($env:XDG_RUNTIME_DIR -ceq 'D:\Whinset\Temp\fnm')
            Assert (@($script:validatedPaths | Where-Object { $_ -ceq 'D:\Whinset\Temp\fnm' }).Count -ge 2) 'fnm temporary storage was not checked before and after creation.'
            Assert ($env:UV_PROJECT_ENVIRONMENT -ceq 'existing-project-local-setting') 'Process initialization overwrote project environment policy.'
        } finally { foreach ($key in $prior.Keys) { [Environment]::SetEnvironmentVariable($key,$prior[$key],'Process') } }
    }
    Test 'Unsupported system locations remain individual package outcomes without a global plan blocker' {
        $blocked = New-StorageFixture -Package @('ChatGPT','WindowsTerminal')
        $allowed = New-StorageFixture -Package @('ChatGPT','WindowsTerminal') -AllowSystemInstall
        Assert (@($blocked.Blockers).Count -eq 0) ($blocked.Blockers -join '; ')
        Assert (@($blocked.Warnings | Where-Object { $_ -like '*ChatGPT*' -and $_ -like '*WindowsTerminal*' -and $_ -like '*skipped individually*' }).Count -eq 1)
        Assert (@($allowed.Blockers).Count -eq 0) ($allowed.Blockers -join '; ')
        Assert (@($allowed.Warnings | Where-Object { $_ -like '*Explicitly allowed*' -and $_ -like '*ChatGPT*' }).Count -eq 1)
        Assert ($allowed.Request.AllowSystemInstall -and $allowed.PlanHash -cne $blocked.PlanHash)
        foreach ($operation in @($allowed.Operations | Where-Object Kind -eq 'package')) { Assert (-not $operation.InstallLocation) 'A system-managed package was given an unverified location.' }
    }
    Test 'uv directory guard rejects every incorrect C result before python install' {
        $plan = New-StorageFixture -Package @('uv')
        $script:uvExpected = Get-WhinsetStorageEnvironment -Plan $plan
        $script:uvQueries = [ordered]@{ 'cache dir'='UV_CACHE_DIR'; 'python dir'='UV_PYTHON_INSTALL_DIR'; 'python dir --bin'='UV_PYTHON_BIN_DIR'; 'tool dir'='UV_TOOL_DIR'; 'tool dir --bin'='UV_TOOL_BIN_DIR' }
        function Initialize-WhinsetStorageProcess { param($Plan) $script:storageInitializations++ }
        function Find-WhinsetManagedExecutable { param($Plan,$PackageKey,$FileName) return 'D:\Whinset\Programs\uv\uv.exe' }
        function Assert-WhinsetStoragePath { param($Path,[switch]$RequireExisting) return (Resolve-WhinsetDataRoot -DataRoot $Path) }
        function Invoke-WhinsetExternalCommand {
            param($FilePath,$ArgumentList,$TimeoutSeconds)
            $key = $ArgumentList -join ' '
            $script:uvCalls.Add($key)
            Assert ($script:uvQueries.Contains($key)) "Download or unexpected uv command started: $key"
            $output = [string]$script:uvExpected[$script:uvQueries[$key]]
            if ($key -ceq $script:badUvQuery) { $output = 'C:\Users\fixture\AppData\uv' }
            return (New-SimulatedCommandResult -Output $output)
        }
        foreach ($bad in $script:uvQueries.Keys) {
            $script:badUvQuery = $bad
            $script:uvCalls = New-Object Collections.Generic.List[string]
            $script:storageInitializations = 0
            $result=Invoke-WhinsetManagedPythonOperation -Plan $plan
            Assert ($result.Status -eq 'Failed' -and $result.Error -like '*unexpected path*C:*Downloads were not started*') $result.Error
            Assert ($script:storageInitializations -eq 1 -and $script:uvCalls.Contains($bad)) 'The real pre-download directory guard did not run.'
            Assert (@($script:uvCalls | Where-Object { $_ -like 'python install*' }).Count -eq 0) 'A Python download began before path verification.'
        }
    }
    Test 'uv verifies all directories before download and propagates an installer timeout' {
        $plan = New-StorageFixture -Package @('uv')
        $script:uvExpected = Get-WhinsetStorageEnvironment -Plan $plan
        $script:uvQueries = [ordered]@{ 'cache dir'='UV_CACHE_DIR'; 'python dir'='UV_PYTHON_INSTALL_DIR'; 'python dir --bin'='UV_PYTHON_BIN_DIR'; 'tool dir'='UV_TOOL_DIR'; 'tool dir --bin'='UV_TOOL_BIN_DIR' }
        $script:uvCalls = New-Object Collections.Generic.List[string]
        function Initialize-WhinsetStorageProcess { param($Plan) }
        function Find-WhinsetManagedExecutable { param($Plan,$PackageKey,$FileName) return 'D:\Whinset\Programs\uv\uv.exe' }
        function Assert-WhinsetStoragePath { param($Path,[switch]$RequireExisting) Assert $RequireExisting; return (Resolve-WhinsetDataRoot -DataRoot $Path) }
        function Invoke-WhinsetExternalCommand {
            param($FilePath,$ArgumentList,$TimeoutSeconds)
            $key = $ArgumentList -join ' '
            $script:uvCalls.Add($key)
            if ($script:uvQueries.Contains($key)) { return (New-SimulatedCommandResult -Output ([string]$script:uvExpected[$script:uvQueries[$key]])) }
            if ($key -like 'python find *') { return [pscustomobject]@{Success=$false;TimedOut=$false;ExitCode=2;Output='';Error='error: No interpreter found for Python 3.15 in managed installations'} }
            Assert ($key -ceq ('python install ' + $plan.Request.PythonVersion + ' --default --no-config')) "Unexpected uv command: $key"
            Assert ($script:uvCalls.Count -eq 7) 'Download was attempted before directory checks and local interpreter discovery.'
            return (New-SimulatedCommandResult -Success $false -TimedOut $true)
        }
        $result = Invoke-WhinsetManagedPythonOperation -Plan $plan
        Assert ($result.Status -eq 'Failed' -and $result.StopAll) 'A timed-out Python installer did not stop the run.'
        Assert ($script:uvCalls.Count -eq 7)
        Assert ((@($script:uvCalls | Select-Object -First 5) -join '|') -ceq (@($script:uvQueries.Keys) -join '|'))
    }
    Test 'fnm refuses redirected runtime and shell paths before node install' {
        $plan = New-StorageFixture -Package @('fnm')
        $prior = [Environment]::GetEnvironmentVariable('FNM_DIR','Process')
        function Initialize-WhinsetStorageProcess { param($Plan) $env:FNM_DIR = 'D:\Whinset\Runtime\Node' }
        function Find-WhinsetManagedExecutable { param($Plan,$PackageKey,$FileName) return 'D:\Whinset\Programs\fnm\fnm.exe' }
        function Invoke-WhinsetExternalCommand {
            param($FilePath,$ArgumentList,$TimeoutSeconds)
            $key = $ArgumentList -join ' '
            $script:fnmCalls.Add($key)
            Assert ($key -ceq 'env --json') "Node download or unexpected fnm command started: $key"
            return (New-SimulatedCommandResult -Output ($script:fnmEnvironment | ConvertTo-Json -Compress))
        }
        try {
            foreach ($bad in @('runtime','shell','unrecognized-field')) {
                $script:fnmCalls = New-Object Collections.Generic.List[string]
                $script:fnmEnvironment = [ordered]@{ FNM_DIR='D:\Whinset\Runtime\Node'; FNM_MULTISHELL_PATH='D:\Whinset\Temp\fnm\shell-1' }
                switch ($bad) {
                    'runtime' { $script:fnmEnvironment.FNM_DIR = 'C:\fnm'; $pattern='*ignored the configured non-C*' }
                    'shell' { $script:fnmEnvironment.FNM_MULTISHELL_PATH = 'C:\fnm\shell-1'; $pattern='*system drive*' }
                    'unrecognized-field' { $script:fnmEnvironment['PATH'] = 'C:\untrusted'; $pattern='*Unexpected fnm environment field*' }
                }
                $result=Invoke-WhinsetFnmOperation -Plan $plan
                Assert ($result.Status -eq 'Failed' -and $result.Error -like $pattern) $result.Error
                Assert ($script:fnmCalls.Count -eq 1 -and $script:fnmCalls[0] -ceq 'env --json') 'A Node download began before fnm environment validation.'
            }
        } finally { [Environment]::SetEnvironmentVariable('FNM_DIR',$prior,'Process') }
    }
} finally {
    if ($EvidencePath) {
        Write-WhinsetJsonFileAtomically -Path $EvidencePath -Value ([ordered]@{
            SchemaVersion=1
            Suite='Portable storage regression; real policy, planner, trust and guards with simulated native storage and child processes'
            PowerShellVersion=$PSVersionTable.PSVersion.ToString()
            WindowsNativeAcceptance=$false
            Results=@($results.ToArray())
        })
    }
    if (Test-Path -LiteralPath $script:testRoot) { Remove-Item -LiteralPath $script:testRoot -Recurse -Force -ErrorAction SilentlyContinue }
}
$failed = @($results | Where-Object Status -eq 'FAIL').Count
Write-Output "$($results.Count - $failed) passed; $failed failed; Windows-native installation/ACL acceptance not run"
if ($failed) { exit 1 }
exit 0
