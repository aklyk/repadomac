# RePadoMac

Use a jailbroken iOS 6 iPad as a second display and touch controller for your
Mac. RePadoMac is a fork of [iPadScreen](https://github.com/demirfirat/ipadScreen).

- Hardware H.264 decoding on ARMv7, with **60 FPS at 1024×768** measured over USB.
- USB first with paired, encrypted Wi-Fi fallback and separate frame rate and
  bitrate settings for each connection.
- Switch between the MacBook screen and the virtual display from the iPad.
- Touch gestures, native iPad keyboard, shortcut keys and optional text clipboard sync.

Tested on an iPad mini 1 LTE (iPad2,7) with iOS 6.1.3 and an Intel MacBook Pro
with macOS Sequoia. [Set up H.264](#h264-on-ios-6) or
[build the Mac and iPad apps](#build-and-install-h264).

## Original JPEG viewer

The original iPadScreen viewer supports the native JPEG client and Safari.

```
virtual display ──► ScreenCaptureKit ──► JPEG ──► TCP (Wi-Fi or USB)
                                                        │
      CALayer ◄── libjpeg-turbo (NEON) ◄────────────────┘
```

There are two ways to view the stream on the iPad:

- **Native app** (jailbroken iPad): decodes with libjpeg-turbo and draws
  straight to a CALayer. Full screen, no browser UI.
- **Safari**: open a URL, no install. The page is a single `<img>` tag fed by
  an MJPEG stream (`multipart/x-mixed-replace`) and runs no JavaScript, so it
  works even in iOS 6 Safari.

### JPEG quick start

Uses the prebuilt files from the
[upstream JPEG release](https://github.com/demirfirat/ipadScreen/releases/tag/v1.0.2).
Steps marked **(manual)** need a person at the Mac or the iPad; the rest are
commands. Each step ends with how to check it worked.

1. **Mac tools.**

   ```bash
   xcode-select --install            # skip if already installed
   brew install --cask betterdisplay
   brew install libimobiledevice     # provides iproxy, for USB mode
   ```

   Check: `which iproxy` prints a path.

2. **Virtual display (manual).** Open BetterDisplay, create a new virtual
   screen with a **4:3** aspect ratio, turn on **Connect this virtual
   screen**, and in System Settings › Displays set it to **Extended display**
   (not mirroring). See [Virtual display](#virtual-display).

   Check: System Settings › Displays lists it as a separate display.

3. **Mac app.**

   ```bash
   curl -LO https://github.com/demirfirat/ipadScreen/releases/latest/download/iPadScreen-1.0.2-macOS.zip
   ditto -x -k iPadScreen-1.0.2-macOS.zip /Applications
   open /Applications/iPadScreen.app
   ```

   The app isn't notarized. `curl` downloads aren't quarantined, so it opens
   directly; if you downloaded it with a browser and macOS blocks it, open
   System Settings › Privacy & Security and click **Open Anyway**.

4. **Screen Recording permission (manual).** Press **Start** in the app,
   allow iPadScreen in System Settings › Privacy & Security › Screen
   Recording, then relaunch the app when it asks.

   Check: after pressing **Start** the window shows it's running and a
   four-digit pairing code.

5. **iPad prerequisites (manual).** A jailbroken iPad (see
   [Requirements](#requirements)) with **OpenSSH** installed from Cydia, on
   the same network as the Mac. Its IP is under Settings › Wi-Fi › (i). The
   default SSH password is `alpine`; change it (see [Security](#security)).

6. **iPad app.**

   ```bash
   IPAD=192.168.1.50                 # your iPad's IP
   curl -LO https://github.com/demirfirat/ipadScreen/releases/latest/download/iPadScreen-1.0.2-iOS.deb
   scp -o HostKeyAlgorithms=+ssh-rsa -o PubkeyAcceptedAlgorithms=+ssh-rsa iPadScreen-1.0.2-iOS.deb root@$IPAD:/tmp/
   ssh -o HostKeyAlgorithms=+ssh-rsa -o PubkeyAcceptedAlgorithms=+ssh-rsa root@$IPAD \
     'dpkg -i /tmp/iPadScreen-1.0.2-iOS.deb && su mobile -c uicache'
   ```

   The `-o` options are needed because iOS's old OpenSSH only offers
   `ssh-rsa` keys. If `scp` fails with a connection error, add `-O`.

   Check: an **iPadScreen** icon appears on the home screen (if not, run
   `ssh ... root@$IPAD 'killall -9 SpringBoard'`).

7. **Connect (manual).** Plug the iPad into the Mac with a USB cable and open
   iPadScreen on the iPad. It pairs over the cable without a code.

   Check: the Mac window shows the connection as USB and the iPad shows the
   virtual display. From now on it also connects over Wi-Fi without the
   cable, on its own.

To build everything yourself instead, see [Mac app](#mac-app) and
[iPad app](#ipad-app).

## Performance

Measured on an iPad 2 (A5) with a 1024×768 stream:

| Viewer                          | Decode   | Frame rate |
|---------------------------------|----------|------------|
| Safari + MJPEG                  | —        | ~40 fps    |
| Native app + ImageIO            | ~54 ms   | ~23 fps    |
| Native app + libjpeg-turbo NEON | ~20 ms   | ~35 fps    |

Most of the gain comes from decoding with `JCS_EXT_BGRX`, which writes pixels
straight in CoreAnimation's native format and removes a full-frame copy.

Over Wi-Fi the iPad 2's single-antenna 802.11n saturates around 12 Mbps.
Past that point the bottleneck is decode speed, not bandwidth.

## Requirements

**Mac**

- Xcode Command Line Tools, only to build from source
  (`xcode-select --install`)
- macOS 14 or later, Intel or Apple Silicon (universal binary). Tested on
  an M1 Mac mini with macOS 26; older Intel Macs may encode more slowly.
- [BetterDisplay](https://betterdisplay.pro) to create the virtual display
  (`brew install --cask betterdisplay`). Creating a virtual screen is part of
  the free version.
- For USB mode: `brew install libimobiledevice`

**iPad**

- Safari mode: no jailbreak needed. Any device with a browser that can
  reach the Mac over the network (slower, Wi-Fi only).
- Native app: a jailbroken iPad with OpenSSH, iOS 6 or later, that can run
  32-bit (armv7) apps.

| Device                              | Native app                                         |
|-------------------------------------|----------------------------------------------------|
| iPad 2                              | Tested (iOS 6.1.3)                                 |
| iPad 3, iPad 4, iPad mini (1st gen) | Expected to work, untested. On the iPad 3 keep the virtual display at 1024×768; Retina resolution is heavy for its decoder |
| Same devices on iOS 7–9             | Probably works, untested                           |
| iPad Air, iPad mini 2/3 on iOS ≤ 10 | Should work in theory (32-bit apps still run), untested |
| Any iPad on iOS 11 or later         | No: 32-bit apps don't run                          |
| iPad (1st gen)                      | No: tops out at iOS 5.1.1. Use Safari mode         |
| iPhone / iPod touch                 | No: the app is built for iPad only. Use Safari mode |

## Mac app

```bash
./package.sh
cp -R build/iPadScreen.app /Applications/
```

The app isn't notarized, so a copy downloaded with a browser is blocked on
first launch: open System Settings › Privacy & Security and click **Open
Anyway**. Press **Start**, grant Screen Recording permission, and relaunch
when asked. macOS only applies the permission after a relaunch.

### Keeping the permission across rebuilds (optional)

The app is signed ad-hoc by default. macOS ties the Screen Recording
permission to an ad-hoc binary's hash, which changes on every build, so the
permission resets each time you rebuild. If you're developing, run this once:

```bash
./setup-signing.sh
```

It creates a self-signed code signing certificate in your login keychain and
asks for your password once. `package.sh` uses it automatically when it's
present. It only affects your machine; it doesn't help people you hand the
app to.

### Command line

```bash
./install-cli.sh          # links the binary into ~/.local/bin
ipadscreen --list         # list displays
ipadscreen --headless     # mirror without the UI
ipadscreen --help
```

Arguments passed on the command line are saved to the app's settings.

## Virtual display

In BetterDisplay create a new virtual screen with a **4:3** aspect ratio
(the iPad 2 panel is 1024×768), turn on **Connect this virtual screen**, and
set it to **Extended display** in System Settings › Displays, not mirroring.

The app picks the virtual display automatically. Lower resolutions make
everything on the iPad larger and also decode faster.

## iPad app

The app is built with [theos](https://theos.dev) against the iOS 6.1 SDK,
using the stock Apple clang that ships with the Command Line Tools. No old
Xcode or VM is needed.

### One-time setup

```bash
brew install ldid xz
git clone --recursive https://github.com/theos/theos.git ~/theos
echo 'export THEOS=~/theos' >> ~/.zshenv
```

theos's own installer refuses to run without a full Xcode, but theos itself
works fine with just the Command Line Tools, so clone it directly as above.

You also need a real `iPhoneOS6.1.sdk` in `~/theos/sdks/`. The SDKs from
`theos/sdks` start at 9.3, and the 9.3 one only has simulator `.tbd` stubs
that won't link for a device. This one comes from
[growtopiajaw/iPhoneOS-SDK](https://github.com/growtopiajaw/iPhoneOS-SDK)
(244 MB):

```bash
curl -L -o /tmp/iPhoneOS6.1.sdk.zip \
  https://github.com/growtopiajaw/iPhoneOS-SDK/releases/download/v1.0/iPhoneOS6.1.sdk.zip
shasum -a 256 /tmp/iPhoneOS6.1.sdk.zip
# expect 2696df17fc48e1b6ea3f7acd346b5f2356fb5c6cc60b0f3aaca0c24522d761de
unzip -q /tmp/iPhoneOS6.1.sdk.zip -d ~/theos/sdks/
ls ~/theos/sdks/iPhoneOS6.1.sdk/SDKSettings.plist   # should exist
```

### Build and install

```bash
cd ios
make package
IPAD=192.168.1.50                 # your iPad's IP
scp -o HostKeyAlgorithms=+ssh-rsa -o PubkeyAcceptedAlgorithms=+ssh-rsa packages/*.deb root@$IPAD:/tmp/
ssh -o HostKeyAlgorithms=+ssh-rsa -o PubkeyAcceptedAlgorithms=+ssh-rsa root@$IPAD 'dpkg -i /tmp/com.george.ipadscreen_*.deb && \
  chown -R mobile:mobile /Applications/IPadScreen.app && \
  su mobile -c uicache && killall -9 SpringBoard'
```

iOS 6's OpenSSH only offers `ssh-rsa` host keys, which modern OpenSSH
refuses, hence the `-o` options. To skip them, put this in `~/.ssh/config`:

```
Host 192.168.1.50
    HostKeyAlgorithms +ssh-rsa
    PubkeyAcceptedAlgorithms +ssh-rsa
```

`uicache` has to run as `mobile`; run as root it fails with "cannot open
cache file".

If the app closes right after you tap its icon, it crashed at launch
(`EXC_BAD_ACCESS` with `pc` at an invalid address in the crash log). Recent
Apple linkers emit a stub format (`__picsymbolstub5`, no lazy binding) that
iOS 6's dyld doesn't understand. The Makefile avoids this by linking with
`ld-classic` from the Command Line Tools (found with `xcrun -f ld-classic`).
If your toolchain has no `ld-classic`, install a `.deb` from the
[releases page](https://github.com/demirfirat/ipadScreen/releases) or build
with an older Command Line Tools / Xcode. You can check a build with
`otool -l IPadScreen | grep picsymbolstub`: it should say `__picsymbolstub4`.
Crash logs are in `/var/mobile/Library/Logs/CrashReporter/` on the iPad.

### Notes for iOS 6 builds

- **No ARC.** Modern Command Line Tools don't ship `libarclite_iphoneos.a`,
  which clang needs for old deployment targets, so memory is managed by hand.
- **Don't use `@available`.** It emits a call to
  `__availability_version_check`, which doesn't exist on iOS 6.
- **armv6 doesn't work** with modern clang; armv7 and later do.
- libjpeg-turbo is prebuilt in `ios/vendor/`. Rebuild it with
  `ios/vendor/build-libjpeg-turbo.sh`.

## Using it

1. Start the Mac app. It shows a four-digit **pairing code**.
2. On the iPad, open the native app. With a USB cable attached it connects
   over the cable and pairs itself, no code needed. Without one it falls
   back to Wi-Fi and asks for the code in a popup. Either way this happens
   once: after that the iPad is paired and connects over Wi-Fi on its own.

   Or go to `http://<mac-ip>:8765` in Safari and enter the code there. Use
   **Add to Home Screen** and launch from there to get rid of the toolbars.
3. Drag windows onto the virtual display.

The native app finds the Mac by itself: the Mac app advertises
`_ipadscreen._tcp` over Bonjour and the iPad connects to whatever it finds
on the local network. If the Mac's IP changes, the app follows it.

Connecting is USB first: the app gives the cable a few seconds before
trying Wi-Fi. An iPad that isn't paired yet asks the Mac to switch to USB,
so plugging in the cable is enough to get going even if the Mac was set to
Wi-Fi.

In the native app, tap the handle on the right edge to open the settings
panel: connection mode, Mac address and live stats. Leave the address empty
for automatic discovery, or type one in to override it; a typed address is
remembered across launches.

## USB mode

A `usbmuxd` tunnel can only be opened from the Mac to the device, so over USB
the roles flip: the iPad app listens on port 8766 and the Mac connects to it
through `iproxy`. The wire format is the same as over Wi-Fi.

## Security

- **Pairing.** An iPad pairs once, over USB (the cable already means
  physical access) or with the four-digit code shown on the Mac. Pairing
  gives it a random 256-bit device key, which both sides keep. From then on
  every Wi-Fi connection is a challenge-response handshake: the Mac proves it
  knows the key first, then the iPad does. Neither the key nor the code is
  ever sent in the clear after pairing, so sniffing a connection doesn't let
  anyone log in later, and the iPad refuses a machine that only pretends to
  be your Mac.
- **Wrong codes.** Five failed attempts from one address block it for a
  minute. **New code** on the Mac forgets every paired iPad and disconnects
  all Wi-Fi viewers; they have to pair again.
- **Safari is weaker.** The browser viewer can't do the handshake, so it
  sends the code in the URL on every connection. Prefer the native app.
- **Heartbeat.** Both sides ping every two seconds and drop a connection
  that's been silent for about eight, so a vanished iPad or Mac doesn't hold
  a slot.
- **The stream isn't encrypted.** Someone who can sniff your Wi-Fi can see
  the frames. Use it on networks you trust, or over USB.
- **Only a virtual display is picked automatically.** If none is found the
  app won't start rather than fall back to a physical monitor; you can still
  pick one yourself.
- **At most four viewers** at a time.
- The iPad app's USB port only accepts connections on its loopback address,
  i.e. through the USB tunnel, not from the network.
- **Change your jailbroken iPad's root and mobile passwords** from the
  default `alpine` (`passwd`, `passwd mobile`) if SSH is enabled.

## Known issues

- **Automatic discovery needs Bonjour (mDNS) on your network.** Some guest
  or corporate Wi-Fi networks block it; type the Mac's address in the panel
  there.
- **Screen Recording permission resets on every rebuild** unless you run
  `./setup-signing.sh`.

## Wire protocol

The native app connects to `/raw` (or, over USB, the Mac connects to it) and
receives:

```
[8 bytes]  magic "IPSCRN03"
[4 bytes]  width   (big-endian uint32)
[4 bytes]  height  (big-endian uint32)
then any number of packets:
[4 bytes]  length (big-endian uint32)
[n bytes]  payload
```

If the top bit of the length is set, the payload is a UTF-8 control message
and the other 31 bits are its length; otherwise it's a JPEG frame. The iPad
sends newline-terminated UTF-8 lines back.

**Wi-Fi handshake.** The iPad opens `GET /raw?id=<device id>&cn=<nonce>`,
where both are 32 lowercase hex characters and the nonce is fresh each time.
It may add `&mode=usb` to ask the Mac to switch to USB; the Mac honours that
even before the handshake, since it only opens the cable path.
After the header the Mac sends one of:

| Mac sends        | Meaning                    | iPad answers                          |
|------------------|----------------------------|---------------------------------------|
| `hello=<sn>:<p>` | known device               | `proof=<HMAC(key, "C:cn:sn")>`        |
| `pin=<sn>`       | unknown device, pair       | `pin=<HMAC(code, "P:cn:sn")>`         |
| `auth=locked`    | too many wrong tries       | —                                     |

`sn` is the Mac's nonce and `p` is `HMAC(key, "S:cn:sn")`; the iPad checks it
before answering, so the Mac proves itself first. HMAC is HMAC-SHA256 in
lowercase hex. On success after a `pin`, the Mac sends `key=<64 hex>`, the
new device key. Then frames start. A wrong answer gets `auth=wrong` and the
connection is closed. Nothing but the handshake is accepted before it's
done, and it has to finish within ten seconds.

**USB.** When the iPad accepts the Mac's connection it sends
`hello id=<device id>`, plus ` pair` if it has no key yet; the Mac replies
with `key=...` in that case. No code is involved.

**Afterwards**, both directions carry `mode=wifi` / `mode=usb` whenever the
mode changes (the Mac also sends it right after connecting), and `ping`
every two seconds as a heartbeat.

The Wi-Fi/USB setting is shared: changing it on either side changes it on
both. In USB mode the stream falls back to Wi-Fi while no cable is attached.

## Project layout

| Path                         | What                                        |
|------------------------------|---------------------------------------------|
| `Sources/ipadscreen/`        | Mac app (Swift, SwiftUI)                    |
| `Sources/ipadscreen/web/`    | Safari viewer page                          |
| `ios/`                       | iPad app (Objective-C, theos)               |
| `ios/vendor/libjpeg-turbo/`  | prebuilt libjpeg-turbo for armv7            |
| `assets/`                    | app icons                                   |
| `package.sh`                 | builds `iPadScreen.app`                     |
| `setup-signing.sh`           | optional local signing certificate          |
| `install-cli.sh`             | installs the command-line binary            |
| `release.sh`                 | builds the release files into `build/release/` |

## Making a release

```bash
./release.sh
```

It builds the Mac app signed ad-hoc (a local certificate from
`setup-signing.sh` would mean nothing on other Macs), zips it, builds the
iPad `.deb` without debug flags, and writes `SHA256SUMS.txt`. Build paths are
stripped from the Mac binary. Upload the three files from `build/release/`
to a GitHub release tagged `v<version>`. The version lives in `package.sh`
and `ios/control`; the Quick start links use the file names, so update them
when the version changes.

## Contributing

Tested on one iPad and one Mac so far. Device reports, bug fixes and ports of
the host side to Windows or Linux are welcome; see
[CONTRIBUTING.md](CONTRIBUTING.md).

## License

MIT, see [LICENSE](LICENSE). The bundled libjpeg-turbo has its own
licenses; see below.

## Credits

This software is based in part on the work of the Independent JPEG Group.
It uses [libjpeg-turbo](https://libjpeg-turbo.org), distributed under the
IJG and BSD licenses; see `ios/vendor/libjpeg-turbo/LICENSE.md`.

## H.264 on iOS 6

Open **iPadScreen H.264** on the Mac and the iPad. Choose the BetterDisplay
virtual screen in the Mac window and connect the cable once. This pairs the
iPad for Wi-Fi. The first launch on the Mac may require Screen Recording
permission. Enable Accessibility if you want to control the Mac by touching
the iPad screen.

**USB first** is the default. It connects over the cable when available and
uses paired Wi-Fi when the cable is unavailable. **Wi-Fi** keeps the app on
the network even while the cable is attached. Change the mode in the Mac
window, in its menu bar panel, or in the iPad settings. The iPad settings
also accept a Mac address if Bonjour discovery fails.

- The Mac window reports the active transport, drawn FPS and decode time.
  USB and Wi-Fi have independent H.264 limits of 15, 24, 30, 45, or 60 FPS.
  The defaults are 60 FPS for USB and 30 FPS for Wi-Fi. The host sends
  fewer frames when the display content stays still.
  USB has 1.5, 2.6, 4, 6, 8, and 12 Mbps presets (default 4).
  Wi-Fi has 0.8, 1.5, 2.6, 3.2, 4, 6, 8, and 12 Mbps presets (default 2.6).
  Each is an average encoder target and can be adjusted while streaming.
  Saved slider values from 0.2.1 use the closest preset. The Mac bitrate
  controls work with the 0.2.0 iPad client.
- Swipe inward from the iPad's right edge, slide to a radial menu action
  and lift to select it. Lift near the centre to close the menu. The menu
  can toggle the keyboard or the extra keys, open iPad settings, and
  disconnect or reconnect. The settings include live diagnostics.
- With an active built-in display, the MacBook sector switches the stream
  to that display. The Virtual sector returns to the virtual display.
  This selection applies to the current streaming session. The 16:10
  built-in picture is scaled to 1024×640 for transmission. The existing
  cable or Wi-Fi connection stays open. Touch input follows the source
  after the iPad presents its first new frame.
- A tap on an editable Mac field opens the iPad's native keyboard when
  the host can identify the field through Accessibility. The extra keys
  work with the keyboard open or closed. The panel closes when you hide
  an open keyboard and can be reopened via the radial menu. Tap a modifier
  to latch it, then tap a key or type. Tap the modifier again to release it.
- One finger taps, double-taps and drags. A long press or a two-finger
  tap right-clicks. Two fingers pan to scroll or pinch for Command-scroll.
  Three fingers swipe up for Mission Control, down for Launchpad on
  macOS versions that include it, or sideways to switch Spaces. Spread
  four fingers to show the Mac desktop.
- Text copied during a connected session syncs automatically in both
  directions. Disable it with **Sync text clipboard** in the Mac window
  or menu. Changes to plain text up to 128 KiB transfer over the active
  cable or authenticated Wi-Fi connection. iOS suspends the viewer in
  the background. A copy from another iPad app syncs on return when the
  viewer has tracked the prior clipboard change count.
- Select **JPEG / Safari** in the Mac window to use the original JPEG
  client or Safari. For the H.264 and touch features, select **H.264**.
- Wi-Fi H.264 and touch records are encrypted and authenticated with keys
  derived from the USB pairing. The app advertises `_ips-h264._tcp` on port
  19778. The USB tunnel listens on loopback port 19777. The Forget button
  invalidates Wi-Fi pairing. To pair again, switch to USB first and connect
  the cable.

### Build and install H.264

- Run `./package.sh --adhoc --native` and copy `build/iPadScreen.app` to
  Applications as **iPadScreen H.264.app**. Omit `--native` for a universal
  build. The fork's bundle identifier keeps its settings independent of the
  previous app. `tools/start-h264.command` opens the installed build.
- Run `tools/build-ios.sh /path/to/iPhoneOS6.1.sdk`. Sign the ARMv7 app
  executable with `ldid -S`. Pass the signed bundle to
  `tools/package-ios.sh /path/to/iPadScreenH264.app` to create a DEB in
  `build/release`. Install it and refresh the icon with
  `su mobile -c /usr/bin/uicache`.

### Verify the stream

Use `tools/start-h264.command --headless --verbose` for frame logs. The iPad
reports rendered FPS separately from receive and decode FPS. The ACK
interval includes transfer to the decoder and the return receipt. A static
desktop can produce zero new frames. `tools/benchmark-pattern.swift` can drive
a continuous animation on the virtual screen.

The iOS 6 H.264 client uses the firmware's VideoToolbox ABI and NV12
textures backed by IOSurface. On the tested iPad2,7 the decoder opened
AppleVXD390, verified using the read-only IORegistry probe in `tools/vxd.c`.

A client compiled with `IPS_H264_TOUCH_PROBE=1` sends synthetic touch
events after the first picture. Use that build with a test window on the
virtual display. `tools/watch-touch.swift` logs mouse events on that display.
