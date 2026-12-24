# Whinset

Prepare a Windows 11 desktop with WinGet. Whinset checks installed packages before installing missing ones and prefers a non-system drive for supported paths.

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

### GUI prerelease (v3.0.0-alpha.1)

A native WPF GUI is available as the public Prerelease `v3.0.0-alpha.1` (stable Latest remains `v2.6.0`). Extract `Whinset-v3.0.0-alpha.1.zip` and double-click `Whinset-GUI.cmd` to open the normal-privilege interface for environment checks, package selection (default six preselected), plan review, storage inspection, validated non-executable `settings.json` import/export and live JSONL run monitoring. `Run.bat` and the CLI remain unchanged. See [docs/gui.md](docs/gui.md).

[Configuration](docs/configuration.md) · [CLI](docs/cli.md) · [Recovery](docs/recovery.md) · [Security model](docs/security-model.md) · [Validation](VALIDATION.md) · [Changes](docs/CHANGES-light.md)

## License

[MIT](LICENSE) © 2026 styayur. Third-party software retains its own licenses. The repository does not distribute third-party installers.
