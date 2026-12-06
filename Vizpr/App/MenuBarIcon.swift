import AppKit
import os

/// The menu-bar item's image: the `MenuBarIcon` vector asset, as a template so
/// AppKit tints it for light and dark menu bars.
enum MenuBarIcon {
    private static let log = Logger(subsystem: "com.kudzuweb.vizpr", category: "menubar")

    /// A status item with no image cannot be clicked, which would leave no menu,
    /// so a missing asset falls back to the system mic symbol.
    @MainActor
    static func image() -> NSImage? {
        let image: NSImage?
        if let artwork = NSImage(named: "MenuBarIcon") {
            artwork.size = NSSize(width: 18, height: 18)
            image = artwork
        } else {
            log.error("MenuBarIcon asset missing; using the mic symbol")
            image = NSImage(systemSymbolName: "mic", accessibilityDescription: "Vizpr")
        }
        image?.isTemplate = true
        image?.accessibilityDescription = "Vizpr"
        return image
    }
}
