import Foundation
import AppKit

nonisolated enum MediaApp: String, CaseIterable, Sendable {
    case spotify, music
    var displayName: String { self == .spotify ? "Spotify" : "Music" }
    var bundleID: String { self == .spotify ? "com.spotify.client" : "com.apple.Music" }
}

nonisolated enum MediaVerb: String, CaseIterable, Sendable {
    case play, pause, next, previous, nowPlaying
}

nonisolated enum MediaScriptError: Error, Equatable, Sendable {
    case notAuthorised(MediaApp)
    case unavailable(MediaApp)
    case timedOut
    case failed
}

/// Runs one fixed media script. `nowPlaying` answers "<state>\n<title>\n<artist>" or "stopped".
protocol MediaScripting: AnyObject {
    /// Which of the two players are running right now. Never launches one.
    func runningApps() -> Set<MediaApp>
    func run(_ verb: MediaVerb, target: MediaApp) async throws -> String?
}

/// The ten fixed AppleScript sources (five verbs for each of two apps). Model text is never put
/// into a script: `media` only chooses a verb and a target.
nonisolated final class MediaScripter: MediaScripting, @unchecked Sendable {
    static let spotifyPlay = "tell application \"Spotify\" to play"
    static let spotifyPause = "tell application \"Spotify\" to pause"
    static let spotifyNext = "tell application \"Spotify\" to next track"
    static let spotifyPrevious = "tell application \"Spotify\" to previous track"
    static let spotifyNowPlaying = """
        tell application "Spotify"
            set s to (player state as text)
            if s is "stopped" then return "stopped"
            return s & linefeed & (name of current track) & linefeed & (artist of current track)
        end tell
        """
    static let musicPlay = "tell application \"Music\" to play"
    static let musicPause = "tell application \"Music\" to pause"
    static let musicNext = "tell application \"Music\" to next track"
    static let musicPrevious = "tell application \"Music\" to previous track"
    static let musicNowPlaying = """
        tell application "Music"
            set s to (player state as text)
            if s is "stopped" then return "stopped"
            return s & linefeed & (name of current track) & linefeed & (artist of current track)
        end tell
        """

    static let sources: [String] = [spotifyPlay, spotifyPause, spotifyNext, spotifyPrevious, spotifyNowPlaying,
                                    musicPlay, musicPause, musicNext, musicPrevious, musicNowPlaying]

    static func source(_ verb: MediaVerb, _ app: MediaApp) -> String {
        switch (app, verb) {
        case (.spotify, .play): spotifyPlay
        case (.spotify, .pause): spotifyPause
        case (.spotify, .next): spotifyNext
        case (.spotify, .previous): spotifyPrevious
        case (.spotify, .nowPlaying): spotifyNowPlaying
        case (.music, .play): musicPlay
        case (.music, .pause): musicPause
        case (.music, .next): musicNext
        case (.music, .previous): musicPrevious
        case (.music, .nowPlaying): musicNowPlaying
        }
    }

    /// AppleScript error numbers: -1743 not authorised for Automation, -600 / -10814 app not available.
    static func map(errorNumber n: Int, app: MediaApp) -> MediaScriptError {
        switch n {
        case -1743: .notAuthorised(app)
        case -600, -10814, -1728: .unavailable(app)
        default: .failed
        }
    }

    // Scripts are compiled once and only touched on this one serial queue.
    private let queue = DispatchQueue(label: "dev.pujanpatel08.orion.media-script")
    private var compiled: [String: NSAppleScript] = [:]

    func runningApps() -> Set<MediaApp> {
        let running = Set(NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier))
        return Set(MediaApp.allCases.filter { running.contains($0.bundleID) })
    }

    func run(_ verb: MediaVerb, target: MediaApp) async throws -> String? {
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<String?, Error>) in
            let once = Once(cont)
            queue.async { [self] in
                let key = "\(target.rawValue).\(verb.rawValue)"
                let script: NSAppleScript
                if let s = compiled[key] { script = s } else {
                    guard let s = NSAppleScript(source: Self.source(verb, target)) else { once.fail(MediaScriptError.failed); return }
                    compiled[key] = s
                    script = s
                }
                var err: NSDictionary?
                let out = script.executeAndReturnError(&err)
                if let err {
                    let n = (err[NSAppleScript.errorNumber] as? Int) ?? 0
                    once.fail(Self.map(errorNumber: n, app: target))
                } else {
                    once.succeed(out.stringValue)
                }
            }
            DispatchQueue.global().asyncAfter(deadline: .now() + 5) { once.fail(MediaScriptError.timedOut) }
        }
    }
}

/// Resumes a continuation exactly once, from whichever of the script and the timeout gets there first.
private nonisolated final class Once: @unchecked Sendable {
    private let lock = NSLock()
    private var cont: CheckedContinuation<String?, Error>?
    init(_ c: CheckedContinuation<String?, Error>) { cont = c }
    private func take() -> CheckedContinuation<String?, Error>? {
        lock.lock(); defer { lock.unlock() }
        let c = cont
        cont = nil
        return c
    }
    func succeed(_ s: String?) { take()?.resume(returning: s) }
    func fail(_ e: Error) { take()?.resume(throwing: e) }
}

/// Stands in for the players in Debug builds and tests: it logs what it was told to do.
final class FakeMediaScripter: MediaScripting {
    var running: Set<MediaApp> = []
    /// What `nowPlaying` answers for each app: "playing\nTitle\nArtist".
    var nowPlaying: [MediaApp: String] = [:]
    var error: Error?
    private(set) var log: [String] = []

    func runningApps() -> Set<MediaApp> { running }

    func run(_ verb: MediaVerb, target: MediaApp) async throws -> String? {
        if let error { throw error }
        if verb == .nowPlaying { return nowPlaying[target] ?? "stopped" }
        log.append("\(verb.rawValue) \(target.rawValue)")
        return nil
    }
}
