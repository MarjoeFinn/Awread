from pathlib import Path
import zipfile, sys
root=Path("Build/Build/Products/Release-iphoneos/WristReader.app")
if not root.is_dir(): raise SystemExit("Cannot locate iOS device app")
embedded=list(root.glob("Watch/*.app"))+list(root.glob("PlugIns/*.app"))
if not embedded: raise SystemExit("Watch companion missing from iOS app bundle")
print("Found embedded Watch app",embedded)
with zipfile.ZipFile("WristReader-unsigned.ipa","w",compression=zipfile.ZIP_DEFLATED) as z:
    for file in root.rglob("*"):
        if file.is_file():
            z.write(file,Path("Payload")/root.name/file.relative_to(root))
print("Packaged unsigned IPA; both nested bundles need signing as applicable.")
