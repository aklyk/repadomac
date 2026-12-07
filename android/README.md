# RePadoMac for Xiaomi Mi Pad 1

Use the Mi Pad as an extended Mac display or mirror a connected screen. The
Android app was tested on a Xiaomi Mi Pad 1 (Tegra K1) running Android 9. It
requires Android 8 or later and uses the tablet's hardware H.264 decoder.

## Set up the Mac and tablet

1. Build the [Mac app](../README.md#mac-app) and grant it Screen Recording
   and Accessibility permissions. Install Android SDK Platform Tools on the
   Mac so RePadoMac can use ADB for USB.
2. Enable **USB debugging** on the Mi Pad. Connect a data cable and authorize
   the Mac on the tablet.
3. Build and install the Android APK. The build uses Android SDK Platform 28,
   Build Tools 34.0.0, Platform Tools, and Java. On macOS, the script uses a
   local JDK 8 for javac when available. Set `JAVAC` to choose another compiler.

   ```sh
   bash android/build.sh /path/to/android/sdk
   adb -d install -r build/android/RePadoMac-Android.apk
   ```

4. Open RePadoMac on both devices. In the Mac app, choose **H.264** and start
   streaming. Connect the tablet over USB with USB debugging enabled.
   The first USB connection pairs the tablet for Wi-Fi and mirrors the main
   Mac screen.

The same Mac app can stream to Android and iPad at the same time. Choose
the connected tablet under **Tablet** on the Mac to edit that stream's
display, connection or bitrate.

Leave both devices on the same reachable network for automatic fallback to
encrypted Wi-Fi. Connect the cable again to return to USB. On the tablet,
open **Settings** from either edge menu to switch between **USB first** and
**Wi-Fi only**. The line under the selector shows the active link and video
resolution. **Reconnect** retries the existing connection. Use **Mac
address** if the paired Mac cannot be found automatically.

| Connection | Maximum video size | Bitrate setting |
| --- | ---: | ---: |
| USB | 2048×1536 | 30 Mbps |
| Wi-Fi | 1600×1200 | 12, 16, or 20 Mbps |

Both links use the Mac's selected FPS limit. Actual frame size preserves the
source's proportions. Open **Wi-Fi bitrate** on the tablet or use the Mac
picker to change the bitrate during a stream. The applied preset appears on
both devices and is saved for that tablet. Wi-Fi frame rate depends on local
network conditions.

## Displays and controls

For more desktop space, use
**Add a virtual display for extended screen** in the Mac app and configure a
2048×1536 virtual display. Select any available display on the Mac or from
either tablet edge. Each tablet remembers its last source. If that display
temporarily disappears, wait for it to return or tap **Open Mac Screen**.

Swipe inward from the left or right edge to open the radial menu. Slide
through **Displays** to a numbered display and release to select it. Release
on the **Displays** sector itself to return to the last physical display
when the numbered arc is available.

The magnifying glass opens **Region Zoom**. Drag a rectangle to fill the
available viewport with that area while preserving its proportions. A tap
or a tiny rectangle cancels selection. Tap the reset icon in the radial
menu to restore the full view. The zoom also resets when changing sources
or using a gesture for Mission Control, Launchpad, Spaces or Show Desktop.

| Gesture | Mac action |
| --- | --- |
| Tap, double-tap or drag | Primary click and pointer |
| Two-finger tap or one-finger hold | Right-click |
| Two-finger drag | Scroll |
| Two-finger pinch | Command-scroll |
| Three fingers up / down | Mission Control / Launchpad, where available |
| Three fingers left / right | Switch Spaces |
| Four-finger spread | Show Desktop |

**Settings → Scrolling** adjusts sensitivity and scroll acceleration.
Tap a supported text field to show the Android keyboard, or open
**Keyboard** in the radial menu. The video pans if the keyboard or the
extra keys cover the field. Turn off **Extra keys with keyboard** to
control the extra keys independently through the radial menu.

**Stream system audio** starts off and can be changed on either device
during playback. **Sync brightness** follows the built-in MacBook panel
and lets you match its level to the Mi Pad by eye. Use **Sync text
clipboard** on the Mac for plain-text sharing. The Mac menu bar can show
the tablet's battery, external-power indicator and optional percentage.

## Measure performance

Use `swift tools/benchmark-pattern.swift 'Name of virtual display'` for a
repeatable moving image. View decoder FPS and received bitrate with
`adb -d logcat -s RePadoMacBench:I`. The settings panel shows FPS while
the video is moving. Use SurfaceFlinger presentation timestamps to measure
the actual panel rate.

On a Mi Pad running Android 9, the panel displayed the following rates
during 12-second animation runs with audio off and a 60 FPS target.
The Wi-Fi run used the 16 Mbps setting on a 2.4 GHz network.

| Connection | Video size | Panel FPS |
| --- | ---: | ---: |
| USB, version 0.5 | 2048×1536 | 50.5 |
| USB, version 0.6 | 2048×1536 | 55.3 |
| Wi-Fi, version 0.6 | 1600×1200 | 35.8 |
