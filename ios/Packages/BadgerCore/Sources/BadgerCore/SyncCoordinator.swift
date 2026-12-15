import BadgerCloudKit
import Foundation
import GRDB

/// What one sync pass did.
public struct SyncOutcome: Equatable, Sendable {
    /// Inbound changes touched these, so their screens (and notifications) need a refresh.
    public var tasks = false
    public var handovers = false
    public var settings = false
    /// Inbound records applied, and local records sent.
    public var applied = 0
    public var sent = 0
    /// Records skipped or rejected, for the status line.
    public var problems: [String] = []

    mutating func record(_ changed: SyncRecords.Changed) {
        applied += 1
        switch changed {
        case .task: tasks = true
        case .handover: handovers = true
        case .settings: settings = true
        }
    }
}

/// Runs iCloud Sync passes over a `CloudKitTransport`, with the Mac's rules
/// (`src-tauri/src/cloud_sync/engine.rs`, `runner.rs`): fetch everything new and apply it
/// last-write-wins on `updatedAtUtc`, then send the outbox and tombstones, re-sending saves that
/// lost a `serverRecordChanged` conflict to an older copy (up to three sends). Tasks completed
/// within the Undo window, and their reminders, wait for a later pass.
public actor SyncCoordinator {
    /// Guards against a transport that keeps saying "more coming".
    static let maxFetchRounds = 10_000
    /// Sends per pass: the first, and re-sends of saves that lost a conflict to an older copy.
    static let maxSendRounds = 3

    let database: BadgerDatabase
    let transport: any CloudKitTransport
    let holdback: CompletionHoldback
    let clock: any BadgerClock
    public private(set) var isSyncing = false

    public init(
        database: BadgerDatabase, transport: any CloudKitTransport, holdback: CompletionHoldback,
        clock: any BadgerClock
    ) {
        self.database = database
        self.transport = transport
        self.holdback = holdback
        self.clock = clock
    }

    public func accountStatus() async -> AccountStatus {
        await transport.accountStatus()
    }

    /// One pass, recording when it last succeeded (`last_sync_at_utc`) and what last went wrong
    /// (`last_error`), in iPhone wording.
    @discardableResult
    public func syncOnce() async throws -> SyncOutcome {
        isSyncing = true
        defer { isSyncing = false }
        do {
            let outcome = try await runPass()
            let now = utcStamp(clock.now())
            try await database.writer.write { db in
                try Self.setMeta(SyncMeta.lastSync, now, db)
                if let first = outcome.problems.first {
                    let message =
                        outcome.problems.count == 1
                        ? "A change couldn't sync: \(first)"
                        : "\(outcome.problems.count) changes couldn't sync: \(first)"
                    try Self.setMeta(SyncMeta.lastError, message, db)
                } else {
                    try Self.deleteMeta(SyncMeta.lastError, db)
                }
            }
            return outcome
        } catch {
            let message = SettingsRepository.message(for: error)
            try? await database.writer.write { db in try Self.setMeta(SyncMeta.lastError, message, db) }
            throw error
        }
    }

    func runPass() async throws -> SyncOutcome {
        var outcome = SyncOutcome()
        let held = holdback.current()
        var state: String? = try await database.writer.write { db in
            if try Self.meta(SyncMeta.initialDone, db) == nil { try Self.queueEverything(db) }
            return try Self.meta(SyncMeta.state, db)
        }

        for _ in 0..<Self.maxFetchRounds {
            let response = try await transport.sync(SyncRequest(stateSerialization: state))
            state = try await absorb(response, previousState: state, into: &outcome)
            if !response.moreComing { break }
        }

        for _ in 0..<Self.maxSendRounds {
            let outgoing = try await collect(holdback: held)
            if outgoing.saves.isEmpty && outgoing.tombstones.isEmpty { break }
            outcome.sent += outgoing.saves.count
            let response = try await transport.sync(
                SyncRequest(
                    stateSerialization: state, saves: outgoing.saves,
                    deletes: outgoing.tombstones.map(\.ref)))
            let failed = Set(response.failed.map(\.ref))
            outcome.problems += response.failed.map { "\($0.ref.type.rawValue) \($0.ref.name): \($0.message)" }
            let lostConflicts = !response.conflicts.isEmpty
            // Absorbed while the tombstones still exist, so an echo of a record deleted here can't
            // bring it back.
            state = try await absorb(response, previousState: state, into: &outcome)
            try await database.writer.write { db in
                for ref in response.saved {
                    guard let rev = outgoing.revs[ref] else { continue }
                    try db.execute(
                        sql: "DELETE FROM sync_outbox WHERE RecordType = ? AND SyncId = ? AND Rev = ?",
                        arguments: [ref.type.rawValue, ref.name, rev])
                }
                for tombstone in outgoing.tombstones where !failed.contains(tombstone.ref) {
                    try db.execute(
                        sql: "DELETE FROM sync_tombstones WHERE RecordType = ? AND SyncId = ? AND DeletedAtUtc = ?",
                        arguments: [tombstone.ref.type.rawValue, tombstone.ref.name, tombstone.deletedAt])
                }
            }
            if !lostConflicts { break }
        }

        try await database.writer.write { db in try Self.setMeta(SyncMeta.initialDone, "1", db) }
        return outcome
    }

    // MARK: Outgoing

    struct Tombstone: Sendable {
        let ref: RecordRef
        /// So a delete re-done meanwhile isn't cleared.
        let deletedAt: String
    }

    struct Outgoing: Sendable {
        var saves: [SyncRecord] = []
        var revs: [RecordRef: Int64] = [:]
        var tombstones: [Tombstone] = []
    }

    /// The records to send now: the outbox (minus held-back completions) and the tombstones.
    private func collect(holdback held: Set<String>) async throws -> Outgoing {
        try await database.writer.write { db in
            var outgoing = Outgoing()
            let queued = try Row.fetchAll(
                db, sql: "SELECT RecordType, SyncId, Rev FROM sync_outbox ORDER BY RecordType, SyncId")
            for row in queued {
                guard let type = RecordType(rawValue: row["RecordType"]) else { continue }
                let ref = RecordRef(type: type, name: row["SyncId"])
                let rev: Int64 = row["Rev"]
                if type == .task && held.contains(ref.name) { continue }
                guard let record = try SyncRecords.load(ref, db) else {
                    // Gone since it was queued (its delete trigger normally clears it).
                    try db.execute(
                        sql: "DELETE FROM sync_outbox WHERE RecordType = ? AND SyncId = ? AND Rev = ?",
                        arguments: [type.rawValue, ref.name, rev])
                    continue
                }
                if type == .taskReminder, let task = record.string("taskSyncId"), held.contains(task) { continue }
                outgoing.revs[ref] = rev
                outgoing.saves.append(record)
            }
            for row in try Row.fetchAll(db, sql: "SELECT RecordType, SyncId, DeletedAtUtc FROM sync_tombstones") {
                guard let type = RecordType(rawValue: row["RecordType"]) else { continue }
                outgoing.tombstones.append(
                    Tombstone(ref: RecordRef(type: type, name: row["SyncId"]), deletedAt: row["DeletedAtUtc"]))
            }
            return outgoing
        }
    }

    /// Marks every local row as changed (first sync, or after a zone reset). Untouched settings
    /// stay out: never written means nothing to send.
    static func queueEverything(_ db: Database) throws {
        try db.execute(
            sql: """
                INSERT INTO sync_outbox (RecordType, SyncId, Rev)
                    SELECT 'BadgerTask', SyncId, 1 FROM tasks WHERE SyncId IS NOT NULL
                    UNION ALL SELECT 'BadgerTaskReminder', SyncId, 1 FROM task_reminders WHERE SyncId IS NOT NULL
                    UNION ALL SELECT 'BadgerHandover', Date, 1 FROM handovers
                    UNION ALL SELECT 'BadgerSettings', 'singleton', 1 FROM sync_meta
                        WHERE Key = 'settings_updated_at_utc'
                ON CONFLICT (RecordType, SyncId) DO NOTHING
                """)
    }

    // MARK: Incoming

    /// Applies one response in one transaction and returns the state to resume from.
    private func absorb(
        _ response: SyncResponse, previousState: String?, into outcome: inout SyncOutcome
    ) async throws -> String? {
        let before = outcome
        let (state, after) = try await database.writer.write { db -> (String?, SyncOutcome) in
            var local = before
            try db.execute(sql: "PRAGMA defer_foreign_keys = ON")
            try Self.setMeta(SyncMeta.applyingRemote, "1", db)
            let order = RecordType.allCases
            let incoming = (response.fetched + response.conflicts).enumerated().sorted {
                let a = order.firstIndex(of: $0.element.type) ?? 0
                let b = order.firstIndex(of: $1.element.type) ?? 0
                return (a, $0.offset) < (b, $1.offset)
            }
            for (_, record) in incoming {
                _ = try Self.applyOne(record, db, &local)
            }
            for ref in response.deleted {
                try Self.applyDelete(ref, db, &local)
            }
            try Self.retryPending(db, &local)
            var state: String?
            if response.zoneReset {
                try Self.deleteMeta(SyncMeta.state, db)
                try Self.queueEverything(db)
            } else {
                state = response.stateSerialization ?? previousState
                if let state { try Self.setMeta(SyncMeta.state, state, db) }
            }
            try Self.deleteMeta(SyncMeta.applyingRemote, db)
            return (state, local)
        }
        outcome = after
        return state
    }

    enum Applied {
        case yes, skipped, staged
    }

    /// Last-write-wins: an inbound record replaces the local row only when it is newer.
    static func applyOne(_ record: SyncRecord, _ db: Database, _ outcome: inout SyncOutcome) throws -> Applied {
        if SyncRecords.stage3Types.contains(record.type) { return .skipped }
        let ref = record.ref
        let stamp = record.updatedAtUtc ?? ""
        // Deleted here and not yet sent: only a change made after the delete brings it back.
        if let deletedAt = try String.fetchOne(
            db, sql: "SELECT DeletedAtUtc FROM sync_tombstones WHERE RecordType = ? AND SyncId = ?",
            arguments: [ref.type.rawValue, ref.name]),
            !isNewer(stamp, than: deletedAt)
        {
            return .skipped
        }
        if let local = try SyncRecords.localUpdatedAt(ref, db), !isNewer(stamp, than: local) {
            return .skipped
        }
        var result = SyncRecords.ApplyResult.ignored
        do {
            try db.inSavepoint {
                result = try SyncRecords.apply(record, db)
                if case .applied = result { return .commit }
                return .rollback
            }
        } catch let error as DatabaseError {
            outcome.problems.append("\(ref.type.rawValue) \(ref.name): \(error.message ?? "\(error)")")
            return .skipped
        }
        switch result {
        case .applied(let changed):
            outcome.record(changed)
            for table in ["sync_outbox", "sync_pending_inbound"] {
                try db.execute(
                    sql: "DELETE FROM \(table) WHERE RecordType = ? AND SyncId = ?",
                    arguments: [ref.type.rawValue, ref.name])
            }
            return .yes
        case .missingParent:
            let payload = String(decoding: try JSONEncoder().encode(record), as: UTF8.self)
            try db.execute(
                sql: """
                    INSERT INTO sync_pending_inbound (RecordType, SyncId, PayloadJson, UpdatedAtUtc) VALUES (?, ?, ?, ?)
                    ON CONFLICT (RecordType, SyncId) DO UPDATE SET PayloadJson = excluded.PayloadJson,
                        UpdatedAtUtc = excluded.UpdatedAtUtc
                    """, arguments: [ref.type.rawValue, ref.name, payload, stamp])
            return .staged
        case .invalid(let message):
            outcome.problems.append(message)
            return .skipped
        case .ignored:
            return .skipped
        }
    }

    /// A delete from another device. A row changed here since (still queued) wins and is sent
    /// again, recreating the record.
    static func applyDelete(_ ref: RecordRef, _ db: Database, _ outcome: inout SyncOutcome) throws {
        try db.execute(
            sql: "DELETE FROM sync_pending_inbound WHERE RecordType = ? AND SyncId = ?",
            arguments: [ref.type.rawValue, ref.name])
        let dirty = try Bool.fetchOne(
            db, sql: "SELECT EXISTS (SELECT 1 FROM sync_outbox WHERE RecordType = ? AND SyncId = ?)",
            arguments: [ref.type.rawValue, ref.name])
        if dirty == true { return }
        if let changed = try SyncRecords.delete(ref, db) { outcome.record(changed) }
    }

    /// Applies staged records whose parent has arrived, until nothing more resolves.
    static func retryPending(_ db: Database, _ outcome: inout SyncOutcome) throws {
        while true {
            var pending: [SyncRecord] = []
            for payload in try String.fetchAll(db, sql: "SELECT PayloadJson FROM sync_pending_inbound") {
                do {
                    pending.append(try JSONDecoder().decode(SyncRecord.self, from: Data(payload.utf8)))
                } catch {
                    outcome.problems.append("Unreadable staged record: \(error)")
                }
            }
            var progress = false
            for record in pending {
                switch try applyOne(record, db, &outcome) {
                case .yes: progress = true
                case .skipped:
                    try db.execute(
                        sql: "DELETE FROM sync_pending_inbound WHERE RecordType = ? AND SyncId = ?",
                        arguments: [record.type.rawValue, record.name])
                case .staged: break
                }
            }
            if !progress { return }
        }
    }

    // MARK: Helpers

    /// Whether `a` is a later instant than `b` (RFC 3339; text order when either doesn't parse).
    static func isNewer(_ a: String, than b: String) -> Bool {
        let style = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
        if let x = try? style.parse(a), let y = try? style.parse(b) { return x > y }
        return a > b
    }

    static func meta(_ key: String, _ db: Database) throws -> String? {
        try String.fetchOne(db, sql: "SELECT Value FROM sync_meta WHERE Key = ?", arguments: [key])
    }

    static func setMeta(_ key: String, _ value: String, _ db: Database) throws {
        try db.execute(
            sql: """
                INSERT INTO sync_meta (Key, Value) VALUES (?, ?)
                ON CONFLICT (Key) DO UPDATE SET Value = excluded.Value
                """, arguments: [key, value])
    }

    static func deleteMeta(_ key: String, _ db: Database) throws {
        try db.execute(sql: "DELETE FROM sync_meta WHERE Key = ?", arguments: [key])
    }
}
