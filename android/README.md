# RePadoMac Android USB prototype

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
adb -d forward --no-rebind tcp:19779 tcp:19777
swift run -c release ipadscreen --list
swift run -c release ipadscreen --android-usb 19779 1600x1200 12000 --display 3 --fps 60 --scale 1
```

Replace `3` with the index of your 4:3 virtual display. The CLI starts a
headless host attached to the ADB forward. A 2048×1536 virtual display is
large enough for every test size. The arguments to `--android-usb` are the
local port, maximum stream dimensions and target bitrate in kbps.

For a reproducible motion test, run `swift tools/benchmark-pattern.swift
'Name of virtual display'` in another terminal. Use `adb -d logcat -s
RePadoMacBench:I` to see per-second rendered FPS and stream bitrate.
`render_ms` measures time from receipt of the compressed sample to its
Android render timestamp.

Stop the host and remove the test forward with
`adb -d forward --remove tcp:19779`.
