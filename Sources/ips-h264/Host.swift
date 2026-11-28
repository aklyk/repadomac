import AppKit
import CoreMedia
import CoreVideo
import Network
import ScreenCaptureKit
import VideoToolbox

private let usbPort: UInt16 = 19777
private let protocolVersion: UInt8 = 1
private let maxUnacknowledged = 6

private func be<T: FixedWidthInteger>(_ value: T) -> Data {
    var number = value.bigEndian
    return withUnsafeBytes(of: &number) { Data($0) }
}

private func packet(_ type: UInt8, _ body: Data) -> Data {
    Data([type]) + be(UInt32(body.count)) + body
}

private func report(_ message: String) {
    print(message)
    fflush(stdout)
}

private struct Options {
    var fps = 60
    var width = 1024
    var height = 768
    var bitrate = 4_000_000
    var device: String?
    var list = false

    init(_ args: [String]) throws {
        var it = args.makeIterator()
        while let option = it.next() {
            if option == "--list" { list = true; continue }
            guard let value = it.next() else { throw HostError("Missing value for \(option)") }
            switch option {
            case "--fps": fps = Int(value) ?? 0
            case "--width": width = Int(value) ?? 0
            case "--height": height = Int(value) ?? 0
            case "--bitrate": bitrate = Int(value) ?? 0
            case "--udid": device = value
            default: throw HostError("Unknown option \(option)")
            }
        }
        guard (1...60).contains(fps), (320...1024).contains(width), (240...768).contains(height),
              width.isMultiple(of: 2), height.isMultiple(of: 2), (500_000...12_000_000).contains(bitrate) else {
            throw HostError("Invalid frame rate, size, or bit rate")
        }
    }
}

private struct HostError: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

private final class USBHost: NSObject, SCStreamOutput, SCStreamDelegate {
    private let options: Options
    private let display: SCDisplay
    private let queue = DispatchQueue(label: "ipadscreen.h264", qos: .userInteractive)
    private let mouse: MouseInput
    private var capture: SCStream?
    private var encoder: VTCompressionSession?
    private var proxy: Process?
    private var connection: NWConnection?
    private var watchdog: DispatchSourceTimer?
    private var generation: UInt = 0
    private var clientReady = false
    private var lastReceipt = DispatchTime.now()
    private var lastSequence: UInt32 = 0
    private var unacknowledged = [UInt32]()
    private var inEncoder = 0
    private var wantsKeyframe = true
    private var lastConfig: Data?
    private var captured = 0
    private var encoded = 0
    private var throttled = 0
    private var receiptMS: [Double] = []
    private var sentAt: [UInt32: DispatchTime] = [:]

    init(options: Options, display: SCDisplay) {
        self.options = options
        self.display = display
        mouse = MouseInput(displayID: display.displayID)
    }

    func start() async throws {
        try makeEncoder()
        let config = SCStreamConfiguration()
        config.width = options.width
        config.height = options.height
        config.pixelFormat = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        // Give the 60 Hz virtual screen a margin for compositor timing jitter.
        // ScreenCaptureKit's exact 1/60 minimum can skip a refresh that arrives early.
        config.minimumFrameInterval = CMTime(value: 1, timescale: CMTimeScale(options.fps == 60 ? 120 : options.fps))
        config.queueDepth = 3
        config.showsCursor = true
        config.scalesToFit = true
        let filter = SCContentFilter(display: display, excludingWindows: [])
        let capture = SCStream(filter: filter, configuration: config, delegate: self)
        self.capture = capture
        try capture.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)
        try await capture.startCapture()

