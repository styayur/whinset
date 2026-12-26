function Show-WhinsetHelp {
    param([string]$Topic = '')
    $topicKey = $Topic.ToLowerInvariant()
    if (-not $topicKey) {
        return @"
Whinset $($script:WhinsetVersion) - deterministic Windows 11 setup

Usage:
  whinset plan   [-Profile <name>] [-Package <key-or-id>] [-Exclude <key-or-id>] [-Group <group>] [-Json]
  whinset apply  [-Profile <name>] [-Package <key-or-id>] [-Exclude <key-or-id>] [-Json]
  whinset status [-RunId <id>] [-Json]
  whinset doctor [-Json]
  whinset resolve <query> [-Json]
  whinset recover [-RunId <id>] [-Retry] [-Json]
  whinset workspace [inspect|plan|validate|import|export|apply|snapshot] [-BlueprintPath <json>] [-Json]
  whinset storage [inspect|validate|save|defaults] [-SettingsPath <draft.json>] [-Json]
  whinset install-cli [-SettingsPath config/genesis.json]
  whinset genesis inspect|prepare|resume [-SettingsPath <json>] [-HandoffPath <json>] [-Json]
  whinset migration plan -DataRoot D:\OldWhinset -SettingsPath config/genesis.json [-Json]
  whinset cancel [-RunId <id>] [-StateDirectory <path>] [-Json]
  whinset contract [-Json]
  whinset version
  whinset foundation plan|apply|doctor [-Profile Foundation|WHUT|Custom] [-Package <key>] [-Json]
  whinset foundation fetch -ArtifactDirectory <path> [-Offline] [-Package <key>]
  whinset foundation repair
  whinset update check|plan|apply [-Package <key>] [-Json]

Core options:
  -Profile Custom|Minimal|Developer|AI|Engineering|Full|Foundation  Explicit profile; ordinary CLI defaults to config/genesis.json
  -Package <key-or-id>                               Exact keys/Source:Id; PowerShell array or comma-separated
  -Exclude <key-or-id>                               Exact keys to exclude; array or comma-separated
  -Group <group>                                     Select Core, Developer, AI, Engineering, Personal, Optional or Foundation
  -IncludePersonal                                   Add the Personal group
  -SkipStoreApps                                     Exclude msstore packages
  -Stage Auto|WindowsBase|Development                Limit package stages (default Auto)
  -ConfigureEnvironment                              Add user/admin environment operations
  -SettingsPath config/genesis.json                  Independent apps/data/cache/state roots; default desktop and CLI
  -DataRoot D:\Whinset                               Explicit legacy single-root layout
  -AllowSystemInstall                                Legacy only; normal SplitRoots uses native vendor locations where needed
  -PythonVersion 3.15                                Stable Python branch for uv; project pins are preserved
  -SkipCondaInit                                     Do not add conda initialization to PowerShell profiles
  -EnableWsl                                        Enable WSL prerequisites, runtime and Ubuntu
  -EnableDocker                                     Enable WSL and install Docker Desktop
  -DockerSmokeTest                                  Run docker hello-world after installation
  -Json                                              Emit one structured JSON document
  -EventsPath <path\events.jsonl>                    Also write the versioned JSONL realtime event protocol to this file
  -Help, -?                                          Show this help

Examples:
  whinset plan -SettingsPath config/genesis.json
  whinset genesis inspect -SettingsPath config/genesis.json
  whinset plan -Package Notepad3 -DataRoot D:\Whinset
  whinset plan -Package fnm,uv -DataRoot D:\Whinset -ConfigureEnvironment
  whinset apply -Profile Minimal
  whinset resolve chrome
  whinset status
  whinset doctor
  whinset recover -Retry

Topics: plan, apply, status, doctor, resolve, recover, storage, workspace, install-cli, version, foundation, update, genesis, migration, security, cancel, contract, events, exit-codes, automation.
Run 'whinset help apply', 'whinset help security', 'whinset help exit-codes' or 'whinset help automation' for details.
"@
    }
    switch ($topicKey) {
        'plan' { return "whinset plan`n`nBuilds and validates a deterministic execution plan without creating installation run state or requesting UAC; a session log is saved. WinGet inventory is read-only. Use -Offline to skip inventory." }
        'apply' { return "Optional -ExpectedReviewHash <plan.ReviewHash> requires -AcceptAgreements and a freshly matching core plan.`nwhinset apply`n`nRebuilds the plan, executes user operations in the current user context, then performs every elevated operation in one elevated worker. UAC is requested once only when elevated work remains. Exit 3010 means restart and then run 'whinset recover -Retry'." }
        'status' { return "whinset status [-RunId <id>]`n`nShows the latest or selected run, operation results, recovery state and read-only legacy SetupNewPC state." }
        'doctor' { return "whinset doctor`n`nRuns read-only environment checks for Windows 11, architecture, PowerShell, WinGet, sources, catalog, plan engine, state compatibility and restart state." }
        'resolve' { return "whinset resolve <query>`n`nShows package Keys, names, vendors, exact Source:Id identities, architecture, scope and privilege. Display names are never accepted as installation selectors." }
        'recover' { return "whinset recover [-RunId <id>] [-Retry]`n`nShows pending operations and recovery limits. -Retry uses the saved, reconstructed and hash-verified plan. If a restart is still required in the same boot, it returns 3010 instead of continuing." }
        'workspace' { return 'workspace inspect lists eligible drives. Choose -Drive F -Role Workspace with export -OutputPath draft.json, or supply -BlueprintPath to import, validate, plan or export. Directory-only apply requires -BlueprintPath, -ConfirmCreate and -ExpectedReviewHash from the current plan. snapshot [-BlueprintPath file] [-OutputPath new.json] observes installed software without running it.' }
        'storage' { return "whinset storage inspect|validate|save|defaults [-SettingsPath <draft.json>]`n`nReads, validates and saves the managed storage settings document (state-root settings.json, or WHINSET_STORAGE_CONFIG when set). validate and save take a candidate layout from -SettingsPath or an inline -Storage object, rebind volumes live, and never create, move or delete managed directories, software or user data beyond the state directory that hosts the settings file. LegacyDataRoot layouts are read-only here. A successful save invalidates previously generated plans." }
        'foundation' { return "whinset foundation plan|apply|doctor|fetch|repair`nDefault Foundation: PowerShell7, ClashVerge, Bitwarden. -Profile WHUT adds WUTNet; -Package selects individual capabilities. Shares -SettingsPath/Storage with development; explicit -DataRoot keeps legacy layout. Fetch downloads pinned assets, never runs installers. -Offline accepts local pinned WUTNet only and verifies local rescue assets. Read README.md." }
        'update' { return "whinset update check|plan|apply`nFoundation maintenance only. Default check inspects installed capabilities and reviewed pins. Apply executes the requested update; WUTNet can only move to a reviewed pin, PowerShell7 uses exact WinGet upgrade, Bitwarden/Clash retain native update. No subscription or password access." }
        'genesis' { return "whinset genesis inspect|prepare|resume`nInspect is read-only. Prepare stages pinned, hash-verified material; it never executes it. Resume validates data-only handoff in the real desktop user and returns a fresh settings request. Use Start-Whinset.cmd to select and install. WinPE currently supports inspection only. No automatic resume task is created." }
        'migration' { return "whinset migration plan -DataRoot D:\OldWhinset -SettingsPath config/genesis.json`nRead-only role mapping and historical state review. Existing software, projects, credentials and old authorization are never moved or imported automatically. Generate a fresh plan after review with the current Whinset version." }
        'security' { return "Privilege model`n`nPackage privilege and scope are explicit catalog fields. User configuration remains in the original account; elevated installers run in one validated worker. uv installation joins that batch because its actual installer can require the VC++ system runtime. The worker reconstructs an allowlisted plan from the local catalog, validates identity/storage paths and never executes arbitrary plan-provided PowerShell. Normal same-user UAC is required and never bypassed. No automatic rollback is claimed." }
        'cancel' { return "whinset cancel [-RunId <id>]`n`nRequests cooperative cancellation of the selected (default: latest) run. Whinset stops scheduling new operations. An installer that is already running is left to finish; Whinset never force-kills installer processes." }
        'version' { return "whinset version [-Json]`n`nPrints the Whinset product version (including prerelease label), numeric module version, schema version and contract versions. -Json emits a single structured JSON object with Ok=true and exit code 0." }
        'install-cli' { return "whinset install-cli [-SettingsPath config/genesis.json]`n`nInstalls the portable Whinset CLI into the Cli storage role root (current/previous atomic swap with rollback on failure) and appends current to the User PATH if missing. Copies files and edits User PATH only: it never registers services, scheduled tasks or autostart Run keys. Refuses storage volumes that fail validation." }
        'exit-codes' { return "Exit codes`n`n0 Success (verified/reused as planned); 1 OperationFailed (one or more operations failed or verification failed, see Contract.Items State InstalledUnverified vs InstallFailed); 2 InvalidInput (bad arguments, unknown command/help topic, invalid settings or storage configuration); 3 Canceled (cooperative cancellation observed at a scheduling checkpoint); 4 ElevationDenied (same-user UAC declined or elevation transport denied); 5 Unhealthy (doctor found environment blockers); 3010 RebootRequired (restart Windows, then run 'whinset recover -Retry')." }
        'automation' { return "Agent and automation contract`n`nAlways invoke whinset.ps1 with -Json and read stdout as UTF-8 JSON (never parse human progress text). Pass -EventsPath <dir>\events.jsonl to stream versioned JSONL events (leaf name must be exactly events.jsonl); Progress is Indeterminate=true when the installer exposes no percentage. Use 'whinset contract -Json' for machine-readable command list, item states and exit codes, 'whinset help exit-codes' for exit code meanings, and config/settings.schema.json (JSON Schema Draft 2020-12) for -SettingsPath files. Full guide and copy-paste examples: docs/agent-automation.md." }
        'contract' { return "whinset contract [-Json]`n`nPrints the stable interface contract: command list, exit codes, item states and the JSONL realtime event protocol names. Protocol and result schema details are in docs/interface-contract.md." }
        'events' { return "Realtime events`n`nPass -EventsPath <dir>\events.jsonl to any command to also receive the versioned JSONL event protocol (session.started, environment.checked, plan.generated, package.detected, package.started, package.progress, package.completed, package.failed, elevation.required, elevation.denied, restart.required, cancellation.requested, session.completed). Progress without a known percentage is reported as indeterminate, never as a fabricated percent. See docs/interface-contract.md." }
        default { throw "Unknown help topic: $Topic" }
    }
}
