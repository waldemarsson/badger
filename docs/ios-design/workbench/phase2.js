// Phase 2 screens: the locked A+C Refined Blend with R1 · Todoist Split task rows, across the
// whole iOS inventory (Stage 2, Stage 3 and roadmap previews). Built from the Phase 1 pieces in
// screens.js (window.BadgerKit); every interactive element is a <button> or has a role, so
// capture.mjs can check its tap area. `.hit` widens a small control's tap area to 44 × 44 pt.
(function () {
  const D = window.BadgerData;
  const P = D.p2;
  const I = window.BadgerIcon;
  const K = window.BadgerKit;
  const { iconBtn, section, btn } = K;

  // Phase 1 data plus a third sent reminder (overdue invoice) for the strip's "+N more" rule.
  const tasks = D.tasks.map((t) => ({ ...t, ...(P.extraSent[t.id] || {}) }));
  const open = tasks.filter((t) => !t.done);

  // ---------- shell ----------

  function phone(body, o) {
    const opt = o || {};
    return (
      K.statusBar() +
      `<div class="scroll${opt.noTab ? " no-tab" : ""}"${opt.scroll ? ` data-scroll="${opt.scroll}"` : ""}>${body}</div>` +
      (opt.overlay || "") +
      (opt.tab ? K.tabBar("ac", opt.tab) : "") +
      '<div class="home-indicator"></div>'
    );
  }

  const scratchBtn = () => iconBtn("square.and.pencil", "Scratchpad");
  const gearBtn = () => iconBtn("gearshape", "Settings");
  const header = (title, eyebrow, actions) => K.header("ac", title, { eyebrow, actions: actions || [scratchBtn()] });

  // Pushed screen: back button, trailing actions, then a compact large title.
  function pushed(back, title, o) {
    const opt = o || {};
    return (
      `<div class="detail-nav"><button class="back">${I("chevron.left", 20)}${back}</button><span class="spacer"></span>${(opt.actions || []).join("")}</div>` +
      `<div class="detail-title"><div class="dt-text">${opt.eyebrow ? `<div class="eyebrow">${opt.eyebrow}</div>` : ""}<h1 class="large-title">${title}</h1></div>${opt.badge || ""}</div>`
    );
  }

  const textBtn = (label, cls, icon) => `<button class="text-btn ${cls || ""}">${icon ? I(icon, 14) : ""}${label}</button>`;
  const later = (label) => `<span class="later">${label || "Later"}</span>`;

  // Segmented control (Picker(.segmented)): 32 pt drawn, 44 pt tap area per segment.
  function seg(items, on, cls) {
    return `<div class="seg2 ${cls || ""}" role="tablist">${items.map((s, i) => `<span role="tab" aria-selected="${i === on}" class="hit${i === on ? " on" : ""}">${s}</span>`).join("")}</div>`;
  }

  function toggle(on, label) {
    return `<span role="switch" aria-checked="${on}" aria-label="${label}" class="toggle hit${on ? " on" : ""}"><span></span></span>`;
  }

  // One flat form row: label (+ detail) on the left, a control on the right.
  function formRow(label, trail, o) {
    const opt = o || {};
    return `<div class="row frow${opt.cls ? " " + opt.cls : ""}">${opt.icon ? `<span class="frow-ic tone-${opt.tone || "accent"}">${I(opt.icon, 17)}</span>` : ""}<div class="row-main"><div class="row-title">${label}</div>${opt.sub ? `<div class="row-sub">${opt.sub}</div>` : ""}</div>${trail || ""}</div>`;
  }

  function emptyState(icon, title, text, actions) {
    return `<div class="empty2">${I(icon, 34)}<b>${title}</b><span>${text}</span>${actions ? `<div class="empty-actions">${actions}</div>` : ""}</div>`;
  }

  function toast(text) {
    return (
      `<div class="toast" role="status">${I("checkmark.circle.fill", 18, "toast-ic")}<span class="toast-text">${text}</span>` +
      `<span class="toast-timer">5 s</span><button class="toast-action">${I("arrow.uturn.backward", 15)}Undo</button></div>`
    );
  }

  // R1 row with a tappable completion circle (44 pt tap area).
  const row = (t, ctx) => K.acRow(t, ctx).replace('<span class="check', '<span role="button" aria-label="Complete" class="hit check');

  // ---------- sent reminders strip (Today + Tasks) ----------

  function strip() {
    const sent = open.filter((t) => t.sent).sort((x, y) => y.id - x.id);
    const more = sent.length - 2;
    return (
      '<div class="reminders" role="region" aria-label="Sent reminders">' +
      sent
        .slice(0, 2)
        .map(
          (t) =>
            `<div class="rem-row">${I("bell.badge", 18)}<div class="rem-main"><div class="rem-title">${t.title}</div><div class="rem-sub">${t.sentShort}</div></div>` +
            btn("Snooze", "tinted", null, "chevron.down") + btn("Dismiss", "bordered") + "</div>"
        )
        .join("") +
      (more > 0 ? `<button class="rem-more">+${more} more reminder${more > 1 ? "s" : ""}${I("chevron.right", 12)}</button>` : "") +
      "</div>"
    );
  }

  function snoozeMenu() {
    return (
      '<div class="menu-scrim"></div><div class="menu snooze-menu" role="menu">' +
      `<div class="menu-head">${I("bell.badge", 15)}Snooze “Call the bank”</div>` +
      ["20 min", "1 hour", "3 hours", "Tomorrow 09:00"].map((l) => `<button class="menu-item" role="menuitem">${l}${I("clock", 16)}</button>`).join("") +
      "</div>"
    );
  }

  // ---------- 1. Today ----------

  function handover(kind) {
    const past = kind === "history";
    const h = past ? P.pastHandover : D.handover;
    const nav = iconBtn("chevron.left", "Older handover", "sm") + iconBtn("chevron.right", "Newer handover", "sm" + (past ? "" : " disabled"));
    if (kind === "none") {
      return section({ title: "Handover", tone: "muted", actions: nav, cls: "sec-handover", body: '<div class="none-line">No incoming handover</div>' });
    }
    const lines = h.lines
      .map((l) =>
        l.checkbox
          ? `<button class="hl check-line${l.ticked ? " ticked" : ""}">${I(l.ticked ? "checkmark.square.fill" : "square", 22)}<span>${l.text}</span></button>`
          : `<div class="hl">${l.text}</div>`
      )
      .join("");
    const badge = past ? `<div class="dismissed">${I("eye.slash", 14)}Dismissed</div>` : "";
    const foot = `<div class="handover-foot">${btn("Save as note", "bordered", "doc.badge.plus")}<span class="spacer"></span>${past ? "" : btn("Dismiss", "tinted", "checkmark")}</div>`;
    return section({
      title: "Handover",
      tone: past ? "muted" : "accent",
      sub: past ? "· " + h.from : "· from " + h.from,
      actions: nav,
      cls: "sec-handover",
      body: `<div class="handover">${badge}${lines}${foot}</div>`,
    });
  }

  function todayEditor(filled) {
    if (!filled) return K.todayEditor();
    return '<div class="editor-box"><div>Release 1.12 is staged for Thursday.</div><div class="muted">- [ ] Ping Sam about the invoice<span class="caret"></span></div></div>';
  }

  function hours(done, target) {
    const pct = Math.round((done / target) * 1000) / 10;
    return (
      `<div class="hours"><div class="hours-line"><span>Today</span><span class="spacer"></span><b>${done}</b><span class="muted"> / ${target} h</span></div>` +
      `<div class="bar"><span style="width:${pct}%"></span></div><div class="synced">${I("icloud.check", 14)}Synced 2 min ago</div></div>`
    );
  }

  function today(_dir, s) {
    const empty = s === "empty";
    const att = open.filter((t) => t.group === "overdue" || t.group === "today");
    const needs = section({
      title: "Needs attention",
      tone: empty ? "success" : "danger",
      count: empty ? null : att.length,
      actions: iconBtn("plus", "Add a task due today", "sm") + `<button class="text-btn">All${I("chevron.right", 12)}</button>`,
      body: empty ? `<div class="none-line">${I("checkmark.seal", 18)}All caught up</div>` : att.map((t) => row(t, "mixed")).join(""),
    });
    const body =
      header("Today", D.todayShort, [scratchBtn(), gearBtn()]) +
      (empty ? "" : strip()) +
      needs +
      handover(empty ? "none" : s === "history" ? "history" : "incoming") +
      section({ title: "Today's handover", tone: "muted", sub: "· for " + D.todayShort, body: todayEditor(!empty) }) +
      section({ title: "Hours", tone: "success", body: hours(empty ? 0 : 5, 8) });
    const scroll = s === "scrolled" ? "end" : s === "history" ? ".sec-handover" : "";
    return phone(body, { tab: "Today", scroll, overlay: s === "undo" ? toast("Completed “Standup notes”") : "" });
  }

  // ---------- 2. Tasks ----------

  function quickAdd(empty) {
    if (empty) return `<div class="quick-add">${I("plus", 18)}<span class="placeholder">Add a task due today</span></div>`;
    return (
      `<div class="quick-add">${I("plus", 18)}<span class="qa-text">Call Anna tomorrow 10:00</span><span class="caret"></span></div>` +
      `<div class="qa-preview"><span class="chip tone-accent">${I("calendar", 13)}Tomorrow 10:00</span><span class="chip">“Call Anna”</span><span class="spacer"></span><span class="muted">return to add</span></div>`
    );
  }

  function scopeBar(on) {
    return `<div class="scopes scopes-ac" role="tablist">${["All", "Today", "Tomorrow", "This week"].map((s, i) => `<span role="tab" aria-selected="${i === on}" class="scope${i === on ? " on" : ""}">${s}</span>`).join("")}</div>`;
  }

  function completedRow() {
    const n = tasks.filter((t) => t.done).length;
    return `<button class="folded">${I("chevron.right", 14)}<span>Completed (${n})</span></button>`;
  }

  function taskGroups() {
    return D.groups
      .filter((g) => !g.folded)
      .map((g) => {
        const items = tasks.filter((t) => t.group === g.key);
        return section({ title: g.label, tone: g.tone, count: items.length, body: items.map((t) => row(t, g.key)).join("") });
      })
      .join("");
  }

  function tasksBody(s) {
    const empty = s === "empty";
    const overdue = open.filter((t) => t.group === "overdue").length;
    return (
      header("Tasks", empty ? "Today · nothing due" : `${open.length} open · ${overdue} overdue`) +
      (empty ? "" : strip()) +
      quickAdd(empty) +
      scopeBar(empty ? 1 : 0) +
      (empty
        ? emptyState("checkmark.seal", "Nothing due today", "Tasks due today show up here. Add one above, or switch to All.", btn("Show all tasks", "bordered"))
        : taskGroups() + completedRow())
    );
  }

  function tasksScreen(_dir, s) {
    const overlay = s === "undo" ? toast("Completed “Standup notes”") : s === "snooze" ? snoozeMenu() : "";
    return phone(tasksBody(s), { tab: "Tasks", scroll: s === "scrolled" ? "end" : "", overlay });
  }

  // ---------- 3. Task detail & reminders sheet ----------

  function sheet(nav, body, o) {
    const opt = o || {};
    return (
      `<div class="scrim"></div><div class="sheet2${opt.cls ? " " + opt.cls : ""}" role="dialog" aria-label="${opt.label || "Sheet"}"><div class="grabber"></div>${nav}` +
      `<div class="sheet-scroll"${opt.scroll ? ` data-scroll="${opt.scroll}"` : ""}>${body}</div>${opt.foot || ""}</div>`
    );
  }

  function sheetNav(left, title, right) {
    return `<div class="sheet-nav">${left}<span class="sheet-title">${title}</span>${right}</div>`;
  }

  function pickPill(text, cls) {
    return `<span role="button" class="pickpill hit ${cls || ""}">${text}</span>`;
  }

  function reminderRows(list) {
    return list.map((r) => formRow(r[0], iconBtn("trash", "Delete reminder", "danger-ic"), { sub: r[1], icon: "bell", tone: "accent" })).join("");
  }

  function taskDetail(_dir, s) {
    const d = P.detail;
    const monthly = s === "validation";
    const full = s === "full";
    const title = monthly ? "Renew TLS certificate on the staging and production clusters" : d.title;
    const fields =
      `<div class="field"><div class="f-label">Title</div><div class="f-value">${title}</div></div>` +
      `<div class="field"><div class="f-label">Notes</div><div class="f-value multi">${monthly ? "Staging first, then production." : d.notes}</div></div>`;
    const due = monthly
      ? formRow("Due date", toggle(false, "Due date"), { cls: "invalid" })
      : formRow("Due date", toggle(true, "Due date")) + formRow("Date", pickPill(d.date)) + formRow("Due time", toggle(true, "Due time")) + formRow("Time", pickPill(d.time));
    const repeat = monthly
      ? formRow("Repeat", pickPill("Monthly" + I("chevron.up.chevron.down", 13), "menu-pill")) +
        formRow("Day 31 of the month", `<div class="stepper" role="group" aria-label="Day of the month"><button aria-label="Earlier day">${I("minus", 16)}</button><span></span><button aria-label="Later day" disabled>${I("plus", 16)}</button></div>`, { sub: "Shorter months use their last day" })
      : formRow("Repeat", pickPill("Weekly" + I("chevron.up.chevron.down", 13), "menu-pill")) +
        `<div class="row weekdays">${["Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun"].map((w) => `<button class="day hit${d.weekdays.includes(w) ? " on" : ""}" aria-pressed="${d.weekdays.includes(w)}">${w}</button>`).join("")}</div>`;
    const list = full ? d.full : d.reminders;
    const presets = full
      ? `<div class="form-note">${I("info.circle", 14)}10 of 10 reminders. Delete one to add another.</div>`
      : d.presets.map(([label, hint]) => formRow(label, `<span class="preset-hint${hint === "Added" ? " added" : ""}">${hint}</span>`, { icon: "bell.badge", tone: hint === "Added" ? "muted" : "accent", cls: "preset" + (hint === "Added" ? " is-disabled" : "") })).join("") +
        formRow("Custom", pickPill("Dec 15, 2026") + pickPill("17:00") + textBtn("Add", "strong"), { cls: "custom" });
    const banner = monthly ? `<div class="form-error" role="alert">${I("exclamationmark.triangle", 16)}<span>A repeating task needs a due date. Turn on <b>Due date</b> or set Repeat to None.</span></div>` : "";
    const body =
      banner +
      section({ title: "Task", tone: "accent", body: fields }) +
      section({ title: "Due", tone: monthly ? "danger" : "warning", body: due }) +
      section({ title: "Repeat", tone: "accent", body: repeat }) +
      section({ title: "Reminders", tone: "accent", sub: `· ${list.length} of 10`, cls: "sec-reminders", body: reminderRows(list) + presets }) +
      section({ title: "", cls: "sec-delete", body: `<button class="row destructive">${I("trash", 18)}Delete task</button>` });
    const nav = sheetNav(textBtn("Cancel"), "Task", textBtn("Save", "strong"));
    const scroll = s === "reminders" ? ".sec-reminders" : full ? ".sec-reminders" : "";
    let overlay = sheet(nav, body, { label: "Task", scroll });
    if (s === "delete") {
      overlay +=
        '<div class="menu-scrim dialog-scrim"></div><div class="action-sheet" role="dialog" aria-label="Delete task">' +
        `<div class="as-group"><div class="as-title">Delete “${d.title}”?</div><button class="as-btn danger">Delete</button></div>` +
        '<button class="as-btn as-cancel">Cancel</button></div>';
    }
    return phone(tasksBody("default"), { tab: "Tasks", overlay });
  }

  // ---------- 4. Notes + folders ----------

  function notesHeader(reorder) {
    return header("Notes", "24 notes · 5 folders", reorder ? [textBtn("Done", "strong")] : [iconBtn("folder.badge.plus", "New folder"), iconBtn("plus", "New note"), scratchBtn()]);
  }

  function tree(reorder) {
    return D.tree
      .map((n) => {
        let r = K.treeRow(n, "ac");
        if (reorder) r = r.replace(/<\/div>$/, `<button class="icon-btn handle" aria-label="Reorder ${n.title}">${I("line.3.horizontal", 18)}</button></div>`);
        return r;
      })
      .join("");
  }

  function notesScreen(_dir, s) {
    if (s === "empty") {
      const body =
        pushed("Notes", "Meetings", { eyebrow: "Folder · 0 notes", actions: [iconBtn("folder.badge.plus", "New folder"), iconBtn("plus", "New note"), scratchBtn()] }) +
        emptyState("folder", "No notes in Meetings", "Create a note here, or move one in from another folder.", btn("New note", "tinted", "plus") + btn("New folder", "bordered", "folder.badge.plus"));
      return phone(body, { tab: "Notes" });
    }
    const reorder = s === "reorder";
    const body =
      notesHeader(reorder) +
      (reorder ? `<div class="form-note top">${I("arrow.up.arrow.down", 14)}Drag to reorder. Pinned notes stay first; folders follow notes, as on the Mac.</div>` : "") +
      section({ title: "Notes", tone: "accent", cls: "tree" + (reorder ? " reordering" : ""), actions: reorder ? "" : textBtn("Reorder", "", "arrow.up.arrow.down"), body: tree(reorder) });
    let overlay = "";
    if (s === "menu") {
      overlay =
        '<div class="menu-scrim blur"></div>' +
        `<div class="lifted"><div class="title-line"><span class="row-title">Checkout redesign notes</span></div><div class="row-sub">Card validation moves client-side.</div></div>` +
        '<div class="menu ctx-menu" role="menu">' +
        [["Pin", "pin.fill"], ["Move to folder…", "folder.arrow"], ["Rename", "pencil"], ["Duplicate", "doc.on.doc"], ["Copy as Markdown", "square.and.arrow.up"]]
          .map(([l, ic]) => `<button class="menu-item" role="menuitem">${l}${I(ic, 17)}</button>`)
          .join("") +
        `<button class="menu-item danger" role="menuitem">Delete${I("trash", 17)}</button></div>`;
    }
    if (s === "move") {
      const rows = P.folderMoves
        .map(
          (f) =>
            `<button class="row move-row${f.picked ? " picked" : ""}" style="padding-left:${20 + f.depth * 18}px">${I(f.icon || "folder", 19)}<span class="row-title">${f.title}</span>` +
            (f.current ? '<span class="later">Current</span>' : "") + (f.picked ? I("checkmark", 18, "pick") : "") + "</button>"
        )
        .join("");
      overlay = sheet(
        sheetNav(textBtn("Cancel"), "Move to folder", textBtn("Move", "strong")),
        `<div class="move-sub">“Checkout redesign notes” · now in Clients</div>` + section({ title: "Folders", tone: "accent", body: rows + `<button class="row move-row new">${I("folder.badge.plus", 19)}<span class="row-title">New folder…</span></button>` }),
        { cls: "medium", label: "Move to folder" }
      );
    }
    return phone(body, { tab: "Notes", overlay });
  }

  // ---------- 5. Note reader / editor / JSON ----------

  function noteChrome(s) {
    const json = s === "json";
    const nav =
      `<div class="detail-nav"><button class="back">${I("chevron.left", 20)}Notes</button><span class="spacer"></span>` +
      `<span class="saved">${I("checkmark", 14)}Saved</span>` + iconBtn("pin.fill", "Unpin", "pin") + iconBtn("ellipsis", "More") + "</div>";
    const title =
      `<div class="detail-title"><div class="dt-text"><div class="eyebrow">${json ? "Clients · edited 2 min ago" : "Pinned · edited 2 min ago"}</div>` +
      `<h1 class="large-title">${json ? "Webhook payload" : "Workshop agenda"}</h1></div>${json ? '<span class="badge-json">JSON</span>' : ""}</div>`;
    const modes = json
      ? `<div class="mode-bar">${seg(["Markdown", "JSON"], 1, "sm")}<span class="spacer"></span>${btn("Format", "bordered", "text.alignleft")}${btn("Minify", "bordered", "arrow.down.right.and.arrow.up.left")}</div>`
      : `<div class="mode-bar">${seg(["Read", "Edit"], s === "editor" ? 1 : 0, "sm")}<span class="spacer"></span>${seg(["Markdown", "JSON"], 0, "sm")}</div>`;
    return nav + title + modes;
  }

  function imageCard() {
    return (
      '<figure class="img-card"><div class="img-ph" role="img" aria-label="Whiteboard sketch">' +
      '<svg viewBox="0 0 320 150" preserveAspectRatio="none" aria-hidden="true"><rect x="22" y="26" width="76" height="40" rx="6"/><rect x="122" y="26" width="76" height="40" rx="6"/><rect x="222" y="26" width="76" height="40" rx="6"/><rect x="122" y="96" width="76" height="34" rx="6"/><path d="M98 46h24M198 46h24M160 66v30"/></svg></div>' +
      `<figcaption>${I("photo", 15)}<span>whiteboard-ingest.png · 1.2 MB</span><span class="spacer"></span>${later("Image attachments · later")}</figcaption></figure>`
    );
  }

  function reader() {
    return (
      '<article class="reader">' +
      '<div class="frontmatter">tags: [northwind]<br>aliases: [Northwind workshop]</div>' +
      '<p>Architecture review with <b>Northwind</b>, Thursday 13:00. <span class="tag">#northwind/data-platform</span></p>' +
      "<h2>Topics</h2>" +
      `<div class="md-check ticked">${I("checkmark.square.fill", 20)}<span>Current ingest pipeline</span></div>` +
      `<div class="md-check">${I("square", 20)}<span>Event schema versioning</span></div>` +
      `<div class="md-check">${I("square", 20)}<span>Cost model for the new cluster</span></div>` +
      imageCard() +
      '<blockquote>Bring the latency graphs from last sprint. See <span class="wikilink">Checkout redesign notes</span>.</blockquote>' +
      `<p class="task-link">Prep: <button class="task-chip">${I("circle", 13)}Review pull request · 16:00</button></p>` +
      '<pre class="code"><span class="code-lang">SQL</span><span class="kw">SELECT</span> topic, avg(lag)\n<span class="kw">FROM</span> consumer_lag <span class="kw">GROUP BY</span> topic;</pre>' +
      `<div class="backlinks">${I("chevron.down", 14)}<span class="micro-label">Linked mentions</span><span class="count">2</span></div>` +
      `<button class="backlink">${I("link", 14)}Weekly sync<span class="muted"> · Meetings</span></button>` +
      `<button class="backlink">${I("link", 14)}Northwind kickoff<span class="muted"> · Clients / Northwind</span></button>` +
      "</article>"
    );
  }

  function keyboard() {
    const acc = [
      ["- [ ]", "Checkbox"], ["#", "Heading or tag"], ["[[", "Link a note"], ["{ }", "Code block"], ["B", "Bold"],
    ]
      .map(([k, l]) => `<button class="acc-btn" aria-label="${l}"><span class="acc-key">${k}</span></button>`)
      .join("");
    const rows = ["qwertyuiop", "asdfghjkl", "zxcvbnm"]
      .map((r, i) => '<div class="kb-row">' + (i === 2 ? '<span class="key wide">⇧</span>' : "") + r.split("").map((k) => `<span class="key">${k}</span>`).join("") + (i === 2 ? '<span class="key wide">⌫</span>' : "") + "</div>")
      .join("");
    return (
      `<div class="keyboard"><div class="accessory">${acc}<span class="spacer"></span><button class="acc-btn" aria-label="Hide keyboard">${I("keyboard.chevron.compact.down", 20)}</button></div>` +
      `<div class="kb-keys">${rows}<div class="kb-row"><span class="key wide">123</span><span class="key space">space</span><span class="key wide">return</span></div></div></div>`
    );
  }

  function editorScreen(_dir, s) {
    let content;
    if (s === "editor") content = K.source();
    else if (s === "json") content = K.jsonEditor("ac");
    else content = reader();
    return phone(`<div class="detail state-${s}">${noteChrome(s)}${content}</div>`, {
      noTab: true,
      scroll: s === "reader-end" ? "end" : "",
      overlay: s === "editor" ? keyboard() : "",
    });
  }

  // ---------- 6. Search ----------

  function searchField(query) {
    return `<div class="search-field active">${I("magnifyingglass", 17)}<span>${query}</span><span class="caret"></span><span class="spacer"></span><button class="icon-btn clear" aria-label="Clear search">${I("xmark", 15)}</button></div>`;
  }

  function tagChips(tags, on) {
    return `<div class="tag-chips" role="group" aria-label="Tag filters">${tags.map((t, i) => `<button class="tag-chip hit${i === on ? " on" : ""}" aria-pressed="${i === on}">${t}</button>`).join("")}</div>`;
  }

  function searchScreen(_dir, s) {
    const q = P.search;
    if (s === "empty") {
      const body =
        header("Search", "Notes · tasks · #tags") +
        searchField("kubernetes") +
        emptyState("magnifyingglass", "No results for “kubernetes”", "Check the spelling, search fewer words, or start from a tag.") +
        section({ title: "Try a tag", tone: "accent", body: tagChips(q.suggestions, -1) });
      return phone(body, { tab: "Search" });
    }
    const hit = (h) =>
      `<button class="row hit-row"><div class="row-main"><div class="row-title">${h.title}</div>` +
      `<div class="hit-path">${I("folder", 13)}<span>${h.path}</span></div>` +
      `<div class="hit-snippet">${h.snippet[0]}<mark>${h.snippet[1]}</mark>${h.snippet[2]}</div></div></button>`;
    const related = (r) =>
      `<button class="row hit-row related2"><div class="row-main"><div class="title-line"><span class="row-title">${r.title}</span><span class="related-pill">${I("sparkles", 12)}Related</span></div>` +
      `<div class="hit-path">${I("folder", 13)}<span>${r.path}</span></div><div class="row-sub">${r.why}</div></div></button>`;
    const body =
      header("Search", "Notes · tasks · #tags") +
      searchField(q.query) +
      tagChips(q.tags, 0) +
      section({ title: "Notes", tone: "accent", sub: "· best match first", count: q.notes.length, body: q.notes.map(hit).join("") }) +
      section({ title: "Tasks", tone: "warning", count: 1, body: row(tasks.find((t) => t.id === 8), "later") }) +
      section({ title: "Related", tone: "link", sub: "· on-device", count: q.related.length, cls: "sec-related", body: q.related.map(related).join("") });
    return phone(body, { tab: "Search", scroll: s === "related" ? ".sec-related" : "" });
  }

  // ---------- 7. Scratchpad sheet ----------

  function scratchSource() {
    const [h, ...rest] = P.scratch.md;
    return (
      '<div class="source">' +
      `<div class="src-line"><span class="md-mark"># </span><b class="md-h">${h.slice(2)}</b></div>` +
      rest
        .map((l) => {
          const m = l.match(/^(- \[ \]|- )(.*)$/);
          return `<div class="src-line"><span class="md-mark">${m[1]}</span> ${m[2].replace("#northwind", '<span class="tag">#northwind</span>')}</div>`;
        })
        .join("") +
      '<div class="src-line"><span class="caret"></span></div></div>'
    );
  }

  function scratchJson() {
    const code = P.scratch.json
      .map((l, i) => {
        const hl = l
          .replace(/("[^"]*")(\s*:)/g, '<span class="j-key">$1</span>$2')
          .replace(/: ("[^"]*")/g, ': <span class="j-str">$1</span>')
          .replace(/(-?\d+\.\d+)/g, '<span class="j-num">$1</span>');
        return `<div class="code-line"><span class="ln">${i + 1}</span><span class="lc">${hl}</span></div>`;
      })
      .join("");
    return `<div class="lint ok">${I("checkmark", 16)}<span>Valid JSON</span></div><div class="json-code">${code}</div>`;
  }

  function scratchpad(_dir, s) {
    const json = s !== "markdown";
    const under = json ? notesScreen("ac", "default") : today("ac", "default");
    const nav = sheetNav(textBtn("Clear", "danger"), "Scratchpad", textBtn("Done", "strong"));
    const body =
      `<div class="mode-bar">${seg(["Markdown", "JSON"], json ? 1 : 0, "sm")}<span class="spacer"></span><span class="muted small">Autosaved · not in Search</span></div>` +
      (json ? scratchJson() : scratchSource());
    const foot = `<div class="sheet-foot2">${btn("Copy", "bordered", "doc.on.doc")}<span class="spacer"></span>${btn("Save as note", "tinted", "doc.badge.plus")}</div>`;
    let overlay = sheet(nav, body, { label: "Scratchpad", foot });
    if (s === "save-prompt") {
      overlay +=
        '<div class="menu-scrim dialog-scrim"></div><div class="alert" role="alertdialog" aria-label="Save as note">' +
        '<div class="alert-body"><b>Save as note</b><span>Saves a new JSON note in Notes. The scratchpad keeps its text.</span>' +
        '<div class="alert-field"><span>Invoice webhook sample</span><span class="caret"></span></div>' +
        `<div class="alert-meta"><span class="badge-json">JSON</span>Notes · top level</div></div>` +
        '<div class="alert-actions"><button class="alert-btn">Cancel</button><button class="alert-btn strong">Save</button></div></div>';
    }
    // The sheet sits over the tab the user opened it from, so its context stays underneath.
    return under.replace('<div class="home-indicator"></div>', overlay + '<div class="home-indicator"></div>');
  }

  // ---------- 8. Settings ----------

  function settings(_dir, s) {
    const warn = s !== "default";
    const target = warn
      ? formRow("Hours per day", '<span class="num-field invalid">25</span>') +
        `<div class="field-error">${I("exclamationmark.triangle", 14)}Daily target must be between 0 and 24 hours</div>`
      : formRow("Hours per day", '<span class="num-field">8</span>');
    const syncStatus = warn
      ? '<span class="status tone-warning"><span class="dot tone-warning"></span>Needs attention</span>'
      : '<span class="status tone-success"><span class="dot tone-success"></span>Synced</span>';
    const sync =
      formRow("iCloud Sync", toggle(true, "iCloud Sync"), { icon: "icloud.check", tone: warn ? "warning" : "success" }) +
      formRow("Status", syncStatus) +
      formRow("Last synced", `<span class="value">${warn ? "Dec 14, 2026 at 17:02" : "Dec 15, 2026 at 09:39"}</span>`) +
      (warn
        ? `<div class="warn-banner" role="alert">${I("exclamationmark.icloud", 18)}<span><b>Sign in to iCloud in Settings</b> to sync with Badger on your Mac. Your tasks, handovers and settings stay on this iPhone until then; nothing is lost.</span></div>`
        : "") +
      `<div class="row frow">${warn ? btn('<span class="spinner"></span>Syncing…', "bordered is-disabled") : btn("Sync now", "bordered", "arrow.triangle.2.circlepath")}</div>`;
    const notif = warn
      ? formRow("Reminders", '<span class="value">Off</span>', { icon: "bell.slash", tone: "muted" }) + `<div class="row frow">${btn("Open iOS Settings", "bordered", "gearshape")}</div>`
      : formRow("Reminders", '<span class="status tone-success">Allowed</span>', { icon: "bell", tone: "accent" });
    const body =
      pushed("Today", "Settings") +
      section({ title: "Appearance", tone: "accent", body: `<div class="row frow">${seg(["System", "Light", "Dark"], 0, "full")}</div>` }) +
      section({ title: "Daily hours target", tone: "success", body: target + '<div class="form-foot">0–24 hours; 0 turns the target off.</div>' }) +
      section({ title: "iCloud Sync", tone: warn ? "warning" : "success", body: sync + '<div class="form-foot">Syncs tasks, handovers and settings with Badger on your Mac.</div>' }) +
      section({ title: "Notifications", tone: warn ? "muted" : "accent", cls: "sec-notifications", body: notif }) +
      `<p class="footnote">Badger 1.12 for iPhone · Settings also opens from More.</p>`;
    return phone(body, { tab: "Today", scroll: s === "warning-end" ? "end" : "" });
  }

  // ---------- 9. Store recovery ----------

  function recovery() {
    const body =
      '<div class="recovery">' +
      `<span class="rec-ic">${I("externaldrive.badge.exclamationmark", 44)}</span>` +
      "<h1>Badger couldn't open its data</h1>" +
      "<p>Your tasks and handovers haven't been changed. Try again; if it keeps failing, restart your iPhone or free up some storage.</p>" +
      btn("Retry", "tinted lg", "arrow.clockwise") +
      `<div class="sec-h rec-h"><span class="dot tone-warning"></span><span class="sec-title">Details</span><span class="spacer"></span><button class="text-btn">${I("doc.on.doc", 14)}Copy</button></div>` +
      `<pre class="diag" aria-label="Diagnostics">${P.diagnostics}</pre>` +
      '<p class="footnote">Select the text to copy part of it. Nothing falls back to a temporary store, so no edit is lost.</p>' +
      "</div>";
    return phone(body, { noTab: true });
  }

  // ---------- 10. More hub & roadmap ----------

  function hubRow(icon, title, sub, tone, trail) {
    return `<button class="row hub-row"><span class="hub-ic tone-${tone || "accent"}">${I(icon, 18)}</span><div class="row-main"><div class="row-title">${title}</div>${sub ? `<div class="row-sub">${sub}</div>` : ""}</div>${trail || I("chevron.right", 14, "muted")}</button>`;
  }

  function hub() {
    const body =
      header("More", "Badger") +
      section({ title: "General", tone: "accent", body: hubRow("gearshape", "Settings", "Appearance, daily target, iCloud Sync, notifications") + hubRow("icloud.check", "iCloud Sync", "On · synced 2 min ago", "success") }) +
      section({
        title: "Roadmap",
        tone: "link",
        body:
          hubRow("clock", "Timesheet", "Log hours against customers", "muted", later()) +
          hubRow("chart.bar", "Weekly & Monthly Reports", "Hours, tasks and notes per period", "muted", later()) +
          hubRow("airplane", "Travel", "Trips, mileage and receipts", "muted", later()) +
          hubRow("sparkles", "Semantic Search", "“Related” notes inside Search", "muted", later()),
      }) +
      section({
        title: "System surfaces",
        tone: "accent",
        body:
          hubRow("square.grid.2x2", "Widgets", "Home and Lock Screen: due tasks, hours", "muted", later()) +
          hubRow("bolt", "Quick Capture", "Control Center, Action button, Share sheet", "muted", later()) +
          hubRow("bell.badge", "Notification actions", "Done · Snooze 15 min · Snooze 1 hour", "muted", later()),
      }) +
      '<p class="footnote">Four tabs plus Search is the ceiling: new features become rows here, never a fifth tab.</p>';
    return phone(body, { tab: "Hub" });
  }

  const previewBadge = `<span class="later">Preview</span>`;

  function bar(value, max, tone) {
    return `<span class="hbar"><span class="tone-${tone || "accent"}" style="width:${Math.round((value / max) * 100)}%"></span></span>`;
  }

  function timesheet() {
    const t = P.timesheet;
    const total = t.days.reduce((a, d) => a + d[1], 0);
    const days = t.days
      .map(([d, h, now]) => `<div class="row ts-row${now ? " now" : ""}"><span class="ts-day">${d}</span>${bar(h, 8, now ? "warning" : "success")}<span class="ts-h">${h ? h + " h" : "—"}</span></div>`)
      .join("");
    const cust = t.customers.map(([c, p, h]) => formRow(c, `<span class="value strong">${h} h</span>`, { sub: p, icon: "briefcase", tone: "accent" })).join("");
    const body =
      pushed("More", "Timesheet", { eyebrow: t.week, badge: previewBadge, actions: [scratchBtn()] }) +
      section({ title: "This week", tone: "success", sub: `· ${total} of 40 h`, actions: btn("Log time", "tinted", "plus"), body: days }) +
      section({ title: "By customer", tone: "accent", body: cust });
    return phone(body, { tab: "Hub" });
  }

  function reports() {
    const r = P.reports;
    const kpis = `<div class="kpis">${r.kpis.map(([l, v, s]) => `<div class="kpi"><div class="kpi-l">${l}</div><div class="kpi-v">${v}</div><div class="kpi-s">${s}</div></div>`).join("")}</div>`;
    const chart = `<div class="chart" role="img" aria-label="Hours per day">${r.days.map(([d, h]) => `<div class="col"><span class="col-v">${h}</span><span class="col-bar" style="height:${Math.round((h / 8) * 100)}px"></span><span class="col-l">${d}</span></div>`).join("")}</div>`;
    const cust = r.customers.map(([c, h]) => `<div class="row ts-row"><span class="ts-cust">${c}</span>${bar(h, 20)}<span class="ts-h">${h} h</span></div>`).join("");
    const body =
      pushed("More", "Reports", { eyebrow: "Week 51 · Dec 14–20", badge: previewBadge, actions: [iconBtn("square.and.arrow.up", "Share report"), scratchBtn()] }) +
      `<div class="row frow">${seg(["Weekly", "Monthly"], 0, "full")}</div>` +
      kpis +
      section({ title: "Hours per day", tone: "success", body: chart }) +
      section({ title: "By customer", tone: "accent", body: cust });
    return phone(body, { tab: "Hub" });
  }

  function travel() {
    const trip = (t) =>
      `<button class="row hub-row"><span class="hub-ic tone-${t.tone}">${I(t.meta.startsWith("Car") ? "car" : "airplane", 18)}</span><div class="row-main"><div class="row-title">${t.title}</div><div class="row-sub">${t.when} · ${t.meta}</div></div>${I("chevron.right", 14, "muted")}</button>`;
    const body =
      pushed("More", "Travel", { eyebrow: "December · 3 trips · 142 km", badge: previewBadge, actions: [iconBtn("plus", "New trip"), scratchBtn()] }) +
      section({ title: "Upcoming", tone: "accent", count: 1, body: trip(P.travel.trips[0]) }) +
      section({ title: "Past", tone: "success", count: 2, body: P.travel.trips.slice(1).map(trip).join("") }) +
      section({ title: "Mileage", tone: "muted", body: formRow("This month", '<span class="value strong">142 km</span>', { sub: "1 car trip · ready for the expense report", icon: "car", tone: "muted" }) });
    return phone(body, { tab: "Hub" });
  }

  // Lock Screen: widgets, an expanded reminder notification with its actions, Quick Capture.
  function lockScreen() {
    const body =
      '<div class="lock">' +
      `<div class="lock-top">${I("lock.fill", 16)}<div class="lock-date">Tuesday, December 15</div><div class="lock-time">9:41</div></div>` +
      '<div class="lock-widgets">' +
      `<div class="w-rect"><div class="w-h">${I("checklist", 13)}3 DUE TODAY</div><div class="w-t">Review pull request</div><div class="w-s">16:00 · then Standup notes</div></div>` +
      '<div class="w-circ"><svg viewBox="0 0 44 44" aria-hidden="true"><circle cx="22" cy="22" r="18" class="w-track"/><circle cx="22" cy="22" r="18" class="w-fill" stroke-dasharray="70.7 113.1" transform="rotate(-90 22 22)"/></svg><span>5/8</span></div>' +
      "</div>" +
      '<div class="notif"><div class="n-head"><span class="n-app"></span>BADGER<span class="spacer"></span>now</div><div class="n-title">Call the bank</div><div class="n-body">Reminder · due today</div></div>' +
      `<div class="n-actions">${["Done", "Snooze 15 min", "Snooze 1 hour"].map((a, i) => `<div class="n-action">${a}${I(i ? "clock" : "checkmark", 16)}</div>`).join("")}</div>` +
      '<div class="lock-caption">Lock Screen · widgets, notification actions, Quick Capture</div>' +
      `<div class="lock-controls"><span class="lock-ctl" title="Quick Capture">${I("bolt", 22)}</span><span class="lock-ctl">${I("camera", 22)}</span></div>` +
      "</div>";
    return phone(body, { noTab: true });
  }

  // Home Screen: medium Today widget, small Hours widget and the Quick Capture sheet.
  function homeScreen() {
    const apps = Array.from({ length: 8 }, () => '<span class="app"></span>').join("");
    const body =
      '<div class="home">' +
      '<div class="w-medium"><div class="w-h"><span class="n-app"></span>Today<span class="spacer"></span><span class="w-badge">2 overdue</span></div>' +
      open
        .filter((t) => t.group === "overdue" || t.group === "today")
        .slice(0, 3)
        .map((t) => `<div class="w-task">${I("circle", 15)}<span>${t.title}</span></div>`)
        .join("") +
      "</div>" +
      '<div class="home-row"><div class="w-small"><div class="w-h">Hours</div><div class="w-big">5<span>/8 h</span></div><span class="hbar"><span class="tone-accent" style="width:62%"></span></span></div>' +
      `<div class="w-small capture"><div class="w-h">Quick Capture</div>${I("bolt", 26)}<div class="w-s">New task or note</div></div></div>` +
      `<div class="apps">${apps}</div>` +
      `<div class="capture-sheet"><div class="cs-h">${I("bolt", 16)}Quick Capture<span class="spacer"></span>${seg(["Task", "Note"], 0, "sm")}</div>` +
      '<div class="cs-field">Call Anna tomorrow 10:00<span class="caret"></span></div>' +
      `<div class="qa-preview"><span class="chip tone-accent">${I("calendar", 13)}Tomorrow 10:00</span><span class="spacer"></span>${btn("Add", "tinted")}</div></div>` +
      "</div>";
    return phone(body, { noTab: true });
  }

  function more(_dir, s) {
    return { hub, timesheet, reports, travel, lock: lockScreen, home: homeScreen }[s]();
  }

  window.BadgerScreensP2 = {
    today: { label: "Today", states: [["default", "Default"], ["scrolled", "Scrolled to Hours"], ["empty", "Empty"], ["history", "Handover history"], ["undo", "Undo toast"]], render: today },
    tasks: { label: "Tasks", states: [["default", "Default"], ["scrolled", "Scrolled to end"], ["snooze", "Snooze menu"], ["undo", "Undo toast"], ["empty", "Empty scope"]], render: tasksScreen },
    "task-detail": { label: "Task Detail", states: [["default", "Default"], ["reminders", "Reminders"], ["full", "10 of 10 reminders"], ["validation", "Validation"], ["delete", "Delete confirmation"]], render: taskDetail },
    notes: { label: "Notes + Folders", states: [["default", "Default"], ["menu", "Context menu"], ["move", "Move to folder"], ["reorder", "Reorder"], ["empty", "Empty folder"]], render: notesScreen },
    editor: { label: "Note Reader & Editor", states: [["reader", "Reader"], ["reader-end", "Reader · end"], ["editor", "Editor"], ["json", "JSON"]], render: editorScreen },
    search: { label: "Search", states: [["default", "Results"], ["related", "Results · Related"], ["empty", "No results"]], render: searchScreen },
    scratchpad: { label: "Scratchpad", states: [["markdown", "Markdown"], ["json", "JSON"], ["save-prompt", "Save as note"]], render: scratchpad },
    settings: { label: "Settings", states: [["default", "Default"], ["warning", "Warnings"], ["warning-end", "Warnings · end"]], render: settings },
    recovery: { label: "Store Recovery", states: [["default", "Default"]], render: recovery },
    more: { label: "More & Roadmap", states: [["hub", "More hub"], ["timesheet", "Timesheet"], ["reports", "Reports"], ["travel", "Travel"], ["lock", "Lock Screen"], ["home", "Home Screen"]], render: more },
  };
})();
