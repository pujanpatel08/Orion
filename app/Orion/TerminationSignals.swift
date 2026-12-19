import Foundation
import Dispatch

enum TerminationSignals {
    private static var source: DispatchSourceSignal?

    static func install(_ handler: @escaping @MainActor () -> Void) {
        signal(SIGTERM, SIG_IGN)
        let s = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
        s.setEventHandler { MainActor.assumeIsolated { handler() } }
        s.resume()
        source = s
    }
}
