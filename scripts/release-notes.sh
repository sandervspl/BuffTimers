#!/usr/bin/env bash
# Writes the CHANGELOG.md section for one tag to RELEASE_NOTES.md, which the packager publishes.
set -euo pipefail

tag="${1:?usage: release-notes.sh <tag>}"
cd "$(dirname "$0")/.."

awk -v tag="$tag" '
    { sub(/\r$/, "") }
    /^## / { found = ($2 == tag) }
    found
' CHANGELOG.md > RELEASE_NOTES.md

if ! grep -qv -e '^## ' -e '^[[:space:]]*$' RELEASE_NOTES.md; then
    echo "CHANGELOG.md has no notes under '## $tag'" >&2
    exit 1
fi
