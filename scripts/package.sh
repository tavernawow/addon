#!/bin/sh
# Builds a zip of the addon for handing to another player.
# The archive holds a single "Taverna" folder with only the files the game
# loads (those listed in taverna.toc) — no tests, logs or the probe.
# Usage: scripts/package.sh        -> .release/Taverna-<version>.zip
set -eu
cd "$(dirname "$0")/.."

scripts/test.sh >/dev/null || { echo "Tests failed, not packaging. Run scripts/test.sh" >&2; exit 1; }

VERSION="$(scripts/version.sh)"
OUT=".release"
STAGE="$OUT/Taverna"
ZIP="Taverna-$VERSION.zip"

rm -rf "$STAGE" "$OUT/$ZIP"
mkdir -p "$STAGE"

# The .toc must carry the folder's name; some file systems care about case.
cp taverna.toc "$STAGE/Taverna.toc"

grep -v '^#' taverna.toc | tr -d '\r' | sed 's/^ *//; s/ *$//' | grep -v '^$' | while IFS= read -r line; do
    file="$(printf '%s' "$line" | tr '\\' '/')"
    [ -f "$file" ] || { echo "Listed in taverna.toc but missing: $file" >&2; exit 1; }
    mkdir -p "$STAGE/$(dirname "$file")"
    cp "$file" "$STAGE/$file"
done

(cd "$OUT" && zip -qr "$ZIP" Taverna)
rm -rf "$STAGE"
echo "$OUT/$ZIP"
