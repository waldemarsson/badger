import BadgerCloudKit
import Foundation
import GRDB

/// Local rows ↔ CloudKit records, ported from `src-tauri/src/cloud_sync/records.rs`. Integer
/// foreign keys travel as the parent's `SyncId`. Stage 3 record types (folders, notes,
/// scratchpad) have no tables here yet and are ignored.
enum SyncRecords {
    enum Changed: Sendable {
        case task, handover, settings
    }

    enum ApplyResult {
        case applied(Changed)
        /// Its parent task hasn't arrived yet: staged in `sync_pending_inbound`.
        case missingParent
        /// Malformed or rejected; skipped and reported.
        case invalid(String)
        /// A record type this app doesn't store yet.
        case ignored
    }

    static let stage3Types: Set<RecordType> = [.folder, .note, .scratchpad]

    /// The record's `UpdatedAtUtc` as stored here, `nil` when the row doesn't exist (or settings
    /// were never written).
    static func localUpdatedAt(_ ref: RecordRef, _ db: Database) throws -> String? {
        let sql: String
        switch ref.type {
        case .task: sql = "SELECT UpdatedAtUtc FROM tasks WHERE SyncId = ?"
        case .taskReminder: sql = "SELECT UpdatedAtUtc FROM task_reminders WHERE SyncId = ?"
        case .handover: sql = "SELECT UpdatedAtUtc FROM handovers WHERE Date = ?"
        case .settings:
            guard ref.name == BadgerCloudKit.singletonName else { return nil }
            sql = "SELECT Value FROM sync_meta WHERE Key = '\(SyncMeta.settingsUpdatedAt)'"
            return try String.fetchOne(db, sql: sql)
        case .folder, .note, .scratchpad: return nil
        }
        return try String.fetchOne(db, sql: sql, arguments: [ref.name])
    }

    /// The record for a local row, `nil` when it no longer exists (or untouched settings, which
    /// are never sent).
    static func load(_ ref: RecordRef, _ db: Database) throws -> SyncRecord? {
        var fields: [String: FieldValue] = [:]
        func put(_ key: String, _ value: String?) {
            if let value { fields[key] = .string(value) }
        }
        func put(_ key: String, _ value: Int64?) {
            if let value { fields[key] = .int(value) }
        }
        switch ref.type {
        case .task:
            guard
                let row = try Row.fetchOne(
                    db,
                    sql: """
                        SELECT Title, Notes, Done, CompletedAt, DueDate, DueTime, Repeat, Weekdays, MonthDay, NoteSyncId,
                            CreatedAt, UpdatedAt, UpdatedAtUtc
                        FROM tasks WHERE SyncId = ?
                        """, arguments: [ref.name])
            else { return nil }
            put("title", row["Title"] as String)
            put("notes", row["Notes"] as String?)
            put("done", row["Done"] as Int64)
            put("completedAt", row["CompletedAt"] as String?)
            put("dueDate", row["DueDate"] as String?)
            put("dueTime", row["DueTime"] as String?)
            put("repeatRule", row["Repeat"] as String)
            put("weekdays", row["Weekdays"] as String)
            put("monthDay", row["MonthDay"] as Int64?)
            put("noteSyncId", row["NoteSyncId"] as String?)
            put("createdAt", row["CreatedAt"] as String)
            put("updatedAt", row["UpdatedAt"] as String)
            put("updatedAtUtc", row["UpdatedAtUtc"] as String?)
        case .taskReminder:
            guard
                let row = try Row.fetchOne(
                    db,
                    sql: """
                        SELECT t.SyncId AS Task, r.OffsetMinutes, r.At, r.State, r.SnoozedUntil, r.FiredFor, r.CreatedAt,
                            r.UpdatedAtUtc
                        FROM task_reminders r JOIN tasks t ON t.id = r.TaskId WHERE r.SyncId = ?
                        """, arguments: [ref.name])
            else { return nil }
            put("taskSyncId", row["Task"] as String?)
            put("offsetMinutes", row["OffsetMinutes"] as Int64?)
            put("at", row["At"] as String?)
            put("state", row["State"] as String)
            put("snoozedUntil", row["SnoozedUntil"] as String?)
            put("firedFor", row["FiredFor"] as String?)
            put("createdAt", row["CreatedAt"] as String)
            put("updatedAtUtc", row["UpdatedAtUtc"] as String?)
        case .handover:
            guard
                let row = try Row.fetchOne(
                    db,
                    sql:
                        "SELECT Date, Body, DismissedAt, CreatedAt, UpdatedAt, UpdatedAtUtc FROM handovers WHERE Date = ?",
                    arguments: [ref.name])
            else { return nil }
            put("date", row["Date"] as String)
            put("body", row["Body"] as String)
            put("dismissedAt", row["DismissedAt"] as String?)
            put("createdAt", row["CreatedAt"] as String)
            put("updatedAt", row["UpdatedAt"] as String)
            put("updatedAtUtc", row["UpdatedAtUtc"] as String?)
        case .settings:
            guard let stamp = try localUpdatedAt(ref, db) else { return nil }
            let value = { (key: String) in
                try String.fetchOne(db, sql: "SELECT Value FROM app_settings WHERE Key = ?", arguments: [key])
            }
            let theme = try value(SettingsRepository.themeKey).flatMap(Theme.init(rawValue:)) ?? .system
            let target =
                try value(SettingsRepository.dailyTargetKey).flatMap(Double.init)
                .flatMap { SettingsRepository.isValidDailyTarget($0) ? $0 : nil }
                ?? SettingsRepository.defaultDailyTarget
            fields["theme"] = .string(theme.rawValue)
            fields["dailyTarget"] = .double(target)
            fields["updatedAtUtc"] = .string(stamp)
        case .folder, .note, .scratchpad:
            return nil
        }
        return SyncRecord(type: ref.type, name: ref.name, fields: fields)
    }

