import BadgerCore
import SwiftUI
import Testing
import UIKit

@testable import Badger

/// The JSON editor on screen with a real note behind it: what Format, Minify and sync do to undo.
@MainActor
struct JSONEditorTests {
    private struct Host: View {
        @Bindable var editor: NoteEditorViewModel
        let input: SourceInput

        var body: some View { JSONEditor(text: $editor.text, error: nil, prefix: "note", input: input) }
    }

    private static let source = "{\n  // why\n  \"a\": [1, 2,], /* å 🚀 */\n}"

    private let input = SourceInput()
    private let store: AppStore
    private let notes: NoteRepository
    private let editor: NoteEditorViewModel
    private let window: UIWindow
    private let view: UITextView

    init() async throws {
        store = AppStore(clock: SystemClock(), openDatabase: { try BadgerDatabase.inMemory() })
        await store.bootstrap()
        notes = try #require(store.services).notes
        let note = try notes.createTitled("Payload", body: Self.source)
        editor = try #require(await store.openNote(id: note.id))
        await editor.setKind(.json)
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        window = UIWindow(windowScene: scene)
        window.rootViewController = UIHostingController(rootView: Host(editor: editor, input: input))
        window.makeKeyAndVisible()
        window.layoutIfNeeded()
        view = try #require(input.view)
    }

    private var tools: JSONTools { JSONTools(editor: editor, input: input, prefix: "note") }

    /// Waits for the autosave to store `body`.
    private func saved(_ body: String) async throws -> Bool {
        for _ in 0..<100 {
            if try notes.note(id: editor.note.id).body == body { return true }
            try await Task.sleep(for: .milliseconds(50))
        }
        return false
    }

    @Test(arguments: [true, false])
    func oneUndoBringsBackTheTextAndSavesIt(focused: Bool) async throws {
        defer { window.isHidden = true }
        if focused { #expect(view.becomeFirstResponder()) }
        let look = view.attributedText.attributes(at: 0, effectiveRange: nil) as NSDictionary
        let undo = try #require(view.undoManager)
        let changes = [
            (tools.minify, #"{"a":[1,2]}"#),
            (tools.format, "{\n  // why\n  \"a\": [\n    1,\n    2,\n  ], /* å 🚀 */\n}"),
        ]
        for (change, result) in changes {
            change()
            #expect(view.text == result && editor.text == result)
            #expect(try await saved(result))
            #expect(view.text == result)
            undo.undo()
            #expect(view.text == Self.source && editor.text == Self.source)
            #expect(try await saved(Self.source))
            #expect(!undo.canUndo)
            #expect(view.isFirstResponder == focused, "undo without the keyboard must not open it")
            #expect(view.attributedText.attributes(at: 0, effectiveRange: nil) as NSDictionary == look)
        }
    }

    @Test func minifyIsItsOwnUndoStepBetweenTyping() async throws {
        defer { window.isHidden = true }
        #expect(view.becomeFirstResponder())
        view.selectedRange = NSRange(location: 0, length: 0)
        view.insertText(" ")
        try await Task.sleep(for: .milliseconds(50))
        tools.minify()
        try await Task.sleep(for: .milliseconds(50))
        view.insertText("x")
        try await Task.sleep(for: .milliseconds(50))
        let typed = view.text
        let undo = try #require(view.undoManager)
        undo.undo()
        #expect(view.text == #"{"a":[1,2]}"#)
        undo.undo()
        #expect(view.text == " " + Self.source)
        undo.undo()
        #expect(view.text == Self.source)
        for _ in 0..<3 { undo.redo() }
        #expect(view.text == typed && editor.text == typed)
    }

    @Test func textFromSyncReplacesTheEditorsAndClearsUndo() async throws {
        defer { window.isHidden = true }
        tools.minify()
        #expect(try await saved(#"{"a":[1,2]}"#))
        try notes.updateBody(id: editor.note.id, "[3]")
        await store.refresh()
        try await Task.sleep(for: .milliseconds(100))
        #expect(view.text == "[3]")
        #expect(view.undoManager?.canUndo == false)
    }

    @Test func typedTextStaysAsTyped() {
        defer { window.isHidden = true }
        #expect(view.autocorrectionType == .no)
        #expect(view.autocapitalizationType == .none)
        #expect(view.smartQuotesType == .no)
        #expect(view.smartDashesType == .no)
        #expect(view.smartInsertDeleteType == .no)
    }
}
