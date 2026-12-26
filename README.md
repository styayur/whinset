# Whinset

Restore your software, development tools and working folders after a fresh Windows 11 setup. Whinset checks for existing installations, keeps verified copies and prefers a non-system drive wherever installers support it.

[Download stable](https://github.com/styayur/whinset/releases/latest) · [简体中文](README.zh-CN.md) · [Website](https://styayur.github.io/whinset/)

## Start on a new PC

1. Complete Windows setup. Have Windows PowerShell 5.1, WinGet 1.8 or later, internet access and a persistent non-system NTFS volume ready. Back up important files.
2. For daily use choose stable **v2.6.0**. Extract the complete `Whinset-v2.6.0.zip` to a folder you will keep. Open `Run.bat`, press **2** to select software or **Q** to quit.
3. Review your choices before pressing Enter. Approve machine-level work through UAC with the same account. Press **3** to view logs. Check actual verification results after installation.

## Restore a selection in the GUI

These **public prereleases** are unsigned. [Real deployment acceptance is pending](https://github.com/styayur/whinset/issues/44). Compare `Get-FileHash` against `SHA256SUMS.txt`, extract separately and open `Whinset-GUI.cmd`.

| Preview | Use it for | Full archive |
| --- | --- | --- |
| [Habitation · v3.0.0-rc.1](https://github.com/styayur/whinset/releases/tag/v3.0.0-rc.1) | Software selection and deployment review | `Whinset-v3.0.0-rc.1.zip` |
| [Topology · v3.1.0-beta.1](https://github.com/styayur/whinset/releases/tag/v3.1.0-beta.1) | Includes Habitation plus directory blueprints and snapshots | `Whinset-v3.1.0-beta.1-windows.zip` |

Combine Basic, Development, AI and Engineering profiles, then adjust individual items. Save as mine or export a selection to another PC. Import changes only the checkboxes. Review automatically builds the plan. Check actions, locations and privileges, then confirm deployment. Results include failure reasons, local logs and a summary safe to copy.

<a id="软件在哪里数据在哪里"></a>

## Create folders on a non-system drive

In Topology open **Settings → Workspace**. Pick a drive and a role, add a layout, edit paths or uncheck items. Preview before confirming. Only missing directories and their parents are created. No software selection is required. Resolve conflicts or changed volume identities before retrying. Whinset never moves files, redirects Windows folders or changes partitions. [Examples and CLI](docs/workspace.md)

Software defaults to `D:\apps`, state to `D:\data\whinset` and caches to `D:\cache`. These are configurable examples. Software storage settings are separate from the directory blueprint. Optional archive media can stay offline.

<a id="风险与适用边界"></a>

## Before deployment

Third-party installers may change services, startup entries, the registry or PATH and may write to the system drive. There is no universal rollback. Whinset never automatically uninstalls software, deletes user files or forces restarts. Inspect personal paths and inventory before sharing logs or snapshots. Upgrade by extracting into a new folder and building a fresh plan. Keep the original version for recovery.

[GUI](docs/gui.md) · [CLI](docs/cli.md) · [Configuration](docs/configuration.md) · [Recovery](docs/recovery.md) · [Architecture](docs/script-boundaries.md) · [Agent automation](docs/agent-automation.md) · [Security model](docs/security-model.md) · [Validation](VALIDATION.md) · [History](CHANGELOG.md)

[MIT](LICENSE) © 2026 styayur. Third-party software retains its own licenses. No third-party installers are bundled.
