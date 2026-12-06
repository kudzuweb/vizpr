import AppKit
import Testing
@testable import Vizpr

@Suite("MainMenu")
struct MainMenuTests {

    @MainActor
    private func keyEquivalent(of action: Selector) throws -> String {
        let menu = MainMenu.make()
        for top in menu.items {
            if let item = top.submenu?.items.first(where: { $0.action == action }) {
                return item.keyEquivalent
            }
        }
        throw MenuItemMissing(action: action)
    }

    private struct MenuItemMissing: Error { let action: Selector }

    @Test("Standard shortcuts are wired to the responder-chain actions")
    @MainActor
    func shortcutContract() throws {
        #expect(try keyEquivalent(of: #selector(NSText.paste(_:))) == "v")
        #expect(try keyEquivalent(of: #selector(NSText.copy(_:))) == "c")
        #expect(try keyEquivalent(of: #selector(NSText.selectAll(_:))) == "a")
        #expect(try keyEquivalent(of: Selector(("undo:"))) == "z")
        #expect(try keyEquivalent(of: #selector(NSWindow.performClose(_:))) == "w")
        #expect(try keyEquivalent(of: #selector(NSApplication.terminate(_:))) == "q")
    }
}
