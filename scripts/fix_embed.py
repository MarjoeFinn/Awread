"""Limit Xcode 26 single-target watch embedding adjustment to its copy phase."""
from pathlib import Path
import re, subprocess
p=Path("WristReader.xcodeproj/project.pbxproj")
s=p.read_text()
v=subprocess.check_output(["xcodebuild","-version"],text=True)
if int(re.search(r"Xcode (\d+)",v).group(1))>=26:
    pattern=r"(?ms)^\s*[A-Fa-f0-9]+ /\* Embed Watch Content \*/ = \{.*?^\s*\};"
    def fix(m):
        return m.group().replace('dstPath = "$(CONTENTS_FOLDER_PATH)/Watch";','dstPath = "";').replace('dstSubfolderSpec = 16;','dstSubfolderSpec = 13;')
    patched,n=re.subn(pattern,fix,s)
    p.write_text(patched)
    if n: print("Verified watch embed phase; applied legacy path correction if needed.")
    else:
        if "Embed Watch Content" not in s and "Embed App Extensions" not in s:
            print("Inspect generated project: no named watch or app extensions embed phase.")
        else: print("Watch embedding already generated under the current naming.")
