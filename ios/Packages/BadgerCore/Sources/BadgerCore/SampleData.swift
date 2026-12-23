import Foundation

/// Deterministic starting data for `-badger-seed-sample`, relative to the launch clock so UI tests
/// and screenshots always show every Today and Tasks state.
public enum SampleData {
    public static func seed(_ database: BadgerDatabase, clock: any BadgerClock) throws {
        let tasks = TaskRepository(database: database, clock: clock)
        let handovers = HandoverRepository(database: database, clock: clock)
        let now = clock.localNow()
        let today = now.date
        func day(_ offset: Int) -> String { today.adding(days: offset).description }

        // Written an hour ago with reminders in the last hour, so they are sent (not dismissed) once
        // the store fires due reminders: the Snooze / Dismiss state, three of them for the strip's
        // `+1 more` row ("Call the bank" is the newest).
        let anHourAgo = TaskRepository(database: database, clock: FixedClock(clock.now().addingTimeInterval(-3600)))
        try anHourAgo.create(
            TaskInput(title: "Send the invoice", dueDate: day(-1)),
            reminders: [.at(now.adding(minutes: -40).description)])
        try anHourAgo.create(
            TaskInput(title: "Review pull request", dueDate: day(0), dueTime: "16:00"),
            reminders: [.offset(15), .at(now.adding(minutes: -50).description)])
        try tasks.create(
            TaskInput(title: "Standup notes", dueDate: day(0), repeatRule: "weekdays"), reminders: [.offset(0)])
        try tasks.create(TaskInput(title: "Book dentist", dueDate: day(1), dueTime: "10:30"))
        try tasks.create(
            TaskInput(
                title: "Water the plants", dueDate: day(3), repeatRule: "weekly",
                weekdays: [today.adding(days: 3).isoWeekday]))
        try tasks.create(TaskInput(title: "Plan the offsite", notes: "Venue, agenda, budget"))
        let done = try tasks.create(TaskInput(title: "Renew passport", dueDate: day(-2)))
        _ = try tasks.complete(id: done.id)
        try anHourAgo.create(
            TaskInput(title: "Call the bank", dueDate: day(0)), reminders: [.at(now.adding(minutes: -30).description)])

        let previous = previousWorkingDay(before: today)
        try handovers.save(
            date: previousWorkingDay(before: previous).description, body: "Quiet day.\n- [x] Inbox zero")
        try handovers.save(
            date: previous.description,
            body:
                "Deploy went out at 17:00.\n- [x] Tag the release\n- [ ] Check the error dashboard\n- [ ] Reply to Sam")
        try seedNotes(database, clock: clock)
    }

    /// Stage 3: a folder tree, pinned and unpinned Markdown notes that link and tag each other, a
    /// JSON note, and `Review pull request` linking a note. Stage 2 data above is
    /// untouched (the smoke tests count on it).
    static func seedNotes(_ database: BadgerDatabase, clock: any BadgerClock) throws {
        let notes = NoteRepository(database: database, clock: clock)
        let folders = FolderRepository(database: database)
        let clients = try folders.create(name: "Clients")
        let northwind = try folders.create(name: "Northwind", parentId: clients.id)
        let meetings = try folders.create(name: "Meetings")

        let redesign = try notes.createTitled(
            "Checkout redesign notes", folderId: northwind.id,
            body: """
                ---
                tags: [northwind, design]
                aliases: Checkout redesign
                ---
                ## Goals
                Fewer steps from cart to paid. See [[Weekly sync]] for decisions. #northwind/checkout

                - [x] Audit the current flow
                - [ ] Prototype the one-page checkout
                - [ ] Review with **Northwind**

                ```sql
                SELECT status, COUNT(*) FROM orders
                WHERE created_at > date('now', '-7 days')
                GROUP BY status;
                ```
                """)
        try notes.setPinned(id: redesign.id, true)
        try notes.createTitled(
            "Northwind contacts", folderId: clients.id,
            body: "# Contacts\n\n- Ana (product) #northwind\n- Ben (engineering)\n\nProject: [[Checkout redesign]]")
        try notes.createTitled(
            "Weekly sync", folderId: meetings.id,
            body: """
                # Weekly sync
                - [ ] Share the [[Checkout redesign notes|redesign]] prototype
                - [x] Book the review room
                Next: [[Retro ideas]] #meeting

                ```calc
                // Offsite, 9 people
                rooms = 9 * 1 380,50
                train = 2 * 9 * 245 kr
                dinner = (6 * 425 + 3 * 189) + 12% // menus and drinks, tip included
                fixed = sum

                venue = 4 500 + deposit
                snacks = 9 * 85
                total = fixed + sum
                ```
                """)
        try notes.createTitled(
            "Reading list", body: "- *Designing Data-Intensive Applications*\n- ~~Old blog post~~ #reading")
        try notes.createTitled(
            "Webhook payload", folderId: northwind.id,
            body: #"{"event":"order.paid","id":9007199254740993,"amount":12.50,"items":[{"sku":"NW-1","qty":2}]}"#,
            kind: .json)
        try folders.setExpandedFolderIds([clients.id, northwind.id])

        try database.writer.write { db in
            try db.execute(
                sql: "UPDATE tasks SET NoteSyncId = ? WHERE Title = 'Review pull request'", arguments: [redesign.syncId]
            )
        }
    }

    /// The last Monday–Friday before `date`, so the sample handover is the incoming one.
    static func previousWorkingDay(before date: LocalDate) -> LocalDate {
        var day = date.adding(days: -1)
        while day.isWeekend { day = day.adding(days: -1) }
        return day
    }

    /// Turns iCloud Sync on and writes what `state` looks like after a pass (`-badger-sync-state`).
    public static func showSync(
        _ state: LaunchConfig.SyncState, _ database: BadgerDatabase, clock: any BadgerClock
    ) throws {
        try SettingsRepository(database: database).setCloudSyncEnabled(true)
        let error: String? =
            switch state {
            case .offline: "CKError.networkUnavailable (3): Network Unavailable"
            case .attention:
                "2 changes couldn't sync: BadgerTask 6F1D0C2A: CKError.quotaExceeded (25): Your iCloud storage is full."
            case .synced, .waiting, .first: nil
            }
        try database.writer.write { db in
            var meta = [String: String]()
            if state != .first { meta[SyncMeta.lastSync] = utcStamp(clock.now().addingTimeInterval(-300)) }
            meta[SyncMeta.lastError] = error
            if state == .offline { meta[SyncMeta.lastErrorOffline] = "true" }
            for (key, value) in meta {
                try db.execute(
                    sql: "INSERT OR REPLACE INTO sync_meta (Key, Value) VALUES (?, ?)", arguments: [key, value])
            }
            // A first sync keeps the whole seeded library queued; the others, three changes or none.
            guard state != .first else { return }
            try db.execute(sql: "DELETE FROM sync_outbox; DELETE FROM sync_tombstones")
            guard state != .synced else { return }
            try db.execute(
                sql: """
                    INSERT INTO sync_outbox (RecordType, SyncId, Rev)
                    SELECT 'BadgerTask', SyncId, 1 FROM tasks LIMIT 3
                    """)
        }
    }
}
