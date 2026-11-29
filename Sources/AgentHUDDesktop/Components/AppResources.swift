import AppKit
import Foundation

/// SwiftPM resources are nested inside Resources when the executable is bundled as a macOS app.
enum AppResources {
    static var applicationName: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String ?? "Agent Monitor" }

    /// The app's icon. Outside the app bundle (tests, `swift run`) it is the bundled Agent Monitor icon, which also
    /// becomes the Dock icon, so windows never show the runner's generic icon.
    @MainActor static var applicationIcon: NSImage {
        if Bundle.main.object(forInfoDictionaryKey: "CFBundleIconFile") != nil { return NSApplication.shared.applicationIconImage }
        if let icon = bundledIcon {
            if NSApplication.shared.applicationIconImage !== icon { NSApplication.shared.applicationIconImage = icon }
            return icon
        }
        return NSApplication.shared.applicationIconImage
    }

    @MainActor private static let bundledIcon = bundle.url(forResource: "agent-monitor-icon", withExtension: "png").flatMap(NSImage.init(contentsOf:))

    static let bundle = Bundle.main.url(forResource: "AgentHUDOpen_AgentHUDDesktop", withExtension: "bundle")
        .flatMap(Bundle.init(url:)) ?? Bundle.module
}
