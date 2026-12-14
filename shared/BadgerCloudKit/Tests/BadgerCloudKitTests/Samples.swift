@testable import BadgerCloudKit

enum Samples {
    static let utc = "2026-12-08T09:30:00.123Z"

    /// One fully populated record per type, every optional set.
    static func record(_ type: RecordType, name: String = "11111111-2222-4333-8444-555555555555") -> SyncRecord {
        var fields: [String: FieldValue] = [:]
        for spec in type.fields {
            switch spec.kind {
            case .string: fields[spec.name] = .string("\(spec.name) välue ✓")
            case .int64: fields[spec.name] = .int(7)
            case .double: fields[spec.name] = .double(7.5)
            case .asset: break
            }
        }
        fields["updatedAtUtc"] = .string(utc)
        return SyncRecord(type: type, name: name, fields: fields)
    }
}
