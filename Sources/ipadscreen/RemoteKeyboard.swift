import AppKit
import ApplicationServices
import Carbon.HIToolbox

enum RemoteControlRecord {
    static let capabilities: UInt8 = 0x63  // c
    static let focus: UInt8 = 0x66         // f
    static let key: UInt8 = 0x6b           // k
    static let text: UInt8 = 0x74          // t
    static let gesture: UInt8 = 0x67       // g
    static let clipboard: UInt8 = 0x70     // p
    static let display: UInt8 = 0x64       // d
    static let version: UInt8 = 1
    static let maxClipboardBytes = 128 * 1024
}

enum RemoteDisplaySource: UInt8 {
    case virtual = 0
    case builtIn = 1
}

final class RemoteKeyboard {
    private let source = CGEventSource(stateID: .privateState)
    private let focusQueue = DispatchQueue(label: "ipadscreen.accessibility", qos: .userInitiated)
    private var focusCheck: DispatchWorkItem?

    private static let supportedKeys = Set([kVK_Delete, kVK_Return, kVK_Escape, kVK_Tab,
                                            kVK_LeftArrow, kVK_RightArrow, kVK_DownArrow, kVK_UpArrow])

    func key(_ data: Data) {
        guard AXIsProcessTrusted(), data.count == 2, let code = data.first,
              Self.supportedKeys.contains(Int(code)), let modifiers = data.last else { return }
        post(CGKeyCode(code), flags: Self.flags(modifiers))
    }

    func text(_ data: Data) {
        guard AXIsProcessTrusted(), data.count <= 4097, let modifiers = data.first,
              let text = String(data: data.dropFirst(), encoding: .utf8), !text.isEmpty else { return }
        let flags = Self.flags(modifiers)
        if !flags.intersection([.maskCommand, .maskControl, .maskAlternate]).isEmpty {
            for character in text {
                if let key = Self.shortcutKey(for: character) { post(key, flags: flags) }
            }
            return
        }
        // Send Unicode independently of the Mac's active input language.
        let unicode = flags.contains(.maskShift) ? text.uppercased() : text
        var units = [UniChar]()
        for character in unicode {
            let next = Array(String(character).utf16)
            if !units.isEmpty, units.count + next.count > 20 {
                post(0, flags: [], unicode: units)
                units.removeAll(keepingCapacity: true)
            }
            if next.count > 20 {
                // Keep a long composed character together.
                post(0, flags: [], unicode: next)
            } else {
                units.append(contentsOf: next)
            }
        }
        if !units.isEmpty { post(0, flags: [], unicode: units) }
    }

    func gesture(_ data: Data, at point: CGPoint) {
        guard AXIsProcessTrusted(), let action = data.first else { return }
        // Spaces are selected on the display under the pointer.
        CGEvent(mouseEventSource: source, mouseType: .mouseMoved, mouseCursorPosition: point,
                mouseButton: .left)?.post(tap: .cghidEventTap)
        switch action {
        case 0: runDocklet("Mission Control")
        case 1: runDocklet("Launchpad")
        case 2, 3:
            let key = action == 2 ? kVK_RightArrow : kVK_LeftArrow
            // WindowServer matches the additional flags of physical arrow keys.
            post(CGKeyCode(key), flags: [.maskControl, .maskNumericPad, .maskSecondaryFn])
        case 4: runDocklet("Mission Control", arguments: ["1"])
        default: break
        }
    }

    func cancelFocusCheck() {
        focusCheck?.cancel()
        focusCheck = nil
    }

    func checkFocus(at point: CGPoint, completion: @escaping () -> Void) {
        cancelFocusCheck()
        let work = DispatchWorkItem {
            // AX calls can block while the focused application is busy.
            // Keep them off the capture and transport queue.
            guard AXIsProcessTrusted(), Self.focusedEditableField(at: point) else { return }
            completion()
        }
        focusCheck = work
        focusQueue.asyncAfter(deadline: .now() + .milliseconds(80), execute: work)
    }

    private func post(_ key: CGKeyCode, flags: CGEventFlags, unicode: [UniChar] = []) {
        for down in [true, false] {
            guard let event = CGEvent(keyboardEventSource: source, virtualKey: key, keyDown: down) else { return }
            event.flags = flags
            if !unicode.isEmpty {
                unicode.withUnsafeBufferPointer { event.keyboardSetUnicodeString(stringLength: $0.count, unicodeString: $0.baseAddress) }
            }
            event.post(tap: .cghidEventTap)
        }
    }

