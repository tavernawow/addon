#!/bin/sh
# Symlinks this repo into the WoW Forever AddOns folder as "Taverna"
# (the folder name must match the .toc name).
# Usage: scripts/link.sh [path to AddOns]
set -eu

ADDONS_DIR="${1:-/Applications/World of Warcraft/_forever_/Interface/AddOns}"
REPO_DIR="$(cd "$(dirname "$0")/.." && pwd)"
TARGET="$ADDONS_DIR/Taverna"

if [ ! -d "$ADDONS_DIR" ]; then
    echo "AddOns folder not found: $ADDONS_DIR" >&2
    exit 1
fi

if [ -e "$TARGET" ] || [ -L "$TARGET" ]; then
    echo "Already exists: $TARGET" >&2
    exit 1
fi

ln -s "$REPO_DIR" "$TARGET"
echo "Linked $TARGET -> $REPO_DIR"
