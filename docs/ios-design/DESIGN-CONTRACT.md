# Badger iOS · Design Contract (locked)

The locked look for Badger on iPhone: **A+C · Refined Blend** with **R1 · Todoist Split** task rows
(owner decision on SWF-94). Use it to restyle the Stage 2 screens and to build Stage 3 (SWF-38)
and everything after. `PHASE-1-DIRECTIONS.md` records how we got here.

- **Reference:** `workbench/index.html` (works from `file://`) shows every screen and state in
  Light and Dark at iPhone 17 size (402 × 874 pt). Deep link:
  `index.html?screen=task-detail&state=validation&theme=dark`. The Phase 1 directions are under
  `?phase=1`.
- **Proof:** `node docs/ios-design/capture.mjs --out .evidence` renders all views, checks them
  (console errors over HTTP and `file://`, overflow at 402 pt, 44 pt tap targets, WCAG AA token
  contrast) and writes the eight sheets `p2-01` … `p2-08`.
- **Source of truth for values:** `workbench/tokens.js` (`tokens.ac`). If this file and
  `tokens.js` disagree, `tokens.js` wins and this file is the bug.

## 1. Navigation and information architecture

### Tab bar

```
Today · Tasks · Notes · More          [ Search ]
```

```swift
TabView(selection: $selection) {
    Tab("Today", systemImage: "sun.max", value: .today) { TodayView(...) }
    Tab("Tasks", systemImage: "checklist", value: .tasks) { TasksView(...) }
    Tab("Notes", systemImage: "note.text", value: .notes) { NotesView(...) }
    Tab("More", systemImage: "ellipsis.circle", value: .more) { MoreView(...) }
    Tab(value: .search, role: .search) { SearchView(...) }
}
```

**Ceiling rule:** four tabs plus Search, forever. A new feature becomes a row in **More** (or a
section of an existing screen); it never becomes a fifth tab and never replaces one of the four.

### Global entry points

| Entry point | Where | How |
|---|---|---|
| **Scratchpad** | Top-bar icon (`square.and.pencil`) on every primary tab: Today, Tasks, Notes, More, Search and the roadmap screens | `.sheet` (large detent) over the current tab; the tab underneath stays put |
| **Settings** | Gear (`gearshape`) on Today's top bar, and the first row of More | Pushed onto the current tab's `NavigationStack` (back button says "Today" or "More") |
| **Quick add** | Inline field at the top of Tasks; `+` on Today's "Needs attention" header | Live parse preview under the field |
| **Search** | The Search tab | One results list: notes (FTS5), tasks, `#tag` filters, then semantic "Related" |

### Where every feature lives

