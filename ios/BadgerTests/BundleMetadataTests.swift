import Foundation
import ImageIO
import Testing

/// App Store Connect upload checks (ITMS-90717 icon alpha, ITMS-91053 privacy manifest, export
/// compliance), read from the app bundle hosting the unit tests.
struct BundleMetadataTests {
    @Test func privacyManifestDeclaresUserDefaultsReason() throws {
        let url = try #require(Bundle.main.url(forResource: "PrivacyInfo", withExtension: "xcprivacy"))
        let plist = try PropertyListSerialization.propertyList(from: Data(contentsOf: url), format: nil)
        let manifest = try #require(plist as? [String: Any])

        #expect(manifest["NSPrivacyTracking"] as? Bool == false)
        #expect((manifest["NSPrivacyTrackingDomains"] as? [String])?.isEmpty == true)
        #expect((manifest["NSPrivacyCollectedDataTypes"] as? [Any])?.isEmpty == true)

        let apiTypes = try #require(manifest["NSPrivacyAccessedAPITypes"] as? [[String: Any]])
        #expect(apiTypes.count == 1)
        #expect(apiTypes.first?["NSPrivacyAccessedAPIType"] as? String == "NSPrivacyAccessedAPICategoryUserDefaults")
        #expect(apiTypes.first?["NSPrivacyAccessedAPITypeReasons"] as? [String] == ["CA92.1"])
    }

    @Test func declaresNoNonExemptEncryption() {
        #expect(Bundle.main.object(forInfoDictionaryKey: "ITSAppUsesNonExemptEncryption") as? Bool == false)
    }

    @Test func declaresRemoteNotificationBackgroundMode() {
        let modes = Bundle.main.object(forInfoDictionaryKey: "UIBackgroundModes") as? [String]
        #expect(modes?.contains("remote-notification") == true)
    }

    @Test func appIconIsCompiled() {
        let icons = Bundle.main.object(forInfoDictionaryKey: "CFBundleIcons") as? [String: Any]
        let primary = icons?["CFBundlePrimaryIcon"] as? [String: Any]
        #expect(primary?["CFBundleIconName"] as? String == "AppIcon")
    }

    /// Reads the source PNG from the checkout (the simulator shares the Mac's file system): the icon
    /// compiled into `Assets.car` can't be inspected reliably for an alpha channel.
    @Test func appIconSourceIsOpaque1024() throws {
        let url = URL(filePath: #filePath)
            .deletingLastPathComponent()
            .appending(path: "../Badger/Assets.xcassets/AppIcon.appiconset/AppIcon.png")
            .standardized
        let source = try #require(CGImageSourceCreateWithURL(url as CFURL, nil), "missing \(url.path)")
        let image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))

        #expect(image.width == 1024)
        #expect(image.height == 1024)
        #expect([.none, .noneSkipFirst, .noneSkipLast].contains(image.alphaInfo), "alpha: \(image.alphaInfo)")
    }
}
