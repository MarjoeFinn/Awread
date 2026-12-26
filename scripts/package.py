"""Validate companion association and executable permissions before export."""
from pathlib import Path
import os
import plistlib
import zipfile

root = Path("Build/Build/Products/Release-iphoneos/WristReader.app")
watch = root / "Watch" / "WristReaderWatch.app"
if not root.is_dir() or list(root.glob("Watch/*.app")) != [watch] or list(root.glob("PlugIns/*.app")):
    raise SystemExit("Expected exactly Watch/WristReaderWatch.app, no misplaced PlugIns/*.app")

def info(path):
    config = plistlib.loads((path / "Info.plist").read_bytes())
    executable = path / config["CFBundleExecutable"]
    if not executable.is_file() or not os.access(executable, os.X_OK):
        raise SystemExit(f"Missing or non-executable binary in {path}")
    return config

ios, companion = info(root), info(watch)
if not (companion.get("WKApplication") and
        companion.get("WKCompanionAppBundleIdentifier") == ios["CFBundleIdentifier"] and
        companion["CFBundleIdentifier"].startswith(ios["CFBundleIdentifier"] + ".") and
        all(ios[key] == companion[key] for key in ("CFBundleVersion", "CFBundleShortVersionString"))):
    raise SystemExit("Invalid Watch app relationship or build versions")
with zipfile.ZipFile("WristReader-unsigned.ipa","w",compression=zipfile.ZIP_DEFLATED) as z:
    for path in sorted(root.rglob("*")):
        if path.is_file():
            z.write(path, Path("Payload") / root.name / path.relative_to(root))
print("Exported unsigned IPA for separate nested and host signing")
