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

/// Authenticates each tablet and routes its records to a separate capture session.
final class H264Transport {
    fileprivate final class Peer {
        let connection: NWConnection
        let cable: H264USBCables.Endpoint?
        var lastHeard = DispatchTime.now()
        var bytes = Data()
        var channel: H264Channel?
        var expectedProof: String?
        var remoteControls = false
        var deviceID: String?

        init(connection: NWConnection, cable: H264USBCables.Endpoint?) {
            self.connection = connection
            self.cable = cable
        }
    }

    final class Client {
        let deviceID: String
        let isAndroid: Bool
        let link: AppState.Connection
        let queue: DispatchQueue
        fileprivate weak var transport: H264Transport?
        fileprivate let peer: Peer
        fileprivate var buffered: [(UInt8, Data)] = []
        fileprivate var bufferedBytes = 0
        fileprivate var receive: ((UInt8, Data) -> Void)?

        fileprivate init(id: String, android: Bool, peer: Peer, transport: H264Transport) {
            deviceID = id
            isAndroid = android
            link = peer.cable == nil ? .wifi : .usb
            queue = transport.queue
            self.transport = transport
            self.peer = peer
        }

        // Used on the transport queue.
        var connected: Bool { transport?.clients[deviceID] === self }

        func beginReceiving(_ receive: @escaping (UInt8, Data) -> Void) {
            self.receive = receive
            let records = buffered
            discardBufferedRecords()
            for (kind, body) in records where connected { receive(kind, body) }
        }

        fileprivate func deliver(_ kind: UInt8, _ body: Data) {
            if let receive {
                receive(kind, body)
            } else if buffered.count < 64, bufferedBytes + body.count <= 256 * 1024 {
                buffered.append((kind, body))
                bufferedBytes += body.count
            } else {
                disconnect()
            }
        }

        fileprivate func discardBufferedRecords() {
            buffered.removeAll()
            bufferedBytes = 0
        }

        @discardableResult
        func send(_ kind: UInt8, _ data: Data = Data()) -> Int {
            guard connected else { return 0 }
            return transport?.send(kind, data, to: peer) ?? 0
        }

        func disconnect() {
            transport?.close(peer)
        }

        func setUSBPreferred(_ preferred: Bool) {
            transport?.setUSBPreferred(preferred, for: self)
        }

        func routePointer(to mouse: MouseInput, begins: Bool) -> Bool {
            guard let transport, connected else { return false }
            if transport.pointerOwner === mouse { return true }
            guard begins else { return false }
            transport.pointerOwner?.releaseInputs()
            transport.pointerOwner = mouse
            return true
        }
    }

    let queue = DispatchQueue(label: "ipadscreen.h264", qos: .userInteractive)
    private let device: String?
    private let androidLink: AndroidStreamProfile.Link?
    private let wifiPort: UInt16
    private var cables: H264USBCables?
    private var listener: NWListener?
    private var watchdog: DispatchSourceTimer?
    private var peers: [ObjectIdentifier: Peer] = [:]
    private var clients: [String: Client] = [:]
    private var delayedUSBStops: [String: DispatchWorkItem] = [:]
    private weak var pointerOwner: MouseInput?
    private var stopped = false
    private var heartbeats = 0

    var onConnect: ((Client) -> Void)?
    var onDisconnect: ((Client) -> Void)?
    var onModeChanged: ((Client, Bool) -> Void)?
    var onError: ((String) -> Void)?

    init(device: String?, androidLink: AndroidStreamProfile.Link? = nil, wifiPort: UInt16? = nil) {
        self.device = device
        self.androidLink = androidLink
        self.wifiPort = wifiPort ?? (androidLink == nil ? H264Wire.wifiPort : AndroidStreamProfile.Link.wifiPort)
    }

    func start() throws {
        try queue.sync {
            if case .usb = androidLink {
                // The benchmark accepts an externally managed ADB forward.
            } else {
                let parameters = NWParameters.tcp
                parameters.allowLocalEndpointReuse = true
                if let ip = parameters.defaultProtocolStack.internetProtocol as? NWProtocolIP.Options { ip.version = .v4 }
                if let tcp = parameters.defaultProtocolStack.transportProtocol as? NWProtocolTCP.Options { tcp.noDelay = true }
                let listener = try NWListener(using: parameters, on: NWEndpoint.Port(rawValue: wifiPort)!)
                if androidLink == nil { listener.service = NWListener.Service(type: H264Wire.service) }
                listener.stateUpdateHandler = { [weak self] state in
                    if case let .failed(error) = state { self?.onError?("Wi-Fi listener: \(error.localizedDescription)") }
                }
                listener.newConnectionHandler = { [weak self] link in self?.add(link, cable: nil) }
                self.listener = listener
                listener.start(queue: queue)
            }
            maintainUSB()
            let timer = DispatchSource.makeTimerSource(queue: queue)
            timer.schedule(deadline: .now() + 1, repeating: .seconds(1))
            timer.setEventHandler { [weak self] in self?.tick() }
            watchdog = timer
            timer.resume()
        }
    }

