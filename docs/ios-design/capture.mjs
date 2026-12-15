#!/usr/bin/env node
// Renders every workbench view at iPhone 17 size, audits it, and composes the Phase 1 contact
// sheets. Playwright is resolved outside the repo (no package.json change):
//   PLAYWRIGHT_MODULE=<path to playwright index.mjs> → `playwright` → `playwright-core`
//   → ~/.cache/factory-shot/node_modules/playwright/index.mjs
//
//   node docs/ios-design/capture.mjs --out .evidence
//
// Writes <out>/screens/<dir>-<screen>-<state>-<theme>[-<row>].png, the Round 1 sheets
// <out>/sheet-01…09-*.png (A | B | C) and the Round 2 sheets <out>/r2-01…05-*.png (the "ac" blend
// and its r1/r2/r3 task rows). Audits each view over HTTP and file://: console errors, page errors,
// horizontal overflow at 402 pt, 44 pt icon-button targets in "ac", and WCAG contrast of every
// direction's token pairs. Exits 1 if any audit fails.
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
const DIRS = { a: "A · Mac Companion", b: "B · Forest Desk", c: "C · iOS 27 Native Glass", ac: "A+C · Refined Blend" };
const ROWS = { r1: "R1 · Todoist Split", r2: "R2 · 2Do Trailing Rail", r3: "R3 · Quiet Meta Strip" };
const VIEWS = {
  today: ["default", "scrolled", "snooze", "undo"],
  tasks: ["default", "scrolled", "snooze", "undo"],
  notes: ["default", "scrolled"],
  editor: ["reader", "editor", "json"],
  shell: ["hub", "scratchpad", "search"],
};
const THEMES = ["light", "dark"];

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

// Only "ac" Today and Tasks vary by task-row layout.
const rowsFor = (dir, screen) => (dir === "ac" && (screen === "today" || screen === "tasks") ? Object.keys(ROWS) : [null]);
const qs = (dir, screen, state, theme, row) => `?dir=${dir}&screen=${screen}&theme=${theme}&state=${state}${row ? `&row=${row}` : ""}&capture=1`;

// Icon buttons in "ac" must be at least 44 × 44 pt.
function targetProbe() {
  return [...document.querySelectorAll("#phone .icon-btn")]
    .map((el) => el.getBoundingClientRect())
    .filter((r) => r.width < 43.5 || r.height < 43.5)
    .map((r) => `icon-btn ${Math.round(r.width)}×${Math.round(r.height)} at ${Math.round(r.left)},${Math.round(r.top)}`);
}

// Elements that leave the 402 pt screen and aren't inside a component that clips on purpose
// (code blocks, truncating rows). The phone and its scroll view don't count as clipping.
function overflowProbe(width) {
  const phone = document.getElementById("phone");
  const bad = [];
  for (const el of phone.querySelectorAll("*")) {
    const r = el.getBoundingClientRect();
    if (r.width === 0 || (r.right <= width + 0.5 && r.left >= -0.5)) continue;
    let clipped = false;
    for (let a = el.parentElement; a && a !== phone; a = a.parentElement) {
      if (a.classList.contains("scroll")) break;
      if (getComputedStyle(a).overflowX !== "visible") { clipped = true; break; }
    }
    if (!clipped) bad.push(`${el.tagName.toLowerCase()}.${[...el.classList].join(".")} [${Math.round(r.left)}–${Math.round(r.right)}]`);
  }
  return bad;
}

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
  for (const [dir, t] of Object.entries(tokens)) {
    for (const theme of ["light", "dark"]) {
      for (const [fg, bg, min] of contrastPairs) {
        const r = ratio(t.color[theme][fg], t.color[theme][bg]);
        results.push({ dir, theme, fg, bg, min, ratio: Math.round(r * 100) / 100, ok: r >= min });
      }
    }
  }
  return results;
}

async function audit(page, url, checkTargets) {
  const errors = [];
  const onConsole = (m) => m.type() === "error" && errors.push("console: " + m.text());
  const onPageError = (e) => errors.push("pageerror: " + e.message);
  const onFailed = (r) => errors.push("requestfailed: " + r.url());
  page.on("console", onConsole);
  page.on("pageerror", onPageError);
  page.on("requestfailed", onFailed);
  await page.goto(url, { waitUntil: "load" });
  await page.waitForSelector("#phone .statusbar");
  const overflow = await page.evaluate(overflowProbe, W);
  const targets = checkTargets ? await page.evaluate(targetProbe) : [];
  page.off("console", onConsole);
  page.off("pageerror", onPageError);
  page.off("requestfailed", onFailed);
  return { errors, overflow, targets };
}

