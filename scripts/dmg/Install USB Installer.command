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

cat <<'HELP'

macOS requires you to approve disk access yourself.
Check Privacy & Security → Files & Folders → USB Installer → Removable Volumes first.
If access is still denied, Full Disk Access allows access to all files on this Mac.
If you trust USB Installer, click +, select /Applications/USB Installer.app,
enable it, then quit and reopen the app.

macOS требует ручного подтверждения доступа. Сначала проверьте доступ к съёмным
томам в разделе «Конфиденциальность и безопасность» → «Файлы и папки».
Если доступ по-прежнему запрещён, откройте «Полный доступ к диску».
Это разрешение распространяется на все файлы Mac. Если доверяете приложению,
нажмите «+», выберите /Applications/USB Installer.app, включите переключатель
и перезапустите приложение.
HELP
open 'x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles' ||
  echo "Open System Settings → Privacy & Security → Full Disk Access manually."
