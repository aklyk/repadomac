import AppKit
import CoreGraphics

enum BetterDisplayIntegration {
    enum RemovalResult {
        case removed
        case removedWithModeChanges
        case failed
    }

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

    static func canManageVirtualDisplay(_ id: CGDirectDisplayID) -> Bool {
        id != 0 && CGDisplayIsActive(id) != 0 && CGDisplayVendorNumber(id) == 0x0896
    }

    static func removeDisplay(_ id: CGDirectDisplayID, matching display: H264DisplayPreference,
                              using executable: URL) -> RemovalResult {
        guard canManageVirtualDisplay(id), UUID(uuidString: display.identifier) != nil,
              display.activeDisplay() == id else { return .failed }
        let selection = ["-UUID=\(display.identifier)", "-type=VirtualScreen"]
        guard let data = run(["get"] + selection + ["-identifiers"], using: executable),
              let info = try? JSONDecoder().decode(DisplayIdentifiers.self, from: data),
              info.deviceType == "VirtualScreen", CGDirectDisplayID(info.displayID) == id,
              let tagID = info.tagID, let tag = Int(tagID), tag > 0,
              display.activeDisplay() == id else { return .failed }

        let otherModes = activeVirtualModes(excluding: id)
        guard run(["discard"] + selection + ["-tagID=\(tag)"], using: executable) != nil else { return .failed }
        for _ in 0..<20 {
            if display.activeDisplay() == nil { break }
            Thread.sleep(forTimeInterval: 0.05)
        }
        guard display.activeDisplay() == nil else { return .failed }
        guard !otherModes.isEmpty else { return .removed }

        // WindowServer can reapply the display layout after the removed display goes inactive.
        Thread.sleep(forTimeInterval: 2)
        var result = RemovalResult.removed
        for (identity, mode) in otherModes {
            guard let activeID = identity.activeDisplay(),
                  CGDisplayCopyDisplayMode(activeID).map(DisplaySizeMode.init) != mode else { continue }
            if !mode.apply(to: activeID, using: executable) { result = .removedWithModeChanges }
        }
        return result
    }

    private static func activeVirtualModes(excluding removedID: CGDirectDisplayID)
        -> [(H264DisplayPreference, DisplaySizeMode)] {
        var count: UInt32 = 0
        guard CGGetActiveDisplayList(0, nil, &count) == .success, count > 0 else { return [] }
        var displays = [CGDirectDisplayID](repeating: 0, count: Int(count))
        guard CGGetActiveDisplayList(count, &displays, &count) == .success else { return [] }
        return displays.prefix(Int(count)).compactMap { id in
            guard id != removedID, canManageVirtualDisplay(id), let mode = CGDisplayCopyDisplayMode(id)
            else { return nil }
            let identity = H264DisplayPreference(id: id)
            guard UUID(uuidString: identity.identifier) != nil else { return nil }
            return (identity, DisplaySizeMode(mode))
        }
    }

    private struct DisplayIdentifiers: Decodable {
        let displayID: String
        let deviceType: String?
        let tagID: String?
    }
}
