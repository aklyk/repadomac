import Foundation

enum ScreenCodec: String, CaseIterable {
    case h264, jpeg
}

/// Settings that can change while the app is running.
///
/// Changes from the UI go straight to the capture and streaming side, so
/// frame rate, quality and scale can change without a restart. Values are
/// stored in `UserDefaults` so the next launch picks up where we left off.
final class Settings {

    static let shared = Settings()
    static let usbBitratePresets = [1_500, 2_600, 4_000, 6_000, 8_000, 12_000]  // kbps
    static let wifiBitratePresets = [800, 1_500, 2_600, 3_200, 4_000, 6_000, 8_000, 12_000]
    static let androidWiFiBitratePresets = [12_000, 16_000, 20_000]

    /// Called whenever a setting changes. The engine and the UI subscribe.
    var onChange: ((Settings) -> Void)?

    private let defaults: UserDefaults
    private let lock = NSLock()

    private enum Key {
        static let fps = "fps"
        static let quality = "quality"
        static let autoQuality = "autoQuality"
        static let scale = "scale"
        static let useUSB = "useUSB"
        static let displayID = "displayID"
        static let lastPhysicalDisplay = "lastPhysicalDisplay"
        static let port = "port"
        static let pairingCode = "pairingCode"
        static let pairedDevices = "pairedDevices"
        static let codec = "codec"
        static let wifiFPS = "wifiFPS"
        static let usbBitrate = "usbBitrateKbps"
        static let wifiBitrate = "wifiBitrateKbps"
        static let touchEnabled = "touchEnabled"
        static let clipboardSyncEnabled = "clipboardSyncEnabled"
        static let systemAudioEnabled = "systemAudioEnabled"
        static let showIPadBatteryPercentage = "showIPadBatteryPercentage"
        static let h264Devices = "h264Devices"
        static let h264AndroidDevices = "h264AndroidDevices"
        static let h264TabletBitrates = "h264TabletBitrates"
        static let h264TabletDisplays = "h264TabletDisplays"
        static let h264PhysicalDisplays = "h264PhysicalDisplays"
        static let h264TabletUSB = "h264TabletUSB"
        static let h264CableDevices = "h264CableDevices"
        static let androidMode = "androidMode"
        static let androidUseUSB = "androidUseUSB"
        static let androidWiFiBitrate = "androidWiFiBitrateKbps"
    }

    private init() {
        let arguments = CommandLine.arguments
        if arguments.contains(where: { $0 == "--android" || $0 == "--android-usb" || $0 == "--android-wifi" }),
           let androidDefaults = UserDefaults(suiteName: "com.aklyk.repadomac.android-usb") {
            defaults = androidDefaults
        } else {
            defaults = .standard
            migrateLegacySettings()
        }
        defaults.register(defaults: [
            Key.fps: 60,
            Key.codec: ScreenCodec.h264.rawValue,
            Key.wifiFPS: 30,
            Key.usbBitrate: 4_000,
            Key.wifiBitrate: 2_600,
            Key.androidMode: false,
            Key.androidUseUSB: true,
            Key.androidWiFiBitrate: 16_000,
            Key.touchEnabled: true,
            Key.clipboardSyncEnabled: true,
            Key.systemAudioEnabled: false,
            Key.showIPadBatteryPercentage: false,
            Key.quality: 0.52,
            Key.autoQuality: true,
            Key.scale: 1.0,
            // USB first: with the cable attached the iPad connects without a
            // pairing code; without it the stream falls back to Wi-Fi.
            Key.useUSB: true,
            Key.port: 8765,
        ])
    }

