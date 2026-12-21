import AppKit
import SwiftUI

/// Opens the review and paste windows. Plain AppKit windows (not SwiftUI `Window` scenes) so an
/// import finishing in the background can open the review window from code.
final class MemoryWindows {
    private let importer: ImportController
    private let review: ReviewModel
    private let brain: any BrainRPC
    private var reviewWindow: NSWindow?
    private var pasteWindow: NSWindow?

    init(importer: ImportController, review: ReviewModel, brain: any BrainRPC) {
        self.importer = importer
        self.review = review
        self.brain = brain
    }

    func showReview() {
        reviewWindow = present(reviewWindow, title: "Review memories") { [weak self] in
            guard let self else { return AnyView(EmptyView()) }
            return AnyView(ReviewWindow(model: review, brain: brain) { [weak self] in self?.reviewWindow?.close() })
        }
    }

    func showPaste() {
        pasteWindow = present(pasteWindow, title: "Paste a memory dump") { [weak self] in
            guard let self else { return AnyView(EmptyView()) }
            return AnyView(PasteImportView(importer: importer) { [weak self] in self?.pasteWindow?.close() })
        }
    }

    var reviewIsOpen: Bool { reviewWindow?.isVisible ?? false }

    func closeReview() { reviewWindow?.close() }

    /// Orion is an agent app (no Dock icon), so it must activate itself or the window opens behind.
    private func present(_ existing: NSWindow?, title: String, content: () -> AnyView) -> NSWindow {
        NSApp.activate()
        if let w = existing {
            w.makeKeyAndOrderFront(nil)
            DockPresence.shared.update()
            return w
        }
        let w = NSWindow(contentViewController: NSHostingController(rootView: content()))
        w.title = title
        w.styleMask = [.titled, .closable, .resizable]
        w.isReleasedWhenClosed = false
        w.center()
        w.makeKeyAndOrderFront(nil)
        DockPresence.shared.update()
        return w
    }
}
