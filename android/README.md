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

4. Open RePadoMac on both devices. In the Mac app, choose **H.264**, select
   **Android** under **Tablet**, then choose **USB first** and start streaming.
   The first USB connection pairs the tablet for Wi-Fi.

Leave both devices on the same reachable network for automatic fallback to
encrypted Wi-Fi. Connect the cable again to return to USB. Use **Wi-Fi only**
in **Connection** on either device to stay on Wi-Fi with the cable attached.
If the Mac's address changes and automatic discovery is unavailable, you can
enter it under **Connection → Mac address** on the tablet.

| Connection | Maximum video size | Bitrate setting |
| --- | ---: | ---: |
| USB | 2048×1536 | 30 Mbps |
| Wi-Fi | 1600×1200 | 12, 16, or 20 Mbps in the Mac app |

Both links use the Mac's selected FPS limit. Actual frame size preserves the
source's proportions. Wi-Fi frame rate depends on local network conditions.

## Displays and controls

With one screen, the tablet mirrors it. For more desktop space, use
**Add a virtual display for extended screen** in the Mac app and configure a
2048×1536 virtual display. Select a display on the Mac or from either
tablet edge. The app waits for the selected source to return after the Mac
locks, sleeps, or temporarily loses that display.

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
extra keys cover the field. Turn off **Show extra keys with keyboard** to
control the extra keys independently through the radial menu.

**Stream system audio** starts off and can be changed on either device
during playback. **Sync brightness** follows the built-in MacBook panel
and lets you match its level to the Mi Pad by eye. Use **Sync text
clipboard** on the Mac for plain-text sharing. The Mac menu bar can show
the tablet's battery, external-power indicator and optional percentage.

## Measure performance

Use `swift tools/benchmark-pattern.swift 'Name of virtual display'` for a
repeatable moving image. View decoder FPS and received bitrate with
`adb -d logcat -s RePadoMacBench:I`. The app's FPS counter measures codec
render callbacks. Use SurfaceFlinger presentation timestamps to measure
the actual panel rate.

On the Mi Pad running Android 9, a 12-second animation at a 60 FPS target
produced the following rates on the panel. The Wi-Fi run used a 16 Mbps
setting on a 2.4 GHz network.

| Connection | Audio off | PCM audio on |
| --- | ---: | ---: |
| USB, 2048×1536 | 51.3 FPS | 46.9 FPS |
| Wi-Fi, 1600×1200 | 31.4 FPS | 31.3 FPS |