    private func migrateLegacySettings() {
        let domain = "com.aklyk.repadomac"
        guard Bundle.main.bundleIdentifier == domain else { return }
        var current = defaults.persistentDomain(forName: domain) ?? [:]
        let marker = "migratedLegacySettings"
        guard current[marker] as? Bool != true else { return }

        let legacy = defaults.persistentDomain(forName: "com.george.ipadscreen.h264mac") ?? [:]
        let keys = [Key.fps, Key.quality, Key.autoQuality, Key.scale, Key.useUSB, Key.displayID, Key.port,
                    Key.pairingCode, Key.pairedDevices, Key.codec, Key.wifiFPS, Key.usbBitrate, Key.wifiBitrate,
                    Key.touchEnabled, Key.clipboardSyncEnabled, Key.systemAudioEnabled, Key.h264Devices]
        for key in keys where current[key] == nil {
            current[key] = legacy[key]
        }
        current[marker] = true
        defaults.setPersistentDomain(current, forName: domain)
    }

    // MARK: - Settings

    /// H.264 USB frame rate limit, or target rate for JPEG.
    var fps: Int {
        get { read { defaults.integer(forKey: Key.fps) } }
        set { write { defaults.set(max(1, min(60, newValue)), forKey: Key.fps) } }
    }

    /// JPEG quality (0-1). With `autoQuality` on, the controller keeps
    /// updating this; with it off, it stays at the user's value.
    var quality: Double {
        get { read { defaults.double(forKey: Key.quality) } }
        set { write { defaults.set(max(0.1, min(0.95, newValue)), forKey: Key.quality) } }
    }

    /// Whether quality adjusts automatically. When off, the user's value holds.
    var autoQuality: Bool {
        get { read { defaults.bool(forKey: Key.autoQuality) } }
        set { write { defaults.set(newValue, forKey: Key.autoQuality) } }
    }

    /// Capture scale (0.25-1.0). It directly drives decode cost on the
    /// iPad, so it's the setting that affects frame rate the most.
    var scale: Double {
        get { read { defaults.double(forKey: Key.scale) } }
        set { write { defaults.set(max(0.25, min(1.0, newValue)), forKey: Key.scale) } }
    }

    var useUSB: Bool {
        get { read { defaults.bool(forKey: connectionModeKey) } }
        set { write { defaults.set(newValue, forKey: connectionModeKey) } }
    }

    private var connectionModeKey: String {
        let h264 = defaults.string(forKey: Key.codec) == ScreenCodec.h264.rawValue
        return h264 && defaults.bool(forKey: Key.androidMode) ? Key.androidUseUSB : Key.useUSB
    }

    var codec: ScreenCodec {
        get { read { ScreenCodec(rawValue: defaults.string(forKey: Key.codec) ?? "") ?? .h264 } }
        set { write { defaults.set(newValue.rawValue, forKey: Key.codec) } }
    }

    var wifiFPS: Int {
        get { read { max(15, min(60, defaults.integer(forKey: Key.wifiFPS))) } }
        set { write { defaults.set(max(15, min(60, newValue)), forKey: Key.wifiFPS) } }
    }

    var usbBitrateKbps: Int {
        get { read { nearestBitrate(defaults.integer(forKey: Key.usbBitrate), in: Self.usbBitratePresets) } }
        set { write { defaults.set(nearestBitrate(newValue, in: Self.usbBitratePresets), forKey: Key.usbBitrate) } }
    }

    var wifiBitrateKbps: Int {
        get { read { nearestBitrate(defaults.integer(forKey: Key.wifiBitrate), in: Self.wifiBitratePresets) } }
        set { write { defaults.set(nearestBitrate(newValue, in: Self.wifiBitratePresets), forKey: Key.wifiBitrate) } }
    }

    var androidMode: Bool {
        get { read { defaults.bool(forKey: Key.androidMode) } }
        set { write { defaults.set(newValue, forKey: Key.androidMode) } }
    }

    var androidWiFiBitrateKbps: Int {
        get { read { nearestBitrate(defaults.integer(forKey: Key.androidWiFiBitrate), in: Self.androidWiFiBitratePresets) } }
        set { write { defaults.set(nearestBitrate(newValue, in: Self.androidWiFiBitratePresets), forKey: Key.androidWiFiBitrate) } }
    }

