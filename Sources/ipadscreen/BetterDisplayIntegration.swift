import AppKit
import CoreGraphics

enum BetterDisplayIntegration {
    @MainActor
    static var executable: URL? {
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: "pro.betterdisplay.BetterDisplay")
            .flatMap(Bundle.init(url:))?.executableURL
    }

    // The CLI can wait for WindowServer. Call it off the main actor.
    static func run(_ arguments: [String], using executable: URL) -> Data? {
        let process = Process()
        let output = Pipe()
        process.executableURL = executable
        process.arguments = arguments
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            return nil
        }
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return process.terminationStatus == 0 ? data : nil
    }

    static func createDisplay(using executable: URL) -> CGDirectDisplayID? {
        let baseName = "RePadoMac Display"
        var name = baseName
        var suffix = 2
        while run(["get", "-name=\(name)", "-type=VirtualScreen", "-identifiers"], using: executable) != nil {
            name = "\(baseName) \(suffix)"
            suffix += 1
        }

        let serial = UInt32.random(in: 1...UInt32.max)
        let arguments = ["create", "-type=VirtualScreen", "-virtualScreenName=\(name)",
                         "-virtualScreenSerial=\(serial)", "-aspectWidth=4", "-aspectHeight=3",
                         "-virtualScreenHiDPI=on", "-connected=on"]
        guard run(arguments, using: executable) != nil else { return nil }

        for _ in 0..<10 {
            let query = ["get", "-type=VirtualScreen", "-serial=\(serial)", "-identifiers"]
            if let data = run(query, using: executable),
               let info = try? JSONDecoder().decode(DisplayIdentifiers.self, from: data),
               let id = CGDirectDisplayID(info.displayID), id != 0, CGDisplayIsActive(id) != 0 {
                _ = run(["set", "-displayID=\(id)", "-resolution=1024x768", "-hiDPI=on"], using: executable)
                return id
            }
            Thread.sleep(forTimeInterval: 0.1)
        }
        return nil
    }

    private struct DisplayIdentifiers: Decodable {
        let displayID: String
    }
}
