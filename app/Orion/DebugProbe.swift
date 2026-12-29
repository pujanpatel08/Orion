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
/// `hide`, `ask <text>`, `stop`, `dump`, and for imports `import <kind> <path>`,
/// `review show|save|close`, `review keep|drop <row>`, `review edit <row> <text>` (rows count
/// from 0), `settings show|close`, `chat show|close|new`, `chat open <index>`, `voice begin|end`, `wake on|off`, `wake feed [path]`, `confirm yes|no`, `voice say <text>`, `wake say <text>`, `actions pause|resume`, `act <tool> <json args>` (run one action through the executor without the model). After each, the state is written to `state.json`.
final class DebugProbe {
    static let name = Notification.Name("dev.pujanpatel08.orion.debug.command")

    private let dir: URL
    private let popup: PopupPresenter
    private let store: ChatStore
    private let chat: ChatController
    private let chatWindow: ChatWindow
    private let status: () -> String
    private var observer: NSObjectProtocol?
    private var importer: ImportController?
    private var review: ReviewModel?
    private var windows: MemoryWindows?
    private var brain: (any BrainRPC)?
    private var settings: SettingsWindow?
    private var voiceModels: VoiceModels?

    private var hands: Hands?
    func attachHands(_ h: Hands?) { hands = h }
    func attachSettings(_ s: SettingsWindow) { settings = s }
    private var voice: VoiceController?
    private var speaker: Speaker?
    private var latency: VoiceLatency?
    private var wake: WakeListener?
    private var mic: (any StreamingAudioInput)?
    func attachVoice(_ models: VoiceModels, controller: VoiceController, speaker: Speaker, latency: VoiceLatency? = nil,
                     wake: WakeListener? = nil, mic: (any StreamingAudioInput)? = nil) {
        self.wake = wake
        self.mic = mic
        self.latency = latency
        voiceModels = models
        voice = controller
        self.speaker = speaker
    }

    func attachMemory(importer: ImportController, review: ReviewModel, windows: MemoryWindows, brain: any BrainRPC) {
        self.importer = importer
        self.review = review
        self.windows = windows
        self.brain = brain
    }

