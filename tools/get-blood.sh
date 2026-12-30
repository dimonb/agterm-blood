#!/usr/bin/env bash
# get-blood.sh <dir>: puts the released Blood compiler that package.blood names in `toolchain` into <dir>, which must
# be empty or missing. A move to another release needs its checksums below.
set -euo pipefail

[ $# -eq 1 ] || { echo "usage: $0 <dir>" >&2; exit 2; }
if [ -e "$1" ] && [ -n "$(ls -A "$1")" ]; then
  echo "$1 is not empty" >&2
  exit 1
fi
root=$(cd "$(dirname "$0")/.." && pwd -P)
version=$(sed -n 's/^ *toolchain: "\([0-9.]*\)"$/\1/p' "$root/package.blood" "$root/ctl/package.blood" | sort -u)
if [ "$(printf '%s\n' "$version" | grep -c .)" -ne 1 ]; then
  echo "package.blood and ctl/package.blood must name one toolchain, found: ${version:-none}" >&2
  exit 1
fi

case "$(uname -sm)" in
  "Darwin arm64") platform=macos-arm64 ;;
  "Linux x86_64") platform=linux-x86_64 ;;
  "Linux aarch64") platform=linux-arm64 ;;
  *) echo "no Blood compiler is released for $(uname -sm)" >&2; exit 1 ;;
esac

case "$version-$platform" in
  0.0.27-macos-arm64) sum=cc95dee3f8a31e936fe7514a99278d6b0498cbb72079a117b37cb08515e1ce2a ;;
  0.0.27-linux-x86_64) sum=cf8ed8424b7a6bf28425c3464ba9f4d4c005bd0a3c424a14df612ece0e28878a ;;
  0.0.27-linux-arm64) sum=ad4bcbe4fe12e65ca046b0d20f3ee0da6071c7149c9a466cf1626da9133971a8 ;;
  *) echo "$0 has no checksum of Blood $version for $platform" >&2; exit 1 ;;
esac

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
curl -fsSL --retry 3 -o "$work/blood.tar.gz" \
  "https://github.com/anomalyco/blood/releases/download/v$version/blood-$version-$platform.tar.gz"
if command -v sha256sum >/dev/null; then got=$(sha256sum "$work/blood.tar.gz"); else got=$(shasum -a 256 "$work/blood.tar.gz"); fi
[ "${got%% *}" = "$sum" ] || { echo "Blood $version for $platform: checksum ${got%% *}, expected $sum" >&2; exit 1; }
mkdir -p "$1"
tar xzf "$work/blood.tar.gz" -C "$1"
# Blood refuses a toolchain that others can write to.
chmod -R go-w "$1"
"$1/blood" --version
