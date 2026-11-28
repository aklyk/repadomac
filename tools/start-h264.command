#!/bin/bash
set -euo pipefail

installed="/Applications/RePadoMac.app"
build="$(cd "$(dirname "$0")/.." && pwd)/build/RePadoMac.app"
app="$installed"
if [[ ! -x "$app/Contents/MacOS/iPadScreen" ]]; then app="$build"; fi
if [[ ! -x "$app/Contents/MacOS/iPadScreen" ]]; then
    echo "Build or install RePadoMac before starting."
    exit 1
fi

if [[ $# == 0 ]]; then
    open "$app"
else
    exec "$app/Contents/MacOS/iPadScreen" "$@"
fi
