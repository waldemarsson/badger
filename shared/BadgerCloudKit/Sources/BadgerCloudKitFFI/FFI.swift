import BadgerCloudKit
import Foundation

/// C ABI for the Mac app's Rust side (`src-tauri/src/cloud_sync/swift.rs`). Every function takes
/// and returns NUL-terminated UTF-8 JSON; returned strings must be released with `badger_ck_free`.
/// The calls block until CloudKit answers, so Rust calls them from a blocking thread.
///
/// Response shapes: `{"ok": <value>}` or
/// `{"error": "<message for the user>", "status": "<AccountStatus>"?, "offline": true?}`.
enum FFIBridge {
    struct Failure: Encodable {
        let error: String
        let status: AccountStatus?
        var offline: Bool?
    }

    struct Success<Value: Encodable>: Encodable {
        let ok: Value
    }

    static func accountStatus(transport: CloudKitTransport) async -> String {
        encode(Success(ok: await transport.accountStatus()))
    }

    static func sync(requestJSON: String, transport: CloudKitTransport) async -> String {
        let request: SyncRequest
        do {
            request = try JSONDecoder().decode(SyncRequest.self, from: Data(requestJSON.utf8))
        } catch {
            return encode(Failure(error: "Invalid sync request: \(error)", status: nil))
        }
        do {
            return encode(Success(ok: try await transport.sync(request)))
        } catch let error as TransportError {
            switch error {
            case .unavailable(let status): return encode(Failure(error: error.description, status: status))
            case .offline: return encode(Failure(error: error.description, status: nil, offline: true))
            case .failed: return encode(Failure(error: error.description, status: nil))
            }
        } catch {
            return encode(Failure(error: "\(error)", status: nil))
        }
    }

    static func encode<Value: Encodable>(_ value: Value) -> String {
        guard let data = try? JSONEncoder().encode(value), let string = String(data: data, encoding: .utf8) else {
            return #"{"error":"Could not encode the sync response"}"#
        }
        return string
    }
}

/// One live transport per zone for the life of the process, so its record cache survives between passes.
actor TransportRegistry {
    static let shared = TransportRegistry()
    private var transports: [String: LiveCloudKitTransport] = [:]

    func transport(zone: String) -> LiveCloudKitTransport {
        if let transport = transports[zone] { return transport }
        let transport = LiveCloudKitTransport(zoneName: zone)
        transports[zone] = transport
        return transport
    }
}

/// Carries the async result back to the blocked C caller. `@unchecked Sendable`: the lock guards
/// `value`, and the semaphore orders the write before the read.
private final class ResultBox: @unchecked Sendable {
    private let lock = NSLock()
    private var value = ""

    func set(_ newValue: String) {
        lock.withLock { value = newValue }
    }

    func get() -> String {
        lock.withLock { value }
    }
}

private func blocking(_ work: @escaping @Sendable () async -> String) -> UnsafeMutablePointer<CChar>? {
    let box = ResultBox()
    let done = DispatchSemaphore(value: 0)
    Task.detached {
        box.set(await work())
        done.signal()
    }
    done.wait()
    return strdup(box.get())
}

private func string(_ pointer: UnsafePointer<CChar>?) -> String {
    pointer.map { String(cString: $0) } ?? ""
}

@_cdecl("badger_ck_account_status")
public func badgerCKAccountStatus(_ zone: UnsafePointer<CChar>?) -> UnsafeMutablePointer<CChar>? {
    let zone = string(zone)
    return blocking {
        await FFIBridge.accountStatus(transport: TransportRegistry.shared.transport(zone: zone))
    }
}

@_cdecl("badger_ck_sync")
public func badgerCKSync(
    _ zone: UnsafePointer<CChar>?, _ request: UnsafePointer<CChar>?
) -> UnsafeMutablePointer<CChar>? {
    let zone = string(zone)
    let request = string(request)
    return blocking {
        await FFIBridge.sync(requestJSON: request, transport: TransportRegistry.shared.transport(zone: zone))
    }
}

@_cdecl("badger_ck_free")
public func badgerCKFree(_ pointer: UnsafeMutablePointer<CChar>?) {
    free(pointer)
}
