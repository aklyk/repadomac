import SwiftUI

// MARK: - Menu bar panel

/// Compact panel shown when the menu bar icon is clicked.
struct MenuBarPanel: View {
    @ObservedObject var state: AppState
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        VStack(spacing: 0) {
            batteryControl
            Divider()
            header
            Divider()
            AlertBanner(state: state)
            controls
            Divider()
            stats
            Divider()
            footer
        }
        .frame(width: 320)
        .onAppear { state.refreshAccessibilityPermission() }
    }

    private var batteryControl: some View {
        Toggle(isOn: $state.showIPadBatteryPercentage) {
            HStack {
                Text("Show \(state.tabletName) Battery Percentage")
                Spacer()
                if let percentage = state.iPadBattery?.percentage {
                    Text("\(percentage)%")
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
            }
        }
        .toggleStyle(.switch)
        .controlSize(.small)
        .font(.system(size: 12))
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    private var header: some View {
        HStack {
            Text("RePadoMac")
                .font(.system(size: 13, weight: .semibold))
            Spacer()
            StatusBadge(state: state)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    private var controls: some View {
        VStack(spacing: 12) {
            LinkSetupView(state: state, compact: true)
            ConnectionPicker(state: state)
            CodecPicker(state: state)
            DisplayPicker(state: state)
            if state.codec == .h264 {
                FrameRatePicker(state.androidMode ? "FPS limit" : "USB FPS limit", limit: $state.targetFPS)
                if !state.androidMode { FrameRatePicker("Wi-Fi FPS limit", limit: $state.wifiFPS) }
                DisclosureGroup("H.264 bitrate") { H264BitrateControls(state: state) }
                    .font(.system(size: 11))
                TouchControl(state: state)
            } else {
                FPSSlider(state: state)
                QualityControl(state: state)
            }
            ScaleSlider(state: state)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
    }

    private var stats: some View {
        VStack(spacing: 8) {
            HStack(spacing: 14) {
                StatItem(value: String(format: "%.0f", state.currentFPS), unit: "fps")
                if state.codec == .h264 {
                    StatItem(value: String(format: "%.1f", state.decodeMS), unit: "ms decode")
                } else {
                    StatItem(value: String(format: "%.0f", state.currentQuality * 100), unit: "% quality")
                }
                StatItem(value: String(format: "%.1f", state.megabitsPerSecond), unit: "Mbps")
            }
            Sparkline(values: state.fpsHistory, maximum: Double(max(state.targetFPS, 1)))
                .frame(height: 28)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
    }

    private var footer: some View {
        HStack {
            Button(state.isRunning ? "Stop" : "Start") {
                state.onStartStop?(!state.isRunning)
            }
            .keyboardShortcut(.defaultAction)

            Spacer()

            Button {
                openWindow(id: "main")
                NSApp.activate(ignoringOtherApps: true)
            } label: {
                Image(systemName: "macwindow")
            }
            .help("Open window")

            Button {
                NSApp.terminate(nil)
            } label: {
                Image(systemName: "power")
            }
            .help("Quit")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }
}

// MARK: - Main window

struct MainWindow: View {
    @ObservedObject var state: AppState

    var body: some View {
        HSplitView {
            preview
                .frame(minWidth: 380)
            sidebar
                .frame(width: 300)
        }
        .frame(minWidth: 720, minHeight: 460)
    }

    private var preview: some View {
        VStack(spacing: 14) {
            AlertBanner(state: state)
            HStack {
                StatusBadge(state: state)
                Spacer()
                Text(state.frameSize == .zero ? "—"
                     : "\(Int(state.frameSize.width))×\(Int(state.frameSize.height))")
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(.secondary)
            }

            // Live frame rate chart. The picture itself isn't shown here:
            // drawing a second copy would add load to the stream capturing
            // the mirrored display.
            Sparkline(values: state.fpsHistory, maximum: Double(max(state.targetFPS, 1)))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(.quaternary.opacity(0.3), in: RoundedRectangle(cornerRadius: 8))

            HStack(spacing: 20) {
                StatItem(value: String(format: "%.0f", state.currentFPS), unit: "fps")
                if state.codec == .h264 {
                    StatItem(value: String(format: "%.1f", state.decodeMS), unit: "ms decode")
                } else {
                    StatItem(value: String(format: "%.0f", state.currentQuality * 100), unit: "% quality")
                }
                StatItem(value: String(format: "%.1f", state.megabitsPerSecond), unit: "Mbps")
                StatItem(value: "\(state.clientCount)", unit: "devices")
            }
        }
        .padding(18)
    }

    private var sidebar: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                Text("Settings")
                    .font(.system(size: 13, weight: .semibold))

                LinkSetupView(state: state, compact: false)

                Divider()

                ConnectionPicker(state: state)
                CodecPicker(state: state)
                DisplayPicker(state: state)

                Divider()

                if state.codec == .h264 {
                    FrameRatePicker(state.androidMode ? "FPS limit" : "USB FPS limit", limit: $state.targetFPS)
                    if !state.androidMode { FrameRatePicker("Wi-Fi FPS limit", limit: $state.wifiFPS) }
                    H264BitrateControls(state: state)
                    TouchControl(state: state)
                } else {
                    FPSSlider(state: state)
                    QualityControl(state: state)
                }
                ScaleSlider(state: state)

                Divider()

                Button(state.isRunning ? "Stop" : "Start") {
                    state.onStartStop?(!state.isRunning)
                }
                .controlSize(.large)
                .frame(maxWidth: .infinity)
            }
            .padding(18)
        }
    }
}

// MARK: - Shared components

/// Shows problems that need attention above the streaming controls.
struct AlertBanner: View {
    @ObservedObject var state: AppState

    var body: some View {
        if !state.statusText.isEmpty {
            warning {
                Text(state.statusText)
                    .font(.system(size: 12, weight: .medium))
                    .fixedSize(horizontal: false, vertical: true)
                if !state.isRunning {
                    Button("Try again") { state.onStartStop?(true) }
                        .controlSize(.small)
                }
            }
        }
        if state.codec == .h264 && state.touchEnabled && !state.accessibilityAllowed {
            warning {
                Text("macOS is blocking touch input from \(state.tabletName)")
                    .font(.system(size: 12, weight: .semibold))
                    .fixedSize(horizontal: false, vertical: true)
                Text("If RePadoMac is already listed in Accessibility, select it and click **−** to remove the old entry. Then click **+**, add RePadoMac from Applications, and turn access on.")
                    .font(.system(size: 11))
                    .fixedSize(horizontal: false, vertical: true)
                Button("Open Accessibility Settings…") {
                    if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
                        NSWorkspace.shared.open(url)
                    }
                }
                .controlSize(.small)
            }
        }
    }

    private func warning<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 16))
                .foregroundStyle(.orange)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 6, content: content)
            Spacer(minLength: 0)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.orange.opacity(0.15), in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.orange.opacity(0.5)))
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
    }
}

