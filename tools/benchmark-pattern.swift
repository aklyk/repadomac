import AppKit
import QuartzCore

// Animation on the virtual screen drives capture without a timer on the app's main thread.
let app = NSApplication.shared
app.setActivationPolicy(.accessory)
guard let screen = NSScreen.screens.first(where: {
    let id = $0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID
    return id != CGMainDisplayID() && $0.frame.width == 1024 && $0.frame.height == 768
}) else { fatalError("The extended 1024x768 screen is missing") }

let window = NSWindow(contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false)
window.level = .statusBar
let view = NSView(frame: NSRect(origin: .zero, size: screen.frame.size))
view.wantsLayer = true
view.layer?.masksToBounds = true
view.layer?.backgroundColor = NSColor.black.cgColor
window.contentView = view
let grid = CALayer()
grid.bounds = CGRect(x: 0, y: 0, width: 1536, height: 1536)
grid.position = CGPoint(x: 512, y: 384)
for row in 0..<12 {
    for column in 0..<12 {
        let tile = CALayer()
        tile.frame = CGRect(x: column * 128 + 3, y: row * 128 + 3, width: 122, height: 122)
        tile.backgroundColor = NSColor(hue: CGFloat((row * 11 + column * 3) % 48) / 48,
                                       saturation: 0.65, brightness: 0.82, alpha: 1).cgColor
        grid.addSublayer(tile)
    }
}
view.layer?.addSublayer(grid)
let animation = CABasicAnimation(keyPath: "transform.rotation.z")
animation.fromValue = 0
animation.toValue = 2 * Double.pi
animation.duration = 3.7
animation.repeatCount = .infinity
grid.add(animation, forKey: "rotate")
window.orderFrontRegardless()
app.run()
