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
# Only real version tags count (not a bare SHA); "1.0.0-3-gabc" (3 commits after v1.0.0) → "1.0.0".
VERSION="$(git describe --tags --abbrev=0 --match 'v[0-9]*' 2>/dev/null | sed 's/^v//' || true)"
[[ "$VERSION" =~ '^[0-9]+(\.[0-9]+)*$' ]] || VERSION="0.1.0"

[[ -f App/Info.plist ]] || die "App/Info.plist is missing"
[[ -d Resources/preview ]] || die "Resources/preview is missing"
[[ -f Resources/preview/index.html ]] || die "Resources/preview/index.html is missing"

# Debug builds are for this Mac only. Release builds are universal (Apple silicon and Intel): one build
# per architecture, joined with lipo. This works with the Command Line Tools alone; the one-step
# `swift build --arch arm64 --arch x86_64` needs full Xcode.
MIN_MACOS=15.0   # keep in step with platforms in Package.swift
if [[ "$CONFIG" == release ]]; then
  ARCHS=(arm64 x86_64)
else
  ARCHS=("$(uname -m)")
fi

# Each build is copied aside straight away: some SwiftPM versions put every architecture's build in
# the same output folder, so the next build would overwrite it.
STAGE=build/arch
rm -rf "$STAGE"
mkdir -p "$STAGE"
BINS=()
for arch in $ARCHS; do
  echo "==> swift build -c $CONFIG ($arch)"
  triple=(--triple "$arch-apple-macosx$MIN_MACOS")
  swift build -c "$CONFIG" $triple
  BIN_DIR="$(swift build -c "$CONFIG" $triple --show-bin-path)"
  [[ -x "$BIN_DIR/Diptych" ]] || die "built executable not found at $BIN_DIR/Diptych"
  lipo "$BIN_DIR/Diptych" -verify_arch "$arch" || die "the $arch build at $BIN_DIR/Diptych is not $arch"
  cp "$BIN_DIR/Diptych" "$STAGE/Diptych-$arch"
  BINS+=("$STAGE/Diptych-$arch")
done
BIN="$BIN_DIR/Diptych"   # its folder holds any SwiftPM resource bundles (the same for every arch)

APP=build/Diptych.app
echo "==> assembling $APP"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
if (( ${#BINS} > 1 )); then
  lipo -create -output "$APP/Contents/MacOS/Diptych" $BINS || die "lipo failed"
  for arch in $ARCHS; do
    lipo "$APP/Contents/MacOS/Diptych" -verify_arch "$arch" || die "the app is missing $arch"
  done
else
  cp "${BINS[1]}" "$APP/Contents/MacOS/Diptych"
fi
rm -rf "$STAGE"
cp -R Resources/preview "$APP/Contents/Resources/preview"
# Sample styles, copied into ~/Library/Application Support/Diptych/Styles on first run (PLAN.md 11.4). Kept out
# of preview/, whose CSS files all go into exports.
[[ -d Resources/sample-styles ]] || die "Resources/sample-styles is missing"
cp -R Resources/sample-styles "$APP/Contents/Resources/sample-styles"
# Diptych's own licence and the bundled libraries' licences travel with the app, as their terms require.
for f in LICENSE THIRD-PARTY-NOTICES.md; do
  [[ -f "$f" ]] || die "$f is missing"
  cp "$f" "$APP/Contents/Resources/$f"
done
# Credits.html is shown by the standard About panel.
[[ -f App/Credits.html ]] || die "App/Credits.html is missing"
cp App/Credits.html "$APP/Contents/Resources/Credits.html"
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

echo "Built $APP ($CONFIG, version $VERSION, ${(j:+:)ARCHS})"
