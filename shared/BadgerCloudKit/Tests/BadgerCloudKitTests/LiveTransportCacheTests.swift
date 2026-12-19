import CloudKit
import Foundation
import Testing

@testable import BadgerCloudKit

struct LiveTransportCacheTests {
    let codec = RecordCodec(zoneName: BadgerCloudKit.debugZoneName)

    @Test func ignoresUnknownScratchpadModificationAndDeletionWithoutPoisoningSettingsCache() async throws {
        let transport = LiveCloudKitTransport(zoneName: BadgerCloudKit.debugZoneName)
        let settings = Samples.record(.settings, name: BadgerCloudKit.singletonName)
        let settingsCK = try codec.encode(settings)
        await transport.handleFetchedModification(settingsCK)

        let legacyID = CKRecord.ID(recordName: BadgerCloudKit.singletonName, zoneID: codec.zoneID)
        let legacy = CKRecord(recordType: "BadgerScratchpad", recordID: legacyID)
        legacy["body"] = "old pad"
        legacy["updatedAtUtc"] = "2099-01-01T00:00:00.000Z"

        await transport.handleFetchedModification(legacy)
        let afterMod = await transport.currentResponse()
        #expect(afterMod.fetched == [settings])
        #expect(afterMod.deleted.isEmpty)
        #expect(afterMod.failed.isEmpty)
        #expect(await transport.cachedRecord(for: legacyID)?.recordType == "BadgerSettings")

        await transport.handleFetchedDeletion(recordID: legacyID, recordType: "BadgerScratchpad")
        let afterDel = await transport.currentResponse()
        #expect(afterDel.deleted.isEmpty)
        #expect(afterDel.failed.isEmpty)
        #expect(await transport.cachedRecord(for: legacyID)?.recordType == "BadgerSettings")
    }

    @Test func ignoresMismatchedKnownTypeDeletionAndProtectsCachedRecord() async throws {
        let transport = LiveCloudKitTransport(zoneName: BadgerCloudKit.debugZoneName)
        let settings = Samples.record(.settings, name: BadgerCloudKit.singletonName)
        let settingsID = codec.recordID(settings.ref)
        await transport.handleFetchedModification(try codec.encode(settings))

        await transport.handleFetchedDeletion(recordID: settingsID, recordType: RecordType.note.rawValue)
        let response = await transport.currentResponse()
        #expect(response.deleted.isEmpty)
        #expect(await transport.cachedRecord(for: settingsID)?.recordType == "BadgerSettings")
    }

    @Test func unknownInboundRecordFromEmptyCacheLeavesResponseAndCacheEmpty() async {
        let transport = LiveCloudKitTransport(zoneName: BadgerCloudKit.debugZoneName)
        let legacyID = CKRecord.ID(recordName: BadgerCloudKit.singletonName, zoneID: codec.zoneID)
        let legacy = CKRecord(recordType: "BadgerScratchpad", recordID: legacyID)
        await transport.handleFetchedModification(legacy)
        await transport.handleFetchedDeletion(recordID: legacyID, recordType: "BadgerScratchpad")

        let response = await transport.currentResponse()
        #expect(response.fetched.isEmpty)
        #expect(response.deleted.isEmpty)
        #expect(response.failed.isEmpty)
        #expect(await transport.cachedRecord(for: legacyID) == nil)
    }

    @Test func guardsConflictCheckAndOutgoingEncodeAgainstMismatchedCachedType() async throws {
        let transport = LiveCloudKitTransport(zoneName: BadgerCloudKit.debugZoneName)
        let legacyID = CKRecord.ID(recordName: BadgerCloudKit.singletonName, zoneID: codec.zoneID)
        let legacy = CKRecord(recordType: "BadgerScratchpad", recordID: legacyID)
        legacy["updatedAtUtc"] = "2099-01-01T00:00:00.000Z"
        await transport.seedCache(legacy)

        let settings = Samples.record(.settings, name: BadgerCloudKit.singletonName)
        await transport.setOutgoing(settings)
        #expect(await transport.olderServerConflict(for: settings) == nil)
        let encoded = try #require(await transport.encodedOutgoing(for: settings.ref))
        #expect(encoded.recordType == "BadgerSettings")
        #expect(encoded !== legacy)
    }
}
