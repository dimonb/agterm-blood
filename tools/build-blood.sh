#!/usr/bin/env bash
# build-blood.sh <dir>: builds the Blood compiler of the commit package.blood pins, and puts `blood` and its
# `std-store` into <dir>, which must be empty or missing.
#
# A released compiler does the build: the one named in that commit's .github/release/seed.json, checked against
# the SHA-256 there.
set -euo pipefail

[ $# -eq 1 ] || { echo "usage: $0 <dir>" >&2; exit 2; }
if [ -e "$1" ] && [ -n "$(ls -A "$1")" ]; then
  echo "$1 is not empty" >&2
  exit 1
fi
rev=$(bash "$(dirname "$0")/blood-rev.sh")
mkdir -p "$1"
out=$(cd "$1" && pwd -P)

case "$(uname -sm)" in
  "Darwin arm64") platform=macos-arm64 ;;
  "Linux x86_64") platform=linux-x86_64 ;;
  "Linux aarch64") platform=linux-arm64 ;;
  *) echo "no Blood compiler is released for $(uname -sm)" >&2; exit 1 ;;
esac

work=$(mktemp -d)
work=$(cd "$work" && pwd -P)
# Blood makes parts of its stores read-only.
trap 'chmod -R u+rwX "$work"; rm -rf "$work"' EXIT

echo "== Blood $rev"
git init -q "$work/repo"
git -C "$work/repo" fetch -q --depth 1 https://github.com/anomalyco/blood.git "$rev"
git -C "$work/repo" checkout -q FETCH_HEAD

echo "== seed compiler"
env -u GITHUB_PATH BLOOD_RELEASE_REPO=anomalyco/blood BLOOD_SEED_DIR="$work/seed" \
  bash "$work/repo/.github/release/seed.sh" "$platform"

# A cache of its own: the seed is another version, and nothing of this is needed afterwards.
export BLOOD_STD_STORE=0 BLOOD_CACHE_DIR="$work/cache"
sh "$work/repo/tools/stage-bootstrap-ws.sh" "$work/src"
cd "$work/src"

echo "== compiler"
"$work/seed/blood" load .
"$work/seed/blood" build blood.drive.main -o "$out/blood"

echo "== std-store"
"$out/blood" build --std-store "$out/std-store"
chmod -R u+rwX "$out/std-store"
"$out/blood" --version
