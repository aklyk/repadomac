import AppKit
import CoreMedia
import CoreVideo
import ScreenCaptureKit
import VideoToolbox

struct H264HostError: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

final class H264Host: NSObject, SCStreamOutput, SCStreamDelegate {
    private struct CaptureSource {
        let display: SCDisplay
        let width: Int
        let height: Int

        init(_ display: SCDisplay, scale: Double, maximum: CGSize) {
            self.display = display
            let clamped = min(scale, maximum.width / Double(display.width), maximum.height / Double(display.height))
            width = max(2, evenDimension(Double(display.width) * clamped))
            height = max(2, evenDimension(Double(display.height) * clamped))
        }

        var size: CGSize { CGSize(width: width, height: height) }
        var isBuiltIn: Bool { CGDisplayIsBuiltin(display.displayID) != 0 }
    }

    private struct PendingCapture {
        let stream: SCStream
        let fps: Int
        var firstPicture: CMSampleBuffer?
        var error: Error?
    }

    private struct CaptureRegion: Equatable {
        let wire: Data
        let rect: CGRect

        init?(_ wire: Data, display: SCDisplay) {
            guard wire.count == 8 else { return nil }
            let edges = stride(from: 0, to: wire.count, by: 2)
                .map { CGFloat(H264Wire.number(Data(wire.dropFirst($0).prefix(2)))) / 65535 }
            guard edges[2] > edges[0], edges[3] > edges[1] else { return nil }
            let rect = CGRect(x: edges[0] * CGFloat(display.width), y: edges[1] * CGFloat(display.height),
                              width: (edges[2] - edges[0]) * CGFloat(display.width),
                              height: (edges[3] - edges[1]) * CGFloat(display.height))
            guard rect.width >= 2, rect.height >= 2,
                  rect.width < CGFloat(display.width) || rect.height < CGFloat(display.height) else { return nil }
            self.wire = wire
            self.rect = rect
        }
    }

    var frameSize: CGSize { queue.sync { source.size } }

    private var source: CaptureSource
    private var maxVideoSize: CGSize
    private var captureScale: Double
    private let androidStream: AndroidStreamProfile?
    private let androidMode: Bool
    private var usesAndroid: Bool { androidMode || androidStream != nil }
    private var androidUSBActive: Bool {
        androidStream?.link.usesUSB ?? (androidMode && transportInUse == .usb)
    }
    private let queue: DispatchQueue
    private let transport: H264Transport
    private let mouse: MouseInput
    private let keyboard = RemoteKeyboard()
    private let clipboard: RemoteClipboard
    private var capture: SCStream?
    private var lastPicture: CVImageBuffer?
    private var androidIdleFrameCheck: DispatchWorkItem?
    private var androidLastScreenFrameAt = DispatchTime.now()
    private var androidIdleFramesRemaining = 0
    private var androidEncoderTime = CMTime.zero
    private var androidAudioTimestamps: [Int64: UInt32] = [:]
    private var androidUSBRateCanReset = true
    private var configuredFPS = 0
    private var configuredSize = CGSize.zero
    private var configuredAudio = false
    private var audioOutputAttached = false
    private var configurationUpdate: SCStream?
    private var pendingCapture: PendingCapture?
    private var requestedRegion: CaptureRegion?
    private var configuredRegion: CaptureRegion?
    private var encodedRegion: CaptureRegion?
    private var verifyRegionFrames = false
    private var retriedRegionReset = false
    private var regionNeedsKeyframe = false
    private var encoder: VTCompressionSession?
    private var watchdog: DispatchSourceTimer?
    private var generation: UInt = 1
    private var targetFPS: Int
    private var wifiFPS: Int
    private var appliedBitrate: Int?
    private var encoderUsesWiFi = false
    private var nextPictureTime = -Double.infinity
    private var clientReady = false
    private var stopped = false
    private var touchEnabled: Bool
    private var remoteControls = false
    private var extendedControls = false
    private var systemAudioEnabled = Settings.shared.systemAudioEnabled
    private var wantsAudio: Bool { extendedControls && systemAudioEnabled && !waitingForTabletDisplay }
    private var virtualDisplayID: CGDirectDisplayID?
    private var displayControls = false
    private var displayListSubscribed = false
    private var displayOptions: [RemoteDisplayOption] = []
    private var lastPhysicalDisplayID: UInt32 = 0
    private var publishedDisplayList: RemoteDisplayList?
    private var changingDisplay = false
    private let usesTabletDisplay: Bool
    private var waitingForTabletDisplay = false
    private var displayRequestID: UInt = 0
    private var rememberDisplayRequest = false
    private var displayRevision: UInt32 = 0
    private var displayToPresent: UInt32 = 0
    private var publishedDisplayFlags: UInt8?
    private var brightnessModes: UInt8 = 0
    private var brightnessTimer: DispatchSourceTimer?
    private var brightnessReading = false
    private var brightnessSnapshot = false
    private var lastBrightness: Data?
    private var inputBlocked: Bool { waitingForTabletDisplay || changingDisplay || displayToPresent != 0 }
    private var controlEpoch: UInt = 0
    private var focusRevision: UInt = 0
    private var transportInUse: AppState.Connection?
    private var bitrateSubscribed = false
    private var lastSequence: UInt32 = 0
    private var unacknowledged = [UInt32]()
    private var inEncoder = 0
    private var wantsKeyframe = true
    private var lastConfig: Data?
    private var captured = 0
    private var encoded = 0
    private var throttled = 0
    private var sentBytes = 0
    private var heartbeats = 0
    private var receiptMS: [Double] = []
    private var sentAt: [UInt32: DispatchTime] = [:]
    private var drawnFPS: Double = 0
    private var decodeMS: Double = 0
    private var outstandingLimit: Int { transportInUse == .wifi ? 7 : 6 }
    private var captureFPS: Int { max(targetFPS, wifiFPS) }
    private var linkFPS: Int { transportInUse == .wifi ? wifiFPS : targetFPS }

    var onLink: ((AppState.Connection?) -> Void)?
    var onBatteryStatus: ((IPadBatteryStatus?) -> Void)?
    var onModeRequest: ((Bool) -> Void)?
    var onSystemAudioChanged: ((Bool) -> Void)?
    var onDisplayRequest: ((RemoteDisplaySource, UInt) -> Void)?
    var onBitrates: ((H264Bitrates) -> Void)?
    var onDisplayWaiting: ((Bool) -> Void)?
    var onStats: ((Double, Double, Double) -> Void)?
    var onError: ((String) -> Void)?
    var onCaptureStopped: ((Error) -> Void)?

