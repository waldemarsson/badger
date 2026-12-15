#!/usr/bin/env node
// Renders every Phase 2 view (locked A+C + R1) at iPhone 17 size in Light and Dark, audits it and
// composes the eight Phase 2 contact sheets. Playwright is resolved outside the repo (no
// package.json change):
//   PLAYWRIGHT_MODULE=<path to playwright index.mjs> → `playwright` → `playwright-core`
//   → ~/.cache/factory-shot/node_modules/playwright/index.mjs
//
//   node docs/ios-design/capture.mjs --out .evidence
//
// Writes <out>/screens/<screen>-<state>-<theme>.png and <out>/p2-01…08-*.png. Audits each view over
// HTTP and file://: console errors, page errors and failed requests; horizontal overflow at 402 pt;
// tap targets (every button, tab, switch and menu item ≥ 44 × 44 pt, counting a ::after hit area);
// and WCAG AA contrast of every A+C token pair in Light and Dark. The Phase 1 archive
// (?phase=1) gets a smoke check (renders without errors). Exits 1 if any audit fails.
import http from "node:http";
import fs from "node:fs/promises";
import os from "node:os";
import path from "node:path";
import { fileURLToPath, pathToFileURL } from "node:url";

const here = path.dirname(fileURLToPath(import.meta.url));
const root = path.join(here, "workbench");
const outArg = process.argv.indexOf("--out");
const out = path.resolve(outArg > -1 && process.argv[outArg + 1] ? process.argv[outArg + 1] : ".evidence");

const W = 402;
const H = 874;
const THEMES = ["light", "dark"];
// Phase 1 archive smoke check: each direction's screens in their first state, Light.
const PHASE1 = { dirs: ["ac", "a", "b", "c"], screens: ["today", "tasks", "notes", "editor", "shell"] };

async function loadPlaywright() {
  const candidates = [
    process.env.PLAYWRIGHT_MODULE && pathToFileURL(path.resolve(process.env.PLAYWRIGHT_MODULE)).href,
    "playwright",
    "playwright-core",
    pathToFileURL(path.join(os.homedir(), ".cache", "factory-shot", "node_modules", "playwright", "index.mjs")).href,
  ].filter(Boolean);
  for (const c of candidates) {
    try {
      const mod = await import(c);
      return mod.chromium ? mod : mod.default;
    } catch {
      // try the next location
    }
  }
  console.error(
    "capture.mjs: Playwright not found. Install it outside the repo, then re-run:\n" +
      "  mkdir -p ~/.cache/factory-shot && cd ~/.cache/factory-shot && npm i playwright && npx playwright install chromium\n" +
      "or point PLAYWRIGHT_MODULE at a playwright index.mjs."
  );
  process.exit(2);
}

const TYPES = { ".html": "text/html", ".css": "text/css", ".js": "text/javascript" };

function serve() {
  const server = http.createServer(async (req, res) => {
    const rel = decodeURIComponent(new URL(req.url, "http://x").pathname).replace(/^\/+/, "") || "index.html";
    const file = path.join(root, rel);
    if (!file.startsWith(root + path.sep)) return res.writeHead(403).end();
    try {
      const body = await fs.readFile(file);
      res.writeHead(200, { "content-type": TYPES[path.extname(file)] || "application/octet-stream" }).end(body);
    } catch {
      res.writeHead(404).end();
    }
  });
  return new Promise((resolve) => server.listen(0, "127.0.0.1", () => resolve(server)));
}

const qs = (screen, state, theme) => `?screen=${screen}&theme=${theme}&state=${state}&capture=1`;

// Every control a finger can hit must be at least 44 × 44 pt. A control drawn smaller counts its
// ::after hit area (the workbench's stand-in for .contentShape / .frame(minHeight: 44)).
function targetProbe() {
  const sel = "button, [role=button], [role=tab], [role=switch], [role=menuitem], .tab, .tab-search";
  const res = { checked: 0, expanded: 0, bad: [] };
  for (const el of document.querySelectorAll("#phone :is(" + sel + ")")) {
    const r = el.getBoundingClientRect();
    if (!r.width || !r.height) continue;
    let w = r.width;
    let h = r.height;
    const a = getComputedStyle(el, "::after");
    if (a.content !== "none" && a.position === "absolute") {
      w = Math.max(w, parseFloat(a.width) || 0);
      h = Math.max(h, parseFloat(a.height) || 0);
      if (r.width < 43.5 || r.height < 43.5) res.expanded++;
    }
    res.checked++;
    if (w < 43.5 || h < 43.5) {
      const name = (el.getAttribute("aria-label") || el.textContent || "").trim().slice(0, 24);
      res.bad.push(`${el.tagName.toLowerCase()}.${[...el.classList].join(".")} "${name}" ${Math.round(w)}×${Math.round(h)}`);
    }
  }
  return res;
}

