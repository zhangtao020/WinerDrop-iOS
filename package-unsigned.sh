#!/bin/sh
# Run on a Mac with the iOS SDK. The app is for physical devices, not the simulator.
set -eu
cd "$(dirname "$0")"
xcodebuild -project WinerDrop.xcodeproj -scheme WinerDrop -configuration Release \
    -destination 'generic/platform=iOS' -sdk iphoneos -derivedDataPath build/DerivedData \
    CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO build

app=build/DerivedData/Build/Products/Release-iphoneos/WinerDrop.app
plist="$app/Info.plist"
plutil -lint "$plist"
test "$(plutil -extract DTPlatformName raw -o - "$plist")" = iphoneos
test "$(plutil -extract CFBundleIdentifier raw -o - "$plist")" = com.winerdrop.ios
xcrun lipo "$app/WinerDrop" -verify_arch arm64
for file in WinerDrop Assets.car Interface/index.html Interface/app.css Interface/app.js Interface/mark.png; do
    test -s "$app/$file" || { echo "Missing app resource: $file" >&2; exit 1; }
done

# Use a fresh staging directory: zip must not preserve entries from a previous build.
mkdir -p build/output
stage=$(mktemp -d "$PWD/build/ipa.XXXXXXXX")
trap 'rm -rf -- "$stage"' EXIT
mkdir "$stage/Payload"
ditto --norsrc "$app" "$stage/Payload/WinerDrop.app"
(cd "$stage" && /usr/bin/zip -qry WinerDrop-unsigned.ipa Payload)
unzip -tq "$stage/WinerDrop-unsigned.ipa"
mv "$stage/WinerDrop-unsigned.ipa" build/output/
cd build/output
shasum -a 256 WinerDrop-unsigned.ipa > SHA256SUMS
shasum -a 256 -c SHA256SUMS
