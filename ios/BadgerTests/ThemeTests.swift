import Foundation
import SwiftUI
import Testing
import UIKit

@testable import Badger

/// The Asset Catalog colour sets against the design source of truth, `tokens.js` (`tokens.ac`),
/// read from the checkout (the simulator shares the Mac's file system).
struct ThemeTests {
    typealias RGBA = [Int]

    /// `tokens.ac` = `tokens.a`'s palette plus the A+C overrides, per appearance.
    static func tokens() throws -> (light: [String: RGBA], dark: [String: RGBA]) {
        let url = URL(filePath: #filePath)
            .deletingLastPathComponent()
            .appending(path: "../../docs/ios-design/workbench/tokens.js")
            .standardized
        let source = try String(contentsOf: url, encoding: .utf8)
        let a = try #require(source.range(of: "    a: {"))
        let b = try #require(source.range(of: "    b: {"))
        let directionA = source[a.upperBound..<b.lowerBound]
        let dark = try #require(directionA.range(of: "dark: {"))
        var light = try parse(directionA[..<dark.lowerBound])
        var darkValues = try parse(directionA[dark.upperBound...])
        for line in source.split(separator: "\n") {
            if line.contains("...tokens.a.color.light,") { light.merge(try parse(line)) { $1 } }
            if line.contains("...tokens.a.color.dark,") { darkValues.merge(try parse(line)) { $1 } }
        }
        return (light, darkValues)
    }

    /// `name: "#RRGGBB"` and `name: "rgba(r,g,b,a)"` pairs → 0–255 components (alpha × 255).
    static func parse(_ text: Substring) throws -> [String: RGBA] {
        var values: [String: RGBA] = [:]
        let hex = /(\w+): "#([0-9A-Fa-f]{6})"/
        for match in text.matches(of: hex) {
            let digits = Int(match.2, radix: 16) ?? 0
            values[String(match.1)] = [digits >> 16 & 255, digits >> 8 & 255, digits & 255, 255]
        }
        let rgba = /(\w+): "rgba\((\d+),\s*(\d+),\s*(\d+),\s*([\d.]+)\)"/
        for match in text.matches(of: rgba) {
            let alpha = Int(((Double(match.5) ?? 0) * 255).rounded())
            values[String(match.1)] = [Int(match.2) ?? 0, Int(match.3) ?? 0, Int(match.4) ?? 0, alpha]
        }
        return values
    }

    static func resolved(_ name: String, _ style: UIUserInterfaceStyle) -> RGBA? {
        guard let color = UIColor(named: name, in: .main, compatibleWith: nil) else { return nil }
        let traits = UITraitCollection(userInterfaceStyle: style)
        var (r, g, b, a): (CGFloat, CGFloat, CGFloat, CGFloat) = (0, 0, 0, 0)
        guard color.resolvedColor(with: traits).getRed(&r, green: &g, blue: &b, alpha: &a) else { return nil }
        return [r, g, b, a].map { Int(($0 * 255).rounded()) }
    }

    @Test func everyTokenIsAColourSetMatchingTokensJSInLightAndDark() throws {
        let tokens = try Self.tokens()
        #expect(tokens.light.count == 30)
        #expect(Set(tokens.light.keys) == Set(tokens.dark.keys))
        for (name, expected) in tokens.light {
            #expect(Self.resolved(name, .light) == expected, "\(name) light")
            #expect(Self.resolved(name, .dark) == tokens.dark[name], "\(name) dark")
        }
    }

    @Test func accentColorIsTheAccentToken() throws {
        for style in [UIUserInterfaceStyle.light, .dark] {
            #expect(Self.resolved("AccentColor", style) == Self.resolved("accent", style))
        }
    }

    /// `Color.theme` has one member per token, named as the token.
    @MainActor @Test func themeColorsCoverEveryToken() throws {
        let members = Set(Mirror(reflecting: Color.theme).children.compactMap(\.label))
        #expect(members == Set(try Self.tokens().light.keys))
    }
}
