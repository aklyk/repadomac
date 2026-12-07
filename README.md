<h1><img src="assets/repadomac/mac.png" alt="RePadoMac icon" width="64" align="absmiddle"> RePadoMac</h1>

**Turn a jailbroken iOS 6 iPad or a Xiaomi Mi Pad 1 into a second Mac display you can control by touch.**

RePadoMac uses hardware H.264 decoding on the iPad. Extend your Mac desktop
onto the tablet, or use the same tablet to view and control the MacBook screen
from across the room.

The [Android setup guide](android/README.md) covers the Xiaomi Mi Pad 1.
Choose the tablet in the same Mac app to use USB or encrypted Wi-Fi.

- **Up to 60 FPS over USB.** Use a 1024×768 virtual display at the iPad mini's native resolution.
- **Automatic Wi-Fi fallback.** Pair once over USB. Unplugging the cable switches
  to encrypted Wi-Fi and applies its own FPS limit and bitrate. Plugging it back
  in returns to USB.
- **Mirror or extend your desktop.** RePadoMac mirrors the main Mac screen when
  you're setting up with one screen. Add a virtual display for an extended
  desktop, or switch between connected screens from the iPad.
- **Zoom into a region.** Choose the magnifying glass and drag a rectangle on the
  iPad. Touch continues to control the corresponding part of the Mac display.
- **Adjust two-finger scrolling.** Set scroll sensitivity and optional
  acceleration on the iPad.
- **Touch and type on the Mac.** The native iPad keyboard opens when you tap a
  supported text field. If a field would be covered, the iPad pans the video
  just enough to keep it visible. The menu also opens the keyboard directly.
- **Stream Mac system audio.** Turn sound on or off from either device over
  USB or encrypted Wi-Fi during an active session.
- **Follow MacBook brightness.** Sync the iPad backlight in extended or mirror
  mode, with an optional calibration to match how the panels look.
- **Share text between devices.** Clipboard sync works in both directions and
  can be turned off in the Mac app.
- **See iPad battery status in the Mac menu bar.** The tablet icon shows the
  battery level and a lightning bolt when connected to power. Click the icon
  and turn on **Show iPad Battery Percentage** to display the number. The
  percentage is off by default.

