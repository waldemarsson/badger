import SwiftUI

// The locked A+C design tokens (`docs/ios-design/DESIGN-CONTRACT.md` §2). Values live in the
// Asset Catalog colour sets, named exactly as the tokens in `workbench/tokens.js` (`tokens.ac`).

extension Color {
    static let theme = ThemeColors()
}

struct ThemeColors {
    let bg = Color("bg")
    let surface = Color("surface")
    let surfaceAlt = Color("surfaceAlt")
    let separator = Color("separator")
    let controlBorder = Color("controlBorder")
    let segmentOn = Color("segmentOn")
    let ink = Color("ink")
    let ink2 = Color("ink2")
    let ink3 = Color("ink3")
    let accent = Color("accent")
    let onAccent = Color("onAccent")
    let accentTint = Color("accentTint")
    let primary = Color("primary")
    let onPrimary = Color("onPrimary")
    let success = Color("success")
    let successTint = Color("successTint")
    let warning = Color("warning")
    let warningTint = Color("warningTint")
    let danger = Color("danger")
    let dangerTint = Color("dangerTint")
    let link = Color("link")
    let linkTint = Color("linkTint")
    let pin = Color("pin")
    let tabBar = Color("tabBar")
    let tabInk = Color("tabInk")
    let codeBg = Color("codeBg")
    let toast = Color("toast")
    let onToast = Color("onToast")
    let toastAction = Color("toastAction")
    let scrim = Color("scrim")
}

extension Font {
    static let theme = ThemeFonts()
}

/// Every style is an Apple text style, so it scales with Dynamic Type.
struct ThemeFonts {
    let largeTitle = Font.title.bold()
    let title = Font.title3.weight(.semibold)
    let headline = Font.callout.weight(.semibold)
    let body = Font.callout
    let subhead = Font.subheadline
    let footnote = Font.footnote
    let caption = Font.caption.weight(.medium)
    /// Use with `.textCase(.uppercase)` and `.tracking(0.9)` (see `MicroText`).
    let micro = Font.caption2.bold()
    let mono = Font.footnote.monospaced()
}

enum Spacing {
    static let xs: CGFloat = 4
    static let sm: CGFloat = 8
    static let md: CGFloat = 12
    static let lg: CGFloat = 20
    static let xl: CGFloat = 28
    /// Row vertical padding.
    static let rowY: CGFloat = 11
    /// Screen edge inset for rows and headers.
    static let rowX: CGFloat = 20
}

/// Always drawn as `RoundedRectangle(cornerRadius:style: .continuous)`.
enum Radius {
    static let chip: CGFloat = 6
    static let control: CGFloat = 10
    static let card: CGFloat = 12
    static let sheet: CGFloat = 16
}

enum HitTarget {
    /// Every tappable thing, both axes.
    static let minimum: CGFloat = 44
    /// Drawn height of compact text buttons (`Snooze ▾`, `Dismiss`, `Sync now`, `Copy`).
    static let compactButton: CGFloat = 34
}

extension View {
    /// A control drawn smaller than 44 pt keeps a 44 × 44 pt tap area.
    func minimumHitTarget() -> some View {
        frame(minWidth: HitTarget.minimum, minHeight: HitTarget.minimum).contentShape(.rect)
    }
}
