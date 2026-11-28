import AppKit

@MainActor
final class RemoteClipboard {
    private let pasteboard = NSPasteboard.general
    private var timer: Timer?
    private var session: UInt?
    private var changeCount = 0
    private var send: ((Data) -> Void)?

    func connect(_ epoch: UInt?, send: @escaping (Data) -> Void) {
        guard epoch != session else { return }
        timer?.invalidate()
        timer = nil
        session = epoch
        self.send = nil
        guard epoch != nil else { return }
        self.send = send
        changeCount = pasteboard.changeCount
        let timer = Timer(timeInterval: 0.4, target: self, selector: #selector(poll), userInfo: nil, repeats: true)
        self.timer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    func receive(_ data: Data, epoch: UInt) {
        guard session == epoch, data.count <= RemoteControlRecord.maxClipboardBytes,
              let text = String(data: data, encoding: .utf8) else { return }
        if pasteboard.string(forType: .string) != text {
            pasteboard.clearContents()
            pasteboard.setString(text, forType: .string)
        }
        changeCount = pasteboard.changeCount
        // The Mac orders simultaneous edits. This confirmation converges the
        // iPad on the latest accepted edit without producing another proposal.
        send?(data)
    }

    @objc private func poll() {
        let count = pasteboard.changeCount
        guard count != changeCount else { return }
        changeCount = count
        guard let text = pasteboard.string(forType: .string),
              text.utf8.count <= RemoteControlRecord.maxClipboardBytes else { return }
        send?(Data(text.utf8))
    }
}