struct StatusBadge: View {
    @ObservedObject var state: AppState

    var body: some View {
        HStack(spacing: 6) {
            Circle()
                .fill(color)
                .frame(width: 7, height: 7)
            Text(text)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
        }
    }

    private var color: Color {
        if !state.isRunning { return .secondary }
        return state.clientCount > 0 ? .green : .orange
    }

    private var text: String {
        // If something is wrong, saying what is more useful than
        // "Stopped": this is where the user learns why it isn't running.
        if !state.statusText.isEmpty && !state.isRunning { return state.statusText }
        if !state.isRunning { return "Stopped" }
        if state.waitingForTabletDisplay { return "Waiting for display…" }
        if state.clientCount == 0 { return state.codec == .h264 ? "Waiting for a tablet" : "Waiting for iPad" }
        // USB selected but running over Wi-Fi: say so, rather than showing
        // a label that contradicts the picker.
        if state.useUSB && state.connection == .wifi { return "Wi-Fi · no USB cable" }
        return "\(state.connection.rawValue) · connected"
    }
}

struct LinkSetupView: View {
    @ObservedObject var state: AppState
    let compact: Bool
    @State private var confirming = false

    var body: some View {
        if state.codec == .jpeg {
            PairingCodeView(state: state, compact: compact)
        } else {
            VStack(alignment: .leading, spacing: 6) {
                if state.tablets.count > 1 {
                    Picker("Tablet", selection: Binding(get: { state.selectedTabletID },
                                                        set: { id in
                                                            if let id { state.onTabletChanged?(id) }
                                                        })) {
                        ForEach(state.tablets) { tablet in Text(tablet.label).tag(Optional(tablet.id)) }
                    }
                    .controlSize(.small)
                }
                if state.h264Paired {
                    HStack {
                        Label("Wi-Fi paired", systemImage: "lock")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button("Forget") { confirming = true }
                            .controlSize(.small)
                    }
                } else {
                    Text("Connect a tablet by USB to pair it for Wi-Fi.")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
            }
            .alert(state.selectedTabletID == nil ? "Forget all paired tablets?" : "Forget this tablet?",
                   isPresented: $confirming) {
                Button("Forget", role: .destructive) { state.onForgetWiFi?() }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Reconnect over USB to pair again.")
            }
        }
    }
}

struct CodecPicker: View {
    @ObservedObject var state: AppState
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Video format").font(.system(size: 11)).foregroundStyle(.secondary)
            Picker("Video format", selection: $state.codec) {
                Text("H.264").tag(ScreenCodec.h264)
                Text("JPEG / Safari").tag(ScreenCodec.jpeg)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
        }
    }
}

