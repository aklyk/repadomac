#!/bin/bash
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
mode="${1:-}"
case "$mode" in
    usb|wifi) shift ;;
    *)
        echo "Usage: bash android/stream.sh {usb|wifi} [--display NUMBER] [other host options]" >&2
        exit 2
        ;;
esac
cd "$root"
swift build -c release
host="$(swift build -c release --show-bin-path)/ipadscreen"

if [[ "$mode" == wifi ]]; then
    exec "$host" --android-wifi "$@"
fi

serial="$(adb -d get-serialno)"
port="$(adb -s "$serial" forward tcp:0 tcp:19777)"
if [[ ! "$port" =~ ^[0-9]+$ ]]; then
    echo "ADB did not allocate a port for the tablet." >&2
    exit 1
fi

forward="tcp:$port"
host_pid=
monitor_pid=
cleanup() {
    if [[ -n "$monitor_pid" ]]; then
        kill "$monitor_pid" 2>/dev/null || true
        wait "$monitor_pid" 2>/dev/null || true
    fi
    if [[ -n "$host_pid" ]]; then
        kill "$host_pid" 2>/dev/null || true
        wait "$host_pid" 2>/dev/null || true
    fi
    adb -s "$serial" forward --remove "$forward" 2>/dev/null || true
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

restore_forward() {
    while true; do
        if ! adb forward --list | awk -v device="$serial" -v port="$forward" '
                $1 == device && $2 == port && $3 == "tcp:19777" { found = 1 }
                END { exit !found }
        '; then
            adb -s "$serial" forward --no-rebind "$forward" tcp:19777 >/dev/null 2>&1 || true
        fi
        sleep 1
    done
}

restore_forward &
monitor_pid=$!
"$host" --android-usb "$port" "$@" &
host_pid=$!
wait "$host_pid"