    init?(popup: PopupPresenter, store: ChatStore, chat: ChatController, chatWindow: ChatWindow, status: @escaping () -> String,
          dir: URL = OrionPaths.current.dataDir.appending(path: "debug", directoryHint: .isDirectory)) {
        self.dir = dir
        self.popup = popup
        self.store = store
        self.chat = chat
        self.chatWindow = chatWindow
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
        case "chat show": chatWindow.show()
        case "chat close": chatWindow.close()
        case "chat new": Task { await chat.newConversation(); dump() }
        case let c where c.hasPrefix("chat open "):
            if let i = Int(c.dropFirst(10)), store.conversations.indices.contains(i) {
                let id = store.conversations[i].id
                Task { await chat.open(id); dump() }
            }
        case "stop": Task { await chat.stop(); dump() }
        case let c where c.hasPrefix("ask "):
            store.input = String(c.dropFirst(4))
            sayAt = Date()
            Task { await chat.submit(); dump() }
        case let c where c.hasPrefix("import "):
            let parts = c.split(separator: " ", maxSplits: 2).map(String.init)
            guard parts.count == 3, let kind = ImportKind(rawValue: parts[1]), let importer else { break }
            Task {
                do { _ = try await importer.start(file: URL(filePath: parts[2]), kind: kind) }
                catch { lastProbeError = "\(error)" }
                dump()
            }
        case "voice begin": Task { await voice?.begin(); dump() }
        case "voice end": Task { await voice?.end(); dump() }
        case "wake on", "wake off":
            let on = command == "wake on"
            UserDefaults.standard.set(on, forKey: WakeSetting.key)
            Task { await wake?.setEnabled(on); dump() }
        case let c where c.hasPrefix("wake feed"):
            let path = c.dropFirst(9).trimmingCharacters(in: .whitespaces)
            (mic as? FileMic)?.feed(path.isEmpty ? nil : URL(filePath: path))
        case "confirm yes": hands?.confirm.click(.yes)
        case "confirm no": hands?.confirm.click(.no)
        case let c where c.hasPrefix("voice say "):
            let text = String(c.dropFirst(10))
            sayAt = Date()
            Task { await voice?.submitTranscript(text, heldCard: hands?.confirm.pending?.callId); dump() }
        case let c where c.hasPrefix("wake say "):
            let text = String(c.dropFirst(9))
            Task { await voice?.handleWake(.command(text), endedAt: .now); dump() }
        case let c where c.hasPrefix("act "):
            // Runs one action through the executor without the model: act <tool> <json args>.
            let parts = c.dropFirst(4).split(separator: " ", maxSplits: 1).map(String.init)
            guard parts.count == 2, let data = parts[1].data(using: .utf8), let args = try? JSONDecoder().decode(JSONValue.self, from: data),
                  let executor = hands?.executor else { lastProbeError = "act <tool> <json>"; break }
            let req = ActionRequest(callId: UUID().uuidString, requestId: "probe", tool: parts[0], args: args, tier: .auto,
                                    reason: "named", summary: "Probe: \(parts[0])", tainted: false)
            store.attachRequest("probe")  // the executor only runs a confirmed action for the turn that is on screen
            Task { await executor.handle(req); dump() }
        case "actions pause": UserDefaults.standard.set(true, forKey: Hands.pausedKey)
        case "actions resume": UserDefaults.standard.set(false, forKey: Hands.pausedKey)
        case "settings show": settings?.show()
        case "settings close": settings?.close()
        case let c where c.hasPrefix("review "):
            runReview(String(c.dropFirst(7)))
        default: break
        }
        dump()
    }

    private var lastProbeError: String?
    /// When the last `voice say` or `ask` started, to time end-of-speech to a finished action.
    private var sayAt = Date.distantPast

    private func runReview(_ c: String) {
        guard let review, let windows, let brain else { return }
        let parts = c.split(separator: " ", maxSplits: 2).map(String.init)
        let row = parts.count > 1 ? Int(parts[1]).flatMap { review.rows.indices.contains($0) ? review.rows[$0].id : nil } : nil
        switch parts.first {
        case "show": windows.showReview()
        case "close": windows.closeReview()
        case "keep": if let row { review.setKeep(row, true) }
        case "drop": if let row { review.setKeep(row, false) }
        case "edit": if let row, parts.count == 3 { review.setText(row, parts[2]) }
        case "save":
            Task {
                do { _ = try await review.save(using: brain) } catch { lastProbeError = "\(error)" }
                dump()
            }
        default: break
        }
    }

    private func dump() {
        let f = popup.frame
        let state: [String: Any] = [
            "popupVisible": popup.isVisible,
            "popupKey": popup.isKey,
            "popupFrame": [f.origin.x, f.origin.y, f.width, f.height],
            "chimeEnabled": ActivationSound.shared.isEnabled,
            "inDock": NSApp.activationPolicy() == .regular,
            "status": status(),
            "turns": store.turns.map { ["role": "\($0.role)", "text": $0.text, "state": "\($0.state)"] },
            "importProgress": importer?.progress.map { "\($0.done)/\($0.total)" } ?? "",
            "importError": importer?.lastError ?? "",
            "reviewOpen": windows?.reviewIsOpen ?? false,
            "review": (review?.rows ?? []).map { ["category": $0.fact.category, "text": $0.text, "keep": $0.keep,
                                                  "warning": $0.fact.warning ?? ""] as [String: Any] },
            "lastAction": hands?.executor.lastAction.map { ["tool": $0.tool, "tier": $0.tier, "outcome": $0.outcome] } ?? [String: String](),
            "actionMs": hands?.executor.lastAction.flatMap { $0.at >= sayAt ? Int($0.at.timeIntervalSince(sayAt) * 1000) : nil } ?? -1,
            "auditCount": hands?.audit.count ?? 0,
            "auditOK": hands?.audit.verify() ?? false,
            "pendingConfirm": hands?.confirm.pending?.summary ?? "",
            "pendingConfirmOrigin": hands?.confirm.pendingOrigin?.rawValue ?? "",
            "confirmNotice": hands?.confirm.notice ?? "",
            "actionsPaused": UserDefaults.standard.bool(forKey: Hands.pausedKey),
            "fakeReminders": hands?.fakeEvents?.reminders.map(\.title) ?? [],
            "fakeEvents": hands?.fakeEvents?.events.map(\.info.title) ?? [],
            "mediaLog": hands?.fakeMedia?.log ?? [],
            "probeError": lastProbeError ?? "",
            "chatOpen": chatWindow.isOpen,
            "sessionId": store.sessionId ?? "",
            "conversations": store.conversations.map(\.title),
            "settingsOpen": settings?.isOpen ?? false,
            "loginItemAllowed": LoginItem.canRegister(bundleURL: Bundle.main.bundleURL),
            "loginItemEnabled": LoginItem.isEnabled,
            "voiceReadiness": voiceModels.map { "\($0.readiness)" } ?? "",
            "voiceState": voice.map { "\($0.state)" } ?? "",
            "voiceNote": voice?.note ?? "",
            "speaking": speaker?.isSpeaking ?? false,
            "wakeState": wake.map { "\($0.state)" } ?? "",
            "wakePauses": (wake?.pauses.map(\.rawValue) ?? []).sorted(),
            "wakeNote": wake?.note ?? "",
            "wakeCount": wake?.wakeCount ?? 0,
            "wakeDiscarded": wake?.discardedSegments ?? 0,
            "micStreaming": mic?.isStreaming ?? false,
            "lastLatency": latency?.last.map {
                ["kind": $0.kind.rawValue, "transcriptMs": $0.transcriptMs, "firstAudioMs": $0.firstAudioMs ?? -1] as [String: Any]
            } ?? [String: Any](),
        ]
        let url = dir.appending(path: "state.json")
        guard let data = try? JSONSerialization.data(withJSONObject: state, options: [.prettyPrinted, .sortedKeys]),
              (try? data.write(to: url, options: .atomic)) != nil else { return }
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }
}
#endif
