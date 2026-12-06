import AppKit
import Testing
@testable import Vizpr

@Suite("AppIcon")
struct AppIconTests {

    @Test("The menu-bar icon is an 18 pt template image")
    @MainActor
    func menuBarIconIsTemplate() throws {
        let image = try #require(MenuBarIcon.image())
        #expect(image.isTemplate)
        #expect(image.size == NSSize(width: 18, height: 18))
    }

    @Test("The menu-bar icon asset is in the catalog")
    func menuBarAssetExists() {
        #expect(NSImage(named: "MenuBarIcon") != nil)
    }

    /// Tests run hosted in Vizpr.app, so `Bundle.main` is the app bundle.
    @Test("The compiled app icon ships in the app bundle")
    func appIconShips() {
        #expect(Bundle.main.url(forResource: "AppIcon", withExtension: "icns") != nil)
    }
}
