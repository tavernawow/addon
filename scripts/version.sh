#!/bin/sh
# Prints the addon version from taverna.toc, or checks a release tag against it.
# Usage: scripts/version.sh            -> 0.4.0
#        scripts/version.sh --check v0.4.0
set -eu
cd "$(dirname "$0")/.."

VERSION="$(sed -n 's/^## Version: *//p' taverna.toc | tr -d '\r')"
[ -n "$VERSION" ] || { echo "No '## Version' line in taverna.toc" >&2; exit 1; }

if [ "${1:-}" = "--check" ]; then
    TAG="${2:-}"
    if [ "$TAG" != "v$VERSION" ]; then
        echo "Tag '$TAG' does not match taverna.toc version '$VERSION' (expected tag 'v$VERSION')." >&2
        exit 1
    fi
    echo "Tag $TAG matches taverna.toc"
else
    echo "$VERSION"
fi