struct TouchControl: View {
    @ObservedObject var state: AppState
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Toggle("Control Mac from tablets", isOn: $state.touchEnabled)
                .font(.system(size: 11))
            Toggle("Sync text clipboard", isOn: $state.clipboardSyncEnabled)
                .font(.system(size: 11))
            if state.codec == .h264 {
                Toggle("Stream system audio", isOn: Binding(
                    get: { state.systemAudioEnabled },
                    set: {
                        state.systemAudioEnabled = $0
                        state.onSystemAudioChanged?($0)
                    }))
                    .font(.system(size: 11))
            }
        }
    }
}

/// The pairing code a device enters to get the stream over Wi-Fi.
struct PairingCodeView: View {
    @ObservedObject var state: AppState
    let compact: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Pairing code")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)

            HStack {
                Text(state.pairingCode)
                    .font(.system(size: compact ? 20 : 30, weight: .semibold, design: .monospaced))
                    .kerning(compact ? 4 : 8)
                    .textSelection(.enabled)
                Spacer()
                Button("New code") { state.onRegenerateCode?() }
                    .controlSize(.small)
                    .help("Pick a new code and forget every paired iPad")
            }

            if !compact {
                Text("Needed once, to pair an iPad over Wi-Fi. Connecting the cable pairs it without a code.")
                    .font(.system(size: 10))
                    .foregroundStyle(.tertiary)
            }
        }
    }
}

struct ConnectionPicker: View {
    @ObservedObject var state: AppState

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Connection")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)

            Picker("", selection: Binding(get: { state.useUSB }, set: state.chooseConnection)) {
                Text("USB first").tag(true)
                Text("Wi-Fi").tag(false)
            }
            .pickerStyle(.segmented)
            .labelsHidden()

            Text(state.useUSB
                 ? "Uses USB when attached and Wi-Fi otherwise. Updates the tablet."
                 : "Wi-Fi only. Updates the tablet.")
                .font(.system(size: 10))
                .foregroundStyle(.tertiary)
        }
    }
}

struct DisplayPicker: View {
    @ObservedObject var state: AppState
    @State private var showsTextSizeHelp = false
    @State private var removal: RemovalRequest?

    private struct RemovalRequest {
        let display: AppState.DisplayInfo
        let identity: H264DisplayPreference
    }

