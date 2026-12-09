# Per-application location and discovery data live beside the exact package ID.
function ConvertTo-WhinsetPackageDeployment {
    param([Parameter(Mandatory)]$Value,[Parameter(Mandatory)][string]$Key)
    if ($Value -isnot [Management.Automation.PSCustomObject]) { throw "Deployment for $Key must be an object." }
    foreach ($field in @($Value.PSObject.Properties.Name)) {
        if ($field -notin @('LocationRole','Subdirectory','Executable','Discovery')) { throw "Unknown deployment field for $($Key): $field" }
    }
    foreach ($field in @('LocationRole','Subdirectory','Executable','Discovery')) {
        if (-not $Value.PSObject.Properties[$field]) { throw "Missing deployment field for $($Key): $field" }
    }
    if ($Value.LocationRole -isnot [string] -or $Value.LocationRole -notin @('Native','Apps','Tools')) { throw "Invalid installation role for $Key." }
    if ($Value.Subdirectory -isnot [string] -or ($Value.Subdirectory -and $Value.Subdirectory -notmatch '^[A-Za-z0-9][A-Za-z0-9._-]*(\\[A-Za-z0-9][A-Za-z0-9._-]*)*$')) { throw "Invalid relative installation directory for $Key." }
    if ($Value.Executable -isnot [string] -or ($Value.Executable -and $Value.Executable -notmatch '^[^<>:/\\\x00-\x1f*?]+\.exe$')) { throw "Invalid verification executable for $Key." }
    if ($Value.LocationRole -eq 'Native' -and $Value.Subdirectory) { throw "A native installer cannot declare a requested directory for $Key." }
    if ($Value.LocationRole -ne 'Native' -and (-not $Value.Subdirectory -or -not $Value.Executable)) { throw "A requested location needs its directory and executable for $Key." }
    $discovery=$null
    if ($null -ne $Value.Discovery) {
        $rule=$Value.Discovery
        if ($rule -isnot [Management.Automation.PSCustomObject]) { throw "Discovery for $Key must be an object." }
        foreach ($field in @($rule.PSObject.Properties.Name)) { if ($field -notin @('Files','Product','Registry')) { throw "Unknown discovery field for $($Key): $field" } }
        foreach ($field in @('Files','Product','Registry')) { if (-not $rule.PSObject.Properties[$field]) { throw "Missing discovery field for $($Key): $field" } }
        if ($rule.Files -isnot [array] -or $rule.Files.Count -eq 0) { throw "Discovery files are required for $Key." }
        foreach ($file in $rule.Files) { if ($file -isnot [string] -or $file -notmatch '^[^<>:/\\\x00-\x1f*?]+\.exe$') { throw "Invalid discovery filename for $Key." } }
        foreach ($field in @('Product','Registry')) {
            if ($rule.$field -isnot [string] -or -not $rule.$field -or $rule.$field.Length -gt 512) { throw "Invalid discovery pattern for $Key." }
            try { [void][regex]::new($rule.$field) } catch { throw "Invalid discovery pattern for $Key." }
        }
        $discovery=[pscustomobject]@{Files=@($rule.Files);Product=[string]$rule.Product;Registry=[string]$rule.Registry}
    }
    return [pscustomobject][ordered]@{LocationRole=$Value.LocationRole;Subdirectory=$Value.Subdirectory;Executable=$Value.Executable;Discovery=$discovery}
}

function Get-WhinsetPackageDeployment {
    param([Parameter(Mandatory)][string]$Key)
    $path=Join-Path (Get-WhinsetRepositoryRoot) 'config/packages.json'
    $hash=Get-WhinsetHashFile -Path $path
    $cache=Get-Variable -Name WhinsetDeploymentCatalog -Scope Script -ErrorAction SilentlyContinue
    if (-not $cache -or $cache.Value.Path -cne $path -or $cache.Value.Hash -cne $hash) {
        $catalog=Read-WhinsetCatalog -Path $path
        $entries=@{}
        foreach ($package in @($catalog.Packages)) { $entries[$package.Key]=$package.Deployment }
        foreach ($existing in @($catalog.ExistingApplications)) { $entries[$existing.Key]=$existing.Deployment }
        $script:WhinsetDeploymentCatalog=[pscustomobject]@{Path=$path;Hash=$hash;Entries=$entries}
    }
    if ($script:WhinsetDeploymentCatalog.Entries.ContainsKey($Key)) { return $script:WhinsetDeploymentCatalog.Entries[$Key] }
    return $null
}
