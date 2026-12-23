import Foundation

/// Runs one of macOS's own command-line tools with an argument list. No shell, so nothing in an
/// argument can turn into a second command.
nonisolated enum ProcessRunner {
    struct Output: Sendable { let status: Int32; let text: String }

    static func run(_ path: String, _ args: [String], timeout: TimeInterval) async throws -> Output {
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Output, Error>) in
            let once = Once(cont)
            DispatchQueue.global(qos: .userInitiated).async {
                let p = Process(), out = Pipe()
                p.executableURL = URL(filePath: path)
                p.arguments = args
                p.standardOutput = out
                p.standardError = FileHandle.nullDevice
                p.standardInput = FileHandle.nullDevice
                do { try p.run() } catch { once.fail(error); return }
                let timer = DispatchWorkItem { p.terminate(); once.fail(ActionFailure(message: "timed out")) }
                DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: timer)
                let data = out.fileHandleForReading.readDataToEndOfFile()
                p.waitUntilExit()
                timer.cancel()
                once.succeed(Output(status: p.terminationStatus, text: String(decoding: data, as: UTF8.self)))
            }
        }
    }
}
