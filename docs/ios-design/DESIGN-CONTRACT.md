# Badger iOS · Design Contract (locked)

The locked look for Badger on iPhone: **A+C · Refined Blend** with **R1 · Todoist Split** task rows
(owner decision on SWF-94). `PHASE-1-DIRECTIONS.md` records how we got here.

- **Workbench (historical record):** `workbench/index.html` (works from `file://`) is a design
  record from before SWF-104 showing Light and Dark views at iPhone 17 size (402 × 874 pt). Its
  More, Scratchpad, Timesheet, Reports and Travel views are **not** part of this contract.
- **Proof:** `node docs/ios-design/capture.mjs --out .evidence` renders the workbench views, checks
  them (console errors over HTTP and `file://`, overflow at 402 pt, 44 pt tap targets, WCAG AA
  token contrast) and writes the sheets `p2-01` … `p2-08`.
- **Source of truth for values:** `workbench/tokens.js` (`tokens.ac`) is still the source for token
  values (`ios/BadgerTests/ThemeTests.swift` reads it). If this file and `tokens.js` disagree,
  `tokens.js` wins and this file is the bug.

## 1. Navigation and information architecture

### Tab bar

```
Today · Tasks · Notes · Settings          [ Search ]
```

```swift
TabView(selection: $nav.selection) {
    Tab("Today", systemImage: "sun.max", value: AppTab.today) { TodayView(...) }
    Tab("Tasks", systemImage: "checklist", value: AppTab.tasks) { TasksView(...) }
    Tab("Notes", systemImage: "note.text", value: AppTab.notes) { NotesView(...) }
    Tab("Settings", systemImage: "gearshape", value: AppTab.settings) { SettingsView(...) }
    Tab(value: AppTab.search, role: .search) { SearchView(...) }
}
```

**Ceiling rule:** four primary tabs (`Today · Tasks · Notes · Settings`) plus Search
(`role: .search`), forever. New features live inside the existing screens or system surfaces rather
than adding another tab.

**Not on iOS** (owner decision, SWF-110): Timesheet, Reports, Playground, Scratchpad and Travel
stay Mac-only; none of them have screens, rows, hooks or buttons on iPhone.

### Global entry points

| Entry point | Where | How |
|---|---|---|
| **Settings** | Its own tab (`gearshape`) with its own `NavigationStack` | Selected from the tab bar; Today has no settings button |
| **Quick add** | Inline field at the top of Tasks; global circular `+` button (`QuickAddFAB`) bottom-right on all five tabs | Tasks field shows a live parse preview; `+` opens a menu with **New Task** (`QuickAddTaskSheet`, defaulting due date to today from Today) and **New Note** (creates a root note in Edit mode on Notes) |
| **Sync status** | Cloud icon at the top right of Today, Tasks and Notes, only while iCloud Sync is on (not on Search, Settings or an open note) | Tap opens a popover with the state, last sync, waiting count, `Sync now` and `Open Settings` (§3 "Sync status") |
| **Search** | The Search tab | One results list: `#tag` chips, notes (FTS5, best match first), matching open tasks, then semantic "Related" (planned, not built) |

### Where every feature lives

