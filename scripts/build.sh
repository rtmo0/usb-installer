#!/bin/bash
# Builds "build/USB Installer.app" (universal, ad-hoc signed). Run as your normal user.
#
#   scripts/build.sh            # version from $VERSION, else the latest v* tag, else 0.0.0
#
# The app bundles the `usb-installer` command next to its executable; the app runs its own write mode as root
# (through the standard administrator prompt) to erase and write the drive.

set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
APP="$ROOT/build/USB Installer.app"
VERSION="${VERSION:-$(git -C "$ROOT" describe --tags --abbrev=0 2>/dev/null | sed 's/^v//' || true)}"
VERSION="${VERSION:-0.0.0}"
VERSION="${VERSION#v}"
REPOSITORY="${UPDATE_REPOSITORY:-rtmo0/usb-installer}"

if [ "$(id -u)" = 0 ]; then
  echo "Run scripts/build.sh as your normal user." >&2
  exit 1
fi

cd "$ROOT"
rm -rf "$APP"
rm -f build/USBInstaller.zip{,.sha256} build/USBInstaller-[0-9]*.dmg{,.sha256} build/commit
[ -f Resources/AppIcon.icns ] || swift scripts/make-icon.swift

echo "==> Building Swift targets ($VERSION)"
swift build -c release --arch arm64 --arch x86_64
PRODUCTS="$(swift build -c release --arch arm64 --arch x86_64 --show-bin-path)"
[ -x "$PRODUCTS/USBInstaller" ] && [ -x "$PRODUCTS/usb-installer" ] || { echo "Swift build failed" >&2; exit 1; }

echo "==> Assembling $(basename "$APP")"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$PRODUCTS/USBInstaller" "$APP/Contents/MacOS/USBInstaller"
cp "$PRODUCTS/usb-installer" "$APP/Contents/MacOS/usb-installer"
cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleExecutable</key><string>USBInstaller</string>
  <key>CFBundleIdentifier</key><string>com.rtmo0.usb-installer</string>
  <key>CFBundleName</key><string>USB Installer</string>
  <key>CFBundleDisplayName</key><string>USB Installer</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>$VERSION</string>
  <key>CFBundleVersion</key><string>$(date +%Y%m%d%H%M)</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>LSApplicationCategoryType</key><string>public.app-category.utilities</string>
  <key>NSRemovableVolumesUsageDescription</key><string>USB Installer needs access to the selected USB drive to create bootable installation media.</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>UpdateRepository</key><string>$REPOSITORY</string>
  <key>NSHumanReadableCopyright</key><string>MIT License.</string>
</dict>
</plist>
PLIST

codesign --force --options runtime --sign - "$APP/Contents/MacOS/usb-installer"
codesign --force --options runtime --sign - "$APP"
codesign --verify --deep "$APP"

echo "==> Done: $APP"
for f in "$APP/Contents/MacOS"/*; do echo "    $(basename "$f"): $(lipo -archs "$f")"; done
