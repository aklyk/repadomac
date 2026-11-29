#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."

if [[ $# != 1 || ! -x "$1/iPadScreenH264" || ! -r "$1/Info.plist" ]]; then
    echo "Pass the path to a RePadoMac.app signed with ldid." >&2
    exit 2
fi
app="$(cd "$1" && pwd)"
version=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$app/Info.plist")
if [[ ! "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
    echo "Invalid app version." >&2
    exit 2
fi
stage="$(mktemp -d)"
trap 'rm -rf "$stage"' EXIT
mkdir -p build/release "$stage/package/Applications" "$stage/control"
ditto "$app" "$stage/package/Applications/RePadoMac.app"
cat > "$stage/control/control" <<CONTROL
Package: com.aklyk.repadomac
Name: RePadoMac
Version: $version
Architecture: iphoneos-arm
Section: Utilities
Maintainer: RePadoMac contributors
Depends: firmware (>= 6.0)
Conflicts: com.george.ipadscreen.h264usb
Replaces: com.george.ipadscreen.h264usb
Description: Extended Mac display over USB and paired Wi-Fi for iOS 6.
CONTROL
printf '%s\n' '2.0' > "$stage/debian-binary"
COPYFILE_DISABLE=1 tar --uid 0 --gid 0 --uname root --gname wheel -czf "$stage/control.tar.gz" -C "$stage/control" .
COPYFILE_DISABLE=1 tar --uid 0 --gid 0 --uname root --gname wheel -czf "$stage/data.tar.gz" -C "$stage/package" Applications
out="$PWD/build/release/RePadoMac-$version-iphoneos-arm.deb"
(cd "$stage" && ar -cq h264.deb debian-binary control.tar.gz data.tar.gz)
mv "$stage/h264.deb" "$out"
printf '%s\n' "$out"
