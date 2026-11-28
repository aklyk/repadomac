#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."

if pgrep -x ips-h264 >/dev/null; then
    echo "The H.264 USB host is already running."
    exit 1
fi

# Use a single USB-attached device unless the caller chooses one explicitly.
explicit=0
for option in "$@"; do
    if [[ "$option" == --udid ]]; then explicit=1; fi
done
if [[ "$explicit" == 0 ]]; then
    attached=$(/usr/local/bin/idevice_id -l)
    if [[ -z "$attached" || "$attached" == *$'\n'* ]]; then
        echo "Connect one iPad with USB or pass --udid for the intended device."
        exit 1
    fi
    set -- --udid "$attached" "$@"
fi

if [[ ! -x .build/release/ips-h264 ]]; then
    swift build --product ips-h264 -c release
fi
exec .build/release/ips-h264 "$@"
