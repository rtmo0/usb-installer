#!/bin/bash
set -euo pipefail
cd "$1"
for file in "USBInstaller-$2.dmg" USBInstaller.zip; do
    [[ $(shasum -a 256 "$file" | awk '{print $1}') == "$(cat "$file.sha256")" ]] ||
        { echo "Checksum mismatch for $file" >&2; exit 1; }
done
hdiutil verify "USBInstaller-$2.dmg" >/dev/null
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
ditto -x -k USBInstaller.zip "$tmp"
app="$tmp/USB Installer.app"
codesign --verify --deep "$app"
plist="$app/Contents/Info.plist"
[[ $(plutil -extract CFBundleShortVersionString raw "$plist") == "$2" ]]
[[ $(plutil -extract UpdateRepository raw "$plist") == rtmo0/usb-installer ]]
[[ $(plutil -extract CFBundleIdentifier raw "$plist") == com.rtmo0.usb-installer ]]
