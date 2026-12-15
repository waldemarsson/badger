import BadgerCloudKit
import Foundation
import Testing

@testable import BadgerCore

struct HandoverTests {
    private func date(_ s: String) -> LocalDate { LocalDate(s) ?? LocalDate(daysSinceEpoch: 0) }

    @Test(arguments: [
        ("2026-11-09", "2026-11-10"), ("2026-11-12", "2026-11-13"), ("2026-11-13", "2026-11-16"),
        ("2026-11-14", "2026-11-16"), ("2026-11-15", "2026-11-16"),
    ])
    func nextWorkingDay(from: String, expected: String) {
        #expect(HandoverRepository.nextWorkingDay(after: date(from)).description == expected)
    }

    @Test func selectIncomingShowsOnlyTheNewestUndismissedOne() {
        let friday = Handover(date: "2026-11-13", body: "fri")
        let older = Handover(date: "2026-11-12", body: "thu")
        // Saturday: Friday's handover waits for Monday; Thursday's never stands in.
        #expect(HandoverRepository.selectIncoming([older, friday], today: date("2026-11-14")) == nil)
        #expect(HandoverRepository.selectIncoming([older, friday], today: date("2026-11-16")) == friday)
        // Today's own handover is not incoming.
        let today = Handover(date: "2026-11-16", body: "mon")
        #expect(HandoverRepository.selectIncoming([today, friday], today: date("2026-11-16")) == friday)
        var dismissed = friday
        dismissed.dismissedAt = "2026-11-16T08:00:00.000"
        #expect(HandoverRepository.selectIncoming([older, dismissed], today: date("2026-11-16")) == nil)
    }

    @Test func toggleCheckbox() {
        let body = "Notes\n- [ ] one\n  * [x] two\n- [link](x)\n+ [ ] three"
        #expect(
            HandoverRepository.toggleCheckbox(in: body, index: 0)
                == "Notes\n- [x] one\n  * [x] two\n- [link](x)\n+ [ ] three")
        #expect(
            HandoverRepository.toggleCheckbox(in: body, index: 1)
                == "Notes\n- [ ] one\n  * [ ] two\n- [link](x)\n+ [ ] three")
        #expect(
            HandoverRepository.toggleCheckbox(in: body, index: 2)
                == "Notes\n- [ ] one\n  * [x] two\n- [link](x)\n+ [x] three")
        #expect(HandoverRepository.toggleCheckbox(in: body, index: 3) == nil)
    }

    @Test func linesNumberCheckboxesLikeToggle() {
        let body = "Notes\n- [ ] one\n  * [x] two\n- [link](x)\n+ [ ] three"
        #expect(
            HandoverRepository.lines(of: body) == [
                .init(text: "Notes"), .init(text: "one", checkbox: 0), .init(text: "two", checkbox: 1, ticked: true),
                .init(text: "- [link](x)"), .init(text: "three", checkbox: 2),
            ])
    }

    @Test func invalidDatesAreRejected() throws {
        let env = try Env()
        for bad in ["2026-1-05", "2026-02-30", "today", ""] {
            expectError("Invalid date") { try env.handovers.save(date: bad, body: "x") }
            expectError("Invalid date") { _ = try env.handovers.handover(on: bad) }
        }
    }

    @Test func saveEmptyDeletesAndIdenticalKeepsUpdatedAt() throws {
        let env = try Env()
        let first = try #require(try env.handovers.save(date: "2026-11-09", body: "Ship it"))
        env.setNow("2026-11-09T11:00")
        #expect(try env.handovers.save(date: "2026-11-09", body: "Ship it")?.updatedAt == first.updatedAt)
        #expect(try env.handovers.save(date: "2026-11-09", body: "Ship it!")?.updatedAt == "2026-11-09T11:00:00.000")
        #expect(try env.handovers.save(date: "2026-11-09", body: " \n ") == nil)
        #expect(try env.handovers.handover(on: "2026-11-09") == nil)
    }

    @Test func dismissSetsDismissedAtAndEditingKeepsIt() throws {
        let env = try Env()
        try env.handovers.save(date: "2026-11-06", body: "- [ ] deploy")
        let dismissed = try env.handovers.dismiss(date: "2026-11-06")
        #expect(dismissed.dismissedAt == "2026-11-09T10:00:00.000")
        let toggled = try env.handovers.toggleCheckbox(date: "2026-11-06", index: 0)
        #expect(toggled?.body == "- [x] deploy")
        #expect(toggled?.dismissedAt == dismissed.dismissedAt)
        expectError("Handover not found") { try env.handovers.dismiss(date: "2026-11-01") }
        #expect(try env.handovers.list().map(\.date) == ["2026-11-06"])
    }
}

