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

        init(_ display: SCDisplay, scale: Double) {
            self.display = display
            let clamped = min(scale, 1024.0 / Double(display.width), 768.0 / Double(display.height))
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

    var frameSize: CGSize { queue.sync { source.size } }

    private var source: CaptureSource
    private let queue: DispatchQueue
    private let transport: H264Transport
    private let mouse: MouseInput
    private let keyboard = RemoteKeyboard()
    private let clipboard: RemoteClipboard
    private var capture: SCStream?
    private var pendingCapture: PendingCapture?
    private var encoder: VTCompressionSession?
    private var watchdog: DispatchSourceTimer?
    private var generation: UInt = 1
    private var targetFPS: Int
    private var wifiFPS: Int
    private var appliedBitrate: Int?
    private var encoderUsesWiFi = false
    private var bitrateUpdate: DispatchWorkItem?
    private var nextPictureTime = -Double.infinity
    private var clientReady = false
    private var stopped = false
    private var touchEnabled: Bool
    private var remoteControls = false
    private var virtualDisplayID: CGDirectDisplayID?
    private var displayControls = false
    private var changingDisplay = false
    private var displayRevision: UInt32 = 0
    private var displayToPresent: UInt32 = 0
    private var publishedDisplayFlags: UInt8?
    private var inputBlocked: Bool { changingDisplay || displayToPresent != 0 }
    private var controlEpoch: UInt = 0
    private var focusRevision: UInt = 0
    private var transportInUse: AppState.Connection?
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
    var onModeRequest: ((Bool) -> Void)?
    var onDisplayRequest: ((RemoteDisplaySource) -> Void)?
    var onStats: ((Double, Double, Double) -> Void)?
    var onError: ((String) -> Void)?
    var onCaptureStopped: ((String) -> Void)?

    @MainActor
    init(display: SCDisplay, virtualDisplayID: CGDirectDisplayID?, scale: Double, fps: Int, wifiFPS: Int,
         usbPreferred: Bool, touchEnabled: Bool, device: String?) {
        source = CaptureSource(display, scale: scale)
        self.virtualDisplayID = virtualDisplayID
        targetFPS = fps
        self.wifiFPS = wifiFPS
        self.touchEnabled = touchEnabled
        mouse = MouseInput(displayID: display.displayID)
        clipboard = RemoteClipboard()
        let queue = DispatchQueue(label: "ipadscreen.h264", qos: .userInteractive)
        self.queue = queue
        transport = H264Transport(queue: queue, usbPreferred: usbPreferred, device: device)
        super.init()
        transport.onLink = { [weak self] in self?.linkChanged($0) }
        transport.onControl = { [weak self] in self?.control($0, $1) }
        transport.onModeRequest = { [weak self] in self?.onModeRequest?($0) }
        transport.onError = { [weak self] in self?.onError?($0) }
    }

    func start() async throws {
        let bitrate = Settings.shared.usbBitrateKbps * 1_000
        let (capture, size, fps) = try queue.sync {
            encoder = try makeEncoder(for: source, fps: targetFPS, bitrate: bitrate, wifi: false)
            appliedBitrate = bitrate
            let capture = makeCapture(for: source, fps: captureFPS)
            self.capture = capture
            return (capture, source.size, targetFPS)
        }
        do {
            try capture.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)
            try await capture.startCapture()
            try queue.sync { try transport.start() }
        } catch {
            await stop()
            throw error
        }
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + 1, repeating: .seconds(1))
        timer.setEventHandler { [weak self] in self?.tick() }
        watchdog = timer
        timer.resume()
        Log.info("H.264 capture \(Int(size.width))×\(Int(size.height)) @ \(fps) fps")
    }

    func stop() async {
        stopTransport()
        let oldCapture = queue.sync {
            let oldCapture = capture
            capture = nil
            if let encoder { VTCompressionSessionInvalidate(encoder) }
            encoder = nil
            return oldCapture
        }
        try? await oldCapture?.stopCapture()
    }

    /// Prepare capture before retiring the old source. Transport, pairing, and
    /// clipboard state belong to the host and stay live throughout the switch.
    func switchDisplay(_ display: SCDisplay, scale: Double, virtualDisplayID: CGDirectDisplayID?) async throws -> CGSize {
        let next = CaptureSource(display, scale: scale)
        let candidate: SCStream? = try queue.sync {
            guard !stopped, changingDisplay, pendingCapture == nil else {
                throw H264HostError("A display switch is unavailable.")
            }
            self.virtualDisplayID = virtualDisplayID
            if source.display.displayID == display.displayID, source.size == next.size {
                changingDisplay = false
                publishDisplayState(force: true)
                return nil
            }
            let stream = makeCapture(for: next, fps: captureFPS)
            pendingCapture = PendingCapture(stream: stream, fps: captureFPS)
            return stream
        }
        guard let candidate else { return next.size }

        let previous: SCStream?
        let updatedConfiguration: SCStreamConfiguration?
        do {
            try candidate.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)
            try await candidate.startCapture()
            try await waitForPicture(from: candidate)
            (previous, updatedConfiguration) = try queue.sync {
                guard !stopped, let pending = pendingCapture, pending.stream === candidate else {
                    throw H264HostError("The display switch ended with the stream.")
                }
                if let error = pending.error { throw error }
                let wifi = transportInUse == .wifi
                let rate = (wifi ? Settings.shared.wifiBitrateKbps : Settings.shared.usbBitrateKbps) * 1_000
                let replacement = try makeEncoder(for: next, fps: linkFPS, bitrate: rate, wifi: wifi)

                let previous = capture
                capture = candidate
                pendingCapture = nil
                source = next
                mouse.useDisplay(display.displayID)
                invalidateFocusCheck()
                replaceEncoder(replacement, bitrate: rate, wifi: wifi)
                nextPictureTime = -.infinity
                changingDisplay = false
                if displayControls {
                    displayRevision &+= 1
                    if displayRevision == 0 { displayRevision = 1 }
                    displayToPresent = displayRevision
                    publishDisplayState(force: true)
                }
                if let picture = pending.firstPicture, let image = picture.imageBuffer {
                    encode(picture, image: image, firstPictureOfSource: true)
                }
                let update = pending.fps == captureFPS ? nil : configuration(for: next, fps: captureFPS)
                return (previous, update)
            }
        } catch {
            queue.sync { if pendingCapture?.stream === candidate { pendingCapture = nil } }
            try? await candidate.stopCapture()
            throw error
        }
        if let updatedConfiguration { try? await candidate.updateConfiguration(updatedConfiguration) }
        try? await previous?.stopCapture()
        Log.info("H.264 source \(next.isBuiltIn ? "MacBook" : "virtual") \(next.width)×\(next.height)")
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

    func rejectDisplaySwitch() {
        queue.async { [weak self] in
            guard let self, self.changingDisplay else { return }
            self.changingDisplay = false
            self.publishDisplayState(force: true, failed: true)
        }
    }

    func stopTransport() {
        queue.sync {
            guard !stopped else { return }
            stopped = true
            watchdog?.cancel()
            bitrateUpdate?.cancel()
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
                self.mouse.releaseButton()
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

    func refreshBitrate() {
        queue.async { [weak self] in
            guard let self, !self.stopped else { return }
            self.bitrateUpdate?.cancel()
            let work = DispatchWorkItem { [weak self] in self?.updateEncoderBitrate() }
            self.bitrateUpdate = work
            self.queue.asyncAfter(deadline: .now() + .milliseconds(180), execute: work)
        }
    }

    func updateFPS(_ fps: Int, wifiFPS: Int) async {
        let update: (SCStream, SCStreamConfiguration)? = queue.sync {
            guard !stopped, targetFPS != fps || self.wifiFPS != wifiFPS else { return nil }
            let oldCaptureRate = captureFPS
            targetFPS = fps
            self.wifiFPS = wifiFPS
            nextPictureTime = -.infinity
            updateEncoderRate()
            guard oldCaptureRate != captureFPS, let capture else { return nil }
            return (capture, configuration(for: source, fps: captureFPS))
        }
        if let (capture, configuration) = update {
            try? await capture.updateConfiguration(configuration)
        }
    }

    private func updateEncoderRate() {
        guard let encoder else { return }
        let fps = linkFPS
        VTSessionSetProperty(encoder, key: kVTCompressionPropertyKey_ExpectedFrameRate, value: NSNumber(value: fps))
        VTSessionSetProperty(encoder, key: kVTCompressionPropertyKey_MaxKeyFrameInterval, value: NSNumber(value: fps))
        updateEncoderBitrate()
    }

    private func updateEncoderBitrate() {
        guard !stopped, let link = transportInUse else { return }
        let settings = Settings.shared
        let wifi = link == .wifi
        let kbps = wifi ? settings.wifiBitrateKbps : settings.usbBitrateKbps
        let rate = kbps * 1_000
        guard appliedBitrate != rate || encoderUsesWiFi != wifi else { return }

        // Some hardware encoders accept a property update after their first
        // picture but continue to encode at the original rate. Prepare the
        // new encoder first and keep the existing transport and ACK window.
        do {
            let replacement = try makeEncoder(for: source, fps: linkFPS, bitrate: rate, wifi: wifi)
            replaceEncoder(replacement, bitrate: rate, wifi: wifi)
            Log.debug("H.264 \(link.rawValue) target bitrate: \(kbps) kbps")
        } catch {
            onError?("Could not apply the H.264 bitrate. \(error.localizedDescription)")
        }
    }

    private func replaceEncoder(_ replacement: VTCompressionSession, bitrate: Int, wifi: Bool) {
        generation &+= 1
        inEncoder = 0
        lastConfig = nil
        wantsKeyframe = true
        if let encoder { VTCompressionSessionInvalidate(encoder) }
        encoder = replacement
        appliedBitrate = bitrate
        encoderUsesWiFi = wifi
    }

    private func meetsCadence(_ sample: CMSampleBuffer) -> Bool {
        let pts = sample.presentationTimeStamp.seconds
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

    private func configuration(for source: CaptureSource, fps: Int) -> SCStreamConfiguration {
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
        if wifi {
            // Preserve the 4 Mbps one-second peak at the 2.6 Mbps default.
            let limits = [(bitrate + 1_400_000) / 8, 1]
            let status = VTSessionSetProperty(session, key: kVTCompressionPropertyKey_DataRateLimits, value: limits as CFArray)
            if status != noErr { Log.debug("H.264 Wi-Fi bitrate limit: \(status)") }
        }
        let result = VTCompressionSessionPrepareToEncodeFrames(session)
        guard result == noErr else { throw H264HostError("Prepare H.264 encoder: \(result)") }
        return session
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sample: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen, let image = sample.imageBuffer else { return }
        if let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
           let raw = attachments.first?[.status] as? Int, raw != SCFrameStatus.complete.rawValue { return }
        if stream === pendingCapture?.stream {
            pendingCapture?.firstPicture = sample
        } else if stream === capture {
            encode(sample, image: image)
        }
    }

    private func encode(_ sample: CMSampleBuffer, image: CVImageBuffer, firstPictureOfSource: Bool = false) {
        captured += 1
        guard clientReady, let encoder, meetsCadence(sample) else { return }
        guard firstPictureOfSource || (inEncoder < 3 && inEncoder + unacknowledged.count < outstandingLimit)
        else { throttled += 1; return }
        let frameProperties = wantsKeyframe ? [kVTEncodeFrameOptionKey_ForceKeyFrame: true] as CFDictionary : nil
        wantsKeyframe = false
        inEncoder += 1
        let status = VTCompressionSessionEncodeFrame(encoder, imageBuffer: image,
            presentationTimeStamp: sample.presentationTimeStamp, duration: .invalid, frameProperties: frameProperties,
            sourceFrameRefcon: UnsafeMutableRawPointer(bitPattern: generation), infoFlagsOut: nil)
        if status != noErr { inEncoder -= 1; wantsKeyframe = true; Log.debug("Encode submission: \(status)") }
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        queue.async { [weak self] in
            guard let self, !self.stopped else { return }
            if stream === self.pendingCapture?.stream {
                self.pendingCapture?.error = error
            } else if stream === self.capture {
                Log.error("H.264 capture stopped: \(error.localizedDescription)")
                self.onCaptureStopped?(error.localizedDescription)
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
        if keyframe, let exts = CMFormatDescriptionGetExtension(format, extensionKey: kCMFormatDescriptionExtension_SampleDescriptionExtensionAtoms) as? [String: Data],
           let avcc = exts["avcC"], avcc != lastConfig {
            lastConfig = avcc
            let header = H264Wire.be(UInt16(source.width)) + H264Wire.be(UInt16(source.height))
            sentBytes += transport.send(0x48, header + avcc)     // H
        }
        guard lastConfig != nil else { wantsKeyframe = true; return }
        let size = CMBlockBufferGetDataLength(block)
        guard size > 0, size <= H264Wire.maxVideoBytes - 5 else { wantsKeyframe = true; return }
        var data = Data(count: size)
        let result = data.withUnsafeMutableBytes { CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: size, destination: $0.baseAddress!) }
        guard result == noErr else { wantsKeyframe = true; return }

        lastSequence &+= 1
        unacknowledged.append(lastSequence)
        sentAt[lastSequence] = .now()
        encoded += 1
        sentBytes += transport.send(0x56, H264Wire.be(lastSequence) + Data([keyframe ? 1 : 0]) + data)  // V
    }

    private func linkChanged(_ link: AppState.Connection?) {
        generation &+= 1
        clientReady = link != nil
        transportInUse = link
        controlEpoch &+= 1
        remoteControls = false
        displayControls = false
        displayToPresent = 0
        publishedDisplayFlags = nil
        invalidateFocusCheck()
        announceRemoteControls()
        wantsKeyframe = true
        inEncoder = 0
        lastConfig = nil
        sentAt.removeAll(keepingCapacity: true)
        unacknowledged.removeAll(keepingCapacity: true)
        drawnFPS = 0
        decodeMS = 0
        mouse.releaseButton()
        nextPictureTime = -.infinity
        if link != nil { updateEncoderRate() }
        onLink?(link)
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
            Log.debug("iPad \(stats)")
        case 0x54, 0x52, 0x57, 0x5a:
            if touchEnabled && !inputBlocked {
                if type == 0x52 || (type == 0x54 && data.first == 0) { invalidateFocusCheck() }
                mouse.handle(type, data)
            }
        default:
            controlInput(type, data)
        }
    }

    private func announceRemoteControls() {
        let enabled = remoteControls && Settings.shared.clipboardSyncEnabled
        if remoteControls {
            transport.send(RemoteControlRecord.capabilities, Data([RemoteControlRecord.version, enabled ? 1 : 0]))
        }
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
        } else if displayControls, !inputBlocked, data.count == 1,
                  let target = data.first.flatMap(RemoteDisplaySource.init(rawValue:)),
                  let onDisplayRequest {
            changingDisplay = true
            mouse.releaseButton()
            invalidateFocusCheck()
            onDisplayRequest(target)
        }
    }

    private func publishDisplayState(force: Bool = false, failed: Bool = false) {
        guard displayControls, !changingDisplay else { return }
        if displayToPresent != 0 && !force { return }
        var activeDisplays = [CGDirectDisplayID](repeating: 0, count: 16)
        var count: UInt32 = 0
        let foundDisplays = CGGetActiveDisplayList(UInt32(activeDisplays.count), &activeDisplays, &count) == .success
        let hasBuiltIn = foundDisplays && activeDisplays.prefix(Int(count)).contains { CGDisplayIsBuiltin($0) != 0 }
        let hasVirtual = virtualDisplayID.map { CGDisplayIsActive($0) != 0 } ?? false
        let flags: UInt8 = (hasBuiltIn ? 1 : 0) | (hasVirtual ? 2 : 0) | (source.isBuiltIn ? 4 : 0)
        guard force || publishedDisplayFlags != flags else { return }
        publishedDisplayFlags = flags
        transport.send(RemoteControlRecord.display, Data([flags | (failed ? 8 : 0)]) + H264Wire.be(displayToPresent))
    }

    private func controlInput(_ type: UInt8, _ data: Data) {
        if type == RemoteControlRecord.capabilities, data == Data([RemoteControlRecord.version]) {
            remoteControls = true
            announceRemoteControls()
            return
        }
        guard remoteControls else { return }
        if type == RemoteControlRecord.display {
            handleDisplayControl(data)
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
            guard data.count == 8, let location = mouse.point(for: data.suffix(4)) else { return }
            let request = Data(data.prefix(4))
            focusRevision &+= 1
            let revision = focusRevision
            keyboard.checkFocus(at: location) { [weak self] in
                self?.queue.async { [weak self] in
                    guard let self, self.focusRevision == revision, self.remoteControls, self.touchEnabled else { return }
                    self.transport.send(RemoteControlRecord.focus, request)
                }
            }
        default:
            break
        }
    }

    private func invalidateFocusCheck() {
        focusRevision &+= 1
        keyboard.cancelFocusCheck()
    }

    private func tick() {
        guard !stopped else { return }
        publishDisplayState()
        heartbeats += 1
        transport.tick(sendHeartbeat: heartbeats.isMultiple(of: 2))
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
