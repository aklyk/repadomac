import SwiftUI

struct DisplaySizeHelp: View {
    let display: AppState.DisplayInfo?
    let onModeChanged: (CGDirectDisplayID) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var choices: [DisplaySizeMode] = []
    @State private var currentMode: DisplaySizeMode?
    @State private var applyingMode = false
    @State private var changeFailed = false

    private var betterDisplay: URL? {
        guard display?.isVirtual == true else { return nil }
        return BetterDisplayIntegration.executable
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Text and window size")
                .font(.headline)

            HStack(alignment: .top, spacing: 12) {
                if let larger = choices.first, let roomier = choices.last, choices.count >= 2 {
                    let scale = 1280 / CGFloat(roomier.width)
                    modeButton("Larger text", mode: larger, desktopWidth: CGFloat(larger.width) * scale)
                    if choices.count == 3 {
                        let balanced = choices[1]
                        modeButton("Balanced", mode: balanced, desktopWidth: CGFloat(balanced.width) * scale)
                    }
                    modeButton("More room", mode: roomier, desktopWidth: 1280)
                } else {
                    example("Larger text", desktopWidth: 960, mode: nil)
                    example("Balanced", desktopWidth: 1120, mode: nil)
                    example("More room", desktopWidth: 1280, mode: nil)
                }
            }

            if applyingMode {
                ProgressView("Applying display mode…")
                    .controlSize(.small)
            } else if changeFailed {
                Text("BetterDisplay could not apply this mode. Try choosing it from the BetterDisplay menu.")
                    .foregroundStyle(.secondary)
            } else if choices.count >= 2 {
                Text("Choose a preview to change the virtual screen.")
                    .foregroundStyle(.secondary)
            } else if betterDisplay != nil {
                Text("Open **Virtual Screen Mode** for this screen in BetterDisplay. A smaller mode makes text larger. A larger mode gives windows more room.")
                    .foregroundStyle(.secondary)
            } else {
                Text("Select your screen in Displays and choose how much room you want for windows.")
                    .foregroundStyle(.secondary)
            }

            Button(betterDisplay == nil ? "Open Display Settings" : "Open BetterDisplay Menu") {
                let destination = betterDisplay == nil
                    ? "x-apple.systempreferences:com.apple.Displays-Settings.extension"
                    : "BetterDisplay://set?appMenu=on"
                if let url = URL(string: destination) { NSWorkspace.shared.open(url) }
                dismiss()
            }
        }
        .frame(width: 486)
        .padding(16)
        .task(id: display?.id) {
            guard betterDisplay != nil, let id = display?.id, CGDisplayVendorNumber(id) == 0x0896 else {
                choices = []
                currentMode = nil
                return
            }
            currentMode = CGDisplayCopyDisplayMode(id).map(DisplaySizeMode.init)
            choices = DisplaySizeMode.choices(for: id)
        }
    }

    private func modeButton(_ title: LocalizedStringKey, mode: DisplaySizeMode, desktopWidth: CGFloat) -> some View {
        Button {
            apply(mode)
        } label: {
            example(title, desktopWidth: desktopWidth, mode: mode)
                .padding(6)
                .background(.secondary.opacity(0.08), in: .rect(cornerRadius: 10))
                .overlay {
                    RoundedRectangle(cornerRadius: 10)
                        .strokeBorder(currentMode == mode ? Color.accentColor : Color.secondary.opacity(0.22))
                }
        }
        .buttonStyle(.plain)
        .disabled(applyingMode)
        .accessibilityAddTraits(currentMode == mode ? .isSelected : [])
    }

    private func example(_ title: LocalizedStringKey, desktopWidth: CGFloat, mode: DisplaySizeMode?) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            DesktopSizeIllustration(desktopWidth: desktopWidth)
                .accessibilityHidden(true)
            Text(title)
                .font(.subheadline.weight(.semibold))
            if let mode {
                Text(mode.description)
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func apply(_ mode: DisplaySizeMode) {
        guard !applyingMode, currentMode != mode, let id = display?.id,
              let executable = betterDisplay else { return }
        applyingMode = true
        changeFailed = false
        Task {
            let success = await Task.detached {
                mode.apply(to: id, using: executable)
            }.value
            applyingMode = false
            changeFailed = !success
            if success {
                currentMode = mode
                onModeChanged(id)
            }
        }
    }
}

private struct DisplaySizeMode: Equatable, Sendable {
    let width: Int
    let height: Int
    let hiDPI: Bool
    let refreshRate: Double

