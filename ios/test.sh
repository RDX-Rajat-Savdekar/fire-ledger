#!/bin/sh
# UI tests on one simulator. No clones: starting several at once overloads a laptop. Usage: ./test.sh ["iPhone 17e"]
cd "$(dirname "$0")" && xcodebuild -project Emberlog.xcodeproj -scheme Emberlog -destination "platform=iOS Simulator,name=${1:-iPhone 17e}" \
  -derivedDataPath build -parallel-testing-enabled NO test 2>&1 | grep -E "error:|Test case|TEST (SUCC|FAIL)"
