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
    var androidStream: AndroidStreamProfile?
    var androidListenerPort: UInt16?
    var usesTabletDisplay = true
    private var capture: ScreenCaptureEngine?
    private var cursorStream: CursorStream?
    private var iproxy: Process?
    private var healthTimer: Timer?

    private struct SelectedDisplay {
        let id: CGDirectDisplayID
        let uuid: CFUUID?

        init(_ id: CGDirectDisplayID) {
            self.id = id
            uuid = CGDisplayCreateUUIDFromDisplayID(id)?.takeRetainedValue()
        }

        func matches(_ id: CGDirectDisplayID) -> Bool {
            guard let uuid else { return id == self.id }
            guard let other = CGDisplayCreateUUIDFromDisplayID(id)?.takeRetainedValue() else { return false }
            return CFEqual(uuid, other)
        }
    }

    private var selectedDisplay: SelectedDisplay?
    private var displays: [SCDisplay] = []
    private var wantsStreaming = false
    private var needsRebuild = false
    private var sleeping = false
    private var screenLocked = false
    private var sessionInactive = false
    private var recoveryTask: Task<Void, Never>?
    private var observingSession = false
    private var captureSuspended: Bool { sleeping || screenLocked || sessionInactive }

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

    private func loadDisplays() async throws {
        displays = try await ScreenCaptureEngine.availableDisplays().filter { CGDisplayIsActive($0.displayID) != 0 }
        publishDisplayList(displays)
    }

    func refreshDisplayList() async {
        guard state != nil, !captureSuspended, CGPreflightScreenCaptureAccess(),
              let current = try? await ScreenCaptureEngine.availableDisplays(), !captureSuspended else { return }
        let active = current.filter { CGDisplayIsActive($0.displayID) != 0 }
        publishDisplayList(active)
        if let h264 { publishRemoteDisplayList(active, to: h264) }
    }

    private func publishDisplayList(_ displays: [SCDisplay]) {
        state?.availableDisplays = displays.map { d in
            AppState.DisplayInfo(
                id: d.displayID,
                name: displayName(d),
                width: d.width,
                height: d.height,
                isVirtual: isVirtualDisplay(d))
        }
    }

    private func pickVirtualDisplay() -> SCDisplay? {
        displays.first(where: isVirtualDisplay)
    }

    private func displayForCapture() throws -> SCDisplay {
        let saved = Settings.shared.displayID
        let display: SCDisplay?
        if let selectedDisplay, saved == 0 || saved == selectedDisplay.id {
            display = displays.first { selectedDisplay.matches($0.displayID) }
        } else if saved != 0 {
            display = displays.first { $0.displayID == saved }
        } else {
            let mainDisplayID = CGMainDisplayID()
            let main = displays.first { $0.displayID == mainDisplayID }
            display = Settings.shared.codec == .h264 && usesTabletDisplay ? main : pickVirtualDisplay() ?? main
        }
        if display == nil && Settings.shared.codec == .h264 && usesTabletDisplay {
            if let main = displays.first(where: { $0.displayID == CGMainDisplayID() }) { return main }
        }
        guard let display else {
            throw saved != 0 || selectedDisplay != nil ? EngineError.selectedDisplayUnavailable : EngineError.noDisplay
        }
        return display
    }

    private func rememberDisplay(_ display: SCDisplay, persist: Bool = false) {
        let selection = SelectedDisplay(display.displayID)
        selectedDisplay = selection
        if !isVirtualDisplay(display), let uuid = selection.uuid {
            Settings.shared.lastPhysicalDisplay = CFUUIDCreateString(nil, uuid) as String
        }
        if persist || Settings.shared.displayID != 0 {
            Settings.shared.displayID = display.displayID
        }
        state?.selectedDisplayID = display.displayID
    }

    private func publishRemoteDisplayList(_ available: [SCDisplay], to host: H264Host) {
        let mainID = CGMainDisplayID()
        let options = available.map { display in
            RemoteDisplayOption(id: display.displayID, name: String(displayName(display).prefix(80)),
                                isVirtual: isVirtualDisplay(display))
        }.sorted { first, second in
            if first.isVirtual != second.isVirtual { return !first.isVirtual }
            if (first.id == mainID) != (second.id == mainID) { return first.id == mainID }
            let order = first.name.localizedStandardCompare(second.name)
            return order == .orderedSame ? first.id < second.id : order == .orderedAscending
        }

        let physical = options.filter { !$0.isVirtual }
        let saved = Settings.shared.lastPhysicalDisplay
        let previous = physical.first { option in
            guard let saved, let uuid = CGDisplayCreateUUIDFromDisplayID(option.id)?.takeRetainedValue() else {
                return false
            }
            return CFUUIDCreateString(nil, uuid) as String == saved
        }
        host.updateDisplayOptions(options, lastPhysical: previous?.id ?? physical.first?.id ?? 0)
    }

    // MARK: - Start / stop

    func start() async throws {
        guard !wantsStreaming, !transitioning else { return }
        observeSleepWake()
        wantsStreaming = true
        state?.isRunning = true
        if captureSuspended {
            showWaitingStatus()
            return
        }
        do {
            try await startCapture()
        } catch {
            if !wantsStreaming || needsRebuild || captureSuspended { return }
            if error is EngineError || isMissingCaptureSource(error) {
                showWaitingStatus(error.localizedDescription)
                scheduleRecovery()
            } else {
                wantsStreaming = false
                state?.isRunning = false
                throw error
            }
        }
    }

    private func checkCaptureMayStart() throws {
        guard wantsStreaming, !captureSuspended, !needsRebuild else { throw CancellationError() }
    }

    private func startCapture() async throws {
        transitioning = true
        defer { transitioning = false }

        try checkCaptureMayStart()
        // ScreenCaptureKit objects from before sleep or a layout change can
        // remain in memory even when their capture source has disappeared.
        try await loadDisplays()
        try checkCaptureMayStart()
        let display = try displayForCapture()
        rememberDisplay(display)
        let settings = Settings.shared

        linkMode = settings.useUSB ? .usb : .wifi
        if settings.codec == .h264 {
            // H.264 fits the display's logical size to the iPad's pixel budget.
            try await startH264(display: display, scale: settings.scale)
            return
        }

        // Keep the legacy JPEG stream's HiDPI scaling behavior.
        let requestedScale = settings.scale
        let scale = requestedScale == 1.0 ? autoScale(for: display) ?? requestedScale : requestedScale
        let width = evenDimension(Double(display.width) * scale)
        let height = evenDimension(Double(display.height) * scale)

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
        capture.onStopped = { [weak self, weak capture] error in
            Task { @MainActor in
                guard let self, let capture, self.capture === capture else { return }
                await self.captureStopped(error)
            }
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
        self.server = server
        self.capture = capture
        do {
            try await capture.start(display: display, targetFPS: settings.fps, scale: scale)
            try checkCaptureMayStart()
        } catch {
            server.stop()
            self.server = nil
            self.capture = nil
            await capture.stop()
            throw error
        }

        capture.setQuality(settings.autoQuality ? nil : settings.quality,
                           auto: settings.autoQuality)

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
        let virtualDisplayID = isVirtualDisplay(display) ? display.displayID : pickVirtualDisplay()?.displayID
        let host = H264Host(display: display, virtualDisplayID: virtualDisplayID, scale: scale,
                            fps: settings.fps, wifiFPS: androidStream == nil && !settings.androidMode ? settings.wifiFPS : settings.fps,
                            usbPreferred: androidStream?.link.usesUSB ?? settings.useUSB, touchEnabled: settings.touchEnabled,
                            device: usbDevice, androidStream: androidStream, androidMode: settings.androidMode,
                            androidListenerPort: androidListenerPort, usesTabletDisplay: usesTabletDisplay)
        h264 = host
        publishRemoteDisplayList(displays, to: host)
        host.onLink = { [weak self, weak host] link in
            DispatchQueue.main.async {
                guard let self, let host, self.h264 === host else { return }
                self.state?.clientCount = link == nil ? 0 : 1
                self.state?.iPadBattery = nil
                if let link { self.state?.connection = link }
                self.state?.frameSize = host.frameSize
                self.state?.h264Paired = Settings.shared.hasH264Pairing
            }
        }
        host.onBatteryStatus = { [weak self, weak host] battery in
            DispatchQueue.main.async {
                guard let self, let host, self.h264 === host,
                      let state = self.state, state.iPadBattery != battery else { return }
                state.iPadBattery = battery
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
        host.onDisplayRequest = { [weak self, weak host] target, request in
            Task { @MainActor in
                guard let self, let host else { return }
                await self.switchRemoteDisplay(to: target, host: host, preferredVirtual: virtualDisplayID, request: request)
            }
        }
        host.onDisplayWaiting = { [weak self, weak host] waiting in
            DispatchQueue.main.async {
                guard let self, let host, self.h264 === host else { return }
                self.state?.waitingForTabletDisplay = waiting
            }
        }
        host.onBitrates = { [weak self, weak host] rates in
            DispatchQueue.main.async {
                guard let self, let host, self.h264 === host else { return }
                self.state?.h264Bitrates = rates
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
        host.onCaptureStopped = { [weak self, weak host] error in
            Task { @MainActor in
                guard let self, let host, self.h264 === host else { return }
                await self.captureStopped(error)
            }
        }
        do {
            try await host.start()
            try checkCaptureMayStart()
        } catch {
            h264 = nil
            state?.iPadBattery = nil
            await host.stop()
            throw error
        }
        state?.frameSize = host.frameSize
        state?.connection = settings.useUSB ? .usb : .wifi
        state?.h264Paired = settings.hasH264Pairing
        state?.isRunning = true
        state?.statusText = ""
        isRunning = true
    }

    private func switchRemoteDisplay(to target: RemoteDisplaySource, host: H264Host,
                                     preferredVirtual: CGDirectDisplayID?, request: UInt) async {
        while transitioning && h264 === host && !captureSuspended && !needsRebuild {
            try? await Task.sleep(for: .milliseconds(50))
        }
        guard h264 === host, isRunning, !transitioning, !captureSuspended, !needsRebuild else {
            host.rejectDisplaySwitch(request)
            return
        }
        transitioning = true
        defer { transitioning = false }
        do {
            let available = try await ScreenCaptureEngine.availableDisplays().filter {
                CGDisplayIsActive($0.displayID) != 0
            }
            let virtual = available.first { $0.displayID == preferredVirtual && isVirtualDisplay($0) }
                ?? available.first(where: isVirtualDisplay)
            let selected: SCDisplay?
            switch target {
            case .main:
                selected = available.first { $0.displayID == CGMainDisplayID() }
            case .builtIn:
                selected = available.first { CGDisplayIsBuiltin($0.displayID) != 0 }
            case .virtual:
                selected = virtual
            case .id(let id):
                selected = available.first { $0.displayID == id }
            }
            guard h264 === host, !captureSuspended, !needsRebuild else {
                host.rejectDisplaySwitch(request)
                return
            }
            guard let display = selected else {
                publishDisplayList(available)
                publishRemoteDisplayList(available, to: host)
                host.rejectDisplaySwitch(request)
                return
            }
            let scale = CGDisplayIsBuiltin(display.displayID) != 0 ? 1 : Settings.shared.scale
            let size = try await host.switchDisplay(display, scale: scale, virtualDisplayID: virtual?.displayID, request: request)
            guard h264 === host, !captureSuspended, !needsRebuild else { return }
            rememberDisplay(display, persist: true)
            publishDisplayList(available)
            publishRemoteDisplayList(available, to: host)
            state?.frameSize = size
            state?.statusText = ""
        } catch {
            host.rejectDisplaySwitch(request)
            Log.error("Could not switch the H.264 source: \(error.localizedDescription)")
        }
    }

    func stopBeforeQuit() {
        wantsStreaming = false
        recoveryTask?.cancel()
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
        wantsStreaming = false
        needsRebuild = false
        let recovery = recoveryTask
        recovery?.cancel()
        interruptTransport()
        await recovery?.value
        while transitioning { try? await Task.sleep(for: .milliseconds(50)) }
        await stopCapture()
        state?.statusText = ""
        state?.isRunning = false
    }

    private func stopCapture() async {
        guard isRunning || h264 != nil || capture != nil else { return }
        transitioning = true
        isRunning = false
        defer { transitioning = false }
        if let host = h264 {
            h264 = nil
            state?.iPadBattery = nil
            state?.waitingForTabletDisplay = false
            state?.h264Bitrates = Settings.shared.h264Bitrates(for: nil, android: Settings.shared.androidMode)
            await host.stop()
        }

        healthTimer?.invalidate()
        healthTimer = nil

        cursorStream?.stop()
        cursorStream = nil
        let oldCapture = capture
        capture = nil
        await oldCapture?.stop()
        server?.stop()
        if let iproxy, iproxy.isRunning { iproxy.terminate() }
        usbStopWork?.cancel()
        usbStopWork = nil

        server = nil
        iproxy = nil

        isRunning = false
        state?.isRunning = wantsStreaming
        state?.clientCount = 0
        state?.currentFPS = 0
        Log.info("Mirroring stopped")
    }

    // MARK: - Live setting changes

    /// Frame rate can change without interrupting the stream.
    func applyFrameRate() async {
        let fps = Settings.shared.fps
        h264?.updateFPS(fps, wifiFPS: androidStream == nil && !Settings.shared.androidMode ? Settings.shared.wifiFPS : fps)
        await capture?.updateFrameRate(fps)
    }

    func applyBitrate(_ rate: Int, link: AppState.Connection) {
        if let h264 {
            h264.selectBitrate(rate, link: link)
        } else {
            let settings = Settings.shared
            settings.storeH264Bitrate(rate, for: nil, android: settings.androidMode, link: link)
            state?.h264Bitrates = settings.h264Bitrates(for: nil, android: settings.androidMode)
        }
    }

    func applyDisplaySelection() async {
        if let h264, let id = state?.selectedDisplayID, id != 0 {
            h264.selectDisplayFromMac(id)
        } else {
            await applyScale()
        }
    }

    func applyQuality() {
        let s = Settings.shared
        capture?.setQuality(s.autoQuality ? nil : s.quality, auto: s.autoQuality)
    }

    /// Scale changes the resolution, so the stream has to be rebuilt; there
    /// is a brief interruption.
    func applyScale() async {
        requestRecovery()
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

    // MARK: - Capture recovery

    func observeSleepWake() {
        guard !observingSession else { return }
        observingSession = true
        if let session = CGSessionCopyCurrentDictionary() as? [String: Any] {
            screenLocked = session["CGSSessionScreenIsLocked"] as? Bool == true
            sessionInactive = session["kCGSSessionOnConsoleKey"] as? Bool == false
        }
        let center = NSWorkspace.shared.notificationCenter
        let distributed = DistributedNotificationCenter.default()
        observe(center, NSWorkspace.willSleepNotification, "sleep") { $0.sleeping = true }
        observe(center, NSWorkspace.didWakeNotification, "wake") { $0.sleeping = false }
        observe(center, NSWorkspace.sessionDidResignActiveNotification, "session inactive") { $0.sessionInactive = true }
        observe(center, NSWorkspace.sessionDidBecomeActiveNotification, "session active") { $0.sessionInactive = false }
        observe(distributed, .init("com.apple.screenIsLocked"), "screen locked") { $0.screenLocked = true }
        observe(distributed, .init("com.apple.screenIsUnlocked"), "screen unlocked") { $0.screenLocked = false }
    }

    private func observe(_ center: NotificationCenter, _ name: Notification.Name, _ reason: String,
                         change: @escaping @MainActor (Engine) -> Void) {
        center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
            // These notifications are delivered on the main queue. Apply the
            // state change in the callback, in the order the system posts it.
            MainActor.assumeIsolated {
                guard let self else { return }
                change(self)
                self.requestRecovery(reason)
            }
        }
    }

    private func interruptTransport() {
        h264?.stopTransport()
        server?.stop()
    }

    private func showWaitingStatus(_ detail: String? = nil) {
        state?.statusText = captureSuspended
            ? "Stream paused while the Mac is locked or asleep."
            : detail ?? "Waiting for the selected display…"
        state?.currentFPS = 0
    }

    private func requestRecovery(_ reason: String = "capture settings changed") {
        guard wantsStreaming else { return }
        Log.info("Restoring capture: \(reason)")
        needsRebuild = true
        showWaitingStatus()
        interruptTransport()
        scheduleRecovery()
    }

    private func scheduleRecovery() {
        guard recoveryTask == nil, wantsStreaming else { return }
        recoveryTask = Task { @MainActor [weak self] in await self?.recoverCapture() }
    }

    private func recoverCapture() async {
        defer { recoveryTask = nil }
        while wantsStreaming && !Task.isCancelled {
            if transitioning {
                try? await Task.sleep(for: .milliseconds(50))
                continue
            }
            if needsRebuild {
                needsRebuild = false
                await stopCapture()
                continue
            }
            guard !captureSuspended, !isRunning else { return }
            do {
                try await startCapture()
                Log.info("Capture restored")
            } catch {
                guard wantsStreaming, !Task.isCancelled else { return }
                if needsRebuild || captureSuspended { continue }
                if isIntentionalStop(error) {
                    wantsStreaming = false
                    state?.isRunning = false
                    state?.statusText = error.localizedDescription
                    return
                }
                showWaitingStatus(error.localizedDescription)
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    private func isMissingCaptureSource(_ error: Error) -> Bool {
        guard let code = (error as? SCStreamError)?.code else { return false }
        switch code {
        case .noDisplayList, .noCaptureSource, .noWindowList, .failedNoMatchingApplicationContext:
            return true
        default:
            return false
        }
    }

    private func isIntentionalStop(_ error: Error) -> Bool {
        guard let code = (error as? SCStreamError)?.code else { return false }
        switch code {
        case .userStopped, .userDeclined, .missingEntitlements:
            return true
        default:
            return false
        }
    }

    private func captureStopped(_ error: Error) async {
        guard wantsStreaming, !needsRebuild else { return }
        if !captureSuspended && isIntentionalStop(error) {
            await stop()
            state?.statusText = error.localizedDescription
        } else {
            requestRecovery(error.localizedDescription)
        }
    }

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
        if let selectedDisplay, CGDisplayIsActive(selectedDisplay.id) == 0 {
            requestRecovery("selected display became unavailable")
            return
        }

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
    case selectedDisplayUnavailable

    var errorDescription: String? {
        switch self {
        case .noDisplay:
            return "Waiting for an available display…"
        case .selectedDisplayUnavailable:
            return "Waiting for the selected display to become available."
        }
    }
}

// MARK: - Helpers

func evenDimension(_ value: Double) -> Int {
    let v = Int(value)
    return v - (v % 2)
}
