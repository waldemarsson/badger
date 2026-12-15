import BadgerCore
import SwiftUI
import UIKit

/// Shown when the database can't open. Nothing falls back to a temporary store, so no edit can
/// be lost; Retry opens it again. Full screen: no tabs, no navigation.
struct StoreRecoveryView: View {
    let diagnostics: String
    let retry: () -> Void
    @State private var copied = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Spacing.lg) {
                Image(systemName: "externaldrive.badge.exclamationmark")
                    .font(.system(size: 38))
                    .foregroundStyle(Color.theme.warning)
                    .frame(width: 84, height: 84)
                    .background(Color.theme.warningTint, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
                    .frame(maxWidth: .infinity)
                    .accessibilityHidden(true)
                VStack(spacing: Spacing.sm) {
                    Text(AppStore.failureTitle)
                        .font(.theme.title)
                        .foregroundStyle(Color.theme.ink)
                    Text(
                        "Your tasks and handovers haven't been changed. Try again; if it keeps failing, restart your iPhone or free up some storage."
                    )
                    .font(.theme.subhead)
                    .foregroundStyle(Color.theme.ink2)
                }
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity)
                Button(action: retry) {
                    Text("Retry").font(.theme.headline).frame(maxWidth: .infinity, minHeight: 50)
                }
                .buttonStyle(.borderedProminent)
                .buttonBorderShape(.roundedRectangle(radius: Radius.control))
                .tint(Color.theme.accent)
                .foregroundStyle(Color.theme.onAccent)
                .accessibilityIdentifier("recovery.retry")
                VStack(alignment: .leading, spacing: Spacing.sm) {
                    SectionHeader(title: "Details", tone: .muted) {
                        Button {
                            UIPasteboard.general.string = diagnostics
                            copied = true
                        } label: {
                            Label(copied ? "Copied" : "Copy", systemImage: copied ? "checkmark" : "doc.on.doc")
                        }
                        .buttonStyle(.compactBordered)
                        .accessibilityIdentifier("recovery.copy")
                    }
                    ScrollView(.vertical) {
                        Text(diagnostics)
                            .font(.theme.mono)
                            .foregroundStyle(Color.theme.ink)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(Spacing.md)
                            .accessibilityIdentifier("recovery.diagnostics")
                    }
                    .frame(maxHeight: 240)
                    .background(
                        Color.theme.codeBg, in: RoundedRectangle(cornerRadius: Radius.control, style: .continuous)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: Radius.control, style: .continuous)
                            .strokeBorder(Color.theme.separator, lineWidth: 1))
                }
            }
            .padding(.horizontal, Spacing.lg)
            .padding(.vertical, 48)
        }
        .background(Color.theme.bg)
        .accessibilityIdentifier("screen.recovery")
    }
}

#Preview {
    StoreRecoveryView(diagnostics: "Couldn't open the database at badger.db: disk I/O error") {}
}
