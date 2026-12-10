import CloudKit
import Foundation

#if os(macOS)
    import Security
#endif

/// `CloudKitTransport` over `CKSyncEngine` in the private database.
///
/// The engine runs with `automaticallySync = false`: each `sync(_:)` call fetches, then sends.
/// Fetched and sent records are cached so a later save carries the server's change tag; after a
/// relaunch the cache is empty, so the first save of an existing record comes back as a conflict
/// and the caller's re-send (if local wins) rebases onto the server record.
public actor LiveCloudKitTransport: CloudKitTransport, CKSyncEngineDelegate {
    private let codec: RecordCodec
    private var engine: CKSyncEngine?
    /// The serialization this engine last handed out; a request with any other one restarts it.
    private var engineSerialization: String?
    private var latestState: CKSyncEngine.State.Serialization?
    private var cache: [CKRecord.ID: CKRecord] = [:]
    private var outgoing: [CKRecord.ID: SyncRecord] = [:]
    private var deleting: [CKRecord.ID: RecordRef] = [:]
    private var response = SyncResponse()

    public init(zoneName: String) {
        codec = RecordCodec(zoneName: zoneName)
    }

    public func accountStatus() async -> AccountStatus {
        // CKContainer raises an Objective-C exception (a crash) in a process without the
        // entitlement, so check first: local builds are ad-hoc signed without it.
        guard Self.hasCloudKitEntitlement() else { return .missingEntitlement }
        do {
            switch try await CKContainer(identifier: BadgerCloudKit.containerIdentifier).accountStatus() {
            case .available: return .available
            case .noAccount: return .noAccount
            case .restricted: return .restricted
            case .temporarilyUnavailable: return .temporarilyUnavailable
            case .couldNotDetermine: return .couldNotDetermine
            @unknown default: return .couldNotDetermine
            }
        } catch {
            return .couldNotDetermine
        }
    }

    public func sync(_ request: SyncRequest) async throws -> SyncResponse {
        let status = await accountStatus()
        guard status == .available else { throw TransportError.unavailable(status) }
        let engine = try engine(for: request.stateSerialization)
        response = SyncResponse()
        var changes: [CKSyncEngine.PendingRecordZoneChange] = []
        for record in request.saves {
            let id = codec.recordID(record.ref)
            outgoing[id] = record
            changes.append(.saveRecord(id))
        }
        for ref in request.deletes {
            let id = codec.recordID(ref)
            deleting[id] = ref
            changes.append(.deleteRecord(id))
        }
        engine.state.add(pendingRecordZoneChanges: changes)
        do {
            try await engine.fetchChanges()
            rejectOlderSaves(engine)
            try await engine.sendChanges()
        } catch {
            throw TransportError.failed(error.localizedDescription)
        }
        var result = response
        response = SyncResponse()
        if let latestState {
            let encoded = try JSONEncoder().encode(latestState).base64EncodedString()
            engineSerialization = encoded
            result.stateSerialization = encoded
        } else {
            result.stateSerialization = request.stateSerialization
        }
        return result
    }

    private func engine(for serialization: String?) throws -> CKSyncEngine {
        if let engine, serialization == engineSerialization { return engine }
        var state: CKSyncEngine.State.Serialization?
        if let serialization {
            guard let data = Data(base64Encoded: serialization) else {
                throw TransportError.failed("Unreadable iCloud sync state")
            }
            state = try JSONDecoder().decode(CKSyncEngine.State.Serialization.self, from: data)
        }
        let database = CKContainer(identifier: BadgerCloudKit.containerIdentifier).privateCloudDatabase
        var configuration = CKSyncEngine.Configuration(database: database, stateSerialization: state, delegate: self)
        configuration.automaticallySync = false
        let engine = CKSyncEngine(configuration)
        if state == nil {
            engine.state.add(pendingDatabaseChanges: [.saveZone(CKRecordZone(zoneID: codec.zoneID))])
        }
        cache.removeAll()
        latestState = state
        engineSerialization = serialization
        self.engine = engine
        return engine
    }

    public func handleEvent(_ event: CKSyncEngine.Event, syncEngine: CKSyncEngine) async {
        switch event {
        case .stateUpdate(let update):
            latestState = update.stateSerialization
        case .accountChange:
            cache.removeAll()
            response.zoneReset = true
        case .fetchedDatabaseChanges(let changes):
            if changes.deletions.contains(where: { $0.zoneID == codec.zoneID }) {
                cache.removeAll()
                response.zoneReset = true
                syncEngine.state.add(pendingDatabaseChanges: [.saveZone(CKRecordZone(zoneID: codec.zoneID))])
            }
        case .fetchedRecordZoneChanges(let changes):
            for modification in changes.modifications {
                let record = modification.record
                cache[record.recordID] = record
                do {
                    response.fetched.append(try codec.decode(record))
                } catch {
                    if let ref = ref(record.recordID, type: record.recordType) {
                        response.failed.append(FailedRecord(ref: ref, message: "\(error)"))
                    }
                }
            }
            for deletion in changes.deletions {
                cache[deletion.recordID] = nil
                if let ref = ref(deletion.recordID, type: deletion.recordType) { response.deleted.append(ref) }
            }
        case .sentRecordZoneChanges(let sent):
            handleSent(sent, syncEngine: syncEngine)
        default:
            break
        }
    }

    /// Last-write-wins: a save older than the server copy just fetched is dropped and the
    /// server copy returned as a conflict, so a slow device can't overwrite a newer edit.
    private func rejectOlderSaves(_ syncEngine: CKSyncEngine) {
        for (id, record) in outgoing {
            guard let server = cache[id], let decoded = try? codec.decode(server), decoded.isNewer(than: record)
            else { continue }
            syncEngine.state.remove(pendingRecordZoneChanges: [.saveRecord(id)])
            outgoing[id] = nil
            response.conflicts.append(decoded)
        }
    }

    private func handleSent(_ sent: CKSyncEngine.Event.SentRecordZoneChanges, syncEngine: CKSyncEngine) {
        for record in sent.savedRecords {
            cache[record.recordID] = record
            outgoing[record.recordID] = nil
            if let ref = ref(record.recordID, type: record.recordType) { response.saved.append(ref) }
        }
        for failure in sent.failedRecordSaves {
            let id = failure.record.recordID
            switch failure.error.code {
            case .serverRecordChanged:
                syncEngine.state.remove(pendingRecordZoneChanges: [.saveRecord(id)])
                outgoing[id] = nil
                if let server = failure.error.serverRecord {
                    cache[id] = server
                    if let decoded = try? codec.decode(server) { response.conflicts.append(decoded) }
                }
            case .zoneNotFound:
                // Left pending: the engine retries after creating the zone.
                syncEngine.state.add(pendingDatabaseChanges: [.saveZone(CKRecordZone(zoneID: codec.zoneID))])
            case .unknownItem:
                // Deleted on the server since we cached it: retried as a new record.
                cache[id] = nil
            default:
                syncEngine.state.remove(pendingRecordZoneChanges: [.saveRecord(id)])
                outgoing[id] = nil
                if let ref = ref(id, type: failure.record.recordType) {
                    response.failed.append(FailedRecord(ref: ref, message: failure.error.localizedDescription))
                }
            }
        }
        for id in sent.deletedRecordIDs {
            cache[id] = nil
            deleting[id] = nil
        }
        for (id, error) in sent.failedRecordDeletes {
            let ref = deleting.removeValue(forKey: id)
            cache[id] = nil
            syncEngine.state.remove(pendingRecordZoneChanges: [.deleteRecord(id)])
            if error.code != .unknownItem, let ref {
                response.failed.append(FailedRecord(ref: ref, message: error.localizedDescription))
            }
        }
    }

    public func nextRecordZoneChangeBatch(
        _ context: CKSyncEngine.SendChangesContext, syncEngine: CKSyncEngine
    ) async -> CKSyncEngine.RecordZoneChangeBatch? {
        let changes = syncEngine.state.pendingRecordZoneChanges.filter { context.options.scope.contains($0) }
        return await CKSyncEngine.RecordZoneChangeBatch(pendingChanges: changes) { id in
            await self.outgoingRecord(id)
        }
    }

    private func outgoingRecord(_ id: CKRecord.ID) -> CKRecord? {
        guard let record = outgoing[id] else { return nil }
        return try? codec.encode(record, onto: cache[id])
    }

    private func ref(_ id: CKRecord.ID, type: CKRecord.RecordType) -> RecordRef? {
        RecordType(rawValue: type).map { RecordRef(type: $0, name: id.recordName) }
    }

    /// Whether this process is signed with the iCloud (CloudKit) entitlement.
    public static func hasCloudKitEntitlement() -> Bool {
        #if os(macOS)
            guard let task = SecTaskCreateFromSelf(nil) else { return false }
            return SecTaskCopyValueForEntitlement(task, "com.apple.developer.icloud-services" as CFString, nil) != nil
        #else
            // iOS apps can't be installed without their entitlements.
            return true
        #endif
    }
}