    private var removableDisplays: [AppState.DisplayInfo] {
        guard BetterDisplayIntegration.executable != nil else { return [] }
        return state.availableDisplays.filter { $0.isVirtual && BetterDisplayIntegration.canManageVirtualDisplay($0.id) }
    }

    private var selectedDisplay: AppState.DisplayInfo? {
        state.availableDisplays.first { $0.id == state.selectedDisplayID }
    }

    private var setupGuide: URL {
        Bundle.main.url(forResource: "Extend-your-desktop", withExtension: "pdf")
            ?? URL(fileURLWithPath: "assets/repadomac/Extend-your-desktop.pdf")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Display source")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)

            Picker("Display source", selection: Binding(get: { state.selectedDisplayID }, set: { state.chooseDisplay($0) })) {
                ForEach(state.availableDisplays) { display in
                    Text(display.label).tag(display.id)
                }
            }
            .labelsHidden()
            .disabled(state.codec == .h264 && state.isRunning && state.tablets.isEmpty)

            Button("Text and window size…") { showsTextSizeHelp = true }
                .buttonStyle(.plain)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .disabled(state.removingVirtualDisplay)
                .popover(isPresented: $showsTextSizeHelp) {
                    DisplaySizeHelp(display: selectedDisplay, onModeChanged: { state.onDisplayModeChanged?($0) })
                }

            if state.creatingVirtualDisplay {
                ProgressView("Creating virtual display…")
                    .controlSize(.small)
            } else if state.removingVirtualDisplay {
                ProgressView("Removing virtual display…")
                    .controlSize(.small)
            } else {
                HStack(spacing: 8) {
                    Button("Add a virtual display…") {
                        if BetterDisplayIntegration.executable == nil {
                            NSWorkspace.shared.open(setupGuide)
                        } else {
                            state.onAddVirtualDisplay?()
                        }
                    }
                    .controlSize(.small)

                    let displays = removableDisplays
                    if !displays.isEmpty {
                        Picker("Remove a virtual display", selection: Binding(
                            get: { CGDirectDisplayID(0) },
                            set: { id in
                                guard let display = displays.first(where: { $0.id == id }) else { return }
                                removal = RemovalRequest(display: display, identity: H264DisplayPreference(id: id))
                            }
                        )) {
                            Text("Remove…").tag(CGDirectDisplayID(0))
                            ForEach(displays) { display in
                                Text(display.label).tag(display.id)
                            }
                        }
                        .labelsHidden()
                        .controlSize(.small)
                        .frame(width: 92)
                    }
                }
            }

            if state.virtualDisplayCreationFailed {
                Text("BetterDisplay could not create a connected screen.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Link("Open setup guide", destination: setupGuide)
                    .font(.caption)
            } else if let warning = state.virtualDisplayRemovalWarning {
                Text(warning)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .alert("Remove virtual display?", isPresented: Binding(
            get: { removal != nil },
            set: { if !$0 { removal = nil } }
        ), presenting: removal) { request in
            Button("Remove Display", role: .destructive) {
                state.onRemoveVirtualDisplay?(request.display.id, request.identity)
            }
            Button("Cancel", role: .cancel) {}
        } message: { request in
            Text("Remove “\(request.display.name)” from BetterDisplay? Tablets using this display will return to the main Mac screen.")
        }
    }
}

struct FPSSlider: View {
    @ObservedObject var state: AppState

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text("Frame rate")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                Spacer()
                Text("\(state.targetFPS) fps")
                    .font(.system(size: 11, design: .monospaced))
            }
            Slider(
                value: Binding(
                    get: { Double(state.targetFPS) },
                    set: { state.targetFPS = Int($0) }),
                in: 5...60, step: 5)
        }
    }
}

struct FrameRatePicker: View {
    private static let presets = [15, 24, 30, 45, 60]
    let title: LocalizedStringKey
    @Binding var limit: Int

    init(_ title: LocalizedStringKey, limit: Binding<Int>) {
        self.title = title
        self._limit = limit
    }

