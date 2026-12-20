import Foundation
import Dispatch

enum TerminationSignals {
    private static var source: DispatchSourceSignal?

    static func install(_ handler: @escaping @MainActor () -> Void) {
        signal(SIGTERM, SIG_IGN)
        let s = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
        // Hand the handler to the run loop instead of running it inside this main-queue block:
        // NSApp.terminate with .terminateLater spins a nested run loop while the async shutdown
        // needs the main queue, which a running main-queue block keeps busy (a deadlock).
        s.setEventHandler { RunLoop.main.perform { MainActor.assumeIsolated { handler() } } }
        s.resume()
        source = s
    }
}