struct SettingsTests {
    @Test func defaultsAndRoundTrips() throws {
        let env = try Env()
        #expect(try env.settings.theme() == .system)
        #expect(try env.settings.dailyTarget() == 8)
        try env.settings.setTheme(.dark)
        try env.settings.setDailyTarget(7.5)
        #expect(try env.settings.theme() == .dark)
        #expect(try env.settings.dailyTarget() == 7.5)
        try env.settings.setDailyTarget(0)
        #expect(try env.scalar("SELECT Value FROM app_settings WHERE Key = 'daily_target'") == "0")
        expectError(SettingsRepository.dailyTargetError) { try env.settings.setDailyTarget(24.5) }
        try env.execute("UPDATE app_settings SET Value = 'garbage' WHERE Key = 'daily_target'")
        #expect(try env.settings.dailyTarget() == 8)
    }

    @Test(arguments: [("7.5", 7.5), ("7,5", 7.5), (" 8 ", 8.0), ("0", 0.0), ("24", 24.0), (".5", 0.5)])
    func parseDailyTargetAccepts(input: String, expected: Double) throws {
        #expect(try SettingsRepository.parseDailyTarget(input).get() == expected)
    }

    @Test(arguments: [
        ("", "Daily target is required"), ("abc", "Daily target must be a number, e.g. 7.5"),
        ("7.5.1", "Daily target must be a number, e.g. 7.5"), ("24.1", SettingsRepository.dailyTargetError),
        ("-1", SettingsRepository.dailyTargetError),
    ])
    func parseDailyTargetRejects(input: String, message: String) {
        #expect(throws: BadgerError(message)) { try SettingsRepository.parseDailyTarget(input).get() }
    }

    @Test func cloudSyncSwitchIsLocalAndOffKeepsState() throws {
        let env = try Env()
        try env.execute("INSERT INTO sync_meta (Key, Value) VALUES ('ck_state', 's'), ('last_error', 'boom')")
        try env.settings.setCloudSyncEnabled(true)
        #expect(try env.settings.syncStatus() == CloudSyncStatus(enabled: true, error: "boom"))
        try env.settings.setCloudSyncEnabled(false)
        #expect(try env.settings.syncStatus() == CloudSyncStatus(enabled: false))
        #expect(try env.scalar("SELECT Value FROM sync_meta WHERE Key = 'ck_state'") == "s")
        #expect(try env.outbox().isEmpty)
    }

    @Test func statusLabels() {
        #expect(CloudSyncStatus(enabled: false).label == "Off")
        #expect(CloudSyncStatus(enabled: true).label == "Syncing…")
        #expect(CloudSyncStatus(enabled: true, lastSyncAt: "x").label == "Synced")
        #expect(CloudSyncStatus(enabled: true, lastSyncAt: "x", error: "e").label == "Needs attention")
    }

    @Test func accountProblemsUseIPhoneCopy() {
        #expect(SettingsRepository.accountProblem(.available) == nil)
        #expect(SettingsRepository.accountProblem(.noAccount) == "Sign in to iCloud in Settings to use iCloud Sync")
        #expect(SettingsRepository.accountProblem(.restricted) == "iCloud is restricted on this iPhone")
        #expect(
            SettingsRepository.message(for: TransportError.unavailable(.noAccount))
                == "Sign in to iCloud in Settings to use iCloud Sync")
        #expect(SettingsRepository.message(for: TransportError.failed("Network down")) == "Network down")
    }
}
