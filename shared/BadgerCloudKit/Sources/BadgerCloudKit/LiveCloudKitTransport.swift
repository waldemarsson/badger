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
///
/// Each call sends only what it was given: changes a failed call left pending are dropped
/// (the caller still has them queued and sends them again when they are still current).
public actor LiveCloudKitTransport: CloudKitTransport, CKSyncEngineDelegate {
    private let codec: RecordCodec
    private var engine: CKSyncEngine?
    /// The serialization this engine last handed out; a request with any other one restarts it.
    private var engineSerialization: String?
    private var latestState: CKSyncEngine.State.Serialization?
    private var cache: [CKRecord.ID: CKRecord] = [:]
    private var outgoing: [CKRecord.ID: SyncRecord] = [:]
    private var deleting: [CKRecord.ID: RecordRef] = [:]
    /// Newer server records that arrived without their `bodyAsset` file: fetched in full.
    private var refetch: Set<CKRecord.ID> = []
    /// Temporary `bodyAsset` files written for this call's saves.
    private var spilledFiles: [URL] = []
    private var response = SyncResponse()
    private var subscriptionEnsured = false
    private var subscriptionGeneration = 0
    private var subscriptionTask: Task<Void, Error>?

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
        discardLeftovers(engine)
        defer { discardLeftovers(engine) }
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
            if !engine.state.pendingRecordZoneChanges.isEmpty || !engine.state.pendingDatabaseChanges.isEmpty {
                try await engine.sendChanges()
            }
            try await fetchRefetches(engine.database)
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
        // Best-effort after fetch/send so a subscription error never blocks data sync, and an
        // `.accountChange` during `fetchChanges()` re-subscribes on the same pass.
        try? await ensureSubscription()
        return result
    }

    public func ensureSubscription() async throws {
        if subscriptionEnsured { return }
        if let task = subscriptionTask {
            return try await task.value
        }
        let generation = subscriptionGeneration
        let task = Task {
            try await self.performEnsureSubscription(generation: generation)
        }
        subscriptionTask = task
        return try await task.value
    }

    private func performEnsureSubscription(generation: Int) async throws {
        defer {
            if generation == subscriptionGeneration { subscriptionTask = nil }
        }
        let status = await accountStatus()
        guard status == .available else { throw TransportError.unavailable(status) }
        let database = CKContainer(identifier: BadgerCloudKit.containerIdentifier).privateCloudDatabase
        let desired = Self.makeDatabaseSubscription()
        do {
            let existing = try await database.subscription(for: desired.subscriptionID)
            if existing.notificationInfo?.shouldSendContentAvailable == true {
                if generation == subscriptionGeneration { subscriptionEnsured = true }
                return
            }
        } catch let error as CKError where error.code == .unknownItem {
            // Not registered yet; create it below.
        } catch {
            throw TransportError.failed(error.localizedDescription)
        }
        do {
            _ = try await database.save(desired)
            if generation == subscriptionGeneration { subscriptionEnsured = true }
        } catch {
            throw TransportError.failed(error.localizedDescription)
        }
    }

    /// Builds the silent private-database subscription covering all record types in custom zones.
    public static func makeDatabaseSubscription() -> CKDatabaseSubscription {
        let subscription = CKDatabaseSubscription(subscriptionID: BadgerCloudKit.databaseSubscriptionID)
        let info = CKSubscription.NotificationInfo()
        info.shouldSendContentAvailable = true
        subscription.notificationInfo = info
        return subscription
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
        configuration.subscriptionID = BadgerCloudKit.databaseSubscriptionID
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
            subscriptionEnsured = false
            subscriptionGeneration &+= 1
            subscriptionTask = nil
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
    /// Compares the stamps directly, so a server copy whose asset isn't here still counts.
    private func rejectOlderSaves(_ syncEngine: CKSyncEngine) {
        for (id, record) in outgoing {
            guard let server = cache[id], let serverStamp = server["updatedAtUtc"] as? String,
                serverStamp > (record.updatedAtUtc ?? "")
            else { continue }
            syncEngine.state.remove(pendingRecordZoneChanges: [.saveRecord(id)])
            outgoing[id] = nil
            reportConflict(server)
        }
    }

    /// Returns the server version; one that can't be decoded here (its `bodyAsset` came
    /// without the file) is fetched in full after the send.
    private func reportConflict(_ server: CKRecord) {
        if let decoded = try? codec.decode(server) {
            response.conflicts.append(decoded)
        } else {
            refetch.insert(server.recordID)
        }
    }

    private func fetchRefetches(_ database: CKDatabase) async throws {
        let ids = Array(refetch)
        refetch.removeAll()
        guard !ids.isEmpty else { return }
        for (id, result) in try await database.records(for: ids) {
            do {
                let record = try result.get()
                cache[id] = record
                response.conflicts.append(try codec.decode(record))
            } catch {
                if let ref = ref(id, type: cache[id]?.recordType ?? "") {
                    response.failed.append(
                        FailedRecord(ref: ref, message: "Couldn't read iCloud's newer copy: \(error)"))
                }
            }
        }
    }

    /// Forgets saves and deletes a previous call left pending (database changes such as
    /// creating the zone stay) and removes this call's temporary asset files.
    private func discardLeftovers(_ syncEngine: CKSyncEngine) {
        let leftovers = syncEngine.state.pendingRecordZoneChanges
        if !leftovers.isEmpty { syncEngine.state.remove(pendingRecordZoneChanges: leftovers) }
        outgoing.removeAll()
        deleting.removeAll()
        refetch.removeAll()
        for url in spilledFiles { try? FileManager.default.removeItem(at: url) }
        spilledFiles.removeAll()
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
                    reportConflict(server)
                }
            case .zoneNotFound:
                // Not reported saved: the caller sends it again next pass, after the zone exists.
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
        guard let record = outgoing[id], let encoded = try? codec.encode(record, onto: cache[id]) else { return nil }
        if let url = (encoded["bodyAsset"] as? CKAsset)?.fileURL { spilledFiles.append(url) }
        return encoded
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