| Feature | Stage | Home | Notes |
|---|---|---|---|
| Today (sent reminders, needs attention, handover, today's handover, hours) | 2 | Today tab | Order fixed top to bottom: reminders strip, Needs attention, Handover, Today's handover, Hours |
| Tasks (reminders strip, quick add, scope, groups, completed) | 2 | Tasks tab | Task Detail opens as a sheet from any task row |
| Task Detail & reminders | 2 | Sheet over Tasks / Today | `Cancel` / `Save` in the sheet's nav bar |
| Settings | 2 | Pushed from Today's gear and More | Replaces today's Settings **tab** |
| Store Recovery | 2 | Replaces the whole `TabView` | No tab bar, no navigation |
| Notes + Folders | 3 | Notes tab | Folder → pushed folder list; note → pushed reader |
| Note Reader / Editor / JSON | 3 | Pushed from Notes, Search, backlinks, wikilinks | Hides the tab bar (full-height editor) |
| Search (FTS5, `#tags`) | 3 | Search tab | |
| Scratchpad | 3 | Sheet from every top bar | Not indexed by Search |
| Semantic Search "Related" | later | Section at the end of Search results | Same list, never a separate screen |
| Markdown image attachments | later | Card inside the reader | Styled now (`img-card`) |
| Timesheet | later | More › Roadmap › Timesheet | Pushed screen, More tab stays selected |
| Weekly & Monthly Reports | later | More › Roadmap › Reports | `Weekly | Monthly` segmented control |
| Travel | later | More › Roadmap › Travel | |
| Widgets (Home, Lock Screen) | later | WidgetKit extension | Listed in More › System surfaces |
| Quick Capture | later | Control Center control, Action button, Share sheet, small widget | Opens a compact capture sheet |
| Notification actions | later | `UNNotificationCategory` on reminders | `Done`, `Snooze 15 min`, `Snooze 1 hour` |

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
| **Flat hairline list** | Edge-to-edge rows on `bg`, 1 px `separator` between rows, inset to the text (56 pt after a checkbox, 20 pt otherwise). No floating rounded cards for lists. | `List { }.listStyle(.plain)`, `.listRowSeparatorTint(.theme.separator)`, `.listRowInsets(EdgeInsets(top: 11, leading: 20, bottom: 11, trailing: 20))`, `.listRowBackground(Color.theme.bg)` |
| **Section micro-header** | 8 pt dot in the section's tone + `micro` title + optional `· sub` in `ink2` + count pill + trailing actions (icon buttons, `All ›`). Hairline below. Tones: danger = overdue/needs attention, warning = today, accent = default, success = done/hours/synced, link = Related, muted = later/empty. | `Section { } header: { SectionHeader(title:, tone:, count:, actions:) }` with `.textCase(nil)` and `.listSectionSpacing(18)` |
| **Screen header** | Eyebrow (`micro`, `ink2`: date or counts) above a 28 pt title; trailing icon buttons in `ink2`. Hairline under the header. | `.toolbar` with `.principal` hidden; custom header row as the first `List` row, or `.navigationTitle` + `.toolbarTitleDisplayMode(.inlineLarge)` |
| **Sent reminders strip** | Top of Today and Tasks, inset 20 pt, `accentTint` fill, `controlBorder` outline, radius `card`. One row per sent reminder: `bell.badge` + 1-line title (truncates) + `sentShort` + filled `Snooze ▾` (menu: `20 min`, `1 hour`, `3 hours`, `Tomorrow 09:00`) + bordered `Dismiss`. **At most 2 rows**; with 3 or more, a `+N more reminder(s) ›` row expands the rest. Hidden when nothing is sent. Task rows below show only a blue `bell.badge` glyph. | `VStack(spacing: 0)` in a `Section` with clear row background; `Menu { ForEach(SnoozeChoice.allCases) }` styled `.borderedProminent`, `Button("Dismiss").buttonStyle(.bordered)`, both `.controlSize(.small)` + `.minimumHitTarget()` |
| **R1 · Todoist Split row** | Completion circle (24 pt, 44 pt tap) · title up to 2 lines · **at most one** metadata line: left = due (semantic colour: danger overdue, warning today, ink2 otherwise) + repeat/reminder glyphs; right = linked note in `link`, truncating first. Omit what the section says: only a time under Today/Tomorrow (`16:00`), a short date in multi-day sections (`Dec 11`, `Fri`), nothing under No date. Reminder time only when it differs from the due time (`🔔 15:45`). Verbose repeat/reminder text lives in Task Detail. | `HStack(alignment: .firstTextBaseline) { check; VStack(alignment: .leading, spacing: 3) { Text(title).lineLimit(2); HStack { due; glyphs; Spacer(minLength: 8); note.lineLimit(1).layoutPriority(-1) }.font(.theme.footnote) } }` |
| **Inline quick add** | Under the strip on Tasks: 44 pt field outlined in `accent` (1.5 pt), `+` glyph; live parse preview line under it (`calendar Tomorrow 10:00 · "Call Anna" · return to add`). | `TextField` + `.overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.theme.accent, lineWidth: 1.5))`; preview from the existing parser |
| **Scope picker** | Full width under quick add: `All | Today | Tomorrow | This week`, ~90 × 36 pt segments in a `surfaceAlt` track (44 pt tap). | `Picker("Show", selection:) { }.pickerStyle(.segmented)` (as `TasksView.swift:16-24`) |
| **Task group** | `Overdue`, `Today`, `Tomorrow`, `This week`, `Later`, `No date` with tones danger, warning, accent, accent, muted, muted; `Completed (N)` folded at the end. | `Section` per group; `DisclosureGroup("Completed (\(n))")` |
| **Undo toast** | Inverted (`toast` / `onToast`), radius 16, pinned **12 pt above the docked tab bar**, `Completed “X”` + `5 s` + `↶ Undo` in `toastAction` (44 pt). | `.safeAreaInset(edge: .bottom) { UndoToast }` (already there) with the new colours and `.padding(.bottom, 12)` |
| **Handover card** | `accentTint` card, inset 20 pt, radius `card`. Lines are text or tappable checkboxes (44 pt rows; ticked = `accent` fill, strikethrough). Footer: bordered `Save as note` · spacer · filled `Dismiss`. History (`‹ ›` in the header) shows a `Dismissed` badge and no Dismiss. Empty: "No incoming handover". | `VStack` in a `Section` with `.listRowBackground(Color.theme.accentTint)` clipped to the card shape |
| **Form rows (Task Detail, Settings)** | Same flat list: label left, control right (toggle in `success`, picker pills on `surfaceAlt`, value text in `ink2`). Section micro-headers; footers in `footnote`/`ink2`. Errors: inline `dangerTint` banner at the **top** of the form (Save/Cancel stay visible) plus the field label in `danger`. | `Form` → `List(.plain)` with the header/row styles above; `Toggle().tint(.theme.success)`; `DatePicker(.compact)` |
| **Reminders block** | `Reminders · N of 10` header; each reminder row: bell tile + label + when (`Sent · …`, `Done · …`) + trash (44 pt). Presets list with hint on the right (`Added` greyed). `Custom` row: date pill + time pill + `Add`. At 10 of 10 the presets and Custom row are **hidden** and a note says "Delete one to add another" (`TaskRepository.maxReminders`). | as `TaskDetailView.swift:146-170` |
| **Destructive confirm** | `Delete task` row in `danger`; confirmation is the system action sheet. | `.confirmationDialog(titleVisibility: .visible)` (already there) |
| **Notes tree row** | Mac manual order per level: **notes first (pinned, then unpinned), then folders**. Note: bold title (1 line) + excerpt; pinned → `pin.fill` in `pin`; JSON note → `JSON` badge (accentTint) and **no excerpt**. Folder: disclosure chevron + `folder` in `accent` + title + count pill. Indent 16 pt per level; notes line up under their folder's icon. Reorder via Edit mode drag handles. Context menu: Pin, Move to folder…, Rename, Duplicate, Copy as Markdown, Delete. | `OutlineGroup` / recursive `DisclosureGroup`; `.onMove`; `.contextMenu`; move = `.sheet` with a folder picker (medium detent) |
| **Note reader** | Nav: `‹ Notes` · `Saved` · pin · `…`. Eyebrow (folder / pinned · edited) + title (+ `JSON` badge). Mode bar: `Read | Edit` and `Markdown | JSON` segments. Body 16 pt, line height 1.5; frontmatter muted mono block; `#tags` on `accentTint`; `[[wikilinks]]` in `link` underlined; task chip on `warningTint`; code on `codeBg`; image attachment card (radius `card`, hairline, caption with file name/size); `Linked mentions (N)` backlinks at the end. | `ScrollView` + `AttributedString` markdown renderer; `.toolbar(.hidden, for: .tabBar)` |
| **Note editor** | Source with muted markdown marks; keyboard accessory bar: `- [ ]`, `#`, `[[`, `{ }`, `B`, hide-keyboard — all 44 pt. | `TextEditor`/`UITextView` + `.toolbar { ToolbarItemGroup(placement: .keyboard) { } }` |
| **JSON mode** | Line numbers, key/string/number colours = `accent` / `success` / `warning`; `Format` and `Minify` as bordered compact buttons; lint banner `Invalid JSON: line L, col C` on `dangerTint`, the bad line tinted. | same accessory pattern; lint from the existing JSON parser |
| **Search results** | Field + clear; `#tag` chips (selected = `accent` fill); `Notes · best match first` hits: bold title, folder path (truncates from the end), 2-line snippet with the match on `warningTint`; `Tasks` as R1 rows; `Related · on-device` hits with a violet `Related` pill (`linkTint`) and a "Similar: …" reason, **no** highlight — visibly different from keyword hits. Empty: icon, `No results for “q”`, tag suggestions. | `.searchable` inside the Search tab; sections as above |
| **Scratchpad sheet** | Large sheet: `Clear` (danger) · `Scratchpad` · `Done`; mode bar `Markdown | JSON` + `Autosaved · not in Search`; footer bordered `Copy` + filled `Save as note`. Save prompts for a title in an alert that names the note type (`JSON` badge). | `.sheet` + `.presentationDetents([.large])`; `.alert` with a `TextField` |
| **Settings** | Pushed screen. Appearance `System | Light | Dark` (full-width segmented); Daily hours target field (inline error under the row: "Daily target must be between 0 and 24 hours"); iCloud Sync toggle, `Synced` (success dot) or `Needs attention` (warning dot), Last synced, warning banner on `warningTint` with wrapping copy, `Sync now` (bordered; disabled + spinner while syncing); Notifications `Allowed` / `Off` + `Open iOS Settings`. | as `SettingsView.swift`, styled with the form rows |
| **Empty states** | Centered: 34 pt glyph in `ink3`, `headline` title, `subhead` text in `ink2`, then tactile actions (filled primary + bordered secondary). | `ContentUnavailableView { } description: { } actions: { }` |
| **Store Recovery** | Full screen, no tabs: warning tile (`warningTint`, 84 pt, radius 22) with `externaldrive.badge.exclamationmark`, title, reassuring copy, large filled `Retry` (50 pt), `Details` micro-header with `Copy`, selectable mono diagnostics box on `codeBg` that **wraps anywhere** and scrolls. | as `StoreRecoveryView.swift`; `Text(diagnostics).font(.theme.mono).textSelection(.enabled)` in a bordered box |
| **Tactile buttons** | Filled = `accent` / `onAccent`; bordered = `surface` + 1 pt `controlBorder` + `ink`; radius 9; 34 pt drawn, 44 pt tap. Never bare text links for actions inside content. | `.buttonStyle(.borderedProminent)` / `.bordered` + `.tint(.theme.accent)` + `.controlSize(.small)` + `.minimumHitTarget()` |
| **Roadmap screens** | Pushed from More, More tab stays selected, `Preview` badge until shipped. Same language: micro-headers with dots, flat rows, hairlines, `hbar` progress bars (8 pt, `surfaceAlt` track), KPI strip with hairline dividers. | `NavigationLink` in More |
| **System surfaces** | Widgets and notifications use the same tokens (Asset Catalog colours are shared with the widget extension). Notification actions: `Done`, `Snooze 15 min`, `Snooze 1 hour`. | WidgetKit `.containerBackground(Color.theme.surface, for: .widget)`; `UNNotificationAction` |

## 4. Implementation handoff

### Stage 2 restyle (existing files)

| File | Change |
|---|---|
| `ios/Badger/Theme.swift` (new) + `Assets.xcassets` | Add §2: 30 colour sets with Light/Dark, `Color.theme`, `Font.theme`, `Spacing`, `Radius`, `HitTarget`, `.minimumHitTarget()`. Set the asset `AccentColor` to `accent`. |
| `RootView.swift` | Tabs become `Today · Tasks · Notes · More` + `Tab(role: .search)`; **remove the Settings tab** (Settings moves to Today's gear and More). Until Stage 3 lands, Notes and Search show an empty state ("Notes arrive with the next update"). Add `AppTab.notes/.more/.search`; keep accessibility identifiers for existing tabs. `StoreRecoveryView` stays outside the `TabView`. |
| `TodayView.swift` | Order: reminders strip, Needs attention (micro-header, `+`, `All ›`), Handover, Today's handover, Hours (new bottom section; target and sync line). `List(.plain)` + flat rows. Handover: card style, tactile `Save as note` (new action, Stage 3 — hide until notes exist) and `Dismiss`; history keeps `Dismissed` badge, no Dismiss. Top bar: Scratchpad (Stage 3; hide until then) + gear → `SettingsView` push. Undo toast colours. |
| `TasksView.swift` | Order: reminders strip (replace the `Reminders` section; 2 rows + `+N more`; `Snooze` `Menu` filled, `Dismiss` bordered), quick add field (accent outline + parse preview), scope `Picker(.segmented)` full width, groups with micro-headers and tones, `Completed (N)` folded. Empty scope: `ContentUnavailableView` with `Show all tasks`. |
| `TaskComponents.swift` | `TaskRow` → R1 layout (§3): one metadata line, section-aware due text (needs the group passed in), glyph-only repeat/reminder, linked note on the right, completion circle `.minimumHitTarget()`. `UndoToast` → inverted `toast` colours, 12 pt above the tab bar. `ErrorText` → `danger` token. Add `SectionHeader`, `ReminderStrip`, `CompactButtonStyle`. |
| `TaskDetailView.swift` | `Form` → flat list styling; section micro-headers (`Task`, `Due`, `Repeat`, `Reminders · N of 10`); weekday chips use `accent`/`surfaceAlt` with 44 pt tap; move `ErrorText` to a banner at the top of the form; at 10/10 hide presets + Custom and show the "Delete one to add another" note; `Delete task` row in `danger`. |
| `SettingsView.swift` | Drop its own `NavigationStack` (it is pushed now); flat form rows; status dot + label colours from tokens (`success`/`warning` instead of `.green`/`.orange`); warning banner for `syncProblem`; `Sync now` bordered compact with spinner while syncing; `Open iOS Settings` bordered compact. |
| `StoreRecoveryView.swift` | Warning tile, title, copy, large filled `Retry`, `Details` header with `Copy`, mono box with `.textSelection(.enabled)` that wraps and scrolls. |
| UI tests (`ios/BadgerUITests`) | Update for the moved Settings entry point (Today gear) and the reminders strip; identifiers stay where the control stays. |

### Stage 3 (SWF-38) hooks

| Screen | Build to | Reference states |
|---|---|---|
| Notes + Folders | Tree row, Mac order, JSON badge, context menu, move sheet, reorder, empty folder | `notes`: `default`, `menu`, `move`, `reorder`, `empty` |
| Note Reader / Editor / JSON | Reader, editor accessory bar, JSON lint + Format/Minify, backlinks, task chip | `editor`: `reader`, `reader-end`, `editor`, `json` |
| Search | Search tab, FTS5 hits with paths and highlights, `#tag` chips, tasks, empty state; leave room for `Related` | `search`: `default`, `related`, `empty` |
| Scratchpad | Large sheet from every top bar, Markdown/JSON, Clear, Done, Copy, Save as note prompt | `scratchpad`: `markdown`, `json`, `save-prompt` |
| Today / Tasks hooks | Show the Scratchpad button; enable handover `Save as note`; linked-note chip in R1 rows opens the note | `today`, `tasks` |

### Later (no work now)

Timesheet, Reports and Travel are rows in More › Roadmap and pushed screens when built
(`more`: `timesheet`, `reports`, `travel`). Semantic "Related" fills the last Search section.
Widgets, Quick Capture and notification actions follow `more`: `lock` and `home`. None of them
adds a tab.
