"""Check the release APK's manifest and compiled XML (or --source for a local preflight)."""
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import xml.etree.ElementTree as ET

ANDROID = "{http://schemas.android.com/apk/res/android}"
DOMAINS = {
    "root", "file", "database", "sharedpref", "external",
    "device_root", "device_file", "device_database", "device_sharedpref",
}


def require(condition, message):
    if not condition:
        raise SystemExit(message)


def analyzer():
    executable = shutil.which("apkanalyzer")
    if executable:
        return executable
    sdk = Path(os.environ["ANDROID_HOME"])
    tools = sorted(sdk.glob("cmdline-tools/*/bin/apkanalyzer"))
    require(tools, "Install apkanalyzer from the Android SDK command-line tools.")
    return str(tools[-1])


def check(manifest, paths, rules, references):
    app = manifest.find("application")
    require(app is not None and app.get(ANDROID + "allowBackup") == "false", "Android backup must be disabled")
    require(app.get(ANDROID + "dataExtractionRules") == references["data_extraction_rules"],
            "The manifest must reference the checked extraction rules")
    providers = [node for node in app.findall("provider")
                 if node.get(ANDROID + "name") == "androidx.core.content.FileProvider"]
    require(len(providers) == 1 and providers[0].get(ANDROID + "exported") == "false",
            "Only a private FileProvider may share the output path")
    require(any(meta.get(ANDROID + "name") == "android.support.FILE_PROVIDER_PATHS"
                and meta.get(ANDROID + "resource") == references["file_paths"]
                for meta in providers[0].findall("meta-data")), "Missing FileProvider path resource")
    require(paths.tag == "paths" and [(p.tag, p.get("path")) for p in paths] == [("cache-path", "outputs/")],
            "Only the outputs cache folder may be shared")
    for kind in ("cloud-backup", "device-transfer"):
        excluded = {item.get("domain") for item in rules.findall(kind + "/exclude") if item.get("path") == "."}
        require(DOMAINS <= excluded, f"{kind} must exclude all app data domains")


def main(arg):
    names = ("file_paths", "data_extraction_rules")
    if arg == "--source":
        root = Path(__file__).resolve().parent.parent / "crates/alm-app/gen/android/app/src/main"
        manifest = ET.parse(root / "AndroidManifest.xml").getroot()
        xml = {name: ET.parse(root / f"res/xml/{name}.xml").getroot() for name in names}
        refs = {name: "@xml/" + name for name in names}
    else:
        binary = analyzer()
        manifest = ET.fromstring(subprocess.check_output([binary, "manifest", "print", arg]))
        sdk = Path(os.environ["ANDROID_HOME"])
        tools = sorted(sdk.glob("build-tools/*/aapt2"))
        require(tools, "Install aapt2 from the Android SDK build tools.")
        table = subprocess.check_output([str(tools[-1]), "dump", "resources", arg], text=True)
        refs, xml = {}, {}
        for name in names:
            # Optimized release builds shorten the .xml paths. Resolve the table entry the
            # manifest actually names, then check that compiled resource.
            entry = re.search(rf"^ +resource (0x[0-9a-f]+) xml/{name}\s*\n +\(\) \(file\) (\S+)", table, re.M)
            require(entry is not None, f"Missing packaged XML resource {name}")
            refs[name] = "@ref/" + entry[1]
            xml[name] = ET.fromstring(subprocess.check_output(
                [binary, "resources", "xml", "--file", "/" + entry[2], arg]))
    check(manifest, xml["file_paths"], xml["data_extraction_rules"], refs)
    print(f"Android backup and output policy checked: {arg}")


if __name__ == "__main__":
    require(len(sys.argv) == 2, "Usage: android_policy.py RELEASE.apk | --source")
    main(sys.argv[1])
