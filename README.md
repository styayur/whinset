# Whinset

**Whinset — Windows Workspace Provisioning System.** Deterministic Windows 11 workspace provisioning with exact package identities and one same-user UAC orchestration. Whinset checks installed packages before installing missing ones and prefers a non-system drive for supported paths — it is not a package-manager front-end or a system optimizer.

[Download the full ZIP](https://github.com/styayur/whinset/releases/latest) · [简体中文](https://github.com/styayur/whinset/blob/main/README.zh-CN.md)

[![Latest release](https://img.shields.io/github/v/release/styayur/whinset?display_name=release&label=release)](https://github.com/styayur/whinset/releases/latest)
[![License: MIT](https://img.shields.io/badge/license-MIT-blue.svg)](LICENSE)

<a id="风险与适用边界"></a>

## Before you start

Use a Windows 11 desktop after initial setup, Windows PowerShell 5.1 and WinGet 1.8 or later. If WinGet is missing, follow the App Installer prompts. Keep a persistent non-system NTFS volume (default `D:`) and an internet connection available. Optional offline media can be disconnected.

Third-party installers can change services, startup entries, the registry and PATH. Back up important data first. There is no general rollback.

## Review and run

1. Extract the full release ZIP to a folder you will keep.
2. Double-click `Run.bat`. Press **2** to choose software or **Q** to quit.
3. Review the selection before pressing **Enter** to install it. Approve machine-level changes through Windows UAC with the same user account.
4. Press **3** to view logs. Review `session.log` and `result.json` and redact personal details before sharing them.

Whinset keeps verified installations, respects hash and signature failures and leaves restarts to you. It does not automatically uninstall software, delete user files or reset permissions across a shared directory.

<a id="软件在哪里数据在哪里"></a>

## Storage

Software normally goes under `D:\apps`, state under `D:\data\whinset` and caches under `D:\cache`. A missing or replaced bound volume stops affected operations. Windows metadata and installers with fixed paths may still write to the system drive.

### Stable vs. Beta releases

- **Stable Latest — `v2.6.0`**: the recommended release for everyday use. Download from [Latest Release](https://github.com/styayur/whinset/releases/latest) (`Whinset-v2.6.0.zip`). Use `Run.bat` or the CLI.
- **Beta Prerelease — `v3.0.0-beta.2` (Consolidation)**: a public GitHub **Prerelease**; `Latest` still points to `v2.6.0`. Download `Whinset-v3.0.0-beta.2-windows.zip` from the [tag release](https://github.com/styayur/whinset/releases/tag/v3.0.0-beta.2), verify it against `SHA256SUMS.txt` (and `beatwin.txt`), extract to a non-system folder and double-click `Whinset-GUI.cmd`. The native WPF GUI now runs every CLI verb (doctor/plan/status/cancel/recover/storage) through a non-blocking background engine with per-verb timeouts and stale-result discarding, offers a fully editable Storage page validated with the same path and live volume-identity rules as `plan`/`apply` (never a silent C: fallback; Storage-section-only atomic save with `.bak`, plans invalidated on save), a dedicated Recovery tab with confirmed same-version `recover -Retry`, and the five-stage workflow **Select → Review → Execute → Result → Recovery**. Scripts and archives are **not Authenticode-signed**, and GUI-initiated real installs, UAC prompt clicks, clean-machine end-to-end installs, saving storage settings to the daily-driver live config, physical hot-plug volume revalidation and reboot continuation are marked **NOT RUN** in the [acceptance matrix](docs/acceptance/windows-v3.0.0-beta.2.json).
- The previous prerelease `v3.0.0-beta.1` (Orchestration, asset `Whinset-v3.0.0-beta.1-windows.zip`) introduced the four-stage GUI, the 12-area reliability audit and agent automation docs; before it, `v3.0.0-alpha.1` (Manifestation, asset `Whinset-v3.0.0-alpha.1.zip`) introduced the six-tab WPF GUI. Saved beta.1/alpha.1 plans cannot be replayed under beta.2 (version gate) — re-run `plan`. `Run.bat` and the CLI remain available alongside the GUI.

- **Project status (2026-12-26)**: the 3.0 development cycle is closed. `v3.0.0-beta.2` is the **final public prerelease** of the cycle, and the project has entered low-frequency maintenance — no further Alpha/Beta/RC or short-term feature versions are planned. The 8 real-machine acceptance items still marked **NOT RUN** in the [acceptance matrix](docs/acceptance/windows-v3.0.0-beta.2.json) (real installs, UAC prompt clicks, clean-machine end-to-end, reboot continuation, hot-plug volume revalidation, signing, network-branch tests) are tracked in the long-term maintenance issue [#44](https://github.com/styayur/whinset/issues/44).

Guides: [GUI](docs/gui.md) · [Install reliability](docs/install-reliability.md) · [Agent & automation](docs/agent-automation.md)

[Configuration](docs/configuration.md) · [CLI](docs/cli.md) · [Recovery](docs/recovery.md) · [Security model](docs/security-model.md) · [Validation](VALIDATION.md) · [Changes](docs/CHANGES-light.md)

## License

[MIT](LICENSE) © 2026 styayur. Third-party software retains its own licenses. The repository does not distribute third-party installers.