    /// Older releases stored arbitrary slider positions. Match the closest
    /// preset and prefer the lower bitrate when the distances are equal.
    private func nearestBitrate(_ value: Int, in presets: [Int]) -> Int {
        guard let index = presets.firstIndex(where: { $0 >= value }) else { return presets.last! }
        let upper = presets[index]
        guard index > 0 else { return upper }
        let lower = presets[index - 1]
        return value - lower <= upper - value ? lower : upper
    }

    var touchEnabled: Bool {
        get { read { defaults.bool(forKey: Key.touchEnabled) } }
        set { write { defaults.set(newValue, forKey: Key.touchEnabled) } }
    }

    var clipboardSyncEnabled: Bool {
        get { read { defaults.bool(forKey: Key.clipboardSyncEnabled) } }
        set { write { defaults.set(newValue, forKey: Key.clipboardSyncEnabled) } }
    }

    var systemAudioEnabled: Bool {
        get { read { defaults.bool(forKey: Key.systemAudioEnabled) } }
        set { write { defaults.set(newValue, forKey: Key.systemAudioEnabled) } }
    }

    var showIPadBatteryPercentage: Bool {
        get { read { defaults.bool(forKey: Key.showIPadBatteryPercentage) } }
        set { write { defaults.set(newValue, forKey: Key.showIPadBatteryPercentage) } }
    }

    func h264Key(for id: String) -> String? {
        read { (defaults.dictionary(forKey: Key.h264Devices) as? [String: String])?[id] }
    }

    var hasH264Pairing: Bool {
        read { !(defaults.dictionary(forKey: Key.h264Devices) ?? [:]).isEmpty }
    }

    func h264DeviceIsAndroid(_ id: String) -> Bool {
        read { defaults.stringArray(forKey: Key.h264AndroidDevices)?.contains(id) == true }
    }

    func h264USBPreferred(for id: String?, android: Bool) -> Bool {
        read {
            let preferences = defaults.dictionary(forKey: Key.h264TabletUSB) as? [String: Bool]
            return id.flatMap { preferences?[$0] } ?? defaults.bool(forKey: android ? Key.androidUseUSB : Key.useUSB)
        }
    }

    func storeH264USBPreferred(_ preferred: Bool, for id: String?, android: Bool) {
        write {
            if let id {
                var preferences = defaults.dictionary(forKey: Key.h264TabletUSB) as? [String: Bool] ?? [:]
                preferences[id] = preferred
                defaults.set(preferences, forKey: Key.h264TabletUSB)
            } else {
                defaults.set(preferred, forKey: android ? Key.androidUseUSB : Key.useUSB)
            }
        }
    }

    func h264Device(forCable cable: String) -> String? {
        read { defaults.dictionary(forKey: Key.h264CableDevices)?[cable] as? String }
    }

    func storeH264Device(_ id: String, forCable cable: String) {
        write {
            var bindings = defaults.dictionary(forKey: Key.h264CableDevices) as? [String: String] ?? [:]
            if bindings[cable] == id { return }
            bindings[cable] = id
            defaults.set(bindings, forKey: Key.h264CableDevices)
        }
    }

    static func h264BitratePresets(android: Bool, link: AppState.Connection) -> [Int] {
        if android { return link == .usb ? [] : androidWiFiBitratePresets }
        return link == .usb ? usbBitratePresets : wifiBitratePresets
    }

    func h264Bitrates(for id: String?, android: Bool) -> H264Bitrates {
        read {
            let entries = defaults.dictionary(forKey: Key.h264TabletBitrates) as? [String: [String: Int]]
            let saved = id.flatMap { entries?[$0] }
            let usb = android ? AndroidStreamProfile.usbBitrate / 1_000 : nearestBitrate(
                saved?["usb"] ?? defaults.integer(forKey: Key.usbBitrate), in: Self.usbBitratePresets)
            let wifiKey = android ? Key.androidWiFiBitrate : Key.wifiBitrate
            let wifi = nearestBitrate(saved?["wifi"] ?? defaults.integer(forKey: wifiKey),
                                      in: Self.h264BitratePresets(android: android, link: .wifi))
            return H264Bitrates(usb: usb, wifi: wifi)
        }
    }

