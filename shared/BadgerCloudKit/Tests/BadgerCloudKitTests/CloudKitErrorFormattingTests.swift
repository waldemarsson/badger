import CloudKit
import Foundation
import Testing

@testable import BadgerCloudKit

struct CloudKitErrorFormattingTests {
    @Test func formatsPlainCKErrorWithCodeNameAndNumber() {
        let error = CKError(
            .serverRejectedRequest,
            userInfo: [NSLocalizedDescriptionKey: "Cannot change record type"])
        let formatted = LiveCloudKitTransport.formatError(error)
        #expect(formatted == "CKError.serverRejectedRequest (15): Cannot change record type")
    }

    @Test func includesRetryAfterSecondsWhenPresent() {
        let whole = CKError(
            .requestRateLimited,
            userInfo: [
                NSLocalizedDescriptionKey: "Rate limited",
                CKErrorRetryAfterKey: NSNumber(value: 30.0),
            ])
        #expect(
            LiveCloudKitTransport.formatError(whole)
                == "CKError.requestRateLimited (7): Rate limited (retry after 30s)")

        let fractional = CKError(
            .zoneBusy,
            userInfo: [
                NSLocalizedDescriptionKey: "Zone busy",
                CKErrorRetryAfterKey: NSNumber(value: 2.5),
            ])
        #expect(
            LiveCloudKitTransport.formatError(fractional)
                == "CKError.zoneBusy (23): Zone busy (retry after 2.5s)")
    }

    @Test func unwrapsNestedUnderlyingErrors() {
        let root = NSError(
            domain: "CKInternalErrorDomain", code: 2001,
            userInfo: [NSLocalizedDescriptionKey: "Record type mismatch"])
        let middle = CKError(
            .internalError,
            userInfo: [
                NSLocalizedDescriptionKey: "Internal failure",
                NSUnderlyingErrorKey: root,
            ])
        let outer = CKError(
            .networkFailure,
            userInfo: [
                NSLocalizedDescriptionKey: "Failed to send changes",
                NSUnderlyingErrorKey: middle,
            ])
        let formatted = LiveCloudKitTransport.formatError(outer)
        let expected = """
            CKError.networkFailure (4): Failed to send changes
              Underlying: CKError.internalError (1): Internal failure
                Underlying: CKInternalErrorDomain (2001): Record type mismatch
            """
        #expect(formatted == expected)
    }

    @Test func sortsPartialErrorsDeterministicallyAndFormatsNestedDetails() {
        let zoneID = CKRecordZone.ID(zoneName: "BadgerZone")
        let recordA = CKRecord.ID(recordName: "alpha", zoneID: zoneID)
        let recordB = CKRecord.ID(recordName: "beta", zoneID: zoneID)
        let cause = NSError(
            domain: "CKServer", code: 503,
            userInfo: [NSLocalizedDescriptionKey: "Backend unavailable"])
        let errA = CKError(
            .serverRejectedRequest,
            userInfo: [
                NSLocalizedDescriptionKey: "Type mismatch",
                NSUnderlyingErrorKey: cause,
            ])
        let errB = CKError(
            .quotaExceeded,
            userInfo: [
                NSLocalizedDescriptionKey: "Storage full",
                CKErrorRetryAfterKey: NSNumber(value: 60.0),
            ])
        let partial = CKError(
            .partialFailure,
            userInfo: [
                NSLocalizedDescriptionKey: "Partial failure",
                CKPartialErrorsByItemIDKey: [
                    recordB: errB,
                    zoneID: CKError(.zoneNotFound, userInfo: [NSLocalizedDescriptionKey: "Zone missing"]),
                    recordA: errA,
                ],
            ])
        let formatted = LiveCloudKitTransport.formatError(partial)
        let expected = """
            CKError.partialFailure (2): Partial failure
              - BadgerZone: CKError.zoneNotFound (26): Zone missing
              - BadgerZone/alpha: CKError.serverRejectedRequest (15): Type mismatch
                Underlying: CKServer (503): Backend unavailable
              - BadgerZone/beta: CKError.quotaExceeded (25): Storage full (retry after 60s)
            """
        #expect(formatted == expected)
    }

    @Test func formatsNonCKNSErrorWithUnderlyingError() {
        let inner = NSError(
            domain: NSURLErrorDomain, code: NSURLErrorNotConnectedToInternet,
            userInfo: [NSLocalizedDescriptionKey: "Offline"])
        let outer = NSError(
            domain: "CustomDomain", code: 42,
            userInfo: [
                NSLocalizedDescriptionKey: "Wrapper",
                NSUnderlyingErrorKey: inner,
            ])
        let formatted = LiveCloudKitTransport.formatError(outer)
        let expected = """
            CustomDomain (42): Wrapper
              Underlying: NSURLErrorDomain (-1009): Offline
            """
        #expect(formatted == expected)
    }

    @Test func stopsUnwrappingAtMaxDepth() {
        var current: Error = NSError(
            domain: "Depth", code: 10, userInfo: [NSLocalizedDescriptionKey: "Leaf"])
        for level in (0..<9).reversed() {
            current = NSError(
                domain: "Depth", code: level,
                userInfo: [
                    NSLocalizedDescriptionKey: "Level \(level)",
                    NSUnderlyingErrorKey: current,
                ])
        }
        let formatted = LiveCloudKitTransport.formatError(current)
        #expect(formatted.contains("Level 5"))
        #expect(!formatted.contains("Level 6"))
        #expect(!formatted.contains("Leaf"))
    }

    @Test func formatsDatabaseChangeFailuresAndCombinesWithCaughtError() {
        #expect(
            LiveCloudKitTransport.formatDatabaseChangeFailures(
                failedZoneSaves: [], failedZoneDeletes: []) == nil)

        let saveErr = CKError(
            .permissionFailure,
            userInfo: [NSLocalizedDescriptionKey: "Zone write denied"])
        let deleteErr = CKError(
            .zoneBusy,
            userInfo: [NSLocalizedDescriptionKey: "Try later"])
        let dbFailures = LiveCloudKitTransport.formatDatabaseChangeFailures(
            failedZoneSaves: [
                (zoneName: "ZoneB", error: saveErr),
                (zoneName: "ZoneA", error: saveErr),
            ],
            failedZoneDeletes: [(zoneName: "OldZone", error: deleteErr)])
        let expectedDB = """
            Save zone ZoneA: CKError.permissionFailure (10): Zone write denied
            Save zone ZoneB: CKError.permissionFailure (10): Zone write denied
            Delete zone OldZone: CKError.zoneBusy (23): Try later
            """
        #expect(dbFailures == expectedDB)

        let caught = CKError(
            .partialFailure,
            userInfo: [NSLocalizedDescriptionKey: "Failed to send changes"])
        let combined = LiveCloudKitTransport.formatSyncError(caught: caught, databaseFailures: dbFailures)
        #expect(combined == "CKError.partialFailure (2): Failed to send changes\n\(expectedDB)")
        #expect(
            LiveCloudKitTransport.formatSyncError(caught: caught, databaseFailures: nil)
                == "CKError.partialFailure (2): Failed to send changes")
    }
}
