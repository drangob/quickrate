#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."

ARCH="${1:-}"
if [[ -n "$ARCH" ]]; then
  case "$ARCH" in
    arm64) RUST_TARGET="aarch64-apple-darwin" ;;
    x86_64) RUST_TARGET="x86_64-apple-darwin" ;;
    *) echo "Unsupported arch: $ARCH" >&2; exit 1 ;;
  esac
  ./scripts/build-bindings.sh release "$RUST_TARGET"
else
  ./scripts/build-bindings.sh release
fi

cd macos
if [[ -n "$ARCH" ]]; then
  swift build -c release --arch "$ARCH" --product QuickRate
  binary="$(swift build -c release --arch "$ARCH" --show-bin-path)/QuickRate"
else
  swift build -c release --product QuickRate
  binary="$(swift build -c release --show-bin-path)/QuickRate"
fi

app=../build/QuickRate.app
rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp "$binary" "$app/Contents/MacOS/QuickRate"
cp Resources/Info.plist "$app/Contents/Info.plist"
cp Resources/AppIcon.icns "$app/Contents/Resources/AppIcon.icns"
codesign --force --sign - "$app"

echo "build/QuickRate.app"
