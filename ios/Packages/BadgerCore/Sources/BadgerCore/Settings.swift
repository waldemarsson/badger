import BadgerCloudKit
import Foundation
import GRDB

public enum Theme: String, CaseIterable, Sendable {
    case system, light, dark

    public var label: String { rawValue.capitalized }
}

/// What the Settings screen shows about iCloud Sync (Mac `CloudSyncStatus`).
public struct CloudSyncStatus: Equatable, Sendable {
    public var enabled: Bool
    public var syncing: Bool
    /// RFC 3339 UTC.
    public var lastSyncAt: String?
    public var error: String?

    public init(enabled: Bool, syncing: Bool = false, lastSyncAt: String? = nil, error: String? = nil) {
        self.enabled = enabled
        self.syncing = syncing
        self.lastSyncAt = lastSyncAt
        self.error = error
    }

    /// `Off`, `Syncing…`, `Synced` or `Needs attention` (Mac `cloudSyncLabel`).
    public var label: String {
        if !enabled { return "Off" }
        if syncing || (error == nil && lastSyncAt == nil) { return "Syncing…" }
        return error == nil ? "Synced" : "Needs attention"
    }
}

/// Synced settings (`theme`, `daily_target`) and the local-only iCloud Sync switch, ported from the
/// Mac (`src-tauri/src/app_settings.rs`, `src/lib/today.ts`).
public struct SettingsRepository: Sendable {
    public static let defaultTheme = Theme.system
    public static let defaultDailyTarget = 8.0
    public static let dailyTargetError = "Daily target must be between 0 and 24 hours"
    static let themeKey = "theme"
    static let dailyTargetKey = "daily_target"
    /// Local to this device; not a synced setting.
    static let cloudSyncKey = "cloud_sync_enabled"
    /// Local to this device, like the notifications they schedule; not synced settings.
    static func dailyNotificationKeys(_ kind: DailyNotification) -> (isOn: String, time: String) {
        switch kind {
        case .morningDigest: ("morning_digest_enabled", "morning_digest_time")
        case .handoverReminder: ("handover_reminder_enabled", "handover_reminder_time")
        }
    }

    let database: BadgerDatabase

    public init(database: BadgerDatabase) {
        self.database = database
    }

    public func theme() throws -> Theme {
        try value(Self.themeKey).flatMap(Theme.init(rawValue:)) ?? Self.defaultTheme
    }

    public func setTheme(_ theme: Theme) throws {
        try setValue(Self.themeKey, theme.rawValue)
    }

    /// The daily hours target, 8 when unset or invalid; 0 means off.
    public func dailyTarget() throws -> Double {
        guard let raw = try value(Self.dailyTargetKey),
            let target = Double(raw.trimmingCharacters(in: .whitespaces)), Self.isValidDailyTarget(target)
        else { return Self.defaultDailyTarget }
        return target
    }

    public func setDailyTarget(_ target: Double) throws {
        guard Self.isValidDailyTarget(target) else { throw BadgerError(Self.dailyTargetError) }
        try setValue(Self.dailyTargetKey, Self.format(target))
    }

    public func isCloudSyncEnabled() throws -> Bool {
        try value(Self.cloudSyncKey) == "true"
    }

    /// Turning sync off keeps `ck_state`, so turning it on again resumes; it clears the last error.
    public func setCloudSyncEnabled(_ enabled: Bool) throws {
        try setValue(Self.cloudSyncKey, enabled ? "true" : "false")
        if !enabled {
            try database.writer.write { db in
                try db.execute(sql: "DELETE FROM sync_meta WHERE Key = ?", arguments: [SyncMeta.lastError])
            }
        }
    }

    /// Off, at its default time, until changed.
    public func dailyNotification(_ kind: DailyNotification) throws -> DailyNotificationSetting {
        let keys = Self.dailyNotificationKeys(kind)
        return DailyNotificationSetting(
            isOn: try value(keys.isOn) == "true",
            time: try value(keys.time).flatMap(TimeOfDay.init) ?? kind.defaultTime)
    }

    public func setDailyNotification(_ kind: DailyNotification, _ setting: DailyNotificationSetting) throws {
        let keys = Self.dailyNotificationKeys(kind)
        try setValue(keys.isOn, setting.isOn ? "true" : "false")
        try setValue(keys.time, setting.time.description)
    }

    public func syncStatus(syncing: Bool = false) throws -> CloudSyncStatus {
        let enabled = try isCloudSyncEnabled()
        return try database.writer.read { db in
            let meta = { (key: String) in
                try String.fetchOne(db, sql: "SELECT Value FROM sync_meta WHERE Key = ?", arguments: [key])
            }
            return CloudSyncStatus(
                enabled: enabled, syncing: syncing, lastSyncAt: try meta(SyncMeta.lastSync),
                error: try meta(SyncMeta.lastError))
        }
    }

    // MARK: Pure helpers

    public static func isValidDailyTarget(_ target: Double) -> Bool {
        target.isFinite && (0...24).contains(target)
    }

    /// Parses the Settings target field (`7.5` or `7,5`); 0 turns the target off.
    public static func parseDailyTarget(_ input: String) -> Result<Double, BadgerError> {
        let value = input.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: ".")
        if value.isEmpty { return .failure(BadgerError("Daily target is required")) }
        let pattern = /^-?(\d+(\.\d+)?|\.\d+)$/
        guard value.wholeMatch(of: pattern) != nil, let target = Double(value) else {
            return .failure(BadgerError("Daily target must be a number, e.g. 7.5"))
        }
        if target < 0 || target > 24 { return .failure(BadgerError(dailyTargetError)) }
        return .success(target)
    }

    /// Hours without trailing zeros (`8`, `7.5`), as the Mac stores and shows them.
    public static func format(_ hours: Double) -> String {
        hours == hours.rounded() ? String(Int(hours)) : String(hours)
    }

    /// Why iCloud Sync can't be used on this iPhone, `nil` when it can.
    public static func accountProblem(_ status: AccountStatus) -> String? {
        switch status {
        case .available: nil
        case .noAccount: "Sign in to iCloud in Settings to use iCloud Sync"
        case .restricted: "iCloud is restricted on this iPhone"
        case .temporarilyUnavailable: "iCloud is temporarily unavailable; try again later"
        case .missingEntitlement: "iCloud Sync needs a signed Badger build (this build has no iCloud entitlement)"
        case .couldNotDetermine: "iCloud account status could not be determined"
        }
    }

    /// A sync failure in iPhone wording (the transport's own copy names the Mac).
    public static func message(for error: any Error) -> String {
        if case TransportError.unavailable(let status) = error, let problem = accountProblem(status) {
            return problem
        }
        return "\(error)"
    }

    private func value(_ key: String) throws -> String? {
        try database.writer.read { db in
            try String.fetchOne(db, sql: "SELECT Value FROM app_settings WHERE Key = ?", arguments: [key])
        }
    }

    private func setValue(_ key: String, _ value: String) throws {
        try database.writer.write { db in
            try db.execute(
                sql: """
                    INSERT INTO app_settings (Key, Value) VALUES (?, ?)
                    ON CONFLICT(Key) DO UPDATE SET Value = excluded.Value
                    """, arguments: [key, value])
        }
    }
}
