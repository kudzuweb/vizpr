import AppKit
import Testing

@Suite("AppIcon")
struct AppIconTests {

    /// The app bundle, not the test bundle: the tests run hosted inside Vizpr.app.
    private let appBundle = Bundle.main

    @Test("The menu-bar icon is in the app bundle and loads as an image")
    func menuBarIconLoads() throws {
        let image = try #require(appBundle.image(forResource: "MenuBarIcon"))
        #expect(image.size.width > 0 && image.size.height > 0)
    }

    @Test("The app's Info.plist names the app icon")
    func infoPlistNamesAppIcon() {
        #expect(appBundle.object(forInfoDictionaryKey: "CFBundleIconName") as? String == "AppIcon")
    }

    @Test("The compiled asset catalog ships in the app bundle")
    func assetCatalogShips() throws {
        let catalog = try #require(appBundle.resourceURL?.appendingPathComponent("Assets.car"))
        #expect(FileManager.default.fileExists(atPath: catalog.path))
    }
}
