import Foundation

/// The CloudKit contract shared by the Mac app (through `BadgerCloudKitFFI`) and the iOS app.
///
/// `cloudkit-schema.ckdb` at the package root must describe the same record types and fields;
/// `SchemaDriftTests` fails when the two disagree.
public enum BadgerCloudKit {
    public static let containerIdentifier = "iCloud.io.github.narvallabs.badger"
    /// Release builds sync in `BadgerZone`; debug builds use `BadgerZoneDev` so dev data never
    /// mixes with real data (the same split as `~/.badger` vs `.badger-dev`).
    public static let releaseZoneName = "BadgerZone"
    public static let debugZoneName = "BadgerZoneDev"
    /// A UTF-8 body larger than this goes into a `CKAsset`, keeping the record under CloudKit's 1 MB.
    public static let assetThresholdBytes = 500 * 1024
    /// `recordName` of the scratchpad and settings records.
    public static let singletonName = "singleton"
    /// Stable ID of the silent private-database subscription that wakes devices on remote writes.
    public static let databaseSubscriptionID = "badger-private-database"
}

public enum FieldKind: String, Sendable, Codable {
    case string = "STRING"
    case int64 = "INT64"
    case double = "DOUBLE"
    case asset = "ASSET"
}

public struct FieldSpec: Equatable, Sendable {
    public let name: String
    public let kind: FieldKind
    public let optional: Bool

    public init(_ name: String, _ kind: FieldKind, optional: Bool = false) {
        self.name = name
        self.kind = kind
        self.optional = optional
    }
}

public enum RecordType: String, CaseIterable, Sendable, Codable {
    case folder = "BadgerFolder"
    case note = "BadgerNote"
    case task = "BadgerTask"
    case taskReminder = "BadgerTaskReminder"
    case handover = "BadgerHandover"
    case scratchpad = "BadgerScratchpad"
    case settings = "BadgerSettings"

    /// Fields as stored in CloudKit. Dates are strings exactly as the apps store them
    /// (`updatedAtUtc` is RFC 3339 UTC with milliseconds; the rest keep the local formats).
    public var fields: [FieldSpec] {
        switch self {
        case .folder:
            return [
                FieldSpec("name", .string), FieldSpec("parentSyncId", .string, optional: true),
                FieldSpec("position", .int64), FieldSpec("updatedAtUtc", .string),
            ]
        case .note:
            return [
                FieldSpec("title", .string), FieldSpec("body", .string),
                FieldSpec("bodyAsset", .asset, optional: true), FieldSpec("folderSyncId", .string, optional: true),
                FieldSpec("pinned", .int64), FieldSpec("position", .int64), FieldSpec("kind", .string),
                FieldSpec("createdAt", .string), FieldSpec("updatedAt", .string), FieldSpec("updatedAtUtc", .string),
            ]
        case .task:
            return [
                FieldSpec("title", .string), FieldSpec("notes", .string, optional: true), FieldSpec("done", .int64),
                FieldSpec("completedAt", .string, optional: true), FieldSpec("dueDate", .string, optional: true),
                FieldSpec("dueTime", .string, optional: true), FieldSpec("repeatRule", .string),
                FieldSpec("weekdays", .string), FieldSpec("monthDay", .int64, optional: true),
                FieldSpec("noteSyncId", .string, optional: true), FieldSpec("createdAt", .string),
                FieldSpec("updatedAt", .string), FieldSpec("updatedAtUtc", .string),
            ]
        case .taskReminder:
            return [
                FieldSpec("taskSyncId", .string), FieldSpec("offsetMinutes", .int64, optional: true),
                FieldSpec("at", .string, optional: true), FieldSpec("state", .string),
                FieldSpec("snoozedUntil", .string, optional: true), FieldSpec("firedFor", .string, optional: true),
                FieldSpec("createdAt", .string), FieldSpec("updatedAtUtc", .string),
            ]
        case .handover:
            return [
                FieldSpec("date", .string), FieldSpec("body", .string),
                FieldSpec("dismissedAt", .string, optional: true), FieldSpec("createdAt", .string),
                FieldSpec("updatedAt", .string), FieldSpec("updatedAtUtc", .string),
            ]
        case .scratchpad:
            return [
                FieldSpec("body", .string), FieldSpec("bodyAsset", .asset, optional: true),
                FieldSpec("kind", .string), FieldSpec("updatedAt", .string), FieldSpec("updatedAtUtc", .string),
            ]
        case .settings:
            return [FieldSpec("theme", .string), FieldSpec("dailyTarget", .double), FieldSpec("updatedAtUtc", .string)]
        }
    }

    /// Whether `body` spills into `bodyAsset` when it is too large.
    public var spillsBody: Bool { self == .note || self == .scratchpad }
}

/// A scalar field value. JSON encodes it as a plain string or number.
public enum FieldValue: Equatable, Sendable, Codable {
    case string(String)
    case int(Int64)
    case double(Double)

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let value = try? container.decode(Int64.self) {
            self = .int(value)
        } else if let value = try? container.decode(Double.self) {
            self = .double(value)
        } else {
            self = .string(try container.decode(String.self))
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .string(let value): try container.encode(value)
        case .int(let value): try container.encode(value)
        case .double(let value): try container.encode(value)
        }
    }
}

/// Identifies one CloudKit record: its type and `recordName`.
public struct RecordRef: Hashable, Sendable, Codable {
    public let type: RecordType
    public let name: String

    public init(type: RecordType, name: String) {
        self.type = type
        self.name = name
    }
}

/// One record in transport form: what both apps read and write. `body` is always inline here;
/// the codec handles `CKAsset` spillover. An absent key is a nil optional field.
public struct SyncRecord: Equatable, Sendable, Codable {
    public let type: RecordType
    public let name: String
    public var fields: [String: FieldValue]

    public init(type: RecordType, name: String, fields: [String: FieldValue]) {
        self.type = type
        self.name = name
        self.fields = fields
    }

    public var ref: RecordRef { RecordRef(type: type, name: name) }

    /// Whether `self` is a strictly later edit than `other` (RFC 3339 ms Z strings sort as
    /// times). A record without a stamp is never newer.
    public func isNewer(than other: SyncRecord) -> Bool {
        guard let mine = updatedAtUtc else { return false }
        return mine > (other.updatedAtUtc ?? "")
    }

    public var updatedAtUtc: String? {
        if case .string(let value) = fields["updatedAtUtc"] { return value }
        return nil
    }
}