// Elements that leave the 402 pt screen and aren't inside a component that clips on purpose
// (code blocks, truncating rows). Scroll views (the phone's and a sheet's) don't count as clipping.
function overflowProbe(width) {
  const phone = document.getElementById("phone");
  const bad = [];
  for (const el of phone.querySelectorAll("*")) {
    const r = el.getBoundingClientRect();
    if (r.width === 0 || (r.right <= width + 0.5 && r.left >= -0.5)) continue;
    let clipped = false;
    for (let a = el.parentElement; a && a !== phone; a = a.parentElement) {
      if (a.classList.contains("scroll") || a.classList.contains("sheet-scroll")) break;
      if (getComputedStyle(a).overflowX !== "visible") { clipped = true; break; }
    }
    if (!clipped) bad.push(`${el.tagName.toLowerCase()}.${[...el.classList].join(".")} [${Math.round(r.left)}–${Math.round(r.right)}]`);
  }
  return bad;
}

// WCAG 2.x contrast of the locked A+C token pairs (tokens.js contrastPairs), Light and Dark.
function contrastProbe() {
  const lum = (hex) => {
    const n = parseInt(hex.slice(1), 16);
    const ch = [(n >> 16) & 255, (n >> 8) & 255, n & 255].map((v) => {
      const s = v / 255;
      return s <= 0.03928 ? s / 12.92 : ((s + 0.055) / 1.055) ** 2.4;
    });
    return 0.2126 * ch[0] + 0.7152 * ch[1] + 0.0722 * ch[2];
  };
  const ratio = (a, b) => {
    const [x, y] = [lum(a), lum(b)].sort((p, q) => q - p);
    return (x + 0.05) / (y + 0.05);
  };
  const { tokens, contrastPairs } = window.BadgerTokens;
  const results = [];
  for (const theme of ["light", "dark"]) {
    for (const [fg, bg, min] of contrastPairs) {
      const c = tokens.ac.color[theme];
      const r = ratio(c[fg], c[bg]);
      results.push({ theme, fg, bg, min, ratio: Math.round(r * 100) / 100, ok: r >= min });
    }
  }
  return results;
}

async function audit(page, url, full) {
  const errors = [];
  const onConsole = (m) => m.type() === "error" && errors.push("console: " + m.text());
  const onPageError = (e) => errors.push("pageerror: " + e.message);
  const onFailed = (r) => errors.push("requestfailed: " + r.url());
  page.on("console", onConsole);
  page.on("pageerror", onPageError);
  page.on("requestfailed", onFailed);
  await page.goto(url, { waitUntil: "load" });
  await page.waitForSelector("#phone .statusbar");
  const overflow = full ? await page.evaluate(overflowProbe, W) : [];
  const targets = full ? await page.evaluate(targetProbe) : { checked: 0, expanded: 0, bad: [] };
  page.off("console", onConsole);
  page.off("pageerror", onPageError);
  page.off("requestfailed", onFailed);
  return { errors, overflow, targets };
}

