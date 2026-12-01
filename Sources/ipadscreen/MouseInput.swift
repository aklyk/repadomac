import AppKit
import ApplicationServices
import Foundation

final class MouseInput {
    var enabled: Bool { AXIsProcessTrusted() }
    private var displayID: CGDirectDisplayID
    private let source = CGEventSource(stateID: .privateState)
    private var down = false
    private var buttonModifiers: CGEventFlags = []
    private var at = CGPoint.zero
    private var scrollAnchor: CGPoint?
    private var lastClickAt = Date.distantPast
    private var lastClickLocation = CGPoint.zero
    private var lastClickModifiers: CGEventFlags = []
    private var clickCount: Int64 = 1

    init(displayID: CGDirectDisplayID) { self.displayID = displayID }

    func useDisplay(_ id: CGDirectDisplayID) {
        releaseInputs()
        displayID = id
        lastClickAt = .distantPast
    }

    func releaseInputs() {
        releaseButton()
        finishScroll(.cancelled)
    }

    private func releaseButton() {
        guard down else { return }
        post(.leftMouseUp, flags: buttonModifiers)
        down = false
        buttonModifiers = []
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
        guard enabled, CGDisplayIsActive(displayID) != 0 else { releaseInputs(); return }
        let bounds = CGDisplayBounds(displayID)
        let bytes = Array(data)
        func word(_ i: Int) -> UInt16 { UInt16(bytes[i]) << 8 | UInt16(bytes[i + 1]) }
        func point(_ i: Int) -> CGPoint { location(x: word(i), y: word(i + 2), bounds: bounds) }
        switch type {
        case 0x54 where bytes.count == 5 || (bytes.count == 6 && bytes[0] == 0):
            let point = point(1)
            switch bytes[0] {
            case 0:
                releaseInputs()
                // The optional modifier byte applies to the whole button press.
                buttonModifiers = bytes.count == 6 ? RemoteControlRecord.modifierFlags(bytes[5]) : []
                let now = Date()
                let nearby = hypot(point.x - lastClickLocation.x, point.y - lastClickLocation.y) <= 5
                let repeatsClick = nearby && buttonModifiers == lastClickModifiers &&
                    now.timeIntervalSince(lastClickAt) <= NSEvent.doubleClickInterval
                clickCount = repeatsClick ? clickCount + 1 : 1
                lastClickAt = now
                lastClickLocation = point
                lastClickModifiers = buttonModifiers
                at = point
                post(.mouseMoved)
                post(.leftMouseDown, flags: buttonModifiers)
                down = true
            case 1 where down:
                at = point
                post(.leftMouseDragged, flags: buttonModifiers)
            case 2:
                at = point
                releaseButton()
            default: break
            }
        case 0x52 where bytes.count == 4:
            releaseInputs()
            at = point(0)
            post(.mouseMoved)
            post(.rightMouseDown, button: .right)
            post(.rightMouseUp, button: .right)
        case RemoteControlRecord.scroll where bytes.count == 8 || bytes.count == 9:
            let v = Int32(Int16(bitPattern: word(2)))
            let h = Int32(Int16(bitPattern: word(0)))
            if bytes.count == 8 {
                postScroll(v, h, at: point(4))
            } else if let phase = CGScrollPhase(rawValue: UInt32(bytes[8])) {
                scrollGesture(phase, v: v, h: h, at: point(4))
            }
        case 0x5a where bytes.count == 6:
            postScroll(Int32(Int16(bitPattern: word(0))), 0, at: point(2), flags: .maskCommand)
        default: break
        }
    }

    private func post(_ type: CGEventType, button: CGMouseButton = .left, flags: CGEventFlags = []) {
        guard let event = CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: at, mouseButton: button) else { return }
        event.flags = flags
        event.setIntegerValueField(.mouseEventClickState, value: button == .left ? clickCount : 1)
        event.post(tap: .cghidEventTap)
    }

    private func scrollGesture(_ phase: CGScrollPhase, v: Int32, h: Int32, at point: CGPoint) {
        switch phase {
        case .began:
            finishScroll(.cancelled)
            scrollAnchor = point
            postScroll(0, 0, at: point, phase: .began)
        case .changed:
            if let scrollAnchor, v != 0 || h != 0 {
                postScroll(v, h, at: scrollAnchor, phase: .changed)
            }
        case .ended, .cancelled:
            finishScroll(phase)
        default:
            break
        }
    }

    private func finishScroll(_ phase: CGScrollPhase) {
        guard let scrollAnchor else { return }
        self.scrollAnchor = nil
        postScroll(0, 0, at: scrollAnchor, phase: phase)
    }

    private func postScroll(_ v: Int32, _ h: Int32, at point: CGPoint,
                            flags: CGEventFlags = [], phase: CGScrollPhase? = nil) {
        guard let event = CGEvent(scrollWheelEvent2Source: source, units: .pixel, wheelCount: 2,
                                  wheel1: v, wheel2: h, wheel3: 0) else { return }
        event.location = point
        event.flags = flags
        if let phase { event.setIntegerValueField(.scrollWheelEventScrollPhase, value: Int64(phase.rawValue)) }
        event.post(tap: .cghidEventTap)
    }
}
