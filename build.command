#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
python3 scripts/fix_embed.py
xcodebuild -project WristReader.xcodeproj -scheme WristReader \
  -configuration Release -destination 'generic/platform=iOS' \
  -derivedDataPath "$PWD/Build" CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO build
python3 scripts/package.py
printf '已生成未签名包 %s/WristReader-unsigned.ipa。请先签手表端，再签手机端。\n' "$PWD"
