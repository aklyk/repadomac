import Foundation
import ScreenCaptureKit
import AppKit

/// Runs capture, the server and the USB bridge together.
///
/// Used the same way from headless mode and from the UI; the UI only
/// changes settings and reads state.
@MainActor
final class Engine {

    private var server: StreamServer?
    private var h264: H264Host?
    private var transitioning = false
    var usbDevice: String?
    private var capture: ScreenCaptureEngine?
    private var cursorStream: CursorStream?
    private var iproxy: Process?
    private var healthTimer: Timer?

    private var currentDisplay: SCDisplay?
    private var displays: [SCDisplay] = []

    /// Receives status for the UI. Stays nil in headless mode.
    weak var state: AppState?

    private(set) var isRunning = false

    /// Link mode in effect, shared with the iPad app.
    private var linkMode: LinkMode = Settings.shared.useUSB ? .usb : .wifi

    // Measurement
    private var lastFrameCount: UInt64 = 0
    private var lastByteCount: UInt64 = 0
    private var lastSampleTime = Date()

    // MARK: - Displays

    func loadDisplays() async throws {
        displays = try await ScreenCaptureEngine.availableDisplays()
        state?.availableDisplays = displays.map { d in
            AppState.DisplayInfo(
                id: d.displayID,
                name: displayName(d),
                width: d.width,
                height: d.height,
                isVirtual: isVirtualDisplay(d))
        }

        // Is the saved selection still valid?
        let saved = isRunning ? currentDisplay?.displayID ?? Settings.shared.displayID : Settings.shared.displayID
        if saved != 0, displays.contains(where: { $0.displayID == saved }) {
            state?.selectedDisplayID = saved
        } else if let auto = pickDefaultDisplay() {
            state?.selectedDisplayID = auto.displayID
        }
    }

    /// Only ever picks a virtual display on its own. Falling back to the
    /// smallest physical monitor used to mean that, with BetterDisplay not
    /// running, a real screen could end up streamed without anyone choosing
    /// it. A physical display is still used if the user picks it.
    private func pickDefaultDisplay() -> SCDisplay? {
        displays.first(where: { isVirtualDisplay($0) })
    }

    // MARK: - Start / stop

    func start() async throws {
        guard !isRunning, !transitioning else { return }
        transitioning = true
        defer { transitioning = false }

        let settings = Settings.shared

        let display: SCDisplay
        if settings.displayID != 0,
           let found = displays.first(where: { $0.displayID == settings.displayID }) {
            display = found
        } else if let auto = pickDefaultDisplay() {
            display = auto
        } else {
            throw EngineError.noDisplay
        }
        currentDisplay = display
        state?.selectedDisplayID = display.displayID

        // With no explicit scale, bring a HiDPI display down to its logical size.
        var scale = settings.scale
        if let auto = autoScale(for: display), scale == 1.0 {
            scale = auto
        }

        linkMode = settings.useUSB ? .usb : .wifi
        if settings.codec == .h264 {
            try await startH264(display: display, scale: scale)
            return
        }

        let width = evenDimension(Double(display.width) * scale)
        let height = evenDimension(Double(display.height) * scale)

        linkMode = settings.useUSB ? .usb : .wifi
        let server = StreamServer(
            port: settings.port,
            webRoot: resolveWebRoot(),
            config: .init(width: width, height: height, fps: settings.fps),
            mode: linkMode,
            pairingCode: settings.pairingCode)

        let capture = ScreenCaptureEngine()

        capture.onFrame = { [weak server, weak capture] frame in
            guard let server, let capture else { return }
            server.broadcast(frame)
            // A refinement is one large frame; judging congestion by it
            // would needlessly push the live quality down.
            if !frame.isRefinement { capture.reportBacklog(server.maxPendingWrites) }
        }

        server.onClientCountChanged = { [weak self] count in
            Task { @MainActor in
                self?.state?.clientCount = count
            }
        }

        // The iPad changed the link mode from its own panel.
        server.onModeRequest = { [weak self] requested in
            Task { @MainActor in
                Log.info("iPad asked for \(requested.rawValue)")
                self?.setLinkMode(requested)
            }
        }

        try server.start()
        try await capture.start(display: display, targetFPS: settings.fps, scale: scale)

        capture.setQuality(settings.autoQuality ? nil : settings.quality,
                           auto: settings.autoQuality)

        self.server = server
        self.capture = capture

        let cursor = CursorStream(
            displayID: display.displayID, frameWidth: width,
            isActive: { [weak server] in server?.cursorOverlayAvailable ?? false },
            onActiveChanged: { [weak capture] active in
                Task { await capture?.setShowsCursor(!active) }
            },
            send: { [weak server] in server?.broadcastControl($0) })
        cursor.start()
        cursorStream = cursor

        if linkMode == .usb {
            capture.useDeepQueueThresholds(true)
            startUSBTunnel(server: server)
        }

        state?.frameSize = CGSize(width: width, height: height)
        state?.connection = .wifi
        state?.isRunning = true
        state?.statusText = ""
        isRunning = true

        startHealthTimer()
        Log.info("Mirroring started: \(width)×\(height) @ \(settings.fps) fps")
    }

