#!/bin/bash
# Packs "build/USB Installer.app" into releases/<version>/: a disk image with the app,
# a link to Applications, an installer script that clears the quarantine flag (the app
# is not notarized) and a read-me, plus USBInstaller.zip for the built-in updater.
# Run after scripts/build.sh.
#
#   scripts/make-dmg.sh             # → releases/<version>/
#   scripts/make-dmg.sh build       # → build/ (used by the release workflow)

set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
APP="$ROOT/build/USB Installer.app"
[ -d "$APP" ] || { echo "build/USB Installer.app not found: run scripts/build.sh first" >&2; exit 1; }

VERSION="$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "$APP/Contents/Info.plist")"
DEST="${1:-releases/$VERSION}"
case "$DEST" in /*) ;; *) DEST="$ROOT/$DEST" ;; esac
mkdir -p "$DEST"
NAME="USBInstaller-$VERSION"

STAGE="$(mktemp -d)"
trap 'rm -rf "$STAGE"' EXIT

ditto "$APP" "$STAGE/USB Installer.app"
ln -s /Applications "$STAGE/Applications"
install -m 755 "$ROOT/scripts/dmg/Install USB Installer.command" "$STAGE/Install USB Installer.command"
sed "s/@VERSION@/$VERSION/g" "$ROOT/scripts/dmg/Read Me.txt" > "$STAGE/Read Me.txt"

rm -f "$DEST/$NAME.dmg"
hdiutil create -volname "USB Installer $VERSION" -srcfolder "$STAGE" -fs HFS+ -format UDZO -ov "$DEST/$NAME.dmg" >/dev/null
(cd "$ROOT/build" && rm -f USBInstaller.zip && ditto -c -k --keepParent "USB Installer.app" USBInstaller.zip)
[ "$DEST" -ef "$ROOT/build" ] || cp "$ROOT/build/USBInstaller.zip" "$DEST/USBInstaller.zip"
cd "$DEST"
for f in "$NAME.dmg" USBInstaller.zip; do shasum -a 256 "$f" | awk '{print $1}' > "$f.sha256"; done
git -C "$ROOT" rev-parse HEAD > commit 2>/dev/null || true

echo "==> $DEST"
ls -1 "$DEST"
