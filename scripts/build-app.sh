#!/bin/zsh
# PHASE 0 MINIMAL — hardened by workstream D.
# Usage: scripts/build-app.sh [debug|release]   → build/Diptych.app
set -euo pipefail
cd "$(dirname "$0")/.."
CONFIG="${1:-debug}"
VERSION="$(git describe --tags --always 2>/dev/null | sed 's/^v//' || true)"
[[ "$VERSION" =~ ^[0-9] ]] || VERSION="0.1.0"

swift build -c "$CONFIG"
BIN="$(swift build -c "$CONFIG" --show-bin-path)/Diptych"

APP=build/Diptych.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/Diptych"
cp -R Resources/preview "$APP/Contents/Resources/preview"
[[ -f App/AppIcon.icns ]] && cp App/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
sed "s/__VERSION__/$VERSION/g" App/Info.plist > "$APP/Contents/Info.plist"
plutil -lint -s "$APP/Contents/Info.plist"
codesign --force --sign - "$APP"
codesign --verify "$APP"
echo "Built $APP ($CONFIG, $VERSION)"
