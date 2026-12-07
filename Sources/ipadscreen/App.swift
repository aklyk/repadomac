import Foundation
import SwiftUI
import ScreenCaptureKit
import AppKit

// MARK: - Arguments

struct Options {
    var port: UInt16?
    var fps: Int = 60
    var scale: Double = 1.0
    var displayIndex: Int?
    var listOnly = false
    var verbose = false
    var headless = false

    var scaleWasSet = false
    var fpsWasSet = false
    var forceUSB: Bool?
    var codec: ScreenCodec?
    var device: String?
    var androidStream: AndroidStreamProfile?
    var androidMode = false
}

func parseArguments() -> Options {
    var opts = Options()
    var args = Array(CommandLine.arguments.dropFirst())

    while !args.isEmpty {
        let arg = args.removeFirst()
        switch arg {
        case "--port", "-p":
            if let v = args.first, let n = UInt16(v) { opts.port = n; args.removeFirst() }
        case "--fps", "-f":
            if let v = args.first, let n = Int(v) {
                opts.fps = max(1, min(60, n))
                opts.fpsWasSet = true
                args.removeFirst()
            }
        case "--scale", "-s":
            if let v = args.first, let n = Double(v) {
                opts.scale = max(0.25, min(1.0, n))
                opts.scaleWasSet = true
                args.removeFirst()
            }
        case "--display", "-d":
            if let v = args.first, let n = Int(v) { opts.displayIndex = n; args.removeFirst() }
        case "--list", "-l":
            opts.listOnly = true
        case "--usb", "-u":
            opts.forceUSB = true
        case "--wifi":
            opts.forceUSB = false
        case "--codec":
            guard let value = args.first.flatMap(ScreenCodec.init(rawValue:)) else {
                printUsage()
                exit(2)
            }
            opts.codec = value
            args.removeFirst()
        case "--udid":
            guard let value = args.first, !value.hasPrefix("-") else {
                printUsage()
                exit(2)
            }
            opts.device = value
            args.removeFirst()
        case "--android-usb":
            guard let port = args.first.flatMap(UInt16.init), port > 0 else {
                print("Expected --android-usb PORT [WIDTHxHEIGHT BITRATE_KBPS]")
                exit(2)
            }
            args.removeFirst()
            let custom = args.first.map { !$0.hasPrefix("-") } ?? false
            let dimensions = custom ? args[0] : "2048x1536"
            let bitrate = custom ? args.dropFirst().first ?? "" : "30000"
            guard let profile = AndroidStreamProfile(link: .usb(port), dimensions: dimensions, bitrateKbps: bitrate) else {
                print("Expected --android-usb PORT [WIDTHxHEIGHT BITRATE_KBPS]")
                exit(2)
            }
            opts.androidStream = profile
            if custom { args.removeFirst(2) }
        case "--android-wifi":
            let custom = args.first.map { !$0.hasPrefix("-") } ?? false
            let bitrate = custom ? args.removeFirst() : "16000"
            guard let profile = AndroidStreamProfile(link: .wifi, dimensions: "1600x1200", bitrateKbps: bitrate) else {
                print("Expected --android-wifi [BITRATE_KBPS in 12000...20000]")
                exit(2)
            }
            opts.androidStream = profile
        case "--android":
            opts.androidMode = true
            opts.codec = .h264
        case "--headless", "-H":
            opts.headless = true
        case "--verbose", "-v":
            opts.verbose = true
        case "--help", "-h":
            printUsage()
            exit(0)
        default:
            FileHandle.standardError.write(Data("Unknown option: \(arg)\n".utf8))
            printUsage()
            exit(1)
        }
    }
    if let android = opts.androidStream {
        opts.headless = true
        opts.codec = .h264
        opts.forceUSB = android.link.usesUSB
    }
    return opts
}

func printUsage() {
    print("""
    ipadscreen — use an old iPad as a second display for your Mac

    USAGE
      ipadscreen [options]

    Without options it starts as a regular app with a menu bar icon.

    OPTIONS
      -H, --headless        run in the terminal, without UI
      -l, --list            list displays and exit
      -d, --display <n>     number of the display to mirror
      -p, --port <n>        server port (default: 8765)
      -f, --fps <n>         target frame rate, 1-60 (default: 60)
      -s, --scale <n>       capture scale, 0.25-1.0 (default: automatic)
      -u, --usb            prefer USB, use Wi-Fi when the cable is absent
          --wifi           use Wi-Fi even when the cable is attached
          --codec <name>   h264 or jpeg (default: h264)
          --udid <id>      select the USB iPad when more than one is attached
          --android-usb <port> [<width>x<height> <kbps>]
                           run a headless H.264 host over ADB (2048x1536 at 30000 kbps)
          --android-wifi [<kbps>]
                           run the paired Android Wi-Fi host (1600x1200 at 16000 kbps)
          --android        use Android USB first and encrypted Wi-Fi in the same H.264 host
      -v, --verbose         verbose logging
      -h, --help            show this help

    Options given here are saved to the settings and apply to later launches too.
    """)
}