| Feature | Status | Home | Notes |
|---|---|---|---|
| Today (sent reminders, needs attention, handover, today's handover) | Shipped | Today tab | Order fixed top to bottom: sent reminders strip, Needs attention (`All ›`), Handover, Today's handover |
| Tasks (reminders strip, quick add, scope, groups, completed) | Shipped | Tasks tab | Task Detail opens as a root sheet from task rows on Tasks and Search (Today rows do not open it) |
| Quick Add Task | Shipped | Root sheet from global `+` button, or `New task…` in a note's `⋯` menu | Natural-language parse preview plus optional Due date, Due time and Notes |
| Link a task | Shipped | Root sheet from `Link a task…` in a note's `⋯` menu | Links and unlinks tasks; a task has one note, so linking one moves its link |
| Task Detail & reminders | Shipped | Root sheet over Tasks, Search, note-reader task chips, or a notification tap | `Cancel` / `Save` in the sheet's nav bar |
| Settings | Shipped | Settings tab | Own `NavigationStack` with Appearance, Daily hours target, iCloud Sync and Notifications |
| Store Recovery | Shipped | Replaces the whole `TabView` | No tab bar, no navigation |
| Notes + Folders | Shipped | Notes tab | Inline expandable folder tree; note → pushed reader/editor |
| Note Reader / Editor / JSON | Shipped | Pushed from Notes, Search, backlinks, wikilinks, task chips | Hides the tab bar (full-height editor) |
| Search (FTS5, `#tags`) | Shipped | Search tab | Notes (FTS5) and matching open tasks |
| Notification actions | Shipped (SWF-107) | `UNNotificationCategory` on reminders | Two action sets: `Done`, `Snooze 20 min`, `Snooze 1 hour`, plus `Snooze Tomorrow 09:00` (early/custom/undated) or `Move to tomorrow` (at-due/overdue) |
| Semantic Search "Related" | Planned (not built) | Section at the end of Search results | Same list, never a separate screen |
| Markdown image attachments | Planned (not built) | Card inside the reader | Styled in the workbench (`img-card`); not yet rendered in `NoteReaderView` |
| Widgets (Home, Lock Screen) | Planned (not built) | WidgetKit extension | Shares Asset Catalog tokens when built |
| Quick Capture | Planned (not built) | Control Center control, Action button, Share sheet, small widget | Opens a compact capture sheet |

## 2. Design tokens → `Theme.swift`

Every token is one `Theme.swift` member. Colours are Asset Catalog colour sets named exactly as the
token (`Color("accentTint")`), each with an Any (Light) and a Dark appearance, exposed as
`Color.theme.<name>`. All values are opaque except `scrim`.

### Colours (Light / Dark) and verified contrast

Ratios are WCAG 2.x, measured by `capture.mjs` (`contrastProbe`) on the pair shown. Text pairs need
4.5:1; `ink3` (placeholders, disabled text, tertiary icons) needs 3:1.

| Token | Light | Dark | Used for | Checked pair · Light / Dark |
|---|---|---|---|---|
| `bg` | `#FFFFFF` | `#0A0A0A` | Screen background, sheets | — |
| `surface` | `#FFFFFF` | `#171717` | Menus, dialogs, bordered buttons, widgets | — |
| `surfaceAlt` | `#F1F5F9` | `#262626` | Segmented track, pickers, chips, count pills | `ink` 16.30 / 13.88 · `ink2` 6.92 / 6.00 |
| `separator` | `#E2E8F0` | `#262626` | Hairlines (1 px) | — |
| `controlBorder` | `#CBD5E1` | `#404040` | Bordered buttons, inputs, strip outline, toggle off | — |
| `segmentOn` | `#FFFFFF` | `#404040` | Selected segment | `ink` 17.85 / 9.51 |
| `ink` | `#0F172A` | `#F5F5F5` | Primary text | `bg` 17.85 / 18.16 · `surface` 17.85 / 16.44 |
| `ink2` | `#475569` | `#A3A3A3` | Secondary text, metadata | `bg` 7.58 / 7.85 · `surface` 7.58 / 7.11 |
| `ink3` | `#64748B` | `#8A8A8A` | Placeholders, disabled, tertiary icons | `bg` 4.76 / 5.73 · `surface` 4.76 / 5.19 · `surfaceAlt` 4.34 / 4.38 (3:1) |
| `accent` | `#0369A1` | `#38BDF8` | Tint, links in UI, selected tab, Snooze | `bg` 5.93 / 9.24 · `surface` 5.93 / 8.37 |
| `onAccent` | `#FFFFFF` | `#0A0A0A` | Text/icons on `accent` | 5.93 / 9.24 |
| `accentTint` | `#F0F9FF` | `#0B1C25` | Reminders strip, handover card, tags | `accent` 5.57 / 8.12 · `ink` 16.75 / 15.96 · `ink2` 7.11 / 6.90 |
| `primary` / `onPrimary` | `#020617` / `#FFFFFF` | `#F5F5F5` / `#0A0A0A` | High-emphasis fills | 20.17 / 18.16 |
| `success` | `#047857` | `#34D399` | Done, synced, toggle on, hours | `bg` 5.48 / 10.30 · `surface` 5.48 / 9.33 |
| `successTint` | `#ECFDF5` | `#0B2219` | Valid JSON, success icon tiles | `success` 5.21 / 8.69 |
| `warning` | `#B45309` | `#FBBF24` | Due today, needs attention, sync warning | `bg` 5.02 / 11.86 · `surface` 5.02 / 10.74 |
| `warningTint` | `#FFFBEB` | `#291F0B` | Warning banners, search highlight | `warning` 4.84 / 9.71 · `ink` 17.22 / 14.87 |
| `danger` | `#B91C1C` | `#F87171` | Overdue, errors, destructive | `bg` 6.47 / 7.16 · `surface` 6.47 / 6.48 |
| `dangerTint` | `#FEF2F2` | `#2A1212` | Error banners, JSON lint | `danger` 5.91 / 6.36 |
| `link` | `#6D28D9` | `#A78BFA` | Linked notes, wikilinks, backlinks, Related | `bg` 7.10 / 7.27 · `surface` 7.10 / 6.59 |
| `linkTint` | `#F5F3FF` | `#1C1530` | "Related" pill | `link` 6.48 / 6.43 · `ink` 16.28 / 16.06 |
| `pin` | `#D97706` | `#FBBF24` | Pin glyph only (never text) | — |
| `tabBar` / `tabInk` | `#FFFFFF` / `#64748B` | `#0A0A0A` / `#8A8A8A` | Docked tab bar, inactive tab | as `bg` / `ink3` |
| `codeBg` | `#F8FAFC` | `#171717` | Code blocks, frontmatter, diagnostics | — |
| `toast` / `onToast` | `#0F172A` / `#F8FAFC` | `#F5F5F5` / `#0A0A0A` | Undo toast (inverted) | 17.06 / 18.16 |
| `toastAction` | `#7DD3FC` | `#0369A1` | Toast "Undo" | 10.71 / 5.44 |
| `scrim` | `rgba(15,23,42,.32)` | `rgba(0,0,0,.55)` | Behind menus and dialogs | — |

Lowest checked text pair: `warning` on `warningTint`, Light, 4.84:1. All 66 checks pass (33 pairs ×
Light/Dark).

### Type → Dynamic Type

Every style is an Apple text style, so it scales with Dynamic Type. Sizes are the default (Large)
size.

| Token | Size / weight | `Font.theme` | Used for |
|---|---|---|---|
| `largeTitle` | 28 / bold | `.title.bold()` | Screen titles (inline large title under the eyebrow) |
| `title` | 20 / semibold | `.title3.weight(.semibold)` | Markdown `##`, recovery title |
| `headline` | 16 / semibold | `.callout.weight(.semibold)` | Sheet titles, empty-state titles |
| `body` | 16 / regular | `.callout` | Row titles, body text |
| `subhead` | 15 / regular | `.subheadline` | Snippets, secondary rows, segment labels |
| `footnote` | 13 / regular | `.footnote` | Metadata lines, footers, banners |
| `caption` | 12 / medium | `.caption.weight(.medium)` | Field labels, counts |
| `micro` | 11 / bold, uppercase, tracking 0.08 em | `.caption2.bold()` + `.textCase(.uppercase)` + `.tracking(0.9)` | Section micro-headers, eyebrows |
| `mono` | 13 / regular | `.footnote.monospaced()` | Code, JSON, diagnostics |

The workbench draws `title` at weight 650; SwiftUI uses `.semibold` (600).

### Spacing, radius, hit targets

```swift
import SwiftUI

extension Color {
    static let theme = ThemeColors()
}

struct ThemeColors {
    let bg = Color("bg"), surface = Color("surface"), surfaceAlt = Color("surfaceAlt")
    let separator = Color("separator"), controlBorder = Color("controlBorder"), segmentOn = Color("segmentOn")
    let ink = Color("ink"), ink2 = Color("ink2"), ink3 = Color("ink3")
    let accent = Color("accent"), onAccent = Color("onAccent"), accentTint = Color("accentTint")
    let primary = Color("primary"), onPrimary = Color("onPrimary")
    let success = Color("success"), successTint = Color("successTint")
    let warning = Color("warning"), warningTint = Color("warningTint")
    let danger = Color("danger"), dangerTint = Color("dangerTint")
    let link = Color("link"), linkTint = Color("linkTint"), pin = Color("pin")
    let tabBar = Color("tabBar"), tabInk = Color("tabInk"), codeBg = Color("codeBg")
    let toast = Color("toast"), onToast = Color("onToast"), toastAction = Color("toastAction")
    let scrim = Color("scrim")
}

extension Font {
    enum theme {
        static let largeTitle = Font.title.bold()
        static let title = Font.title3.weight(.semibold)
        static let headline = Font.callout.weight(.semibold)
        static let body = Font.callout
        static let subhead = Font.subheadline
        static let footnote = Font.footnote
        static let caption = Font.caption.weight(.medium)
        static let micro = Font.caption2.bold()  // + .textCase(.uppercase).tracking(0.9)
        static let mono = Font.footnote.monospaced()
    }
}

enum Spacing {
    static let xs: CGFloat = 4, sm: CGFloat = 8, md: CGFloat = 12, lg: CGFloat = 20, xl: CGFloat = 28
    static let rowY: CGFloat = 11   // row vertical padding
    static let rowX: CGFloat = 20   // screen edge inset for rows and headers
}

enum Radius {  // always RoundedRectangle(cornerRadius:style: .continuous)
    static let chip: CGFloat = 6, control: CGFloat = 10, card: CGFloat = 12, sheet: CGFloat = 16
}

enum HitTarget {
    static let minimum: CGFloat = 44        // every tappable thing, both axes
    static let compactButton: CGFloat = 34  // drawn height of Snooze ▾ / Dismiss / Save as note
}

extension View {
    /// A control drawn smaller than 44 pt keeps a 44 × 44 pt tap area.
    func minimumHitTarget() -> some View {
        frame(minWidth: HitTarget.minimum, minHeight: HitTarget.minimum).contentShape(.rect)
    }
}
```

### Hit-area rule (≥ 44 pt)

- Every icon button is at least **44 × 44 pt**: `.frame(width: 44, height: 44)` and
  `.contentShape(.rect)`.
- Compact text buttons (`Snooze ▾`, `Dismiss`, `Save as note`, `Format`, `Minify`, `Copy`, `Sync now`)
  are **drawn 34 pt tall** but keep a **44 pt tap area**: draw the 34 pt background, then
  `.minimumHitTarget()` (`.frame(minHeight: 44).contentShape(.rect)`) on the button. Neighbouring
  compact buttons sit at least 8 pt apart so their tap areas don't overlap.
- Small controls (completion circles, weekday chips, segments, `#tag` chips, toggles, picker pills,
  the task chip in a note) get the same treatment.
- `capture.mjs` checks every button, tab, switch and menu item in every view; in the workbench a
  `::after` box (`.hit`, `.btn`) stands in for `.contentShape`. Last run: 1,514 controls, all ≥ 44 pt.

## 3. Component patterns

| Component | Rules | SwiftUI |
|---|---|---|
| **Flat hairline list** | Edge-to-edge rows on `bg`, 1 px `separator` between rows, inset 20 pt (task rows use 12 pt leading so the 44 pt circle aligns). No floating rounded cards for lists. | `.flatList()` and `.flatRow()` (`DesignComponents.swift`): `List(.plain)`, `.listRowSeparatorTint(.theme.separator)`, `.listRowBackground(Color.theme.bg)` |
| **Section micro-header** | 8 pt dot in the section's tone + `micro` title + optional `· sub` in `ink2` + count pill + trailing actions (icon buttons, `All ›`). Tones: danger = overdue/needs attention, warning = today, accent = default, success = done/synced, link = Related, muted = later/empty. | `Section { } header: { SectionHeader(title:, tone:, sub:, count:, actions:) }` with `.textCase(nil)` and `.listSectionSpacing(18)` |
| **Screen header** | Inline large title with optional subtitle (date on Today, open/overdue counts on Tasks) and trailing toolbar buttons. | `.navigationTitle(...)`, `.navigationSubtitle(...)`, `.toolbarTitleDisplayMode(.inlineLarge)` |
| **Sent reminders strip** | Top of Today and Tasks, inset 20 pt, `accentTint` fill, `controlBorder` outline, radius `card`. One row per sent reminder: `bell.badge` + title up to 2 lines + `sentLabel` (`Sent 09:30`, plus `· overdue` when past due) + filled `Snooze ▾` (menu: `20 min`, `1 hour`, `3 hours`, `Tomorrow 09:00`) + bordered `Reschedule ▾` when the reminder allows it + bordered `Dismiss`. **At most 2 rows**; with 3 or more, a `+N more reminder(s)` row expands the rest (`Show fewer` collapses). Hidden when nothing is sent. Task rows below show only a blue `bell.badge` glyph. | `ReminderStrip` (`DesignComponents.swift`): `VStack(spacing: 0)` in a `flatRow(separator: false)`; `Menu` styled `.compactFilled` / `.compactBordered`, `Button("Dismiss").buttonStyle(.compactBordered)` |
| **R1 · Todoist Split row** | Completion circle (22 pt glyph, 44 pt tap) · title up to 2 lines · **at most one** metadata line: left = due (semantic colour: danger overdue, warning today, ink2 otherwise) + repeat/reminder glyphs; right = linked note button in `link`, truncating first. Omit what the section says: only a time under Today/Tomorrow (`16:00`), a weekday under This week, a short date in multi-day sections (`11 Dec`), nothing under No date. Reminder time only when it differs from the due time (`🔔 15:45`). On Today and Tasks, overdue open rows add a trailing `calendar` reschedule menu and open rows also support a leading swipe-to-`Complete` (`checkmark`, `success` tint, non-destructive, full swipe completes), trailing swipe-to-`Tomorrow`, and a `Reschedule` context menu; successful completions trigger a success haptic and successful reschedules trigger a light impact haptic (Search rows omit swipe actions, reschedule actions, and haptics). | `TaskRow` (`TaskComponents.swift`); `TaskLists.rowMeta` (`TaskRowMeta.swift`); `.swipeActions`, `.contextMenu` with `RescheduleMenuContent`, and `.sensoryFeedback` on Today and Tasks |
| **Inline quick add** | Under the strip on Tasks: 44 pt field outlined in `accent` (1.5 pt) while focused, otherwise `controlBorder` (1 pt), `+` glyph; live `QuickAddPreview` line under it when non-empty (parsed date/time, reminder at due time, repeat, `return to add`). The field highlights recognised phrases (next row). | `TasksView.quickAdd` (`TasksView.swift`): `PhraseField` + focus-dependent `.overlay(RoundedRectangle(...).strokeBorder(...))` + `QuickAddPreview` |
| **Quick-add phrase highlighting** | Both quick-add fields (Tasks and New Task). Each recognised date, time and repeat phrase lights up as typed: `accent` text on an `accentTint` mark, one mark per phrase; quoted text and `#tags` never. A **tap** on a mark puts straight quotes around that phrase (focusing the field if needed, cursor after the closing quote), which removes the mark and updates the preview; elsewhere, and for double-tap, long-press and drag, the field behaves as any text field. VoiceOver: one custom action per phrase, `Keep “27e” as text`. In New Task, a date or time picked or cleared by hand still wins; the typed phrase stays lit and still leaves the title. | `PhraseField` (`PhraseField.swift`): a `UITextField` wrapper (SwiftUI's `TextField` can't style or hit-test part of its text); phrases and quoting from `TimePhrases` in `BadgerCore` |
| **Global quick add (`+`)** | 54 pt circular `accent` button with `onAccent` `+`, anchored bottom-right on all five tabs. Opens a native menu with **New Task** (`QuickAddTaskSheet`, medium/large detent, NLP preview plus optional Due date, Due time and Notes) and **New Note** (creates a root note and pushes it in Edit mode on Notes). | `QuickAddFAB` inside `TabBottomOverlay` (`DesignComponents.swift`); `QuickAddTaskSheet` (`QuickAddTaskSheet.swift`) |
| **Scope picker** | Full width under quick add: `All | Today | Tomorrow | This week` in a segmented control. | `Picker("Show", selection: $tasks.scope) { }.pickerStyle(.segmented)` (`TasksView.swift`) |
| **Task group** | `Overdue`, `Today`, `Tomorrow`, `This week`, `Later`, `No date` with tones danger, warning, accent, accent, muted, muted; `Completed (N)` is a folded tappable row at the end. | `Section` per group; tappable `Button` row with chevron toggling `showCompleted` (`TasksView.swift`) |
| **Undo toast** | Inverted (`toast` / `onToast`), radius 16, anchored **12 pt above the docked tab bar** together with `QuickAddFAB` (the `+` button shifts above the toast while visible); `Completed “X”` + `↶ Undo` in `toastAction` (44 pt), auto-dismisses after 5 s. | `TabBottomOverlay` (`DesignComponents.swift`) using `.overlay(alignment: .bottom)` + `.contentMargins(.bottom, TabBottomOverlay.scrollClearance, for: .scrollContent)` hosting `QuickAddFAB` and `UndoToast` |
| **Handover card** | `accentTint` card, inset 20 pt, radius `card`. Lines are plain text or tappable checkboxes (44 pt rows; ticked = `accent` fill, strikethrough). Footer: bordered `Save as note` (inline saved link or error) · spacer · filled `Dismiss`. History (`‹ ›` in the header) shows a `Dismissed` badge when dismissed and omits Dismiss. Empty: "No incoming handover" (when older handovers exist). | `TodayView.handoverCard` (`TodayView.swift`): `VStack` with `.background(Color.theme.accentTint, in: RoundedRectangle(cornerRadius: Radius.card, style: .continuous))` |
| **Form rows (Task Detail, Settings)** | Same flat list: label left, control right (toggle in `success`, compact pickers, value text in `ink2`). Section micro-headers; footers in `footnote`/`ink2`. Errors: inline `ErrorBanner` (`dangerTint`) at the **top** of Task Detail (Save/Cancel stay visible) plus section dot in `danger`; inline `ErrorText` under Settings' daily target row. | `List` with `.flatList()` / `.flatRow()`, `Toggle().tint(.theme.success)`, `DatePicker` |
| **Reminders block** | `Reminders · N of 10` header; each reminder row: bell tile + label + when (`Sent · …`, `Done · …`, `… · snoozed`) + trash (44 pt) and swipe-to-delete. Presets list with hint on the right (`Added` greyed). `Custom` row: `DatePicker` + bordered `Add`. At 10 of 10 the presets and Custom row are **hidden** and a note says "10 of 10 reminders. Delete one to add another." (`TaskRepository.maxReminders`). | `TaskDetailView.reminders` (`TaskDetailView.swift`) |
| **Destructive confirm** | `Delete task` row in `danger`; confirmation is the system action sheet (same pattern for note/folder deletion). | `.confirmationDialog(titleVisibility: .visible)` |
| **Notes tree row** | Mac manual order per level: **notes first (pinned, then unpinned), then folders**. Note: bold title (1 line) + excerpt; pinned → `pin.fill` in `pin`; JSON note → `JSON` badge (`accentTint`) and **no excerpt**. Folder: disclosure chevron + `folder` in `accent` + title + count pill, expanding inline. Indent 16 pt per level. Reorder among same-kind siblings via Edit mode drag handles. Context menu: Pin/Unpin, Move to folder…, Rename, Duplicate, Copy as Markdown, Switch to JSON/Markdown, Delete (plus trailing swipe actions for Pin and Delete). | Flattened `List` of `notes.rows` with depth padding, `.onMove`, `.contextMenu`, `.swipeActions`; move = `MoveFolderSheet` (`.sheet`, medium detent) (`NotesView.swift`) |
| **Note reader** | Nav: `‹` · `Saved` (`Saving…` / `Not saved`) · `Edit`/`Done` (Markdown) · pin · `⋯` menu (`New task…`, `Link a task…`, `Switch to JSON`/`Switch to Markdown`, `Move to folder…`, `Duplicate`, `Copy as Markdown`, `Delete`). Eyebrow (Pinned or folder name · Edited …) + title (+ `JSON` badge). No `Read/Edit` or `Markdown/JSON` mode bars. Body: linked task chips on `warningTint` at the top; native `MarkdownDocument` blocks (frontmatter muted mono on `codeBg`, headings, lists with 44 pt tappable checkboxes, quotes, code on `codeBg`, tables, rules); `calc` blocks as rows on `codeBg`, `mono` expression left and result right (below it at accessibility text sizes), sum rows semibold under a `controlBorder` line, errors in `danger`, comments in `ink2`, tap a result to copy it (`success` checkmark for 1.5 s), long-press an expression or comment to select text, across lines too, and copy it without results (the highlight covers the expressions only; a tap elsewhere ends it); `#tags` on `accentTint`; `[[wikilinks]]` in `link` underlined; `Linked mentions (N)` `DisclosureGroup` at the end. Image attachment cards: planned (not built). | `NoteDetailView` + `NoteReaderView` (`NoteDetailView.swift`, `NoteReaderView.swift`, `CalcBlockView.swift`); `.toolbar(.hidden, for: .tabBar)` |
| **Link a task** | Large sheet from a note's `⋯` menu, saved text first. Always-visible search field over title and notes. Rows: title (2 lines; done = struck through) + one `footnote` line (due in its semantic colour, then `link` glyph + the other note's title in `link` when the task is linked elsewhere); trailing `checkmark` in `accent` when linked to this note. Open tasks, soonest due first, then done ones linked here. A tap links (moving the link from another note) or unlinks; the sheet stays until `Done`. Errors: `ErrorBanner` on top. Empty: `No open tasks` + `New task…`, or `No tasks match “q”`. `New task…` opens the New task sheet with a `link` line `Linked to “<note title>”`, an empty title and no default due date. | `LinkTaskSheet` (`LinkTaskSheet.swift`); `LinkTaskViewModel` in `BadgerCore`; `QuickAddTaskSheet(noteSyncId:)` |
| **Note editor** | Plain source text (no muted syntax marks). While editing, a glass capsule bar above the keyboard scrolls sideways: `- [ ]`, `#`, `[[`, `{ }`, `B`, `I`, `H`, bullet list, quote, calc block, today's date; hide-keyboard stays fixed at the right. All 44 pt with VoiceOver labels. `B`/`I` wrap the selection or the cursor; checkbox, list, quote and `H` (`##`, `###`, none) work on every selected line; pressing again removes. **Suggestions:** while a `[[link]]` or `#tag` is being typed, one sideways-scrolling row of bordered compact buttons sits directly above the bar (notes then `Create “…”`, or tags; labels over 40 characters are shortened), hidden when nothing matches and in code and URLs. A tap replaces what was typed; the keyboard stays open. | `MarkdownEditor` (`MarkdownEditor.swift`): a `UITextView` wrapper (setting text and selection of SwiftUI's `TextEditor` misplaces the cursor and ends undo); rules in `FormattingKey` and `NoteCompletion` (`BadgerCore`) |
| **JSON mode** | Plain monospace text view on `codeBg` (no line numbers, syntax colours or tinted error line); `Format` and `Minify` as bordered compact buttons above the editor; `ErrorBanner` on `dangerTint` for invalid JSON. `//` and `/* */` comments and trailing commas are valid, as on the Mac (shared cases: `tests/fixtures/jsonc-cases.json`): Format keeps them, Minify removes them, and one undo (shake or three-finger swipe) brings back the text before either. Notes over 5 MB show a danger banner and `Switch to Markdown`. | `JSONEditor` + `JSONTools` (`NoteDetailView.swift`), `SourceInput` (`SourceInput.swift`) |
| **Search results** | Always-visible search field; `#tag` chips (selected = `accent` fill); `Notes · best match first` hits: bold highlighted title, `JSON` badge if JSON, folder path (truncates at tail), 2-line snippet with matches on `warningTint`; `Tasks` as R1 rows. Blank query shows `Tags` chips. Empty: icon, `No results for “q”`, up to 6 tag suggestions. Semantic `Related · on-device` section: planned (not built). | `SearchView` (`SearchView.swift`): `.searchable(placement: .navigationBarDrawer(displayMode: .always))` |
| **Settings** | Own tab with its own `NavigationStack` and `TabBottomOverlay`. Appearance `System | Light | Dark` (full-width segmented); Daily hours target field (inline error under the row when invalid); iCloud Sync toggle, status dot + the sync icon's label (`Synced` in `success`, `Changes waiting` in `accent`, `Needs attention` in `warning`, else muted), Last synced, a muted note when offline, warning banner on `warningTint` with `Copy` when it needs attention, `Sync now` (bordered compact; disabled + spinner while syncing); Notifications `Allowed` / `Off` / `Not asked yet` + `Allow notifications` (filled) or `Open iOS Settings` (bordered), then the `Morning digest` and `Handover reminder` toggles (off by default, each with a `Time` picker under it while on; disabled when notifications are denied) and a footer. | `SettingsView` (`SettingsView.swift`) |
| **Sync status** | 44 pt toolbar icon, states differ by shape: `checkmark.icloud` `ink3` (Synced), `icloud.and.arrow.up` `accent` (Changes waiting, after 10 s unsent), `icloud.slash` `ink3` (Offline), `exclamationmark.icloud` `warning` (Needs attention), `icloud` `ink3` (before the first sync). A running pass never animates or changes it. Accessible label = state + waiting count. Popover: title (`Syncing…` while a pass runs) · `Last synced 5 min ago` (Mac wording) · `N changes waiting` (above 0) · offline note or the error (`warning`, 3 lines) · bordered compact `Sync now` (disabled while syncing) and `Open Settings`. | `SyncStatusToolbarItem` (`SyncStatusButton.swift`); `CloudSyncStatus` (`Settings.swift`), `.popover` with `.presentationCompactAdaptation(.popover)` |
| **Empty states** | Centered: 34 pt glyph in `ink3`, `headline` title, `subhead` text in `ink2`, then tactile compact actions. | `ContentUnavailableView { } description: { } actions: { }` |
| **Store Recovery** | Full screen, no tabs: warning tile (`warningTint`, 84 pt, radius 22) with `externaldrive.badge.exclamationmark`, title, reassuring copy, large filled `Retry` (50 pt), `Details` micro-header with `Copy`, selectable mono diagnostics box on `codeBg` that wraps and scrolls. | `StoreRecoveryView` (`StoreRecoveryView.swift`) |
| **Tactile buttons** | Filled = `accent` / `onAccent`; bordered = `surface` + 1 pt `controlBorder` + `ink`; radius 9; 34 pt drawn, 44 pt tap. Never bare text links for actions inside content. | `.buttonStyle(.compactFilled)` / `.compactBordered` (`DesignComponents.swift`) |
| **System surfaces** | **Notifications (shipped, SWF-107):** two `UNNotificationCategory` action sets registered at launch — `early` (`Done`, `Snooze 20 min`, `Snooze 1 hour`, `Snooze Tomorrow 09:00`) and `due` (`Done`, `Snooze 20 min`, `Snooze 1 hour`, `Move to tomorrow`) — plus swipe-to-dismiss and tap-to-open-task. **Daily notifications (shipped, SWF-135, opt-in):** `Morning digest` (subtitle `1 overdue · 2 due today`, then `Handover waiting from Tue 10 Nov` and up to three task titles) and `Write today's handover`; no action buttons, no badge; a tap opens Today, the reminder scrolled to Today's handover. **Widgets & Quick Capture (planned, not built):** will share the Asset Catalog tokens when built. | `NotificationScheduler` / `UserNotificationCenterClient` (`NotificationScheduler.swift`), `DailyNotification` (`DailyNotifications.swift`), `AppDelegate` (`AppDelegate.swift`) |

