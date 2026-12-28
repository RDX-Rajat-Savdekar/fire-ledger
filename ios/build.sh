#!/bin/sh
# Build for the simulator and show only errors and warnings. Usage: ./build.sh [Debug|Release]
cd "$(dirname "$0")" && xcodebuild -project Emberlog.xcodeproj -scheme Emberlog -configuration "${1:-Debug}" \
  -destination 'generic/platform=iOS Simulator' -derivedDataPath build ARCHS=arm64 -quiet build 2>&1 | grep -E "error:|warning:" | sort -u
