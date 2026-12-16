import Foundation
import GRDB

/// A notes folder. Folders form a tree via `parentId` (root = `nil`).
public struct Folder: Identifiable, Equatable, Sendable {
    public var id: Int64
    public var syncId: String
    public var parentId: Int64?
    public var name: String
    /// Manual order among its siblings (shown `position`, then id).
    public var position: Int64
}

/// Note folders, ported from `src-tauri/src/commands/folders.rs`. Names are unique among
/// siblings case-insensitively; moves and deletes never fail on a clash but suffix the moved
/// folder (` 2`, ` 3`, …) instead.
public struct FolderRepository: Sendable {
    public static let maxNameCharacters = 100
    public static let newFolderName = "New folder"
    /// `app_settings` key of the expanded folder ids (a JSON array; local, never synced).
    static let expandedKey = "expanded_note_folders"

    let database: BadgerDatabase

    public init(database: BadgerDatabase) {
        self.database = database
    }

    /// All folders in manual order (`Position`, then id).
    public func list() throws -> [Folder] {
        try database.writer.read { db in try Self.fetchAll(db) }
    }

    /// Creates a folder at the end of `parentId`. A given name is validated and must be free
    /// among its siblings; `nil` picks the first free `New folder[ n]`.
    @discardableResult
    public func create(name: String? = nil, parentId: Int64? = nil) throws -> Folder {
        let name = try name.map(Self.cleanName)
        return try database.writer.write { db in
            try Self.ensureExists(parentId, db)
            let taken = try Self.siblingNames(parentId, except: nil, db)
            let chosen: String
            if let name {
                if taken.contains(name.lowercased()) { throw Self.duplicate(name) }
                chosen = name
            } else {
                chosen = Self.firstFreeName(Self.newFolderName, taken: taken)
            }
            try db.execute(
                sql: """
                    INSERT INTO folders (ParentId, Name, Position)
                    VALUES (?, ?, (SELECT COALESCE(MAX(Position) + 1, 0) FROM folders WHERE ParentId IS ?))
                    """, arguments: [parentId, chosen, parentId])
            return try Self.fetch(db.lastInsertedRowID, db)
        }
    }

    /// Renames a folder; the name must be free among its siblings (its own case change is fine).
    @discardableResult
    public func rename(id: Int64, to name: String) throws -> Folder {
        let name = try Self.cleanName(name)
        return try database.writer.write { db in
            let folder = try Self.fetch(id, db)
            if try Self.siblingNames(folder.parentId, except: id, db).contains(name.lowercased()) {
                throw Self.duplicate(name)
            }
            try db.execute(sql: "UPDATE folders SET Name = ? WHERE id = ?", arguments: [name, id])
            return try Self.fetch(id, db)
        }
    }

    /// Moves a folder under `parentId` at `index` among its new siblings (clamped; `nil`: the
    /// end), renumbering them. Moving into itself or a descendant is refused; a name clash gets
    /// the first free ` 2`, ` 3`, … suffix. The same parent without an index is a no-op.
    @discardableResult
    public func move(id: Int64, toParent parentId: Int64?, index: Int? = nil) throws -> Folder {
        try database.writer.write { db in
            let folder = try Self.fetch(id, db)
            let sameParent = folder.parentId == parentId
            if sameParent && index == nil { return folder }
            try Self.ensureExists(parentId, db)
            if let target = parentId, try Self.isSelfOrDescendant(id, target, db) {
                throw BadgerError("Can't move a folder into itself")
            }
            let name =
                sameParent
                ? folder.name : Self.firstFreeName(folder.name, taken: try Self.siblingNames(parentId, except: id, db))
            try db.execute(
                sql: "UPDATE folders SET ParentId = ?, Name = ? WHERE id = ?", arguments: [parentId, name, id])
            var order = try Self.siblingIds(parentId, except: id, db)
            order.insert(id, at: min(max(index ?? order.count, 0), order.count))
            try Self.writePositions(order, db)
            return try Self.fetch(id, db)
        }
    }

    /// Deletes a folder in one transaction: its subfolders (suffixed on a name clash) and notes
    /// move to the end of its parent's folders and notes, keeping their order; the moves stamp
    /// and queue them for sync, and the folder is tombstoned. It is dropped from the expanded set.
    public func delete(id: Int64) throws {
        try database.writer.write { db in
            let folder = try Self.fetch(id, db)
            var taken = try Self.siblingNames(folder.parentId, except: id, db)
            var folderOrder = try Self.siblingIds(folder.parentId, except: id, db)
            let children = try Row.fetchAll(
                db, sql: "SELECT id, Name FROM folders WHERE ParentId = ? ORDER BY Position, id", arguments: [id])
            for child in children {
                let name = Self.firstFreeName(child["Name"], taken: taken)
                taken.insert(name.lowercased())
                let childId: Int64 = child["id"]
                try db.execute(
                    sql: "UPDATE folders SET ParentId = ?, Name = ? WHERE id = ?",
                    arguments: [folder.parentId, name, childId])
                folderOrder.append(childId)
            }
            try Self.writePositions(folderOrder, db)
            // The parent's notes, then the deleted folder's, each in display order.
            let (pinned, unpinned) = try NoteRepository.groups(folder.parentId, except: nil, db)
            let (childPinned, childUnpinned) = try NoteRepository.groups(id, except: nil, db)
            try db.execute(sql: "UPDATE notes SET FolderId = ? WHERE FolderId = ?", arguments: [folder.parentId, id])
            try NoteRepository.writePositions(pinned + unpinned + childPinned + childUnpinned, db)
            try db.execute(sql: "DELETE FROM folders WHERE id = ?", arguments: [id])
            try Self.storeExpanded(try Self.expanded(db).filter { $0 != id }, db)
        }
    }

