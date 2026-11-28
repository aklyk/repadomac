import AppKit
import ApplicationServices
import Foundation

final class MouseInput {
    var enabled: Bool { AXIsProcessTrusted() }
    private var displayID: CGDirectDisplayID
    private let source = CGEventSource(stateID: .privateState)
    private var down = false
    private var at = CGPoint.zero
    private var lastClickAt = Date.distantPast
    private var lastClickLocation = CGPoint.zero
    private var clickCount: Int64 = 1

    init(displayID: CGDirectDisplayID) { self.displayID = displayID }

    func useDisplay(_ id: CGDirectDisplayID) {
        releaseButton()
        displayID = id
        lastClickAt = .distantPast
    }

    func releaseButton() {
        if down { post(.leftMouseUp); down = false }
    }

    func point(for data: Data) -> CGPoint? {
        guard data.count == 4, CGDisplayIsActive(displayID) != 0 else { return nil }
        let bytes = Array(data)
        return location(x: UInt16(bytes[0]) << 8 | UInt16(bytes[1]),
                        y: UInt16(bytes[2]) << 8 | UInt16(bytes[3]), bounds: CGDisplayBounds(displayID))
    }

    private func location(x: UInt16, y: UInt16, bounds: CGRect) -> CGPoint {
        CGPoint(x: bounds.minX + Double(x) / 65535 * max(0, bounds.width - 1),
                y: bounds.minY + Double(y) / 65535 * max(0, bounds.height - 1))
    }

    func handle(_ type: UInt8, _ data: Data) {
        guard enabled, CGDisplayIsActive(displayID) != 0 else { releaseButton(); return }
        let bounds = CGDisplayBounds(displayID)
        let bytes = Array(data)
        func word(_ i: Int) -> UInt16 { UInt16(bytes[i]) << 8 | UInt16(bytes[i + 1]) }
        func point(_ i: Int) -> CGPoint { location(x: word(i), y: word(i + 2), bounds: bounds) }
        switch type {
        case 0x54 where bytes.count == 5:
            let point = point(1)
            switch bytes[0] {
            case 0:
                releaseButton()
                let now = Date()
                let nearby = hypot(point.x - lastClickLocation.x, point.y - lastClickLocation.y) <= 5
                clickCount = nearby && now.timeIntervalSince(lastClickAt) <= NSEvent.doubleClickInterval ? clickCount + 1 : 1
                lastClickAt = now
                lastClickLocation = point
                at = point
                post(.mouseMoved)
                post(.leftMouseDown)
                down = true
            case 1 where down:
                at = point
                post(.leftMouseDragged)
            case 2:
                at = point
                releaseButton()
            default: break
            }
        case 0x52 where bytes.count == 4:
            releaseButton()
            at = point(0)
            post(.mouseMoved)
            post(.rightMouseDown, button: .right)
            post(.rightMouseUp, button: .right)
        case 0x57 where bytes.count == 8:
            at = point(4)
            scroll(Int32(Int16(bitPattern: word(2))), Int32(Int16(bitPattern: word(0))))
        case 0x5a where bytes.count == 6:
            at = point(2)
            scroll(Int32(Int16(bitPattern: word(0))), 0, flags: .maskCommand)
        default: break
        }
    }

    private func post(_ type: CGEventType, button: CGMouseButton = .left) {
        guard let event = CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: at, mouseButton: button) else { return }
        event.flags = []
        event.setIntegerValueField(.mouseEventClickState, value: button == .left ? clickCount : 1)
        event.post(tap: .cghidEventTap)
    }

    private func scroll(_ v: Int32, _ h: Int32, flags: CGEventFlags = []) {
        guard let event = CGEvent(scrollWheelEvent2Source: source, units: .pixel, wheelCount: 2,
                                  wheel1: v, wheel2: h, wheel3: 0) else { return }
        event.location = at
        event.flags = flags
        event.post(tap: .cghidEventTap)
    }
}
