import CloudKit
import Foundation
import Testing

@testable import BadgerCloudKit

struct RecordCodecTests {
    let codec = RecordCodec(zoneName: BadgerCloudKit.debugZoneName)

    @Test(arguments: RecordType.allCases)
    func roundTripsEveryRecordType(type: RecordType) throws {
        let record = Samples.record(type)
        let ckRecord = try codec.encode(record)
        #expect(ckRecord.recordType == type.rawValue)
        #expect(ckRecord.recordID.recordName == record.name)
        #expect(ckRecord.recordID.zoneID.zoneName == "BadgerZoneDev")
        #expect(try codec.decode(ckRecord) == record)
    }

    @Test func singletonsAndHandoversUseTheirNames() throws {
        let settings = Samples.record(.settings, name: BadgerCloudKit.singletonName)
        #expect(try codec.encode(settings).recordID.recordName == "singleton")
        let handover = Samples.record(.handover, name: "2026-12-08")
        #expect(try codec.encode(handover).recordID.recordName == "2026-12-08")
    }

    @Test func absentOptionalFieldsStayAbsentAndClearOldValues() throws {
        let full = Samples.record(.task)
        var sparse = full
        sparse.fields["dueDate"] = nil
        sparse.fields["monthDay"] = nil
        let ckRecord = try codec.encode(sparse, onto: try codec.encode(full))
        #expect(ckRecord["dueDate"] == nil)
        #expect(ckRecord["monthDay"] == nil)
        #expect(try codec.decode(ckRecord) == sparse)
    }

    @Test func missingRequiredFieldThrows() {
        var record = Samples.record(.note)
        record.fields["title"] = nil
        #expect(throws: CodecError.missingField(.note, "title")) { try codec.encode(record) }
    }

    @Test func wrongFieldTypeThrows() {
        var record = Samples.record(.folder)
        record.fields["position"] = .string("first")
        #expect(throws: CodecError.wrongFieldType(.folder, "position")) { try codec.encode(record) }
    }

    @Test func wholeNumberDailyTargetEncodesAsDouble() throws {
        var record = Samples.record(.settings, name: BadgerCloudKit.singletonName)
        record.fields["dailyTarget"] = .int(8)
        #expect(try codec.decode(try codec.encode(record)).fields["dailyTarget"] == .double(8))
    }

    @Test func unknownRecordTypeThrows() {
        let ckRecord = CKRecord(recordType: "Stranger", recordID: CKRecord.ID(recordName: "x"))
        #expect(throws: CodecError.unknownRecordType("Stranger")) { try codec.decode(ckRecord) }
        let legacy = CKRecord(recordType: "BadgerScratchpad", recordID: CKRecord.ID(recordName: "singleton"))
        #expect(throws: CodecError.unknownRecordType("BadgerScratchpad")) { try codec.decode(legacy) }
    }

    @Test func encodingOntoMismatchedRecordTypeThrows() {
        let base = CKRecord(
            recordType: "BadgerScratchpad",
            recordID: CKRecord.ID(recordName: BadgerCloudKit.singletonName, zoneID: codec.zoneID))
        let settings = Samples.record(.settings, name: BadgerCloudKit.singletonName)
        #expect(
            throws: CodecError.recordTypeMismatch(expected: .settings, actual: "BadgerScratchpad")
        ) {
            try codec.encode(settings, onto: base)
        }
    }

    @Test func encodingOntoACachedRecordKeepsItsIdentity() throws {
        let base = try codec.encode(Samples.record(.note))
        var edited = Samples.record(.note)
        edited.fields["title"] = .string("Edited")
        let ckRecord = try codec.encode(edited, onto: base)
        #expect(ckRecord === base)
        #expect(ckRecord["title"] as? String == "Edited")
    }

    @Test func onlyNotesSpillBodyIntoAnAsset() throws {
        #expect(RecordType.allCases.filter(\.spillsBody) == [.note])
        var record = Samples.record(.note)
        let body = String(repeating: "ä", count: 300_000)  // 600 KB of UTF-8, 300 K characters
        record.fields["body"] = .string(body)
        let ckRecord = try codec.encode(record)
        #expect(ckRecord["body"] as? String == "")
        let asset = try #require(ckRecord["bodyAsset"] as? CKAsset)
        #expect(try Data(contentsOf: try #require(asset.fileURL)).count == 600_000)
        #expect(try codec.decode(ckRecord) == record)
    }

    @Test func bodyAtTheThresholdStaysInline() throws {
        var record = Samples.record(.note)
        record.fields["body"] = .string(String(repeating: "a", count: BadgerCloudKit.assetThresholdBytes))
        let ckRecord = try codec.encode(record)
        #expect(ckRecord["bodyAsset"] == nil)
        #expect((ckRecord["body"] as? String)?.utf8.count == BadgerCloudKit.assetThresholdBytes)
    }

    @Test func shrinkingABodyDropsTheOldAsset() throws {
        var large = Samples.record(.note)
        large.fields["body"] = .string(String(repeating: "x", count: 600_000))
        let ckRecord = try codec.encode(Samples.record(.note), onto: try codec.encode(large))
        #expect(ckRecord["bodyAsset"] == nil)
        #expect(try codec.decode(ckRecord) == Samples.record(.note))
    }

    @Test func handoversDoNotSpill() throws {
        var record = Samples.record(.handover, name: "2026-12-08")
        record.fields["body"] = .string(String(repeating: "x", count: 600_000))
        #expect(try codec.encode(record)["bodyAsset"] == nil)
    }

    @Test func syncRecordJSONUsesPlainScalars() throws {
        let record = SyncRecord(
            type: .settings, name: "singleton",
            fields: ["theme": .string("dark"), "dailyTarget": .double(7.5), "updatedAtUtc": .string(Samples.utc)])
        let json = String(decoding: try JSONEncoder().encode(record), as: UTF8.self)
        #expect(json.contains(#""dailyTarget":7.5"#))
        #expect(json.contains(#""type":"BadgerSettings""#))
        #expect(try JSONDecoder().decode(SyncRecord.self, from: Data(json.utf8)) == record)
    }
}
