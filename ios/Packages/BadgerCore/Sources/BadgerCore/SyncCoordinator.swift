import BadgerCloudKit
import Foundation
import GRDB

/// What one sync pass did.
public struct SyncOutcome: Equatable, Sendable {
    /// Inbound changes touched these, so their screens (and notifications) need a refresh.
    public var tasks = false
    public var handovers = false
    public var settings = false
    public var folders = false
    public var notes = false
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
        case .folder: folders = true
        case .note: notes = true
        }
    }
}

/// Runs iCloud Sync passes over a `CloudKitTransport`, with the Mac's rules
/// (`src-tauri/src/cloud_sync/engine.rs`, `runner.rs`): fetch everything new and apply it
/// last-write-wins on `updatedAtUtc`, then send the outbox and tombstones, re-sending saves that
/// lost a `serverRecordChanged` conflict to an older copy (up to three sends). Tasks completed
/// within the Undo window, and their reminders, wait for a later pass. Notes whose titles clash
/// after offline edits, and folders left in a cycle or with clashing sibling names, are repaired
/// as local edits that sync back (`engine.rs`). Only one pass runs at a time: the transport keeps
/// per-call state, so overlapping calls would drop each other's fetched records.
public actor SyncCoordinator {
    /// Guards against a transport that keeps saying "more coming".
    static let maxFetchRounds = 10_000
    /// Sends per pass: the first, and re-sends of saves that lost a conflict to an older copy.
    static let maxSendRounds = 3
    /// The longest an open app goes without a pass, as silent pushes aren't guaranteed.
    static let fallbackInterval: TimeInterval = 5 * 60

    let database: BadgerDatabase
    let transport: any CloudKitTransport
    let holdback: CompletionHoldback
    let clock: any BadgerClock
    /// Calls to `syncOnce` not yet returned.
    private(set) var callers = 0
    public var isSyncing: Bool { callers > 0 }
    /// The newest pass: running, or waiting for the one before it.
    private var latest: Task<SyncOutcome, any Error>?
    /// `latest` hasn't started, so a new call can share it.
    private var latestIsWaiting = false
    /// When the last pass ended and whether it threw.
    private var lastPass: (ended: Date, failed: Bool)?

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

    /// Runs a pass that starts after this call, so it sends every write made before it. Calls
    /// arriving while a pass runs share the one that follows it, and its outcome or error.
    @discardableResult
    public func syncOnce() async throws -> SyncOutcome {
        callers += 1
        defer { callers -= 1 }
        if latestIsWaiting, let latest { return try await latest.value }
        let previous = latest
        let pass = Task {
            _ = await previous?.result
            latestIsWaiting = false
            return try await recordedPass()
        }
        latest = pass
        latestIsWaiting = true
        return try await pass.value
    }

    /// Whether a periodic tick needs a pass: none yet, the last one failed or is
    /// `fallbackInterval` old, or local changes are waiting to be sent.
    public func isPassDue() async -> Bool {
        guard let lastPass, !lastPass.failed,
            clock.now().timeIntervalSince(lastPass.ended) < Self.fallbackInterval
        else { return true }
        let waiting = try? await database.writer.read { db in
            try Bool.fetchOne(
                db, sql: "SELECT EXISTS (SELECT 1 FROM sync_outbox) OR EXISTS (SELECT 1 FROM sync_tombstones)")
        }
        return waiting ?? true
    }

    /// One pass, recording when it last succeeded (`last_sync_at_utc`) and what last went wrong
    /// (`last_error`), in iPhone wording.
    private func recordedPass() async throws -> SyncOutcome {
        do {
            let outcome = try await runPass()
            let now = utcStamp(clock.now())
            try await database.writer.write { db in
                try Self.setMeta(SyncMeta.lastSync, now, db)
                try Self.deleteMeta(SyncMeta.lastErrorOffline, db)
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
            lastPass = (clock.now(), false)
            return outcome
        } catch {
            lastPass = (clock.now(), true)
            let message = SettingsRepository.message(for: error)
            let offline = if case TransportError.offline = error { true } else { false }
            try? await database.writer.write { db in
                try Self.setMeta(SyncMeta.lastError, message, db)
                if offline {
                    try Self.setMeta(SyncMeta.lastErrorOffline, "true", db)
                } else {
                    try Self.deleteMeta(SyncMeta.lastErrorOffline, db)
                }
            }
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
                    SELECT 'BadgerFolder', SyncId, 1 FROM folders WHERE SyncId IS NOT NULL
                    UNION ALL SELECT 'BadgerNote', SyncId, 1 FROM notes WHERE SyncId IS NOT NULL
                    UNION ALL SELECT 'BadgerTask', SyncId, 1 FROM tasks WHERE SyncId IS NOT NULL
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
        let now = clock.now()
        let (state, after) = try await database.writer.write { db -> (String?, SyncOutcome) in
            var local = before
            local.folders = false
            try db.execute(sql: "PRAGMA defer_foreign_keys = ON")
            try Self.setMeta(SyncMeta.applyingRemote, "1", db)
            let order = RecordType.allCases
            let incoming = (response.fetched + response.conflicts).enumerated().sorted {
                let a = order.firstIndex(of: $0.element.type) ?? 0
                let b = order.firstIndex(of: $1.element.type) ?? 0
                return (a, $0.offset) < (b, $1.offset)
            }
            for (_, record) in incoming {
                _ = try Self.applyOne(record, db, &local, now: now)
            }
            for ref in response.deleted {
                try Self.applyDelete(ref, db, &local)
            }
            try Self.retryPending(db, &local, now: now)
            var state: String?
            if response.zoneReset {
                try Self.deleteMeta(SyncMeta.state, db)
                try Self.queueEverything(db)
            } else {
                state = response.stateSerialization ?? previousState
                if let state { try Self.setMeta(SyncMeta.state, state, db) }
            }
            try Self.deleteMeta(SyncMeta.applyingRemote, db)
            // Repairs are local edits: the triggers stamp and queue them.
            if local.folders { try Self.repairFolders(db, now: now) }
            local.folders = local.folders || before.folders
            return (state, local)
        }
        outcome = after
        return state
    }

    enum Applied {
        case yes, skipped, staged
    }

    /// Last-write-wins: an inbound record replaces the local row only when it is newer.
    static func applyOne(_ record: SyncRecord, _ db: Database, _ outcome: inout SyncOutcome, now: Date) throws
        -> Applied
    {
        var record = record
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
        let renamed = record.type == .note ? try resolveTitleClash(&record, db, &outcome, now: now) : false
        var result = SyncRecords.ApplyResult.invalid("\(ref.type.rawValue) \(ref.name) wasn't applied")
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
            if renamed { try markChanged(ref, stamp: stampAfter(stamp, now: now), db) }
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
    static func retryPending(_ db: Database, _ outcome: inout SyncOutcome, now: Date) throws {
        while true {
            var pending: [SyncRecord] = []
            for payload in try String.fetchAll(db, sql: "SELECT PayloadJson FROM sync_pending_inbound") {
                do {
                    pending.append(try JSONDecoder().decode(SyncRecord.self, from: Data(payload.utf8)))
                } catch {
                    outcome.problems.append("Unreadable staged record: \(error)")
                }
            }
            let order = RecordType.allCases
            pending.sort { (order.firstIndex(of: $0.type) ?? 0) < (order.firstIndex(of: $1.type) ?? 0) }
            var progress = false
            for record in pending {
                switch try applyOne(record, db, &outcome, now: now) {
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

    // MARK: Repairs

    /// Two devices created notes with the same title (case-insensitively) while offline: the
    /// older of the two gets `(2)`. Returns whether that was the incoming one.
    static func resolveTitleClash(_ record: inout SyncRecord, _ db: Database, _ outcome: inout SyncOutcome, now: Date)
        throws -> Bool
    {
        guard let title = record.string("title") else { return false }
        let others = try Row.fetchAll(
            db, sql: "SELECT id, Title, UpdatedAtUtc FROM notes WHERE SyncId IS NOT ?", arguments: [record.name])
        let lower = title.lowercased()
        guard let clash = others.first(where: { ($0["Title"] as String).lowercased() == lower }) else { return false }
        var taken = Set(others.map { ($0["Title"] as String).lowercased() })
        taken.insert(lower)
        let incomingStamp = record.updatedAtUtc ?? ""
        if isNewer(incomingStamp, than: clash["UpdatedAtUtc"] ?? "") {
            let clashId: Int64 = clash["id"]
            let stamp = stampAfter(incomingStamp, now: now)
            try db.execute(
                sql: "UPDATE notes SET Title = ?, UpdatedAtUtc = ? WHERE id = ?",
                arguments: [NoteRepository.freeTitle(clash["Title"], taken: taken), stamp, clashId])
            try NoteRepository.index(clashId, db)
            if let syncId = try String.fetchOne(db, sql: "SELECT SyncId FROM notes WHERE id = ?", arguments: [clashId])
            {
                try markChanged(RecordRef(type: .note, name: syncId), stamp: stamp, db)
            }
            outcome.notes = true
            return false
        }
        record.fields["title"] = .string(NoteRepository.freeTitle(title, taken: taken))
        return true
    }

    /// Stamps a row and queues it, for inbound-pass edits the (silenced) triggers can't see.
    static func markChanged(_ ref: RecordRef, stamp: String, _ db: Database) throws {
        if ref.type == .note {
            try db.execute(sql: "UPDATE notes SET UpdatedAtUtc = ? WHERE SyncId = ?", arguments: [stamp, ref.name])
        }
        try db.execute(
            sql: """
                INSERT INTO sync_outbox (RecordType, SyncId, Rev) VALUES (?, ?, 1)
                ON CONFLICT (RecordType, SyncId) DO UPDATE SET Rev = Rev + 1
                """, arguments: [ref.type.rawValue, ref.name])
    }

    /// After inbound folder changes: breaks parent cycles (the older folder of a cycle moves to
    /// the root) and makes sibling names unique (older duplicates get ` 2`, ` 3`, …).
    static func repairFolders(_ db: Database, now: Date) throws {
        let latest = try String.fetchOne(db, sql: "SELECT MAX(UpdatedAtUtc) FROM folders") ?? ""
        let stamp = stampAfter(latest, now: now)
        struct Row3 {
            let id: Int64
            let parent: Int64?
            let name: String
            let utc: String
        }
        func load() throws -> [Row3] {
            try Row.fetchAll(db, sql: "SELECT id, ParentId, Name, UpdatedAtUtc FROM folders").map {
                Row3(id: $0["id"], parent: $0["ParentId"], name: $0["Name"], utc: $0["UpdatedAtUtc"] ?? "")
            }
        }
        /// Older first; ties by id.
        func older(_ a: Row3, _ b: Row3) -> Bool {
            if isNewer(b.utc, than: a.utc) { return true }
            if isNewer(a.utc, than: b.utc) { return false }
            return a.id < b.id
        }
        while true {
            let folders = try load()
            let byId = Dictionary(folders.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            var cycle: [Row3]?
            for folder in folders where cycle == nil {
                var path = [folder]
                var current = folder.parent
                while let id = current, path.count <= folders.count {
                    if id == folder.id {
                        cycle = path
                        break
                    }
                    guard let next = byId[id], !path.contains(where: { $0.id == id }) else { break }
                    path.append(next)
                    current = next.parent
                }
            }
            guard let cycle, let oldest = cycle.min(by: older) else { break }
            try db.execute(
                sql: "UPDATE folders SET ParentId = NULL, UpdatedAtUtc = ? WHERE id = ?", arguments: [stamp, oldest.id])
        }
        let siblings = Dictionary(grouping: try load(), by: \.parent)
        for group in siblings.values {
            var taken = Set(group.map { $0.name.lowercased() })
            var kept = Set<String>()
            // Newest first: it keeps the name.
            for folder in group.sorted(by: { older($1, $0) }) {
                if kept.insert(folder.name.lowercased()).inserted { continue }
                let name = FolderRepository.firstFreeName(folder.name, taken: taken)
                taken.insert(name.lowercased())
                kept.insert(name.lowercased())
                try db.execute(
                    sql: "UPDATE folders SET Name = ?, UpdatedAtUtc = ? WHERE id = ?",
                    arguments: [name, stamp, folder.id])
            }
        }
    }

    /// Now, or 1 ms after `latest` when that is later (another device's clock ahead of this one).
    static func stampAfter(_ latest: String, now: Date) -> String {
        let style = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
        guard let parsed = try? style.parse(latest) else { return utcStamp(now) }
        // 1.5 ms: `utcStamp` truncates to whole milliseconds.
        return utcStamp(max(now, parsed.addingTimeInterval(0.0015)))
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
