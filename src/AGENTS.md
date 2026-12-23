# Frontend (Svelte 5 / SvelteKit)

## Gates — all must pass locally before handing off

Linux CI (`linux.yml` via `linux-gates.yml`) runs these on PRs and pushes to `main`, and `release.yml` reuses them on `v*` tags; still run them locally before handing off:

```bash
npm run check                       # svelte-check + TypeScript
npm run lint
node --test tests/*.mjs             # frontend unit tests
```

## Ground rules and patterns

- **SPA only:** `ssr = false`; Tauri APIs exist only in the WebView at runtime. Call `invoke()` for all backend operations — never touch SQLite or files directly.
- **Runes only:** `$state`, `$derived`, `$props`, `$effect`, `{#snippet}`/`{@render}`. No `export let`, no `$:`, and no stores (use `$app/state`, not `$app/stores`).
- **Types:** keep `src/lib/types.ts` in sync with the Rust structs (snake_case fields).
- **Imports:** SvelteKit 3 removed `$lib`; use `#lib/...` (`package.json` `imports`) with an explicit extension (`#lib/types.js`, `#lib/x.svelte.js`, `#lib/components/X.svelte`). Extensionless `#lib` imports build but fail `npm run check`.
- **Config:** SvelteKit config lives in the `sveltekit({...})` plugin in `vite.config.ts`; `svelte.config.js` is no longer supported.
- **Pure helpers** go in `src/lib/*.ts`; test them with `node:test` under `tests/`. A tested module that imports `#lib/x.js` needs `import './helpers/lib-resolve.mjs'` first in the test (node can't resolve `.js` to `.ts`); see `tests/calc.test.mjs`.
- **Styles:** use Tailwind utilities in markup. Shared or `@apply` classes go in `src/app.css` under `@layer components`, not in component `<style>` blocks, because `svelte-check` warns about `@apply` there.
- **Dynamic classes:** Tailwind only emits `app.css` component classes whose full name appears literally in `src/**` (`content` scan). Write out `cm-link-kind-task` in full; never build it as `` `cm-link-kind-${x}` ``.
- **Icons:** `@lucide/svelte`, imported per icon (`import X from '@lucide/svelte/icons/x'`).
- **Routes:** add new pages to `navLinks` in `src/lib/nav.ts` (it feeds ⌘K in both windows; `as const` keeps `resolve()` type-checked), and to a group in `tabGroups` in `src/routes/+layout.svelte` if the page gets a nav tab. The two reports share one "Reports" tab and switch with `ReportSwitch.svelte`; Settings is the gear.
- **Pickers:** reuse `src/lib/components/Combobox.svelte` for customer, project, and issue selection.
- **Menus:** reuse `src/lib/components/ContextMenu.svelte` (items `{label, icon, hint, danger, confirm, run}`; `confirm` makes the item ask first, inline) for popup action menus; position with `placeMenu` in `src/lib/context-menu.ts`.
- `svelte-ignore state_referenced_locally` is acceptable only for intentionally snapshotting a prop at mount (see `TaskRemindDialog.svelte`).

## UI / UX

Design interactions for the workflow, not the raw data shape. Follow existing pages before inventing:

- **Palette:** slate neutrals, with sky for active/drag, emerald for done, red for overdue/errors, amber for due today, and violet for issue links.
- **Dark mode:** every color utility needs a `dark:` counterpart (class strategy). Dark uses the `neutral` grays (not slate, which reads blue): `neutral-950` page / `neutral-900` card / `neutral-800` ring, text `neutral-100`/`neutral-400`, accents `-400` text on `-500/10` tints. Prefer `app.css` primitives, which already handle it. Screenshot both themes.
- **Surfaces:** `rounded-xl`/`rounded-2xl`, `ring-1 ring-slate-200`, `shadow-sm`, lifting on hover (`hover:-translate-y-0.5 hover:shadow-md`).
- **No page title bands:** the active nav tab already names the page. Each page has an `sr-only` `<h1>` and starts directly with content in `table-card` / `panel-card` or purpose-built layouts. Put totals beside the control that scopes them (`toolbar-stat*` in a `table-toolbar`), not in a header.
- **Primitives:** reuse `app.css` primitives: `btn-primary`, `btn-secondary(-sm)`, `btn-danger(-sm)`, `btn-icon-*`, `form-input`, `form-select`, `form-textarea`, `form-label`, `form-error`, `alert-*`.
- **States:** show an empty state ("No cards"), show inline errors near the action, and confirm destructive actions inline rather than with `confirm()`.
- **Motion:** short (150–200 ms) `fade`/`scale`/`flip` from Svelte. No animation libraries.
- **Keyboard:** Enter submits, Esc cancels or closes, and clickable cards are focusable (`role="button"`, `tabindex="0"`).
- **Drag and drop:** use pointer events, not HTML5 DnD (Tauri's file-drop handling can block it). See `src/lib/components/NoteTree.svelte`.

### Visual verification

The desktop app can't run headless, but the built SPA can:

1. `npm run vite:build`
2. Use Playwright (`playwright-core` installed outside the repo, with a browser from `~/.cache/ms-playwright`) to load `build/` via `page.route`, falling back to `index.html` for SPA routes.
3. Mock the backend with `page.addInitScript`, setting `window.__TAURI_INTERNALS__ = { transformCallback: () => 0, invoke: async (cmd, args) => … }` and returning realistic data per command.
4. Screenshot the key states (empty, populated, error, mid-interaction) in light and dark themes and inspect them. Note in the handoff that this was a mocked render and not the Tauri shell.
