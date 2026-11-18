#!/bin/zsh
# Install build/Diptych.app.
# Usage: scripts/install.sh [--system] [--dest DIR] [--no-build]
#   (default)     copy to ~/Applications
#   --system      copy to /Applications (may need sudo)
#   --dest DIR    copy to DIR (used for testing; skips LaunchServices registration)
#   --no-build    use an existing build/Diptych.app instead of building a release first
set -euo pipefail
cd "$(dirname "$0")/.."

DEST="$HOME/Applications"
BUILD=1
CUSTOM=0
while (( $# )); do
  case "$1" in
    --system) DEST="/Applications" ;;
    --dest) [[ $# -ge 2 ]] || { echo "--dest needs a directory" >&2; exit 2; }; DEST="$2"; CUSTOM=1; shift ;;
    --no-build) BUILD=0 ;;
    -h|--help) sed -n '2,7p' "$0"; exit 0 ;;
    *) echo "unknown option: $1" >&2; exit 2 ;;
  esac
  shift
done

if (( BUILD )); then
  scripts/build-app.sh release
fi
[[ -d build/Diptych.app ]] || { echo "install: build/Diptych.app not found (run 'make app')" >&2; exit 1; }

mkdir -p "$DEST"
# Quit a running copy so the replacement isn't in use.
pkill -f "$DEST/Diptych.app/Contents/MacOS/Diptych" 2>/dev/null || true
rm -rf "$DEST/Diptych.app"
ditto build/Diptych.app "$DEST/Diptych.app"
codesign --verify --strict "$DEST/Diptych.app"
echo "Installed $DEST/Diptych.app"

if (( ! CUSTOM )); then
  LSREGISTER=/System/Library/Frameworks/CoreServices.framework/Versions/A/Frameworks/LaunchServices.framework/Versions/A/Support/lsregister
  "$LSREGISTER" -f "$DEST/Diptych.app" && echo "Registered with LaunchServices"
fi

cat <<'EOF'

To make Diptych the default app for .md files:
  Finder > select any .md file > Get Info (⌘I) > Open with > Diptych > Change All…
EOF
