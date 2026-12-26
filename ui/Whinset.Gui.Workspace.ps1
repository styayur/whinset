# Workspace initialization has its own preview and confirmation. Never start package apply.
$script:WorkspaceRows=@()
$script:WorkspaceHash=''
$script:WorkspaceSignature=''
$script:WorkspaceBusy=$false
$script:WorkspaceAction=''
$script:LayoutTemplate=Get-Content (Join-Path $root 'config/workspace-layout.json') -Raw -Encoding UTF8 | ConvertFrom-Json

function Get-WorkspaceDraft {
    $rows=@($script:WorkspaceRows | Select-Object Role,Path,VolumeId,Optional,Enabled)
    return ([ordered]@{SchemaVersion=1;Directories=$rows} | ConvertTo-Json -Compress -Depth 6)
}

function Update-WorkspaceTree {
    $tree=$script:Ui.WorkspaceTree
    $tree.Items.Clear()
    $nodes=@{}
    foreach ($row in $script:WorkspaceRows) {
        if (!$row.Enabled) { continue }
        $parent=$tree
        $prefix=''
        foreach ($part in $row.Path.Split('\')) {
            $prefix+=$part+'\'
            if (!$nodes.ContainsKey($prefix)) {
                $child=[Windows.Controls.TreeViewItem]::new()
                $child.Header=$part
                $child.IsExpanded=$true
                [void]$parent.Items.Add($child)
                $nodes[$prefix]=$child
            }
            $parent=$nodes[$prefix]
        }
    }
}

function Reset-WorkspaceReview {
    $script:WorkspaceHash=''
    $script:Ui.InitializeBtn.IsEnabled=$false
    foreach ($row in $script:WorkspaceRows) { $row.State='' }
    $script:Ui.WorkspaceGrid.ItemsSource=$null
    $script:Ui.WorkspaceGrid.ItemsSource=$script:WorkspaceRows
    $script:WorkspaceSignature=Get-WorkspaceDraft
    Update-WorkspaceTree
    $script:Ui.WorkspaceMessage.Text=Get-Label 'Review the draft before creating folders.' '请先预览草稿，再确认初始化。'
}

function Get-WorkspaceStateLabel([string]$State) {
    switch ($State) {
        'Create' { Get-Label 'To create' '待创建' }
        'Created' { Get-Label 'Created' '已创建' }
        'Exists' { Get-Label 'Exists' '已存在' }
        'Excluded' { Get-Label 'Excluded' '已排除' }
        'Unavailable' { Get-Label 'Unavailable' '不可用' }
        'Conflict' { Get-Label 'Conflict' '路径冲突' }
        'VolumeChanged' { Get-Label 'Disk changed' '卷身份变化' }
        'Protected' { Get-Label 'Protected' '受保护' }
        'UnsupportedMedia' { Get-Label 'Media policy' '介质不适用' }
        'AccessFailed' { Get-Label 'Access failed' '访问失败' }
        default { $State }
    }
}

function Complete-WorkspaceRequest($Result) {
    $script:WorkspaceBusy=$false
    $script:Ui.WorkspacePanel.IsEnabled=$true
    try {
        if ($Result.Outcome -eq 'timeout') { throw (Get-Label 'Timed out. Preview again to check actual state.' '操作超时，请重新预览以确认实际状态。') }
        $report=ConvertFrom-WhinsetGuiJson $Result.Output
        if (!$report -or $report.Command -ne 'workspace') { throw (Get-Label 'No workspace report' '未收到工作空间报告') }
        if ($report.Items.Count -and $script:WorkspaceSignature -ceq (Get-WorkspaceDraft)) {
            for ($i=0;$i -lt $report.Items.Count;$i++) {
                $script:WorkspaceRows[$i].State=Get-WorkspaceStateLabel $report.Items[$i].Status
            }
            $script:Ui.WorkspaceGrid.Items.Refresh()
            Update-WorkspaceTree
        }
        if (!$report.Ok) { throw $report.Error }
        switch ($report.Action) {
            'inspect' {
                $script:Ui.WorkspaceDrive.Items.Clear()
                foreach ($volume in $report.Drives) {
                    $volume | Add-Member Display ("$($volume.Drive)  $($volume.FileSystem)  $(if ($volume.Removable) { Get-Label USB 可拔除 })")
                    [void]$script:Ui.WorkspaceDrive.Items.Add($volume)
                }
                $script:Ui.WorkspaceDrive.SelectedIndex=-1
                $script:Ui.WorkspaceMessage.Text=Get-Label 'Choose a drive and role, then add a layout.' '选择磁盘和用途，再添加布局。'
                if (!$report.Drives.Count) { $script:Ui.WorkspaceMessage.Text=Get-Label 'No supported drives found.' '未找到可用磁盘。' }
            }
            'import' {
                $script:WorkspaceRows=@($report.Blueprint.Directories | Select-Object Role,Path,VolumeId,Optional,Enabled,@{Name='State';Expression={''}})
                Reset-WorkspaceReview
            }
            'plan' {
                if ($script:WorkspaceSignature -cne (Get-WorkspaceDraft)) { Reset-WorkspaceReview; return }
                $script:WorkspaceHash=$report.ReviewHash
                $count=@($report.Items | Where-Object Status -eq 'Create').Count
                $script:Ui.InitializeBtn.IsEnabled=($count -gt 0 -and !!$script:WorkspaceHash)
                $script:Ui.WorkspaceMessage.Text= (Get-Label 'Folders to create  ' '待创建目录  ') + $count
            }
            'apply' {
                $count=@($report.Items | Where-Object Status -eq 'Created').Count
                $script:Ui.WorkspaceMessage.Text=(Get-Label 'Created  ' '已创建  ') + $count
            }
            default { $script:Ui.WorkspaceMessage.Text=Get-Label 'JSON exported' '已导出 JSON' }
        }
    } catch { $script:Ui.WorkspaceMessage.Text=$_.Exception.Message }
}

function Start-WorkspaceRequest([string]$Action,[string]$File='') {
    if ($script:WorkspaceBusy) { return }
    $draft=''
    try {
        $grid=$script:Ui.WorkspaceGrid
        [void]$grid.CommitEdit()
        [void]$grid.CommitEdit()
        $json=Get-WorkspaceDraft
        $cli=@('workspace',$Action,'-Json')
        if ($Action -eq 'apply') {
            if (!$script:WorkspaceHash -or $json -cne $script:WorkspaceSignature) { Reset-WorkspaceReview; return }
            $question=Get-Label 'Create the reviewed directories and any missing parents? Existing files stay in place.' '确认创建已审阅的目录和缺少的父目录？现有文件保持原位。'
            if ([Windows.MessageBox]::Show($window,$question,'Whinset','YesNo','Question','No') -ne 'Yes') { return }
            if (!$script:WorkspaceHash -or $json -cne (Get-WorkspaceDraft)) { Reset-WorkspaceReview; return }
            $cli+=@('-ExpectedReviewHash',$script:WorkspaceHash,'-ConfirmCreate')
        }
        if ($Action -eq 'import') { $cli+=@('-BlueprintPath',$File) }
        elseif ($Action -ne 'inspect' -and ($Action -ne 'snapshot' -or $script:WorkspaceRows.Count)) {
            if (!$script:WorkspaceRows.Count) { throw (Get-Label 'Add a layout first' '请先添加布局') }
            [void][IO.Directory]::CreateDirectory($script:DraftDir)
            $draft=Join-Path $script:DraftDir ([guid]::NewGuid().ToString('N')+'.json')
            [IO.File]::WriteAllText($draft,$json,[Text.UTF8Encoding]::new($false))
            $cli+=@('-BlueprintPath',$draft)
        }
        if ($Action -in @('export','snapshot')) { $cli+=@('-OutputPath',$File) }
        $script:WorkspaceSignature=$json
        $script:WorkspaceHash=''
        $script:Ui.InitializeBtn.IsEnabled=$false
        $script:WorkspaceAction=$Action
        $op=Start-WhinsetGuiOperation -Kind workspace -CliArguments $cli -OnComplete { param($r) Complete-WorkspaceRequest $r }
        $op.DraftFile=$draft
        $script:WorkspaceBusy=$true
        $script:Ui.WorkspacePanel.IsEnabled=$false
        $script:Ui.WorkspaceMessage.Text=Get-Label 'Working…' '正在处理…'
    } catch { $script:Ui.WorkspaceMessage.Text=$_.Exception.Message }
}

$script:Ui.SettingsTabs.Add_SelectionChanged({
    if ($_.OriginalSource -eq $script:Ui.SettingsTabs -and $script:Ui.WorkspaceTab.IsSelected -and !$script:Ui.WorkspaceDrive.Items.Count) {
        Start-WorkspaceRequest inspect
    }
})
$script:Ui.DiscoverBtn.Add_Click({ Start-WorkspaceRequest inspect })
$script:Ui.AddRoleBtn.Add_Click({
    $volume=$script:Ui.WorkspaceDrive.SelectedItem
    $role=$script:Ui.WorkspaceRole.SelectedItem.Tag
    if (!$volume -or !$role) { $script:Ui.WorkspaceMessage.Text=Get-Label 'Select a drive and role.' '请先选择磁盘和用途。'; return }
    foreach ($relative in $script:LayoutTemplate.$role) {
        $path=$volume.Drive+$relative
        if (@($script:WorkspaceRows | Where-Object Path -eq $path).Count) { continue }
        $script:WorkspaceRows+=[pscustomobject]@{
            Role=$role;Path=$path;VolumeId=$volume.VolumeId;Optional=($role -in @('Archive','Library','Backup'));Enabled=$true;State=''
        }
    }
    Reset-WorkspaceReview
})
$script:Ui.RemoveRowBtn.Add_Click({
    $selected=$script:Ui.WorkspaceGrid.SelectedItem
    $script:WorkspaceRows=@($script:WorkspaceRows | Where-Object { $_ -ne $selected })
    Reset-WorkspaceReview
})
$script:Ui.PreviewBtn.Add_Click({
    [void]$script:Ui.WorkspaceGrid.CommitEdit()
    [void]$script:Ui.WorkspaceGrid.CommitEdit()
    Reset-WorkspaceReview
    Start-WorkspaceRequest plan
})
$script:Ui.InitializeBtn.Add_Click({ Start-WorkspaceRequest apply })
$script:Ui.ReadBlueprintBtn.Add_Click({
    $dialog=New-Object Microsoft.Win32.OpenFileDialog
    $dialog.Filter='JSON|*.json'
    if ($dialog.ShowDialog($window)) { Start-WorkspaceRequest import $dialog.FileName }
})
function Export-WorkspaceData([string]$Action) {
    $dialog=New-Object Microsoft.Win32.SaveFileDialog
    $dialog.Filter='JSON|*.json'
    $dialog.FileName=if ($Action -eq 'snapshot') {'snapshot.json'} else {'blueprint.json'}
    if ($dialog.ShowDialog($window)) { Start-WorkspaceRequest $Action $dialog.FileName }
}
$script:Ui.WriteBlueprintBtn.Add_Click({ Export-WorkspaceData export })
$script:Ui.SnapshotBtn.Add_Click({ Export-WorkspaceData snapshot })
$script:UiTimer.Add_Tick({
    if ($script:WorkspaceBusy -or !$script:Ui.WorkspaceTab.IsSelected -or !$script:WorkspaceSignature) { return }
    if ($script:WorkspaceSignature -cne (Get-WorkspaceDraft)) {
        $script:WorkspaceHash=''
        $script:Ui.InitializeBtn.IsEnabled=$false
        $script:Ui.WorkspaceMessage.Text=Get-Label 'Draft changed. Preview again.' '草稿已修改，请重新预览。'
        if (!$script:Ui.WorkspaceGrid.CurrentCell.IsValid -or !$script:Ui.WorkspaceGrid.IsKeyboardFocusWithin) { Reset-WorkspaceReview }
    }
})