    func storeH264Bitrate(_ rate: Int, for id: String?, android: Bool, link: AppState.Connection) {
        guard Self.h264BitratePresets(android: android, link: link).contains(rate) else { return }
        if let id {
            write {
                var entries = defaults.dictionary(forKey: Key.h264TabletBitrates) as? [String: [String: Int]] ?? [:]
                entries[id, default: [:]][link == .usb ? "usb" : "wifi"] = rate
                defaults.set(entries, forKey: Key.h264TabletBitrates)
            }
        } else if android {
            androidWiFiBitrateKbps = rate
        } else if link == .usb {
            usbBitrateKbps = rate
        } else {
            wifiBitrateKbps = rate
        }
    }

    func h264Display(for id: String) -> H264DisplayPreference? {
        read {
            let entries = defaults.dictionary(forKey: Key.h264TabletDisplays) as? [String: String]
            return entries?[id].map(H264DisplayPreference.init(identifier:))
        }
    }

    func storeH264Display(_ display: H264DisplayPreference, for id: String) {
        write {
            var entries = defaults.dictionary(forKey: Key.h264TabletDisplays) as? [String: String] ?? [:]
            entries[id] = display.identifier
            defaults.set(entries, forKey: Key.h264TabletDisplays)
        }
    }

    func clearDisplayPreferences(_ display: H264DisplayPreference, id: UInt32, mainDisplayID: UInt32) {
        write {
            for key in [Key.h264TabletDisplays, Key.h264PhysicalDisplays] {
                let entries = defaults.dictionary(forKey: key) as? [String: String] ?? [:]
                defaults.set(entries.filter { $0.value != display.identifier }, forKey: key)
            }
            if defaults.string(forKey: Key.lastPhysicalDisplay) == display.identifier {
                defaults.removeObject(forKey: Key.lastPhysicalDisplay)
            }
            if defaults.integer(forKey: Key.displayID) == Int(id) {
                defaults.set(Int(mainDisplayID), forKey: Key.displayID)
            }
        }
    }

    func h264PhysicalDisplay(for id: String) -> H264DisplayPreference? {
        read {
            let entries = defaults.dictionary(forKey: Key.h264PhysicalDisplays) as? [String: String]
            return entries?[id].map(H264DisplayPreference.init(identifier:))
        }
    }

    func storeH264PhysicalDisplay(_ display: H264DisplayPreference, for id: String) {
        write {
            var entries = defaults.dictionary(forKey: Key.h264PhysicalDisplays) as? [String: String] ?? [:]
            if entries[id] == display.identifier { return }
            entries[id] = display.identifier
            defaults.set(entries, forKey: Key.h264PhysicalDisplays)
        }
    }

    func storeH264Key(_ key: String, for id: String, android: Bool) {
        write {
            var devices = defaults.dictionary(forKey: Key.h264Devices) as? [String: String] ?? [:]
            devices[id] = key
            defaults.set(devices, forKey: Key.h264Devices)
            var androidDevices = Set(defaults.stringArray(forKey: Key.h264AndroidDevices) ?? [])
            if android { androidDevices.insert(id) }
            else { androidDevices.remove(id) }
            defaults.set(Array(androidDevices).sorted(), forKey: Key.h264AndroidDevices)
        }
    }