    private func runDocklet(_ name: String, arguments: [String] = []) {
        DispatchQueue.main.async {
            // LaunchServices places the system overlay on the active display.
            let app = URL(fileURLWithPath: "/System/Applications/\(name).app")
            let configuration = NSWorkspace.OpenConfiguration()
            configuration.arguments = arguments
            configuration.createsNewApplicationInstance = !arguments.isEmpty
            NSWorkspace.shared.openApplication(at: app, configuration: configuration) { _, error in
                if error != nil { Log.debug("Could not open \(name)") }
            }
        }
    }

    private static func flags(_ bits: UInt8) -> CGEventFlags {
        var flags: CGEventFlags = []
        if bits & 1 != 0 { flags.insert(.maskCommand) }
        if bits & 2 != 0 { flags.insert(.maskAlternate) }
        if bits & 4 != 0 { flags.insert(.maskControl) }
        if bits & 8 != 0 { flags.insert(.maskShift) }
        return flags
    }

    private static let shortcutKeys: [Character: Int] = [
        "a": kVK_ANSI_A, "b": kVK_ANSI_B, "c": kVK_ANSI_C, "d": kVK_ANSI_D, "e": kVK_ANSI_E,
        "f": kVK_ANSI_F, "g": kVK_ANSI_G, "h": kVK_ANSI_H, "i": kVK_ANSI_I, "j": kVK_ANSI_J,
        "k": kVK_ANSI_K, "l": kVK_ANSI_L, "m": kVK_ANSI_M, "n": kVK_ANSI_N, "o": kVK_ANSI_O,
        "p": kVK_ANSI_P, "q": kVK_ANSI_Q, "r": kVK_ANSI_R, "s": kVK_ANSI_S, "t": kVK_ANSI_T,
        "u": kVK_ANSI_U, "v": kVK_ANSI_V, "w": kVK_ANSI_W, "x": kVK_ANSI_X, "y": kVK_ANSI_Y,
        "z": kVK_ANSI_Z, "0": kVK_ANSI_0, "1": kVK_ANSI_1, "2": kVK_ANSI_2, "3": kVK_ANSI_3,
        "4": kVK_ANSI_4, "5": kVK_ANSI_5, "6": kVK_ANSI_6, "7": kVK_ANSI_7, "8": kVK_ANSI_8,
        "9": kVK_ANSI_9, " ": kVK_Space, "-": kVK_ANSI_Minus, "=": kVK_ANSI_Equal,
        "[": kVK_ANSI_LeftBracket, "]": kVK_ANSI_RightBracket, "/": kVK_ANSI_Slash,
        ",": kVK_ANSI_Comma, ".": kVK_ANSI_Period, ";": kVK_ANSI_Semicolon,
        "'": kVK_ANSI_Quote, "\\": kVK_ANSI_Backslash, "`": kVK_ANSI_Grave
    ]
    private static let russianKeys = Dictionary(uniqueKeysWithValues: zip(
        "йцукенгшщзхъфывапролджэячсмитьбюё", "qwertyuiop[]asdfghjkl;'zxcvbnm,.`"))

    private static func shortcutKey(for character: Character) -> CGKeyCode? {
        let lower = String(character).lowercased()
        guard lower.count == 1, let letter = lower.first else { return nil }
        return shortcutKeys[russianKeys[letter] ?? letter].map(CGKeyCode.init)
    }

    private static func focusedEditableField(at point: CGPoint) -> Bool {
        let system = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(system, 0.15)
        guard let application = element(system, kAXFocusedApplicationAttribute) else { return false }
        AXUIElementSetMessagingTimeout(application, 0.15)
        guard let field = element(application, kAXFocusedUIElementAttribute), editable(field) else { return false }
        var hit: AXUIElement?
        guard AXUIElementCopyElementAtPosition(system, Float(point.x), Float(point.y), &hit) == .success else { return false }
        // Text inside a web input can hit an AX child of the focused field.
        for _ in 0..<5 {
            guard let current = hit else { return false }
            if CFEqual(field, current) { return true }
            hit = element(current, kAXParentAttribute)
        }
        return false
    }

    private static func editable(_ element: AXUIElement) -> Bool {
        if let editable = attribute(element, "AXEditable") as? Bool { return editable }
        guard let role = attribute(element, kAXRoleAttribute) as? String,
              [kAXTextFieldRole, kAXTextAreaRole, kAXComboBoxRole, "AXSearchField"].contains(role) else { return false }
        var settable = DarwinBoolean(false)
        return AXUIElementIsAttributeSettable(element, kAXValueAttribute as CFString, &settable) == .success && settable.boolValue
    }

    private static func attribute(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
        var result: CFTypeRef?
        return AXUIElementCopyAttributeValue(element, name as CFString, &result) == .success ? result : nil
    }

    private static func element(_ element: AXUIElement, _ name: String) -> AXUIElement? {
        guard let value = attribute(element, name), CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return unsafeDowncast(value, to: AXUIElement.self)
    }
}
