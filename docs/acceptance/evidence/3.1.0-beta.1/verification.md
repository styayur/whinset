# Windows 11 · 3.1.0-beta.1

2026-12-26 · Local engineering checks. Run each named suite as `<engine> -NoProfile -STA -ExecutionPolicy Bypass -File tests/Run-<name>.ps1`. Latest observed exit codes follow.

- powershell · exit 0 · BetaReliabilityTests, BetaSecurityTests, ContractTests, ExecutionRegressionTests, GenesisSecurityTests, GenesisStorageTests, GuiTests, HardeningTests, PackageRulesTests, ShellTests, Tests, WhinsetTests, WorkspaceTests

- pwsh · exit 0 · BetaReliabilityTests, BetaSecurityTests, ContractTests, ExecutionRegressionTests, GenesisSecurityTests, GenesisStorageTests, GuiTests, HardeningTests, PackageRulesTests, ShellTests, Tests, WhinsetTests, WorkspaceTests

PSScriptAnalyzer 1.25.0 Error findings = 0.

13 suites on each engine. Workspace 33 checks on Windows PowerShell 5.1 and 35 on PowerShell 7 including two Test-Json schema checks. GUI 35 on each, no skips. An interim PS7 read returned empty view source while editing. Both GUI suites were repeated successfully on saved sources. Catalog dependency check completed for 34 entries. The public v3.0.0-rc.1 genesis.json passed schema and runtime checks, and a Git/uv preset written by its model loaded in this version.

Workspace tests mapped simulated drive identities to unique temp fixtures. Covered six roles, absent and changed media, duplicate and reserved paths, excluded parents, conflicting files, a real directory junction, optional media, strict import, export round trip, refusal of replacement, stale consent, idempotence, partial success and snapshot allowlisting. No simulated disk test is physical hot-plug evidence.

A separate native CLI run used a genuine local non-system volume binding and a unique temp fixture. Windows PowerShell previewed seven Create operations, then confirmed apply reported seven Created. PowerShell 7 re-planned and reported seven Exists before and after confirmed apply. All target directories were present and sandbox settings SHA-256 stayed unchanged. A live read-only JSON snapshot was parsed locally. Missing evidence was left null. No private inventory or volume identity is published.

Windows PowerShell WPF dispatcher exercised Workspace discovery, no automatic drive selection, role addition, edited paths, an exclusion and background preview. First run caught the dormant stale-state timer. After starting it explicitly the changed draft disabled confirmation. The [screenshot](../../../assets/gui-topology.png) shows preview only. GUI initialization was not confirmed. The CLI fixture above supplies creation evidence. Local headless Chrome rendered both languages at 390 and 1280 pixels without horizontal overflow and loaded both images.

No real deployment, UAC interaction, live configuration save, reboot, signing or disk removal. W1–W8 remain open under #44.