    func forgetH264Devices(_ id: String? = nil) {
        write {
            let devices = (defaults.dictionary(forKey: Key.h264Devices) ?? [:]).filter { id != nil && $0.key != id }
            defaults.set(devices, forKey: Key.h264Devices)
            let android = (defaults.stringArray(forKey: Key.h264AndroidDevices) ?? []).filter { devices[$0] != nil }
            defaults.set(android, forKey: Key.h264AndroidDevices)
            for key in [Key.h264TabletBitrates, Key.h264TabletDisplays, Key.h264PhysicalDisplays, Key.h264TabletUSB] {
                let profiles = defaults.dictionary(forKey: key) ?? [:]
                defaults.set(profiles.filter { devices[$0.key] != nil }, forKey: key)
            }
            let cables = defaults.dictionary(forKey: Key.h264CableDevices) as? [String: String] ?? [:]
            defaults.set(cables.filter { devices[$0.value] != nil }, forKey: Key.h264CableDevices)
        }
    }

    /// ID of the mirrored display. 0 means pick automatically.
    var displayID: UInt32 {
        get { read { UInt32(defaults.integer(forKey: Key.displayID)) } }
        set { write { defaults.set(Int(newValue), forKey: Key.displayID) } }
    }

    var lastPhysicalDisplay: String? {
        get { read { defaults.string(forKey: Key.lastPhysicalDisplay) } }
        set { write { defaults.set(newValue, forKey: Key.lastPhysicalDisplay) } }
    }

    var port: UInt16 {
        get { read { UInt16(defaults.integer(forKey: Key.port)) } }
        set { write { defaults.set(Int(newValue), forKey: Key.port) } }
    }

    /// Four-digit code a device has to present to receive the stream over
    /// Wi-Fi. Created on first use and kept until regenerated.
    var pairingCode: String {
        if let code = read({ defaults.string(forKey: Key.pairingCode) }), code.count == 4 {
            return code
        }
        return regeneratePairingCode()
    }

    /// Picks a new random code. Devices paired with the old one have to
    /// enter the new one.
    @discardableResult
    func regeneratePairingCode() -> String {
        let code = String(format: "%04d", Int.random(in: 0...9999))
        write { defaults.set(code, forKey: Key.pairingCode) }
        return code
    }

    // MARK: - Paired devices

    /// Device keys of paired iPads, by device ID. Stored in the app's
    /// defaults; anyone who can read this Mac's user files could impersonate
    /// a paired iPad, but they could also just look at the screen.
    func deviceKey(for deviceID: String) -> Data? {
        let all = read { defaults.dictionary(forKey: Key.pairedDevices) as? [String: String] } ?? [:]
        return all[deviceID].flatMap(PairingCrypto.data(fromHex:))
    }

    func storeDeviceKey(_ key: Data, for deviceID: String) {
        write {
            var all = defaults.dictionary(forKey: Key.pairedDevices) as? [String: String] ?? [:]
            all[deviceID] = key.map { String(format: "%02x", $0) }.joined()
            defaults.set(all, forKey: Key.pairedDevices)
        }
    }

    /// Unpairs every iPad; each has to pair again (over USB, or with the PIN).
    func forgetAllDevices() {
        write { defaults.removeObject(forKey: Key.pairedDevices) }
    }

    // MARK: - Helpers

    private func read<T>(_ body: () -> T) -> T {
        lock.lock(); defer { lock.unlock() }
        return body()
    }

    private func write(_ body: () -> Void) {
        lock.lock()
        body()
        lock.unlock()
        onChange?(self)
    }

    /// Applies command-line arguments. Arguments that were given overwrite
    /// the stored values, so they persist into later launches too.
    func applyCommandLine(_ options: Options) {
        lock.lock()
        if options.fpsWasSet { defaults.set(options.fps, forKey: Key.fps) }
        if options.scaleWasSet { defaults.set(options.scale, forKey: Key.scale) }
        if let codec = options.codec { defaults.set(codec.rawValue, forKey: Key.codec) }
        if options.androidMode { defaults.set(true, forKey: Key.androidMode) }
        if let usb = options.forceUSB { defaults.set(usb, forKey: connectionModeKey) }
        if let port = options.port { defaults.set(Int(port), forKey: Key.port) }
        lock.unlock()
    }
}
