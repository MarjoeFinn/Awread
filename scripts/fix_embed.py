"""Keep the modern Watch app at the standard location in the iOS wrapper."""
from pathlib import Path
import re

project = Path("WristReader.xcodeproj/project.pbxproj")
source = project.read_text()
pattern = r"(?ms)^[ \t]*[A-Fa-f0-9]+ /\* Embed Watch Content \*/ = \{.*?^[ \t]*\};"

def fix(match):
    block = match.group()
    if "PBXCopyFilesBuildPhase" not in block or "WristReaderWatch.app" not in block:
        raise SystemExit("Unexpected Watch embed phase")
    for key, value in [("dstPath", '"$(CONTENTS_FOLDER_PATH)/Watch"'), ("dstSubfolderSpec", "16")]:
        block, n = re.subn(rf'{key} = [^;]*;', f'{key} = {value};', block)
        if n != 1:
            raise SystemExit(f"Unexpected {key} count in Watch embed phase")
    return block

result, count = re.subn(pattern, fix, source)
if count != 1:
    raise SystemExit("Expected exactly one Embed Watch Content copy phase")
if result != source:
    project.write_text(result)
print("Verified iOS wrapper Watch/ destination")
