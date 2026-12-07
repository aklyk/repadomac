import Foundation

/// Owns one loopback ADB forward. ADB calls stay off the video encoder queue.
final class AndroidCable {
    private struct Binding {
        let serial: String
        let port: UInt16
        var local: String { "tcp:\(port)" }
    }

    private let worker = DispatchQueue(label: "ipadscreen.android-adb", qos: .utility)
    private let callbackQueue: DispatchQueue
    private let adb: URL
    private var stopped = false
    private var pending = false
    private var binding: Binding?

    init?(callbackQueue: DispatchQueue) {
        let sdk = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Android/sdk/platform-tools/adb")
        if let installed = findExecutable("adb") {
            adb = URL(fileURLWithPath: installed)
        } else if FileManager.default.isExecutableFile(atPath: sdk.path) {
            adb = sdk
        } else {
            return nil
        }
        self.callbackQueue = callbackQueue
    }

    func refresh(_ found: @escaping (UInt16) -> Void) {
        guard !stopped, !pending else { return }
        pending = true
        worker.async { [self] in
            let port = refreshBinding()?.port
            callbackQueue.async { [self] in
                pending = false
                if !stopped, let port { found(port) }
            }
        }
    }

    func stop() {
        guard !stopped else { return }
        stopped = true
        worker.async { [self] in
            if let binding, hasForward(binding) {
                _ = run(["-s", binding.serial, "forward", "--remove", binding.local])
            }
            binding = nil
        }
    }

    private func refreshBinding() -> Binding? {
        if let binding, hasForward(binding) { return binding }
        binding = nil
        guard let serial = run(["-d", "get-serialno"]), !serial.isEmpty, serial != "unknown",
              let value = run(["-s", serial, "forward", "tcp:0", "tcp:\(H264Wire.usbPort)"]),
              let port = UInt16(value), port > 0 else { return nil }
        let result = Binding(serial: serial, port: port)
        binding = result
        return result
    }

    private func hasForward(_ binding: Binding) -> Bool {
        let expected = [binding.serial, binding.local, "tcp:\(H264Wire.usbPort)"]
        return run(["forward", "--list"])?.split(whereSeparator: \.isNewline).contains {
            $0.split(whereSeparator: \.isWhitespace).map(String.init) == expected
        } == true
    }

    private func run(_ arguments: [String]) -> String? {
        let process = Process()
        let output = Pipe()
        process.executableURL = adb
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
