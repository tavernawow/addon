#!/bin/sh
# Runs the tests and checks that the engine and module domains stay free of WoW API.
# Usage: scripts/test.sh [spec name filter]
set -eu
cd "$(dirname "$0")/.."

luajit spec/run.lua "$@"

if command -v luacheck >/dev/null 2>&1; then
    # --no-config: plain Lua 5.1 only, so any WoW global in engine/ is an error.
    luacheck engine modules/*/domain.lua --no-config --std lua51 --no-self --ignore 432 --max-line-length 120 -q
    # Everything else is checked against the WoW globals declared in .luacheckrc.
    luacheck . -q
elif [ -n "${CI:-}" ]; then
    echo "luacheck is required in CI" >&2
    exit 1
else
    echo "luacheck not found, skipping the purity check" >&2
fi
