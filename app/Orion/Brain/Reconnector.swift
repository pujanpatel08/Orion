import Foundation

final class Reconnector {
    private let delays: [TimeInterval]
    private let sleep: (TimeInterval) async -> Void
    private let brainIsReady: () -> Bool
    private let connect: () async throws -> Void

    init(delays: [TimeInterval] = RestartPolicy.delays,
         sleep: @escaping (TimeInterval) async -> Void = { try? await Task.sleep(for: .seconds($0)) },
         brainIsReady: @escaping () -> Bool,
         connect: @escaping () async throws -> Void) {
        self.delays = delays
        self.sleep = sleep
        self.brainIsReady = brainIsReady
        self.connect = connect
    }

    func run() async -> Bool {
        for delay in delays {
            await sleep(delay)
            guard brainIsReady() else { return false }
            if (try? await connect()) != nil { return true }
        }
        return false
    }
}
