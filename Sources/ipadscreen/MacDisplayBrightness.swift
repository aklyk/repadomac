import CoreGraphics
import Darwin
import IOKit.graphics

enum MacDisplayBrightness {
    private typealias DisplayServicesReader = @convention(c) (CGDirectDisplayID, UnsafeMutablePointer<Float>) -> Int32
    private static let readWithDisplayServices: DisplayServicesReader? = {
        let path = "/System/Library/PrivateFrameworks/DisplayServices.framework/DisplayServices"
        guard let framework = dlopen(path, RTLD_LAZY | RTLD_LOCAL),
              let symbol = dlsym(framework, "DisplayServicesGetBrightness") else { return nil }
        return unsafeBitCast(symbol, to: DisplayServicesReader.self)
    }()

    #if arch(x86_64)
    private typealias DisplayService = @convention(c) (CGDirectDisplayID) -> io_service_t
    private static let displayService: DisplayService? = {
        guard let framework = dlopen(nil, RTLD_LAZY),
              let symbol = dlsym(framework, "CGDisplayIOServicePort") else { return nil }
        return unsafeBitCast(symbol, to: DisplayService.self)
    }()
    #endif

    static func readBuiltIn() -> UInt16? {
        var displays = [CGDirectDisplayID](repeating: 0, count: 16)
        var count: UInt32 = 0
        guard CGGetActiveDisplayList(UInt32(displays.count), &displays, &count) == .success,
              let display = displays.prefix(Int(count)).first(where: {
                  CGDisplayIsBuiltin($0) != 0 && CGDisplayIsAsleep($0) == 0
              }), let value = read(display), value.isFinite, (0...1).contains(value) else { return nil }
        return UInt16((value * 10_000).rounded())
    }

    private static func read(_ display: CGDirectDisplayID) -> Float? {
        var value: Float = 0
        if readWithDisplayServices?(display, &value) == 0 { return value }
        #if arch(x86_64)
        if let service = displayService?(display), service != 0,
           IODisplayGetFloatParameter(service, 0, kIODisplayBrightnessKey as CFString, &value) == 0 {
            return value
        }
        #endif
        return nil
    }
}
