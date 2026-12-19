import CloudKit
import Foundation

public enum CodecError: Error, Equatable, CustomStringConvertible {
    case unknownRecordType(String)
    case recordTypeMismatch(expected: RecordType, actual: String)
    case missingField(RecordType, String)
    case wrongFieldType(RecordType, String)
    case unreadableAsset(RecordType, String)

    public var description: String {
        switch self {
        case .unknownRecordType(let type): return "Unknown record type \(type)"
        case .recordTypeMismatch(let expected, let actual):
            return "Cannot encode \(expected.rawValue) onto \(actual)"
        case .missingField(let type, let field): return "\(type.rawValue) is missing \(field)"
        case .wrongFieldType(let type, let field): return "\(type.rawValue).\(field) has the wrong type"
        case .unreadableAsset(let type, let name): return "\(type.rawValue) \(name): body asset could not be read"
        }
    }
}

/// Converts between `SyncRecord` and `CKRecord`, spilling large bodies into a `CKAsset`.
public struct RecordCodec: Sendable {
    public let zoneID: CKRecordZone.ID
    /// Where spilled bodies are written before upload. CloudKit copies the file during the save.
    public let assetDirectory: URL

    public init(zoneName: String, assetDirectory: URL = FileManager.default.temporaryDirectory) {
        self.zoneID = CKRecordZone.ID(zoneName: zoneName, ownerName: CKCurrentUserDefaultName)
        self.assetDirectory = assetDirectory
    }

    public func recordID(_ ref: RecordRef) -> CKRecord.ID {
        CKRecord.ID(recordName: ref.name, zoneID: zoneID)
    }

    /// Writes `record`'s fields onto `base` (a cached server record keeps its change tag) or a new record.
    public func encode(_ record: SyncRecord, onto base: CKRecord? = nil) throws -> CKRecord {
        if let base, base.recordType != record.type.rawValue {
            throw CodecError.recordTypeMismatch(expected: record.type, actual: base.recordType)
        }
        let ckRecord = base ?? CKRecord(recordType: record.type.rawValue, recordID: recordID(record.ref))
        for spec in record.type.fields where spec.kind != .asset {
            guard let value = record.fields[spec.name] else {
                if !spec.optional { throw CodecError.missingField(record.type, spec.name) }
                ckRecord[spec.name] = nil
                continue
            }
            ckRecord[spec.name] = try ckValue(value, spec: spec, type: record.type)
        }
        if record.type.spillsBody {
            ckRecord["bodyAsset"] = nil
            if case .string(let body) = record.fields["body"], body.utf8.count > BadgerCloudKit.assetThresholdBytes {
                let url = assetDirectory.appendingPathComponent(
                    "badger-\(record.type.rawValue)-\(UUID().uuidString).txt")
                try Data(body.utf8).write(to: url)
                ckRecord["body"] = ""
                ckRecord["bodyAsset"] = CKAsset(fileURL: url)
            }
        }
        return ckRecord
    }

    public func decode(_ ckRecord: CKRecord) throws -> SyncRecord {
        guard let type = RecordType(rawValue: ckRecord.recordType) else {
            throw CodecError.unknownRecordType(ckRecord.recordType)
        }
        var fields: [String: FieldValue] = [:]
        for spec in type.fields where spec.kind != .asset {
            guard let raw = ckRecord[spec.name] else {
                if !spec.optional { throw CodecError.missingField(type, spec.name) }
                continue
            }
            fields[spec.name] = try fieldValue(raw, spec: spec, type: type)
        }
        if type.spillsBody, let asset = ckRecord["bodyAsset"] as? CKAsset {
            guard let url = asset.fileURL, let data = try? Data(contentsOf: url),
                let body = String(data: data, encoding: .utf8)
            else { throw CodecError.unreadableAsset(type, ckRecord.recordID.recordName) }
            fields["body"] = .string(body)
        }
        return SyncRecord(type: type, name: ckRecord.recordID.recordName, fields: fields)
    }

    private func ckValue(_ value: FieldValue, spec: FieldSpec, type: RecordType) throws -> CKRecordValue {
        switch (spec.kind, value) {
        case (.string, .string(let string)): return string as NSString
        case (.int64, .int(let int)): return NSNumber(value: int)
        case (.double, .double(let double)): return NSNumber(value: double)
        case (.double, .int(let int)): return NSNumber(value: Double(int))
        default: throw CodecError.wrongFieldType(type, spec.name)
        }
    }

    private func fieldValue(_ raw: CKRecordValue, spec: FieldSpec, type: RecordType) throws -> FieldValue {
        switch spec.kind {
        case .string:
            guard let string = raw as? String else { throw CodecError.wrongFieldType(type, spec.name) }
            return .string(string)
        case .int64:
            guard let number = raw as? NSNumber else { throw CodecError.wrongFieldType(type, spec.name) }
            return .int(number.int64Value)
        case .double:
            guard let number = raw as? NSNumber else { throw CodecError.wrongFieldType(type, spec.name) }
            return .double(number.doubleValue)
        case .asset:
            throw CodecError.wrongFieldType(type, spec.name)
        }
    }
}
