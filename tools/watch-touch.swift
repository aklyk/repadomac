import ApplicationServices
import Foundation

// Listen-only probe. It prints mouse events on the test display and
// ignores events anywhere else.
let display = CGGetOnlineDisplayList
var ids = [CGDirectDisplayID](repeating: 0, count: 16)
var count: UInt32 = 0
guard display(UInt32(ids.count), &ids, &count) == .success,
      let id = ids.prefix(Int(count)).first(where: {
          $0 != CGMainDisplayID() && CGDisplayBounds($0).width == 1024 && CGDisplayBounds($0).height == 768
      }) else { fatalError("Virtual display missing") }
var bounds = CGDisplayBounds(id)
let mask = [CGEventType.leftMouseDown, .leftMouseUp, .leftMouseDragged, .rightMouseDown, .rightMouseUp, .scrollWheel]
    .reduce(CGEventMask(0)) { $0 | (1 << $1.rawValue) }
let callback: CGEventTapCallBack = { _, kind, event, info in
    guard let info, info.assumingMemoryBound(to: CGRect.self).pointee.contains(event.location) else {
        return Unmanaged.passUnretained(event)
    }
    let names: [CGEventType: String] = [
        .leftMouseDown: "down", .leftMouseUp: "up", .leftMouseDragged: "drag",
        .rightMouseDown: "right-down", .rightMouseUp: "right-up", .scrollWheel: "scroll",
    ]
    let p = event.location
    let y = event.getIntegerValueField(.scrollWheelEventPointDeltaAxis1)
    let x = event.getIntegerValueField(.scrollWheelEventPointDeltaAxis2)
    let clicks = kind == .scrollWheel ? 0 : event.getIntegerValueField(.mouseEventClickState)
    print("\(names[kind, default: "unknown"]) at \(Int(p.x)),\(Int(p.y)) dx=\(x) dy=\(y) command=\(event.flags.contains(.maskCommand)) clicks=\(clicks)")
    fflush(stdout)
    return Unmanaged.passUnretained(event)
}
withUnsafeMutablePointer(to: &bounds) { bounds in
    guard let tap = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .tailAppendEventTap,
                                      options: .listenOnly, eventsOfInterest: mask,
                                      callback: callback, userInfo: bounds) else { fatalError("Mouse event tap permission missing") }
    let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
    CFRunLoopAddSource(CFRunLoopGetCurrent(), source, .commonModes)
    CGEvent.tapEnable(tap: tap, enable: true)
    print("Listening for mouse events on the 1024x768 virtual display")
    fflush(stdout)
    CFRunLoopRunInMode(.defaultMode, 35, false)
}