// columns: header labels; rows: [{ label, shots: [png…] }].
async function composeSheet(page, file, title, columns, rows) {
  const n = columns.length;
  const cells = await Promise.all(
    rows.map(async (row) => ({
      ...row,
      imgs: await Promise.all(row.shots.map(async (s) => "data:image/png;base64," + (await fs.readFile(s)).toString("base64"))),
    }))
  );
  const gap = 28;
  const width = n * W + (n - 1) * gap + 2 * 32;
  const grid = `display:grid;grid-template-columns:repeat(${n},${W}px);gap:${gap}px`;
  const html = `<!doctype html><html><body style="margin:0;background:#E9EBEF;font-family:-apple-system,system-ui,sans-serif;color:#111">
    <div style="padding:24px 32px 32px;width:${width}px;box-sizing:border-box">
      <div style="font-size:22px;font-weight:700">Badger iOS · Phase 2 · ${title}</div>
      <div style="font-size:14px;color:#475569;margin-top:4px">A+C · Refined Blend · R1 · Todoist Split rows · iPhone 17 (402 × 874 pt)</div>
      <div style="${grid};margin-top:16px">${columns.map((d) => `<div style="font-size:15px;font-weight:700">${d}</div>`).join("")}</div>
      ${cells
        .map(
          (r) => `<div style="font-size:14px;font-weight:600;color:#475569;margin:14px 0 8px">${r.label}</div>
        <div style="${grid}">${r.imgs.map((src) => `<img src="${src}" width="${W}" height="${H}" style="display:block;border-radius:28px;box-shadow:0 0 0 1px rgba(0,0,0,.12),0 10px 30px rgba(0,0,0,.12)">`).join("")}</div>`
        )
        .join("")}
    </div></body></html>`;
  await page.setViewportSize({ width, height: 600 });
  await page.setContent(html, { waitUntil: "load" });
  await page.screenshot({ path: path.join(out, file), fullPage: true });
}

// [file, title, [[screen, state, column label]…]] — each sheet shows its columns in Light, then Dark.
const SHEETS = [
  ["p2-01-today-light-dark.png", "Today", [["today", "default", "Default"], ["today", "scrolled", "Scrolled · Hours at the bottom"], ["today", "empty", "Empty · all caught up"], ["today", "history", "Handover history · dismissed"], ["today", "undo", "Undo toast (5 s)"]]],
  ["p2-02-tasks-light-dark.png", "Tasks", [["tasks", "default", "Default"], ["tasks", "scrolled", "Scrolled to end"], ["tasks", "snooze", "Snooze menu"], ["tasks", "undo", "Undo toast (5 s)"], ["tasks", "empty", "Empty scope · Today"]]],
  ["p2-03-task-detail-light-dark.png", "Task Detail & Reminders", [["task-detail", "default", "Detail sheet"], ["task-detail", "reminders", "Reminders · presets · custom"], ["task-detail", "full", "10 of 10 reminders"], ["task-detail", "validation", "Monthly · validation error"], ["task-detail", "delete", "Delete confirmation"]]],
  ["p2-04-notes-folders-light-dark.png", "Notes + Folders", [["notes", "default", "Tree · Mac manual order"], ["notes", "menu", "Context menu"], ["notes", "move", "Move to folder"], ["notes", "reorder", "Reorder"], ["notes", "empty", "Empty folder"]]],
  ["p2-05-editor-reader-json-light-dark.png", "Note Reader, Editor & JSON", [["editor", "reader", "Reader · image attachment"], ["editor", "reader-end", "Reader · linked mentions"], ["editor", "editor", "Editor · accessory bar"], ["editor", "json", "JSON · lint banner"]]],
  ["p2-06-search-scratchpad-light-dark.png", "Search & Scratchpad", [["search", "default", "Search · FTS5 · #tags"], ["search", "related", "Search · tasks · Related"], ["search", "empty", "Search · no results"], ["scratchpad", "markdown", "Scratchpad · Markdown"], ["scratchpad", "json", "Scratchpad · JSON"], ["scratchpad", "save-prompt", "Scratchpad · Save as note"]]],
  ["p2-07-settings-recovery-light-dark.png", "Settings & Store Recovery", [["settings", "default", "Settings"], ["settings", "warning", "Sync warning · target error"], ["settings", "warning-end", "Notifications off"], ["recovery", "default", "Store Recovery"]]],
  ["p2-08-more-roadmap-system-light-dark.png", "More, Roadmap & System Surfaces", [["more", "hub", "More hub"], ["more", "timesheet", "Timesheet preview"], ["more", "reports", "Reports preview"], ["more", "travel", "Travel preview"], ["more", "lock", "Lock Screen · widgets · actions"], ["more", "home", "Home Screen · Quick Capture"]]],
];