        let proxy = Process()
        proxy.executableURL = URL(fileURLWithPath: "/usr/local/bin/iproxy")
        proxy.arguments = ["-s", "127.0.0.1"]
        if let device = options.device { proxy.arguments! += ["-u", device] }
        proxy.arguments! += ["\(usbPort):\(usbPort)"]
        proxy.terminationHandler = { proc in
            report("iproxy stopped (\(proc.terminationStatus))")
            if proc.terminationReason == .exit { exit(1) }
        }
        do {
            try proxy.run()
        } catch {
            try? await capture.stopCapture()
            throw error
        }
        self.proxy = proxy

        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + 1, repeating: .seconds(1))
        timer.setEventHandler { [weak self] in self?.tick() }
        watchdog = timer
        timer.resume()
        queue.async(execute: DispatchWorkItem { [weak self] in self?.connect() })
        report("USB capture \(options.width)x\(options.height), target \(options.fps) fps, Accessibility \(mouse.enabled ? "on" : "off")")
    }

    private func makeEncoder() throws {
        var session: VTCompressionSession?
        let hardware = [kVTVideoEncoderSpecification_RequireHardwareAcceleratedVideoEncoder: true] as CFDictionary
        let status = VTCompressionSessionCreate(allocator: nil, width: Int32(options.width), height: Int32(options.height),
            codecType: kCMVideoCodecType_H264, encoderSpecification: hardware, imageBufferAttributes: nil,
            compressedDataAllocator: nil, outputCallback: { context, tag, status, _, sample in
                guard let context, let tag else { return }
                let host = Unmanaged<USBHost>.fromOpaque(context).takeUnretainedValue()
                host.queue.async { host.handleEncoded(sample, status: status, epoch: UInt(bitPattern: tag)) }
            }, refcon: Unmanaged.passUnretained(self).toOpaque(), compressionSessionOut: &session)
        guard status == noErr, let session else { throw HostError("Hardware H.264 encoder: \(status)") }
        let values: [(CFString, CFTypeRef)] = [
            (kVTCompressionPropertyKey_RealTime, kCFBooleanTrue),
            (kVTCompressionPropertyKey_AllowFrameReordering, kCFBooleanFalse),
            (kVTCompressionPropertyKey_ProfileLevel, kVTProfileLevel_H264_Baseline_AutoLevel),
            (kVTCompressionPropertyKey_ExpectedFrameRate, NSNumber(value: options.fps)),
            (kVTCompressionPropertyKey_MaxKeyFrameInterval, NSNumber(value: options.fps)),
            (kVTCompressionPropertyKey_AverageBitRate, NSNumber(value: options.bitrate))
        ]
        for (key, value) in values {
            let result = VTSessionSetProperty(session, key: key, value: value)
            guard result == noErr else { throw HostError("Encoder setting \(key): \(result)") }
        }
        let result = VTCompressionSessionPrepareToEncodeFrames(session)
        guard result == noErr else { throw HostError("Prepare H.264 encoder: \(result)") }
        encoder = session
        report("Mac hardware H.264 encoder ready")
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sample: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen, let image = sample.imageBuffer else { return }
        if let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
           let raw = attachments.first?[.status] as? Int, raw != SCFrameStatus.complete.rawValue { return }
        captured += 1
        guard clientReady, let encoder else { return }
        guard inEncoder < 3, inEncoder + unacknowledged.count < maxUnacknowledged else { throttled += 1; return }
        let frameProperties = wantsKeyframe ? [kVTEncodeFrameOptionKey_ForceKeyFrame: true] as CFDictionary : nil
        wantsKeyframe = false
        inEncoder += 1
        let status = VTCompressionSessionEncodeFrame(encoder, imageBuffer: image,
            presentationTimeStamp: sample.presentationTimeStamp, duration: .invalid, frameProperties: frameProperties,
            sourceFrameRefcon: UnsafeMutableRawPointer(bitPattern: generation), infoFlagsOut: nil)
        if status != noErr { inEncoder -= 1; wantsKeyframe = true; report("Encode submission: \(status)") }
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        report("Screen capture stopped – \(error.localizedDescription)")
        stop()
        exit(1)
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
            let header = be(UInt16(options.width)) + be(UInt16(options.height))
            send(packet(0x48, header + avcc))     // H
        }
        guard lastConfig != nil else { wantsKeyframe = true; return }
        let size = CMBlockBufferGetDataLength(block)
        guard size > 0, size <= 1_000_000 else { wantsKeyframe = true; return }
        var data = Data(count: size)
        let result = data.withUnsafeMutableBytes { CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: size, destination: $0.baseAddress!) }
        guard result == noErr else { wantsKeyframe = true; return }

        lastSequence &+= 1
        unacknowledged.append(lastSequence)
        sentAt[lastSequence] = .now()
        encoded += 1
        send(packet(0x56, be(lastSequence) + Data([keyframe ? 1 : 0]) + data))  // V
    }

    private func connect() {
        guard connection == nil else { return }
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        let params = NWParameters(tls: nil, tcp: tcp)
        let link = NWConnection(host: .ipv4(.loopback), port: NWEndpoint.Port(rawValue: usbPort)!, using: params)
        connection = link
        link.stateUpdateHandler = { [weak self, weak link] state in
            guard let self, let link, self.connection === link else { return }
            switch state {
            case .ready: self.receive(link)
            case .failed, .cancelled: self.disconnect(link)
            default: break
            }
        }
        lastReceipt = .now()
        link.start(queue: queue)
    }

    private func receive(_ link: NWConnection, buffered: Data = Data()) {
        link.receive(minimumIncompleteLength: 1, maximumLength: 4096) { [weak self] chunk, _, done, error in
            guard let self, self.connection === link else { return }
            var bytes = buffered
            if let chunk { bytes.append(chunk) }
            while bytes.count >= 5 {
                let type = bytes[bytes.startIndex]
                let size = Int(bytes.dropFirst().prefix(4).reduce(UInt32(0)) { ($0 << 8) | UInt32($1) })
                guard size <= 256 else { self.disconnect(link); return }
                guard bytes.count >= size + 5 else { break }
                self.control(type, Data(bytes.dropFirst(5).prefix(size)))
                bytes.removeFirst(size + 5)
            }
            if done || error != nil { self.disconnect(link) } else { self.receive(link, buffered: bytes) }
        }
    }

    private func control(_ type: UInt8, _ data: Data) {
        if !clientReady {
            guard type == 0x49, data == Data([protocolVersion]) else { return }   // I
            generation &+= 1
            clientReady = true
            wantsKeyframe = true
            lastReceipt = .now()
            report("iPad client ready over USB")
            return
        }

        lastReceipt = .now()
        switch type {
        case 0x41 where data.count == 4:   // A
            let seq = data.reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
            if let start = sentAt.removeValue(forKey: seq) {
                unacknowledged.removeAll { $0 == seq }
                receiptMS.append(Double(DispatchTime.now().uptimeNanoseconds - start.uptimeNanoseconds) / 1_000_000)
            }
        case 0x4b where data.isEmpty:      // K
            wantsKeyframe = true
        case 0x53:                        // S
            if let stats = String(data: data, encoding: .ascii) { report("iPad \(stats)") }
        case 0x54, 0x52, 0x57, 0x5a:      // T R W Z
            mouse.handle(type, data)
        default: break
        }
    }

    private func send(_ data: Data) {
        guard let link = connection else { return }
        link.send(content: data, completion: .contentProcessed { [weak self] error in
            if error != nil { self?.disconnect(link) }
        })
    }

    private func disconnect(_ link: NWConnection) {
        guard connection === link else { return }
        if clientReady { report("iPad USB disconnected") }
        generation &+= 1
        clientReady = false
        inEncoder = 0
        lastConfig = nil
        sentAt.removeAll()
        unacknowledged.removeAll()
        connection = nil
        link.cancel()
        mouse.releaseButton()
    }

    private func tick() {
        if let link = connection, DispatchTime.now().uptimeNanoseconds - lastReceipt.uptimeNanoseconds > 5_000_000_000 {
            disconnect(link)
        }
        if connection == nil { connect() }
        if clientReady {
            let sorted = receiptMS.sorted()
            let median = sorted.isEmpty ? 0 : sorted[sorted.count / 2]
            report(String(format: "Mac capture %d, send %d, throttle %d, send→decode ACK median %.1f ms", captured, encoded, throttled, median))
        }
        captured = 0
        encoded = 0
        throttled = 0
        receiptMS.removeAll(keepingCapacity: true)
    }

    func stop() {
        queue.async {
            if let connection = self.connection { self.disconnect(connection) }
            self.proxy?.terminate()
        }
    }
}

