#!/bin/sh
set -eu
PATH=/usr/bin:/bin:/usr/sbin:/sbin:/opt/homebrew/bin:/usr/local/bin
export PATH
base=$(cd "$(dirname "$0")" && pwd)
exec /usr/bin/python3 -E -s -B "$base/main.py" "$@"
