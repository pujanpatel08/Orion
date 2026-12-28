import Testing
import Foundation
import SwiftUI
@testable import Orion

@Suite struct AppStatusTests {
    @Test func lines() {
        #expect(AppStatus.line(status: StatusResult(ollama: "ready", residentGb: 7.13, brainVersion: "0.1.0"), brain: .ready(port: 1), ollama: .running(URL(string: "http://127.0.0.1:5")!)) == "Qwen ready (7.1 GB)")
        #expect(AppStatus.line(status: StatusResult(ollama: "loading", residentGb: 0, brainVersion: "0.1.0"), brain: .ready(port: 1), ollama: .starting) == "Loading Qwen…")
        #expect(AppStatus.line(status: StatusResult(ollama: "asleep", residentGb: 0, brainVersion: "0.1.0"), brain: .ready(port: 1), ollama: .starting) == AppStatus.resting)
        #expect(AppStatus.line(status: StatusResult(ollama: "down", residentGb: 0, brainVersion: "0.1.0"), brain: .ready(port: 1), ollama: .starting) == "Model offline")
        #expect(AppStatus.line(status: nil, brain: .missingVenv, ollama: .stopped) == "Brain not installed. Run scripts/install.sh.")
        #expect(AppStatus.line(status: nil, brain: .gaveUp, ollama: .stopped) == "Brain keeps crashing. See brain.log in the Orion logs folder.")
        #expect(AppStatus.line(status: nil, brain: .stopped, ollama: .failed("boom")) == "boom")
        #expect(AppStatus.line(status: nil, brain: .starting, ollama: .starting) == "Starting…")
    }

    /// The menu's "Calendar heads-ups" switch crashed Orion when SwiftUI read it off the main thread.
    @Test func invertedSwitchReadsOffTheMainThread() async {
        let suite = UserDefaults(suiteName: "orion-inverted-test")!
        defer { suite.removePersistentDomain(forName: "orion-inverted-test") }
        let shown = AppStorage(wrappedValue: false, "off", store: suite).projectedValue.inverted
        #expect(await Task.detached { shown.wrappedValue }.value == true)
        shown.wrappedValue = false
        #expect(suite.bool(forKey: "off"))
    }
}