    private var options: [Int] {
        // Show custom values saved by the previous slider or set on the command line.
        Self.presets.contains(limit) ? Self.presets : (Self.presets + [limit]).sorted()
    }

    var body: some View {
        HStack {
            Text(title)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
            Spacer()
            Picker(title, selection: $limit) {
                ForEach(options, id: \.self) { rate in
                    Text("\(rate) fps").tag(rate)
                }
            }
            .labelsHidden()
            .fixedSize()
            .help("Maximum H.264 frame rate for this connection")
        }
    }
}

struct H264BitrateControls: View {
    @ObservedObject var state: AppState

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if state.androidMode {
                LabeledContent("USB bitrate", value: "30 Mbps")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                bitrate("Wi-Fi bitrate", link: .wifi, presets: Settings.androidWiFiBitratePresets)
            } else {
                bitrate("USB bitrate", link: .usb, presets: Settings.usbBitratePresets)
                bitrate("Wi-Fi bitrate", link: .wifi, presets: Settings.wifiBitratePresets)
            }
        }
    }

    private func bitrate(_ title: LocalizedStringKey, link: AppState.Connection, presets: [Int]) -> some View {
        HStack {
            Text(title).font(.system(size: 11)).foregroundStyle(.secondary)
            Spacer()
            Picker(title, selection: Binding(get: { state.h264Bitrates[link] },
                                             set: { state.onBitrateChanged?(link, $0) })) {
                ForEach(presets, id: \.self) { rate in
                    let value = Double(rate) / 1_000
                    let formatted = value.formatted(.number.precision(.fractionLength(0...1)))
                    Text("\(formatted) Mbps").tag(rate)
                }
            }
            .labelsHidden()
            .fixedSize()
            .help("Target average H.264 video bitrate for this connection")
        }
    }
}

struct QualityControl: View {
    @ObservedObject var state: AppState

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text("Quality")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                Spacer()
                Toggle("Automatic", isOn: $state.autoQuality)
                    .toggleStyle(.checkbox)
                    .font(.system(size: 10))
            }

            HStack(spacing: 8) {
                Slider(value: $state.manualQuality, in: 0.15...0.95)
                    .disabled(state.autoQuality)
                Text("\(Int((state.autoQuality ? state.currentQuality : state.manualQuality) * 100))%")
                    .font(.system(size: 11, design: .monospaced))
                    .frame(width: 34, alignment: .trailing)
                    .foregroundStyle(state.autoQuality ? .secondary : .primary)
            }
        }
    }
}

struct ScaleSlider: View {
    @ObservedObject var state: AppState

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text("Resolution scale")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                Spacer()
                Text(String(format: "%.0f%%", state.scale * 100))
                    .font(.system(size: 11, design: .monospaced))
            }
            Slider(value: $state.scale, in: 0.25...1.0, step: 0.05)
            Text("Lowering it reduces the decoding work on \(state.androidMode ? "Android" : "the iPad").")
                .font(.system(size: 10))
                .foregroundStyle(.tertiary)
        }
    }
}

struct StatItem: View {
    let value: String
    let unit: String

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(value)
                .font(.system(size: 17, weight: .medium, design: .rounded))
                .monospacedDigit()
            Text(unit)
                .font(.system(size: 9))
                .foregroundStyle(.secondary)
        }
    }
}

/// Small chart of the last 60 frame rate samples.
struct Sparkline: View {
    let values: [Double]
    let maximum: Double

    var body: some View {
        GeometryReader { geo in
            if values.count > 1 {
                let scale = max(maximum, values.max() ?? 1)
                Path { path in
                    for (index, value) in values.enumerated() {
                        let x = geo.size.width * Double(index) / Double(values.count - 1)
                        let y = geo.size.height * (1 - min(value / scale, 1))
                        if index == 0 {
                            path.move(to: CGPoint(x: x, y: y))
                        } else {
                            path.addLine(to: CGPoint(x: x, y: y))
                        }
                    }
                }
                .stroke(.tint, style: StrokeStyle(lineWidth: 1.5, lineJoin: .round))
            }
        }
    }
}
