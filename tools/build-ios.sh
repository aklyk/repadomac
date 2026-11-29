#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
sdk="${1:-$PWD/build/iPhoneOS6.1.sdk}"
app="${IPS_APP_DIR:-$PWD/build/ios/RePadoMac.app}"
mkdir -p "$app"
cp assets/repadomac/Icon-72.png assets/repadomac/Icon-72@2x.png "$app/"
cp ios-h264/Info.plist "$app/Info.plist"
xcrun clang -target armv7-apple-ios6.0 -isysroot "$sdk" -O2 -Wall -fno-objc-arc -DIPS_H264_TOUCH_PROBE="${IPS_H264_TOUCH_PROBE:-0}" \
    -fuse-ld="$(xcrun -f ld-classic)" \
    -Iios ios-h264/Viewer.m ios-h264/Decoder.m ios-h264/VideoView.m ios-h264/Channel.m \
    ios-h264/RemoteOverlay.m ios-h264/RemoteGestures.m ios-h264/StreamAudio.m ios-h264/BrightnessSync.m ios/IPSSettingsPanel.m ios/IPSDiscovery.m ios/IPSCrypto.m \
    -framework Foundation -framework UIKit -framework CoreGraphics -framework QuartzCore \
    -framework CoreVideo -framework CoreMedia -framework AVFoundation -framework AudioToolbox -framework VideoToolbox \
    -framework OpenGLES -framework GLKit -framework Security -o "$app/iPadScreenH264"
file "$app/iPadScreenH264"