    func stop() {
        queue.sync {
            guard !stopped else { return }
            stopped = true
            watchdog?.cancel()
            watchdog = nil
            listener?.cancel()
            listener = nil
            cables?.stop()
            cables = nil
            for peer in Array(peers.values) { close(peer) }
        }
    }

    func forgetPairing(_ id: String?) {
        queue.sync {
            Settings.shared.forgetH264Devices(id)
            for peer in Array(peers.values) where id == nil || peer.deviceID == id { close(peer) }
        }
    }

    private func tick() {
        let now = DispatchTime.now()
        for peer in Array(peers.values) where now.uptimeNanoseconds - peer.lastHeard.uptimeNanoseconds > 5_000_000_000 {
            close(peer)
        }
        maintainUSB()
        heartbeats += 1
        if heartbeats.isMultiple(of: 2) {
            for client in Array(clients.values) { client.send(0x4e) } // N
        }
    }

    private func usbPreferred(id: String?, android: Bool) -> Bool {
        androidLink?.usesUSB ?? Settings.shared.h264USBPreferred(for: id, android: android)
    }

    private func sendMode(to client: Client) {
        let preferred = usbPreferred(id: client.deviceID, android: client.isAndroid)
        client.send(0x4d, Data([preferred ? 0 : 1]))
    }

    private func setUSBPreferred(_ preferred: Bool, for client: Client) {
        guard client.connected else { return }
        if androidLink == nil {
            Settings.shared.storeH264USBPreferred(preferred, for: client.deviceID, android: client.isAndroid)
        }
        let preferred = usbPreferred(id: client.deviceID, android: client.isAndroid)
        sendMode(to: client)
        onModeChanged?(client, preferred)
        delayedUSBStops.removeValue(forKey: client.deviceID)?.cancel()
        if preferred {
            maintainUSB()
        } else if client.link == .usb {
            // Deliver the updated mode before disconnecting this tablet's cable.
            let work = DispatchWorkItem { [weak self, weak client] in
                guard let self, let client else { return }
                self.delayedUSBStops.removeValue(forKey: client.deviceID)
                if client.connected, !self.usbPreferred(id: client.deviceID, android: client.isAndroid) {
                    client.disconnect()
                }
            }
            delayedUSBStops[client.deviceID] = work
            queue.asyncAfter(deadline: .now() + .milliseconds(120), execute: work)
        }
    }

    private func maintainUSB() {
        guard !stopped else { return }
        switch androidLink {
        case .wifi:
            return
        case let .usb(port):
            connectUSB(.init(id: "android:benchmark", port: port, android: true))
        case nil:
            if cables == nil { cables = H264USBCables(queue: queue, iPadUDID: device) }
            cables?.refresh { [weak self] endpoints in
                guard let self, !self.stopped else { return }
                for endpoint in endpoints { self.connectUSB(endpoint) }
            }
        }
    }

    private func connectUSB(_ endpoint: H264USBCables.Endpoint) {
        guard !peers.values.contains(where: { $0.cable?.id == endpoint.id }),
              usbPreferred(id: Settings.shared.h264Device(forCable: endpoint.id), android: endpoint.android)
        else { return }
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        let parameters = NWParameters(tls: nil, tcp: tcp)
        let link = NWConnection(host: .ipv4(.loopback), port: NWEndpoint.Port(rawValue: endpoint.port)!, using: parameters)
        add(link, cable: endpoint)
    }

