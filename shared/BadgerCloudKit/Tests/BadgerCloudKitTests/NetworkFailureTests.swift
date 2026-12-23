import CloudKit
import Foundation
import Testing

@testable import BadgerCloudKit
@testable import BadgerCloudKitFFI

/// A transport whose every sync fails with `error`.
private struct FailingTransport: CloudKitTransport {
    let error: TransportError
    func accountStatus() async -> AccountStatus { .available }
    func sync(_ request: SyncRequest) async throws -> SyncResponse { throw error }
    func ensureSubscription() async throws {}
}

struct NetworkFailureTests {
    private let zone = CKRecordZone.ID(zoneName: "BadgerZone")

    private func partial(_ codes: CKError.Code...) -> CKError {
        let errors = codes.enumerated().map {
            (CKRecord.ID(recordName: "r\($0.offset)", zoneID: zone), CKError($0.element))
        }
        let items = Dictionary(uniqueKeysWithValues: errors)
        return CKError(.partialFailure, userInfo: [CKPartialErrorsByItemIDKey: items])
    }

    @Test(arguments: [CKError.Code.networkUnavailable, .networkFailure])
    func cloudKitNetworkCodesAreOffline(code: CKError.Code) {
        #expect(LiveCloudKitTransport.isNetworkFailure(CKError(code)))
    }

    @Test(arguments: [
        CKError.Code.serviceUnavailable, .requestRateLimited, .quotaExceeded, .notAuthenticated, .serverRejectedRequest,
        .partialFailure,
    ])
    func otherCloudKitCodesAreNot(code: CKError.Code) {
        #expect(!LiveCloudKitTransport.isNetworkFailure(CKError(code)))
    }

    @Test func urlErrorsAreOfflineAlsoWhenWrapped() {
        let url = NSError(domain: NSURLErrorDomain, code: NSURLErrorNotConnectedToInternet)
        #expect(LiveCloudKitTransport.isNetworkFailure(url))
        #expect(
            LiveCloudKitTransport.isNetworkFailure(CKError(.internalError, userInfo: [NSUnderlyingErrorKey: url])))
        #expect(!LiveCloudKitTransport.isNetworkFailure(NSError(domain: NSURLErrorDomain, code: NSURLErrorBadURL)))
    }

    @Test func aPartialFailureIsOfflineOnlyWhenEveryPartIs() {
        #expect(LiveCloudKitTransport.isNetworkFailure(partial(.networkFailure, .networkUnavailable)))
        #expect(!LiveCloudKitTransport.isNetworkFailure(partial(.networkFailure, .quotaExceeded)))
    }

    @Test func anAccountCheckThatFailsOnTheNetworkIsOffline() {
        let offline = LiveCloudKitTransport.unavailableError(.couldNotDetermine, cause: CKError(.networkUnavailable))
        guard case .offline = offline else {
            Issue.record("expected offline, got \(offline)")
            return
        }
        #expect(
            LiveCloudKitTransport.unavailableError(.couldNotDetermine, cause: CKError(.internalError))
                == .unavailable(.couldNotDetermine))
        #expect(LiveCloudKitTransport.unavailableError(.noAccount, cause: nil) == .unavailable(.noAccount))
    }

    @Test func aRecordLostToTheNetworkIsNotARejection() async {
        let transport = LiveCloudKitTransport(zoneName: BadgerCloudKit.debugZoneName)
        let ref = Samples.record(.folder).ref
        await transport.recordFailure(CKError(.networkFailure), for: ref)
        #expect(await transport.currentResponse().failed.isEmpty)
        #expect(await transport.pendingNetworkFailure()?.code == .networkFailure)

        await transport.recordFailure(CKError(.quotaExceeded), for: ref)
        #expect(await transport.currentResponse().failed.map(\.ref) == [ref])
    }

    @Test func theFFIReplyMarksOnlyOfflineFailures() async throws {
        let request = #"{"saves":[],"deletes":[]}"#
        for (error, offline) in [(TransportError.offline("No network"), true), (.failed("Quota exceeded"), false)] {
            let reply = await FFIBridge.sync(requestJSON: request, transport: FailingTransport(error: error))
            let json = try #require(try JSONSerialization.jsonObject(with: Data(reply.utf8)) as? [String: Any])
            #expect(json["error"] as? String == error.description)
            #expect(json["offline"] as? Bool == (offline ? true : nil))
        }
    }
}
