import Foundation

/// An in-memory iCloud database shared by any number of `FakeCloudKitTransport` clients.
public actor FakeCloudKitServer {
    struct Stored {
        var record: SyncRecord
        var tag: Int
    }

    enum Change {
        case save(RecordRef)
        case delete(RecordRef)

        var ref: RecordRef {
            switch self {
            case .save(let ref), .delete(let ref): return ref
            }
        }
    }

    public struct StoredSubscription: Equatable, Sendable {
        public var id: String
        public var recordType: String?
        public var shouldSendContentAvailable: Bool

        public init(id: String, recordType: String? = nil, shouldSendContentAvailable: Bool = true) {
            self.id = id
            self.recordType = recordType
            self.shouldSendContentAvailable = shouldSendContentAvailable
        }
    }

    var records: [String: Stored] = [:]
    /// Change log; a client's cursor is an index into it.
    var log: [Change] = []
    public private(set) var subscriptions: [String: StoredSubscription] = [:]
    public private(set) var subscriptionFetchCount = 0
    public private(set) var subscriptionSaveCount = 0
    private var nextTag = 1

    public init() {}

    public var allRecords: [SyncRecord] {
        records.values.map(\.record).sorted { ($0.type.rawValue, $0.name) < ($1.type.rawValue, $1.name) }
    }

    /// Saves as another device would, bypassing conflict checks.
    public func put(_ record: SyncRecord) {
        _ = store(record)
    }

    public func remove(_ ref: RecordRef) {
        records[ref.name] = nil
        log.append(.delete(ref))
    }

    public func putSubscription(_ subscription: StoredSubscription) {
        subscriptions[subscription.id] = subscription
    }

    public func removeSubscription(id: String) {
        subscriptions[id] = nil
    }

    func fetchSubscription(id: String) -> StoredSubscription? {
        subscriptionFetchCount += 1
        return subscriptions[id]
    }

    func saveSubscription(_ subscription: StoredSubscription) {
        subscriptionSaveCount += 1
        subscriptions[subscription.id] = subscription
    }

    func store(_ record: SyncRecord) -> Int {
        let tag = nextTag
        nextTag += 1
        records[record.name] = Stored(record: record, tag: tag)
        log.append(.save(record.ref))
        return tag
    }

    func changes(after cursor: Int) -> ArraySlice<Change> {
        log.dropFirst(min(cursor, log.count))
    }
}

/// A `CloudKitTransport` over `FakeCloudKitServer`, with the same semantics as the live one:
/// cursors in `stateSerialization`, fetched changes in batches, and conflicts on stale change tags.
public actor FakeCloudKitTransport: CloudKitTransport {
    struct State: Codable {
        var cursor: Int
    }

    public let server: FakeCloudKitServer
    public let batchSize: Int
    public var status: AccountStatus = .available
    /// Change tags this client has seen, like the live transport's cache of server records.
    private var knownTags: [String: Int] = [:]
    private var subscriptionEnsured = false
    private var subscriptionTask: Task<Void, Error>?
    private(set) var subscriptionCoalescedCount = 0
    private var nextSubscriptionSaveError: String?
    private var beforeSubscriptionCheck: (@Sendable () async -> Void)?

    public init(server: FakeCloudKitServer = FakeCloudKitServer(), batchSize: Int = 400) {
        self.server = server
        self.batchSize = max(1, batchSize)
    }

    public func setStatus(_ status: AccountStatus) {
        self.status = status
    }

    public func setNextSubscriptionSaveError(_ message: String?) {
        nextSubscriptionSaveError = message
    }

    public func setBeforeSubscriptionCheck(_ hook: (@Sendable () async -> Void)?) {
        beforeSubscriptionCheck = hook
    }

    public func accountStatus() async -> AccountStatus { status }

    public func ensureSubscription() async throws {
        if subscriptionEnsured { return }
        if let task = subscriptionTask {
            subscriptionCoalescedCount += 1
            return try await task.value
        }
        let task = Task {
            try await self.performEnsureSubscription()
        }
        subscriptionTask = task
        return try await task.value
    }

    private func performEnsureSubscription() async throws {
        defer { subscriptionTask = nil }
        let status = await accountStatus()
        guard status == .available else { throw TransportError.unavailable(status) }
        await beforeSubscriptionCheck?()
        let id = BadgerCloudKit.databaseSubscriptionID
        if let existing = await server.fetchSubscription(id: id), existing.shouldSendContentAvailable {
            subscriptionEnsured = true
            return
        }
        if let message = nextSubscriptionSaveError {
            nextSubscriptionSaveError = nil
            throw TransportError.failed(message)
        }
        await server.saveSubscription(
            FakeCloudKitServer.StoredSubscription(id: id, recordType: nil, shouldSendContentAvailable: true))
        subscriptionEnsured = true
    }

    public func sync(_ request: SyncRequest) async throws -> SyncResponse {
        guard status == .available else { throw TransportError.unavailable(status) }
        var cursor = try Self.decodeState(request.stateSerialization)
        var response = SyncResponse()

        let pending = await server.changes(after: cursor)
        let batch = pending.prefix(batchSize)
        cursor += batch.count
        response.moreComing = pending.count > batch.count
        var latest: [String: FakeCloudKitServer.Change] = [:]
        var order: [String] = []
        for change in batch {
            let name = change.ref.name
            if latest[name] == nil { order.append(name) }
            latest[name] = change
        }
        for name in order {
            switch latest[name] {
            case .save(let ref):
                if let stored = await server.records[name], stored.record.type == ref.type {
                    knownTags[name] = stored.tag
                    response.fetched.append(stored.record)
                }
            case .delete(let ref):
                knownTags[name] = nil
                response.deleted.append(ref)
            case nil:
                break
            }
        }

        for record in request.saves {
            let current = await server.records[record.name]
            if let current, current.record.type != record.type {
                response.failed.append(
                    FailedRecord(
                        ref: record.ref,
                        message:
                            "invalid attempt to update record from type '\(current.record.type.rawValue)' to '\(record.type.rawValue)'"
                    ))
                continue
            }
            if let current, current.tag != knownTags[record.name] || current.record.isNewer(than: record) {
                knownTags[record.name] = current.tag
                response.conflicts.append(current.record)
                continue
            }
            knownTags[record.name] = await server.store(record)
            response.saved.append(record.ref)
        }
        for ref in request.deletes {
            await server.remove(ref)
            knownTags[ref.name] = nil
        }

        response.stateSerialization = try Self.encodeState(cursor)
        try? await ensureSubscription()
        return response
    }

    static func decodeState(_ serialization: String?) throws -> Int {
        guard let serialization else { return 0 }
        guard let data = Data(base64Encoded: serialization) else {
            throw TransportError.failed("Unreadable sync state")
        }
        return try JSONDecoder().decode(State.self, from: data).cursor
    }

    static func encodeState(_ cursor: Int) throws -> String {
        try JSONEncoder().encode(State(cursor: cursor)).base64EncodedString()
    }
}
