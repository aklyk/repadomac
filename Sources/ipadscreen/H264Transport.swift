import CoreGraphics
import Foundation
import Network

struct AndroidStreamProfile {
    static let usbSize = CGSize(width: 2048, height: 1536)
    static let wifiSize = CGSize(width: 1600, height: 1200)
    static let usbBitrate = 30_000_000
    enum Link {
        case usb(UInt16)
        case wifi

        static let wifiPort: UInt16 = 19780

        var usesUSB: Bool {
            if case .usb = self { return true }
            return false
        }
    }

    let link: Link
    let maxVideoSize: CGSize
    let bitrate: Int

    init?(link: Link, dimensions: String, bitrateKbps: String) {
        let sides = dimensions.split(separator: "x", omittingEmptySubsequences: false)
        let rates = link.usesUSB ? 1_000...50_000 : 12_000...20_000
        guard sides.count == 2,
              let width = Int(sides[0]), (64...2048).contains(width), width.isMultiple(of: 2),
              let height = Int(sides[1]), (64...1536).contains(height), height.isMultiple(of: 2),
              let kbps = Int(bitrateKbps), rates.contains(kbps) else { return nil }
        self.link = link
        maxVideoSize = CGSize(width: width, height: height)
        bitrate = kbps * 1_000
    }
}

/// Both Network.framework and the encoder run on the same serial queue.
final class H264Transport {
    private final class Peer {
        let link: NWConnection
        let usb: Bool
        var lastHeard = DispatchTime.now()
        var bytes = Data()
        var channel: H264Channel?
        var expectedProof: String?
        var ready = false
        var remoteControls = false
        var deviceID: String?

        init(link: NWConnection, usb: Bool) { self.link = link; self.usb = usb }
    }

    private let queue: DispatchQueue
    private let device: String?
    private let androidLink: AndroidStreamProfile.Link?
    private let androidMode: Bool
    private let wifiPort: UInt16
    private var androidCable: AndroidCable?
    private var listener: NWListener?
    private var proxy: Process?
    private var peers: [ObjectIdentifier: Peer] = [:]
    private var active: Peer?
    private var usbPreferred: Bool
    private var stopped = false
    var activeDeviceID: String? { active?.deviceID }

    var onLink: ((AppState.Connection?) -> Void)?
    var onControl: ((UInt8, Data) -> Void)?
    var onModeRequest: ((Bool) -> Void)?
    var onError: ((String) -> Void)?

    init(queue: DispatchQueue, usbPreferred: Bool, device: String?, androidLink: AndroidStreamProfile.Link? = nil,
         androidMode: Bool = false, androidListenerPort: UInt16? = nil) {
        self.queue = queue
        self.usbPreferred = usbPreferred
        self.device = device
        self.androidLink = androidLink
        self.androidMode = androidMode
        wifiPort = androidListenerPort ?? (androidLink == nil ? H264Wire.wifiPort : AndroidStreamProfile.Link.wifiPort)
    }

    func start() throws {
        if case .usb = androidLink {
            maintainUSB()
            return
        }
        let parameters = NWParameters.tcp
        parameters.allowLocalEndpointReuse = true
        if let ip = parameters.defaultProtocolStack.internetProtocol as? NWProtocolIP.Options { ip.version = .v4 }
        if let tcp = parameters.defaultProtocolStack.transportProtocol as? NWProtocolTCP.Options { tcp.noDelay = true }

        let listener = try NWListener(using: parameters, on: NWEndpoint.Port(rawValue: wifiPort)!)
        if androidLink == nil { listener.service = NWListener.Service(type: H264Wire.service) }
        listener.stateUpdateHandler = { [weak self] state in
            if case let .failed(error) = state { self?.onError?("Wi-Fi listener: \(error.localizedDescription)") }
        }
        listener.newConnectionHandler = { [weak self] link in self?.add(link, usb: false) }
        self.listener = listener
        listener.start(queue: queue)
        maintainUSB()
    }

    func stop() {
        stopped = true
        listener?.cancel()
        listener = nil
        stopAndroidCable()
        if let proxy, proxy.isRunning { proxy.terminate() }
        proxy = nil
        for peer in Array(peers.values) { close(peer) }
    }

