import CloudKit
import Foundation
import Testing

@testable import BadgerCloudKit

struct DatabaseSubscriptionTests {
    @Test func builderProducesSilentPrivateDatabaseSubscription() {
        let subscription = LiveCloudKitTransport.makeDatabaseSubscription()
        #expect(subscription.subscriptionID == BadgerCloudKit.databaseSubscriptionID)
        #expect(subscription.recordType == nil)
        #expect(subscription.notificationInfo?.shouldSendContentAvailable == true)
        #expect(subscription.notificationInfo?.alertBody == nil)
        #expect(subscription.notificationInfo?.soundName == nil)
        #expect(subscription.notificationInfo?.shouldBadge == false)
    }

    @Test func ensureSubscriptionCreatesOnceAndReusesServerSubscription() async throws {
        let server = FakeCloudKitServer()
        let first = FakeCloudKitTransport(server: server)
        try await first.ensureSubscription()
        let id = BadgerCloudKit.databaseSubscriptionID
        #expect(await server.subscriptions[id]?.recordType == nil)
        #expect(await server.subscriptions[id]?.shouldSendContentAvailable == true)
        #expect(await server.subscriptionFetchCount == 1)
        #expect(await server.subscriptionSaveCount == 1)

        // Repeated calls on the same transport skip both fetch and save.
        try await first.ensureSubscription()
        #expect(await server.subscriptionFetchCount == 1)
        #expect(await server.subscriptionSaveCount == 1)

        // A second transport/relaunch checks the server once and does not duplicate the save.
        let second = FakeCloudKitTransport(server: server)
        try await second.ensureSubscription()
        try await second.ensureSubscription()
        #expect(await server.subscriptionFetchCount == 2)
        #expect(await server.subscriptionSaveCount == 1)
    }

    @Test func ensureSubscriptionUpdatesNonSilentExistingSubscription() async throws {
        let server = FakeCloudKitServer()
        let id = BadgerCloudKit.databaseSubscriptionID
        await server.putSubscription(.init(id: id, recordType: nil, shouldSendContentAvailable: false))
        let transport = FakeCloudKitTransport(server: server)
        try await transport.ensureSubscription()
        #expect(await server.subscriptions[id]?.shouldSendContentAvailable == true)
        #expect(await server.subscriptionFetchCount == 1)
        #expect(await server.subscriptionSaveCount == 1)

        try await transport.ensureSubscription()
        #expect(await server.subscriptionFetchCount == 1)
        #expect(await server.subscriptionSaveCount == 1)
    }

    @Test func ensureSubscriptionRecreatesDeletedServerSubscriptionOnNewSession() async throws {
        let server = FakeCloudKitServer()
        let first = FakeCloudKitTransport(server: server)
        try await first.ensureSubscription()
        await server.removeSubscription(id: BadgerCloudKit.databaseSubscriptionID)

        let relaunched = FakeCloudKitTransport(server: server)
        try await relaunched.ensureSubscription()
        #expect(await server.subscriptions[BadgerCloudKit.databaseSubscriptionID]?.shouldSendContentAvailable == true)
        #expect(await server.subscriptionSaveCount == 2)
    }

    @Test func concurrentEnsureSubscriptionCallsCoalesce() async throws {
        let server = FakeCloudKitServer()
        let transport = FakeCloudKitTransport(server: server)
        let entered = AsyncStream<Void>.makeStream()
        let gate = AsyncStream<Void>.makeStream()
        await transport.setBeforeSubscriptionCheck {
            entered.continuation.yield()
            for await _ in gate.stream { break }
        }

        let first = Task { try await transport.ensureSubscription() }
        for await _ in entered.stream { break }
        let second = Task { try await transport.ensureSubscription() }
        let third = Task { try await transport.ensureSubscription() }
        while await transport.subscriptionCoalescedCount < 2 { await Task.yield() }
        gate.continuation.yield()
        gate.continuation.finish()

        try await first.value
        try await second.value
        try await third.value
        #expect(await transport.subscriptionCoalescedCount == 2)
        #expect(await server.subscriptionFetchCount == 1)
        #expect(await server.subscriptionSaveCount == 1)
    }

    @Test func unavailableAccountDoesNotTouchServerOrMarkEnsured() async throws {
        let server = FakeCloudKitServer()
        let transport = FakeCloudKitTransport(server: server)
        await transport.setStatus(.noAccount)
        await #expect(throws: TransportError.unavailable(.noAccount)) {
            try await transport.ensureSubscription()
        }
        #expect(await server.subscriptionFetchCount == 0)
        #expect(await server.subscriptionSaveCount == 0)

        await transport.setStatus(.available)
        try await transport.ensureSubscription()
        #expect(await server.subscriptionSaveCount == 1)
    }

    @Test func unsignedLiveTransportReportsMissingEntitlement() async {
        #expect(!LiveCloudKitTransport.hasCloudKitEntitlement())
        let live = LiveCloudKitTransport(zoneName: BadgerCloudKit.debugZoneName)
        await #expect(throws: TransportError.unavailable(.missingEntitlement)) {
            try await live.ensureSubscription()
        }
    }

    @Test func transientFailureDoesNotMarkEnsuredAndRetries() async throws {
        let server = FakeCloudKitServer()
        let transport = FakeCloudKitTransport(server: server)
        await transport.setNextSubscriptionSaveError("temporary failure")
        await #expect(throws: TransportError.failed("temporary failure")) {
            try await transport.ensureSubscription()
        }
        #expect(await server.subscriptionSaveCount == 0)

        try await transport.ensureSubscription()
        #expect(await server.subscriptionSaveCount == 1)
    }

    @Test func syncEnsuresSubscriptionBestEffortAndRetriesOnNextPass() async throws {
        let server = FakeCloudKitServer()
        let note = Samples.record(.note)
        await server.put(note)
        let transport = FakeCloudKitTransport(server: server)
        await transport.setNextSubscriptionSaveError("temporary failure")

        let first = try await transport.sync(SyncRequest())
        #expect(first.fetched == [note])
        #expect(await server.subscriptionSaveCount == 0)

        let second = try await transport.sync(SyncRequest(stateSerialization: first.stateSerialization))
        #expect(await server.subscriptionSaveCount == 1)
        #expect(await server.subscriptions[BadgerCloudKit.databaseSubscriptionID]?.shouldSendContentAvailable == true)

        _ = try await transport.sync(SyncRequest(stateSerialization: second.stateSerialization))
        #expect(await server.subscriptionFetchCount == 2)
        #expect(await server.subscriptionSaveCount == 1)
    }
}