    init(_ mode: CGDisplayMode) {
        width = mode.width
        height = mode.height
        hiDPI = mode.pixelWidth > mode.width
        refreshRate = mode.refreshRate
    }

    var description: String {
        "\(width) × \(height)" + (hiDPI ? " HiDPI" : "")
    }

    static func choices(for id: CGDirectDisplayID) -> [Self] {
        let options = [kCGDisplayShowDuplicateLowResolutionModes as String: true] as CFDictionary
        guard let current = CGDisplayCopyDisplayMode(id).map(Self.init),
              let allModes = CGDisplayCopyAllDisplayModes(id, options) as? [CGDisplayMode] else { return [] }
        let modes = allModes.filter { $0.isUsableForDesktopGUI() }.map(Self.init).filter {
            $0.width >= 640 && $0.hiDPI == current.hiDPI &&
                $0.refreshRate == current.refreshRate && $0.width * current.height == $0.height * current.width
        }
        let sorted = Dictionary(grouping: modes, by: \.width).values.compactMap(\.first).sorted { $0.width < $1.width }
        let middleCount = sorted.count >= 3 ? 1 : 0
        guard let larger = sorted.dropLast(1 + middleCount).min(by: { abs($0.width - 960) < abs($1.width - 960) }),
              let roomier = sorted.filter({ $0.width > larger.width }).dropFirst(middleCount).min(by: {
                  abs($0.width - 1280) < abs($1.width - 1280)
              })
        else { return [] }
        let midpoint = (larger.width + roomier.width) / 2
        let intermediate = sorted.filter { $0.width > larger.width && $0.width < roomier.width }
        let balanced = intermediate.first { $0.width == 1024 }
            ?? intermediate.min { abs($0.width - midpoint) < abs($1.width - midpoint) }
        if let balanced {
            return [larger, balanced, roomier]
        }
        return [larger, roomier]
    }

    func apply(to id: CGDirectDisplayID, using executable: URL) -> Bool {
        guard CGDisplayIsActive(id) != 0, CGDisplayVendorNumber(id) == 0x0896 else { return false }
        var arguments = ["set", "-displayID=\(id)", "-resolution=\(width)x\(height)", "-hiDPI=\(hiDPI ? "on" : "off")"]
        if refreshRate > 0 { arguments.append("-refreshRate=\(refreshRate)") }
        guard BetterDisplayIntegration.run(arguments, using: executable) != nil else { return false }
        for _ in 0..<12 {
            if CGDisplayCopyDisplayMode(id).map(Self.init) == self { return true }
            Thread.sleep(forTimeInterval: 0.05)
        }
        return false
    }
}

private struct DesktopSizeIllustration: View {
    let desktopWidth: CGFloat

    var body: some View {
        Canvas { context, size in
            // Both previews contain the same windows in desktop points.
            // Fitting fewer points into the thumbnail makes every item larger.
            let scale = size.width / desktopWidth
            context.scaleBy(x: scale, y: scale)
            drawWindow("Files", frame: CGRect(x: 696, y: 272, width: 490, height: 525), in: context)
            drawWindow("Notes", frame: CGRect(x: 78, y: 95, width: 592, height: 482), in: context)
        }
        .aspectRatio(4.0 / 3.0, contentMode: .fit)
        .background(.linearGradient(colors: [Color.indigo, Color.blue.opacity(0.65)],
                                    startPoint: .topTrailing, endPoint: .bottomLeading))
        .clipShape(.rect(cornerRadius: 8))
    }

    private func drawWindow(_ title: LocalizedStringKey, frame: CGRect, in context: GraphicsContext) {
        let surface = Path(roundedRect: frame, cornerRadius: 26)
        context.fill(surface.offsetBy(dx: 0, dy: 16), with: .color(.black.opacity(0.18)))
        context.fill(surface, with: .color(Color(white: 0.96)))
        context.stroke(surface, with: .color(.black.opacity(0.18)), lineWidth: 2)

        let label = Text(title).font(.system(size: 76, weight: .semibold)).foregroundColor(.black)
        context.draw(label, at: CGPoint(x: frame.minX + 48, y: frame.minY + 45), anchor: .topLeading)

        for (index, fraction) in [0.83, 0.70, 0.79, 0.54].enumerated() {
            let line = CGRect(x: frame.minX + 52, y: frame.minY + 169 + CGFloat(index) * 55,
                              width: (frame.width - 104) * fraction, height: 15)
            context.fill(Path(roundedRect: line, cornerRadius: 7), with: .color(Color(white: 0.43)))
        }
    }
}
