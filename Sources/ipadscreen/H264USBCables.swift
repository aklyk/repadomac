import Darwin
import Foundation

/// Discovers attached tablets and owns their loopback forwards off the video queue.
final class H264USBCables {
    struct Endpoint {
        let id: String
        let port: UInt16
        let android: Bool
    }

    private let worker = DispatchQueue(label: "ipadscreen.usb-forwards", qos: .utility)
    private let queue: DispatchQueue
    private let iPadUDID: String?
    private let adb: String?
    private let iproxy = findExecutable("iproxy")
    private let ideviceID = findExecutable("idevice_id")
    private var stopped = false
    private var pending = false
    private var lastDiscovery: DispatchTime?

    // Worker queue only.
    private var androidPorts: [String: UInt16] = [:]
    private var iPadProxies: [String: (Process, UInt16)] = [:]

    init(queue: DispatchQueue, iPadUDID: String?) {
        self.queue = queue
        self.iPadUDID = iPadUDID
        let sdk = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Android/sdk/platform-tools/adb").path
        adb = findExecutable("adb") ?? (FileManager.default.isExecutableFile(atPath: sdk) ? sdk : nil)
    }

    func refresh(_ found: @escaping ([Endpoint]) -> Void) {
        let now = DispatchTime.now()
        guard !stopped, !pending else { return }
        if let lastDiscovery, now < lastDiscovery + .milliseconds(1500) { return }
        lastDiscovery = now
        pending = true
        worker.async { [self] in
            let endpoints = refreshAndroid() + refreshIPads()
            queue.async { [self] in
                pending = false
                if !stopped { found(endpoints) }
            }
        }
    }

    func stop() {
        guard !stopped else { return }
        stopped = true
        worker.sync {
            if let adb, !androidPorts.isEmpty, let forwards = run(adb, ["forward", "--list"]) {
                for (serial, port) in androidPorts where hasForward(forwards, serial: serial, port: port) {
                    _ = run(adb, ["-s", serial, "forward", "--remove", "tcp:\(port)"])
                }
            }
            androidPorts.removeAll()
            for (process, _) in iPadProxies.values where process.isRunning { process.terminate() }
            iPadProxies.removeAll()
        }
    }

    private func refreshAndroid() -> [Endpoint] {
        guard let adb, let devices = run(adb, ["devices", "-l"]), let forwards = run(adb, ["forward", "--list"])
        else { return [] }
        let attached = devices.split(whereSeparator: \.isNewline).compactMap { line -> String? in
            let fields = line.split(whereSeparator: \.isWhitespace)
            guard fields.count >= 3, fields[1] == "device",
                  fields.dropFirst(2).contains(where: { $0.hasPrefix("usb:") }) else { return nil }
            return String(fields[0])
        }
        let present = Set(attached)
        androidPorts = androidPorts.filter { present.contains($0.key) && hasForward(forwards, serial: $0.key, port: $0.value) }
        return attached.compactMap { serial in
            let port: UInt16
            if let existing = androidPorts[serial] {
                port = existing
            } else {
                guard let value = run(adb, ["-s", serial, "forward", "tcp:0", "tcp:\(H264Wire.usbPort)"]),
                      let created = UInt16(value), created > 0 else { return nil }
                androidPorts[serial] = created
                port = created
            }
            return Endpoint(id: "android:\(serial)", port: port, android: true)
        }
    }

    private func hasForward(_ list: String, serial: String, port: UInt16) -> Bool {
        let expected = [serial, "tcp:\(port)", "tcp:\(H264Wire.usbPort)"]
        return list.split(whereSeparator: \.isNewline).contains {
            $0.split(whereSeparator: \.isWhitespace).map(String.init) == expected
        }
    }

    private func refreshIPads() -> [Endpoint] {
        guard let iproxy else { return [] }
        let attached: [String]
        if let ideviceID, let found = run(ideviceID, ["-l"]) {
            attached = found.split(whereSeparator: \.isWhitespace).map(String.init)
                .filter { iPadUDID == nil || $0 == iPadUDID }
        } else {
            // iproxy can still reach the first iPad if idevice_id is unavailable.
            attached = [iPadUDID ?? ""]
        }
        let present = Set(attached)
        for (serial, (process, _)) in iPadProxies where !present.contains(serial) || !process.isRunning {
            if process.isRunning { process.terminate() }
            iPadProxies.removeValue(forKey: serial)
        }
        return attached.compactMap { serial in
            let port: UInt16
            if let (_, existing) = iPadProxies[serial] {
                port = existing
            } else {
                guard let local = loopbackPort() else { return nil }
                let process = Process()
                process.executableURL = URL(fileURLWithPath: iproxy)
                process.arguments = ["-s", "127.0.0.1"] + (serial.isEmpty ? [] : ["-u", serial])
                    + ["\(local):\(H264Wire.usbPort)"]
                process.standardOutput = FileHandle.nullDevice
                process.standardError = FileHandle.nullDevice
                do { try process.run() } catch { return nil }
                iPadProxies[serial] = (process, local)
                port = local
            }
            return Endpoint(id: "ipad:\(serial)", port: port, android: false)
        }
    }

    private func loopbackPort() -> UInt16? {
        let fd = socket(AF_INET, SOCK_STREAM, IPPROTO_TCP)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let bound = withUnsafeMutablePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(fd, $0, length) == 0 && getsockname(fd, $0, &length) == 0
            }
        }
        return bound ? UInt16(bigEndian: address.sin_port) : nil
    }

    private func run(_ path: String, _ arguments: [String]) -> String? {
        let process = Process()
        let output = Pipe()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return nil }
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { return nil }
        return String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