    func setUSBPreferred(_ preferred: Bool) {
        guard usbPreferred != preferred else { return }
        usbPreferred = preferred
        sendMode()
        if preferred {
            maintainUSB()
        } else {
            // Let the selector state reach the cable client before handing it off.
            queue.asyncAfter(deadline: .now() + .milliseconds(120)) { [weak self] in
                guard let self, !self.usbPreferred else { return }
                for peer in Array(self.peers.values) where peer.usb { self.close(peer) }
                self.stopAndroidCable()
                if let proxy = self.proxy, proxy.isRunning { proxy.terminate() }
                self.proxy = nil
            }
        }
    }

    func invalidateWiFiPairing() {
        for peer in Array(peers.values) where !peer.usb { close(peer) }
        // USB can immediately issue a fresh key to a still connected device.
        if let usb = active, usb.usb { close(usb) }
    }

    func tick(sendHeartbeat: Bool) {
        let now = DispatchTime.now()
        for peer in Array(peers.values) where now.uptimeNanoseconds - peer.lastHeard.uptimeNanoseconds > 5_000_000_000 {
            close(peer)
        }
        maintainUSB()
        if sendHeartbeat { _ = send(0x4e) }   // N
    }

    @discardableResult
    func send(_ type: UInt8, _ body: Data = Data()) -> Int {
        guard let active else { return 0 }
        if active.usb { return sendRaw(H264Wire.packet(type, body), to: active) }
        guard let record = active.channel?.seal(type, body) else { close(active); return 0 }
        return sendRaw(record, to: active)
    }

    private func sendMode() { send(0x4d, Data([usbPreferred ? 0 : 1])) }

    private func maintainUSB() {
        guard usbPreferred, !stopped else { return }
        if case .wifi = androidLink { return }
        guard !peers.values.contains(where: { $0.usb }) else { return }
        if case let .usb(port) = androidLink {
            connectUSB(on: port)
            return
        }
        if androidMode {
            if androidCable == nil { androidCable = AndroidCable(callbackQueue: queue) }
            androidCable?.refresh { [weak self] port in
                guard let self, self.usbPreferred, !self.stopped,
                      !self.peers.values.contains(where: { $0.usb }) else { return }
                self.connectUSB(on: port)
            }
            return
        }
        if proxy?.isRunning != true {
            guard let path = findExecutable("iproxy") else { return }
            let process = Process()
            process.executableURL = URL(fileURLWithPath: path)
            process.arguments = ["-s", "127.0.0.1"] + (device.map { ["-u", $0] } ?? []) +
                ["\(H264Wire.usbPort):\(H264Wire.usbPort)"]
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            do { try process.run(); proxy = process } catch { onError?("USB tunnel: \(error.localizedDescription)"); return }
        }
        connectUSB(on: H264Wire.usbPort)
    }

    private func stopAndroidCable() {
        androidCable?.stop()
        androidCable = nil
    }

    private func connectUSB(on port: UInt16) {
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        let parameters = NWParameters(tls: nil, tcp: tcp)
        let link = NWConnection(host: .ipv4(.loopback), port: NWEndpoint.Port(rawValue: port)!, using: parameters)
        add(link, usb: true)
    }

    private func add(_ link: NWConnection, usb: Bool) {
        guard !stopped, peers.count < 10, usb || active?.usb != true else { link.cancel(); return }
        let peer = Peer(link: link, usb: usb)
        peers[ObjectIdentifier(link)] = peer
        link.stateUpdateHandler = { [weak self, weak peer] status in
            guard let self, let peer, self.owns(peer) else { return }
            switch status {
            case .ready: self.receive(peer)
            case .failed, .cancelled: self.close(peer)
            default: break
            }
        }
        link.start(queue: queue)
    }

    private func owns(_ peer: Peer) -> Bool { peers[ObjectIdentifier(peer.link)] === peer }

    private func receive(_ peer: Peer) {
        peer.link.receive(minimumIncompleteLength: 1, maximumLength: peer.remoteControls ? 8192 : 1024) {
            [weak self, weak peer] data, _, done, error in
            guard let self, let peer, self.owns(peer) else { return }
            if let data { peer.bytes.append(data) }
            while self.owns(peer) && peer.bytes.count >= 5 {
                let size = Int(H264Wire.number(Data(peer.bytes.dropFirst().prefix(4))))
                let limit = peer.remoteControls ? RemoteControlRecord.maxClipboardBytes + 64 : 512
                guard size <= limit else { self.close(peer); return }
                guard peer.bytes.count >= size + 5 else { break }
                let type = peer.bytes[peer.bytes.startIndex]
                let body = Data(peer.bytes.dropFirst(5).prefix(size))
                peer.bytes.removeFirst(size + 5)
                self.handle(type, body, peer: peer)
            }
            guard self.owns(peer) else { return }
            if done || error != nil { self.close(peer) } else { self.receive(peer) }
        }
    }

