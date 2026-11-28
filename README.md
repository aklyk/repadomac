<p align="center">
  <img src="assets/repadomac/mac.png" alt="RePadoMac icon" width="128">
</p>

# RePadoMac

**Turn a jailbroken iOS 6 iPad into a second Mac display you can control by touch.**

RePadoMac uses hardware H.264 decoding on the iPad. Extend your Mac desktop
onto the tablet, or use the same tablet to view and control the MacBook screen
from across the room.

- **60 FPS over USB.** Use a 1024×768 virtual display at the iPad mini's native resolution.
- **Automatic Wi-Fi fallback.** Pair once over USB. Unplugging the cable switches
  to encrypted Wi-Fi and applies its own FPS limit and bitrate. Plugging it back
  in returns to USB.
- **Switch screens from the iPad.** A swipe from the right edge opens the radial
  menu. Choose **MacBook** or **Virtual** to change sources in the same connection.
- **Touch and type on the Mac.** The native iPad keyboard opens when you tap a
  supported text field. The menu also opens it directly and provides an extra
  row of modifier, arrow, Esc and Tab keys.
- **Share text between devices.** Clipboard sync works in both directions and
  can be turned off in the Mac app.

[Build and install](#build-and-install) · [First connection](#first-connection) · [Controls](#controls)

## Measured performance

Tested on an iPad mini 1 LTE (iPad2,7) with iOS 6.1.3 and an Intel MacBook Pro
with macOS Sequoia.

| Source over USB | Video resolution | Median rendered FPS |
| --- | ---: | ---: |
| BetterDisplay virtual screen | 1024×768 | 60 |
| Built-in MacBook screen | 1024×640 | 60 |

Switching sources took **0.35–0.49 seconds** from lifting a finger in the menu
to the first new frame on the iPad in USB and Wi-Fi tests. The Mac scales the
captured MacBook image for transmission, preserving its 16:10 aspect ratio.
Static content produces fewer frames.

## Requirements

- A Mac running macOS 14 or later and a jailbroken ARMv7 iPad running iOS 6.
- Screen Recording permission on the Mac for capture, plus Accessibility
  permission for touch, gestures and keyboard control.
- A USB data cable and `iproxy` from Homebrew's `libusbmuxd` formula.
- A virtual display app such as BetterDisplay for an extended desktop.
  [BetterDisplay](https://betterdisplay.pro/)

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

1. In BetterDisplay, connect a **1024×768, 60 Hz** virtual display and set it to
   **Extended display** in macOS Displays settings.
2. In the Mac app, select **H.264**, **USB first** and the virtual screen under
   **Mirrored display**. Start streaming.
3. Open the iPad app and connect the cable. The Mac shows **Wi-Fi paired**
   after the first USB pairing. Both devices need to be on a network that
   lets them reach each other for wireless streaming.

Select **Wi-Fi** to stay wireless while the cable is connected. If Bonjour
doesn't find the Mac, enter its IP address in the iPad settings.

## Controls

Swipe inward from the right edge, slide to a radial menu sector, then release.
Return to the centre before releasing to cancel. The menu holds screen
selection, keyboard, extra keys, settings and disconnect/reconnect.

| Gesture | Mac action |
| --- | --- |
| Tap, double-tap or drag | Pointer and primary click |
| Two-finger tap or one-finger hold | Right-click |
| Two-finger drag | Scroll |
| Two-finger pinch | Command-scroll |
| Three fingers up / down | Mission Control / Launchpad, where available |
| Three fingers left / right | Switch Spaces |
| Four-finger spread | Show Desktop |

The extra keys panel supports latched Cmd, Option, Control and Shift. Tap a
modifier again to release it. The panel hides with the keyboard and can also
be opened on its own. **Sync text clipboard** in the Mac window or menu bar
controls sharing of plain text up to 128 KiB.

## Connection settings

| Link | Default FPS limit | Default bitrate | Bitrate presets |
| --- | ---: | ---: | --- |
| USB | 60 | 4 Mbps | 1.5, 2.6, 4, 6, 8, 12 Mbps |
| Wi-Fi | 30 | 2.6 Mbps | 0.8, 1.5, 2.6, 3.2, 4, 6, 8, 12 Mbps |

Both links offer FPS limits of 15, 24, 30, 45 and 60. Bitrates are average
encoder targets and can be adjusted while streaming. The iPad settings panel
shows rendered FPS, decode time and the active connection.

## Wire protocol

The H.264 host captures with ScreenCaptureKit and encodes with VideoToolbox.
The iOS 6 client displays hardware-decoded NV12 frames through OpenGL ES. The
transport uses type-and-length records, with a one-time USB pairing key
authenticating Wi-Fi connections. Wireless video, input and clipboard records
are encrypted and authenticated with AES-CBC and HMAC-SHA256.

Wi-Fi advertises `_ips-h264._tcp` on TCP port 19778. The USB tunnel binds to
loopback on port 19777. The Mac's **Forget** button clears wireless pairing.
Reconnect over the cable to pair again.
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