// MARK: - App

@main
struct IPadScreenApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate

    var body: some Scene {
        // The window is the first scene because SwiftUI shows the first
        // scene at launch. With the menu bar extra first, the window never
        // opened and a first-time user was left with an inert Dock icon.
        Window("RePadoMac", id: "main") {
            MainWindow(state: delegate.state)
                .background(WindowOpenerCapture(delegate: delegate))
        }
        .defaultSize(width: 760, height: 480)

        MenuBarExtra {
            MenuBarPanel(state: delegate.state)
        } label: {
            MenuBarIcon(state: delegate.state)
        }
        .menuBarExtraStyle(.window)
    }
}

/// Menu bar icon. A separate view so it can observe state: an `App` body
/// doesn't track `ObservableObject` changes on its own.
private struct MenuBarIcon: View {
    @ObservedObject var state: AppState

    var body: some View {
        if let battery = state.iPadBattery {
            TabletBatteryMenuIcon(battery: battery, tabletName: state.tabletName,
                                  showsPercentage: state.showIPadBatteryPercentage)
                .equatable()
        } else {
            Image(systemName: state.isRunning
                  ? "rectangle.on.rectangle.fill"
                  : "rectangle.on.rectangle")
        }
    }
}

private struct TabletBatteryMenuIcon: View, Equatable {
    let battery: IPadBatteryStatus
    let tabletName: String
    let showsPercentage: Bool

    private var batterySymbol: String {
        "battery.\((battery.percentage + 12) / 25 * 25)percent"
    }

    var body: some View {
        Group {
            if let image = statusImage() {
                Image(nsImage: image)
            } else {
                Image(systemName: batterySymbol)
            }
        }
        .accessibilityLabel(battery.onExternalPower
            ? "\(tabletName) battery \(battery.percentage) percent, connected to power"
            : "\(tabletName) battery \(battery.percentage) percent")
    }

    private func statusImage() -> NSImage? {
        // A MenuBarExtra uses the first image from its label. Draw the
        // complete label into one template image for light and dark menus.
        let tabletStyle = NSImage.SymbolConfiguration(pointSize: 11, weight: .regular)
        let batteryStyle = NSImage.SymbolConfiguration(pointSize: 13, weight: .regular)
        guard let tablet = NSImage(systemSymbolName: "ipad.gen1", accessibilityDescription: nil)?
                .withSymbolConfiguration(tabletStyle),
              let gauge = NSImage(systemSymbolName: batterySymbol, accessibilityDescription: nil)?
                .withSymbolConfiguration(batteryStyle) else { return nil }
        let bolt = battery.onExternalPower
            ? NSImage(systemSymbolName: "bolt.fill", accessibilityDescription: nil)?
                .withSymbolConfiguration(.init(pointSize: 9, weight: .regular))
            : nil
        let caption = showsPercentage ? NSAttributedString(string: "\(battery.percentage)%", attributes: [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 13, weight: .regular),
            .foregroundColor: NSColor.black
        ]) : nil
        let captionSize = caption?.size() ?? .zero
        let spacing: CGFloat = 4
        let labelWidth = tablet.size.width + spacing + gauge.size.width
            + (caption == nil ? 0 : captionSize.width + spacing)
            + (bolt.map { $0.size.width + 2 } ?? 0)
        let labelHeight = max(tablet.size.height, gauge.size.height, captionSize.height, bolt?.size.height ?? 0)
        let size = NSSize(width: ceil(labelWidth), height: ceil(labelHeight))

        let image = NSImage(size: size, flipped: false) { rect in
            tablet.draw(at: CGPoint(x: 0, y: (rect.height - tablet.size.height) / 2),
                        from: .zero, operation: .sourceOver, fraction: 1)
            var x = tablet.size.width + spacing
            if let caption {
                caption.draw(at: CGPoint(x: x, y: (rect.height - captionSize.height) / 2))
                x += captionSize.width + spacing
            }
            gauge.draw(at: CGPoint(x: x, y: (rect.height - gauge.size.height) / 2),
                       from: .zero, operation: .sourceOver, fraction: 1)
            if let bolt {
                bolt.draw(at: CGPoint(x: x + gauge.size.width + 2, y: (rect.height - bolt.size.height) / 2),
                          from: .zero, operation: .sourceOver, fraction: 1)
            }
            return true
        }
        image.isTemplate = true
        return image
    }
}

