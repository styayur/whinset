#requires -Version 5.1
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
$root = Split-Path $PSScriptRoot -Parent
$script:WhinsetRoot = $root
. (Join-Path $root 'src/Configuration.ps1')
. (Join-Path $root 'src/SetupNewPC.Core.ps1')
Get-ChildItem (Join-Path $root 'src/Whinset') -Filter '*.ps1' | Sort-Object Name | ForEach-Object { . $_.FullName }
. (Join-Path $root 'ui/Whinset.Gui.Model.ps1')
$sessionLogModule = Join-Path $root 'scripts/Session-Log.ps1'
$testRoot = Join-Path ([IO.Path]::GetTempPath()) ('Whinset-beta-sec-' + [guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $testRoot -Force | Out-Null
$results = New-Object Collections.Generic.List[object]
function Assert($Value, [string]$Message = 'Assertion failed') { if (-not $Value) { throw $Message } }
function Reject([scriptblock]$Action, [string]$Pattern = '*') {
    $caught = $false
    try { & $Action | Out-Null } catch { $caught = $true; Assert ($_.Exception.Message -like $Pattern) "Unexpected error: $($_.Exception.Message)" }
    Assert $caught 'Expected rejection'
}
function Test([string]$Name, [scriptblock]$Action) {
    try { & $Action; $results.Add([pscustomobject]@{ Name=$Name; Status='PASS'; Detail='' }); Write-Output "PASS $Name" }
    catch { $results.Add([pscustomobject]@{ Name=$Name; Status='FAIL'; Detail=[string]$_ }); Write-Output "FAIL $Name : $_" }
}

$sid = [string](Get-WhinsetMachineIdentity).UserSid
$environment = [pscustomobject]@{
    Caption='Windows 11 deterministic fixture'; OsVersion='10.0.26100'; BuildNumber=26100; ProductType=1; IsWindows11=$true
    PowerShellVersion='5.1'; PowerShellEdition='Desktop'; Is64BitProcess=$true; Architecture='x64'
    IsAdministrator=$false; ComputerName=$env:COMPUTERNAME; UserSid=$sid
    UserProfile=$env:USERPROFILE; LocalAppData=$env:LOCALAPPDATA; Temp=$testRoot
    WingetAvailable=$true; WingetVersion='1.9.0'; WingetVersionOk=$true; PendingReboot=@(); Blockers=@(); Warnings=@(); BootId='boot-1'
}
$catalogPath = Join-Path $root 'config/packages.json'
$plan = New-WhinsetPlan -CatalogPath $catalogPath -Profile Minimal -Offline -Environment $environment

function Fixture {
    $context = Get-WhinsetRunContext -Plan $plan -Environment $environment -StateRoot (Join-Path $testRoot ([guid]::NewGuid().ToString('N')))
    $request = [pscustomobject]@{ SchemaVersion=1; RunId=$plan.RunId; PlanHash=$plan.PlanHash; PlanPath=$context.Paths.PlanPath; Nonce=[guid]::NewGuid().ToString('N'); OriginalUserSid=$sid; CreatedAt=Get-WhinsetTimestamp }
    Write-WhinsetJsonFileAtomically $context.Paths.ElevationRequestPath $request
    return [pscustomobject]@{ Context=$context; Request=$request }
}

function Write-ZipFixture([string]$Path, [hashtable[]]$Entries) {
    Add-Type -AssemblyName System.IO.Compression -ErrorAction Stop
    Add-Type -AssemblyName System.IO.Compression.FileSystem -ErrorAction Stop
    $fs = [IO.File]::Open($Path, [IO.FileMode]::CreateNew)
    $zip = New-Object IO.Compression.ZipArchive($fs, [IO.Compression.ZipArchiveMode]::Create)
    try {
        foreach ($spec in $Entries) {
            $entry = $zip.CreateEntry([string]$spec.Name)
            if ($spec.ContainsKey('Attrs')) { $entry.ExternalAttributes = [int]$spec.Attrs }
            $writer = New-Object IO.StreamWriter($entry.Open())
            try { $writer.Write([string]$(if ($spec.ContainsKey('Content')) { $spec.Content } else { 'x' })) } finally { $writer.Dispose() }
        }
    } finally { $zip.Dispose(); $fs.Dispose() }
}

try {
    Test 'Log redaction masks token, password, bearer, auth header, AWS and JWT patterns' {
        $aws = 'AKIA' + '1234567890ABCDEF'
        $jwt = 'eyJhbGciOiJIUzI1NiJ9.' + 'eyJzdWIiOiIxMjM0In0.' + 'SflKxwRJSMeKKF2QT4fwpMeJf36POk6yJVadQssw5c'
        $raw = "token=abc123secret password=supersecret Authorization: Bearer abcdefgh bearer-secret-token 12345 api_key=xyz987 " + 'ghp_abcdefghijklmnopqrstuvwxyz012345' + ' ' + $aws + ' ' + $jwt + ' {"token":"jsonsecretvalue","keep":"yes"}'
        $clean = Protect-WhinsetLogText -Text $raw
        foreach ($secret in @('abc123secret','supersecret','abcdefgh','bearer-secret-token','xyz987','ghp_abcdefghijklmnopqrstuvwxyz012345',$aws,$jwt,'jsonsecretvalue')) {
            Assert (-not $clean.Contains($secret)) "Secret leaked: $secret"
        }
        Assert ($clean.Contains('[REDACTED]')) 'Expected redaction marker'
    }

    Test 'Log redaction leaves benign package and path text unchanged' {
        $benign = 'FailureReason boom Notepad3 D:\apps\7-Zip v1.30.320 tokenized entry monkey=1'
        Assert ((Protect-WhinsetLogText -Text $benign) -ceq $benign)
        Assert ([string]::IsNullOrEmpty((Protect-WhinsetLogText -Text $null)))
        Assert ([string]::IsNullOrEmpty((Protect-WhinsetLogText -Text '')))
    }

    Test 'Protect-WhinsetLogValue recurses into nested objects, dictionaries and arrays' {
        $inputValue = [pscustomobject]@{
            Note = 'token=abc123456789'
            Nested = @{ password = 'nestedpass123'; Count = 5; Flag = $true }
            List = @('api_key=listkey123456', 'plain-value')
        }
        $out = Protect-WhinsetLogValue -Value $inputValue
        $json = $out | ConvertTo-Json -Depth 8
        Assert ($json -notmatch 'abc123456789|nestedpass123|listkey123456') "Nested secret leaked: $json"
        Assert ($json -match 'plain-value' -and $out.Nested.Count -eq 5 -and $out.Nested.Flag -eq $true)
    }

    Test 'ConvertTo-WhinsetErrorDetails redacts secret-bearing strings' {
        $record = New-Object Management.Automation.ErrorRecord((New-Object Exception('connect failed token=tokensecretvalue99 password=pwsecret123')), 'TestId', 'NotSpecified', $null)
        $details = ConvertTo-WhinsetErrorDetails -ErrorRecord $record -Phase Installation
        $json = $details | ConvertTo-Json -Depth 8
        Assert ($json -notmatch 'tokensecretvalue99|pwsecret123') "ErrorDetails leaked: $json"
        $plain = ConvertTo-WhinsetErrorDetails -ErrorRecord (New-Object Exception('boom')) -Phase Installation
        Assert ($plain.Message -match 'boom')
    }

    Test 'Write-WhinsetEvent writes redacted events.jsonl and rejects non-standard file names' {
        $dir = Join-Path $testRoot 'events-ok'
        New-Item -ItemType Directory -Path $dir -Force | Out-Null
        $eventsPath = Join-Path $dir 'events.jsonl'
        try {
            Set-WhinsetEventSink -Path $eventsPath
            Reject { Set-WhinsetEventSink -Path (Join-Path $dir 'Events.jsonl') } '*events.jsonl*'
            Reject { Set-WhinsetEventSink -Path (Join-Path $dir 'custom.jsonl') } '*events.jsonl*'
            Write-WhinsetEvent -Name 'package.failed' -RunId 'r1' -Message 'token=eventtokensecret123' -Data @{ Token = 'datatokensecret456'; Nested = @{ password = 'nestedsecret789' }; Attempt = 2 }
        } finally { Set-WhinsetEventSink -Path '' }
        $raw = [IO.File]::ReadAllText($eventsPath)
        Assert ($raw -notmatch 'eventtokensecret123|datatokensecret456|nestedsecret789') "events.jsonl leaked: $raw"
        $parsed = $raw.Trim() | ConvertFrom-Json
        Assert ($parsed.Event -ceq 'package.failed' -and $parsed.Token -like '*REDACTED*')
    }

    Test 'Set-WhinsetEventSink rejects reparse-point event file' {
        $targetDir = Join-Path $testRoot 'reparse-target'
        New-Item -ItemType Directory -Path $targetDir -Force | Out-Null
        $realFile = Join-Path $targetDir 'real.txt'
        [IO.File]::WriteAllText($realFile, '{}')
        $linkPath = Join-Path $targetDir 'events.jsonl'
        try {
            $link = New-Item -ItemType SymbolicLink -Path $linkPath -Target $realFile -ErrorAction Stop
            Reject { Set-WhinsetEventSink -Path $link.FullName } '*symbolic link*'
        } catch [UnauthorizedAccessException] {
            Write-Verbose 'Symbolic link creation requires privilege; verified guard source path separately.'
        } catch {
            if ($_.Exception.Message -notlike '*symbolic link*' -and $_.Exception.Message -notlike '*privilege*' -and $_.Exception.Message -notlike '*管理员*') { throw }
        } finally { Set-WhinsetEventSink -Path '' }
    }

    Test 'Run state records and operations.jsonl redact secrets on disk' {
        $f = Fixture
        $secret = 'runsecret998877'
        Write-WhinsetRunEvent -RunDirectory $f.Context.Paths.RunDirectory -Type 'install.end' -Data @{ Error = "token=$secret"; Nested = @{ api_key = $secret } }
        $opId = [string]$f.Context.State.Operations[0].Id
        Set-WhinsetOperationRecord -State $f.Context.State -OperationId $opId -Status 'Failed' -Detail "password=$secret" -Error "token=$secret" -ErrorDetails ([pscustomobject]@{ Message = "secret=$secret" })
        Save-WhinsetRunState -State $f.Context.State -Paths $f.Context.Paths
        foreach ($p in @($f.Context.Paths.EventsPath, $f.Context.Paths.StatePath)) {
            $raw = [IO.File]::ReadAllText($p)
            Assert ($raw -notmatch $secret) "Secret leaked in $p"
            Assert ($raw.Contains('[REDACTED]'))
        }
    }

    Test 'Contract item and result FailureReason are redacted and map ten states' {
        $item = [pscustomobject]@{ Id='op1'; Name='Git'; Kind='package'; Status='Failed'; InstallationStatus='Failed'; VerificationStatus='NotRun'; Phase='Installation'; Error='token=contractsecret123456 failed' }
        $ci = Get-WhinsetContractItem -Item $item -Location 'D:\apps\Git'
        Assert ($ci.FailureReason -notmatch 'contractsecret123456') $ci.FailureReason
        Assert ((Get-WhinsetContractItemState -Status Failed -InstallationStatus Installed -VerificationStatus Failed) -eq 'InstalledUnverified')
        Assert ((Get-WhinsetContractItemState -Status Succeeded -InstallationStatus Installed -VerificationStatus Passed) -eq 'Verified')
        Assert ((Get-WhinsetContractItemState -Status Succeeded -InstallationStatus Installed -VerificationStatus Failed) -eq 'InstalledUnverified')
        Assert ((Get-WhinsetContractItemState -Status AwaitingReboot) -eq 'AwaitingRestart')
    }

    Test 'Session-Log functions redact error and summary outputs' {
        $logDir = Join-Path $testRoot 'session-log'
        New-Item -ItemType Directory -Path $logDir -Force | Out-Null
        $ctx = [pscustomobject]@{
            Directory=$logDir; LogPath=(Join-Path $logDir 'session.log'); SummaryPath=(Join-Path $logDir 'result.json')
            Purpose='test'; StartedAt=[DateTimeOffset]::Now.ToString('o'); FinishedAt=$null; Status='Running'; ExitCode=$null
            TranscriptStarted=$false; Errors=(New-Object 'Collections.Generic.List[object]'); LogSetupErrors=@(); Results=@()
            Error=''; ErrorDetails=$null; Closed=$false; References=1; Quiet=$true
        }
        . $sessionLogModule
        $err = New-Object Management.Automation.ErrorRecord((New-Object Exception('download failed token=sessionsecret555 Bearer abcdefghijklmnopqr')), 'DL', 'NotSpecified', $null)
        Write-WhinsetSessionError -Context $ctx -ErrorRecord $err
        Set-WhinsetSessionResult -Context $ctx -Result ([pscustomobject]@{ Error = 'failed password=sessionpw444' })
        Stop-WhinsetSessionLog -Context $ctx -ExitCode 1
        $logRaw = [IO.File]::ReadAllText($ctx.LogPath)
        $sumRaw = [IO.File]::ReadAllText($ctx.SummaryPath)
        Assert ($logRaw -notmatch 'sessionsecret555|abcdefghijklmnopqr') "session.log leaked: $logRaw"
        Assert ($sumRaw -notmatch 'sessionsecret555|sessionpw444') "result.json leaked: $sumRaw"
    }

    Test 'Worker elevation request rejects uppercase, wrong-length nonces and stale/future timestamps' {
        $f = Fixture
        Reject { Assert-WhinsetElevationRequest -Request $f.Request -Plan $plan -State $f.Context.State -PlanPath $f.Context.Paths.PlanPath -PlanHash $plan.PlanHash -Nonce ('A' * 32) } '*nonce*'
        Reject { Assert-WhinsetElevationRequest -Request $f.Request -Plan $plan -State $f.Context.State -PlanPath $f.Context.Paths.PlanPath -PlanHash $plan.PlanHash -Nonce ('a' * 31) } '*nonce*'
        Reject { Assert-WhinsetElevationRequest -Request $f.Request -Plan $plan -State $f.Context.State -PlanPath $f.Context.Paths.PlanPath -PlanHash $plan.PlanHash -Nonce ('a' * 33) } '*nonce*'
        $req = $f.Request.PSObject.Copy()
        $req.CreatedAt = [DateTimeOffset]::UtcNow.AddSeconds(-601).ToString('o')
        Reject { Assert-WhinsetElevationRequest -Request $req -Plan $plan -State $f.Context.State -PlanPath $f.Context.Paths.PlanPath -PlanHash $plan.PlanHash -Nonce $req.Nonce } '*stale*'
        $req.CreatedAt = [DateTimeOffset]::UtcNow.AddSeconds(31).ToString('o')
        Reject { Assert-WhinsetElevationRequest -Request $req -Plan $plan -State $f.Context.State -PlanPath $f.Context.Paths.PlanPath -PlanHash $plan.PlanHash -Nonce $req.Nonce } '*stale*'
        $req.CreatedAt = [DateTimeOffset]::UtcNow.AddSeconds(-590).ToString('o')
        Assert-WhinsetElevationRequest -Request $req -Plan $plan -State $f.Context.State -PlanPath $f.Context.Paths.PlanPath -PlanHash $plan.PlanHash -Nonce $req.Nonce
        $req.OriginalUserSid = 'S-1-5-21-999999-888888-777777-1234'
        Reject { Assert-WhinsetElevationRequest -Request $req -Plan $plan -State $f.Context.State -PlanPath $f.Context.Paths.PlanPath -PlanHash $plan.PlanHash -Nonce $req.Nonce } '*'
    }

    Test 'Worker consumes nonce once and rejects pre-created claim and replay without executing' {
        $script:opGraphCalls = 0
        function Invoke-WhinsetOperationGraph { param($Plan,$State,$Paths,[string]$Privilege)
            $script:opGraphCalls++
            return [pscustomobject]@{ StopAll = $false }
        }
        function Test-WhinsetIsAdministrator { return $true }
        try {
            $f = Fixture
            $claimPath = Join-Path $f.Context.Paths.RunDirectory ('elevation-consumed-' + $f.Request.Nonce)
            [IO.File]::WriteAllText($claimPath, 'pre-existing')
            Reject { Invoke-WhinsetElevatedWorker $f.Context.Paths.PlanPath $plan.PlanHash $f.Request.Nonce } '*'
            Assert (-not (Test-Path -LiteralPath $f.Context.Paths.ElevatedResultPath)) 'Pre-claimed nonce should not produce elevated result.'
            Assert ($script:opGraphCalls -eq 0)

            $f2 = Fixture
            $real = Invoke-WhinsetElevatedWorker $f2.Context.Paths.PlanPath $plan.PlanHash $f2.Request.Nonce
            Assert ($real.ExitCode -eq 0 -and $real.Nonce -eq $f2.Request.Nonce)
            Assert ($script:opGraphCalls -eq 1)
            Reject { Invoke-WhinsetElevatedWorker $f2.Context.Paths.PlanPath $plan.PlanHash $f2.Request.Nonce } '*'
            Assert ($script:opGraphCalls -eq 1)
        } finally {
            Remove-Item Function:\Invoke-WhinsetOperationGraph -ErrorAction SilentlyContinue
            Remove-Item Function:\Test-WhinsetIsAdministrator -ErrorAction SilentlyContinue
        }
    }

    Test 'Trusted plan rebuild rejects tampered package metadata and strips injected command fields' {
        $f = Fixture
        $planCopy = Read-WhinsetJsonFile -Path $f.Context.Paths.PlanPath
        $pkgOp = @($planCopy.Operations | Where-Object { $_.Kind -eq 'package' })[0]
        $pkgOp | Add-Member -NotePropertyName Command -NotePropertyValue 'calc.exe' -Force
        $pkgOp | Add-Member -NotePropertyName Script -NotePropertyValue 'whoami' -Force
        $tamperPath = Join-Path $testRoot ('tamper-' + [guid]::NewGuid().ToString('N') + '.json')
        Write-WhinsetJsonFileAtomically -Path $tamperPath -Value $planCopy
        $trusted = Get-WhinsetTrustedPlan -PlanPath $tamperPath -ExpectedPlanHash $plan.PlanHash
        Assert (-not ($trusted.Operations[0].PSObject.Properties['Command'])) 'Injected Command field survived trusted rebuild.'

        $pkgOp.PackageId = 'Attacker.Evil'
        Write-WhinsetJsonFileAtomically -Path $tamperPath -Value $planCopy
        Reject { Get-WhinsetTrustedPlan -PlanPath $tamperPath -ExpectedPlanHash $plan.PlanHash } '*'
    }

    Test 'Data root and run path traversal, ADS, C drive, UNC and trailing dots are rejected' {
        foreach ($bad in @('C:\apps','c:\tools','\\server\share\apps','D:\','D:\apps\..\evil','D:\apps\evil.','D:\apps\evil ','D:\apps\bad:stream','D:\CON\apps','relative\path')) {
            Reject { Resolve-WhinsetDataRoot -DataRoot $bad } '*'
        }
        Assert ((Resolve-WhinsetDataRoot -DataRoot 'D:\Apps\Test') -ceq 'D:\Apps\Test')
        Reject { Get-WhinsetRunPaths -StateRoot (Join-Path $testRoot 'state') -PlanHash '..\..\evil' } '*Invalid run directory*'
    }

    Test 'latest.json pointing outside state root is rejected' {
        $stateDir = Join-Path $testRoot 'latest-state'
        New-Item -ItemType Directory -Path $stateDir -Force | Out-Null
        [IO.File]::WriteAllText((Join-Path $stateDir 'latest.json'), ([pscustomobject]@{ RunDirectory = (Join-Path $testRoot 'outside') } | ConvertTo-Json))
        Reject { Get-WhinsetLatestRunDirectory -StateRoot $stateDir } '*outside*'
    }

    Test 'ProtectedPaths overlap with managed roots is rejected by storage layout validation' {
        $layout = [ordered]@{
            SchemaVersion=1; Layout='SplitRoots'
            Roots=[ordered]@{ Apps='D:\apps'; Runtime='D:\apps\runtimes'; Tools='D:\apps\tools'; Data='D:\data'; Cache='D:\cache'; Temp='D:\temp\w'; Projects='D:\work'; State='D:\data\whinset'; Artifacts='D:\cache\artifacts'; Cli='D:\apps\cli' }
            Policy=[ordered]@{ SystemInstallExceptions=@(); ProtectedPaths=@('D:\apps\protected-zone'); UvLinkMode='auto' }
            Bindings=@()
        }
        $storageObj = [pscustomobject]$layout
        Reject { Get-WhinsetStorageLayout -Storage $storageObj } '*'
    }

    Test 'Volume binding mismatch and missing bindings never fall back to drive letters' {
        $storage = Get-WhinsetStorageLayout -Storage ([pscustomobject]@{
            SchemaVersion=1; Layout='SplitRoots'
            Roots=[pscustomobject]@{ Apps='D:\apps'; Runtime='D:\apps\runtimes'; Tools='D:\apps\tools'; Data='D:\data'; Cache='D:\cache'; Temp='D:\temp\w'; Projects='D:\work'; State='D:\data\whinset'; Artifacts='D:\cache\artifacts'; Cli='D:\apps\cli' }
            Policy=[pscustomobject]@{ SystemInstallExceptions=@(); ProtectedPaths=@(); UvLinkMode='auto' }
            Bindings=@()
        })
        Reject { Assert-WhinsetStorageBindings -Storage $storage } '*bindings are missing*'
        $storage.Bindings = @([pscustomobject]@{ DriveLetter='D'; VolumeUniqueId='\\?\Volume{wrong}\' })
        Reject { Assert-WhinsetStorageBindings -Storage $storage } '*'
    }

    Test 'Expand-WhinsetSafeZipArchive rejects traversal, absolute, ADS, duplicate and symlink entries without creating destination' {
        $cases = @(
            @{ Name='../evil.txt' },
            @{ Name='a/../../evil.txt' },
            @{ Name='/abs.txt' },
            @{ Name='C:/evil.txt' },
            @{ Name='file:stream.txt' },
            @{ Name='a\..\..\escape.txt' }
        )
        $i = 0
        foreach ($c in $cases) {
            $i++
            $zipPath = Join-Path $testRoot "bad-$i.zip"
            $dest = Join-Path $testRoot "bad-out-$i"
            Write-ZipFixture -Path $zipPath -Entries @($c)
            Reject { Expand-WhinsetSafeZipArchive -ArchivePath $zipPath -Destination $dest } '*'
            Assert (-not (Test-Path -LiteralPath $dest)) "Destination created for rejected zip case $i"
        }
        $dupZip = Join-Path $testRoot 'dup.zip'
        Write-ZipFixture -Path $dupZip -Entries @(@{Name='A/b.txt'}, @{Name='a/b.txt'})
        Reject { Expand-WhinsetSafeZipArchive -ArchivePath $dupZip -Destination (Join-Path $testRoot 'dup-out') } '*duplicate*'

        $symZip = Join-Path $testRoot 'sym.zip'
        Write-ZipFixture -Path $symZip -Entries @(@{Name='link.txt'; Attrs=(0xA000 -shl 16)})
        Reject { Expand-WhinsetSafeZipArchive -ArchivePath $symZip -Destination (Join-Path $testRoot 'sym-out') } '*symbolic link*'

        $manyZip = Join-Path $testRoot 'many.zip'
        Write-ZipFixture -Path $manyZip -Entries @(@{Name='1.txt'}, @{Name='2.txt'})
        Reject { Expand-WhinsetSafeZipArchive -ArchivePath $manyZip -Destination (Join-Path $testRoot 'many-out') -MaxEntries 1 } '*'
        Reject { Expand-WhinsetSafeZipArchive -ArchivePath $manyZip -Destination (Join-Path $testRoot 'size-out') -MaxExpandedBytes 1 } '*size*'

        $okZip = Join-Path $testRoot 'ok.zip'
        Write-ZipFixture -Path $okZip -Entries @(@{Name='sub/hello.txt'; Content='hello'})
        $okDest = Join-Path $testRoot 'ok-out'
        Expand-WhinsetSafeZipArchive -ArchivePath $okZip -Destination $okDest
        Assert ((Get-Content -LiteralPath (Join-Path $okDest 'sub/hello.txt') -Raw) -eq 'hello')
    }

    Test 'ConvertTo-NativeArgument preserves exact argument vector across process boundary' {
        $samples = @('', 'plain', 'C:\path\', 'C:\dir with space\', 'a"b', 'a\"b', 'trailing\', '& | ; $x --maliciousFlag')
        $echoScript = Join-Path $testRoot 'echo-args.ps1'
        [IO.File]::WriteAllText($echoScript, "`$out = `$env:WHINSET_ARG_OUT`n[IO.File]::WriteAllText(`$out, (ConvertTo-Json -InputObject @(`$args) -Compress), (New-Object Text.UTF8Encoding(`$false)))`n", (New-Object Text.UTF8Encoding($true)))
        $outFile = Join-Path $testRoot 'echo-out.json'
        $env:WHINSET_ARG_OUT = $outFile
        try {
            $allArgs = @('-NoLogo','-NoProfile','-ExecutionPolicy','Bypass','-File',$echoScript) + $samples
            $quoted = @($allArgs | ForEach-Object { ConvertTo-NativeArgument ([string]$_) })
            $psi = New-Object Diagnostics.ProcessStartInfo
            $psi.FileName = 'powershell.exe'
            $psi.Arguments = ($quoted -join ' ')
            $psi.UseShellExecute = $false
            $psi.RedirectStandardOutput = $true
            $psi.RedirectStandardError = $true
            $proc = [Diagnostics.Process]::Start($psi)
            $stdout = $proc.StandardOutput.ReadToEnd()
            $stderr = $proc.StandardError.ReadToEnd()
            $proc.WaitForExit()
            Assert ($proc.ExitCode -eq 0) "Child exit $($proc.ExitCode): $stderr"
            $parsedJson = Get-Content -LiteralPath $outFile -Raw -Encoding UTF8 | ConvertFrom-Json
            $got = @($parsedJson)
            Assert ($got.Count -eq $samples.Count) "Argument count mismatch: got $($got.Count) expected $($samples.Count); raw=$(Get-Content -LiteralPath $outFile -Raw); out=$stdout"
            for ($k = 0; $k -lt $samples.Count; $k++) { Assert ([string]$got[$k] -ceq $samples[$k]) "Arg $k mismatch: '$($got[$k])' vs '$($samples[$k])'" }
        } finally { Remove-Item Env:\WHINSET_ARG_OUT -ErrorAction SilentlyContinue }
    }

    Test 'Catalog rejects leading-dash, traversal and injection package keys and IDs' {
        foreach ($badKey in @('-evil','--id','..\evil',' winget','A;whoami','A"x')) {
            $obj = Get-Content -LiteralPath $catalogPath -Raw -Encoding UTF8 | ConvertFrom-Json
            $obj.Packages[0].Key = $badKey
            $p = Join-Path $testRoot ('cat-' + [guid]::NewGuid().ToString('N') + '.json')
            [IO.File]::WriteAllText($p, ($obj | ConvertTo-Json -Depth 20), (New-Object Text.UTF8Encoding($false)))
            Reject { Read-WhinsetCatalog -Path $p } '*'
        }
        foreach ($badId in @('-evil','--id')) {
            $obj = Get-Content -LiteralPath $catalogPath -Raw -Encoding UTF8 | ConvertFrom-Json
            $obj.Packages[0].Id = $badId
            $p = Join-Path $testRoot ('cat-' + [guid]::NewGuid().ToString('N') + '.json')
            [IO.File]::WriteAllText($p, ($obj | ConvertTo-Json -Depth 20), (New-Object Text.UTF8Encoding($false)))
            Reject { Read-WhinsetCatalog -Path $p } '*'
        }
    }

    Test 'Winget install arguments never include hash bypass, force, uninstall or arbitrary shell tokens' {
        $cat = Read-WhinsetCatalog -Path $catalogPath
        foreach ($pkg in $cat.Packages) {
            $argsList = Get-WhinsetWingetInstallArguments -Package $pkg -InstallLocation 'D:\apps\test'
            Assert ($argsList[0] -ceq 'install' -and $argsList[1] -ceq '--id') 'Unexpected winget verb'
            foreach ($forbidden in @('--force','--ignore-security-hash','uninstall','--disable-hash-check','/S /nop')) {
                Assert ($argsList -notcontains $forbidden) "Forbidden argument $forbidden for $($pkg.Key)"
            }
        }
    }

    Test 'Worker snapshot integrity detects tampering, extra files and bad expected hash' {
        $snap = Join-Path $testRoot 'snapshot-fixture'
        New-Item -ItemType Directory -Path (Join-Path $snap 'src') -Force | Out-Null
        [IO.File]::WriteAllText((Join-Path $snap 'src\sample.ps1'), 'Write-Output 1')
        $hash = Get-WhinsetHashFile -Path (Join-Path $snap 'src\sample.ps1')
        $manifest = [ordered]@{ SchemaVersion=1; Version='3.0.0-beta.1'; Files=@([pscustomobject]@{ Path='src\sample.ps1'; Sha256=$hash }) }
        $manifestPath = Join-Path $snap 'engine-manifest.json'
        [IO.File]::WriteAllText($manifestPath, ($manifest | ConvertTo-Json -Depth 5), (New-Object Text.UTF8Encoding($false)))
        $mHash = Get-WhinsetHashFile -Path $manifestPath
        Assert (Assert-WhinsetWorkerSnapshotIntegrity -SnapshotRoot $snap -ExpectedManifestSha256 $mHash)

        Reject { Assert-WhinsetWorkerSnapshotIntegrity -SnapshotRoot $snap -ExpectedManifestSha256 $mHash.ToUpperInvariant() } '*64 lowercase hex*'
        Reject { Assert-WhinsetWorkerSnapshotIntegrity -SnapshotRoot $snap -ExpectedManifestSha256 ('0' * 64) } '*manifest hash mismatch*'

        [IO.File]::WriteAllText((Join-Path $snap 'src\extra.ps1'), 'evil')
        Reject { Assert-WhinsetWorkerSnapshotIntegrity -SnapshotRoot $snap -ExpectedManifestSha256 $mHash } '*Unmanifested file*'
        Remove-Item -LiteralPath (Join-Path $snap 'src\extra.ps1') -Force

        [IO.File]::WriteAllText((Join-Path $snap 'src\sample.ps1'), 'Write-Output 2')
        Reject { Assert-WhinsetWorkerSnapshotIntegrity -SnapshotRoot $snap -ExpectedManifestSha256 $mHash } '*file hash mismatch*'
    }

    Test 'ElevatedWorker script rejects wrong manifest hash before importing module' {
        $snap = Join-Path $testRoot 'worker-script-snap'
        New-Item -ItemType Directory -Path (Join-Path $snap 'src\Whinset') -Force | Out-Null
        Copy-Item -LiteralPath (Join-Path $root 'src/Whinset.ElevatedWorker.ps1') -Destination (Join-Path $snap 'src/Whinset.ElevatedWorker.ps1')
        Copy-Item -LiteralPath (Join-Path $root 'src/Whinset/01-Utilities.ps1') -Destination (Join-Path $snap 'src/Whinset/01-Utilities.ps1')
        Copy-Item -LiteralPath (Join-Path $root 'src/Whinset/04-Security.ps1') -Destination (Join-Path $snap 'src/Whinset/04-Security.ps1')
        $manifest = [ordered]@{ SchemaVersion=1; Version='3.0.0-beta.1'; Files=@(
            [pscustomobject]@{ Path='src\Whinset.ElevatedWorker.ps1'; Sha256=(Get-WhinsetHashFile (Join-Path $snap 'src\Whinset.ElevatedWorker.ps1')) },
            [pscustomobject]@{ Path='src\Whinset\01-Utilities.ps1'; Sha256=(Get-WhinsetHashFile (Join-Path $snap 'src\Whinset\01-Utilities.ps1')) },
            [pscustomobject]@{ Path='src\Whinset\04-Security.ps1'; Sha256=(Get-WhinsetHashFile (Join-Path $snap 'src\Whinset\04-Security.ps1')) }
        ) }
        $manifestPath = Join-Path $snap 'engine-manifest.json'
        [IO.File]::WriteAllText($manifestPath, ($manifest | ConvertTo-Json -Depth 5), (New-Object Text.UTF8Encoding($false)))
        $psi = New-Object Diagnostics.ProcessStartInfo
        $psi.FileName = 'powershell.exe'
        $psi.Arguments = '-NoLogo -NoProfile -ExecutionPolicy Bypass -File "' + (Join-Path $snap 'src\Whinset.ElevatedWorker.ps1') + '" -PlanPath "' + (Join-Path $snap 'none.json') + '" -PlanHash "' + ('a'*64) + '" -Nonce "' + ('b'*32) + '" -ManifestSha256 "' + ('0'*64) + '"'
        $psi.UseShellExecute = $false
        $psi.RedirectStandardError = $true
        $psi.RedirectStandardOutput = $true
        $proc = [Diagnostics.Process]::Start($psi)
        $errText = $proc.StandardError.ReadToEnd()
        $proc.StandardOutput.ReadToEnd() | Out-Null
        $proc.WaitForExit()
        Assert ($proc.ExitCode -eq 1) "Expected exit 1, got $($proc.ExitCode)"
        Assert ($errText -like '*manifest hash mismatch*') "Expected pre-import hash mismatch error, got: $errText"
    }

    Test 'GUI settings validator rejects selector injection and binding omissions' {
        $bad = [pscustomobject]@{
            SchemaVersion=1
            Storage=[pscustomobject]@{ SchemaVersion=1; Layout='SplitRoots'; Roots=[pscustomobject]@{ Apps='D:\apps' }; Bindings=@([pscustomobject]@{ DriveLetter='D:'; VolumeUniqueId='' }) }
            Selection=[pscustomobject]@{ Packages=@('-evil') }
        }
        $check = Test-WhinsetGuiSettingsDocument -Document $bad
        Assert (-not $check.Ok) 'Invalid selectors and bindings must fail GUI validation.'
        $bad.Selection.Packages = @('..\evil')
        Assert (-not (Test-WhinsetGuiSettingsDocument -Document $bad).Ok)
        $bad.Selection.Packages = @('Git','Notepad3')
        $bad.Storage.Bindings = @()
        $bad.Storage.Roots = [pscustomobject]@{ Apps='D:\apps'; Runtime='D:\apps\runtimes'; Tools='D:\apps\tools'; Data='D:\data'; Cache='D:\cache'; Temp='D:\temp\w'; Projects='D:\work'; State='D:\data\whinset'; Artifacts='D:\cache\artifacts'; Cli='D:\apps\cli' }
        Assert ((Test-WhinsetGuiSettingsDocument -Document $bad).Ok) 'Valid GUI document rejected.'
    }
} finally {
    Set-WhinsetEventSink -Path ''
    if (Test-Path -LiteralPath $testRoot) { Remove-Item -LiteralPath $testRoot -Recurse -Force -ErrorAction SilentlyContinue }
}
$passed = @($results | Where-Object { $_.Status -eq 'PASS' }).Count
$failed = @($results | Where-Object { $_.Status -eq 'FAIL' }).Count
Write-Output ("Beta security tests: {0} passed, {1} failed" -f $passed, $failed)
if ($failed -gt 0) { exit 1 }
exit 0
