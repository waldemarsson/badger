import BadgerCore
import SwiftUI

/// Search (DESIGN-CONTRACT §3 "Search results"): `#tag` chips, notes best match first (title,
/// folder path, highlighted snippet) and the open tasks matching the same words.
struct SearchView: View {
    let store: AppStore
    @Bindable var search: SearchViewModel
    let tasks: TasksViewModel
    @Environment(AppNavigator.self) private var nav
    @State private var editing: TaskItem?

    var body: some View {
        @Bindable var nav = nav
        NavigationStack(path: $nav.searchPath) {
            List {
                if !search.tags.isEmpty, !blankQuery || !search.activeTags.isEmpty {
                    TagChips(tags: search.tags, active: search.activeTags, toggle: search.toggleTag)
                        .flatRow(top: Spacing.xs, bottom: Spacing.sm, separator: false)
                }
                ErrorBanner(message: search.errorMessage, identifier: "search.error")
                    .flatRow(separator: false)
                if blankQuery {
                    suggestions
                } else if search.hits.isEmpty && search.tasks.isEmpty {
                    noResults
                } else {
                    results
                }
            }
            .flatList()
            .accessibilityIdentifier("screen.search")
            .navigationTitle("Search")
            .toolbarTitleDisplayMode(.inlineLarge)
            .contentMargins(.bottom, TabBottomOverlay.scrollClearance, for: .scrollContent)
            .overlay(alignment: .bottom) {
                TabBottomOverlay()
            }
            // Always shown: the collapsing drawer hid it after a tab switch.
            .searchable(
                text: $search.query, placement: .navigationBarDrawer(displayMode: .always),
                prompt: "Notes, tasks and #tags"
            )
            .autocorrectionDisabled()
            .textInputAutocapitalization(.never)
            .navigationDestination(for: NoteRoute.self) { route in
                NoteDetailView(store: store, route: route) { nav.searchPath.append($0) }
            }
            .sheet(item: $editing) { task in
                TaskDetailView(tasks: tasks, taskId: task.id)
            }
        }
    }

    private var blankQuery: Bool {
        search.query.trimmingCharacters(in: .whitespaces).isEmpty
    }

    @ViewBuilder private var results: some View {
        if !search.hits.isEmpty {
            Section {
                ForEach(search.hits) { hit in
                    NavigationLink(value: NoteRoute(id: hit.id)) {
                        HitRow(hit: hit)
                    }
                    .flatRow()
                    .accessibilityIdentifier("search.hit.\(hit.note.title)")
                }
            } header: {
                SectionHeader(
                    title: "Notes", sub: "best match first", count: search.hits.count, titleIdentifier: "search.notes")
            }
        }
        if !search.tasks.isEmpty {
            Section {
                ForEach(search.tasks) { task in
                    TaskRow(
                        task: task, now: tasks.now, noteTitle: tasks.linkedNoteTitle(task),
                        openNote: task.noteSyncId.map { id in { nav.showNote(syncId: id, store: store) } }
                    ) {
                        Task { await tasks.complete(task) }
                    }
                    .onTapGesture { editing = task }
                    .accessibilityAction(named: "Edit") { editing = task }
                    .flatRow(top: 0, bottom: 0)
                    .listRowInsets(EdgeInsets(top: 0, leading: Spacing.md, bottom: 0, trailing: Spacing.rowX))
                }
            } header: {
                SectionHeader(
                    title: "Tasks", tone: .warning, count: search.tasks.count, titleIdentifier: "search.tasks")
            }
        }
    }

    /// A blank query: the tags in use.
    @ViewBuilder private var suggestions: some View {
        if !search.tags.isEmpty {
            Section {
                TagChips(tags: search.tags, active: [], toggle: search.toggleTag)
                    .flatRow(top: Spacing.xs, bottom: Spacing.sm, separator: false)
            } header: {
                SectionHeader(title: "Tags", tone: .accent)
            }
        } else {
            Text("Search your notes and open tasks.")
                .font(.theme.body)
                .foregroundStyle(Color.theme.ink2)
                .flatRow(separator: false)
        }
    }

    private var noResults: some View {
        ContentUnavailableView {
            Label {
                Text("No results for “\(search.query)”").font(.theme.headline).foregroundStyle(Color.theme.ink)
            } icon: {
                Image(systemName: "magnifyingglass").font(.system(size: 34)).foregroundStyle(Color.theme.ink3)
            }
        } description: {
            if !search.tags.isEmpty {
                Text("Try a tag").font(.theme.subhead).foregroundStyle(Color.theme.ink2)
            }
        } actions: {
            TagChips(tags: Array(search.tags.prefix(6)), active: [], toggle: { tag in search.query = "#\(tag)" })
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("search.empty")
        .flatRow(separator: false)
    }
}

/// Bold title, folder path, 2-line snippet with the matches on `warningTint`.
private struct HitRow: View {
    let hit: NoteHit

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                Text(Self.highlighted(hit.title))
                    .font(.theme.headline)
                    .foregroundStyle(Color.theme.ink)
                    .lineLimit(1)
                if hit.note.kind == .json { JSONBadge() }
            }
            if !hit.folderPath.isEmpty {
                Label(hit.folderPath.joined(separator: " / "), systemImage: "folder")
                    .font(.theme.caption)
                    .foregroundStyle(Color.theme.ink3)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            let snippet = hit.snippet.text.isEmpty ? hit.note.excerpt : nil
            if let snippet, !snippet.isEmpty {
                Text(snippet).font(.theme.footnote).foregroundStyle(Color.theme.ink2).lineLimit(2)
            } else if !hit.snippet.text.isEmpty {
                Text(Self.highlighted(hit.snippet))
                    .font(.theme.footnote)
                    .foregroundStyle(Color.theme.ink2)
                    .lineLimit(2)
            }
        }
        .padding(.vertical, 2)
    }

    static func highlighted(_ text: HighlightedText) -> AttributedString {
        var out = AttributedString()
        var cursor = text.text.startIndex
        for range in text.highlights.sorted(by: { $0.lowerBound < $1.lowerBound }) where range.lowerBound >= cursor {
            out += AttributedString(String(text.text[cursor..<range.lowerBound]))
            var hit = AttributedString(String(text.text[range]))
            hit.backgroundColor = Color.theme.warningTint
            hit.foregroundColor = Color.theme.ink
            out += hit
            cursor = range.upperBound
        }
        out += AttributedString(String(text.text[cursor...]))
        return out
    }
}

/// `#tag` chips: `accent` fill when active, 44 pt tap height.
struct TagChips: View {
    let tags: [String]
    let active: [String]
    let toggle: (String) -> Void

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: Spacing.xs) {
                ForEach(tags, id: \.self) { tag in
                    let on = active.contains(tag)
                    Button {
                        toggle(tag)
                    } label: {
                        Text("#\(tag)")
                            .font(.theme.footnote.weight(.semibold))
                            .foregroundStyle(on ? Color.theme.onAccent : Color.theme.accent)
                            .padding(.horizontal, 10)
                            .frame(height: 30)
                            .background(on ? Color.theme.accent : Color.theme.accentTint, in: .capsule)
                            .frame(minHeight: HitTarget.minimum)
                            .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(on ? .isSelected : [])
                    .accessibilityIdentifier("search.tag.\(tag)")
                }
            }
        }
    }
}
