#!/usr/bin/env bash
# Prints the Blood commit that package.blood pins its libraries to. The compiler has to be built from the same one.
set -euo pipefail
cd "$(dirname "$0")/.."

revs=$(grep -v '^[[:space:]]*//' package.blood | grep -oE 'rev: "[0-9a-f]{40}"' | cut -d'"' -f2 | sort -u)
if [ "$(printf '%s\n' "$revs" | grep -c .)" -ne 1 ]; then
  echo "package.blood must pin every library to one Blood commit, found: ${revs:-none}" >&2
  exit 1
fi
echo "$revs"
