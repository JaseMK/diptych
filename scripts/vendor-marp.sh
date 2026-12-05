#!/bin/zsh
# Rebuild Resources/preview/vendor/marp/ from the pinned packages in scripts/vendor-marp/.
# Needs Node and network access. Not part of the app build: run it only to update Marp, then
# record the printed SHA-256s in Resources/preview/VENDOR.md.
# Usage: scripts/vendor-marp.sh            (installs exactly what package-lock.json says)
#        scripts/vendor-marp.sh --update   (re-resolves package.json and rewrites the lock file)
set -euo pipefail
cd "$(dirname "$0")/.."

die() { echo "vendor-marp: $*" >&2; exit 1; }
command -v npm >/dev/null || die "npm is not installed"

SRC=scripts/vendor-marp
OUT=Resources/preview/vendor/marp

if [[ "${1:-}" == "--update" || ! -f "$SRC/package-lock.json" ]]; then
  (cd "$SRC" && npm install --no-audit --no-fund)
else
  (cd "$SRC" && npm ci --no-audit --no-fund)
fi

mkdir -p "$OUT"
# One IIFE file, global MarpCore. Licence comments are kept at the end of the file.
(cd "$SRC" && npx --no-install esbuild entry.js --bundle --minify --format=iife --global-name=MarpCore \
  --platform=browser --target=safari17 --legal-comments=eof --log-level=warning \
  --outfile="../../$OUT/marp.bundle.js")
# The browser runtime on its own, unmodified, for exported HTML decks.
cp "$SRC/node_modules/@marp-team/marp-core/lib/browser.js" "$OUT/marp-browser.js"

echo "Versions:"
(cd "$SRC" && node -p '["@marp-team/marp-core","@marp-team/marpit","katex","highlight.js","mathjax-full","esbuild"].map(p => "  " + p + "@" + require(p + "/package.json").version).join("\n")')
echo "SHA-256:"
shasum -a 256 "$OUT/marp.bundle.js" "$OUT/marp-browser.js" | sed 's/^/  /'