/// Hands the open-window action to the delegate.
///
/// `openWindow` is only available from the SwiftUI environment; when the
/// Dock icon is clicked and the window is closed, the delegate uses it to
/// reopen the window.
private struct WindowOpenerCapture: View {
    let delegate: AppDelegate
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Color.clear
            .onAppear { delegate.openMainWindow = { openWindow(id: "main") } }
    }
}

/// App lifecycle and engine wiring.
///
/// The engine runs on `@MainActor` (capture callbacks write to the UI from
/// there), and the delegate lives on the same actor.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let engine = Engine()
    private var attached = false

    /// UI state lives here, not in the window: the engine has to run
    /// whether or not the window is open. It used to start from the
    /// window's `.task`, so if the window didn't open, mirroring never
    /// started.
    let state = AppState()

    /// Opens the main window; set by SwiftUI once the window appears.
    var openMainWindow: (() -> Void)?

    func applicationDidFinishLaunching(_ notification: Notification) {
        let options = parseArguments()
        Log.verbose = options.verbose
        Settings.shared.applyCommandLine(options)
        engine.usbDevice = options.device
        engine.androidStream = options.androidStream
        engine.androidListenerPort = options.androidMode ? options.port : nil
        engine.usesTabletDisplay = options.displayIndex == nil
        state.targetFPS = Settings.shared.fps
        state.useUSB = Settings.shared.useUSB
        state.codec = Settings.shared.codec
        state.scale = Settings.shared.scale

        // --list and --headless run without UI; close the window that
        // opens at launch.
        if options.listOnly || options.headless {
            NSApp.setActivationPolicy(.prohibited)
            NSApp.windows.forEach { $0.close() }
            if options.listOnly { runListAndExit() } else { runHeadless(options) }
            return
        }

        // Show in both the Dock and the menu bar: the menu bar for quick
        // access, the Dock for finding the app and bringing it forward.
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)

        Task { await attach() }
    }

    /// Don't quit when the window closes: mirroring continues from the
    /// menu bar.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        state.refreshAccessibilityPermission()
    }

    func applicationDidChangeScreenParameters(_ notification: Notification) {
        Task { await engine.refreshDisplayList() }
    }

    /// Brings the window back when the Dock icon is clicked.
    ///
    /// A closed SwiftUI window doesn't stay in `NSApp.windows`, so looking
    /// for it there found nothing. Reopen it with SwiftUI's own
    /// `openWindow` action instead.
    func applicationShouldHandleReopen(_ sender: NSApplication,
                                       hasVisibleWindows flag: Bool) -> Bool {
        if !flag {
            openMainWindow?()
            NSApp.activate(ignoringOtherApps: true)
        }
        return true
    }

    func applicationWillTerminate(_ notification: Notification) {
        engine.stopBeforeQuit()
    }

    func attach() async {
        guard !attached else { return }
        attached = true

        engine.state = state

        state.onStartStop = { [weak self] shouldRun in
            Task { @MainActor in
                guard let self else { return }
                if shouldRun {
                    await self.startWithPermissionCheck()
                } else {
                    await self.engine.stop()
                }
            }
        }
        state.onSettingsChanged = { [weak self] in
            Task { @MainActor in
                await self?.engine.applyFrameRate()
                self?.engine.applyQuality()
            }
        }
        state.onCodecChanged = { [weak self] in
            Task { @MainActor in await self?.engine.applyScale() }
        }
        state.onTabletChanged = { [weak self] in self?.engine.selectTablet($0) }
        state.onBitrateChanged = { [weak self] link, rate in self?.engine.applyBitrate(rate, link: link) }
        state.onTouchChanged = { [weak self] in self?.engine.applyTouchInput() }
        state.onSystemAudioChanged = { [weak self] enabled in self?.engine.setSystemAudioEnabled(enabled) }
        state.onClipboardSyncChanged = { [weak self] in self?.engine.applyClipboardSync() }
        state.onForgetWiFi = { [weak self] in self?.engine.forgetH264Pairing() }
        state.onRegenerateCode = { [weak self] in
            self?.engine.regeneratePairingCode()
        }
        state.onScaleChanged = { [weak self] in
            Task { @MainActor in await self?.engine.applyScale() }
        }
        state.onDisplayChanged = { [weak self] id in
            Task { @MainActor in await self?.engine.applyDisplaySelection(id) }
        }
        state.onDisplayModeChanged = { [weak self] id in
            Task { @MainActor in await self?.engine.refreshDisplayMode(id) }
        }
        state.onAddVirtualDisplay = { [weak self] in
            Task { @MainActor in await self?.engine.addVirtualDisplay() }
        }
        state.onRemoveVirtualDisplay = { [weak self] id, display in
            Task { @MainActor in await self?.engine.removeVirtualDisplay(id, matching: display) }
        }
        state.onConnectionModeChanged = { [weak self] in
            Task { @MainActor in await self?.engine.applyConnectionMode() }
        }

        engine.observeSleepWake()

        // Don't prompt at launch. If permission is already granted, start
        // right away; otherwise ask when the user presses Start.
        guard CGPreflightScreenCaptureAccess() else {
            state.statusText = "Screen Recording permission needed to start"
            return
        }
        await startEngine()
    }

    /// The Start button. Without permission it shows exactly one prompt:
    /// macOS's own the first time, ours after that.
    ///
    /// Showing both at once stacked two dialogs on top of each other. macOS
    /// only shows its prompt once per app; asking again does nothing, so
    /// from the second press on we show our own alert instead.
    private func startWithPermissionCheck() async {
        if CGPreflightScreenCaptureAccess() {
            await startEngine()
            return
        }

        let key = "screenCaptureRequested"
        if !UserDefaults.standard.bool(forKey: key) {
            UserDefaults.standard.set(true, forKey: key)
            CGRequestScreenCaptureAccess()
        } else {
            showPermissionAlert()
        }
    }

    private func startEngine() async {
        do {
            try await engine.start()
        } catch {
            state.statusText = error.localizedDescription
            Log.error(error.localizedDescription)
        }
    }

    private func showPermissionAlert() {
        let alert = NSAlert()
        alert.messageText = "Screen Recording permission needed"
        alert.informativeText = """
            Turn on RePadoMac in System Settings › Privacy & Security › \
            Screen & System Audio Recording.

            After granting it, the app has to be relaunched; macOS only picks \
            up the permission then. The button below does that for you.
            """
        alert.addButton(withTitle: "Open System Settings")
        alert.addButton(withTitle: "Relaunch")
        alert.addButton(withTitle: "Close")

        switch alert.runModal() {
        case .alertFirstButtonReturn:
            if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
                NSWorkspace.shared.open(url)
            }
        case .alertSecondButtonReturn:
            relaunch()
        default:
            break
        }
    }

    /// Quits and relaunches the app. After permission is granted this is
    /// the only way for macOS to pick it up.
    private func relaunch() {
        let path = Bundle.main.bundlePath
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        task.arguments = ["-n", path]
        // Launch the new instance before quitting; `open -n` starts a
        // separate process without waiting for this one.
        try? task.run()
        NSApp.terminate(nil)
    }

    // MARK: - Headless modes

    private func runListAndExit() {
        Task {
            guard ensureScreenRecordingPermission() else {
                print("\nNo Screen Recording permission. System Settings › Privacy & Security › Screen & System Audio Recording\n")
                exit(1)
            }
            let displays = (try? await ScreenCaptureEngine.availableDisplays()) ?? []
            print("\nDisplays:\n")
            for (i, d) in displays.enumerated() { print(describe(d, index: i + 1)) }
            print("")
            exit(0)
        }
    }

    private var exitSignals: [DispatchSourceSignal] = []

    private func runHeadless(_ options: Options) {
        Task { @MainActor in
            guard ensureScreenRecordingPermission() else {
                print("\nNo Screen Recording permission. Grant it and run again.\n")
                exit(1)
            }

            if let index = options.displayIndex {
                let displays = (try? await ScreenCaptureEngine.availableDisplays()) ?? []
                guard index >= 1, index <= displays.count else {
                    print("No display \(index). See --list.")
                    exit(1)
                }
                Settings.shared.displayID = displays[index - 1].displayID
            }

            do {
                try await engine.start()
            } catch {
                print("Could not start: \(error.localizedDescription)")
                exit(1)
            }

            if Settings.shared.codec == .jpeg {
                let ip = localIPAddress() ?? "<mac-ip>"
                print("Safari on the iPad: http://\(ip):\(Settings.shared.port)")
                print("Pairing code: \(Settings.shared.pairingCode)")
            } else if let android = options.androidStream {
                switch android.link {
                case .usb(let port): print("Waiting for the Android viewer on localhost:\(port).")
                case .wifi:
                    print("Waiting for the paired Android viewer on \(localIPAddress() ?? "<mac-ip>"):\(AndroidStreamProfile.Link.wifiPort).")
                }
            } else if options.androidMode {
                let port = options.port ?? H264Wire.wifiPort
                print("Open RePadoMac on each tablet and pair over USB. Wi-Fi listens on \(port).")
            } else {
                print("Open RePadoMac on each tablet. Connect USB once per tablet to enable Wi-Fi.")
            }
            print("Press Ctrl-C to stop")

            for number in [SIGINT, SIGTERM] {
                signal(number, SIG_IGN)
                let source = DispatchSource.makeSignalSource(signal: number, queue: .main)
                source.setEventHandler { [weak self] in
                    Task { @MainActor in
                        await self?.engine.stop()
                        exit(0)
                    }
                }
                exitSignals.append(source)
                source.resume()
            }
        }
    }
}