    /// The expanded folder ids, deleted folders skipped.
    public func expandedFolderIds() throws -> [Int64] {
        try database.writer.read { db in
            let existing = Set(try Int64.fetchAll(db, sql: "SELECT id FROM folders"))
            return try Self.expanded(db).filter(existing.contains)
        }
    }

    /// Stores the expanded folder ids (unknown ids and duplicates dropped) and returns them.
    @discardableResult
    public func setExpandedFolderIds(_ ids: [Int64]) throws -> [Int64] {
        try database.writer.write { db in
            let existing = Set(try Int64.fetchAll(db, sql: "SELECT id FROM folders"))
            var seen = Set<Int64>()
            let kept = ids.filter { existing.contains($0) && seen.insert($0).inserted }
            try Self.storeExpanded(kept, db)
            return kept
        }
    }

    // MARK: Helpers

    /// `name` trimmed, 1–100 characters, without `/`.
    public static func cleanName(_ name: String) throws -> String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { throw BadgerError("Folder name is required") }
        if trimmed.unicodeScalars.count > maxNameCharacters { throw BadgerError("Folder name is too long") }
        if trimmed.contains("/") { throw BadgerError("Folder name can't contain /") }
        return trimmed
    }

    /// `base` if free, else the first free `base 2`, `base 3`, … (`taken` is lowercased).
    static func firstFreeName(_ base: String, taken: Set<String>) -> String {
        if !taken.contains(base.lowercased()) { return base }
        var n = 2
        while taken.contains("\(base) \(n)".lowercased()) { n += 1 }
        return "\(base) \(n)"
    }

    /// Folder names from the root down to `folderId` (bounded, so corrupt cycles can't loop).
    public static func path(of folderId: Int64?, in folders: [Folder]) -> [String] {
        let byId = Dictionary(folders.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var names: [String] = []
        var current = folderId
        while let id = current, let folder = byId[id], names.count <= folders.count {
            names.insert(folder.name, at: 0)
            current = folder.parentId
        }
        return names
    }

    static func fetchAll(_ db: Database) throws -> [Folder] {
        try Row.fetchAll(db, sql: "\(select) ORDER BY Position, id").map(make)
    }

    /// `Folder not found` unless `folderId` is the root (`nil`) or exists.
    static func ensureExists(_ folderId: Int64?, _ db: Database) throws {
        guard let folderId else { return }
        if try Int64.fetchOne(db, sql: "SELECT id FROM folders WHERE id = ?", arguments: [folderId]) == nil {
            throw BadgerError("Folder not found")
        }
    }

    private static func fetch(_ id: Int64, _ db: Database) throws -> Folder {
        guard let row = try Row.fetchOne(db, sql: "\(select) WHERE id = ?", arguments: [id]) else {
            throw BadgerError("Folder not found")
        }
        return make(row)
    }

    private static func duplicate(_ name: String) -> BadgerError {
        BadgerError("A folder named \"\(name)\" already exists here")
    }

    private static func siblingNames(_ parentId: Int64?, except id: Int64?, _ db: Database) throws -> Set<String> {
        Set(
            try String.fetchAll(
                db, sql: "SELECT Name FROM folders WHERE ParentId IS ? AND id IS NOT ?", arguments: [parentId, id]
            ).map { $0.lowercased() })
    }

    private static func siblingIds(_ parentId: Int64?, except id: Int64?, _ db: Database) throws -> [Int64] {
        try Int64.fetchAll(
            db, sql: "SELECT id FROM folders WHERE ParentId IS ? AND id IS NOT ? ORDER BY Position, id",
            arguments: [parentId, id])
    }

    private static func writePositions(_ ids: [Int64], _ db: Database) throws {
        for (position, id) in ids.enumerated() {
            try db.execute(sql: "UPDATE folders SET Position = ? WHERE id = ?", arguments: [position, id])
        }
    }

    private static func isSelfOrDescendant(_ id: Int64, _ target: Int64, _ db: Database) throws -> Bool {
        var parents: [Int64: Int64?] = [:]
        for row in try Row.fetchAll(db, sql: "SELECT id, ParentId FROM folders") {
            parents[row["id"]] = row["ParentId"] as Int64?
        }
        var current: Int64? = target
        for _ in 0...parents.count {
            guard let node = current else { return false }
            if node == id { return true }
            current = parents[node] ?? nil
        }
        return false
    }

    private static func expanded(_ db: Database) throws -> [Int64] {
        guard
            let value = try String.fetchOne(
                db, sql: "SELECT Value FROM app_settings WHERE Key = ?", arguments: [expandedKey])
        else { return [] }
        return (try? JSONDecoder().decode([Int64].self, from: Data(value.utf8))) ?? []
    }

    private static func storeExpanded(_ ids: [Int64], _ db: Database) throws {
        let json = String(decoding: try JSONEncoder().encode(ids), as: UTF8.self)
        try db.execute(
            sql:
                "INSERT INTO app_settings (Key, Value) VALUES (?, ?) ON CONFLICT (Key) DO UPDATE SET Value = excluded.Value",
            arguments: [expandedKey, json])
    }

    private static let select = "SELECT id, SyncId, ParentId, Name, Position FROM folders"

    private static func make(_ row: Row) -> Folder {
        Folder(
            id: row["id"], syncId: row["SyncId"] ?? "", parentId: row["ParentId"], name: row["Name"],
            position: row["Position"])
    }
}
