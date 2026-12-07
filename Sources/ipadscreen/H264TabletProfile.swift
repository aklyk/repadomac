import CoreGraphics
import ColorSync
import Foundation

struct H264Bitrates {
    let usb: Int
    let wifi: Int

    subscript(link: AppState.Connection) -> Int { link == .usb ? usb : wifi }
}

enum H264BitrateRecord {
    static let kind: UInt8 = 0x62 // b

    static func decodeRequest(_ data: Data) -> (AppState.Connection, Int)? {
        guard data.count == 3, let first = data.first, first <= 1 else { return nil }
        return (first == 0 ? .usb : .wifi, Int(H264Wire.number(Data(data.dropFirst()))))
    }

    static func state(link: AppState.Connection, current: Int, presets: [Int]) -> Data {
        var data = Data([link == .usb ? 0 : 1])
        for value in [current] + presets {
            data.append(H264Wire.be(UInt16(value)))
        }
        return data
    }
}

struct H264DisplayPreference: Equatable, Sendable {
    let identifier: String

    init(id: CGDirectDisplayID) {
        if let uuid = CGDisplayCreateUUIDFromDisplayID(id)?.takeRetainedValue() {
            identifier = CFUUIDCreateString(nil, uuid) as String
        } else {
            identifier = "id:\(id)"
        }
    }

    init(identifier: String) {
        self.identifier = identifier
    }

    func activeDisplay() -> CGDirectDisplayID? {
        if identifier.hasPrefix("id:"), let id = CGDirectDisplayID(identifier.dropFirst(3)) {
            return id != 0 && CGDisplayIsActive(id) != 0 ? id : nil
        }
        guard let uuid = CFUUIDCreateFromString(nil, identifier as CFString) else { return nil }
        let id = CGDisplayGetDisplayIDFromUUID(uuid)
        return id != 0 && CGDisplayIsActive(id) != 0 ? id : nil
    }
}
