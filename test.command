#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
python3 scripts/fix_embed.py
SIM_ID="$(python3 scripts/select_simulator.py)"
xcodebuild -project WristReader.xcodeproj -scheme WristReaderWatch \
  -configuration Debug -destination 'generic/platform=watchOS' \
  -derivedDataPath "$PWD/WatchBuild" CODE_SIGNING_ALLOWED=NO build
xcodebuild -project WristReader.xcodeproj -scheme WristReader \
  -configuration Debug -destination "platform=iOS Simulator,id=$SIM_ID" \
  -derivedDataPath "$PWD/TestBuild" CODE_SIGNING_ALLOWED=NO \
  -parallel-testing-enabled NO test
