#!/usr/bin/env python3
"""Static distribution checks only; does not parse or run PowerShell."""
from pathlib import Path, PurePosixPath
import argparse, hashlib, json, re, zipfile


def verify(path: Path, baseline: Path | None) -> list[str]:
    checks = []
    def check(condition, name):
        if not condition:
            raise AssertionError(name)
        checks.append(name)
    with zipfile.ZipFile(path) as z:
        names = z.namelist()
        check(z.testzip() is None, 'ZIP CRC integrity')
        check(len(names) == len(set(names)), 'unique ZIP paths')
        check(all(not PurePosixPath(n).is_absolute() and '..' not in PurePosixPath(n).parts and '\\' not in n for n in names), 'safe relative archive paths')
        check(all(z.getinfo(n).date_time == (2026,1,1,0,0,0) for n in names), 'fixed archive timestamps')
        required = {'Start-Whinset.cmd','whinset.ps1','scripts/Start-FoundationWizard.ps1','scripts/Start-Reinstall.ps1','src/Whinset/08-Foundation.ps1','config/foundation.json','config/packages.json','docs/FOUNDATION.zh-CN.md','tests/Run-FoundationTests.ps1','VALIDATION.md','START-HERE.zh-CN.txt'}
        check(required <= set(names), 'required Foundation files')
        check(all(z.read(n).startswith(b'\xef\xbb\xbf') for n in names if n.endswith(('.ps1','.psd1','.psm1'))), 'UTF-8 BOM on every PowerShell source')
        check(all(all(b < 128 for b in z.read(n)) and b'\n' not in z.read(n).replace(b'\r\n',b'') for n in names if n.endswith('.cmd')), 'ASCII/CRLF CMD files')
        check(all(not n.lower().endswith(('.exe','.msi','.appx','.dll','.pfx','.pem','.key')) for n in names), 'no bundled binary installers or obvious key files')
        data={n:json.loads(z.read(n).decode('utf-8-sig')) for n in names if n.endswith('.json')}
        check(bool(data), 'all JSON documents parse')
        catalog=data['config/packages.json']; packages=catalog['Packages']; by={p['Key']:p for p in packages}
        check(len(packages)==len(by)==34 and len({(p['Source'],p['Id'].lower()) for p in packages})==34, '34 unique catalog packages and source IDs')
        check(catalog['CatalogVersion']=='2.2.0' and len(catalog['Profiles'])==7, 'catalog and profile versions')
        check({p['Key'] for p in packages if 'Foundation' in p['Groups']}=={'Bitwarden','ClashVerge','PowerShell7'}, 'generic Foundation group')
        check(by['Bitwarden']['Id']=='Bitwarden.Bitwarden' and all(not by[k]['Dependencies'] for k in ('Bitwarden','ClashVerge','PowerShell7')), 'exact Bitwarden identity and independent L0 applications')
        check('WUTNet' not in by and 'Trucli' not in by, 'no pseudo WinGet WUTNet or Trucli dependency')
        check(all(set(p['Groups']) <= set(catalog['Groups']) and p['Category'] in catalog['Groups'] and set(p['Dependencies']) <= set(by) for p in packages), 'catalog references are closed')
        check({p['Key'] for p in packages if 'Core' in p['Groups']}=={'Notepad3','SevenZip'}, 'Minimal remains Notepad3 and SevenZip')
        check(data['config/reinstall.json']['Packages']==['Notepad3','SevenZip','Git','GitHubCLI','fnm','uv'], 'original development defaults')
        spec=data['config/foundation.json']; artifacts=spec['Artifacts']; check(spec['Version']=='2.2.0' and len(artifacts)==4, 'Foundation manifest version and four pins')
        check(all(a['Url']==f"https://github.com/{a['Repository']}/releases/download/{a['Tag']}/{a['FileName']}" and re.fullmatch(r'[0-9a-f]{64}',a['Sha256']) and a['Size']>0 for a in artifacts), 'pinned HTTPS artifact URL/size/SHA-256 shape')
        wut=next(a for a in artifacts if a['Key']=='WUTNet')
        check(wut['Sha256']=='a40906e9f348eef5fe1fbd8ff9d1b5f3205c5118178bebfd35a02e65b7485755' and wut['Previous'][0]['Sha256']=='37bc65afcc31608038b238a435dea70f253f478ec2cc9e220341d762de4adb78', 'reviewed WUTNet 1.5.0/1.4.0 digests')
        check(b'Start-FoundationWizard.ps1' in z.read('Start-Whinset.cmd') and b'Start-Reinstall.ps1' in z.read('scripts/Start-FoundationWizard.ps1'), 'new launcher and original wizard entry')
        check(b'ArtifactDirectory' in z.read('whinset.ps1') and b'Invoke-WhinsetFoundation' in z.read('src/Whinset/10-Cli.ps1'), 'Foundation CLI wiring')
        check(all(b'Run-FoundationTests.ps1' in z.read(n) for n in ('.github/workflows/test.yml','.github/workflows/release.yml')), 'Foundation tests wired in CI and release gates')
        check(b'2.2.0' in z.read('src/Whinset/00-Constants.ps1') and b"ModuleVersion = '2.2.0'" in z.read('src/Whinset.psd1'), 'module and source version match')
        check('beatwin.txt' not in names, 'no false remote release bootstrap')
        if baseline:
            with zipfile.ZipFile(baseline) as base:
                check(set(base.namelist()) <= set(names), 'all baseline entries preserved')
                unchanged=['config/reinstall.json','scripts/Start-Reinstall.ps1','scripts/Invoke-ManagedUv.ps1','scripts/Open-DevShell.ps1','src/Whinset/03-Storage.ps1','src/Whinset/04-Security.ps1','src/Whinset/06-Runner.ps1','src/Whinset/06-Runtimes.ps1','src/Whinset/07-Apply.ps1','tests/Run-UvGuardTests.ps1','tests/Run-StorageRegressionTests.ps1','tests/Run-ExecutionRegressionTests.ps1']
                for n in unchanged:
                    check(base.read(n)==z.read(n), 'byte-identical baseline: '+n)
                check(base.read('VALIDATION.md')==z.read('docs/acceptance/reinstall-2026-12-07/VALIDATION-reinstall.1.md'), 'historical baseline validation preserved')
    return checks

if __name__=='__main__':
    ap=argparse.ArgumentParser(description=__doc__)
    ap.add_argument('archive',type=Path)
    ap.add_argument('--baseline',type=Path)
    a=ap.parse_args()
    checks=verify(a.archive,a.baseline)
    for name in checks: print('PASS:',name)
    print(f'{len(checks)} static archive checks passed. PowerShell execution and Windows acceptance NOT RUN.')
    print('SHA256:',hashlib.sha256(a.archive.read_bytes()).hexdigest())
