#!/usr/bin/env python3
"""Check the current archive identity, contents and recorded portable evidence."""
from pathlib import Path, PurePosixPath
import argparse
import hashlib
import json
import re
import zipfile


def verify(path: Path) -> list[str]:
    passed: list[str] = []

    def check(value, label):
        if not value:
            raise AssertionError(label)
        passed.append(label)

    with zipfile.ZipFile(path) as archive:
        names = archive.namelist()
        check(archive.testzip() is None, "ZIP CRC integrity")
        check(len(names) == len(set(names)) == len({n.casefold() for n in names}), "unique paths including Windows case folding")
        check(all(not PurePosixPath(n).is_absolute() and '..' not in PurePosixPath(n).parts and '\\' not in n and ':' not in n for n in names), "safe relative archive paths")
        check(all(archive.getinfo(n).date_time == (2026, 1, 1, 0, 0, 0) for n in names), "fixed archive timestamps")
        check(not any(n.startswith(('.git/', 'validation-tools/', 'dist/', 'logs/')) for n in names), "no local repository internals, runtimes or user logs")
        check(not any(n.lower().endswith(('.exe', '.msi', '.dll', '.pfx', '.pem', '.key')) for n in names), "no bundled third-party executables or key files")
        check('src/Whinset/00-Constants.ps1' in names, "archive contains its release identity")
        constants = archive.read('src/Whinset/00-Constants.ps1').decode('utf-8-sig')
        version_match = re.search(r"(?m)^\$script:WhinsetVersion\s*=\s*'(\d+\.\d+\.\d+(?:-[0-9A-Za-z.-]+)?)'\s*$", constants)
        check(version_match is not None, "source declares a valid release version")
        version = version_match.group(1)
        release = f'v{version}'
        release_notes = f'docs/releases/{release}.md'
        acceptance_matrix = f'docs/acceptance/windows-{release}.json'
        evidence_root = f'docs/acceptance/reconcile-{version}'
        required = {
            'Run.bat', 'Start-Whinset.cmd', 'Prepare-Whinset.cmd', 'Open-DevShell.cmd', 'whinset.ps1',
            'scripts/Start-Whinset.ps1', 'scripts/Session-Log.ps1', 'scripts/Start-GenesisWizard.ps1',
            'scripts/Prepare-Genesis.ps1', 'scripts/Open-DevShell.ps1', 'scripts/Invoke-ManagedUv.ps1',
            'scripts/Test-GenesisWindows.ps1', 'src/Whinset.psd1', 'config/genesis.json',
            'tests/Run-LightLauncherTests.ps1', 'tests/Run-LightExecutionTests.ps1',
            'tests/Run-ReconcileTests.ps1', 'tests/Run-ReconcileRuntimeTests.ps1',
            'docs/CHANGES-light.md', release_notes, 'README.md', 'VALIDATION.md',
            acceptance_matrix, f'{evidence_root}/results.json',
        }
        check(required <= set(names), "complete current startup chain, source, tests, guides and evidence")
        check(not any(n.startswith('docs/history/') for n in names) and not any(n.startswith('docs/releases/') and n != release_notes for n in names), "one current guide set; historical release material stays in the repository")
        ps_names = [n for n in names if n.endswith(('.ps1', '.psm1', '.psd1'))]
        check(all(archive.read(n).startswith(b'\xef\xbb\xbf') for n in ps_names), "PowerShell UTF-8 BOM for Windows PowerShell 5.1")
        check(all(b'\r' not in archive.read(n) for n in ps_names), "normalized PowerShell LF")
        cmd_names = [n for n in names if n.endswith(('.cmd', '.bat'))]
        check(all(archive.read(n).isascii() and b'\n' not in archive.read(n).replace(b'\r\n', b'') for n in cmd_names), "ASCII BAT/CMD with CRLF")
        data = {n: json.loads(archive.read(n).decode('utf-8-sig')) for n in names if n.endswith('.json')}
        check(bool(data), "all archived JSON documents parse")
        catalog = data['config/packages.json']
        packages = catalog['Packages']
        by_key = {p['Key']: p for p in packages}
        check(catalog['CatalogVersion'] == version and catalog['SchemaVersion'] == 2, "current catalog version with unchanged schema")
        check(len(packages) == len(by_key) == len({(p['Source'], p['Id'].casefold()) for p in packages}) == 34, "34 distinct exact package identities")
        check(all(set(p['Dependencies']) <= set(by_key) for p in packages), "catalog dependencies resolve")
        check({p['Key'] for p in packages if 'Core' in p['Groups']} == {'Notepad3', 'SevenZip'}, "explicit Minimal profile retained")
        check(all(not by_key[k]['Dependencies'] for k in ('ClashVerge', 'Bitwarden', 'PowerShell7')) and 'WUTNet' not in by_key, "Foundation choices remain independent")
        settings = data['config/genesis.json']
        storage = settings['Storage']
        check(settings['SchemaVersion'] == 1 and storage['Layout'] == 'SplitRoots', "compatible split-root settings")
        check(storage['Roots'] == {
            'Apps': r'D:\apps', 'Runtime': r'D:\apps\runtimes', 'Tools': r'D:\apps\tools',
            'Data': r'D:\data', 'Cache': r'D:\cache', 'Temp': r'D:\temp\whinset',
            'Projects': r'D:\work', 'State': r'D:\data\whinset',
            'Artifacts': r'D:\cache\whinset\artifacts', 'Cli': r'D:\apps\whinset',
        }, "all ten default D roles preserved")
        check(storage['Bindings'] == [] and storage['Policy']['SystemInstallExceptions'] == [], "no fabricated volume identities or default C-location exceptions")
        check(storage['Policy']['ProtectedPaths'] == [r'D:\user', r'D:\driver'], "existing user and driver folders protected")
        check(settings['Selection']['Packages'] == ['Notepad3', 'SevenZip', 'Git', 'GitHubCLI', 'fnm', 'uv'], "default six packages preserved")
        check(settings['ArtifactSources'] == [{'Path': r'E:\setup\whinset', 'RequiredForDailyUse': False}], "E remains optional")
        spec = data['config/foundation.json']
        check(spec['Version'] == version and len(spec['Artifacts']) == 4, "Foundation version and four fixed materials")
        check(all(a['Url'] == f"https://github.com/{a['Repository']}/releases/download/{a['Tag']}/{a['FileName']}" and re.fullmatch(r'[0-9a-f]{64}', a['Sha256']) and a['Size'] > 0 for a in spec['Artifacts']), "fixed material URL, size and SHA-256 records")
        check(f"ModuleVersion = '{version}'".encode() in archive.read('src/Whinset.psd1'), "source and module versions agree")
        check(b'WhinsetSchemaVersion = 3' in archive.read('src/Whinset/00-Constants.ps1'), "plan schema remains 3")
        check(b'scripts\\Start-Whinset.ps1' in archive.read('Run.bat') and b'Run.bat' in archive.read('Start-Whinset.cmd'), "BAT starts early logging; legacy CMD delegates")
        check('beatwin.txt' not in names, "no unpublished remote bootstrap")
        suites = ('GenesisStorage', 'GenesisDiscovery', 'GenesisPlan', 'GenesisWorkflow', 'GenesisSecurity', 'LightLauncher', 'LightExecution', 'Reconcile', 'ReconcileRuntime', 'RuntimeLink', 'FreshSetup', 'Setup', 'PackageRules')
        check(all(f'tests/Run-{s}Tests.ps1' in names for s in suites), "current regression suites included")
        check(all(all(s.encode() in archive.read(w) for s in suites) for w in ('.github/workflows/test.yml', '.github/workflows/release.yml')), "current suites wired into Windows CI")
        matrix = data[acceptance_matrix]
        check(matrix['Release'] == release and matrix['StableEligible'] is False, "native acceptance remains explicitly recorded")
        check(all(row['Status'] in {'PASS', 'FAIL', 'NOT RUN', 'BLOCKED', 'NOT APPLICABLE'} for row in matrix['Checks']) and all(row.get('Evidence') for row in matrix['Checks'] if row['Status'] == 'PASS'), "acceptance labels and evidence references are explicit")
        check(all(row['Status'] == 'NOT RUN' for row in matrix['Checks'] if row['Id'].startswith('W')), "native Windows cases have no invented PASS")
        results = data[f'{evidence_root}/results.json']
        # ShellTests needs native Windows shells and has separate acceptance.
        # Every other shipped Run-*Tests suite must have one portable record.
        expected_suites = {PurePosixPath(n).name for n in names if re.fullmatch(r'tests/Run-.*Tests\.ps1', n) and n != 'tests/Run-ShellTests.ps1'}
        recorded_suites = [s['Suite'] for s in results['Suites']]
        check(bool(expected_suites) and set(recorded_suites) == expected_suites and len(recorded_suites) == len(expected_suites), "portable evidence covers every current suite exactly once")
        check(results['Release'] == release and all(s['ExitCode'] == 0 for s in results['Suites']), f"all {len(expected_suites)} current portable suite processes succeeded")
        check(results['Platform'] == 'Linux' and results['NativeWindowsAcceptance'] == 'NOT RUN', "portable and native validation kept distinct")
        check(all(s['EvidencePath'] in names and hashlib.sha256(archive.read(s['EvidencePath'])).hexdigest() == s['EvidenceSha256'] for s in results['Suites']), "all actual suite logs included with matching hashes")
        check(results['Totals'] == {k: sum(s[k] for s in results['Suites']) for k in ('Passed', 'Failed', 'Skipped', 'NotRun')} and results['Totals']['Failed'] == 0, "test totals match suite records")
        manifest_name = results['SourceManifest']
        check(hashlib.sha256(archive.read(manifest_name)).hexdigest() == results['SourceManifestSha256'], "source manifest digest matches")
        manifest = data[manifest_name]['Files']
        check(all(row['Path'] in names and hashlib.sha256(archive.read(row['Path'])).hexdigest() == row['Sha256'] for row in manifest), "archive source bytes match the tested source manifest")
        check(set(ps_names) <= {row['Path'] for row in manifest}, "manifest covers every archived PowerShell file")
        parser = data[f'{evidence_root}/parser.json']
        check(parser['Count'] == len(ps_names) and set(parser['Files']) == set(ps_names) and not parser['Errors'], "real PowerShell parser evidence covers the archived scripts")
    return passed


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('archive', type=Path)
    args = parser.parse_args()
    checks = verify(args.archive)
    for label in checks:
        print('PASS:', label)
    print(f'{len(checks)} archive checks passed; these are not native Windows execution tests.')
    print('SHA256:', hashlib.sha256(args.archive.read_bytes()).hexdigest())
