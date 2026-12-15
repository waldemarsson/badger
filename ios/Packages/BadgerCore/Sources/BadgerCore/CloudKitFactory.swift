import BadgerCloudKit

/// Builds the live CloudKit transport for the app, so `ios/Badger/` needs no package wiring of
/// its own. Debug builds sync in the dev zone, like the Mac app's `.badger-dev`.
public enum CloudKitFactory {
    public static var zoneName: String {
        #if DEBUG
            BadgerCloudKit.debugZoneName
        #else
            BadgerCloudKit.releaseZoneName
        #endif
    }

    public static func liveTransport() -> any CloudKitTransport {
        LiveCloudKitTransport(zoneName: zoneName)
    }
}
