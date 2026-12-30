#!/bin/sh
# Run from any directory with Xcode selected on macOS 13+.
set -eu
cd "$(dirname "$0")"
mkdir -p build
MACOSX_DEPLOYMENT_TARGET=13.0 xcrun --sdk macosx swiftc -parse-as-library \
    WinerDrop/Client.swift WinerDrop/Transfer.swift Tests/Checks.swift -o build/Checks
./build/Checks
xcodebuild -project WinerDrop.xcodeproj -scheme WinerDrop -configuration Debug \
    -destination 'generic/platform=iOS Simulator' -derivedDataPath build/DerivedData CODE_SIGNING_ALLOWED=NO build
