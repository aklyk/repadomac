import Foundation
import SwiftUI
import ScreenCaptureKit
import ApplicationServices

struct IPadBatteryStatus: Equatable {
    let percentage: Int
    let onExternalPower: Bool
}

/// Live state observed by the UI.
///
/// The capture and server layers write here and SwiftUI views read from it.
/// Every update is hopped onto the main thread because frames arrive on
/// background queues.
@MainActor
final class AppState: ObservableObject {

    enum Connection: String {
        case usb = "USB"
        case wifi = "Wi-Fi"
    }

    struct Tablet: Identifiable {
        let id: String
        let android: Bool
        let connection: Connection

        var typeName: String { android ? "Android" : "iPad" }
        var label: String { "\(typeName) \(id.suffix(4).uppercased()) · \(connection.rawValue)" }
    }

    // Status
    @Published var isRunning = false
    @Published var clientCount = 0
    @Published var tablets: [Tablet] = []
    @Published var selectedTabletID: String?
    @Published var connection: Connection = .wifi
    @Published var iPadBattery: IPadBatteryStatus?
    @Published private(set) var accessibilityAllowed = AXIsProcessTrusted()
    /// Why something is wrong, if anything; empty when all is well.
    @Published var statusText = ""
    @Published var waitingForTabletDisplay = false

    /// Code a device enters to receive the stream over Wi-Fi.
    @Published var pairingCode = Settings.shared.pairingCode

    // Live measurements
    @Published var currentFPS: Double = 0
    @Published var currentQuality: Double = 0
    @Published var megabitsPerSecond: Double = 0
    @Published var frameSize: CGSize = .zero
    @Published var decodeMS: Double = 0
    @Published var h264Paired = Settings.shared.hasH264Pairing

    /// Frame rate over the last 60 seconds; drives the chart in the UI.
    @Published var fpsHistory: [Double] = []

    // Settings (changed from the UI)
    @Published var targetFPS: Int {
        didSet { Settings.shared.fps = targetFPS; onSettingsChanged?() }
    }
    @Published var useUSB: Bool

    func chooseConnection(_ usb: Bool) {
        guard useUSB != usb else { return }
        useUSB = usb
        onConnectionModeChanged?()
    }
    @Published var codec: ScreenCodec {
        didSet {
            guard oldValue != codec else { return }
            Settings.shared.codec = codec
            refreshConnectionPreference()
            onCodecChanged?()
        }
    }
    var androidMode: Bool { tablets.first { $0.id == selectedTabletID }?.android ?? Settings.shared.androidMode }
    var tabletName: String { androidMode ? "Android" : "iPad" }
    @Published var h264Bitrates = Settings.shared.h264Bitrates(for: nil, android: Settings.shared.androidMode)
    @Published var wifiFPS: Int {
        didSet { Settings.shared.wifiFPS = wifiFPS; onSettingsChanged?() }
    }
    @Published var touchEnabled: Bool {
        didSet { Settings.shared.touchEnabled = touchEnabled; onTouchChanged?() }
    }
    @Published var clipboardSyncEnabled: Bool {
        didSet { Settings.shared.clipboardSyncEnabled = clipboardSyncEnabled; onClipboardSyncChanged?() }
    }
    @Published var systemAudioEnabled = Settings.shared.systemAudioEnabled
    @Published var showIPadBatteryPercentage = Settings.shared.showIPadBatteryPercentage {
        didSet { Settings.shared.showIPadBatteryPercentage = showIPadBatteryPercentage }
    }
    @Published var autoQuality: Bool {
        didSet { Settings.shared.autoQuality = autoQuality; onSettingsChanged?() }
    }
    @Published var manualQuality: Double {
        didSet { Settings.shared.quality = manualQuality; onSettingsChanged?() }
    }
    @Published var scale: Double {
        didSet { Settings.shared.scale = scale; onScaleChanged?() }
    }

    // Display selection
    @Published var availableDisplays: [DisplayInfo] = []
    @Published var selectedDisplayID: UInt32 = 0
    @Published var creatingVirtualDisplay = false
    @Published var virtualDisplayCreationFailed = false
    @Published var removingVirtualDisplay = false
    @Published var virtualDisplayRemovalWarning: String?

    func chooseDisplay(_ id: UInt32) {
        guard selectedDisplayID != id || waitingForTabletDisplay else { return }
        if !isRunning || codec != .h264 {
            selectedDisplayID = id
            Settings.shared.displayID = id
        }
        onDisplayChanged?(id)
    }

    func refreshAccessibilityPermission() {
        let allowed = AXIsProcessTrusted()
        if accessibilityAllowed != allowed { accessibilityAllowed = allowed }
    }

    struct DisplayInfo: Identifiable, Hashable {
        let id: UInt32
        let name: String
        let width: Int
        let height: Int
        let isVirtual: Bool

        var label: String { "\(name) — \(width)×\(height)" }
    }

    // Actions; wired up by AppDelegate.
    var onSettingsChanged: (() -> Void)?
    var onScaleChanged: (() -> Void)?
    var onDisplayChanged: ((UInt32) -> Void)?
    var onDisplayModeChanged: ((UInt32) -> Void)?
    var onAddVirtualDisplay: (() -> Void)?
    var onRemoveVirtualDisplay: ((UInt32, H264DisplayPreference) -> Void)?
    var onConnectionModeChanged: (() -> Void)?
    var onStartStop: ((Bool) -> Void)?
    var onRegenerateCode: (() -> Void)?
    var onCodecChanged: (() -> Void)?
    var onTabletChanged: ((String) -> Void)?
    var onBitrateChanged: ((Connection, Int) -> Void)?
    var onTouchChanged: (() -> Void)?
    var onSystemAudioChanged: ((Bool) -> Void)?
    var onClipboardSyncChanged: (() -> Void)?
    var onForgetWiFi: (() -> Void)?

    private func refreshConnectionPreference() {
        let preference = Settings.shared.useUSB
        if useUSB != preference { useUSB = preference }
    }

    init() {
        let s = Settings.shared
        targetFPS = s.fps
        useUSB = s.useUSB
        codec = s.codec
        wifiFPS = s.wifiFPS
        touchEnabled = s.touchEnabled
        clipboardSyncEnabled = s.clipboardSyncEnabled
        autoQuality = s.autoQuality
        manualQuality = s.quality
        scale = s.scale
        selectedDisplayID = s.displayID

        // Show a meaningful value before capture starts; otherwise the
        // panel reads "0% quality" and looks broken.
        currentQuality = s.quality
    }

    /// Records a measurement sample; the chart shows the last 60.
    func recordSample(fps: Double, quality: Double, mbps: Double) {
        currentFPS = fps
        currentQuality = quality
        megabitsPerSecond = mbps

        fpsHistory.append(fps)
        if fpsHistory.count > 60 { fpsHistory.removeFirst() }
    }
}
