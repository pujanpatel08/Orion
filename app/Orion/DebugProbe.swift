#if DEBUG
import AppKit
import Darwin

/// Debug builds only: lets scripts drive and inspect Orion without key presses or screen
/// access, so changes can be checked live (scripts/orion-probe.swift).
///
/// The channel is the private folder `dir` (0700, owned by this user, not a symlink): a
/// script writes one command to `command` (a regular file, mode 0600) and then posts the
/// distributed notification `name` with no payload, which only says "look now". Orion
/// ignores the command unless the folder and file pass those checks, so a program that
/// can't write into this user's Application Support can't drive it. Commands: `show`,
/// `hide`, `ask <text>`, `stop`, `dump`. After each, the state is written to `state.json`.
final class DebugProbe {
    static let name = Notification.Name("dev.pujanpatel08.orion.debug.command")

    private let dir: URL
    private let popup: PopupPresenter
    private let model: PopupModel
    private let chat: ChatController
    private let status: () -> String
    private var observer: NSObjectProtocol?

    init?(popup: PopupPresenter, model: PopupModel, chat: ChatController, status: @escaping () -> String,
          dir: URL = OrionPaths.current.dataDir.appending(path: "debug", directoryHint: .isDirectory)) {
        self.dir = dir
        self.popup = popup
        self.model = model
        self.chat = chat
        self.status = status
        let fm = FileManager.default
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dir.path)
        guard Self.isPrivate(dir.path, directory: true) else { return nil }
        observer = DistributedNotificationCenter.default().addObserver(
            forName: Self.name, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.readCommand() }
        }
    }

    /// True when `path` is owned by this user, is not a symlink, has the expected type and
    /// gives no access to group or others.
    private static func isPrivate(_ path: String, directory: Bool) -> Bool {
        var st = stat()
        guard lstat(path, &st) == 0, st.st_uid == getuid(), st.st_mode & 0o077 == 0 else { return false }
        return (st.st_mode & S_IFMT) == (directory ? S_IFDIR : S_IFREG)
    }

    private func readCommand() {
        guard Self.isPrivate(dir.path, directory: true) else { return }
        let file = dir.appending(path: "command")
        guard Self.isPrivate(file.path, directory: false),
              let command = try? String(contentsOf: file, encoding: .utf8) else { return }
        try? FileManager.default.removeItem(at: file)
        run(command.trimmingCharacters(in: .whitespacesAndNewlines))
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
        let url = dir.appending(path: "state.json")
        guard let data = try? JSONSerialization.data(withJSONObject: state, options: [.prettyPrinted, .sortedKeys]),
              (try? data.write(to: url, options: .atomic)) != nil else { return }
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }
}
#endif
