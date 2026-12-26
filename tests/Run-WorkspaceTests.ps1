#requires -Version 5.1
# Map test drive identities to the fixture's volume only inside this test scope.
# All physical mutations use unique descendants of the process temp directory.
$ErrorActionPreference='Stop'
Set-StrictMode -Version Latest
$root=Split-Path $PSScriptRoot -Parent
Import-Module (Join-Path $root 'src/Whinset.psd1') -Force
$tempRoot=if ($env:RUNNER_TEMP) { $env:RUNNER_TEMP } else { [IO.Path]::GetTempPath() }
$dir=Join-Path $tempRoot ('whinset-space-'+[guid]::NewGuid().ToString('N'))
[void][IO.Directory]::CreateDirectory($dir)
try {
    & (Get-Module Whinset) {
        param($Dir,$Root)
        function Check($Ok,[string]$Name) {
            if (!$Ok) { throw "Failed $Name" }
            Write-Output "PASS $Name"
        }
        function Reject([scriptblock]$Test,[string]$Name) {
            $refused=$false
            try { & $Test | Out-Null } catch { $refused=$true }
            Check $refused $Name
        }
        $settings=Read-WhinsetGenesisSettings -Path (Join-Path $Root 'config/genesis.json')
        function Resolve-WhinsetDesktopSettings { return $settings }
        Initialize-WhinsetDirectoryApi
        $physical=[IO.Path]::GetPathRoot($Dir)
        $mount=[Whinset.WorkspaceDirectories]::Volume($physical)
        $letter=if ($env:SystemDrive -eq 'Q:') {'T'} else {'Q'}
        $target=$letter+$Dir.Substring(1)
        $id='a'*64
        function Get-WhinsetWorkspaceVolume([string]$Letter) {
            if ($Letter -eq 'Z') { throw 'Offline' }
            [pscustomobject]@{Drive=$physical;Mount=$mount;Removable=($Letter -eq 'R');VolumeId=$(if ($Letter -eq 'R') {'b'*64} else {$id})}
        }
        function Row($Path,$Role='Workspace',$VolumeId=$id,$Optional=$false,$Enabled=$true) {
            [pscustomobject][ordered]@{Role=$Role;Path=$Path;VolumeId=$VolumeId;Optional=$Optional;Enabled=$Enabled}
        }
        function Document($Rows) { [pscustomobject]@{SchemaVersion=1;Directories=@($Rows)} }
        $path=Join-Path $Dir 'blueprint.json'
        $original=Join-Path $Dir 'keep.txt'
        [IO.File]::WriteAllText($original,'untouched')
        $rows=@(
            (Row "$target\work\projects"),
            (Row "$target\work\books" Library),
            (Row ('R'+$Dir.Substring(1)+'\archive') Archive ('b'*64) $true),
            (Row 'Z:\backups' Backup $id $true),
            (Row "$target\scratch" Scratch $id $false $false),
            (Row "$target\personal" Personal)
        )
        $doc=Document $rows
        Test-WhinsetBlueprint $doc
        Write-WhinsetWorkspaceJson $path $doc
        if ($PSVersionTable.PSVersion.Major -ge 7) {
            Check (Get-Content $path -Raw | Test-Json -SchemaFile (Join-Path $Root 'config/workspace.schema.json')) 'Draft schema'
            Check (Get-Content (Join-Path $Root 'config/genesis.json') -Raw | Test-Json -SchemaFile (Join-Path $Root 'config/settings.schema.json')) 'Settings schema'
        }
        Reject { Write-WhinsetWorkspaceJson $path $doc } 'Export cannot replace a file'
        $copy=Join-Path $Dir 'copy.json'
        $null=Invoke-WhinsetWorkspace export -BlueprintPath $path -OutputPath $copy
        $read=Invoke-WhinsetWorkspace import -BlueprintPath $copy
        Check ((Get-WhinsetCanonicalJson $read.Blueprint) -ceq (Get-WhinsetCanonicalJson $doc)) 'Six roles round trip'
        $plan=Invoke-WhinsetWorkspace plan -BlueprintPath $path
        Check ($plan.Ok -and $plan.Items[0].Status -eq 'Create' -and $plan.Items[3].Status -eq 'Unavailable' -and $plan.Items[4].Status -eq 'Excluded') 'Multiple volumes, optional offline and excluded paths'
        Reject { Invoke-WhinsetWorkspace apply -BlueprintPath $path -ExpectedReviewHash $plan.ReviewHash } 'No implicit confirmation'
        Reject { Invoke-WhinsetWorkspace apply -BlueprintPath $path -ConfirmCreate -ExpectedReviewHash ('f'*64) } 'Wrong review hash'
        Check (!(Test-Path -LiteralPath "$Dir\work")) 'Import and preview never initialize'
        $done=Invoke-WhinsetWorkspace apply -BlueprintPath $path -ExpectedReviewHash $plan.ReviewHash -ConfirmCreate
        Check ($done.Ok -and $done.Items[0].Status -eq 'Created' -and (Test-Path "$Dir\work\projects") -and !(Test-Path "$Dir\scratch")) 'Confirmed directory creation'
        Reject { Invoke-WhinsetWorkspace apply -BlueprintPath $path -ExpectedReviewHash $plan.ReviewHash -ConfirmCreate } 'State drift requires fresh review'
        $again=Invoke-WhinsetWorkspace validate -BlueprintPath $path
        $repeat=Invoke-WhinsetWorkspace apply -BlueprintPath $path -ExpectedReviewHash $again.ReviewHash -ConfirmCreate
        Check ($repeat.Ok -and $repeat.Items[0].Status -eq 'Exists') 'Idempotent reuse'
        foreach ($bad in @('C:\unsafe','Q:\','..\test','\\host\share','Q:\bad.','Q:\bad ','Q:\..\dir','Q:\a\b:ads','Q:\Windows\Temp','Q:\Users\name','Q:\PROGRA~1','Q:\CON.txt','Q:\COM1','Q:\abc\\def','Q:\a\*')) {
            Reject { Test-WhinsetBlueprint (Document (Row $bad)) } "Refuse $bad"
        }
        $bad=Row "$target\x"
        $bad | Add-Member Command 'inert'
        Reject { Test-WhinsetBlueprint (Document $bad) } 'Unknown field'
        Reject { Test-WhinsetBlueprint (Document @((Row "$target\x"),(Row "$target\X"))) } 'Duplicate target'
        Reject { Test-WhinsetBlueprint (Document @((Row "$target\x" Workspace $id $false $false),(Row "$target\x\child"))) } 'Excluded ancestor'
        $cases=@((Row "$target\keep.txt"),(Row "$target\keep.txt\child"),(Row 'Z:\work'),(Row "$target\other" Workspace ('f'*64)),(Row "$target\private\folder"),(Row 'R:\mandatory' Workspace ('b'*64)))
        $blocked=Get-WhinsetWorkspacePlan (Document $cases) @("$target\private")
        Check ($blocked.Blocked -and ($blocked.Items.Status -join ',') -eq 'Conflict,Conflict,Unavailable,VolumeChanged,Protected,UnsupportedMedia') 'Files, missing/changed volume, protection and removable policy'
        $junction=Join-Path $Dir 'redirect'
        $null=New-Item -ItemType Junction -Path $junction -Target "$Dir\personal"
        try {
            $redirect=Get-WhinsetWorkspacePlan (Document (Row "$target\redirect\child")) @()
            Check ($redirect.Blocked -and $redirect.Items[0].Status -eq 'Conflict') 'Junction is never followed'
        } finally { [IO.Directory]::Delete($junction) }
        $partial=Document @((Row "$target\one"),(Row "$target\two"))
        $review=Get-WhinsetWorkspacePlan $partial @()
        [IO.File]::WriteAllText("$Dir\two",'keep')
        Invoke-WhinsetDirectoryPlan $partial $review @()
        Check ($review.Items[0].Status -eq 'Created' -and $review.Items[1].Blocked -and [IO.File]::ReadAllText("$Dir\two") -eq 'keep') 'Mid-run conflict preserves earlier success and user data'
        Check ([IO.File]::ReadAllText($original) -ceq 'untouched') 'Existing file bytes unchanged'
        function Test-WhinsetPackageInstalled { return $null }
        function Get-WhinsetPackageDiscovery {
            [pscustomobject]@{Status='Installed';Version='1.2.3';Path='Q:\Tools\tool.exe';Detail='token=secret';Error='private'}
        }
        Check (!(Protect-WhinsetSnapshotPath 'Q:\private-key\file.exe')) 'Redact sensitive paths'
        $snap=Get-WhinsetWorkspaceSnapshot $settings $doc
        $text=ConvertTo-WhinsetJson $snap
        Check ($text -notmatch 'token=secret|private|ArtifactSources|UserSid' -and $snap.Software[0].Version -eq '1.2.3') 'Observation-only snapshot omits free-form evidence'
    } $dir $root
} finally {
    $temp=[IO.Path]::GetFullPath($tempRoot).TrimEnd('\')
    if ([IO.Path]::GetDirectoryName($dir) -eq $temp -and [IO.Path]::GetFileName($dir) -match '^whinset-space-[0-9a-f]{32}$') {
        foreach ($leaf in @('two','keep.txt','copy.json','blueprint.json')) {
            [IO.File]::Delete((Join-Path $dir $leaf))
        }
        foreach ($child in @('work\projects','work\books','work','archive','personal','one','')) {
            $fixture=[IO.Path]::Combine($dir,$child)
            if ([IO.Directory]::Exists($fixture)) { [IO.Directory]::Delete($fixture,$false) }
        }
    }
}
