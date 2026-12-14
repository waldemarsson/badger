import Foundation
import Testing

@testable import BadgerCloudKit
@testable import BadgerCloudKitFFI

struct FFITests {
    private func json(_ string: String) throws -> [String: Any] {
        try #require(try JSONSerialization.jsonObject(with: Data(string.utf8)) as? [String: Any])
    }

    @Test func syncRoundTripsJSON() async throws {
        let request = SyncRequest(saves: [Samples.record(.folder)])
        let requestJSON = String(decoding: try JSONEncoder().encode(request), as: UTF8.self)
        let reply = await FFIBridge.sync(requestJSON: requestJSON, transport: FakeCloudKitTransport())
        let ok = try #require(try json(reply)["ok"] as? [String: Any])
        let saved = try #require(ok["saved"] as? [[String: String]])
        #expect(saved == [["type": "BadgerFolder", "name": Samples.record(.folder).name]])
        #expect(ok["stateSerialization"] is String)
    }

    @Test func invalidRequestIsAnError() async throws {
        let reply = await FFIBridge.sync(requestJSON: "{", transport: FakeCloudKitTransport())
        #expect((try json(reply)["error"] as? String)?.hasPrefix("Invalid sync request") == true)
    }

    @Test func unavailableAccountCarriesItsStatus() async throws {
        let transport = FakeCloudKitTransport()
        await transport.setStatus(.noAccount)
        let reply = try json(await FFIBridge.sync(requestJSON: "{\"saves\":[],\"deletes\":[]}", transport: transport))
        #expect(reply["status"] as? String == "noAccount")
        #expect(reply["error"] as? String == "Sign in to iCloud in System Settings to use iCloud Sync")
    }

    /// The test runner is unsigned, like a local ad-hoc build: the real C entry points must report
    /// the missing entitlement instead of touching CKContainer (which would crash the process).
    @Test func unsignedProcessReportsMissingEntitlementThroughTheCABI() throws {
        #expect(!LiveCloudKitTransport.hasCloudKitEntitlement())
        let status = try #require(badgerCKAccountStatus("BadgerZoneDev"))
        defer { badgerCKFree(status) }
        #expect(try json(String(cString: status))["ok"] as? String == "missingEntitlement")

        let reply = try #require(badgerCKSync("BadgerZoneDev", "{\"saves\":[],\"deletes\":[]}"))
        defer { badgerCKFree(reply) }
        let error = try json(String(cString: reply))
        #expect(error["status"] as? String == "missingEntitlement")
        #expect((error["error"] as? String)?.contains("signed Badger build") == true)
    }
}
