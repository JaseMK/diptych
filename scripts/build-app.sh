#!/bin/zsh
# Build Diptych and assemble a signed app bundle.
# Usage: scripts/build-app.sh [debug|release]   → build/Diptych.app
set -euo pipefail
cd "$(dirname "$0")/.."

CONFIG="${1:-debug}"
case "$CONFIG" in
  debug|release) ;;
  *) echo "usage: $0 [debug|release]" >&2; exit 2 ;;
esac

die() { echo "build-app: $*" >&2; exit 1; }

# Version: git tag/describe if available, else 0.1.0. Bundle versions must start with a digit.
VERSION="$(git describe --tags --always 2>/dev/null | sed 's/^v//' || true)"
VERSION="${VERSION%%-g*}"   # drop the "-N-gSHA" suffix; keep it plain for CFBundleVersion
[[ "$VERSION" =~ '^[0-9]+(\.[0-9]+)*$' ]] || VERSION="0.1.0"

[[ -f App/Info.plist ]] || die "App/Info.plist is missing"
[[ -d Resources/preview ]] || die "Resources/preview is missing"
[[ -f Resources/preview/index.html ]] || die "Resources/preview/index.html is missing"

echo "==> swift build -c $CONFIG"
swift build -c "$CONFIG"
BIN="$(swift build -c "$CONFIG" --show-bin-path)/Diptych"
[[ -x "$BIN" ]] || die "built executable not found at $BIN"

APP=build/Diptych.app
echo "==> assembling $APP"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/Diptych"
cp -R Resources/preview "$APP/Contents/Resources/preview"
if [[ -f App/AppIcon.icns ]]; then
  cp App/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
else
  echo "warning: App/AppIcon.icns missing (run 'make icon'); building without an icon" >&2
fi
sed "s/__VERSION__/$VERSION/g" App/Info.plist > "$APP/Contents/Info.plist"
plutil -lint "$APP/Contents/Info.plist" >/dev/null || die "Info.plist failed plutil -lint"
printf 'APPL????' > "$APP/Contents/PkgInfo"

# SwiftPM resource bundles, if any target ever declares resources.
for b in "$(dirname "$BIN")"/*.bundle(N); do
  cp -R "$b" "$APP/Contents/Resources/"
done

echo "==> signing (ad-hoc)"
codesign --force --sign - "$APP" || die "codesign failed"
codesign --verify --strict "$APP" || die "codesign verification failed"

echo "Built $APP ($CONFIG, version $VERSION)"