@main struct Command {
    static func main() async {
        do {
            let options = try Options(Array(CommandLine.arguments.dropFirst()))
            guard CGPreflightScreenCaptureAccess() else { throw HostError("Screen Recording permission is required") }
            let displays = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false).displays
            if options.list {
                for d in displays { report("\(d.displayID) \(d.width)x\(d.height)") }
                return
            }
            guard let display = displays.first(where: { $0.width == 1024 && $0.height == 768 && $0.displayID != CGMainDisplayID() }) else {
                throw HostError("Connect the 1024x768 BetterDisplay screen first")
            }
            let host = USBHost(options: options, display: display)
            var signals: [DispatchSourceSignal] = []
            for number in [SIGINT, SIGTERM] {
                signal(number, SIG_IGN)
                let signal = DispatchSource.makeSignalSource(signal: number, queue: .global())
                signal.setEventHandler {
                    host.stop()
                    DispatchQueue.global().asyncAfter(deadline: .now() + 0.2) { exit(0) }
                }
                signal.resume()
                signals.append(signal)
            }
            defer { signals.forEach { $0.cancel() }; host.stop() }
            try await host.start()
            while !Task.isCancelled { try await Task.sleep(nanoseconds: 60_000_000_000) }
        } catch {
            report(error.localizedDescription)
            exit(1)
        }
    }
}