[Screenshots](#screenshots) · [Build and install](#build-and-install) · [First connection](#first-connection) · [Controls](#controls) · [Region Zoom](#region-zoom) · [System audio](#system-audio) · [Brightness](#brightness)

## Screenshots

![An iPad mini used as a second display beside a MacBook Pro](assets/repadomac/screenshots/repadomac-setup.png)

| Mac window | Menu bar panel |
| --- | --- |
| <img src="assets/repadomac/screenshots/repadomac-mac-window.png" width="640" alt="RePadoMac Mac window with the built-in display selected and the Add a virtual display button"> | <img src="assets/repadomac/screenshots/repadomac-menu-bar.png" width="250" alt="RePadoMac menu bar panel with the iPad battery and virtual display selected"> |

## Measured performance

Tested on an iPad mini 1 LTE (iPad2,7) with iOS 6.1.3 and an Intel MacBook Pro
with macOS Sequoia.

| Source over USB | Video resolution | Median rendered FPS |
| --- | ---: | ---: |
| BetterDisplay virtual screen | 1024×768 | 60 |
| Built-in MacBook screen | 1024×640 | 60 |

A follow-up USB run with the current viewer showed the full 1024×768 virtual
display at a median of 59 FPS with zero decode errors.

Switching sources took **0.35–0.49 seconds** from lifting a finger in the menu
to the first new frame on the iPad in USB and Wi-Fi tests. The Mac scales the
captured MacBook image for transmission, preserving its 16:10 aspect ratio.
Static content produces fewer frames.

## Requirements

- A Mac running macOS 14 or later and a jailbroken ARMv7 iPad running iOS 6.
- Screen Recording permission on the Mac for capture, plus Accessibility
  permission for touch, gestures and keyboard control.
- A USB data cable and `iproxy` from Homebrew's `libusbmuxd` formula.
- For an extended desktop, a virtual display app such as
  [BetterDisplay](https://betterdisplay.pro/).

## Build and install

Clone `https://github.com/aklyk/repadomac.git` and run the commands from its root.
The source builds use Xcode. The iPad build also needs an iPhoneOS 6.1 SDK and
an Xcode toolchain that provides `xcrun -f ld-classic`.

### Mac app

```sh
brew install libusbmuxd
brew install --cask betterdisplay
./package.sh --adhoc --native
ditto build/RePadoMac.app /Applications/RePadoMac.app
```

Omit `--native` for a universal Intel and Apple Silicon build. Open
**RePadoMac** from Applications. Approve the locally signed build in
Privacy & Security if macOS prompts, then grant the permissions above.
When upgrading from 0.4.0, quit the old `iPadScreen H.264.app` and move it out
of Applications before copying the new bundle.

If macOS blocks touch input after an update, click **Open Accessibility
Settings…** in the RePadoMac window or menu bar panel. In Accessibility,
select the existing RePadoMac entry and remove it with **−**. Then use **+**
to add RePadoMac from **Applications** and turn access on.

### iPad app

```sh
brew install ldid
tools/build-ios.sh /path/to/iPhoneOS6.1.sdk
ldid -S build/ios/RePadoMac.app/iPadScreenH264
tools/package-ios.sh build/ios/RePadoMac.app
```

Install the generated `build/release/RePadoMac-*-iphoneos-arm.deb` on the
jailbroken iPad with your package manager or `dpkg -i` over SSH. If the icon
needs refreshing, run `su mobile -c /usr/bin/uicache` on the iPad. Open
**RePadoMac** on its Home Screen.

## First connection

1. In the Mac app, select **H.264** and **USB first**. Start streaming.
2. Open RePadoMac on a tablet and connect its USB cable. Pair each tablet
   this way once to use encrypted Wi-Fi. Both devices need to be on a network
   that lets them reach each other for wireless streaming.

One Mac app can stream to multiple iPads and Android tablets at the same
time over USB or encrypted Wi-Fi. When several are connected, the Mac's
**Tablet** picker selects whose display, connection and bitrate settings
you want to edit. Each tablet can display a different screen, or several
can mirror the same screen. Each stream has its own encoder and bandwidth.

The first USB connection mirrors the main Mac screen. Each tablet remembers
its last selected screen and can switch between all available displays.
When no virtual display is available, **Add a virtual display…** opens the
[BetterDisplay setup guide](assets/repadomac/Extend-your-desktop.pdf).

Select **Wi-Fi** to stay wireless while the cable is connected. If Bonjour
doesn't find the Mac, enter its IP address in the iPad settings.

After the Mac sleeps or locks, the iPad shows a waiting message. Streaming
resumes automatically when the Mac is awake and unlocked and the selected
display is available. If the tablet's saved display is unavailable,
RePadoMac waits for it to return. Tap **Open Mac Screen** to switch to
the main display immediately.

## Controls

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

| Link | Default FPS limit | Default bitrate | Bitrate presets |
| --- | ---: | ---: | --- |
| USB | 60 | 4 Mbps | 1.5, 2.6, 4, 6, 8, 12 Mbps |
| Wi-Fi | 30 | 2.6 Mbps | 0.8, 1.5, 2.6, 3.2, 4, 6, 8, 12 Mbps |

Both links offer FPS limits of 15, 24, 30, 45 and 60. Change the encoder's
target bitrate on the Mac or tap **USB bitrate** or **Wi-Fi bitrate** in the
tablet's settings. Changes apply while streaming and appear on both devices.
RePadoMac saves the USB and Wi-Fi presets separately for each tablet.
The iPad settings panel also shows rendered FPS and decode time.

## Wire protocol

The H.264 host captures with ScreenCaptureKit and encodes with VideoToolbox.
The iOS 6 client displays hardware-decoded NV12 frames through OpenGL ES. The
transport uses type-and-length records, with a one-time USB pairing key
authenticating Wi-Fi connections. Wireless records are encrypted and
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

## JPEG / Safari fallback

Select **JPEG / Safari** in the Mac app to stream through the older native
JPEG client or the Safari viewer. Use the Mac's address and viewer port
(default 8765) in Safari. Touch control, display switching and clipboard sync
are features of the native H.264 connection.

## Credits and license

Thanks to Fırat Demir for creating iPadScreen. [iPadScreen](https://github.com/demirfirat/ipadScreen)

RePadoMac is MIT-licensed. The JPEG fallback uses libjpeg-turbo and work from
the Independent JPEG Group. [MIT license](LICENSE) · [libjpeg-turbo notices](ios/vendor/libjpeg-turbo/LICENSE.md)
