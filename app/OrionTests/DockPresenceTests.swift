import AppKit
import Testing
@testable import Orion

@Suite struct DockPresenceTests {
    typealias W = DockPresence.WindowInfo

    @Test func noWindowsMeansMenuBarOnly() {
        #expect(DockPresence.policy(for: []) == .accessory)
    }

    @Test func anOpenTitledWindowPutsOrionInTheDock() {
        #expect(DockPresence.policy(for: [W(isVisible: true, isTitled: true, isPanel: false)]) == .regular)
    }

    @Test func thePopupPanelAndHiddenWindowsDoNotCount() {
        let popup = W(isVisible: true, isTitled: true, isPanel: true)
        let closedSettings = W(isVisible: false, isTitled: true, isPanel: false)
        let statusItem = W(isVisible: true, isTitled: false, isPanel: false)
        #expect(DockPresence.policy(for: [popup, closedSettings, statusItem]) == .accessory)
    }
}