    @MainActor
    init(display: SCDisplay, virtualDisplayID: CGDirectDisplayID?, scale: Double, fps: Int, wifiFPS: Int,
         usbPreferred: Bool, touchEnabled: Bool, device: String?, androidStream: AndroidStreamProfile? = nil,
         androidMode: Bool = false, androidListenerPort: UInt16? = nil, usesTabletDisplay: Bool = true) {
        let platformSize = androidMode ? (usbPreferred ? AndroidStreamProfile.usbSize : AndroidStreamProfile.wifiSize)
            : CGSize(width: 1024, height: 768)
        let maximum = androidStream?.maxVideoSize ?? platformSize
        maxVideoSize = maximum
        captureScale = scale
        source = CaptureSource(display, scale: scale, maximum: maximum)
        self.androidStream = androidStream
        self.androidMode = androidMode
        self.usesTabletDisplay = usesTabletDisplay && androidStream == nil
        self.virtualDisplayID = virtualDisplayID
        targetFPS = fps
        self.wifiFPS = wifiFPS
        self.touchEnabled = touchEnabled
        mouse = MouseInput(displayID: display.displayID)
        clipboard = RemoteClipboard()
        let queue = DispatchQueue(label: "ipadscreen.h264", qos: .userInteractive)
        self.queue = queue
        transport = H264Transport(queue: queue, usbPreferred: usbPreferred, device: device,
                                  androidLink: androidStream?.link, androidMode: androidMode,
                                  androidListenerPort: androidListenerPort)
        super.init()
        transport.onLink = { [weak self] in self?.linkChanged($0) }
        transport.onControl = { [weak self] in self?.control($0, $1) }
        transport.onModeRequest = { [weak self] in self?.onModeRequest?($0) }
        transport.onError = { [weak self] in self?.onError?($0) }
    }

