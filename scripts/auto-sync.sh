#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
label=com.rtmo0.usb-installer.sync
domain="gui/$(id -u)"
plist="$HOME/Library/LaunchAgents/$label.plist"
case "${1:-}" in
  enable)
    mkdir -p "$HOME/Library/LaunchAgents" releases
    /usr/bin/python3 - "$label" "$plist" <<'PY'
import plistlib
import sys
from pathlib import Path
root = Path.cwd()
Path(sys.argv[2]).write_bytes(plistlib.dumps({
    "Label": sys.argv[1],
    "ProgramArguments": ["/usr/bin/python3", str(root / "scripts/sync-release.py")],
    "RunAtLoad": True,
    "StartInterval": 900,
    "StandardErrorPath": str(root / "releases/sync-error.log"),
}))
PY
    launchctl bootout "$domain/$label" 2>/dev/null || true
    launchctl bootstrap "$domain" "$plist"
    ;;
  disable)
    launchctl bootout "$domain/$label" 2>/dev/null || true
    rm -f "$plist"
    ;;
  *) echo "Usage: bash scripts/auto-sync.sh enable|disable" >&2; exit 1 ;;
esac