// rows: [{ label, shots: [png…], captions?: [text…] }]; columns: header labels or null.
async function composeSheet(page, file, title, columns, rows) {
  const n = Math.max(...rows.map((r) => r.shots.length));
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
      <div style="font-size:22px;font-weight:700">Badger iOS · Phase 1 · ${title}</div>
      ${columns ? `<div style="${grid};margin-top:16px">${columns.map((d) => `<div style="font-size:15px;font-weight:700">${d}</div>`).join("")}</div>` : ""}
      ${cells
        .map(
          (r) => `${r.label ? `<div style="font-size:14px;font-weight:600;color:#475569;margin:18px 0 8px">${r.label}</div>` : '<div style="height:10px"></div>'}
        <div style="${grid}">
          ${r.imgs
            .map(
              (src, i) => `<div>${r.captions ? `<div style="font-size:14px;font-weight:600;color:#475569;margin-bottom:8px">${r.captions[i]}</div>` : ""}<img src="${src}" width="${W}" height="${H}" style="display:block;border-radius:28px;box-shadow:0 0 0 1px rgba(0,0,0,.12),0 10px 30px rgba(0,0,0,.12)"></div>`
            )
            .join("")}
        </div>`
        )
        .join("")}
    </div></body></html>`;
  await page.setViewportSize({ width, height: 600 });
  await page.setContent(html, { waitUntil: "load" });
  await page.screenshot({ path: path.join(out, file), fullPage: true });
}

const { chromium } = await loadPlaywright();
await fs.mkdir(path.join(out, "screens"), { recursive: true });
const server = await serve();
const base = `http://127.0.0.1:${server.address().port}/index.html`;
const fileBase = pathToFileURL(path.join(root, "index.html")).href;
const browser = await chromium.launch();
const failures = [];
const tally = { r1: { views: 0, clean: 0 }, r2: { views: 0, clean: 0 }, states: 0, statesClean: 0 };
const shot = (dir, screen, state, theme, row) => path.join(out, "screens", `${dir}-${screen}-${state}-${theme}${row ? "-" + row : ""}.png`);

try {
  const ctx = await browser.newContext({ viewport: { width: W, height: H }, deviceScaleFactor: 2 });
  const page = await ctx.newPage();
  for (const dir of Object.keys(DIRS)) {
    for (const [screen, states] of Object.entries(VIEWS)) {
      for (const theme of THEMES) {
        for (const state of states) {
          for (const row of rowsFor(dir, screen)) {
            const q = qs(dir, screen, state, theme, row);
            const httpRes = await audit(page, base + q, dir === "ac");
            await page.screenshot({ path: shot(dir, screen, state, theme, row) });
            const fileRes = await audit(page, fileBase + q, false);
            const problems = [
              ...httpRes.errors.map((e) => "http " + e),
              ...fileRes.errors.map((e) => "file " + e),
              ...httpRes.overflow.map((o) => "overflow " + o),
              ...httpRes.targets.map((t) => "target " + t),
            ];
            if (problems.length) failures.push(`${q}: ${problems.join("; ")}`);
            tally.states++;
            if (!problems.length) tally.statesClean++;
            if (state === states[0] && (row === null || row === "r1")) {
              const t = dir === "ac" ? tally.r2 : tally.r1;
              t.views++;
              if (!problems.length) t.clean++;
            }
          }
        }
      }
    }
  }
  const contrast = await page.evaluate(contrastProbe);
  const badContrast = contrast.filter((c) => !c.ok);
  for (const c of badContrast) failures.push(`contrast ${c.dir}/${c.theme} ${c.fg} on ${c.bg}: ${c.ratio} < ${c.min}`);
  const minRatio = Math.min(...contrast.filter((c) => c.min === 4.5).map((c) => c.ratio));

  const sheetPage = await browser.newPage({ deviceScaleFactor: 2 });
  const r1Dirs = ["a", "b", "c"];
  const row = (label, screen, state, theme) => ({ label, shots: r1Dirs.map((d) => shot(d, screen, state, theme)) });
  const r1Cols = r1Dirs.map((d) => DIRS[d]);
  const sheets = [
    ["sheet-01-today-light.png", "Today · Light", r1Cols, [row("Top", "today", "default", "light"), row("Scrolled to end", "today", "scrolled", "light")]],
    ["sheet-02-today-dark.png", "Today · Dark", r1Cols, [row("Top", "today", "default", "dark"), row("Scrolled to end", "today", "scrolled", "dark")]],
    ["sheet-03-tasks-light.png", "Tasks · Light", r1Cols, [row("Top", "tasks", "default", "light"), row("Scrolled to end", "tasks", "scrolled", "light")]],
    ["sheet-04-tasks-dark.png", "Tasks · Dark", r1Cols, [row("Top", "tasks", "default", "dark"), row("Scrolled to end", "tasks", "scrolled", "dark")]],
    ["sheet-05-notes-light.png", "Notes + Folders · Light", r1Cols, [row("Top", "notes", "default", "light"), row("Scrolled to end", "notes", "scrolled", "light")]],
    ["sheet-06-notes-dark.png", "Notes + Folders · Dark", r1Cols, [row("Top", "notes", "default", "dark"), row("Scrolled to end", "notes", "scrolled", "dark")]],
    ["sheet-07-editor-light.png", "Note Reader, Editor & JSON · Light", r1Cols, [row("Reader", "editor", "reader", "light"), row("Editor", "editor", "editor", "light"), row("JSON mode", "editor", "json", "light")]],
    ["sheet-08-editor-dark.png", "Note Reader, Editor & JSON · Dark", r1Cols, [row("Reader", "editor", "reader", "dark"), row("Editor", "editor", "editor", "dark"), row("JSON mode", "editor", "json", "dark")]],
    [
      "sheet-09-shell-overlays-light-dark.png",
      "Shell & Overlays · Light + Dark",
      r1Cols,
      [
        row("Navigation hub · Settings · Future roadmap slot — Light", "shell", "hub", "light"),
        row("Scratchpad sheet over Today — Light", "shell", "scratchpad", "light"),
        row("Global Search (FTS5 + #tags + semantic slot) — Dark", "shell", "search", "dark"),
        row("Navigation hub — Dark", "shell", "hub", "dark"),
      ],
    ],
  ];

  // Round 2: the A+C blend.
  const ac = (screen, state, theme, row) => shot("ac", screen, state, theme, row);
  const rowCols = Object.values(ROWS);
  const rowSheet = (theme) => [
    { label: "Tasks · Top", shots: Object.keys(ROWS).map((r) => ac("tasks", "default", theme, r)) },
    { label: "Tasks · Scrolled to end", shots: Object.keys(ROWS).map((r) => ac("tasks", "scrolled", theme, r)) },
    { label: "Today with the same rows", shots: Object.keys(ROWS).map((r) => ac("today", "default", theme, r)) },
  ];
  const restSheet = (theme) => [
    { label: "", shots: [ac("notes", "default", theme), ac("editor", "reader", theme), ac("editor", "editor", theme), ac("editor", "json", theme)], captions: ["Notes + Folders", "Note Reader", "Note Editor", "JSON mode"] },
    { label: "", shots: [ac("shell", "hub", theme), ac("shell", "scratchpad", theme), ac("shell", "search", theme), ac("notes", "scrolled", theme)], captions: ["More hub · Settings · Coming later", "Scratchpad sheet", "Search", "Notes · Scrolled to end"] },
  ];
  sheets.push(
    [
      "r2-01-today-light-dark.png",
      "Round 2 · A+C Blend · Today (R1 rows)",
      ["Light", "Dark", "Snooze menu · Light"],
      [
        { label: "Top", shots: [ac("today", "default", "light", "r1"), ac("today", "default", "dark", "r1"), ac("today", "snooze", "light", "r1")] },
        { label: "Scrolled to end", shots: [ac("today", "scrolled", "light", "r1"), ac("today", "scrolled", "dark", "r1"), ac("today", "undo", "dark", "r1")], captions: ["", "", "Undo toast · Dark"] },
      ],
    ],
    ["r2-02-tasks-rows-light.png", "Round 2 · A+C Blend · Task rows · Light", rowCols, rowSheet("light")],
    ["r2-03-tasks-rows-dark.png", "Round 2 · A+C Blend · Task rows · Dark", rowCols, rowSheet("dark")],
    ["r2-04-notes-editor-shell-light.png", "Round 2 · A+C Blend · Notes, Editor & Shell · Light", null, restSheet("light")],
    ["r2-05-notes-editor-shell-dark.png", "Round 2 · A+C Blend · Notes, Editor & Shell · Dark", null, restSheet("dark")]
  );
  for (const [file, title, columns, rows] of sheets) await composeSheet(sheetPage, file, title, columns, rows);

  console.log(`round 1: ${tally.r1.clean}/${tally.r1.views} direction×screen×theme combinations clean (A/B/C; 0 console/page errors over HTTP and file://, no horizontal overflow)`);
  console.log(`round 2: ${tally.r2.clean}/${tally.r2.views} A+C screen×theme combinations clean (also 44 pt icon targets)`);
  console.log(`states: ${tally.statesClean}/${tally.states} view states clean (all states, themes and r1/r2/r3 rows); ${tally.states} screen PNGs → ${path.join(out, "screens")}`);
  console.log(`contrast: ${contrast.length - badContrast.length}/${contrast.length} token pairs pass (lowest AA text pair ${minRatio.toFixed(2)}:1)`);
  console.log(`sheets: ${sheets.length} contact sheets → ${out}`);
  if (failures.length) {
    console.error(`\n${failures.length} audit failure(s):\n` + failures.join("\n"));
    process.exitCode = 1;
  }
} finally {
  await browser.close();
  server.close();
}
