#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
version=${1#v}
[[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || { echo "Expected X.Y.Z" >&2; exit 1; }
out="releases/$version"
repo=rtmo0/usb-installer
commit=$(git rev-parse HEAD)
if [[ ${2:-} == --publish ]]; then
    [[ $(git branch --show-current) == main && -z $(git status --porcelain) &&
       $(git ls-remote origin refs/heads/main | cut -f1) == "$commit" ]] ||
        { echo "Publish from a clean, pushed main" >&2; exit 1; }
    gh auth status --hostname github.com
fi

swift test
VERSION="$version" scripts/build.sh
scripts/make-dmg.sh "$out"
bash scripts/check-package.sh "$out" "$version"

if [[ ${2:-} == --publish ]]; then
    gh release create "v$version" --repo "$repo" --target "$commit" --generate-notes \
        --title "USB Installer $version" "$out/USBInstaller-$version.dmg"{,.sha256} "$out/USBInstaller.zip"{,.sha256}
fi

for old in releases/*; do
    v=${old##*/}
    [[ ! -L "$old" && -f "$old/commit" && "$v" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || continue
    [[ $(printf '%s\n' "$v" "$version" | sort -V | tail -1) == "$version" && "$v" != "$version" ]] || continue
    rm -f "$old/USBInstaller-$v.dmg"{,.sha256} "$old/USBInstaller.zip"{,.sha256} "$old/commit"
    rmdir "$old" 2>/dev/null || true
done
