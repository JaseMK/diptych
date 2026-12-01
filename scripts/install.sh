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
APP="$DEST/Diptych.app"

# Check permissions before touching anything. Without admin rights, nothing in /Applications can be
# deleted or renamed, but an app folder you own can still be updated in place.
if [[ -e "$APP" ]]; then
  if [[ ! -d "$APP" || ! -w "$APP" ]] || [[ -n "$(find "$APP" ! -user "$(id -un)" -print -quit 2>/dev/null)" ]]; then
    echo "install: can't update $APP: you don't have permission to change it, or something in it." >&2
    echo "install: run the install from an administrator account, or remove the old app first." >&2
    exit 1
  fi
elif [[ ! -w "$DEST" ]]; then
  echo "install: can't write to $DEST. An administrator needs to install it there." >&2
  exit 1
fi

# Quit a running copy so the replacement isn't in use.
pkill -f "$APP/Contents/MacOS/Diptych" 2>/dev/null || true
# Update the app folder in place rather than deleting it first: deleting fails without write access to
# DEST (a non-admin account in /Applications) and used to leave an empty app behind.
mkdir -p "$APP"
rsync -a --delete build/Diptych.app/ "$APP/"
codesign --verify --strict "$APP"
echo "Installed $APP"

# A folder first created by unzipping a download keeps its "downloaded" mark after an update in place,
# so macOS would block the new build as if it had just been downloaded. Say so rather than clearing it.
if xattr -p com.apple.quarantine "$APP" >/dev/null 2>&1; then
  echo "Note: $APP is marked as downloaded from the internet, so macOS will block it on first open."
  echo "      Use Open Anyway in System Settings > Privacy & Security, or clear the mark with:"
  echo "      xattr -dr com.apple.quarantine \"$APP\""
fi

if (( ! CUSTOM )); then
  LSREGISTER=/System/Library/Frameworks/CoreServices.framework/Versions/A/Frameworks/LaunchServices.framework/Versions/A/Support/lsregister
  "$LSREGISTER" -f "$DEST/Diptych.app" && echo "Registered with LaunchServices"
fi

cat <<'EOF'

To make Diptych the default app for .md files:
  Finder > select any .md file > Get Info (⌘I) > Open with > Diptych > Change All…
EOF
