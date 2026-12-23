import Foundation

/// One sync round trip: send local changes, fetch remote ones.
///
/// Callers merge with last-write-wins on `updatedAtUtc`. A save rejected because the server copy
/// changed comes back in `conflicts` with the server's version; the transport remembers that
/// version's change tag, so re-sending the local record (if it wins) overwrites it.
public struct SyncRequest: Equatable, Sendable, Codable {
    /// Opaque engine state from the previous response; `nil` on first sync (fetch everything).
    public var stateSerialization: String?
    public var saves: [SyncRecord]
    public var deletes: [RecordRef]

    public init(stateSerialization: String? = nil, saves: [SyncRecord] = [], deletes: [RecordRef] = []) {
        self.stateSerialization = stateSerialization
        self.saves = saves
        self.deletes = deletes
    }
}

public struct FailedRecord: Equatable, Sendable, Codable {
    public let ref: RecordRef
    public let message: String

    public init(ref: RecordRef, message: String) {
        self.ref = ref
        self.message = message
    }
}

public struct SyncResponse: Equatable, Sendable, Codable {
    public var stateSerialization: String?
    public var fetched: [SyncRecord] = []
    public var deleted: [RecordRef] = []
    public var saved: [RecordRef] = []
    /// Server versions of records whose save was rejected (`serverRecordChanged`).
    public var conflicts: [SyncRecord] = []
    public var failed: [FailedRecord] = []
    /// More fetched changes are waiting; call again (with no new changes) to get them.
    public var moreComing = false
    /// The zone was deleted or reset on the server; the caller should re-send everything.
    public var zoneReset = false

    public init(stateSerialization: String? = nil) {
        self.stateSerialization = stateSerialization
    }
}

public enum AccountStatus: String, Sendable, Codable {
    case available
    case noAccount
    case restricted
    case temporarilyUnavailable
    case couldNotDetermine
    /// The running binary has no CloudKit entitlement (an unsigned or ad-hoc local build).
    case missingEntitlement
}

public enum TransportError: Error, Equatable, CustomStringConvertible {
    case unavailable(AccountStatus)
    /// iCloud couldn't be reached because the network is unavailable.
    case offline(String)
    case failed(String)

    public var description: String {
        switch self {
        case .unavailable(.missingEntitlement):
            return "iCloud Sync needs a signed Badger build (this build has no iCloud entitlement)"
        case .unavailable(.noAccount): return "Sign in to iCloud in System Settings to use iCloud Sync"
        case .unavailable(.restricted): return "iCloud is restricted on this Mac"
        case .unavailable(.temporarilyUnavailable): return "iCloud is temporarily unavailable; try again later"
        case .unavailable: return "iCloud account status could not be determined"
        case .offline(let message), .failed(let message): return message
        }
    }
}

public protocol CloudKitTransport: Sendable {
    func accountStatus() async -> AccountStatus
    func sync(_ request: SyncRequest) async throws -> SyncResponse
    func ensureSubscription() async throws
}
