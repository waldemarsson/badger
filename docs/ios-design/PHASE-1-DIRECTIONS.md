# Badger iOS · Phase 1 directions

Three directions for the iPhone app, each shown on Today, Tasks, Notes + Folders, Note Reader/Editor
and the navigation shell (Scratchpad, Search, Settings, future features), in Light and Dark. Pick one
direction, or combine parts of them. Phase 2 then applies the choice to every screen and locks the
Design Contract.

- **Workbench:** open `docs/ios-design/workbench/index.html` in a browser (works from `file://`).
  Use the toolbar to switch direction, screen, theme and state. Deep link:
  `index.html?dir=b&screen=tasks&theme=dark&state=snooze`.
- **Screenshots:** `node docs/ios-design/capture.mjs --out .evidence` writes one PNG per view
  (`screens/`) and the nine contact sheets. It also checks every view for console errors over HTTP and
  `file://`, for content wider than 402 pt, and for WCAG AA contrast on every token pair. Playwright
  is loaded from outside the repo (see the header of `capture.mjs`).
- **Tokens:** `workbench/tokens.js` holds each direction's Light/Dark colours, type scale, spacing
  and radii. Each key becomes one `Theme.swift` member.

## The three directions

| | **A · Mac Companion** | **B · Forest Desk** | **C · iOS 27 Native Glass** |
|---|---|---|---|
| **Idea** | The Mac app on a phone: flat lists with hairline dividers, uppercase section headers with coloured dots, slate + sky | Badger's own brand: deep forest green and cream from the app icon, rounded cards, serif (New York) titles | Stock iOS 27: grouped lists, floating Liquid Glass tab bar and toolbars, compact rows |
| **Tabs** | `Today · Tasks · Notes · More` + a separate `Search` tab | `Today · Tasks · Notes · Workspace`, capped at 4. No Search tab | `Today · Tasks · Notes · Work` + a separate `Search` tab |
| **Scratchpad** | Button in the top bar of every tab; large sheet | Button in the top bar of every tab plus a card in Workspace; half-height sheet | Button in the glass toolbar on Today, Tasks and Notes; floating glass sheet |
| **Search** | Search tab covering notes, tasks, `#tag` chips and a slot for semantic "Related" results | `.searchable` field in Tasks and Notes, plus a Search button on Today that opens full-screen search | Search tab with the field at the bottom (iOS 26+ style); same results as A |
| **Settings** | Under More, plus a gear on Today | Workspace › Settings | Gear on Today and in Work |
| **Where future features go** | Timesheet, Reports and Travel are rows in More ("Coming later") | Tiles in Workspace: Timesheet, Reports, Travel, Semantic search | Sections in the Work tab (empty states for now) |
| **Quick add** | Field at the top of Tasks with a live parse preview (like the Mac) | `+ New` button in the top bar; `+` on Today's "Needs attention" | Glass "New task" bar pinned to the bottom of Tasks and Notes |
| **Density** | Medium: 16 pt body, 11 pt row padding | Airy: 17 pt body, 14 pt padding, roomy cards | Compact: 16 pt body, 9 pt padding; fits the most rows on screen |
| **Dark mode** | Neutral true black/grey (`#0A0A0A` / `#171717`), the same as the Mac | Warm charcoal (`#121413`) with sage green | Pure black (`#000`) with system greys and glass |
| **One-handed use** | Tab bar and Search at the bottom; Scratchpad and gear at the top | Most actions in the top bar, so it is the hardest to use one-handed | Best: search, quick-add and tabs are all at the bottom |
| **Building it in SwiftUI** | Low cost: `List(.plain)`, custom section headers, `Tab(role: .search)` | Medium cost: `ScrollView` + custom card views, `.fontDesign(.serif)`, a custom selection pill in the tab bar | Lowest cost: system `List(.insetGrouped)`, `.glassEffect()`, `Tab(role: .search)`, `.safeAreaInset` for quick add |

## How each direction scales

- **Stage 2 (Today, Tasks, Settings, already built):** all three restyle what exists without moving
  anything. B moves the daily target into a ring at the top of Today. C shows a sent reminder as a
  tinted banner. A stays closest to how the screens are laid out now.
- **Stage 3 (Notes, Folders, Editor, Search, Scratchpad):** all three keep the Mac's folder order
  (notes first, pinned before unpinned, then folders), the `JSON` badge with no excerpt for JSON
  notes, Read/Edit modes, the JSON lint banner with Format/Minify, and backlinks. B gives long notes
  the most readable layout (serif body text). C makes the most of space on a small screen.
- **Later features (Timesheet, Reports, Travel, images, semantic search, widgets):** none of the
  directions adds a fifth tab. A and C give Search its own tab, so semantic search becomes a
  "Related" section in the same results. B has the 4-tab cap but no Search tab, so search lives in
  each list and on Today. The A/C Search tab is easier to extend later.

## Choosing

Reply on the issue with one line per question:

1. **Look:** A (looks like the Mac), B (Badger's brand), or C (stock iOS)?
2. **Tabs:** 4 tabs + Search tab (A/C), or 4 tabs with search inside the lists (B)?
3. **Name of the 4th tab:** `More` (A), `Workspace` (B) or `Work` (C)?
4. **Density:** compact (C), medium (A) or airy (B)?
5. **Anything to take from another direction?** For example: "C's layout with B's colours and
   serif titles", or "A, but with C's bottom quick-add".

**Recommendation:** C's shell and density (lowest SwiftUI cost, best one-handed use, room for future
features without a fifth tab) with **B's forest + cream palette and serif titles**, so the app looks
like Badger rather than stock iOS. Keep A's Mac colours as the fallback if the iPhone should look
the same as the desktop app.
