#!/bin/bash
# Installs USB Installer from this disk image into /Applications and removes the
# "downloaded from the internet" flag, so macOS opens it without the
# "Apple could not verify" warning. The app is free and not notarized by Apple.
#
# Run it from Terminal (works on every macOS version):
#   bash "/Volumes/USB Installer <version>/Install USB Installer.command"
# Drag this file into the Terminal window to paste its exact path.

set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
SOURCE="$HERE/USB Installer.app"
TARGET="/Applications/USB Installer.app"

if [ ! -d "$SOURCE" ]; then
  echo "USB Installer.app was not found next to this script ($HERE)." >&2
  exit 1
fi

echo "Installing USB Installer into /Applications…"
osascript -e 'tell application id "com.rtmo0.usb-installer" to quit' >/dev/null 2>&1 || true
sleep 1

SUDO=""
if [ ! -w /Applications ] || { [ -e "$TARGET" ] && [ ! -w "$TARGET" ]; }; then
  echo "Your password is needed to write to /Applications."
  SUDO="sudo"
fi

$SUDO rm -rf "$TARGET"
$SUDO ditto "$SOURCE" "$TARGET"
$SUDO xattr -dr com.apple.quarantine "$TARGET" 2>/dev/null || true

echo "Done. Opening USB Installer."
open "$TARGET"
