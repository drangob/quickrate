#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."

./scripts/build-bindings.sh release

cd macos
swift build -c release --product QuickRate
binary="$(swift build -c release --show-bin-path)/QuickRate"

app=../build/QuickRate.app
rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp "$binary" "$app/Contents/MacOS/QuickRate"
cp Resources/Info.plist "$app/Contents/Info.plist"
cp Resources/AppIcon.icns "$app/Contents/Resources/AppIcon.icns"
codesign --force --sign - "$app"

echo "build/QuickRate.app"
