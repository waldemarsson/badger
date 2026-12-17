import BadgerCore
import SwiftUI
import UIKit

/// The scratchpad (DESIGN-CONTRACT §3 "Scratchpad sheet"): one local text in Markdown or JSON,
/// autosaved and kept out of Search, that can be copied or saved as a root note (which empties it).
struct ScratchpadSheet: View {
    /// How long Copy reads "Copied". Debug UI tests keep it longer: one query on a slow CI runner
    /// can outlast 2 s (as `UndoToast` does).
    private static var copiedFor: Double {
        #if DEBUG
            if AppLaunchConfig.current.isUITest { return 60 }
        #endif
        return 2
    }

    @Bindable var pad: ScratchpadViewModel
    @Environment(AppNavigator.self) private var nav
    @Environment(\.dismiss) private var dismiss
    @State private var confirmClear = false
    @State private var naming = false
    @State private var title = ""
    @State private var copied = false

    var body: some View {
        NavigationStack {
            VStack(spacing: Spacing.sm) {
                modeBar
                if pad.kind == .markdown, let error = pad.errorMessage {
                    ErrorBanner(message: error, identifier: "scratchpad.error").padding(.horizontal, Spacing.rowX)
                }
                if pad.kind == .json {
                    JSONEditor(text: $pad.text, error: pad.errorMessage ?? pad.jsonError?.message, prefix: "scratchpad")
                } else {
                    MarkdownEditor(text: $pad.text, identifier: "scratchpad.editor")
                }
                footer
            }
            .background(Color.theme.bg)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("screen.scratchpad")
            .navigationTitle("Scratchpad")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Clear", role: .destructive) {
                        if pad.text.isEmpty { Task { await pad.clear() } } else { confirmClear = true }
                    }
                    .tint(Color.theme.danger)
                    .accessibilityIdentifier("scratchpad.clear")
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") {
                        Task {
                            await pad.flush()
                            dismiss()
                        }
                    }
                    .accessibilityIdentifier("scratchpad.done")
                }
            }
            .confirmationDialog("Clear the scratchpad?", isPresented: $confirmClear, titleVisibility: .visible) {
                Button("Clear", role: .destructive) { Task { await pad.clear() } }
                    .accessibilityIdentifier("scratchpad.confirmClear")
            }
            .alert(pad.kind == .json ? "Save as JSON note" : "Save as note", isPresented: $naming) {
                TextField("Title", text: $title).accessibilityIdentifier("scratchpad.titleField")
                Button("Save") { Task { await save() } }.accessibilityIdentifier("scratchpad.saveConfirm")
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("A new note at the top level. The scratchpad is emptied.")
            }
        }
        .onDisappear { Task { await pad.flush() } }
    }

    private var modeBar: some View {
        VStack(alignment: .leading, spacing: Spacing.sm) {
            HStack(spacing: Spacing.sm) {
                Picker(
                    "Kind", selection: Binding(get: { pad.kind }, set: { kind in Task { await pad.setKind(kind) } })
                ) {
                    Text("Markdown").tag(NoteKind.markdown)
                    Text("JSON").tag(NoteKind.json)
                }
                .pickerStyle(.segmented)
                .fixedSize()
                .accessibilityIdentifier("scratchpad.kind")
                Spacer(minLength: 0)
                if pad.kind == .json {
                    JSONTools(format: pad.format, minify: pad.minify, prefix: "scratchpad")
                }
            }
            Label("Autosaved · not in Search", systemImage: "checkmark.icloud")
                .font(.theme.footnote)
                .foregroundStyle(Color.theme.ink2)
        }
        .padding(.horizontal, Spacing.rowX)
        .padding(.top, Spacing.sm)
    }

    private var footer: some View {
        HStack(spacing: Spacing.sm) {
            Button {
                UIPasteboard.general.string = pad.text
                copied = true
            } label: {
                Label(copied ? "Copied" : "Copy", systemImage: copied ? "checkmark" : "doc.on.doc")
            }
            .buttonStyle(.compactBordered)
            .disabled(pad.text.isEmpty)
            .accessibilityIdentifier("scratchpad.copy")
            Spacer()
            Button {
                title = ""
                naming = true
            } label: {
                Label("Save as note", systemImage: "square.and.arrow.down")
            }
            .buttonStyle(.compactFilled)
            .disabled(pad.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            .accessibilityIdentifier("scratchpad.saveAsNote")
        }
        .padding(.horizontal, Spacing.rowX)
        .padding(.bottom, Spacing.sm)
        .task(id: copied) {
            guard copied else { return }
            try? await Task.sleep(for: .seconds(Self.copiedFor))
            copied = false
        }
    }

    /// On success the sheet closes on the new note; on a taken or invalid title the error shows and
    /// the text stays.
    private func save() async {
        guard let note = await pad.saveAsNote(title: title) else { return }
        dismiss()
        nav.showNote(NoteRoute(id: note.id))
    }
}