    func start() async throws {
        let wifi = androidStream.map { !$0.link.usesUSB } ?? (androidMode && !Settings.shared.useUSB)
        let bitrate = targetBitrate(wifi: wifi)
        let (capture, size, fps) = try queue.sync {
            guard !stopped else { throw CancellationError() }
            encoder = try makeEncoder(for: source, fps: targetFPS, bitrate: bitrate, wifi: wifi)
            appliedBitrate = bitrate
            encoderUsesWiFi = wifi
            let capture = makeCapture(for: source, fps: captureFPS)
            self.capture = capture
            configuredFPS = captureFPS
            configuredSize = source.size
            return (capture, source.size, targetFPS)
        }
        do {
            try capture.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)
            try await capture.startCapture()
            try queue.sync {
                guard !stopped else { throw CancellationError() }
                try transport.start()
                let timer = DispatchSource.makeTimerSource(queue: queue)
                timer.schedule(deadline: .now() + 1, repeating: .seconds(1))
                timer.setEventHandler { [weak self] in self?.tick() }
                watchdog = timer
                timer.resume()
            }
        } catch {
            await stop()
            throw error
        }
        Log.info("H.264 capture \(Int(size.width))×\(Int(size.height)) @ \(fps) fps")
    }

    func stop() async {
        stopTransport()
        let oldCapture = queue.sync {
            let oldCapture = capture
            capture = nil
            lastPicture = nil
            if let encoder { VTCompressionSessionInvalidate(encoder) }
            encoder = nil
            return oldCapture
        }
        try? await oldCapture?.stopCapture()
    }

    func updateDisplayOptions(_ options: [RemoteDisplayOption], lastPhysical: UInt32) {
        queue.async { [weak self] in
            guard let self, !self.stopped else { return }
            self.displayOptions = options
            let current = self.source.display.displayID
            self.lastPhysicalDisplayID = options.contains(where: { $0.id == current && !$0.isVirtual })
                ? current : lastPhysical
            let virtual = options.filter(\.isVirtual)
            if virtual.contains(where: { $0.id == current }) {
                self.virtualDisplayID = current
            } else if !virtual.contains(where: { $0.id == self.virtualDisplayID }) {
                self.virtualDisplayID = virtual.first?.id
            }
            self.publishDisplayState()
        }
    }

    /// Prepare capture before retiring the old source. Transport, pairing, and
    /// clipboard state belong to the host and stay live throughout the switch.
    func switchDisplay(_ display: SCDisplay, scale: Double, virtualDisplayID: CGDirectDisplayID?,
                       request: UInt) async throws -> CGSize {
        let next = CaptureSource(display, scale: scale, maximum: queue.sync { maxVideoSize })
        let candidate: SCStream? = try queue.sync {
            guard !stopped, changingDisplay, request == displayRequestID, pendingCapture == nil else {
                throw H264HostError("A display switch is unavailable.")
            }
            self.virtualDisplayID = virtualDisplayID
            if source.display.displayID == display.displayID, source.size == next.size {
                finishDisplaySelection(display.displayID)
                publishDisplayState(force: true)
                primePicture()
                refreshCaptureConfiguration()
                return nil
            }
            let stream = makeCapture(for: next, fps: captureFPS)
            pendingCapture = PendingCapture(stream: stream, fps: captureFPS)
            return stream
        }
        guard let candidate else { return next.size }

        let previous: SCStream?
        do {
            try candidate.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)
            try await candidate.startCapture()
            try await waitForPicture(from: candidate)
            previous = try queue.sync {
                guard !stopped, request == displayRequestID, let pending = pendingCapture, pending.stream === candidate else {
                    throw H264HostError("The display switch ended with the stream.")
                }
                if let error = pending.error { throw error }
                let wifi = transportInUse == .wifi
                let rate = targetBitrate(wifi: wifi)
                let replacement = try makeEncoder(for: next, fps: linkFPS, bitrate: rate, wifi: wifi)

                let previous = capture
                capture = candidate
                captureScale = scale
                configuredFPS = pending.fps
                configuredSize = next.size
                configuredAudio = false
                audioOutputAttached = false
                configurationUpdate = nil
                pendingCapture = nil
                requestedRegion = nil
                configuredRegion = nil
                encodedRegion = nil
                verifyRegionFrames = false
                retriedRegionReset = false
                source = next
                lastPicture = nil
                if displayOptions.contains(where: { $0.id == display.displayID && !$0.isVirtual }) {
                    lastPhysicalDisplayID = display.displayID
                }
                if usesAndroid && remoteControls { sendCapabilities() }
                mouse.useDisplay(display.displayID)
                invalidateFocusCheck()
                replaceEncoder(replacement, bitrate: rate, wifi: wifi)
                nextPictureTime = -.infinity
                finishDisplaySelection(display.displayID)
                if displayControls {
                    displayRevision &+= 1
                    if displayRevision == 0 { displayRevision = 1 }
                    displayToPresent = displayRevision
                    publishDisplayState(force: true)
                }
                if let picture = pending.firstPicture, let image = picture.imageBuffer {
                    rememberPicture(image)
                    encode(image, at: picture.presentationTimeStamp, firstPictureOfSource: true)
                }
                refreshCaptureConfiguration()
                return previous
            }
        } catch {
            queue.sync { if pendingCapture?.stream === candidate { pendingCapture = nil } }
            try? await candidate.stopCapture()
            throw error
        }
        try? await previous?.stopCapture()
        Log.info("H.264 display source \(display.displayID) · \(next.width)×\(next.height)")
        return next.size
    }

    private func waitForPicture(from stream: SCStream) async throws {
        let deadline = ContinuousClock.now + .seconds(2)
        while ContinuousClock.now < deadline {
            let ready = try queue.sync {
                guard !stopped, let pending = pendingCapture, pending.stream === stream else {
                    throw H264HostError("The display switch ended with the stream.")
                }
                if let error = pending.error { throw error }
                return pending.firstPicture != nil
            }
            if ready { return }
            try await Task.sleep(for: .milliseconds(15))
        }
        throw H264HostError("The selected display did not produce a frame.")
    }

    func rejectDisplaySwitch(_ request: UInt) {
        queue.async { [weak self] in
            guard let self, self.changingDisplay, request == self.displayRequestID else { return }
            self.changingDisplay = false
            self.publishDisplayState(force: true, failed: self.rememberDisplayRequest)
        }
    }

    func stopTransport() {
        queue.sync {
            guard !stopped else { return }
            stopped = true
            watchdog?.cancel()
            androidIdleFrameCheck?.cancel()
            androidIdleFrameCheck = nil
            transport.stop()
        }
    }

    func setUSBPreferred(_ preferred: Bool) {
        queue.async { [weak self] in self?.transport.setUSBPreferred(preferred) }
    }

    func setTouchEnabled(_ enabled: Bool) {
        queue.async { [weak self] in
            guard let self else { return }
            self.touchEnabled = enabled
            if !enabled {
                self.mouse.releaseInputs()
                self.invalidateFocusCheck()
            }
        }
    }

    func refreshClipboardSync() {
        queue.async { [weak self] in self?.announceRemoteControls() }
    }

    func forgetPairedDevices() {
        queue.async { [weak self] in
            Settings.shared.forgetH264Devices()
            self?.transport.invalidateWiFiPairing()
        }
    }

    func selectDisplayFromMac(_ id: CGDirectDisplayID) {
        queue.async { [weak self] in self?.requestDisplay(.id(id)) }
    }

    func selectBitrate(_ rate: Int, link: AppState.Connection) {
        queue.async { [weak self] in self?.applyBitrate(rate, link: link) }
    }

    func updateFPS(_ fps: Int, wifiFPS: Int) {
        queue.async { [weak self] in
            guard let self, !self.stopped, self.targetFPS != fps || self.wifiFPS != wifiFPS else { return }
            self.targetFPS = fps
            self.wifiFPS = wifiFPS
            self.nextPictureTime = -.infinity
            self.updateEncoderRate()
            self.refreshCaptureConfiguration()
        }
    }

    func setSystemAudioEnabled(_ enabled: Bool) {
        queue.async { [weak self] in self?.applySystemAudio(enabled) }
    }

    private func applySystemAudio(_ enabled: Bool) {
        guard !stopped else { return }
        if systemAudioEnabled != enabled {
            systemAudioEnabled = enabled
            Settings.shared.systemAudioEnabled = enabled
            onSystemAudioChanged?(enabled)
        }
        announceSystemAudio()
        refreshCaptureConfiguration()
    }

    private func announceSystemAudio() {
        if extendedControls {
            transport.send(RemoteControlRecord.audioSetting, Data([systemAudioEnabled ? 1 : 0]))
        }
    }

    private func refreshCaptureConfiguration() {
        guard !stopped, let capture, configurationUpdate == nil else { return }
        let audio = wantsAudio
        let fps = captureFPS
        let size = source.size
        let region = requestedRegion
        let regionChanged = configuredRegion != region
        let sizeChanged = configuredSize != size
        guard configuredAudio != audio || configuredFPS != fps || sizeChanged || regionChanged else { return }
        if audio && !audioOutputAttached {
            do {
                try capture.addStreamOutput(self, type: .audio, sampleHandlerQueue: queue)
                audioOutputAttached = true
            } catch {
                onError?("Could not capture system audio: \(error.localizedDescription)")
                applySystemAudio(false)
                return
            }
        }

        // Apply FPS, audio and crop changes in order, including edits while
        // a previous configuration update is in flight.
        let previousAudio = configuredAudio
        let previousRegion = configuredRegion
        if regionChanged { verifyRegionFrames = true }
        configurationUpdate = capture
        capture.updateConfiguration(configuration(for: source, fps: fps, audio: audio, region: region)) { [weak self, weak capture] error in
            self?.queue.async { [weak self, weak capture] in
                guard let self, let capture, !self.stopped, self.capture === capture else { return }
                self.configurationUpdate = nil
                self.configuredFPS = fps
                self.configuredSize = size
                self.configuredAudio = audio
                self.configuredRegion = region
                if region == nil && error == nil { self.retriedRegionReset = false }
                if let error {
                    if sizeChanged {
                        self.onCaptureStopped?(error)
                        return
                    }
                    if regionChanged {
                        Log.debug("H.264 region update failed: \(error.localizedDescription)")
                        if region != nil, self.requestedRegion == region {
                            // Restore a verified full-size feed on crop failure.
                            self.requestedRegion = nil
                        } else if region == nil, self.requestedRegion == nil, !self.retriedRegionReset {
                            self.retriedRegionReset = true
                            self.configuredRegion = previousRegion
                        } else if region == nil, self.requestedRegion == nil {
                            self.onError?("Could not restore the full display: \(error.localizedDescription)")
                        }
                    } else {
                        self.onError?("Could not update the capture settings: \(error.localizedDescription)")
                    }
                    if audio != previousAudio, audio && self.wantsAudio {
                        self.configuredAudio = previousAudio
                        self.applySystemAudio(false)
                        return
                    }
                    if audio != previousAudio, !audio, self.audioOutputAttached {
                        if (try? capture.removeStreamOutput(self, type: .audio)) != nil {
                            self.audioOutputAttached = false
                        }
                    }
                }
                self.refreshCaptureConfiguration()
            }
        }
    }

    private func updateEncoderRate() {
        guard let encoder else { return }
        let fps = linkFPS
        VTSessionSetProperty(encoder, key: kVTCompressionPropertyKey_ExpectedFrameRate, value: NSNumber(value: fps))
        VTSessionSetProperty(encoder, key: kVTCompressionPropertyKey_MaxKeyFrameInterval, value: NSNumber(value: fps))
        updateEncoderBitrate()
    }

    private func targetBitrate(wifi: Bool) -> Int {
        if let androidStream { return androidStream.bitrate }
        return tabletBitrates[wifi ? .wifi : .usb] * 1_000
    }

    private func updateEncoderBitrate(force: Bool = false) {
        guard !stopped, let link = transportInUse else { return }
        _ = installBitrate(targetBitrate(wifi: link == .wifi), link: link, force: force)
    }

    private var tabletBitrates: H264Bitrates {
        Settings.shared.h264Bitrates(for: transport.activeDeviceID, android: androidMode)
    }

    private func applyBitrate(_ rate: Int, link: AppState.Connection) {
        guard !stopped, androidStream == nil else { return }
        if Settings.h264BitratePresets(android: androidMode, link: link).contains(rate),
           transportInUse != link || installBitrate(rate * 1_000, link: link) {
            Settings.shared.storeH264Bitrate(rate, for: transport.activeDeviceID, android: androidMode, link: link)
            if transportInUse == link { primePicture() }
        }
        announceBitrates()
    }

    private func announceBitrates() {
        let saved = tabletBitrates
        let active = appliedBitrate.map { $0 / 1_000 }
        let link = transportInUse
        onBitrates?(H264Bitrates(usb: link == .usb ? active ?? saved.usb : saved.usb,
                                wifi: link == .wifi ? active ?? saved.wifi : saved.wifi))
        guard bitrateSubscribed, let link else { return }
        let fixed = androidStream != nil
        let presets = fixed ? [] : Settings.h264BitratePresets(android: androidMode, link: link)
        transport.send(H264BitrateRecord.kind, H264BitrateRecord.state(link: link,
            current: active ?? saved[link], presets: presets))
    }

    private func installBitrate(_ rate: Int, link: AppState.Connection, force: Bool = false) -> Bool {
        let wifi = link == .wifi
        guard force || appliedBitrate != rate || encoderUsesWiFi != wifi else { return true }

        // Some hardware encoders accept a property update after their first
        // picture but continue to encode at the original rate. Prepare the
        // new encoder first and keep the existing transport and ACK window.
        do {
            let replacement = try makeEncoder(for: source, fps: linkFPS, bitrate: rate, wifi: wifi)
            replaceEncoder(replacement, bitrate: rate, wifi: wifi)
            Log.debug("H.264 \(link.rawValue) target bitrate: \(rate / 1_000) kbps")
            return true
        } catch {
            onError?("Could not apply the H.264 bitrate. \(error.localizedDescription)")
            return false
        }
    }

    private func replaceEncoder(_ replacement: VTCompressionSession, bitrate: Int, wifi: Bool) {
        generation &+= 1
        inEncoder = 0
        lastConfig = nil
        wantsKeyframe = true
        regionNeedsKeyframe = false
        if let encoder { VTCompressionSessionInvalidate(encoder) }
        encoder = replacement
        androidEncoderTime = .zero
        androidAudioTimestamps.removeAll(keepingCapacity: true)
        appliedBitrate = bitrate
        encoderUsesWiFi = wifi
    }

    private func meetsCadence(_ timestamp: CMTime) -> Bool {
        let pts = timestamp.seconds
        guard pts.isFinite else { return true }
        let period = 1.0 / Double(linkFPS)
        if pts - nextPictureTime >= period { nextPictureTime = pts }
        guard pts + 0.002 >= nextPictureTime else { return false }
        nextPictureTime += period
        return true
    }

    private func makeCapture(for source: CaptureSource, fps: Int) -> SCStream {
        SCStream(filter: SCContentFilter(display: source.display, excludingWindows: []),
                 configuration: configuration(for: source, fps: fps), delegate: self)
    }

    private func configuration(for source: CaptureSource, fps: Int, audio: Bool = false,
                               region: CaptureRegion? = nil) -> SCStreamConfiguration {
        let config = SCStreamConfiguration()
        config.width = source.width
        config.height = source.height
        config.pixelFormat = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        // Keep enough samples for the encoder cadence on a 60 Hz display.
        // In particular, 45 FPS needs three of every four refreshes.
        let samplingRate = fps > 30 ? 120 : (fps == 24 ? 30 : fps)
        config.minimumFrameInterval = CMTime(value: 1, timescale: CMTimeScale(samplingRate))
        config.queueDepth = 3
        config.showsCursor = true
        config.scalesToFit = true
        if let region {
            // The iPad restores the selected aspect ratio when presenting
            // this texture, so the hardware encoder keeps its fixed size.
            config.sourceRect = region.rect
            config.preservesAspectRatio = false
        }
        if audio {
            config.capturesAudio = true
            config.sampleRate = H264Audio.sampleRate
            config.channelCount = 1
        }
        return config
    }

    private func makeEncoder(for source: CaptureSource, fps: Int, bitrate: Int, wifi: Bool) throws -> VTCompressionSession {
        var session: VTCompressionSession?
        let hardware = [kVTVideoEncoderSpecification_RequireHardwareAcceleratedVideoEncoder: true] as CFDictionary
        let status = VTCompressionSessionCreate(allocator: nil, width: Int32(source.width), height: Int32(source.height),
            codecType: kCMVideoCodecType_H264, encoderSpecification: hardware, imageBufferAttributes: nil,
            compressedDataAllocator: nil, outputCallback: { context, tag, status, _, sample in
                guard let context, let tag else { return }
                let host = Unmanaged<H264Host>.fromOpaque(context).takeUnretainedValue()
                host.queue.async { host.handleEncoded(sample, status: status, epoch: UInt(bitPattern: tag)) }
            }, refcon: Unmanaged.passUnretained(self).toOpaque(), compressionSessionOut: &session)
        guard status == noErr, let session else { throw H264HostError("Hardware H.264 encoder: \(status)") }
        let values: [(CFString, CFTypeRef)] = [
            (kVTCompressionPropertyKey_RealTime, kCFBooleanTrue),
            (kVTCompressionPropertyKey_AllowFrameReordering, kCFBooleanFalse),
            (kVTCompressionPropertyKey_ProfileLevel, kVTProfileLevel_H264_Baseline_AutoLevel),
            (kVTCompressionPropertyKey_ExpectedFrameRate, NSNumber(value: fps)),
            (kVTCompressionPropertyKey_MaxKeyFrameInterval, NSNumber(value: fps)),
            (kVTCompressionPropertyKey_AverageBitRate, NSNumber(value: bitrate))
        ]
        for (key, value) in values {
            let result = VTSessionSetProperty(session, key: key, value: value)
            guard result == noErr else { throw H264HostError("Encoder setting \(key): \(result)") }
        }
        if wifi || usesAndroid {
            // The USB Android profile needs a peak limit after a long static scene.
            let peak = wifi ? bitrate + 1_400_000 : bitrate
            let limits = [peak / 8, 1]
            let status = VTSessionSetProperty(session, key: kVTCompressionPropertyKey_DataRateLimits, value: limits as CFArray)
            if status != noErr { Log.debug("H.264 bitrate limit: \(status)") }
        }
        let result = VTCompressionSessionPrepareToEncodeFrames(session)
        guard result == noErr else { throw H264HostError("Prepare H.264 encoder: \(result)") }
        return session
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sample: CMSampleBuffer, of type: SCStreamOutputType) {
        if type == .audio {
            guard stream === capture, wantsAudio, let packet = H264Audio.packet(sample) else { return }
            sentBytes += transport.send(H264Audio.samples, packet)
            return
        }
        guard type == .screen, let image = sample.imageBuffer else { return }
        let info = (CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]])?.first
        if let raw = info?[.status] as? Int, raw != SCFrameStatus.complete.rawValue { return }
        if stream === pendingCapture?.stream {
            pendingCapture?.firstPicture = sample
        } else if stream === capture, acceptRegionFrame(info) {
            if usesAndroid && (CVPixelBufferGetWidth(image) != source.width || CVPixelBufferGetHeight(image) != source.height) { return }
            rememberPicture(image)
            encode(image, at: sample.presentationTimeStamp)
        }
    }

    private func rememberPicture(_ image: CVImageBuffer) {
        guard usesAndroid || !clientReady || waitingForTabletDisplay else { return }
        lastPicture = image
        guard usesAndroid else { return }
        androidLastScreenFrameAt = .now()
        // A fresh format needs to fill both the decoder and its display queue.
        androidIdleFramesRemaining = lastConfig == nil || regionNeedsKeyframe ? 8 : 3
        if clientReady && androidIdleFrameCheck == nil {
            checkAndroidIdleFrames(at: androidLastScreenFrameAt + .milliseconds(45))
        }
    }

    private func checkAndroidIdleFrames(at deadline: DispatchTime) {
        let work = DispatchWorkItem { [weak self] in self?.flushAndroidIdleFrames() }
        androidIdleFrameCheck = work
        queue.asyncAfter(deadline: deadline, execute: work)
    }

    private func flushAndroidIdleFrames() {
        androidIdleFrameCheck = nil
        guard clientReady, !stopped, encodedRegion == requestedRegion, let image = lastPicture,
              androidIdleFramesRemaining > 0 else { return }
        let idleAt = androidLastScreenFrameAt + .milliseconds(45)
        if DispatchTime.now() < idleAt {
            checkAndroidIdleFrames(at: idleAt)
            return
        }
        // The Tegra decoder queues a few pictures before it produces output.
        // Supply the tail of a static burst, then let the encoder idle again.
        if inEncoder + unacknowledged.count < outstandingLimit {
            encode(image, at: CMClockGetTime(CMClockGetHostTimeClock()))
            androidIdleFramesRemaining -= 1
        }
        if androidIdleFramesRemaining > 0 {
            let frameInterval = Int(ceil(1000.0 / Double(linkFPS)))
            checkAndroidIdleFrames(at: .now() + .milliseconds(frameInterval))
        }
    }

    private func acceptRegionFrame(_ info: [SCStreamFrameInfo: Any]?) -> Bool {
        guard verifyRegionFrames else { return true }
        guard let value = info?[.screenRect] as? NSDictionary,
              let screenRect = CGRect(dictionaryRepresentation: value as CFDictionary) else { return false }
        let display = CGDisplayBounds(source.display.displayID)
        func matches(_ rect: CGRect) -> Bool {
            abs(rect.minX - screenRect.minX) < 0.02 && abs(rect.minY - screenRect.minY) < 0.02 &&
            abs(rect.width - screenRect.width) < 0.02 && abs(rect.height - screenRect.height) < 0.02
        }
        let region: CaptureRegion?
        if matches(display) {
            region = nil
            if configuredRegion == nil && requestedRegion == nil && configurationUpdate == nil {
                verifyRegionFrames = false
            }
        } else if let requestedRegion,
                  matches(requestedRegion.rect.offsetBy(dx: display.minX, dy: display.minY)) {
            region = requestedRegion
        } else {
            return false
        }
        if encodedRegion != region {
            encodedRegion = region
            // Ignore callbacks for previous geometry. The next frame is an
            // IDR in the same encoder and carries its own coordinates.
            generation &+= 1
            inEncoder = 0
            wantsKeyframe = true
            regionNeedsKeyframe = true
            nextPictureTime = -.infinity
            Log.debug("H.264 \(region == nil ? "full display restored" : "sharp region active")")
        }
        return true
    }

    private func encode(_ image: CVImageBuffer, at timestamp: CMTime, firstPictureOfSource: Bool = false) {
        captured += 1
        guard clientReady, !waitingForTabletDisplay, let encoder, meetsCadence(timestamp) else { return }
        guard firstPictureOfSource || (inEncoder < 3 && inEncoder + unacknowledged.count < outstandingLimit)
        else { throttled += 1; return }
        let frameProperties = wantsKeyframe ? [kVTEncodeFrameOptionKey_ForceKeyFrame: true] as CFDictionary : nil
        wantsKeyframe = false
        inEncoder += 1
        let presentationTime: CMTime
        let duration: CMTime
        if usesAndroid {
            // Idle capture and Wi-Fi backpressure can leave seconds between
            // pictures. Keep those gaps out of VideoToolbox's bitrate budget.
            duration = CMTime(value: 1, timescale: CMTimeScale(linkFPS))
            presentationTime = androidEncoderTime
            androidEncoderTime = androidEncoderTime + duration
            if wantsAudio, let audioTime = H264Audio.timestamp(timestamp) {
                if androidAudioTimestamps.count >= 32 { androidAudioTimestamps.removeAll(keepingCapacity: true) }
                androidAudioTimestamps[encoderTimeKey(presentationTime)] = audioTime
            }
        } else {
            presentationTime = timestamp
            duration = .invalid
        }
        let status = VTCompressionSessionEncodeFrame(encoder, imageBuffer: image,
            presentationTimeStamp: presentationTime, duration: duration, frameProperties: frameProperties,
            sourceFrameRefcon: UnsafeMutableRawPointer(bitPattern: generation), infoFlagsOut: nil)
        if status != noErr {
            androidAudioTimestamps.removeValue(forKey: encoderTimeKey(presentationTime))
            inEncoder -= 1
            wantsKeyframe = true
            Log.debug("Encode submission: \(status)")
        }
    }

    private func encoderTimeKey(_ time: CMTime) -> Int64 {
        CMTimeConvertScale(time, timescale: 1_000_000_000, method: .roundHalfAwayFromZero).value
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        queue.async { [weak self] in
            guard let self, !self.stopped else { return }
            if stream === self.pendingCapture?.stream {
                self.pendingCapture?.error = error
            } else if stream === self.capture {
                let cause = error as NSError
                Log.error("H.264 capture stopped [\(cause.domain) \(cause.code)]: \(error.localizedDescription)")
                self.onCaptureStopped?(error)
            }
        }
    }

    private func handleEncoded(_ sample: CMSampleBuffer?, status: OSStatus, epoch: UInt) {
        guard epoch == generation else { return }
        inEncoder -= 1
        guard clientReady else { return }
        guard status == noErr, let sample, let format = sample.formatDescription, let block = sample.dataBuffer else {
            wantsKeyframe = true
            return
        }
        let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false) as? [[String: Any]]
        let keyframe = attachments?.first?[kCMSampleAttachmentKey_NotSync as String] as? Bool != true
        if regionNeedsKeyframe && !keyframe {
            wantsKeyframe = true
            return
        }
        if keyframe, let exts = CMFormatDescriptionGetExtension(format, extensionKey: kCMFormatDescriptionExtension_SampleDescriptionExtensionAtoms) as? [String: Data],
           let avcc = exts["avcC"], avcc != lastConfig {
            lastConfig = avcc
            let header = H264Wire.be(UInt16(source.width)) + H264Wire.be(UInt16(source.height))
            sentBytes += transport.send(0x48, header + avcc)     // H
        }
        guard lastConfig != nil else { wantsKeyframe = true; return }
        let time: UInt32?
        if usesAndroid {
            let capturedAt = androidAudioTimestamps.removeValue(forKey: encoderTimeKey(sample.presentationTimeStamp))
            time = wantsAudio ? capturedAt : nil
        } else {
            time = wantsAudio ? H264Audio.timestamp(sample.presentationTimeStamp) : nil
        }
        let size = CMBlockBufferGetDataLength(block)
        let headerSize = (time == nil ? 5 : 9) + (encodedRegion?.wire.count ?? 0)
        guard size > 0, size <= H264Wire.maxVideoBytes - headerSize else { wantsKeyframe = true; return }
        var data = Data(count: size)
        let result = data.withUnsafeMutableBytes { CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: size, destination: $0.baseAddress!) }
        guard result == noErr else { wantsKeyframe = true; return }
        regionNeedsKeyframe = false

        lastSequence &+= 1
        unacknowledged.append(lastSequence)
        sentAt[lastSequence] = .now()
        encoded += 1
        let flags: UInt8 = (keyframe ? 1 : 0) | (encodedRegion == nil ? 0 : 2)
        var header = H264Wire.be(lastSequence) + Data([flags])
        var type: UInt8 = 0x56  // V
        if let time {
            header.append(H264Wire.be(time))
            type = H264Audio.timedVideo
        }
        if let encodedRegion { header.append(encodedRegion.wire) }
        sentBytes += transport.send(type, header + data)
    }

    private func linkChanged(_ link: AppState.Connection?) {
        generation &+= 1
        clientReady = link != nil
        transportInUse = link
        bitrateSubscribed = false
        displayRequestID &+= 1
        changingDisplay = false
        setDisplayWaiting(false)
        controlEpoch &+= 1
        remoteControls = false
        extendedControls = false
        requestedRegion = nil
        displayControls = false
        displayListSubscribed = false
        publishedDisplayList = nil
        displayToPresent = 0
        publishedDisplayFlags = nil
        brightnessTimer?.cancel()
        brightnessTimer = nil
        brightnessModes = 0
        brightnessSnapshot = false
        lastBrightness = nil
        invalidateFocusCheck()
        announceRemoteControls()
        wantsKeyframe = true
        inEncoder = 0
        androidAudioTimestamps.removeAll(keepingCapacity: true)
        lastConfig = nil
        sentAt.removeAll(keepingCapacity: true)
        unacknowledged.removeAll(keepingCapacity: true)
        drawnFPS = 0
        decodeMS = 0
        mouse.releaseInputs()
        nextPictureTime = -.infinity
        androidIdleFrameCheck?.cancel()
        androidIdleFrameCheck = nil
        if link != nil {
            if androidMode && androidStream == nil { updateAndroidSize(wifi: link == .wifi) }
            updateEncoderRate()
            if usesTabletDisplay {
                setDisplayWaiting(true)
                restoreTabletDisplay()
            } else {
                primePicture()
            }
        }
        refreshCaptureConfiguration()
        onLink?(link)
        announceBitrates()
    }

    private func primePicture() {
        // ScreenCaptureKit can stay idle indefinitely on a static desktop.
        guard clientReady, let image = lastPicture, encodedRegion == nil, !waitingForTabletDisplay else { return }
        if usesAndroid { rememberPicture(image) }
        else { lastPicture = nil }
        encode(image, at: CMClockGetTime(CMClockGetHostTimeClock()))
    }

    private func updateAndroidSize(wifi: Bool) {
        let maximum = wifi ? AndroidStreamProfile.wifiSize : AndroidStreamProfile.usbSize
        let next = CaptureSource(source.display, scale: captureScale, maximum: maximum)
        guard next.size != source.size else {
            maxVideoSize = maximum
            return
        }
        do {
            let rate = targetBitrate(wifi: wifi)
            let replacement = try makeEncoder(for: next, fps: linkFPS, bitrate: rate, wifi: wifi)
            source = next
            maxVideoSize = maximum
            lastPicture = nil
            replaceEncoder(replacement, bitrate: rate, wifi: wifi)
            Log.info("Android video \(next.width)×\(next.height) over \(wifi ? "Wi-Fi" : "USB")")
        } catch {
            onError?("Could not change the Android video resolution. \(error.localizedDescription)")
        }
    }

    private func control(_ type: UInt8, _ data: Data) {
        switch type {
        case 0x41 where data.count == 4:
            let seq = H264Wire.number(data)
            if let start = sentAt.removeValue(forKey: seq) {
                unacknowledged.removeAll { $0 == seq }
                receiptMS.append(Double(DispatchTime.now().uptimeNanoseconds - start.uptimeNanoseconds) / 1_000_000)
            }
        case 0x4b where data.isEmpty:
            wantsKeyframe = true
        case 0x53:
            guard let stats = String(data: data, encoding: .ascii) else { return }
            let fields = stats.split(separator: " ")
            guard fields.count == 16, fields[4] == "draw", fields[10] == "decode_ms",
                  let drawn = Double(fields[5]), let decode = Double(fields[11]),
                  drawn.isFinite, decode.isFinite else { return }
            drawnFPS = drawn
            decodeMS = decode
            Log.debug("\(usesAndroid ? "Android" : "iPad") \(stats)")
        case 0x54, 0x52, RemoteControlRecord.scroll, 0x5a:
            if touchEnabled && !inputBlocked {
                if type == 0x52 || (type == 0x54 && data.first == 0) { invalidateFocusCheck() }
                mouse.handle(type, data)
            }
        default:
            controlInput(type, data)
        }
    }

    private var canSharpenZoom: Bool {
        guard let mode = CGDisplayCopyDisplayMode(source.display.displayID) else { return false }
        return Double(mode.pixelWidth) >= Double(source.width) * 1.05 &&
            Double(mode.pixelHeight) >= Double(source.height) * 1.05
    }

    private func sendCapabilities() {
        let flags = RemoteControlRecord.scrollPhasesFlag |
            (!usesAndroid || canSharpenZoom ? RemoteControlRecord.regionZoomFlag : 0) |
            RemoteControlRecord.batteryLevelFlag | RemoteControlRecord.batteryPowerFlag |
            RemoteControlRecord.displayListFlag | RemoteControlRecord.pointerModifiersFlag |
            (Settings.shared.clipboardSyncEnabled ? RemoteControlRecord.clipboardFlag : 0)
        transport.send(RemoteControlRecord.capabilities, Data([RemoteControlRecord.version, flags]))
    }

    private func announceRemoteControls() {
        let enabled = remoteControls && Settings.shared.clipboardSyncEnabled
        if remoteControls { sendCapabilities() }
        let epoch = controlEpoch
        DispatchQueue.main.async { [clipboard, weak self] in
            clipboard.connect(enabled ? epoch : nil) { [weak self] data in
                self?.queue.async { [weak self] in
                    guard let self, self.controlEpoch == epoch, self.remoteControls,
                          Settings.shared.clipboardSyncEnabled else { return }
                    self.transport.send(RemoteControlRecord.clipboard, data)
                }
            }
        }
    }

    private func handleDisplayControl(_ data: Data) {
        if data.isEmpty {
            displayControls = true
            publishDisplayState(force: true)
        } else if displayControls, data.count == 4, displayToPresent != 0,
                  H264Wire.number(data) == displayToPresent {
            displayToPresent = 0
            publishDisplayState(force: true)
            Log.debug("iPad displayed the selected source")
        } else if displayControls, data.count == 1 {
            switch data.first {
            case 0: requestDisplay(.virtual)
            case 1: requestDisplay(.builtIn)
            case 2: requestDisplay(.main)
            default: break
            }
        }
    }

    private func handleDisplayList(_ data: Data) {
        guard displayControls else { return }
        if data.isEmpty {
            displayListSubscribed = true
            if !changingDisplay { publishDisplayList() }
        } else if displayListSubscribed, data.count == 4, !changingDisplay, displayToPresent == 0 {
            let id = H264Wire.number(data)
            guard displayOptions.contains(where: { $0.id == id }), CGDisplayIsActive(id) != 0 else {
                publishDisplayState(force: true, failed: true)
                return
            }
            requestDisplay(.id(id))
        }
    }

    private func requestDisplay(_ target: RemoteDisplaySource, remember: Bool = true) {
        guard !stopped, !changingDisplay, pendingCapture == nil, displayToPresent == 0,
              let onDisplayRequest else { return }
        changingDisplay = true
        rememberDisplayRequest = remember
        displayRequestID &+= 1
        requestedRegion = nil
        refreshCaptureConfiguration()
        mouse.releaseInputs()
        invalidateFocusCheck()
        onDisplayRequest(target, displayRequestID)
    }

    private func finishDisplaySelection(_ id: CGDirectDisplayID) {
        if usesTabletDisplay, rememberDisplayRequest, let device = transport.activeDeviceID {
            Settings.shared.storeH264Display(H264DisplayPreference(id: id), for: device)
        }
        changingDisplay = false
        setDisplayWaiting(false)
    }

    private func restoreTabletDisplay() {
        guard waitingForTabletDisplay, !changingDisplay, let device = transport.activeDeviceID else { return }
        let preference = Settings.shared.h264Display(for: device)
        let selected = preference == nil ? CGMainDisplayID() : preference?.activeDisplay()
        guard let selected else { return }
        if selected == source.display.displayID {
            setDisplayWaiting(false)
            publishDisplayState(force: true)
            primePicture()
            refreshCaptureConfiguration()
        } else {
            requestDisplay(.id(selected), remember: false)
        }
    }

    private func setDisplayWaiting(_ waiting: Bool) {
        guard waitingForTabletDisplay != waiting else { return }
        waitingForTabletDisplay = waiting
        onDisplayWaiting?(waiting)
    }

    private func publishDisplayList() {
        guard displayListSubscribed else { return }
        let list = RemoteDisplayList(selected: waitingForTabletDisplay ? 0 : source.display.displayID,
                                     lastPhysical: lastPhysicalDisplayID, displays: displayOptions)
        guard list != publishedDisplayList, let payload = try? JSONEncoder().encode(list),
              payload.count <= RemoteControlRecord.maxDisplayListBytes else { return }
        publishedDisplayList = list
        transport.send(RemoteControlRecord.displayList, payload)
    }

    private func publishDisplayState(force: Bool = false, failed: Bool = false) {
        guard displayControls, !changingDisplay else { return }
        if displayToPresent != 0 && !force { return }
        publishDisplayList()
        var activeDisplays = [CGDirectDisplayID](repeating: 0, count: 16)
        var count: UInt32 = 0
        let foundDisplays = CGGetActiveDisplayList(UInt32(activeDisplays.count), &activeDisplays, &count) == .success
        let hasBuiltIn = foundDisplays && activeDisplays.prefix(Int(count)).contains { CGDisplayIsBuiltin($0) != 0 }
        let hasVirtual = virtualDisplayID.map { CGDisplayIsActive($0) != 0 } ?? false
        let flags: UInt8 = (hasBuiltIn ? 1 : 0) | (hasVirtual ? 2 : 0) | (source.isBuiltIn ? 4 : 0)
            | (waitingForTabletDisplay ? 16 : 0)
        guard force || publishedDisplayFlags != flags else { return }
        publishedDisplayFlags = flags
        transport.send(RemoteControlRecord.display, Data([flags | (failed ? 8 : 0)]) + H264Wire.be(displayToPresent))
    }

    private var brightnessMode: UInt8 {
        let display = source.display.displayID
        if source.isBuiltIn || CGDisplayIsInMirrorSet(display) != 0 { return 2 }
        return display == virtualDisplayID ? 1 : 0
    }

    private func handleBrightness(_ data: Data) {
        if data.isEmpty {
            brightnessSnapshot = true
        } else if data.count == 1, let modes = data.first, modes <= 3 {
            brightnessModes = modes
            lastBrightness = nil
            if modes == 0 {
                brightnessTimer?.cancel()
                brightnessTimer = nil
            } else if brightnessTimer == nil {
                let timer = DispatchSource.makeTimerSource(queue: queue)
                timer.schedule(deadline: .now() + .milliseconds(300), repeating: .milliseconds(300))
                timer.setEventHandler { [weak self] in self?.pollBrightness() }
                brightnessTimer = timer
                timer.resume()
            }
        } else {
            return
        }
        pollBrightness()
    }

    private func pollBrightness() {
        guard !stopped, clientReady else { return }
        if !brightnessSnapshot && brightnessModes & brightnessMode == 0 {
            sendBrightness(level: nil, snapshot: false)
            return
        }
        guard !brightnessReading else { return }
        brightnessReading = true
        let snapshot = brightnessSnapshot
        brightnessSnapshot = false
        let epoch = controlEpoch
        // The system brightness query can involve WindowServer. Keep it off
        // the queue that encodes pictures and processes video acknowledgments.
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let level = MacDisplayBrightness.readBuiltIn()
            self?.queue.async { [weak self] in
                guard let self else { return }
                self.brightnessReading = false
                if self.controlEpoch == epoch && !self.stopped {
                    self.sendBrightness(level: level, snapshot: snapshot)
                }
                if self.brightnessSnapshot { self.pollBrightness() }
            }
        }
    }

    private func sendBrightness(level: UInt16?, snapshot: Bool) {
        let mode = brightnessMode
        let value = snapshot || brightnessModes & mode != 0 ? level : nil
        let data = Data([mode | (snapshot ? 0x80 : 0)]) + H264Wire.be(value ?? UInt16.max)
        guard snapshot || data != lastBrightness else { return }
        if !snapshot { lastBrightness = data }
        transport.send(RemoteControlRecord.brightness, data)
    }

    private func controlInput(_ type: UInt8, _ data: Data) {
        if type == RemoteControlRecord.capabilities, data == Data([RemoteControlRecord.version]) {
            remoteControls = true
            announceRemoteControls()
            return
        }
        guard remoteControls else { return }
        if type == H264BitrateRecord.kind {
            if data.isEmpty {
                bitrateSubscribed = true
                announceBitrates()
            } else if bitrateSubscribed, let (link, rate) = H264BitrateRecord.decodeRequest(data), link == transportInUse {
                applyBitrate(rate, link: link)
            } else if bitrateSubscribed {
                announceBitrates()
            }
            return
        }
        if type == RemoteControlRecord.batteryLevel {
            guard data.count == 1, let value = data.first else { return }
            if value == UInt8.max {
                onBatteryStatus?(nil)
            } else {
                let percentage = Int(value & 0x7f)
                guard percentage <= 100 else { return }
                let powered = value & 0x80 != 0
                onBatteryStatus?(IPadBatteryStatus(percentage: percentage, onExternalPower: powered))
                Log.debug("\(usesAndroid ? "Android" : "iPad") battery \(percentage)% · \(powered ? "external power" : "battery power")")
            }
            return
        }
        if type == RemoteControlRecord.regionZoom {
            guard !inputBlocked else { return }
            if data.isEmpty {
                requestedRegion = nil
            } else {
                guard canSharpenZoom,
                      let region = CaptureRegion(data, display: source.display) else { return }
                requestedRegion = region
            }
            refreshCaptureConfiguration()
            return
        }
        if type == RemoteControlRecord.brightness {
            handleBrightness(data)
            return
        }
        if type == RemoteControlRecord.audioSetting {
            if data.isEmpty {
                extendedControls = true
                announceSystemAudio()
                refreshCaptureConfiguration()
            } else if extendedControls, data.count == 1, let enabled = data.first, enabled <= 1 {
                applySystemAudio(enabled != 0)
            }
            return
        }
        if type == RemoteControlRecord.display {
            handleDisplayControl(data)
            return
        }
        if type == RemoteControlRecord.displayList {
            handleDisplayList(data)
            return
        }
        if type == RemoteControlRecord.clipboard {
            guard Settings.shared.clipboardSyncEnabled else { return }
            let epoch = controlEpoch
            DispatchQueue.main.async { [clipboard] in clipboard.receive(data, epoch: epoch) }
            return
        }
        guard touchEnabled, !inputBlocked else { return }
        switch type {
        case RemoteControlRecord.key:
            keyboard.key(data)
        case RemoteControlRecord.text:
            keyboard.text(data)
        case RemoteControlRecord.gesture:
            guard data.count == 5, let action = data.first, action <= 4,
                  let location = mouse.point(for: data.suffix(4)) else { return }
            invalidateFocusCheck()
            keyboard.gesture(data, at: location)
        case RemoteControlRecord.focus:
            checkKeyboardFocus(data)
        default:
            break
        }
    }

    private func checkKeyboardFocus(_ data: Data) {
        let extended = extendedControls && data.count == 9
        guard extended || data.count == 8 else { return }
        let options = extended ? data.last! : 3
        let requireHit = options & 1 != 0
        let location = options & 2 != 0 ? mouse.point(for: Data(data.dropFirst(4).prefix(4))) : nil
        guard !requireHit || location != nil else { return }
        let request = Data(data.prefix(4))
        let bounds = CGDisplayBounds(source.display.displayID)
        guard !bounds.isEmpty else { return }
        let pointer = options & 4 != 0 && location == nil
            ? CGEvent(source: nil).map { $0.location }.flatMap { bounds.contains($0) ? $0 : nil } : nil
        focusRevision &+= 1
        let revision = focusRevision
        keyboard.checkFocus(at: location ?? pointer, requireHit: requireHit, on: bounds) { [weak self] focus in
            self?.queue.async { [weak self] in
                guard let self, self.focusRevision == revision, self.remoteControls, self.touchEnabled else { return }
                var reply = request
                if extended {
                    func encodePoint(_ point: CGPoint) -> Data {
                        func normalized(_ value: CGFloat) -> Data {
                            H264Wire.be(UInt16((min(1, max(0, value)) * 65535).rounded()))
                        }
                        return normalized((point.x - bounds.minX) / bounds.width)
                            + normalized((point.y - bounds.minY) / bounds.height)
                    }
                    if case .editable(let field?) = focus {
                        reply.append(1)
                        reply.append(encodePoint(field.origin))
                        reply.append(encodePoint(CGPoint(x: field.maxX, y: field.maxY)))
                    } else if let pointer {
                        reply.append(3)
                        reply.append(encodePoint(pointer))
                    } else {
                        switch focus {
                        case .noneditable: reply.append(0)
                        case .editable: reply.append(1)
                        case .unknown: reply.append(2)
                        }
                    }
                } else {
                    // Legacy viewers only expect the request identifier on a positive hit.
                    guard case .editable = focus else { return }
                }
                self.transport.send(RemoteControlRecord.focus, reply)
            }
        }
    }

    private func invalidateFocusCheck() {
        focusRevision &+= 1
        keyboard.cancelFocusCheck()
    }

    private func tick() {
        guard !stopped else { return }
        if !changingDisplay, CGDisplayIsActive(source.display.displayID) == 0 {
            onCaptureStopped?(H264HostError("Selected display became unavailable"))
            return
        }
        publishDisplayState()
        restoreTabletDisplay()
        heartbeats += 1
        transport.tick(sendHeartbeat: heartbeats.isMultiple(of: 2))
        if clientReady, androidUSBActive {
            let bitrate = targetBitrate(wifi: false)
            let bits = sentBytes * 8
            if bits < bitrate / 10 {
                androidUSBRateCanReset = true
            } else if androidUSBRateCanReset, encoded >= 8, bits > bitrate * 3 / 2 {
                // Some hardware encoders still exceed their peak limit when motion resumes.
                androidUSBRateCanReset = false
                updateEncoderBitrate(force: true)
            }
        }
        let mbps = Double(sentBytes) * 8 / 1_000_000
        onStats?(drawnFPS, decodeMS, mbps)
        if clientReady && Log.verbose {
            let sorted = receiptMS.sorted()
            let median = sorted.isEmpty ? 0 : sorted[sorted.count / 2]
            Log.debug(String(format: "H.264 capture %d, send %d, throttle %d, %.2f Mbps, ACK median %.1f ms",
                             captured, encoded, throttled, mbps, median))
        }
        captured = 0
        encoded = 0
        throttled = 0
        sentBytes = 0
        receiptMS.removeAll(keepingCapacity: true)
    }
}