    private func add(_ link: NWConnection, cable: H264USBCables.Endpoint?) {
        guard !stopped, peers.count < 10 else { link.cancel(); return }
        let peer = Peer(connection: link, cable: cable)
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

    private func owns(_ peer: Peer) -> Bool { peers[ObjectIdentifier(peer.connection)] === peer }

    private func receive(_ peer: Peer) {
        peer.connection.receive(minimumIncompleteLength: 1, maximumLength: peer.remoteControls ? 8192 : 1024) {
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
        guard let id = peer.deviceID, let client = clients[id], client.peer === peer else {
            handshake(type, body, peer: peer)
            return
        }
        let decoded: (UInt8, Data)? = peer.cable != nil ? (type, body) : type == 0x45 ? peer.channel?.open(body) : nil
        guard let (kind, data) = decoded else { close(peer); return }
        peer.lastHeard = .now()
        if kind == RemoteControlRecord.capabilities, data == Data([RemoteControlRecord.version]) {
            peer.remoteControls = true
        }
        if kind == 0x4d, data.count == 1, let mode = data.first, mode <= 1 {
            setUSBPreferred(mode == 0, for: client)
        } else {
            client.deliver(kind, data)
        }
    }

    private func handshake(_ type: UInt8, _ body: Data, peer: Peer) {
        if let cable = peer.cable {
            guard type == 0x49, let parts = H264Wire.fields(body, count: 2),
                  parts[0] == "2", H264Wire.isHex(parts[1], size: 32) else { close(peer); return }
            let id = parts[1]
            Settings.shared.storeH264Device(id, forCable: cable.id)
            guard usbPreferred(id: id, android: cable.android),
                  clients[id]?.link != .usb else { close(peer); return }
            let key = Settings.shared.h264Key(for: id) ?? PairingCrypto.randomHex(bytes: 32)
            Settings.shared.storeH264Key(key, for: id, android: cable.android)
            var address = localIPAddress() ?? "-"
            if cable.android, address != "-", wifiPort != H264Wire.wifiPort { address += ":\(wifiPort)" }
            sendRaw(H264Wire.packet(0x4a, Data("\(key) \(address)".utf8)), to: peer)
            activate(peer, id: id, android: cable.android)
            return
        }

        if type == 0x51 && peer.expectedProof == nil,
           let parts = H264Wire.fields(body, count: 3), parts[0] == "2",
           H264Wire.isHex(parts[1], size: 32), H264Wire.isHex(parts[2], size: 32),
           let stored = Settings.shared.h264Key(for: parts[1]), let key = PairingCrypto.data(fromHex: stored) {
            let clientNonce = parts[2]
            let serverNonce = PairingCrypto.randomHex(bytes: 16)
            let proof = PairingCrypto.proof(key: key, tag: "ips-h264/2/server", clientNonce: clientNonce, serverNonce: serverNonce)
            peer.deviceID = parts[1]
            peer.expectedProof = PairingCrypto.proof(key: key, tag: "ips-h264/2/client", clientNonce: clientNonce, serverNonce: serverNonce)
            peer.channel = H264Channel(key: key, clientNonce: clientNonce, serverNonce: serverNonce)
            sendRaw(H264Wire.packet(0x50, Data("\(serverNonce) \(proof)".utf8)), to: peer)
            return
        }

        guard type == 0x42, let id = peer.deviceID, let expected = peer.expectedProof,
              let proof = String(data: body, encoding: .ascii), PairingCrypto.equal(expected, proof) else {
            close(peer)
            return
        }
        activate(peer, id: id, android: androidLink != nil || Settings.shared.h264DeviceIsAndroid(id))
    }

    private func activate(_ peer: Peer, id: String, android: Bool) {
        if let current = clients[id] {
            guard peer.cable != nil && current.link == .wifi else { close(peer); return }
            current.disconnect()
        }
        peer.deviceID = id
        peer.lastHeard = .now()
        let client = Client(id: id, android: android, peer: peer, transport: self)
        clients[id] = client
        sendMode(to: client)
        Log.info("\(android ? "Android" : "iPad") \(id.suffix(4)) connected over \(client.link.rawValue)")
        onConnect?(client)
    }

    private func close(_ peer: Peer) {
        guard owns(peer) else { return }
        peers.removeValue(forKey: ObjectIdentifier(peer.connection))
        peer.connection.cancel()
        guard let id = peer.deviceID, let client = clients[id], client.peer === peer else { return }
        clients.removeValue(forKey: id)
        delayedUSBStops.removeValue(forKey: id)?.cancel()
        client.receive = nil
        client.discardBufferedRecords()
        onDisconnect?(client)
    }

    private func send(_ kind: UInt8, _ body: Data, to peer: Peer) -> Int {
        if peer.cable != nil { return sendRaw(H264Wire.packet(kind, body), to: peer) }
        guard let record = peer.channel?.seal(kind, body) else { close(peer); return 0 }
        return sendRaw(record, to: peer)
    }

    @discardableResult
    private func sendRaw(_ packet: Data, to peer: Peer) -> Int {
        peer.connection.send(content: packet, completion: .contentProcessed { [weak self, weak peer] error in
            if let peer, error != nil { self?.close(peer) }
        })
        return packet.count
    }
}
