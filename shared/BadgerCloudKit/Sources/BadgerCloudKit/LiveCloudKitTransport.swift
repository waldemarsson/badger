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
    private var failedZoneSaves: [(zoneName: String, error: CKError)] = []
    private var failedZoneDeletes: [(zoneName: String, error: CKError)] = []
    /// A record that couldn't be sent for lack of network, which fails the whole call.
    private var networkFailure: CKError?
    private var response = SyncResponse()
    private var subscriptionEnsured = false
    private var subscriptionGeneration = 0
    private var subscriptionTask: Task<Void, Error>?

    public init(zoneName: String) {
        codec = RecordCodec(zoneName: zoneName)
    }

    public func accountStatus() async -> AccountStatus {
        await account().status
    }

    /// The account status, and the error that kept it from being read.
    private func account() async -> (status: AccountStatus, cause: (any Error)?) {
        // CKContainer raises an Objective-C exception (a crash) in a process without the
        // entitlement, so check first: local builds are ad-hoc signed without it.
        guard Self.hasCloudKitEntitlement() else { return (.missingEntitlement, nil) }
        do {
            switch try await CKContainer(identifier: BadgerCloudKit.containerIdentifier).accountStatus() {
            case .available: return (.available, nil)
            case .noAccount: return (.noAccount, nil)
            case .restricted: return (.restricted, nil)
            case .temporarilyUnavailable: return (.temporarilyUnavailable, nil)
            case .couldNotDetermine: return (.couldNotDetermine, nil)
            @unknown default: return (.couldNotDetermine, nil)
            }
        } catch {
            return (.couldNotDetermine, error)
        }
    }

    /// Why a call can't start. Offline, the account check itself fails with a network error.
    static func unavailableError(_ status: AccountStatus, cause: (any Error)?) -> TransportError {
        if let cause, isNetworkFailure(cause) { return .offline(formatError(cause)) }
        return .unavailable(status)
    }

    public func sync(_ request: SyncRequest) async throws -> SyncResponse {
        let (status, cause) = await account()
        guard status == .available else { throw Self.unavailableError(status, cause: cause) }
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
            let dbFailures = Self.formatDatabaseChangeFailures(
                failedZoneSaves: failedZoneSaves.map { ($0.zoneName, $0.error) },
                failedZoneDeletes: failedZoneDeletes.map { ($0.zoneName, $0.error) })
            let message = Self.formatSyncError(caught: error, databaseFailures: dbFailures)
            if Self.isNetworkFailure(error) || networkFailure != nil { throw TransportError.offline(message) }
            throw TransportError.failed(message)
        }
        if let dbFailures = Self.formatDatabaseChangeFailures(
            failedZoneSaves: failedZoneSaves.map { ($0.zoneName, $0.error) },
            failedZoneDeletes: failedZoneDeletes.map { ($0.zoneName, $0.error) })
        {
            let errors = failedZoneSaves.map(\.error) + failedZoneDeletes.map(\.error)
            if errors.allSatisfy({ Self.isNetworkFailure($0) }) { throw TransportError.offline(dbFailures) }
            throw TransportError.failed(dbFailures)
        }
        if let networkFailure {
            // This call's fetched records are about to be dropped: the next one must fetch them
            // again, so it can't reuse an engine whose change token has moved past them.
            self.engine = nil
            throw TransportError.offline(Self.formatError(networkFailure))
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
                handleFetchedModification(modification.record)
            }
            for deletion in changes.deletions {
                handleFetchedDeletion(recordID: deletion.recordID, recordType: deletion.recordType)
            }
        case .sentDatabaseChanges(let sent):
            handleSentDatabaseChanges(sent)
        case .sentRecordZoneChanges(let sent):
            handleSent(sent, syncEngine: syncEngine)
        default:
            break
        }
    }

    func handleFetchedModification(_ record: CKRecord) {
        guard let ref = ref(record.recordID, type: record.recordType) else { return }
        cache[record.recordID] = record
        do {
            response.fetched.append(try codec.decode(record))
        } catch {
            response.failed.append(FailedRecord(ref: ref, message: "\(error)"))
        }
    }

    func handleFetchedDeletion(recordID: CKRecord.ID, recordType: CKRecord.RecordType) {
        guard let ref = ref(recordID, type: recordType) else { return }
        if let cached = cache[recordID], cached.recordType != recordType { return }
        cache[recordID] = nil
        response.deleted.append(ref)
    }

    func cachedRecord(for id: CKRecord.ID) -> CKRecord? {
        cache[id]
    }

    func seedCache(_ record: CKRecord) {
        cache[record.recordID] = record
    }

    func currentResponse() -> SyncResponse {
        response
    }

    func matchingCachedRecord(for record: SyncRecord, id: CKRecord.ID) -> CKRecord? {
        guard let cached = cache[id], cached.recordType == record.type.rawValue else { return nil }
        return cached
    }

    func setOutgoing(_ record: SyncRecord) {
        outgoing[codec.recordID(record.ref)] = record
    }

    func encodedOutgoing(for ref: RecordRef) -> CKRecord? {
        outgoingRecord(codec.recordID(ref))
    }

    func olderServerConflict(for record: SyncRecord) -> CKRecord? {
        let id = codec.recordID(record.ref)
        guard let server = matchingCachedRecord(for: record, id: id),
            let serverStamp = server["updatedAtUtc"] as? String,
            serverStamp > (record.updatedAtUtc ?? "")
        else { return nil }
        return server
    }

    private func handleSentDatabaseChanges(_ sent: CKSyncEngine.Event.SentDatabaseChanges) {
        for failure in sent.failedZoneSaves {
            failedZoneSaves.append((zoneName: failure.zone.zoneID.zoneName, error: failure.error))
        }
        for (zoneID, error) in sent.failedZoneDeletes {
            failedZoneDeletes.append((zoneName: zoneID.zoneName, error: error))
        }
    }

    /// Last-write-wins: a save older than the server copy just fetched is dropped and the
    /// server copy returned as a conflict, so a slow device can't overwrite a newer edit.
    /// Compares the stamps directly, so a server copy whose asset isn't here still counts.
    private func rejectOlderSaves(_ syncEngine: CKSyncEngine) {
        for (id, record) in outgoing {
            guard let server = olderServerConflict(for: record) else { continue }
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
                        FailedRecord(
                            ref: ref, message: "Couldn't read iCloud's newer copy: \(Self.formatError(error))"))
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
        failedZoneSaves.removeAll()
        failedZoneDeletes.removeAll()
        networkFailure = nil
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
                if let ref = ref(id, type: failure.record.recordType) { recordFailure(failure.error, for: ref) }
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
            if error.code != .unknownItem, let ref { recordFailure(error, for: ref) }
        }
    }

    /// A record CloudKit couldn't save or delete: the record's own rejection, unless the network
    /// dropped, which is the whole call's problem.
    func recordFailure(_ error: CKError, for ref: RecordRef) {
        if Self.isNetworkFailure(error) {
            networkFailure = error
        } else {
            response.failed.append(FailedRecord(ref: ref, message: Self.formatError(error)))
        }
    }

    func pendingNetworkFailure() -> CKError? {
        networkFailure
    }

    private static let offlineURLErrorCodes: Set<Int> = [
        NSURLErrorNotConnectedToInternet, NSURLErrorNetworkConnectionLost, NSURLErrorTimedOut,
        NSURLErrorCannotFindHost, NSURLErrorCannotConnectToHost, NSURLErrorDNSLookupFailed,
        NSURLErrorDataNotAllowed, NSURLErrorInternationalRoamingOff,
    ]

    /// Whether `error` means iCloud couldn't be reached: CloudKit's network codes, a partial
    /// failure made only of them, or a URL connection error underneath.
    static func isNetworkFailure(_ error: any Error, depth: Int = 0) -> Bool {
        guard depth <= 5 else { return false }
        if let ckError = error as? CKError {
            if ckError.code == .networkUnavailable || ckError.code == .networkFailure { return true }
            if ckError.code == .partialFailure, let partials = ckError.partialErrorsByItemID, !partials.isEmpty {
                return partials.values.allSatisfy { isNetworkFailure($0, depth: depth + 1) }
            }
        }
        let nsError = error as NSError
        if nsError.domain == NSURLErrorDomain { return offlineURLErrorCodes.contains(nsError.code) }
        guard let underlying = nsError.userInfo[NSUnderlyingErrorKey] as? Error else { return false }
        return isNetworkFailure(underlying, depth: depth + 1)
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
        guard let record = outgoing[id],
            let encoded = try? codec.encode(record, onto: matchingCachedRecord(for: record, id: id))
        else { return nil }
        if let url = (encoded["bodyAsset"] as? CKAsset)?.fileURL { spilledFiles.append(url) }
        return encoded
    }

    private func ref(_ id: CKRecord.ID, type: CKRecord.RecordType) -> RecordRef? {
        RecordType(rawValue: type).map { RecordRef(type: $0, name: id.recordName) }
    }

    /// Formats a CloudKit or generic error with code, description, retry delay, underlying error,
    /// and deterministically sorted partial errors.
    static func formatError(_ error: Error, depth: Int = 0) -> String {
        let maxDepth = 5
        let nextIndent = String(repeating: "  ", count: depth + 1)

        var lines: [String] = []
        if let ckError = error as? CKError {
            let name = errorCodeName(ckError.code)
            var header = "CKError.\(name) (\(ckError.code.rawValue)): \(ckError.localizedDescription)"
            if let retry = (ckError.userInfo[CKErrorRetryAfterKey] as? NSNumber)?.doubleValue {
                let formatted = retry.rounded() == retry ? "\(Int(retry))" : "\(retry)"
                header += " (retry after \(formatted)s)"
            }
            lines.append(header)
            if depth < maxDepth {
                if let underlying = ckError.userInfo[NSUnderlyingErrorKey] as? Error {
                    lines.append("\(nextIndent)Underlying: \(formatError(underlying, depth: depth + 1))")
                }
                if let partials = ckError.partialErrorsByItemID, !partials.isEmpty {
                    let sorted =
                        partials
                        .map {
                            (
                                key: itemIDDescription($0.key),
                                raw: String(describing: $0.key.base),
                                error: $0.value
                            )
                        }
                        .sorted { ($0.key, $0.raw) < ($1.key, $1.raw) }
                    for item in sorted {
                        lines.append("\(nextIndent)- \(item.key): \(formatError(item.error, depth: depth + 1))")
                    }
                }
            }
        } else {
            let nsError = error as NSError
            lines.append("\(nsError.domain) (\(nsError.code)): \(nsError.localizedDescription)")
            if depth < maxDepth, let underlying = nsError.userInfo[NSUnderlyingErrorKey] as? Error {
                lines.append("\(nextIndent)Underlying: \(formatError(underlying, depth: depth + 1))")
            }
        }
        return lines.joined(separator: "\n")
    }

    static func formatDatabaseChangeFailures(
        failedZoneSaves: [(zoneName: String, error: Error)],
        failedZoneDeletes: [(zoneName: String, error: Error)]
    ) -> String? {
        var lines: [String] = []
        for failure in failedZoneSaves.sorted(by: { $0.zoneName < $1.zoneName }) {
            lines.append("Save zone \(failure.zoneName): \(formatError(failure.error))")
        }
        for failure in failedZoneDeletes.sorted(by: { $0.zoneName < $1.zoneName }) {
            lines.append("Delete zone \(failure.zoneName): \(formatError(failure.error))")
        }
        return lines.isEmpty ? nil : lines.joined(separator: "\n")
    }

    static func formatSyncError(caught: Error, databaseFailures: String?) -> String {
        let primary = formatError(caught)
        if let databaseFailures {
            return "\(primary)\n\(databaseFailures)"
        }
        return primary
    }

    private static func itemIDDescription(_ key: AnyHashable) -> String {
        switch key.base {
        case let recordID as CKRecord.ID:
            return "\(recordID.zoneID.zoneName)/\(recordID.recordName)"
        case let zoneID as CKRecordZone.ID:
            return zoneID.zoneName
        default:
            return String(describing: key.base)
        }
    }

    private static func errorCodeName(_ code: CKError.Code) -> String {
        switch code {
        case .internalError: "internalError"
        case .partialFailure: "partialFailure"
        case .networkUnavailable: "networkUnavailable"
        case .networkFailure: "networkFailure"
        case .badContainer: "badContainer"
        case .serviceUnavailable: "serviceUnavailable"
        case .requestRateLimited: "requestRateLimited"
        case .missingEntitlement: "missingEntitlement"
        case .notAuthenticated: "notAuthenticated"
        case .permissionFailure: "permissionFailure"
        case .unknownItem: "unknownItem"
        case .invalidArguments: "invalidArguments"
        case .resultsTruncated: "resultsTruncated"
        case .serverRecordChanged: "serverRecordChanged"
        case .serverRejectedRequest: "serverRejectedRequest"
        case .assetFileNotFound: "assetFileNotFound"
        case .assetFileModified: "assetFileModified"
        case .incompatibleVersion: "incompatibleVersion"
        case .constraintViolation: "constraintViolation"
        case .operationCancelled: "operationCancelled"
        case .changeTokenExpired: "changeTokenExpired"
        case .batchRequestFailed: "batchRequestFailed"
        case .zoneBusy: "zoneBusy"
        case .badDatabase: "badDatabase"
        case .quotaExceeded: "quotaExceeded"
        case .zoneNotFound: "zoneNotFound"
        case .limitExceeded: "limitExceeded"
        case .userDeletedZone: "userDeletedZone"
        case .tooManyParticipants: "tooManyParticipants"
        case .alreadyShared: "alreadyShared"
        case .referenceViolation: "referenceViolation"
        case .managedAccountRestricted: "managedAccountRestricted"
        case .participantMayNeedVerification: "participantMayNeedVerification"
        case .participantAlreadyInvited: "participantAlreadyInvited"
        case .serverResponseLost: "serverResponseLost"
        case .assetNotAvailable: "assetNotAvailable"
        case .accountTemporarilyUnavailable: "accountTemporarilyUnavailable"
        @unknown default: "unknown(\(code.rawValue))"
        }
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
