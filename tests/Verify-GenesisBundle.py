#!/usr/bin/env python3
"""Verify actual Genesis ZIP contents; these are archive checks, not Windows tests."""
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
        check(len(names) == len(set(names)), "unique exact archive paths")
        check(len(names) == len({n.casefold() for n in names}), "no Windows case-colliding archive paths")
        check(all(not PurePosixPath(n).is_absolute() and ".." not in PurePosixPath(n).parts and "\\" not in n and ":" not in n for n in names), "safe relative archive paths")
        check(all(archive.getinfo(n).date_time == (2026, 1, 1, 0, 0, 0) for n in names), "deterministic archive timestamps")
        check(not any(n.startswith((".git/", "validation-tools/", "dist/")) for n in names), "no repository internals or development runtimes")
        check(not any(n.lower().endswith((".exe", ".msi", ".dll", ".pfx", ".pem", ".key")) for n in names), "no third-party executables or obvious secret-key files")
        required = {
            "Start-Whinset.cmd", "Prepare-Whinset.cmd", "Open-DevShell.cmd", "whinset.ps1",
            "src/Whinset/03-Discovery.ps1", "src/Whinset/09-Genesis.ps1", "src/Whinset/09-Migration.ps1",
            "scripts/Start-GenesisWizard.ps1", "scripts/Prepare-Genesis.ps1", "scripts/Test-GenesisWindows.ps1", "scripts/Start-Reinstall.ps1",
            "scripts/Start-FoundationWizard.ps1", "scripts/Invoke-ManagedUv.ps1", "config/genesis.json",
            "config/reinstall.json", "config/foundation.json", "docs/GENESIS.zh-CN.md", "VALIDATION.md",
            "docs/acceptance/windows-v2.3.0.json", "docs/acceptance/genesis-2026-12-08/results.json",
        }
        check(required <= set(names), "complete current entrypoints, source, settings, history and evidence")
        ps_names = [n for n in names if n.endswith((".ps1", ".psm1", ".psd1"))]
        check(all(archive.read(n).startswith(b"\xef\xbb\xbf") for n in ps_names), "UTF-8 BOM on all PowerShell source")
        check(all(b"\r" not in archive.read(n) for n in ps_names), "normalized PowerShell LF line endings")
        cmd_names = [n for n in names if n.endswith(".cmd")]
        check(all(all(c < 128 for c in archive.read(n)) for n in cmd_names), "ASCII CMD entrypoints")
        check(all(b"\n" not in archive.read(n).replace(b"\r\n", b"") for n in cmd_names), "CMD CRLF line endings")
        data = {n: json.loads(archive.read(n).decode("utf-8-sig")) for n in names if n.endswith(".json")}
        check(bool(data), "all archived JSON documents parse")
        catalog = data["config/packages.json"]
        packages = catalog["Packages"]
        by_key = {p["Key"]: p for p in packages}
        check(catalog["CatalogVersion"] == "2.3.0" and catalog["SchemaVersion"] == 2, "catalog version with compatible catalog schema")
        check(len(packages) == len(by_key) == 34, "34 unique catalog keys")
        check(len({(p["Source"], p["Id"].casefold()) for p in packages}) == 34, "unique exact package identities")
        check({p["Key"] for p in packages if "Core" in p["Groups"]} == {"Notepad3", "SevenZip"}, "minimal selection preserved")
        check(all(not by_key[k]["Dependencies"] for k in ("ClashVerge", "Bitwarden", "PowerShell7")), "Foundation applications remain independent")
        check("WUTNet" not in by_key, "no fabricated WUTNet WinGet identity")
        check(all(set(p["Dependencies"]) <= set(by_key) for p in packages), "package dependencies resolve")
        settings = data["config/genesis.json"]
        storage = settings["Storage"]
        roots = storage["Roots"]
        check(settings["SchemaVersion"] == 1 and storage["Layout"] == "SplitRoots", "strict Genesis split-root defaults")
        expected = {
            "Apps": r"D:\apps", "Runtime": r"D:\apps\runtimes", "Tools": r"D:\apps\tools",
            "Data": r"D:\data", "Cache": r"D:\cache", "Temp": r"D:\temp\whinset",
            "Projects": r"D:\work", "State": r"D:\data\whinset",
            "Artifacts": r"D:\cache\whinset\artifacts", "Cli": r"D:\apps\whinset",
        }
        check(roots == expected, "all ten default storage roles match the reviewed D layout")
        check(storage["Bindings"] == [], "distributed template contains no fabricated volume identity")
        check(storage["Policy"]["SystemInstallExceptions"] == [], "no default system-install exceptions")
        check(storage["Policy"]["ProtectedPaths"] == [r"D:\user", r"D:\driver"], "existing user and driver folders protected")
        check(settings["Selection"]["Packages"] == ["Notepad3", "SevenZip", "Git", "GitHubCLI", "fnm", "uv"], "default six independent development packages")
        check(data["config/reinstall.json"]["Packages"] == settings["Selection"]["Packages"], "legacy default selection retained")
        check(settings["ArtifactSources"] == [{"Path": r"E:\setup\whinset", "RequiredForDailyUse": False}], "E is an optional source, never a daily dependency")
        spec = data["config/foundation.json"]
        check(spec["Version"] == "2.3.0" and len(spec["Artifacts"]) == 4, "Foundation version and four reviewed asset pins")
        check(all(a["Url"] == f'https://github.com/{a["Repository"]}/releases/download/{a["Tag"]}/{a["FileName"]}' and re.fullmatch(r"[0-9a-f]{64}", a["Sha256"]) and a["Size"] > 0 for a in spec["Artifacts"]), "fixed official asset URL, size and digest shape")
        wut = next(a for a in spec["Artifacts"] if a["Key"] == "WUTNet")
        check(wut["Sha256"] == "a40906e9f348eef5fe1fbd8ff9d1b5f3205c5118178bebfd35a02e65b7485755", "reviewed WUTNet pin retained")
        check(b"WhinsetVersion = '2.3.0'" in archive.read("src/Whinset/00-Constants.ps1") and b"ModuleVersion = '2.3.0'" in archive.read("src/Whinset.psd1"), "source/module versions agree")
        check(b"WhinsetSchemaVersion = 3" in archive.read("src/Whinset/00-Constants.ps1"), "new plan identity uses schema 3")
        check(b"Start-GenesisWizard.ps1" in archive.read("Start-Whinset.cmd"), "default launcher points at unified Genesis wizard")
        check(b"Prepare-Genesis.ps1" in archive.read("Prepare-Whinset.cmd"), "preparation launcher included and wired")
        check("beatwin.txt" not in names, "no unpublished remote bootstrap presented as working")
        suites = ("GenesisStorage", "GenesisDiscovery", "GenesisPlan", "GenesisWorkflow", "GenesisSecurity")
        check(all(f"tests/Run-{name}Tests.ps1" in names for name in suites), "all five Genesis regression suites included")
        check(all(all(name.encode() in archive.read(workflow) for name in suites) for workflow in (".github/workflows/test.yml", ".github/workflows/release.yml")), "new suites wired into Windows CI and release gates")
        matrix = data["docs/acceptance/windows-v2.3.0.json"]
        check(matrix["Release"] == "v2.3.0" and matrix["StableEligible"] is False, "candidate status retains native acceptance gate")
        check(all(row["Status"] in {"PASS", "FAIL", "NOT RUN", "BLOCKED", "NOT APPLICABLE"} for row in matrix["Checks"]), "explicit acceptance result vocabulary")
        check(all(row.get("Evidence") for row in matrix["Checks"] if row["Status"] == "PASS"), "no PASS without evidence")
        check(all(row["Status"] != "PASS" for row in matrix["Checks"] if row["Id"].startswith("G")), "unexecuted native scenarios are not claimed as passing")
        results = data["docs/acceptance/genesis-2026-12-08/results.json"]
        check(len(results["Suites"]) >= 14 and all(s["ExitCode"] == 0 for s in results["Suites"]), "complete current portable suite results with no recorded failure")
        check(results["Platform"] == "Linux" and results["NativeWindowsAcceptance"] == "NOT RUN", "portable execution is distinguished from Windows evidence")
        check(all(s["EvidencePath"] in names for s in results["Suites"]), "every suite report links to an included actual log")
        check(all(hashlib.sha256(archive.read(s["EvidencePath"])).hexdigest() == s["EvidenceSha256"] for s in results["Suites"]), "suite log hashes match the recorded execution evidence")
        check(results["Totals"] == {key: sum(s[key] for s in results["Suites"]) for key in ("Passed", "Failed", "Skipped", "NotRun")}, "test totals exactly equal their suite records")
        manifest_name = results["SourceManifest"]
        check(hashlib.sha256(archive.read(manifest_name)).hexdigest() == results["SourceManifestSha256"], "tested source manifest digest is intact")
        check(all(row["Path"] in names and hashlib.sha256(archive.read(row["Path"])).hexdigest() == row["Sha256"] for row in data[manifest_name]["Files"]), "archived source bytes match the final verification manifest")
        parser = data["docs/acceptance/genesis-2026-12-08/parser.json"]
        check(parser["Count"] == len(ps_names) and not parser["Errors"], "real PowerShell parser evidence covers every archived PowerShell file")
        check("docs/history/foundation-2.2.0/VALIDATION.md" in names, "prior candidate evidence remains historical")
    return passed


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("archive", type=Path)
    args = parser.parse_args()
    checks = verify(args.archive)
    for label in checks:
        print("PASS:", label)
    print(f"{len(checks)} archive checks passed. These do not execute PowerShell or establish native Windows acceptance.")
    print("SHA256:", hashlib.sha256(args.archive.read_bytes()).hexdigest())
