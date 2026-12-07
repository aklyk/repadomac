# RePadoMac Android prototype

The viewer decodes the Mac's H.264 stream with `OMX.Nvidia.h264.decode` and
renders directly to the SurfaceView. Its overlay and log report the encoded
frame size and the codec's surface callbacks. Use SurfaceFlinger presentation
timestamps for FPS on the panel. The prototype targets the landscape Xiaomi
Mi Pad 1 on Android 8 or later.

## Build and connect

Use Android SDK Platform 28, Build Tools 34.0.0, Java, and Platform Tools.
The build was verified with JDK 8 for javac and JDK 24 for the SDK tools.
The script uses a local JDK 8 on macOS when available. Set `JAVAC` to choose
a specific compiler. Enable USB debugging on the tablet and authorize the Mac
before connecting.

```sh
bash android/build.sh /path/to/android/sdk
adb -d install -r build/android/RePadoMac-Android.apk
adb -d shell am start -n com.aklyk.repadomac.android/.ViewerActivity
swift run -c release ipadscreen --list
bash android/stream.sh usb --display 3 --fps 60 --scale 1
```

Replace `3` with the index of your 4:3 virtual display. The CLI starts a
headless host attached to an ADB forward. The script restores the forward
when the same tablet reconnects. Use a 2048×1536 virtual display
for the native Mi Pad profile. USB defaults to 2048×1536 and 30 Mbps.

On the tablet, tap to click, drag with one finger, scroll with two fingers
and tap with two fingers to right-click. Tap **Keyboard** for the Android
keyboard. Mac Accessibility permission for the capture host is required
for remote input.

## Encrypted Wi-Fi

Stream over USB once to pair the tablet. On the Mac, stop the USB host and
start the Wi-Fi host. Connect both devices to the same reachable network.

```sh
bash android/stream.sh wifi --display 3 --fps 60 --scale 1
```

In the Android viewer, tap **Wi-Fi** and confirm the Mac's address. The
viewer saves the address and authenticates with the key received over USB.
The host listens on TCP port 19780. Tap **USB** in the viewer to switch back
and run the USB host again.

Wi-Fi defaults to 1600×1200 and 16 Mbps. Pass a bitrate from 12000 through
20000 as the first argument after `wifi` to override it.

For a reproducible motion test, run `swift tools/benchmark-pattern.swift
'Name of virtual display'` in another terminal. Use `adb -d logcat -s
RePadoMacBench:I` to see per-second rendered FPS and stream bitrate.
`render_ms` measures time from receipt and decryption of the compressed
sample to its Android render timestamp.

Stop the host with Ctrl-C. The USB launcher removes its ADB forward on exit.
