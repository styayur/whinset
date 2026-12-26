# Windows 11 · 3.0.0-rc.1

2026-12-26 · Local engineering checks. Run each named suite as `<engine> -NoProfile -STA -ExecutionPolicy Bypass -File tests/Run-<name>.ps1`. Latest observed exit codes follow.

- powershell · exit 0 · BetaReliabilityTests, BetaSecurityTests, ContractTests, ExecutionRegressionTests, GenesisSecurityTests, GenesisStorageTests, GuiTests, HardeningTests, PackageRulesTests, ShellTests, Tests, WhinsetTests

- pwsh · exit 0 · BetaReliabilityTests, BetaSecurityTests, ContractTests, ExecutionRegressionTests, GenesisSecurityTests, GenesisStorageTests, GuiTests, HardeningTests, PackageRulesTests, ShellTests, Tests, WhinsetTests

PSScriptAnalyzer 1.25.0 Error findings = 0.

During development the previous five-stage and unknown-as-missing filter expectations failed. Assertions now check four stages, nested settings including recovery, and separate missing/unknown counts. Both engines passed 35 GUI checks with no skips. The first PR run exposed an additional compatibility expectation in BetaReliability. The legacy NotInstalled model remains inclusive. The GUI now uses a separately tested Missing filter, and Unknown stays distinct. Concurrent execution regression suites contended for the shared run mutex. The standalone PS7 rerun passed all 18 cases. No lock was bypassed.

Live Windows PowerShell WPF, isolated WHINSET_STORAGE_CONFIG pointing at a copy of genesis.json. Used a dispatcher harness, invoked the language switch, rendered the content at 1120×740 and 850×590 (second render at 144 dpi), added Developer to the default six, filtered by Git and restored the list with the selection intact. Review automatically produced 12 operations. Clearing all selections invalidated the plan and disabled deployment. [Window](../../../assets/gui-habitation.png). Render scaling does not certify physical multi-monitor DPI changes.

Real read-only Git plan with the executor replaced by a throwing sentinel in the test module. Matching ReviewHash reached the sentinel, a zero digest returned ReviewChanged and exit 2 before execution. No installer or settings write. Test-Json passed for genesis.json and the unchanged beta.2 template loaded as SplitRoots. Catalog cycle validation passed. Existing source IDs, latest policies, Python 3.15 and OpenJDK 21 defaults retained. No independent proof of upstream package availability.

No real deployment, UAC interaction, live configuration save, reboot, signing or disk removal. W1–W8 remain open under #44.
