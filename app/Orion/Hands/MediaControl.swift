import Foundation

/// media: play, pause, next, previous, now_playing for Spotify or Music. The target is the player
/// that is playing, else one that is running, else Spotify. Asking never launches a player.
final class MediaControl: ActionRunner {
    let tools: Set<String> = ["media"]
    private let scripter: any MediaScripting

    init(scripter: any MediaScripting) { self.scripter = scripter }

    func run(_ req: ActionRequest) async throws -> RunOutcome {
        guard let raw = req.args["action"]?.string else { throw ActionFailure(message: "failed") }
        let verb: MediaVerb
        switch raw {
        case "play": verb = .play
        case "pause": verb = .pause
        case "next": verb = .next
        case "previous": verb = .previous
        case "now_playing": verb = .nowPlaying
        default: throw ActionFailure(message: "failed")
        }
        let running = scripter.runningApps()
        if verb == .nowPlaying && running.isEmpty {
            return RunOutcome(result: .object(["now_playing": .string("nothing is playing")]), undo: nil)
        }
        do {
            let target = await pickTarget(running)
            let out = try await scripter.run(verb, target: target)
            if verb == .nowPlaying {
                let line = Self.describe(out)
                return RunOutcome(result: .object(["app": .string(target.displayName), "now_playing": .string(line)]), undo: nil)
            }
            return RunOutcome(result: .object(["done": .string(raw), "app": .string(target.displayName)]), undo: nil)
        } catch let e as MediaScriptError {
            throw Self.failure(e)
        }
    }

    private func pickTarget(_ running: Set<MediaApp>) async -> MediaApp {
        for app in MediaApp.allCases where running.contains(app) {
            if let state = try? await scripter.run(.nowPlaying, target: app), state.hasPrefix("playing") { return app }
        }
        if running.contains(.spotify) { return .spotify }
        if running.contains(.music) { return .music }
        return .spotify
    }

    private static func describe(_ raw: String?) -> String {
        guard let raw, let bar = raw.firstIndex(of: "|") else { return "nothing is playing" }
        let state = raw[..<bar]
        let track = String(raw[raw.index(after: bar)...])
        return state == "playing" ? track : "paused: \(track)"
    }

    static func failure(_ e: MediaScriptError) -> ActionFailure {
        switch e {
        case .notAuthorised(let app):
            ActionFailure(message: "Orion isn't allowed to control \(app.displayName). Allow it in Privacy & Security → Automation.")
        case .unavailable(let app): ActionFailure(message: "\(app.displayName) isn't available")
        case .timedOut: ActionFailure(message: "the player didn't answer")
        case .failed: ActionFailure(message: "failed")
        }
    }
}