## 4. Screen structure and file map

Every screen in the current app follows §1–§3:

| File | Current screen / role |
|---|---|
| `ios/Badger/Theme.swift` + `Assets.xcassets` | §2 design tokens: 30 Light/Dark colour sets, `Color.theme`, `Font.theme`, `Spacing`, `Radius`, `HitTarget`, `.minimumHitTarget()`. |
| `ios/Badger/RootView.swift` | Five tabs (`Today · Tasks · Notes · Settings` + `Tab(role: .search)`), `AppNavigator`, `quickAddActions` environment, root sheet for `QuickAddTaskSheet`, `LinkTaskSheet` and `TaskDetailView`, and `StoreRecoveryView` outside the `TabView`. |
| `ios/Badger/TodayView.swift` | **Top to bottom:** sent reminders strip, Needs attention (micro-header with `All ›`), incoming/history Handover card (`Save as note`, `Dismiss`, `‹ ›` history), Today's handover editor. Hosts `TabBottomOverlay` (`QuickAddFAB` + `UndoToast`). |
| `ios/Badger/TasksView.swift` | **Top to bottom:** sent reminders strip, inline quick-add field (`accent` outline while focused + `QuickAddPreview`), full-width scope `Picker(.segmented)`, grouped open tasks with micro-headers and tones, folded `Completed (N)` tappable row. Empty scope shows `ContentUnavailableView` with `Show all tasks`. Hosts `TabBottomOverlay`. |
| `ios/Badger/PhraseField.swift` | `PhraseField`, the quick-add text field of `TasksView` and `QuickAddTaskSheet`: highlights recognised phrases; a tap keeps one as text. |
| `ios/Badger/TaskComponents.swift` | `TaskRow` (R1 layout with overdue `calendar` reschedule menu), `UndoToast` (inverted `toast` colours, inside `TabBottomOverlay`), `ErrorText`. |
| `ios/Badger/DesignComponents.swift` | `Tone`, `MicroText`, `SectionHeader`, `IconButton`, `CompactButtonStyle`, `ErrorBanner`, `Banner`, `RescheduleMenuContent`, `ReminderStrip`, `QuickAddFAB`, `TabBottomOverlay`, `.flatRow()`, `.flatList()`. |
| `ios/Badger/QuickAddTaskSheet.swift` | `QuickAddPreview` (shared with `TasksView`) and `QuickAddTaskSheet` (opened from `QuickAddFAB` › New Task, or a note's `New task…` with the note to link). |
| `ios/Badger/LinkTaskSheet.swift` | `LinkTaskSheet`: searchable task list that links tasks to a note and unlinks them (opened from a note's `Link a task…`). |
| `ios/Badger/TaskDetailView.swift` | Flat-list form with `ErrorBanner` at top, section micro-headers (`Task`, `Due`, `Repeat`, `Reminders · N of 10`), 44 pt weekday chips, cap note at 10/10, and `Delete task` with `.confirmationDialog`. |
| `ios/Badger/NotesView.swift` | Inline expandable folder tree in Mac manual order, `JSONBadge`, Edit-mode sibling reorder, context menus, swipe actions, `MoveFolderSheet`, empty state, and `TabBottomOverlay`. |
| `ios/Badger/NoteDetailView.swift` + `NoteReaderView.swift` | Pushed note view hiding the tab bar; toolbar save state, `Edit`/`Done`, pin and `⋯` menu; `NoteReaderView` (task chips, native markdown blocks, `#tags`, `[[wikilinks]]`, `Linked mentions`), `MarkdownEditor` (formatting keys and suggestions above the keyboard), `JSONEditor` + `JSONTools` (`Format`, `Minify`, lint banner, 5 MB guard). |
| `ios/Badger/SearchView.swift` | Always-visible `.searchable`, `#tag` chips, FTS5 `Notes · best match first` hits with highlights and folder paths, matching open `Tasks` as R1 rows, blank-query tag suggestions, empty state, and `TabBottomOverlay`. |
| `ios/Badger/SyncStatusButton.swift` | Sync status toolbar icon and popover on Today, Tasks and Notes. |
| `ios/Badger/SettingsView.swift` | Own `NavigationStack` tab with Appearance, Daily hours target, iCloud Sync (status dot, warning banner with `Copy`, `Sync now`), Notifications (permission, daily notification toggles and times), and `TabBottomOverlay`. |
| `ios/Badger/StoreRecoveryView.swift` | Full-screen recovery outside `TabView`: warning tile, `Retry`, `Details` with `Copy`, selectable wrapping mono diagnostics box. |
| `ios/Badger/AppDelegate.swift` + `NotificationScheduler.swift` | Registers the two reminder notification categories (`early` and `due`), handles lock-screen actions, swipe-to-dismiss, tap-to-open-task, daily notification taps (open Today), and silent CloudKit pushes. |

**Planned (not yet built):** semantic "Related" results in `SearchView`, Markdown image attachment cards in `NoteReaderView`, Home/Lock Screen widgets, and Quick Capture. None of them adds a tab.