    private func startH264(display: SCDisplay, scale: Double) async throws {
        let settings = Settings.shared
        let virtualDisplayID = isVirtualDisplay(display) ? display.displayID : pickDefaultDisplay()?.displayID
        let host = H264Host(display: display, virtualDisplayID: virtualDisplayID, scale: scale,
                            fps: settings.fps, wifiFPS: settings.wifiFPS,
                            usbPreferred: settings.useUSB, touchEnabled: settings.touchEnabled, device: usbDevice)
        h264 = host
        host.onLink = { [weak self, weak host] link in
            Task { @MainActor in
                guard let self, let host, self.h264 === host else { return }
                self.state?.clientCount = link == nil ? 0 : 1
                if let link { self.state?.connection = link }
                self.state?.h264Paired = Settings.shared.hasH264Pairing
            }
        }
        host.onModeRequest = { [weak self, weak host] preferred in
            Task { @MainActor in
                guard let self, let host, self.h264 === host else { return }
                self.setLinkMode(preferred ? .usb : .wifi)
            }
        }
        host.onSystemAudioChanged = { [weak self, weak host] enabled in
            DispatchQueue.main.async {
                guard let self, let host, self.h264 === host else { return }
                self.state?.systemAudioEnabled = enabled
            }
        }
        host.onDisplayRequest = { [weak self, weak host] target in
            Task { @MainActor in
                guard let self, let host else { return }
                await self.switchRemoteDisplay(to: target, host: host, preferredVirtual: virtualDisplayID)
            }
        }
        host.onStats = { [weak self, weak host] fps, decode, mbps in
            Task { @MainActor in
                guard let self, let host, self.h264 === host else { return }
                self.state?.decodeMS = decode
                self.state?.recordSample(fps: fps, quality: 0, mbps: mbps)
            }
        }
        host.onError = { [weak self, weak host] message in
            Log.error(message)
            Task { @MainActor in
                guard let self, let host, self.h264 === host else { return }
                self.state?.statusText = message
            }
        }
        host.onCaptureStopped = { [weak self, weak host] message in
            Task { @MainActor in
                guard let self, let host, self.h264 === host else { return }
                await self.stop()
                self.state?.statusText = message
            }
        }
        do { try await host.start() } catch { h264 = nil; throw error }
        state?.frameSize = host.frameSize
        state?.connection = settings.useUSB ? .usb : .wifi
        state?.h264Paired = settings.hasH264Pairing
        state?.isRunning = true
        state?.statusText = ""
        isRunning = true
    }

    private func switchRemoteDisplay(to target: RemoteDisplaySource, host: H264Host,
                                     preferredVirtual: CGDirectDisplayID?) async {
        guard h264 === host, isRunning, !transitioning else {
            host.rejectDisplaySwitch()
            return
        }
        do {
            let available = try await ScreenCaptureEngine.availableDisplays().filter {
                CGDisplayIsActive($0.displayID) != 0
            }
            let virtual = available.first { $0.displayID == preferredVirtual && isVirtualDisplay($0) }
                ?? available.first(where: isVirtualDisplay)
            let builtIn = available.first { CGDisplayIsBuiltin($0.displayID) != 0 }
            guard let display = target == .builtIn ? builtIn : virtual, h264 === host else {
                host.rejectDisplaySwitch()
                return
            }
            let scale = target == .builtIn ? 1 : Settings.shared.scale
            let size = try await host.switchDisplay(display, scale: scale, virtualDisplayID: virtual?.displayID)
            guard h264 === host else { return }
            currentDisplay = display
            state?.selectedDisplayID = display.displayID
            state?.frameSize = size
            state?.statusText = ""
        } catch {
            host.rejectDisplaySwitch()
            Log.error("Could not switch the H.264 source: \(error.localizedDescription)")
        }
    }

