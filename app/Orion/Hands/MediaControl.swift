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
            return RunOutcome(result: .object([:]), undo: nil)
        }
        do {
            let target = await pickTarget(running)
            let out = try await scripter.run(verb, target: target)
            if verb == .nowPlaying { return RunOutcome(result: Self.nowPlaying(out, app: target), undo: nil) }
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

    /// "<state>\n<title>\n<artist>" as {app, state, track, artist}: the brain's "what's playing"
    /// reply reads `track` and `artist`. Nothing playing is an empty result, which taints nothing.
    private static func nowPlaying(_ raw: String?, app: MediaApp) -> JSONValue {
        let parts = (raw ?? "").components(separatedBy: "\n")
        guard parts.count >= 3, let state = parts.first, state != "stopped", let artist = parts.last else { return .object([:]) }
        let track = parts.dropFirst().dropLast().joined(separator: "\n")
        return .object(["app": .string(app.displayName), "state": .string(state), "track": .string(track), "artist": .string(artist)])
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
