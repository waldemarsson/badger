import Foundation
import Testing

@testable import BadgerCloudKit

struct FakeTransportTests {
    @Test func recordsTravelBetweenDevices() async throws {
        let server = FakeCloudKitServer()
        let mac = FakeCloudKitTransport(server: server)
        let phone = FakeCloudKitTransport(server: server)
        let note = Samples.record(.note)
        let sent = try await mac.sync(SyncRequest(saves: [note]))
        #expect(sent.saved == [note.ref])
        let received = try await phone.sync(SyncRequest())
        #expect(received.fetched == [note])

        let gone = try await phone.sync(
            SyncRequest(stateSerialization: received.stateSerialization, deletes: [note.ref]))
        #expect(gone.failed.isEmpty)
        let macSeesDelete = try await mac.sync(SyncRequest(stateSerialization: sent.stateSerialization))
        #expect(macSeesDelete.deleted == [note.ref])
        #expect(await server.allRecords.isEmpty)
    }

    @Test func stateSerializationResumesWhereItLeftOff() async throws {
        let server = FakeCloudKitServer()
        let phone = FakeCloudKitTransport(server: server)
        await server.put(Samples.record(.folder, name: "a"))
        let first = try await phone.sync(SyncRequest())
        #expect(first.fetched.count == 1)
        await server.put(Samples.record(.folder, name: "b"))
        let second = try await phone.sync(SyncRequest(stateSerialization: first.stateSerialization))
        #expect(second.fetched.map(\.name) == ["b"])
        let fromScratch = try await FakeCloudKitTransport(server: server).sync(SyncRequest())
        #expect(Set(fromScratch.fetched.map(\.name)) == ["a", "b"])
    }

    @Test func fetchesArriveInBatches() async throws {
        let server = FakeCloudKitServer()
        for index in 0..<5 { await server.put(Samples.record(.folder, name: "f\(index)")) }
        let phone = FakeCloudKitTransport(server: server, batchSize: 2)
        var state: String?
        var names: [String] = []
        var rounds = 0
        repeat {
            let response = try await phone.sync(SyncRequest(stateSerialization: state))
            names += response.fetched.map(\.name)
            state = response.stateSerialization
            rounds += 1
            if !response.moreComing { break }
        } while rounds < 10
        #expect(rounds == 3)
        #expect(names == ["f0", "f1", "f2", "f3", "f4"])
    }

    @Test func unseenServerRecordConflictsThenTheResendWins() async throws {
        let server = FakeCloudKitServer()
        let phone = FakeCloudKitTransport(server: server)
        let mac = FakeCloudKitTransport(server: server)
        let original = Samples.record(.task)
        _ = try await phone.sync(SyncRequest(saves: [original]))
        var macEdit = original
        macEdit.fields["title"] = .string("Mac title")
        // Cursor 1 skips the phone's save: the Mac saves a record it has never seen.
        let stale = try await mac.sync(
            SyncRequest(stateSerialization: try FakeCloudKitTransport.encodeState(1), saves: [macEdit]))
        #expect(stale.saved.isEmpty)
        #expect(stale.conflicts == [original])
        let resent = try await mac.sync(SyncRequest(stateSerialization: stale.stateSerialization, saves: [macEdit]))
        #expect(resent.saved == [macEdit.ref])
        #expect(await server.allRecords == [macEdit])
    }

    @Test func concurrentEditConflictReturnsTheServerVersion() async throws {
        let server = FakeCloudKitServer()
        let phone = FakeCloudKitTransport(server: server)
        let mac = FakeCloudKitTransport(server: server)
        let original = Samples.record(.note)
        let phoneFirst = try await phone.sync(SyncRequest(saves: [original]))
        let macFirst = try await mac.sync(SyncRequest())
        #expect(macFirst.fetched == [original])
        var phoneEdit = original
        phoneEdit.fields["title"] = .string("Phone title")
        _ = try await phone.sync(SyncRequest(stateSerialization: phoneFirst.stateSerialization, saves: [phoneEdit]))
        var macEdit = original
        macEdit.fields["title"] = .string("Mac title")
        // Re-using the old cursor skips the phone's edit, as an offline Mac would.
        let rejected = try await mac.sync(
            SyncRequest(stateSerialization: try FakeCloudKitTransport.encodeState(3), saves: [macEdit]))
        #expect(rejected.conflicts == [phoneEdit])
        #expect(await server.allRecords == [phoneEdit])
    }

    @Test func olderSaveOfACurrentRecordComesBackAsAConflict() async throws {
        let server = FakeCloudKitServer()
        let phone = FakeCloudKitTransport(server: server)
        let mac = FakeCloudKitTransport(server: server)
        var phoneEdit = Samples.record(.note)
        phoneEdit.fields["updatedAtUtc"] = .string("2026-12-08T10:00:00.000Z")
        _ = try await phone.sync(SyncRequest(saves: [phoneEdit]))
        let macSeen = try await mac.sync(SyncRequest())
        // The Mac's edit is current with the server's tag but older than the phone's.
        var macEdit = phoneEdit
        macEdit.fields["title"] = .string("Mac title")
        macEdit.fields["updatedAtUtc"] = .string("2026-12-08T09:59:00.000Z")
        let rejected = try await mac.sync(
            SyncRequest(stateSerialization: macSeen.stateSerialization, saves: [macEdit]))
        #expect(rejected.saved.isEmpty)
        #expect(rejected.conflicts == [phoneEdit])
        #expect(await server.allRecords == [phoneEdit])
    }

    @Test func savingDifferentRecordTypeToExistingRecordNameFails() async throws {
        let server = FakeCloudKitServer()
        let mac = FakeCloudKitTransport(server: server)
        let settings = Samples.record(.settings, name: BadgerCloudKit.singletonName)
        let first = try await mac.sync(SyncRequest(saves: [settings]))
        #expect(first.saved == [settings.ref])
        #expect(first.failed.isEmpty)

        let collidingNote = Samples.record(.note, name: BadgerCloudKit.singletonName)
        let second = try await mac.sync(
            SyncRequest(stateSerialization: first.stateSerialization, saves: [collidingNote]))
        #expect(second.saved.isEmpty)
        #expect(second.conflicts.isEmpty)
        #expect(second.failed.count == 1)
        #expect(second.failed[0].ref == collidingNote.ref)
        #expect(second.failed[0].message.contains("BadgerSettings"))
        #expect(second.failed[0].message.contains("BadgerNote"))
        #expect(await server.allRecords == [settings])
    }

    @Test func unavailableAccountThrows() async {
        let transport = FakeCloudKitTransport()
        await transport.setStatus(.noAccount)
        await #expect(throws: TransportError.unavailable(.noAccount)) {
            try await transport.sync(SyncRequest())
        }
    }

    @Test func unreadableStateThrows() async {
        await #expect(throws: TransportError.failed("Unreadable sync state")) {
            try await FakeCloudKitTransport().sync(SyncRequest(stateSerialization: "%%%"))
        }
    }
}
