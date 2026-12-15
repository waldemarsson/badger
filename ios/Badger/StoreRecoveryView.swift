import BadgerCore
import SwiftUI

/// Shown when the database can't open. Nothing falls back to a temporary store, so no edit can
/// be lost; Retry opens it again.
struct StoreRecoveryView: View {
    let diagnostics: String
    let retry: () -> Void

    var body: some View {
        ScrollView {
            VStack(spacing: 20) {
                ContentUnavailableView {
                    Label(AppStore.failureTitle, systemImage: "externaldrive.badge.exclamationmark")
                } description: {
                    Text(
                        "Your tasks and handovers haven't been changed. Try again; if it keeps failing, restart your iPhone or free up some storage."
                    )
                } actions: {
                    Button("Retry", action: retry)
                        .buttonStyle(.borderedProminent)
                        .accessibilityIdentifier("recovery.retry")
                }
                GroupBox("Details") {
                    Text(diagnostics)
                        .font(.footnote.monospaced())
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .accessibilityIdentifier("recovery.diagnostics")
                }
                .padding(.horizontal)
            }
            .padding(.vertical, 40)
        }
        .accessibilityIdentifier("screen.recovery")
    }
}

#Preview {
    StoreRecoveryView(diagnostics: "Couldn't open the database at badger.db: disk I/O error") {}
}