    /// Writes an inbound record over the local row (or inserts it). The caller has checked it is
    /// newer and holds the `applying_remote` flag, so the triggers stay quiet.
    static func apply(_ record: SyncRecord, _ db: Database) throws -> ApplyResult {
        if stage3Types.contains(record.type) { return .ignored }
        let missing = { (key: String) in ApplyResult.invalid("\(record.type.rawValue) is missing \(key)") }
        guard let utc = record.string("updatedAtUtc") else { return missing("updatedAtUtc") }
        switch record.type {
        case .task:
            guard let title = record.string("title") else { return missing("title") }
            guard let done = record.int("done") else { return missing("done") }
            guard let repeatRule = record.string("repeatRule") else { return missing("repeatRule") }
            guard let weekdays = record.string("weekdays") else { return missing("weekdays") }
            guard let createdAt = record.string("createdAt") else { return missing("createdAt") }
            guard let updatedAt = record.string("updatedAt") else { return missing("updatedAt") }
            try db.execute(
                sql: """
                    INSERT INTO tasks (Title, Notes, Done, CompletedAt, DueDate, DueTime, Repeat, Weekdays, MonthDay,
                        NoteSyncId, CreatedAt, UpdatedAt, SyncId, UpdatedAtUtc)
                    VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                    ON CONFLICT (SyncId) DO UPDATE SET Title = excluded.Title, Notes = excluded.Notes,
                        Done = excluded.Done, CompletedAt = excluded.CompletedAt, DueDate = excluded.DueDate,
                        DueTime = excluded.DueTime, Repeat = excluded.Repeat, Weekdays = excluded.Weekdays,
                        MonthDay = excluded.MonthDay, NoteSyncId = excluded.NoteSyncId, CreatedAt = excluded.CreatedAt,
                        UpdatedAt = excluded.UpdatedAt, UpdatedAtUtc = excluded.UpdatedAtUtc
                    """,
                arguments: [
                    title, record.string("notes"), done, record.string("completedAt"), record.string("dueDate"),
                    record.string("dueTime"), repeatRule, weekdays, record.int("monthDay"), record.string("noteSyncId"),
                    createdAt, updatedAt, record.name, utc,
                ])
            return .applied(.task)
        case .taskReminder:
            guard let taskSyncId = record.string("taskSyncId") else { return missing("taskSyncId") }
            guard let state = record.string("state") else { return missing("state") }
            guard let createdAt = record.string("createdAt") else { return missing("createdAt") }
            guard
                let taskId = try Int64.fetchOne(
                    db, sql: "SELECT id FROM tasks WHERE SyncId = ?", arguments: [taskSyncId])
            else { return .missingParent }
            try db.execute(
                sql: """
                    INSERT INTO task_reminders (TaskId, OffsetMinutes, At, State, SnoozedUntil, FiredFor, CreatedAt, SyncId,
                        UpdatedAtUtc)
                    VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
                    ON CONFLICT (SyncId) DO UPDATE SET TaskId = excluded.TaskId, OffsetMinutes = excluded.OffsetMinutes,
                        At = excluded.At, State = excluded.State, SnoozedUntil = excluded.SnoozedUntil,
                        FiredFor = excluded.FiredFor, CreatedAt = excluded.CreatedAt, UpdatedAtUtc = excluded.UpdatedAtUtc
                    """,
                arguments: [
                    taskId, record.int("offsetMinutes"), record.string("at"), state, record.string("snoozedUntil"),
                    record.string("firedFor"), createdAt, record.name, utc,
                ])
            return .applied(.task)
        case .handover:
            guard let body = record.string("body") else { return missing("body") }
            guard let createdAt = record.string("createdAt") else { return missing("createdAt") }
            guard let updatedAt = record.string("updatedAt") else { return missing("updatedAt") }
            try db.execute(
                sql: """
                    INSERT INTO handovers (Date, Body, DismissedAt, CreatedAt, UpdatedAt, UpdatedAtUtc)
                    VALUES (?, ?, ?, ?, ?, ?)
                    ON CONFLICT (Date) DO UPDATE SET Body = excluded.Body, DismissedAt = excluded.DismissedAt,
                        CreatedAt = excluded.CreatedAt, UpdatedAt = excluded.UpdatedAt, UpdatedAtUtc = excluded.UpdatedAtUtc
                    """, arguments: [record.name, body, record.string("dismissedAt"), createdAt, updatedAt, utc])
            return .applied(.handover)
        case .settings:
            guard let themeName = record.string("theme") else { return missing("theme") }
            guard let target = record.double("dailyTarget") else { return missing("dailyTarget") }
            guard let theme = Theme(rawValue: themeName), SettingsRepository.isValidDailyTarget(target) else {
                return .invalid("Invalid settings: \(themeName), \(target)")
            }
            for (key, value) in [
                (SettingsRepository.themeKey, theme.rawValue),
                (SettingsRepository.dailyTargetKey, SettingsRepository.format(target)),
            ] {
                try db.execute(
                    sql: """
                        INSERT INTO app_settings (Key, Value) VALUES (?, ?)
                        ON CONFLICT (Key) DO UPDATE SET Value = excluded.Value
                        """, arguments: [key, value])
            }
            try db.execute(
                sql: """
                    INSERT INTO sync_meta (Key, Value) VALUES (?, ?)
                    ON CONFLICT (Key) DO UPDATE SET Value = excluded.Value
                    """, arguments: [SyncMeta.settingsUpdatedAt, utc])
            return .applied(.settings)
        case .folder, .note, .scratchpad:
            return .ignored
        }
    }

    /// Deletes the local row for a record deleted elsewhere; reminders follow the task's cascade.
    static func delete(_ ref: RecordRef, _ db: Database) throws -> Changed? {
        let sql: String
        let changed: Changed
        switch ref.type {
        case .task:
            sql = "DELETE FROM tasks WHERE SyncId = ?"
            changed = .task
        case .taskReminder:
            sql = "DELETE FROM task_reminders WHERE SyncId = ?"
            changed = .task
        case .handover:
            sql = "DELETE FROM handovers WHERE Date = ?"
            changed = .handover
        // Settings always exist; a deleted record leaves them as they are.
        case .settings, .folder, .note, .scratchpad:
            return nil
        }
        try db.execute(sql: sql, arguments: [ref.name])
        return db.changesCount > 0 ? changed : nil
    }
}

extension SyncRecord {
    func string(_ key: String) -> String? {
        if case .string(let value) = fields[key] { return value }
        return nil
    }

    func int(_ key: String) -> Int64? {
        if case .int(let value) = fields[key] { return value }
        return nil
    }

    func double(_ key: String) -> Double? {
        switch fields[key] {
        case .double(let value): value
        case .int(let value): Double(value)
        default: nil
        }
    }
}
