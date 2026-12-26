$script:WhinsetVersion = '3.1.0-beta.1'
$script:WhinsetSchemaVersion = 3
$script:WhinsetStateSchemaVersion = 1
$script:WhinsetAllowedCommands = @('help','plan','apply','status','doctor','resolve','recover','storage','workspace','install-cli','version','foundation','update','genesis','migration','cancel','contract')
$script:WhinsetAllowedGroups = @('Core','Developer','AI','Engineering','Personal','Optional','Foundation')
$script:WhinsetExitCodes = [ordered]@{
    Success          = 0
    OperationFailed  = 1
    InvalidInput     = 2
    Canceled         = 3
    ElevationDenied  = 4
    Unhealthy        = 5
    RebootRequired   = 3010
}
$script:WhinsetPublicProfileNames = @('Custom','Minimal','Developer','AI','Engineering','Full','Foundation')