    func stopBeforeQuit() {
        h264?.stopTransport()
        if let iproxy, iproxy.isRunning { iproxy.terminate() }
        server?.stop()
    }

    func applyTouchInput() {
        h264?.setTouchEnabled(Settings.shared.touchEnabled)
    }

    func setSystemAudioEnabled(_ enabled: Bool) {
        if let h264 { h264.setSystemAudioEnabled(enabled) } else { Settings.shared.systemAudioEnabled = enabled }
    }

    func applyClipboardSync() {
        h264?.refreshClipboardSync()
    }

    func forgetH264Pairing() {
        if let h264 { h264.forgetPairedDevices() } else { Settings.shared.forgetH264Devices() }
        state?.h264Paired = false
    }

    func stop() async {
        guard isRunning, !transitioning else { return }
        transitioning = true
        isRunning = false
        defer { transitioning = false }
        if let host = h264 {
            h264 = nil
            await host.stop()
        }

        healthTimer?.invalidate()
        healthTimer = nil

        cursorStream?.stop()
        cursorStream = nil
        await capture?.stop()
        server?.stop()
        iproxy?.terminate()
        usbStopWork?.cancel()
        usbStopWork = nil

        capture = nil
        server = nil
        iproxy = nil

        isRunning = false
        state?.isRunning = false
        state?.clientCount = 0
        state?.currentFPS = 0
        Log.info("Mirroring stopped")
    }

    // MARK: - Live setting changes

    /// Frame rate can change without interrupting the stream.
    func applyFrameRate() async {
        h264?.updateFPS(Settings.shared.fps, wifiFPS: Settings.shared.wifiFPS)
        await capture?.updateFrameRate(Settings.shared.fps)
    }

    func applyBitrate() {
        h264?.refreshBitrate()
    }

    func applyQuality() {
        let s = Settings.shared
        capture?.setQuality(s.autoQuality ? nil : s.quality, auto: s.autoQuality)
    }

    /// Scale changes the resolution, so the stream has to be rebuilt; there
    /// is a brief interruption.
    func applyScale() async {
        guard isRunning else { return }
        await stop()
        try? await start()
    }

    /// Picks a new pairing code and forgets every paired iPad. Wi-Fi viewers
    /// are disconnected and have to pair again, over USB or with the new code.
    func regeneratePairingCode() {
        Settings.shared.forgetAllDevices()
        let code = Settings.shared.regeneratePairingCode()
        state?.pairingCode = code
        server?.setPairingCode(code)
        Log.info("New pairing code; paired iPads forgotten, Wi-Fi viewers disconnected")
    }

    /// The Wi-Fi/USB picker on the Mac changed.
    func applyConnectionMode() async {
        setLinkMode(Settings.shared.useUSB ? .usb : .wifi)
    }