    private func handle(_ type: UInt8, _ body: Data, peer: Peer) {
        guard peer.ready else { handshake(type, body, peer: peer); return }
        guard active === peer else { close(peer); return }
        let decoded: (UInt8, Data)?
        if peer.usb { decoded = (type, body) }
        else { decoded = type == 0x45 ? peer.channel?.open(body) : nil }
        guard let (kind, data) = decoded else { close(peer); return }
        peer.lastHeard = .now()
        if kind == RemoteControlRecord.capabilities, data == Data([RemoteControlRecord.version]) {
            peer.remoteControls = true
        }
        if kind == 0x4d, data.count == 1, let mode = data.first, mode <= 1 {
            let preferred = mode == 0
            if (androidMode || androidLink != nil) && usbPreferred == preferred { sendMode() }
            else { setUSBPreferred(preferred) }
            onModeRequest?(preferred)
        } else {
            onControl?(kind, data)
        }
    }

    private func handshake(_ type: UInt8, _ body: Data, peer: Peer) {
        if peer.usb {
            guard type == 0x49, usbPreferred, let parts = H264Wire.fields(body, count: 2),
                  parts[0] == "2", H264Wire.isHex(parts[1], size: 32) else { close(peer); return }
            let id = parts[1]
            peer.deviceID = id
            let key = Settings.shared.h264Key(for: id) ?? PairingCrypto.randomHex(bytes: 32)
            let android = androidMode || androidLink != nil
            Settings.shared.storeH264Key(key, for: id, android: android)
            var address = localIPAddress() ?? "-"
            if android, address != "-", wifiPort != H264Wire.wifiPort { address += ":\(wifiPort)" }
            _ = sendRaw(H264Wire.packet(0x4a, Data("\(key) \(address)".utf8)), to: peer)
            activate(peer)
            return
        }

        if type == 0x51 && peer.expectedProof == nil,
           let parts = H264Wire.fields(body, count: 3), parts[0] == "2",
           H264Wire.isHex(parts[1], size: 32), H264Wire.isHex(parts[2], size: 32),
           androidLink != nil || Settings.shared.h264DeviceIsAndroid(parts[1]) == androidMode,
           let stored = Settings.shared.h264Key(for: parts[1]), let key = PairingCrypto.data(fromHex: stored) {
            peer.deviceID = parts[1]
            let clientNonce = parts[2]
            let serverNonce = PairingCrypto.randomHex(bytes: 16)
            let proof = PairingCrypto.proof(key: key, tag: "ips-h264/2/server", clientNonce: clientNonce, serverNonce: serverNonce)
            peer.expectedProof = PairingCrypto.proof(key: key, tag: "ips-h264/2/client", clientNonce: clientNonce, serverNonce: serverNonce)
            peer.channel = H264Channel(key: key, clientNonce: clientNonce, serverNonce: serverNonce)
            _ = sendRaw(H264Wire.packet(0x50, Data("\(serverNonce) \(proof)".utf8)), to: peer)
            return
        }

        guard type == 0x42, let expected = peer.expectedProof,
              let proof = String(data: body, encoding: .ascii), PairingCrypto.equal(expected, proof) else {
            close(peer)
            return
        }
        activate(peer)
    }

    private func activate(_ peer: Peer) {
        if let current = active {
            guard peer.usb && !current.usb else { close(peer); return }
            close(current)
        }
        peer.ready = true
        peer.lastHeard = .now()
        active = peer
        sendMode()
        Log.info("H.264 connected over \(peer.usb ? "USB" : "Wi-Fi")")
        onLink?(peer.usb ? .usb : .wifi)
    }

    private func close(_ peer: Peer) {
        guard owns(peer) else { return }
        peers.removeValue(forKey: ObjectIdentifier(peer.link))
        peer.link.cancel()
        if active === peer {
            active = nil
            onLink?(nil)
        }
    }

    private func sendRaw(_ packet: Data, to peer: Peer) -> Int {
        peer.link.send(content: packet, completion: .contentProcessed { [weak self, weak peer] error in
            if let peer, error != nil { self?.close(peer) }
        })
        return packet.count
    }
}