const { chromium } = await loadPlaywright();
await fs.mkdir(path.join(out, "screens"), { recursive: true });
const server = await serve();
const base = `http://127.0.0.1:${server.address().port}/index.html`;
const fileBase = pathToFileURL(path.join(root, "index.html")).href;
const browser = await chromium.launch();
const failures = [];
const tally = { views: 0, clean: 0, targets: 0, expanded: 0, phase1: 0, phase1Clean: 0 };
const shot = (screen, state, theme) => path.join(out, "screens", `${screen}-${state}-${theme}.png`);

try {
  const ctx = await browser.newContext({ viewport: { width: W, height: H }, deviceScaleFactor: 2 });
  const page = await ctx.newPage();
  await page.goto(base + "?capture=1", { waitUntil: "load" });
  const views = await page.evaluate(() => Object.entries(window.BadgerScreensP2).map(([k, s]) => [k, s.states.map((x) => x[0])]));
  for (const [screen, states] of views) {
    for (const state of states) {
      for (const theme of THEMES) {
        const q = qs(screen, state, theme);
        const httpRes = await audit(page, base + q, true);
        await page.screenshot({ path: shot(screen, state, theme) });
        const fileRes = await audit(page, fileBase + q, true);
        const problems = [
          ...httpRes.errors.map((e) => "http " + e),
          ...fileRes.errors.map((e) => "file " + e),
          ...httpRes.overflow.map((o) => "overflow " + o),
          ...httpRes.targets.bad.map((t) => "target " + t),
        ];
        tally.views++;
        tally.targets += httpRes.targets.checked;
        tally.expanded += httpRes.targets.expanded;
        if (problems.length) failures.push(`${q}: ${problems.join("; ")}`);
        else tally.clean++;
      }
    }
  }
  for (const dir of PHASE1.dirs) {
    for (const screen of PHASE1.screens) {
      const q = `?phase=1&dir=${dir}&screen=${screen}&theme=light&capture=1`;
      const res = await audit(page, base + q, false);
      tally.phase1++;
      if (res.errors.length) failures.push(`phase 1 ${q}: ${res.errors.join("; ")}`);
      else tally.phase1Clean++;
    }
  }
  const contrast = await page.evaluate(contrastProbe);
  const badContrast = contrast.filter((c) => !c.ok);
  for (const c of badContrast) failures.push(`contrast ac/${c.theme} ${c.fg} on ${c.bg}: ${c.ratio} < ${c.min}`);
  const minRatio = Math.min(...contrast.filter((c) => c.min === 4.5).map((c) => c.ratio));

  const covered = new Set(SHEETS.flatMap(([, , cols]) => cols.map(([s, st]) => s + "/" + st)));
  const missing = views.flatMap(([s, states]) => states.map((st) => s + "/" + st)).filter((v) => !covered.has(v));
  for (const m of missing) failures.push(`view ${m} is on no contact sheet`);

  const sheetPage = await browser.newPage({ deviceScaleFactor: 2 });
  for (const [file, title, cols] of SHEETS) {
    const rows = THEMES.map((theme) => ({ label: theme === "light" ? "Light" : "Dark", shots: cols.map(([s, st]) => shot(s, st, theme)) }));
    await composeSheet(sheetPage, file, title, cols.map((c) => c[2]), rows);
  }

  console.log(`views: ${tally.clean}/${tally.views} Phase 2 screen×state×theme views clean (${views.length} screens; 0 console/page errors over HTTP and file://, no horizontal overflow at ${W} pt, all tap targets ≥ 44 × 44 pt)`);
  console.log(`targets: ${tally.targets} controls checked across all views; ${tally.expanded} drawn smaller than 44 pt pass through their ::after hit area`);
  console.log(`contrast: ${contrast.length - badContrast.length}/${contrast.length} A+C token pairs pass WCAG AA in Light and Dark (lowest 4.5:1 text pair ${minRatio.toFixed(2)}:1)`);
  console.log(`phase 1 archive: ${tally.phase1Clean}/${tally.phase1} views render without errors (?phase=1)`);
  console.log(`sheets: ${SHEETS.length} Phase 2 contact sheets → ${out}; ${tally.views} screen PNGs → ${path.join(out, "screens")}; ${missing.length} views missing from sheets`);
  if (failures.length) {
    console.error(`\n${failures.length} audit failure(s):\n` + failures.join("\n"));
    process.exitCode = 1;
  }
} finally {
  await browser.close();
  server.close();
}
