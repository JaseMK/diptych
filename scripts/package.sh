#!/bin/zsh
# Build a release copy of Diptych and zip it for a GitHub release.
# Usage: scripts/package.sh [--allow-untagged]   → build/Diptych.zip and build/Diptych.zip.sha256
#   --allow-untagged   build even if HEAD isn't tagged or the tree has changes (for testing only)
set -euo pipefail
cd "$(dirname "$0")/.."

die() { echo "package: $*" >&2; exit 1; }

STRICT=1
case "${1:-}" in
  "") ;;
  --allow-untagged) STRICT=0 ;;
  *) echo "usage: $0 [--allow-untagged]" >&2; exit 2 ;;
esac

# The app's version comes from the newest v* tag (see build-app.sh), so a release must be built
# from a clean, tagged commit or it would carry the previous version number.
TAG="$(git describe --tags --exact-match --match 'v[0-9]*' HEAD 2>/dev/null || true)"
if (( STRICT )); then
  [[ -n "$TAG" ]] || die "HEAD has no version tag. Tag it first, for example: git tag -a v1.2.0 -m 'Diptych 1.2.0'"
  [[ -z "$(git status --porcelain)" ]] || die "the working tree has uncommitted changes"
fi

scripts/build-app.sh release

APP=build/Diptych.app
ZIP=build/Diptych.zip
VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$APP/Contents/Info.plist")"
if [[ -n "$TAG" && "v$VERSION" != "$TAG" ]]; then
  die "the built app says $VERSION but HEAD is tagged $TAG"
fi

rm -f "$ZIP" "$ZIP.sha256"
# ditto keeps the code signature and extended attributes intact, which zip does not.
ditto -c -k --sequesterRsrc --keepParent "$APP" "$ZIP"
(cd build && shasum -a 256 Diptych.zip > Diptych.zip.sha256)

echo "Packaged $ZIP (version $VERSION)"
cat build/Diptych.zip.sha256
