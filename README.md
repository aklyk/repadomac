<h1><img src="assets/repadomac/mac.png" alt="RePadoMac icon" width="64" align="absmiddle"> RePadoMac</h1>

Use a jailbroken iPad or a Xiaomi Mi Pad 1 to mirror your Mac, extend its
desktop, or control it by touch. One Mac app can stream to several tablets
at once over USB and encrypted Wi-Fi.

## Get started

1. [Install RePadoMac on a Mac](#mac-app) running macOS 14 or later.
2. Install the viewer for your tablet.

   | Tablet | Requirements | Guide |
   | --- | --- | --- |
   | iPad mini 1 and other ARMv7 iPads | Jailbroken iOS 6 | [Install the iPad app](#ipad-app) |
   | Xiaomi Mi Pad 1 | Android 8 or later and USB debugging. Tested on Android 9. | [Install the Android app](android/README.md#set-up-the-mac-and-tablet) |

3. [Connect the tablet by USB](#first-connection). RePadoMac mirrors the
   main Mac screen on the first connection. To add desktop space, set up
   a [virtual display](#extend-your-desktop).

[Controls](#controls) · [Multiple tablets](#connect-multiple-tablets) · [Bitrate](#connection-settings) · [Measured performance](#measured-ipad-performance)

## Screenshots

![An iPad mini used as a second display beside a MacBook Pro](assets/repadomac/screenshots/repadomac-setup.png)

| Mac window | Menu bar panel |
| --- | --- |
| <img src="assets/repadomac/screenshots/repadomac-mac-window.png" width="640" alt="RePadoMac Mac window with the built-in display selected and the Add a virtual display button"> | <img src="assets/repadomac/screenshots/repadomac-menu-bar.png" width="250" alt="RePadoMac menu bar panel with the iPad battery and virtual display selected"> |

## Build and install

Clone `https://github.com/aklyk/repadomac.git` and run the commands below
from its root.

### Mac app

With Xcode installed, build and copy the app to Applications.

```sh
./package.sh --adhoc --native
ditto build/RePadoMac.app /Applications/RePadoMac.app
```

Omit `--native` to build for both Intel and Apple Silicon. Open RePadoMac
from Applications. If macOS prompts, approve the locally signed app in
Privacy & Security. Grant Screen Recording for video and Accessibility
for touch, gestures and keyboard control.

When upgrading from 0.4.0, quit the old `iPadScreen H.264.app` and move it
out of Applications before copying the new bundle.

If touch stops working after an update, click **Open Accessibility
Settings…** in the Mac app. Remove the existing RePadoMac entry with **−**,
then use **+** to add it back from Applications and turn access on.

### iPad app

The iPad build needs an iPhoneOS 6.1 SDK and an Xcode toolchain that provides
`xcrun -f ld-classic`. The Mac uses `iproxy` for USB pairing and
`idevice_id` to find attached iPads. Use `ldid` to sign the iPad executable.

```sh
brew install libusbmuxd libimobiledevice ldid
tools/build-ios.sh /path/to/iPhoneOS6.1.sdk
ldid -S build/ios/RePadoMac.app/iPadScreenH264
tools/package-ios.sh build/ios/RePadoMac.app
```

Install the generated `build/release/RePadoMac-*-iphoneos-arm.deb` on the
jailbroken iPad with your package manager or `dpkg -i` over SSH. If the icon
needs refreshing, run `su mobile -c /usr/bin/uicache` on the iPad.

### Android app

Follow the [Mi Pad setup guide](android/README.md#set-up-the-mac-and-tablet)
to install ADB and build the APK.

## First connection

1. Open RePadoMac on the Mac. Select **H.264** and **USB first**, then click
   **Start** if the stream is stopped.
2. Open RePadoMac on the tablet and connect a USB data cable. The tablet
   shows the main Mac screen, and the Mac shows **Wi-Fi paired**.
3. For wireless use, put the Mac and tablet on the same reachable network
   and unplug the cable. With **USB first** enabled, the tablet returns
   to USB when you reconnect it.

Select **Wi-Fi** on the Mac to stay wireless with the cable attached.
If discovery fails, enter the Mac's IP address in the tablet settings.

### Connect multiple tablets

Open the viewer on each tablet and pair it once over USB. Tablets can use
USB and Wi-Fi at the same time. Each tablet remembers its own display and
bitrate. Several tablets can mirror the same screen or show different
displays.

When several tablets are connected, use **Tablet** in the Mac app to select
whose display, connection and bitrate settings you want to edit. You can
also switch displays from the radial menu on each tablet.

### Extend your desktop

Click **Add a virtual display…** under **Display source** at any time.
With BetterDisplay installed, RePadoMac creates a 4:3 HiDPI screen and uses
it for the selected tablet. You can also create a screen before connecting
a tablet and choose it later. The
[BetterDisplay setup guide](assets/repadomac/Extend-your-desktop.pdf) covers
installation and manual setup.

The new screen starts with a 1024×768-point desktop. At 100% resolution
scale it can fill the iPad mini's 1024×768 panel and the Mi Pad's
2048×1536 panel over USB.

Open **Text and window size…** under **Display source** to compare larger
text, a balanced layout and more room for windows. Click a preview to apply
that mode when it is available for the selected BetterDisplay virtual screen.

To delete a connected BetterDisplay virtual screen, open **Remove…** beside
**Add a virtual display…**, choose the screen by name and confirm. Tablets
using that screen return to the main Mac display.

| Add a virtual display | Choose the size of text and windows |
| --- | --- |
| <img src="assets/repadomac/screenshots/repadomac-add-display.png" width="520" alt="The RePadoMac window showing a newly created virtual display and the Add a virtual display button"> | <img src="assets/repadomac/screenshots/repadomac-text-size.png" width="520" alt="Three clickable previews for larger text, a balanced layout and more room for windows"> |

### Resume after sleep or lock

Streaming resumes when the Mac is awake and unlocked and the selected
display is available. If a saved display is unavailable, the tablet waits
for it to return. Tap **Open Mac Screen** to switch to the main display.

## Controls

These controls are shown for iPad. See the [Android controls](android/README.md#displays-and-controls)
for the Mi Pad.

Swipe inward from the left or right edge, slide to a menu sector, and release.
Return to the centre before releasing to cancel. Both edges offer the same
controls for screen selection, Region Zoom, keyboard, extra keys, settings and
disconnecting or reconnecting.

With a MacBook and one virtual display, the display sector switches directly
to the other screen. With two physical screens, keep moving past **Displays**
and release over the screen you want. Release on **Displays** to return to the
last physical screen you selected. The main screen is the default for this
shortcut. An extended display, when available, appears on the same arc.

| Gesture | Mac action |
| --- | --- |
| Tap, double-tap or drag | Pointer and primary click |
| Two-finger tap or one-finger hold | Right-click |
| Two-finger drag | Scroll |
| Two-finger pinch | Command-scroll |
| Three fingers up / down | Mission Control / Launchpad, where available |
| Three fingers left / right | Switch Spaces |
| Four-finger spread | Show Desktop |

On the iPad, open **Settings → Scrolling…** to set two-finger scroll sensitivity
from 5% to 100% (40% by default). **Scroll acceleration** is off by default.
Enable it to make faster swipes move the page farther. The iPad saves both
settings and applies changes immediately.

### Region Zoom

Pick the magnifying glass and drag a rectangle on the picture. The rest of
the picture dims while you select. Release to fit the selected area to the iPad
screen while keeping its proportions. A tap or a small rectangle cancels the
selection.

The iPad zooms immediately. When the Mac display has more pixels than the
video stream, the Mac then captures the selected region for sharper text
at the current stream size. This works with built-in and virtual displays.

Touch input maps to the corresponding part of the Mac display while zoomed.
Clicking, scrolling and opening the keyboard or radial menu keep the zoom
active. Choose the magnifying glass with a minus sign to reset immediately.
Changing the streamed display or using a gesture for Mission Control,
Launchpad, Spaces, or Show Desktop also resets the zoom.

### Keyboard and extra keys

Tap a supported Mac text field to open the iPad keyboard. If the field is
covered, the iPad pans the picture to bring it above the keyboard and extra
keys. Taps continue to reach the corresponding point on the Mac. The picture
returns to its original position when the keyboard closes.

If an app does not automatically open the keyboard, tap the field and choose
**Keyboard** in the radial menu. RePadoMac uses the last tap as its fallback
position. Before the first tap, it can use the Mac pointer on the streamed
display.

**Show extra keys with keyboard** is enabled by default in the iPad settings.
You can turn it off and use the radial menu to open or close the panel
independently. Tap Cmd, Option, Control or Shift again to release a latched
modifier.

**Sync text clipboard** in the Mac window or menu bar controls sharing of plain
text up to 128 KiB.

### System audio

**Stream system audio** is off by default. Change it in the Mac window, the Mac
menu bar panel, or the iPad settings. The Mac saves the choice and synchronizes
it with the connected iPad. Audio plays through the usual Mac output and on
the iPad. Video stays connected when you change the setting.

The stream uses 24 kHz, 16-bit mono PCM. The iPad buffers a short run of audio
samples for playback and uses their capture timing to present video. The Mac
captures audio only while the setting is enabled and a compatible iPad is
connected.

### Brightness

Open **Settings → Brightness → Sync brightness** on the iPad and choose
**Off** (the default), **Extended display**, **Mirror**, or **Both modes**.
RePadoMac follows the brightness of the built-in MacBook panel in either
mode. On exit or disconnect it restores the earlier iPad brightness, unless
you changed it on the iPad.

**Calibration → Match current levels** saves a calibration point after you
adjust both screens by eye. Turn sync off while adjusting them. **Reset
match** returns to matching the two brightness sliders by percentage. The
controls are available for native H.264 over USB or encrypted Wi-Fi.

## Connection settings

Choose an available preset on the Mac or in the tablet's **USB bitrate**
or **Wi-Fi bitrate** row. Changes apply while streaming and appear on both
devices. USB and Wi-Fi presets are saved separately for each tablet.

### iPad

| Link | Default FPS limit | Default bitrate | Bitrate presets |
| --- | ---: | ---: | --- |
| USB | 60 | 4 Mbps | 1.5, 2.6, 4, 6, 8, 12 Mbps |
| Wi-Fi | 30 | 2.6 Mbps | 0.8, 1.5, 2.6, 3.2, 4, 6, 8, 12 Mbps |

Both links offer FPS limits of 15, 24, 30, 45 and 60. The iPad's settings
panel shows rendered FPS and decode time.

### Xiaomi Mi Pad 1

USB streams at a target of 30 Mbps with frames up to 2048×1536. Wi-Fi offers
12, 16 and 20 Mbps with frames up to 1600×1200. See the [Android guide](android/README.md)
for connection controls and performance.

## Measured iPad performance

Tested on an iPad mini 1 LTE (iPad2,7) with iOS 6.1.3 and an Intel MacBook Pro
with macOS Sequoia.

| Source over USB | Video resolution | Median rendered FPS |
| --- | ---: | ---: |
| BetterDisplay virtual screen | 1024×768 | 60 |
| Built-in MacBook screen | 1024×640 | 60 |

A follow-up USB run showed the full 1024×768 virtual display at a median
of 59 FPS with zero decode errors.

Switching sources took **0.35–0.49 seconds** from lifting a finger in the menu
to the first new frame on the iPad in USB and Wi-Fi tests. The Mac scales the
captured MacBook image for transmission, preserving its 16:10 aspect ratio.
Static content produces fewer frames.

See the [Mi Pad measurements](android/README.md#measure-performance) for Android.

## Wire protocol

<details>
<summary>H.264 transport and control records</summary>

The H.264 host captures with ScreenCaptureKit and encodes with VideoToolbox.
The iOS 6 client displays hardware-decoded NV12 frames through OpenGL ES. The
transport uses type-and-length records. The key exchanged during USB pairing
authenticates Wi-Fi connections. Wireless records are encrypted and
authenticated with AES-CBC and HMAC-SHA256.

- **Audio.** The iPad sends an empty `a` record to request the current audio
  setting. The Mac replies with one byte, and the iPad can send that record
  to change the setting. `U` carries a 32-bit big-endian capture timestamp
  followed by signed 16-bit little-endian mono PCM at 24 kHz. Timed video uses
  `v` with the same sequence and flags as `V`, then a 32-bit timestamp before
  the H.264 bytes. Both timestamps count 24 kHz ticks from the capture clock.
- **Keyboard focus.** After the extension handshake, an `f` reply can include
  the editable region or pointer location as normalized display coordinates.
  Earlier H.264 versions continue to use the original video and focus records.
- **Scrolling.** In the `c` capabilities reply, bit 1 of the flags byte
  advertises support for scroll phases. The `W` record contains two signed
  16-bit deltas (horizontal and vertical) followed by two unsigned 16-bit
  normalized coordinates, all big-endian. With phase support it appends
  one byte (1 for begin, 2 for change, 4 for end, 8 for cancel). Older peers
  use the eight-byte record.
- **Region Zoom.** In the `c` reply, bit 2 advertises support for capturing
  regions. The iPad sends `z` with four big-endian unsigned 16-bit normalized
  edges in left, top, right, bottom order. An empty record restores the full
  display. A cropped `V` or `v` frame sets bit 1 in the frame flags and
  appends the same eight bytes to the video header before the H.264 data.
- **Brightness.** The iPad sends an `l` record with a one-byte mode mask.
  Bit 0 enables the extended display and bit 1 enables mirroring. An empty
  request asks for a one-time reading for calibration. The reply contains a
  mode byte and a big-endian 16-bit level from 0 to 10,000. Mode values are
  0 for other displays, 1 for the extended display, and 2 for mirroring. The
  high bit marks a one-time reply. A level of `0xffff` indicates an unavailable
  level or a mode outside the subscription.
- **Bitrate.** The tablet sends an empty `b` record after negotiating
  controls. The Mac replies with the active link (0 for USB or 1 for Wi-Fi),
  the confirmed bitrate and any selectable presets. Bitrates are unsigned,
  big-endian 16-bit values in kbps. To request a change, the tablet sends
  the link byte and a preset. The Mac confirms the applied value in its reply.
- **Saved display.** Bit 4 in the `d` flags indicates that the tablet's last
  display is unavailable. The tablet can send `d` with a single byte of
  value 2 to open the main Mac screen.

Wi-Fi advertises `_ips-h264._tcp` on TCP port 19778. Each wired tablet listens
on its own loopback port 19777. The Mac creates a local forward for each
attached device. **Forget** clears the selected tablet's pairing and
profiles, or all pairings when no tablet is connected. Reconnect over the
cable to pair again.
[Host transport](Sources/ipadscreen/H264Transport.swift) · [Packet framing and encryption](Sources/ipadscreen/H264Channel.swift)


</details>

## JPEG / Safari fallback

Select **JPEG / Safari** in the Mac app to stream through the older native
JPEG client or the Safari viewer. Use the Mac's address and viewer port
(default 8765) in Safari. Touch control, display switching and clipboard sync
are features of the native H.264 connection.

## Credits and license

Thanks to Fırat Demir for creating iPadScreen. [iPadScreen](https://github.com/demirfirat/ipadScreen)

RePadoMac is MIT-licensed. The JPEG fallback uses libjpeg-turbo and work from
the Independent JPEG Group. [MIT license](LICENSE) · [libjpeg-turbo notices](ios/vendor/libjpeg-turbo/LICENSE.md)
