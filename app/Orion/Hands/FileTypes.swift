import Foundation
import UniformTypeIdentifiers

/// Sorts a file into "open it", "show the folder", "ask first" or "never", by its content type.
/// Documents and media are on an allowlist; everything else asks. Programs, installers, scripts
/// and internet shortcuts are blocked.
nonisolated enum FileTypes {
    private static func type(_ id: String) -> UTType? { UTType(id) }

    private static let blockedIDs = [
        "com.apple.internet-location", "com.apple.installer-package-archive", "com.apple.application-bundle",
        "com.apple.systempreference.prefpane", "com.apple.automator-workflow", "com.apple.configuration-profile",
        "com.apple.terminal.shell-script", "com.apple.mach-o-binary", "public.unix-executable",
        "com.apple.disk-image", "public.disk-image", "public.executable", "public.script", "public.shell-script", "public.url",
        "com.microsoft.windows-executable",
    ]

    private static let allowedIDs = [
        "public.plain-text", "com.adobe.pdf", "public.image", "public.audio", "public.audiovisual-content",
        "public.movie", "public.rtf", "com.apple.rtfd", "public.spreadsheet", "public.presentation",
        "public.comma-separated-values-text", "net.daringfireball.markdown",
        "com.apple.iwork.pages.sffpages", "com.apple.iwork.numbers.sffnumbers", "com.apple.iwork.keynote.sffkey",
        "com.apple.iwork.pages.pages", "com.apple.iwork.numbers.numbers", "com.apple.iwork.keynote.key",
        "com.microsoft.word.doc", "com.microsoft.excel.xls", "com.microsoft.powerpoint.ppt",
        "org.openxmlformats.wordprocessingml.document", "org.openxmlformats.spreadsheetml.sheet",
        "org.openxmlformats.presentationml.presentation", "org.oasis-open.opendocument.text",
        "org.oasis-open.opendocument.spreadsheet", "org.oasis-open.opendocument.presentation",
    ]

    static func kind(of url: URL, isDirectory: Bool) -> FileKind {
        let t = (try? url.resourceValues(forKeys: [.contentTypeKey]))?.contentType
            ?? UTType(filenameExtension: url.pathExtension)
        return classify(t, isDirectory: isDirectory)
    }

    static func classify(_ t: UTType?, isDirectory: Bool) -> FileKind {
        guard let t else { return isDirectory ? .folder : .other }
        if blockedIDs.compactMap(type).contains(where: { t.conforms(to: $0) }) { return .blocked }
        if t.conforms(to: .sourceCode) { return .other }
        // A package (a .pages bundle) is a document, not a folder; test the allowlist first.
        if allowedIDs.compactMap(type).contains(where: { t.conforms(to: $0) }) { return .allowed }
        if isDirectory { return t.conforms(to: .package) || t.conforms(to: .bundle) ? .other : .folder }
        return .other
    }
}