    /// Switches the link mode on both sides without restarting the stream.
    ///
    /// Called from the Mac's picker and when the iPad asks for a change, so
    /// the two stay in sync: the new mode is saved, shown in the UI, and sent
    /// to the iPad, which switches its own picker and connection to match.
    func setLinkMode(_ newMode: LinkMode) {
        guard newMode != linkMode else { return }
        linkMode = newMode

        // Keep the stored setting and the Mac's picker in line. Setting the
        // picker calls back into applyConnectionMode, which the guard above
        // turns into a no-op.
        Settings.shared.useUSB = (newMode == .usb)
        if state?.useUSB != (newMode == .usb) { state?.useUSB = (newMode == .usb) }

        h264?.setUSBPreferred(newMode == .usb)
        guard isRunning, let server else { return }
        server.setMode(newMode)
        capture?.useDeepQueueThresholds(newMode == .usb)

        switch newMode {
        case .usb:
            usbStopWork?.cancel()
            usbStopWork = nil
            startUSBTunnel(server: server)
        case .wifi:
            // Give the mode message a moment to reach the iPad over USB
            // before the tunnel goes away, so it switches to Wi-Fi instead of
            // just seeing the cable connection drop.
            let work = DispatchWorkItem { [weak self] in
                Task { @MainActor in self?.stopUSBTunnel() }
            }
            usbStopWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: work)
        }
    }

    private var usbStopWork: DispatchWorkItem?

    // MARK: - USB

    private func startUSBTunnel(server: StreamServer) {
        let port: UInt16 = 8766
        if iproxy?.isRunning == true {
            server.enableUSB(localPort: port)
            return
        }
        guard let path = findExecutable("iproxy") else {
            Log.error("iproxy not found — brew install libimobiledevice")
            return
        }

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: path)
        proc.arguments = ["-s", "127.0.0.1", "\(port):\(port)"]
        proc.standardOutput = FileHandle.nullDevice
        proc.standardError = FileHandle.nullDevice

        do {
            try proc.run()
            iproxy = proc
            // iproxy takes a moment to open its port.
            DispatchQueue.global().asyncAfter(deadline: .now() + 1.0) {
                server.enableUSB(localPort: port)
            }
        } catch {
            Log.error("Could not start iproxy: \(error.localizedDescription)")
        }
    }

    private func stopUSBTunnel() {
        server?.disableUSB()
        iproxy?.terminate()
        iproxy = nil
        state?.connection = .wifi
    }

    // MARK: - Sleep

    /// After the Mac sleeps and wakes, the capture stream can be dead.
    /// Rebuild it on wake; otherwise the app looks like it's running but
    /// produces no frames.
    func observeSleepWake() {
        let center = NSWorkspace.shared.notificationCenter

        center.addObserver(forName: NSWorkspace.willSleepNotification,
                           object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.isRunning else { return }
                self.wasRunningBeforeSleep = true
                await self.stop()
            }
        }

        center.addObserver(forName: NSWorkspace.didWakeNotification,
                           object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.wasRunningBeforeSleep else { return }
                self.wasRunningBeforeSleep = false
                // The display layout may have changed while asleep.
                try? await self.loadDisplays()
                try? await self.start()
            }
        }
    }

    private var wasRunningBeforeSleep = false

    // MARK: - Measurement

    private func startHealthTimer() {
        lastFrameCount = 0
        lastByteCount = 0        // not resetting this skewed the first sample
        lastSampleTime = Date()

        let timer = Timer(timeInterval: 1.0, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.sample() }
        }
        RunLoop.main.add(timer, forMode: .common)
        healthTimer = timer
    }

    private func sample() {
        guard let capture, let server else { return }

        let now = Date()
        let elapsed = now.timeIntervalSince(lastSampleTime)
        guard elapsed > 0 else { return }

        let frames = capture.frameCount
        let bytes = server.bytesSent

        // Counters reset on restart and can be smaller than the previous
        // value. Unsigned subtraction then overflows, which Swift turns into
        // a crash; that's exactly what happened on stop/start after sleep.
        let frameDelta = frames >= lastFrameCount ? frames - lastFrameCount : frames
        let byteDelta = bytes >= lastByteCount ? bytes - lastByteCount : bytes

        let fps = Double(frameDelta) / elapsed
        let mbps = Double(byteDelta) * 8.0 / elapsed / 1e6

        lastFrameCount = frames
        lastByteCount = bytes
        lastSampleTime = now

        // USB may be selected while the tunnel is down; the UI should show
        // the link actually in use.
        state?.connection = server.usbActive ? .usb : .wifi
        state?.recordSample(fps: fps, quality: capture.currentQuality, mbps: mbps)

        if Log.verbose {
            Log.debug(String(format: "%.0f fps, quality %.0f%%, %.1f Mbps",
                             fps, capture.currentQuality * 100, mbps))
        }
    }
}

enum EngineError: LocalizedError {
    case noDisplay

    var errorDescription: String? {
        switch self {
        case .noDisplay:
            return "No virtual display found. Create one in BetterDisplay, or pick a display in Settings."
        }
    }
}

// MARK: - Helpers

func evenDimension(_ value: Double) -> Int {
    let v = Int(value)
    return v - (v % 2)
}
