import Testing
import Foundation
@testable import Orion

@Suite struct OllamaProbeTests {
    @Test func parsers() {
        #expect(OllamaProbe.isHealthy(body: Data("Ollama is running".utf8)))
        #expect(OllamaProbe.version(from: Data(#"{"version":"0.40.24"}"#.utf8)) == "0.40.24")
        #expect(OllamaProbe.hasModel("qwen3.5:9b-nvfp4", tagsJSON: Data(#"{"models":[{"name":"qwen3.5:9b-nvfp4","model":"qwen3.5:9b-nvfp4"}]}"#.utf8)))
        #expect(OllamaProbe.residentBytes("qwen3.5:9b-nvfp4", psJSON: Data(#"{"models":[{"name":"qwen3.5:9b-nvfp4","size":7322492554}]}"#.utf8)) == 7322492554)
    }
    @Test func sharedWarning() {
        let ps = Data(#"{"models":[{"name":"\#(OllamaEnv.model)","size":7322492554}]}"#.utf8)
        #expect(SharedOllamaCheck.warning(psJSON: ps, model: OllamaEnv.model) == "Ollama.app also has Qwen loaded (7.3 GB). Quit Ollama.app to free that memory.")
        #expect(SharedOllamaCheck.warning(psJSON: Data(#"{"models":[]}"#.utf8), model: OllamaEnv.model) == nil)
    }
}
