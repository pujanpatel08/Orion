#if DEBUG
import AppKit

/// Debug builds only: lets scripts drive and inspect Orion without key presses or screen
/// access, so changes can be checked live. Post a distributed notification named
/// `DebugProbe.name` whose object is a command: `show`, `hide`, `ask <text>`, `stop`, `dump`.
/// After each command the state is written to `DebugProbe.stateURL` as JSON.
final class DebugProbe {
    static let name = Notification.Name("dev.pujanpatel08.orion.debug.command")
    static let stateURL = URL(fileURLWithPath: "/tmp/orion-debug/state.json")

    private let popup: PopupPresenter
    private let model: PopupModel
    private let chat: ChatController
    private let status: () -> String
    private var observer: NSObjectProtocol?

    init(popup: PopupPresenter, model: PopupModel, chat: ChatController, status: @escaping () -> String) {
        self.popup = popup
        self.model = model
        self.chat = chat
        self.status = status
        observer = DistributedNotificationCenter.default().addObserver(
            forName: Self.name, object: nil, queue: .main
        ) { [weak self] note in
            let command = note.object as? String ?? ""
            MainActor.assumeIsolated { self?.run(command) }
        }
    }

    private func run(_ command: String) {
        switch command {
        case "show": popup.show()
        case "hide": popup.hide()
        case "stop": Task { await chat.stop(); dump() }
        case let c where c.hasPrefix("ask "):
            model.input = String(c.dropFirst(4))
            Task { await chat.submit(); dump() }
        default: break
        }
        dump()
    }

    private func dump() {
        let f = popup.frame
        let state: [String: Any] = [
            "popupVisible": popup.isVisible,
            "popupFrame": [f.origin.x, f.origin.y, f.width, f.height],
            "chimeEnabled": ActivationSound.shared.isEnabled,
            "status": status(),
            "turns": model.turns.map { ["role": "\($0.role)", "text": $0.text, "state": "\($0.state)"] },
        ]
        try? FileManager.default.createDirectory(at: Self.stateURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let data = try? JSONSerialization.data(withJSONObject: state, options: [.prettyPrinted, .sortedKeys]) {
            try? data.write(to: Self.stateURL, options: .atomic)
        }
    }
}
#endif
