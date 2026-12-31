#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
version=${1#v}
[[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || { echo "Expected X.Y.Z" >&2; exit 1; }
out="releases/$version"
repo=rtmo0/usb-installer
commit=$(git rev-parse HEAD)
mode=${2:-}
case "$mode" in
    ""|--publish|--upload) ;;
    *) echo "Expected --publish or --upload" >&2; exit 1 ;;
esac
if [[ -n "$mode" ]]; then
    [[ $(git branch --show-current) == main && -z $(git status --porcelain) &&
       $(git ls-remote origin refs/heads/main | cut -f1) == "$commit" ]] ||
        { echo "Publish from a clean, pushed main" >&2; exit 1; }
    tag_commit=$(git ls-remote origin "refs/tags/v$version" "refs/tags/v$version^{}" | tail -1 | cut -f1)
    if [[ "$mode" == --upload ]]; then
        [[ $(cat "$out/commit") == "${tag_commit:-$commit}" ]] ||
            { echo "Package commit does not match the remote tag or main" >&2; exit 1; }
    elif [[ -n "$tag_commit" && "$tag_commit" != "$commit" ]]; then
        echo "Remote tag points to another commit" >&2; exit 1
    fi
fi

if [[ "$mode" != --upload ]]; then
    swift test
    VERSION="$version" scripts/build.sh
    scripts/make-dmg.sh "$out"
fi
bash scripts/check-package.sh "$out" "$version"

if [[ -n "$mode" ]]; then
    gh auth status --hostname github.com
    notes=(--generate-notes)
    if [[ -f "docs/releases/v$version.md" ]]; then
        notes=(--notes-file "docs/releases/v$version.md")
    fi
    gh release create "v$version" --repo "$repo" --target "${tag_commit:-$commit}" "${notes[@]}" \
        --title "USB Installer $version" "$out/USBInstaller-$version.dmg"{,.sha256} "$out/USBInstaller.zip"{,.sha256}
fi

for old in releases/*; do
    v=${old##*/}
    [[ ! -L "$old" && -f "$old/commit" && "$v" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || continue
    [[ $(printf '%s\n' "$v" "$version" | sort -V | tail -1) == "$version" && "$v" != "$version" ]] || continue
    rm -f "$old/USBInstaller-$v.dmg"{,.sha256} "$old/USBInstaller.zip"{,.sha256} "$old/commit"
    rmdir "$old" 2>/dev/null || true
done
