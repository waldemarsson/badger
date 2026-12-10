import Foundation
import Testing

@testable import BadgerCloudKit

/// `cloudkit-schema.ckdb` is what gets imported into CloudKit and deployed to Production; a field
/// missing there is silently dropped by the server, so it must match the codec exactly.
struct SchemaDriftTests {
    static func parseSchema() throws -> [String: [String: String]] {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("cloudkit-schema.ckdb")
        let text = try String(contentsOf: url, encoding: .utf8)
        var types: [String: [String: String]] = [:]
        var current: String?
        for rawLine in text.split(separator: "\n") {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("RECORD TYPE ") {
                current = line.dropFirst("RECORD TYPE ".count).split(separator: " ").first.map(String.init)
                types[current ?? ""] = [:]
            } else if line.hasPrefix(")") {
                current = nil
            } else if let type = current, !line.hasPrefix("\""), !line.hasPrefix("GRANT") {
                let parts = line.trimmingCharacters(in: CharacterSet(charactersIn: ",")).split(separator: " ")
                if parts.count >= 2 { types[type]?[String(parts[0])] = String(parts[1]) }
            }
        }
        return types
    }

    @Test func schemaFileMatchesCodec() throws {
        let schema = try Self.parseSchema()
        #expect(Set(schema.keys) == Set(RecordType.allCases.map(\.rawValue)))
        for type in RecordType.allCases {
            let expected = Dictionary(uniqueKeysWithValues: type.fields.map { ($0.name, $0.kind.rawValue) })
            #expect(schema[type.rawValue] == expected, "\(type.rawValue)")
        }
    }

    @Test func containerAndZonesMatchTheApps() {
        #expect(BadgerCloudKit.containerIdentifier == "iCloud.io.github.narvallabs.badger")
        #expect(BadgerCloudKit.releaseZoneName == "BadgerZone")
        #expect(BadgerCloudKit.debugZoneName == "BadgerZoneDev")
    }
}
