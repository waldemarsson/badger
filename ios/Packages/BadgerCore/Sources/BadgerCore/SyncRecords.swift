import BadgerCloudKit
import Foundation
import GRDB

/// Local rows ↔ CloudKit records, ported from `src-tauri/src/cloud_sync/records.rs`. Integer
/// foreign keys travel as the parent's `SyncId`. A task's `noteSyncId` stays opaque: the note may
/// not have arrived, or may not exist on this device.
enum SyncRecords {
    enum Changed: Sendable {
        case folder, note, task, handover, scratchpad, settings
    }

    enum ApplyResult {
        case applied(Changed)
        /// Its parent (folder or task) hasn't arrived yet: staged in `sync_pending_inbound`.
        case missingParent
        /// Malformed or rejected; skipped and reported.
        case invalid(String)
    }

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
        case .folder: sql = "SELECT UpdatedAtUtc FROM folders WHERE SyncId = ?"
        case .note: sql = "SELECT UpdatedAtUtc FROM notes WHERE SyncId = ?"
        case .scratchpad: sql = "SELECT UpdatedAtUtc FROM scratchpad WHERE id = 1 AND ? = 'singleton'"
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
        case .folder:
            guard
                let row = try Row.fetchOne(
                    db,
                    sql: """
                        SELECT f.Name, p.SyncId AS Parent, f.Position, f.UpdatedAtUtc FROM folders f
                        LEFT JOIN folders p ON p.id = f.ParentId WHERE f.SyncId = ?
                        """, arguments: [ref.name])
            else { return nil }
            put("name", row["Name"] as String)
            put("parentSyncId", row["Parent"] as String?)
            put("position", row["Position"] as Int64)
            put("updatedAtUtc", row["UpdatedAtUtc"] as String?)
        case .note:
            guard
                let row = try Row.fetchOne(
                    db,
                    sql: """
                        SELECT n.Title, n.Body, f.SyncId AS Folder, n.Pinned, n.Position, n.Kind, n.CreatedAt, n.UpdatedAt,
                            n.UpdatedAtUtc
                        FROM notes n LEFT JOIN folders f ON f.id = n.FolderId WHERE n.SyncId = ?
                        """, arguments: [ref.name])
            else { return nil }
            put("title", row["Title"] as String)
            put("body", row["Body"] as String)
            put("folderSyncId", row["Folder"] as String?)
            put("pinned", row["Pinned"] as Int64)
            put("position", row["Position"] as Int64)
            put("kind", row["Kind"] as String)
            put("createdAt", row["CreatedAt"] as String)
            put("updatedAt", row["UpdatedAt"] as String)
            put("updatedAtUtc", row["UpdatedAtUtc"] as String?)
        case .scratchpad:
            guard
                let row = try Row.fetchOne(
                    db,
                    sql: "SELECT Body, Kind, UpdatedAt, UpdatedAtUtc FROM scratchpad WHERE id = 1 AND ? = 'singleton'",
                    arguments: [ref.name])
            else { return nil }
            put("body", row["Body"] as String)
            put("kind", row["Kind"] as String)
            put("updatedAt", row["UpdatedAt"] as String)
            put("updatedAtUtc", row["UpdatedAtUtc"] as String?)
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
        }
        return SyncRecord(type: ref.type, name: ref.name, fields: fields)
    }

    /// Writes an inbound record over the local row (or inserts it). The caller has checked it is
    /// newer and holds the `applying_remote` flag, so the triggers stay quiet.
    static func apply(_ record: SyncRecord, _ db: Database) throws -> ApplyResult {
        let missing = { (key: String) in ApplyResult.invalid("\(record.type.rawValue) is missing \(key)") }
        guard let utc = record.string("updatedAtUtc") else { return missing("updatedAtUtc") }
        /// The local id of the folder with `syncId`; `nil` for the root.
        func folderId(_ syncId: String?) throws -> Int64?? {
            guard let syncId else { return .some(nil) }
            return try Int64.fetchOne(db, sql: "SELECT id FROM folders WHERE SyncId = ?", arguments: [syncId]).map {
                .some($0)
            }
        }
        switch record.type {
        case .folder:
            guard let name = record.string("name") else { return missing("name") }
            guard let position = record.int("position") else { return missing("position") }
            guard let parent = try folderId(record.string("parentSyncId")) else { return .missingParent }
            try db.execute(
                sql: """
                    INSERT INTO folders (ParentId, Name, Position, SyncId, UpdatedAtUtc) VALUES (?, ?, ?, ?, ?)
                    ON CONFLICT (SyncId) DO UPDATE SET ParentId = excluded.ParentId, Name = excluded.Name,
                        Position = excluded.Position, UpdatedAtUtc = excluded.UpdatedAtUtc
                    """, arguments: [parent, name, position, record.name, utc])
            return .applied(.folder)
        case .note:
            guard let title = record.string("title") else { return missing("title") }
            guard let body = record.string("body") else { return missing("body") }
            guard let pinned = record.int("pinned") else { return missing("pinned") }
            guard let position = record.int("position") else { return missing("position") }
            guard let kind = record.string("kind") else { return missing("kind") }
            guard let createdAt = record.string("createdAt") else { return missing("createdAt") }
            guard let updatedAt = record.string("updatedAt") else { return missing("updatedAt") }
            guard let folder = try folderId(record.string("folderSyncId")) else { return .missingParent }
            try db.execute(
                sql: """
                    INSERT INTO notes (FolderId, Title, Body, Pinned, Position, Kind, CreatedAt, UpdatedAt, SyncId,
                        UpdatedAtUtc)
                    VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                    ON CONFLICT (SyncId) DO UPDATE SET FolderId = excluded.FolderId, Title = excluded.Title,
                        Body = excluded.Body, Pinned = excluded.Pinned, Position = excluded.Position, Kind = excluded.Kind,
                        CreatedAt = excluded.CreatedAt, UpdatedAt = excluded.UpdatedAt, UpdatedAtUtc = excluded.UpdatedAtUtc
                    """,
                arguments: [folder, title, body, pinned, position, kind, createdAt, updatedAt, record.name, utc])
            if let id = try Int64.fetchOne(db, sql: "SELECT id FROM notes WHERE SyncId = ?", arguments: [record.name]) {
                try NoteRepository.index(id, db)
            }
            return .applied(.note)
        case .scratchpad:
            guard record.name == BadgerCloudKit.singletonName else {
                return .invalid("Unknown scratchpad record \(record.name)")
            }
            guard let body = record.string("body") else { return missing("body") }
            guard let kind = record.string("kind") else { return missing("kind") }
            guard let updatedAt = record.string("updatedAt") else { return missing("updatedAt") }
            try db.execute(
                sql: """
                    INSERT INTO scratchpad (id, Body, Kind, UpdatedAt, UpdatedAtUtc) VALUES (1, ?, ?, ?, ?)
                    ON CONFLICT (id) DO UPDATE SET Body = excluded.Body, Kind = excluded.Kind,
                        UpdatedAt = excluded.UpdatedAt, UpdatedAtUtc = excluded.UpdatedAtUtc
                    """, arguments: [body, kind, updatedAt, utc])
            return .applied(.scratchpad)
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
        }
    }

    /// Deletes the local row for a record deleted elsewhere. Reminders follow the task's cascade;
    /// a folder's notes and subfolders move to the root (`ON DELETE SET NULL`); tasks linking a
    /// deleted note are unlinked quietly, as on the Mac.
    static func delete(_ ref: RecordRef, _ db: Database) throws -> Changed? {
        let sql: String
        let changed: Changed
        switch ref.type {
        case .folder:
            sql = "DELETE FROM folders WHERE SyncId = ?"
            changed = .folder
        case .note:
            guard let id = try Int64.fetchOne(db, sql: "SELECT id FROM notes WHERE SyncId = ?", arguments: [ref.name])
            else { return nil }
            try db.execute(sql: "DELETE FROM notes_fts WHERE rowid = ?", arguments: [id])
            try db.execute(sql: "UPDATE tasks SET NoteSyncId = NULL WHERE NoteSyncId = ?", arguments: [ref.name])
            sql = "DELETE FROM notes WHERE SyncId = ?"
            changed = .note
        case .scratchpad:
            sql = "DELETE FROM scratchpad WHERE id = 1 AND ? = 'singleton'"
            changed = .scratchpad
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
        case .settings:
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
