#!/bin/bash
set -euo pipefail

installed="/Applications/iPadScreen H.264.app"
build="$(cd "$(dirname "$0")/.." && pwd)/build/iPadScreen.app"
app="$installed"
if [[ ! -x "$app/Contents/MacOS/iPadScreen" ]]; then app="$build"; fi
if [[ ! -x "$app/Contents/MacOS/iPadScreen" ]]; then
    echo "Build or install iPadScreen H.264 before starting."
    exit 1
fi

if [[ $# == 0 ]]; then
    open "$app"
else
    exec "$app/Contents/MacOS/iPadScreen" "$@"
fi
