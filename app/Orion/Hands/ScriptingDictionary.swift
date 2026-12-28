import Foundation
import Carbon

/// What an app says other apps may ask it for: the kinds of things it holds and the commands it takes.
/// Only words found here, and plain ones, ever go into a script.
nonisolated struct ScriptingDictionary: Equatable, Sendable {
    /// Singular name to plural name, for things the app itself holds ("playlist": "playlists").
    var kinds: [String: String] = [:]
    /// Commands that take one thing ("play", "show").
    var commands: Set<String> = []
    /// The harmless fields each kind has, best text first.
    var fields: [String: [String]] = [:]

    /// The only fields ever read. A list and not "any text": Mail offers account passwords the same way.
    static let readable = ["plaintext", "text", "text object", "body", "lyrics", "due date", "completed", "artist", "album", "job title",
                           "organization", "note", "description", "subtitle"]
    /// Not a field to read out, but a note that has it set is left alone.
    static let lock = "password protected"

    static func load(_ app: URL) -> ScriptingDictionary? {
        var data: Unmanaged<CFData>?
        guard OSACopyScriptingDefinitionFromURL(app as CFURL, 0, &data) == noErr, let d = data?.takeRetainedValue() else { return nil }
        return parse(d as Data)
    }

    static func parse(_ data: Data) -> ScriptingDictionary? {
        guard let doc = try? XMLDocument(data: data, options: [.nodeLoadExternalEntitiesNever]) else { return nil }
        func texts(_ path: String) -> [String] { ((try? doc.nodes(forXPath: path)) ?? []).compactMap(\.stringValue).filter(isPlain) }
        var out = ScriptingDictionary()
        for kind in texts("//class[@name='application']/element/@type | //class-extension[@extends='application']/element/@type") {
            out.kinds[kind] = texts("//class[@name='\(kind)']/@plural").first ?? kind + "s"
        }
        for kind in out.kinds.keys {
            var names: Set<String> = [], next: String? = kind, seen: Set<String> = []
            while let k = next, seen.insert(k).inserted {
                names.formUnion(texts("//class[@name='\(k)']/property[not(@access='w')]/@name | //class-extension[@extends='\(k)']/property[not(@access='w')]/@name"))
                names.formUnion(texts("//class[@name='\(k)']/contents/@name"))
                next = texts("//class[@name='\(k)']/@inherits").first
            }
            out.fields[kind] = (readable + [lock]).filter(names.contains)
        }
        out.commands = Set(texts("//command[direct-parameter]/@name"))
        return out
    }

    /// Lowercase letters and single spaces: nothing that could end a line or a string in a script.
    static func isPlain(_ s: String) -> Bool {
        !s.isEmpty && s.count <= 40 && s.unicodeScalars.allSatisfy { ("a"..."z").contains($0) || ("A"..."Z").contains($0) || $0 == " " }
    }

    /// "Playlists", "playlist" and "people" all find their kind.
    func kind(_ said: String) -> String? {
        let s = said.lowercased()
        return kinds.first { $0.key.lowercased() == s || $0.value.lowercased() == s || $0.key.lowercased() + "s" == s }?.key
    }
}
