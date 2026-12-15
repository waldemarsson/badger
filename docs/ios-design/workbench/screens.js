// Screen renderers. Each direction shares the Badger data and components, but owns its shell
// (navigation bar, tab bar, toolbars), section chrome and screen composition, so the three
// directions differ in structure, not only in colour. Output is static HTML for one phone.
// Round 2 adds "ac" (A+C blend): A's renderers plus a sent-reminder strip, tactile buttons, a
// full-width scope bar and three task-row layouts (r1/r2/r3).
(function () {
  const D = window.BadgerData;
  const I = window.BadgerIcon;

  // Task-row layout for "ac", set per render from the ?row= parameter.
  let ROW = "r1";
  const isA = (dir) => dir === "a" || dir === "ac";

  const TABS = {
    a: [["Today", "sun.max"], ["Tasks", "checklist"], ["Notes", "note.text"], ["More", "ellipsis.circle"]],
    b: [["Today", "sun.max"], ["Tasks", "checklist"], ["Notes", "note.text"], ["Workspace", "square.grid.2x2"]],
    c: [["Today", "sun.max"], ["Tasks", "checklist"], ["Notes", "note.text"], ["Work", "briefcase"]],
  };
  TABS.ac = TABS.a;

  // ---------- shared pieces ----------

  function statusBar() {
    return (
      '<div class="statusbar"><span class="sb-time">9:41</span><span class="island"></span>' +
      '<span class="sb-icons"><svg width="18" height="12" viewBox="0 0 18 12" aria-hidden="true"><rect x="0" y="8" width="3" height="4" rx="1" fill="currentColor"/><rect x="5" y="5.5" width="3" height="6.5" rx="1" fill="currentColor"/><rect x="10" y="3" width="3" height="9" rx="1" fill="currentColor"/><rect x="15" y="0" width="3" height="12" rx="1" fill="currentColor"/></svg>' +
      '<svg width="25" height="12" viewBox="0 0 25 12" aria-hidden="true"><rect x=".5" y=".5" width="21" height="11" rx="3.5" fill="none" stroke="currentColor" opacity=".4"/><rect x="2" y="2" width="16" height="8" rx="2" fill="currentColor"/><rect x="22.5" y="4" width="1.5" height="4" rx=".75" fill="currentColor" opacity=".4"/></svg></span></div>'
    );
  }

  function tabBar(dir, active) {
    const tabs = TABS[dir]
      .map(([label, icon]) => {
        const on = label === active || (active === "Hub" && ["More", "Workspace", "Work"].includes(label));
        return '<div class="tab' + (on ? " on" : "") + '">' + '<span class="tab-ic">' + I(icon, dir === "c" ? 22 : 24) + "</span><span>" + label + "</span></div>";
      })
      .join("");
    if (dir === "b") return '<nav class="tabbar">' + tabs + "</nav>";
    const searchOn = active === "Search";
    return '<nav class="tabbar"><div class="tabs">' + tabs + '</div><div class="tab-search' + (searchOn ? " on" : "") + '">' + I("magnifyingglass", 22) + "</div></nav>";
  }

  function iconBtn(icon, label, cls) {
    return '<button class="icon-btn ' + (cls || "") + '" aria-label="' + label + '">' + I(icon, 20) + "</button>";
  }

  function pill(icon, label, cls) {
    return '<button class="pill-btn ' + (cls || "") + '">' + (icon ? I(icon, 16) : "") + "<span>" + label + "</span></button>";
  }

  // Navigation header. A: compact inline title with a date eyebrow. B: serif large title.
  // C: large title under a floating glass toolbar.
  function header(dir, title, opts) {
    const o = opts || {};
    const actions = (o.actions || []).join("");
    if (isA(dir)) {
      return (
        '<header class="nav"><div class="nav-titles">' + (o.eyebrow ? '<div class="eyebrow">' + o.eyebrow + "</div>" : "") +
        '<h1 class="large-title">' + title + '</h1></div><div class="nav-actions">' + actions + "</div></header>"
      );
    }
    if (dir === "b") {
      return (
        '<header class="nav"><div class="nav-actions">' + actions + '</div><h1 class="large-title">' + title + "</h1>" +
        (o.eyebrow ? '<div class="eyebrow">' + o.eyebrow + "</div>" : "") + "</header>"
      );
    }
    return (
      '<header class="nav"><div class="nav-actions glass-group">' + actions + '</div><h1 class="large-title">' + title + "</h1>" +
      (o.eyebrow ? '<div class="eyebrow">' + o.eyebrow + "</div>" : "") + "</header>"
    );
  }

  function section(o) {
    return (
      '<section class="sec' + (o.cls ? " " + o.cls : "") + '"><div class="sec-h">' +
      (o.tone ? '<span class="dot tone-' + o.tone + '"></span>' : "") +
      '<span class="sec-title">' + o.title + "</span>" +
      (o.sub ? '<span class="sec-sub">' + o.sub + "</span>" : "") +
      (o.count != null ? '<span class="count">' + o.count + "</span>" : "") +
      '<span class="spacer"></span>' + (o.actions || "") + "</div>" +
      '<div class="sec-body' + (o.bodyCls ? " " + o.bodyCls : "") + '">' + o.body + "</div></section>"
    );
  }

  function chips(task) {
    const out = [];
    if (task.due) out.push('<span class="chip tone-' + (task.dueTone || "muted") + '">' + I("calendar", 13) + task.due + "</span>");
    if (task.reminder) out.push('<span class="chip tone-accent">' + I("bell", 13) + task.reminder + "</span>");
    if (task.repeat) out.push('<span class="chip tone-muted">' + I("repeat", 13) + task.repeat + "</span>");
    if (task.note) out.push('<span class="chip tone-link">' + I("link", 13) + task.note + "</span>");
    return out.length ? '<div class="chips">' + out.join("") + "</div>" : "";
  }

  function sentRow(task, dir) {
    if (!task.sent) return "";
    if (dir === "a") {
      return '<div class="sent">' + I("bell.badge", 14) + "<span>" + task.sent + '</span><span class="spacer"></span><button class="text-btn">Snooze</button><button class="text-btn muted">Dismiss</button></div>';
    }
    if (dir === "b") {
      return '<div class="sent">' + I("bell.badge", 15) + "<span>" + task.sent.replace("Reminder sent", "Sent") + '</span><span class="spacer"></span><button class="pill-btn sm">Snooze ' + I("chevron.down", 12) + '</button><button class="pill-btn sm ghost">Dismiss</button></div>';
    }
    return "";
  }

  function taskRow(task, dir, opts) {
    const o = opts || {};
    if (dir === "ac") return acRow(task, o.ctx || task.group);
    const check = task.done
      ? '<span class="check done">' + I("checkmark.circle.fill", 24) + "</span>"
      : '<span class="check' + (task.group === "overdue" ? " overdue" : "") + '">' + I("circle", 24) + "</span>";
    return (
      '<div class="row task' + (task.done ? " is-done" : "") + (o.highlight ? " highlight" : "") + '">' + check +
      '<div class="row-main"><div class="row-title">' + task.title + "</div>" +
      (task.notes ? '<div class="row-sub">' + task.notes + "</div>" : "") + chips(task) + sentRow(task, dir) + "</div></div>"
    );
  }

  // ---------- Round 2 (ac) pieces ----------

  function btn(label, cls, icon, trail) {
    return '<button class="btn ' + cls + '">' + (icon ? I(icon, 15) : "") + label + (trail ? I(trail, 12) : "") + "</button>";
  }

  // Due text without what the section already says: a time under Today/Tomorrow, a short date
  // under multi-day sections, "Today" only in Today's mixed list.
  function acDue(task, ctx) {
    if (ctx === "today" || ctx === "tomorrow") return task.time || "";
    if (ctx === "none") return "";
    if (ctx === "mixed" && task.group === "today") return task.time || "Today";
    return task.date || "";
  }

  function acTone(task) {
    if (task.done) return "muted";
    return task.group === "overdue" ? "danger" : task.group === "today" ? "warning" : "muted";
  }

  // Repeat and reminder as glyphs; the prose ("Monthly on the 11th") lives in Task Detail.
  function acGlyphs(task) {
    const g = [];
    if (task.repeat) g.push('<span class="g" aria-label="Repeats">' + I("repeat", 13) + "</span>");
    if (task.sent) g.push('<span class="g sent" aria-label="Reminder sent">' + I("bell.badge", 13) + "</span>");
    else if (task.bell) g.push('<span class="g" aria-label="Reminder">' + I("bell", 13) + (task.bell === true ? "" : task.bell) + "</span>");
    return g;
  }

  function acRow(task, ctx) {
    const due = acDue(task, ctx);
    const tone = acTone(task);
    const glyphs = acGlyphs(task);
    const check = task.done
      ? '<span class="check done">' + I("checkmark.circle.fill", 24) + "</span>"
      : '<span class="check' + (task.group === "overdue" ? " overdue" : "") + '">' + I("circle", 24) + "</span>";
    const title = '<div class="row-title">' + task.title + "</div>";
    const sub = task.notes ? '<div class="row-sub">' + task.notes + "</div>" : "";
    const note = task.note ? '<span class="m-note">' + I("link", 12) + "<span>" + task.note + "</span></span>" : "";
    let main;
    let rail = "";
    if (ROW === "r2") {
      main = title + (task.note ? '<div class="quiet-note">' + note + "</div>" : sub);
      if (due || glyphs.length) {
        rail = '<div class="rail">' + (due ? '<span class="m-date tone-' + tone + '">' + due + "</span>" : "") + (glyphs.length ? '<span class="glyphs">' + glyphs.join("") + "</span>" : "") + "</div>";
      }
    } else if (ROW === "r3") {
      const parts = (due ? ['<span class="m-date tone-' + tone + '">' + due + "</span>"] : []).concat(glyphs);
      const line = parts.join('<span class="sep">·</span>') + (task.note ? '<span class="note-pill">' + I("link", 12) + "<span>" + task.note + "</span></span>" : "");
      main = title + sub + (line ? '<div class="meta m-r3">' + line + "</div>" : "");
    } else {
      const left = (due ? '<span class="m-date tone-' + tone + '">' + I("calendar", 13) + due + "</span>" : "") + glyphs.join("");
      main = title + sub + (left || note ? '<div class="meta m-r1"><span class="m-l">' + left + "</span>" + note + "</div>" : "");
    }
    return '<div class="row task ac-row row-' + ROW + (task.done ? " is-done" : "") + '">' + check + '<div class="row-main">' + main + "</div>" + rail + "</div>";
  }

  // Every open task's sent reminder, actionable in one place (mirrors TasksView's Reminders
  // section). More than two collapse into a "+N more reminders" row.
  function reminderStrip() {
    const sent = D.tasks.filter((t) => t.sent && !t.done).sort((x, y) => y.id - x.id);
    const shown = sent.slice(0, 2);
    const more = sent.length - shown.length;
    return (
      '<div class="reminders" role="region" aria-label="Sent reminders">' +
      shown
        .map(
          (t) =>
            '<div class="rem-row">' + I("bell.badge", 18) + '<div class="rem-main"><div class="rem-title">' + t.title + '</div><div class="rem-sub">' + t.sentShort + "</div></div>" +
            btn("Snooze", "tinted", null, "chevron.down") + btn("Dismiss", "bordered") + "</div>"
        )
        .join("") +
      (more > 0 ? '<div class="rem-more">+' + more + " more reminders</div>" : "") +
      "</div>"
    );
  }

  function undoToast() {
    return (
      '<div class="toast" role="status">' + I("checkmark.circle.fill", 18, "toast-ic") +
      '<span class="toast-text">Completed “Standup notes”</span><span class="toast-timer">5 s</span>' +
      '<button class="toast-action">' + I("arrow.uturn.backward", 15) + "Undo</button></div>"
    );
  }

  function phone(dir, inner, tab, extra) {
    return statusBar() + '<div class="scroll">' + inner + "</div>" + (extra || "") + (tab ? tabBar(dir, tab) : "") + '<div class="home-indicator"></div>';
  }

  // ---------- Today ----------

  function attentionTasks() {
    return D.tasks.filter((t) => t.group === "overdue" || t.group === "today");
  }

  function handoverBody(dir) {
    const lines = D.handover.lines
      .map((l) =>
        l.checkbox
          ? '<div class="hl check-line' + (l.ticked ? " ticked" : "") + '">' + I(l.ticked ? "checkmark.square.fill" : "square", 22) + "<span>" + l.text + "</span></div>"
          : '<div class="hl">' + l.text + "</div>"
      )
      .join("");
    const foot =
      dir === "ac"
        ? '<div class="handover-foot">' + btn("Save as note", "bordered", "doc.badge.plus") + '<span class="spacer"></span>' + btn("Dismiss", "tinted", "checkmark") + "</div>"
        : dir === "a"
        ? '<div class="handover-foot"><button class="text-btn">' + I("doc.badge.plus", 15) + 'Save as note</button><span class="spacer"></span><button class="text-btn">' + I("checkmark", 14) + "Dismiss</button></div>"
        : "";
    return '<div class="handover">' + lines + foot + (dir === "b" ? '<div class="handover-foot"><button class="pill-btn sm ghost">' + I("doc.badge.plus", 15) + 'Save as note</button><span class="spacer"></span><button class="pill-btn sm">Dismiss</button></div>' : "") + "</div>";
  }

  function handoverActions(dir) {
    if (dir !== "c") return iconBtn("chevron.left", "Older handover", "sm") + iconBtn("chevron.right", "Newer handover", "sm disabled");
    return iconBtn("chevron.left", "Older handover", "sm") + iconBtn("chevron.right", "Newer handover", "sm disabled") + iconBtn("ellipsis", "Save as note or dismiss", "sm");
  }

  function todayEditor() {
    return '<div class="editor-box"><span class="placeholder">What should tomorrow know?</span></div>';
  }

  function hoursA() {
    return (
      '<div class="hours"><div class="hours-line"><span>Today</span><span class="spacer"></span><b>5</b><span class="muted"> / 8 h</span></div>' +
      '<div class="bar"><span style="width:62.5%"></span></div><div class="synced">' + I("icloud.check", 14) + "Synced 2 min ago</div></div>"
    );
  }

  function ringB() {
    const r = 30;
    const c = 2 * Math.PI * r;
    return (
      '<div class="target-card"><svg class="ring" width="76" height="76" viewBox="0 0 76 76" aria-hidden="true"><circle cx="38" cy="38" r="' + r + '" fill="none" stroke="var(--c-surfaceAlt)" stroke-width="8"/>' +
      '<circle cx="38" cy="38" r="' + r + '" fill="none" stroke="var(--c-accent)" stroke-width="8" stroke-linecap="round" stroke-dasharray="' + (c * 0.625).toFixed(1) + " " + c.toFixed(1) + '" transform="rotate(-90 38 38)"/></svg>' +
      '<div class="target-text"><div class="target-num">5<span> of 8 h</span></div><div class="target-sub">Daily target · 3 h to go</div><div class="synced">' + I("icloud.check", 14) + "Synced with your Mac</div></div></div>"
    );
  }

  function today(dir, state) {
    const tasks = attentionTasks();
    const toast = (state === "undo" ? undoToast() : "") + (state === "snooze" ? snoozeMenu() : "");
    let body;
    if (isA(dir)) {
      body =
        header(dir, "Today", { eyebrow: D.todayShort, actions: [iconBtn("square.and.pencil", "Scratchpad"), iconBtn("gearshape", "Settings")] }) +
        (dir === "ac" ? reminderStrip() : "") +
        section({ title: "Tasks", tone: "danger", count: tasks.length, actions: iconBtn("plus", "Add a task due today", "sm") + '<button class="text-btn">All ' + I("chevron.right", 12) + "</button>", body: tasks.map((t) => taskRow(t, dir, { ctx: "mixed" })).join("") }) +
        section({ title: "Handover", tone: "accent", sub: "· from " + D.handover.from, actions: handoverActions(dir), body: handoverBody(dir) }) +
        section({ title: "Today's handover", tone: "muted", sub: "· for " + D.todayShort, body: todayEditor() }) +
        section({ title: "Hours", tone: "success", body: hoursA() });
    } else if (dir === "b") {
      body =
        header("b", "Today", { eyebrow: D.today, actions: [pill("magnifyingglass", "Search"), pill("square.and.pencil", "Scratchpad")] }) +
        ringB() +
        section({ title: "Needs attention", count: tasks.length, actions: iconBtn("plus.circle.fill", "Add a task due today", "accent"), body: tasks.map((t) => taskRow(t, "b")).join(""), bodyCls: "card" }) +
        section({ title: "Handover", sub: "from " + D.handover.from, actions: handoverActions("b"), body: handoverBody("b"), bodyCls: "card paper" }) +
        section({ title: "Today’s handover", body: todayEditor(), bodyCls: "card" });
    } else {
      const sent = D.tasks.find((t) => t.id === 3);
      body =
        header("c", "Today", { eyebrow: D.today, actions: [iconBtn("square.and.pencil", "Scratchpad"), iconBtn("gearshape", "Settings")] }) +
        '<div class="banner tone-accent">' + I("bell.badge", 18) + '<div class="banner-text"><b>' + sent.title + "</b><span>" + sent.sent + '</span></div><button class="pill-btn sm">Snooze</button><button class="pill-btn sm ghost" aria-label="Dismiss">' + I("xmark", 14) + "</button></div>" +
        '<div class="target-row">' + I("target", 18) + '<span>Daily target</span><div class="capsule"><span style="width:62.5%"></span></div><b>5/8 h</b>' + I("icloud.check", 16, "muted") + "</div>" +
        section({ title: "Needs attention", count: tasks.length, actions: iconBtn("plus", "Add a task due today", "sm"), body: tasks.map((t) => taskRow(t, "c")).join(""), bodyCls: "card" }) +
        section({ title: "Handover · " + D.handover.from, actions: handoverActions("c"), body: handoverBody("c"), bodyCls: "card" }) +
        section({ title: "Today’s handover", body: todayEditor(), bodyCls: "card" });
    }
    return phone(dir, body, "Today", toast);
  }

  // ---------- Tasks ----------

  function scopes(dir) {
    const items = ["All", "Today", "Tomorrow", "This week"];
    return '<div class="scopes scopes-' + dir + '" role="tablist">' + items.map((s, i) => '<span class="scope' + (i === 0 ? " on" : "") + '">' + s + "</span>").join("") + "</div>";
  }

  function searchField(placeholder, cls) {
    return '<div class="search-field ' + (cls || "") + '">' + I("magnifyingglass", 17) + '<span class="placeholder">' + placeholder + "</span>" + I("mic", 17, "muted") + "</div>";
  }

  function taskGroups(dir) {
    return D.groups
      .map((g) => {
        const items = D.tasks.filter((t) => t.group === g.key);
        if (g.folded) {
          return '<div class="folded">' + I("chevron.right", 14) + "<span>" + g.label + '</span><span class="count">' + items.length + "</span></div>";
        }
        return section({ title: g.label, tone: isA(dir) ? g.tone : null, count: items.length, body: items.map((t) => taskRow(t, dir, { ctx: g.key })).join(""), bodyCls: isA(dir) ? "" : "card", cls: "group-" + g.tone });
      })
      .join("");
  }

  function snoozeMenu() {
    return (
      '<div class="menu-scrim"></div><div class="menu" role="menu"><div class="menu-head">' + I("bell.badge", 15) + "Call the bank · reminder sent</div>" +
      ["20 min", "1 hour", "3 hours", "Tomorrow 09:00"].map((l) => '<div class="menu-item" role="menuitem">Snooze ' + l + "</div>").join("") +
      '<div class="menu-item danger" role="menuitem">Dismiss' + I("xmark", 16) + "</div></div>"
    );
  }

  function tasksScreen(dir, state) {
    const extra = (state === "undo" ? undoToast() : "") + (state === "snooze" ? snoozeMenu() : "");
    let body;
    if (isA(dir)) {
      body =
        header(dir, "Tasks", { eyebrow: "8 open · 2 overdue", actions: [iconBtn("square.and.pencil", "Scratchpad")] }) +
        '<div class="quick-add">' + I("plus", 18) + '<span class="qa-text">Call Anna tomorrow 10:00</span></div>' +
        '<div class="qa-preview"><span class="chip tone-accent">' + I("calendar", 13) + "Tomorrow 10:00</span><span class=\"muted\">↵ to add</span></div>" +
        scopes(dir) + (dir === "ac" ? reminderStrip() : "") + taskGroups(dir);
    } else if (dir === "b") {
      body =
        header("b", "Tasks", { eyebrow: "8 open · 2 overdue", actions: [pill("square.and.pencil", "Scratchpad"), pill("plus", "New", "primary")] }) +
        searchField("Search tasks") + scopes("b") + taskGroups("b");
    } else {
      body =
        header("c", "Tasks", { actions: [iconBtn("square.and.pencil", "Scratchpad"), iconBtn("line.3.horizontal.decrease", "Filter")] }) +
        scopes("c") + taskGroups("c");
    }
    const quick = dir === "c" ? '<div class="bottom-add">' + I("plus.circle.fill", 22) + '<span class="placeholder">New task — “Call Anna tomorrow 10:00”</span></div>' : "";
    return phone(dir, body, "Tasks", quick + extra);
  }

  // ---------- Notes ----------

  function treeRow(n, dir) {
    const step = dir === "c" ? 18 : 16;
    // Notes inside a folder line up under the parent folder's icon.
    const width = n.depth * step + (n.kind === "note" && n.depth && dir !== "c" ? 26 : 0);
    const indent = '<span class="indent" style="width:' + width + 'px"></span>';
    if (n.kind === "folder") {
      return (
        '<div class="row folder depth-' + n.depth + '">' + indent + '<span class="disclosure' + (n.open ? " open" : "") + '">' + I("chevron.right", 13) + "</span>" +
        '<span class="folder-ic">' + I("folder", 20) + '</span><span class="row-title">' + n.title + '</span><span class="count">' + n.count + "</span></div>"
      );
    }
    const trail = (n.json ? '<span class="badge-json">JSON</span>' : "") + (n.pinned ? '<span class="pin">' + I("pin.fill", 15) + "</span>" : "");
    return (
      '<div class="row note depth-' + n.depth + '">' + indent + (dir === "c" ? '<span class="note-ic">' + I(n.json ? "curlybraces" : "note.text", 18) + "</span>" : "") +
      '<div class="row-main"><div class="title-line"><span class="row-title">' + n.title + "</span>" + trail + "</div>" +
      (n.excerpt ? '<div class="row-sub">' + n.excerpt + "</div>" : "") + "</div></div>"
    );
  }

  function notesScreen(dir) {
    const rows = D.tree.map((n) => treeRow(n, dir)).join("");
    let body;
    if (isA(dir)) {
      body =
        header(dir, "Notes", { eyebrow: "24 notes", actions: [iconBtn("folder", "New folder"), iconBtn("plus", "New note"), iconBtn("square.and.pencil", "Scratchpad")] }) +
        searchField("Search notes or #tag", "flat") + section({ title: "Notes", tone: "accent", body: rows, cls: "tree" });
    } else if (dir === "b") {
      body =
        header("b", "Notes", { eyebrow: "24 notes in 5 folders", actions: [pill("square.and.pencil", "Scratchpad"), pill("plus", "New", "primary")] }) +
        searchField("Search notes or #tag") + '<section class="sec tree"><div class="sec-body card">' + rows + "</div></section>";
    } else {
      body =
        header("c", "Notes", { actions: [iconBtn("square.and.pencil", "Scratchpad"), iconBtn("ellipsis", "New folder, sort")] }) +
        searchField("Search") + '<section class="sec tree"><div class="sec-body card">' + rows + "</div></section>";
    }
    const add = dir === "c" ? '<div class="bottom-add">' + I("square.and.pencil", 20) + '<span class="placeholder">New note in Notes</span></div>' : "";
    return phone(dir, body, "Notes", add);
  }

  // ---------- Note reader / editor ----------

  function noteNav(dir, state) {
    const json = state === "json";
    const title = json ? "Webhook payload" : "Workshop agenda";
    const modes = '<div class="seg"><span class="' + (state === "reader" ? "on" : "") + '">Read</span><span class="' + (state === "editor" ? "on" : "") + '">Edit</span></div>';
    if (isA(dir)) {
      return (
        '<div class="detail-nav"><button class="back">' + I("chevron.left", 20) + "Notes</button><span class=\"spacer\"></span>" +
        (json ? '<span class="saved">' + I("checkmark", 14) + "Saved</span>" + iconBtn("text.alignleft", "Format") + iconBtn("arrow.down.right.and.arrow.up.left", "Minify") : '<span class="saved">' + I("checkmark", 14) + "Saved</span>" + iconBtn(state === "reader" ? "pencil" : "book.open", state === "reader" ? "Edit" : "Read")) +
        iconBtn("curlybraces", "Switch to " + (json ? "Markdown" : "JSON"), json ? "on" : "") + iconBtn("pin.fill", "Pin", "pin") + iconBtn("ellipsis", "More") +
        '</div><div class="detail-title"><h1 class="large-title">' + title + "</h1>" + (json ? '<span class="badge-json">JSON</span>' : "") + "</div>"
      );
    }
    if (dir === "b") {
      return (
        '<div class="detail-nav"><button class="back">' + I("chevron.left", 20) + "Notes</button><span class=\"spacer\"></span>" +
        (json ? '<span class="badge-json">JSON</span>' : modes) + '<span class="spacer"></span>' + iconBtn("ellipsis", "More") + "</div>" +
        '<div class="detail-title"><div class="crumb">' + (json ? "Notes" : "Notes · Pinned") + '</div><h1 class="large-title">' + title + "</h1></div>"
      );
    }
    return (
      '<div class="detail-nav"><button class="back icon-btn" aria-label="Notes">' + I("chevron.left", 20) + '</button><span class="spacer"></span><div class="glass-group">' +
      iconBtn("pin.fill", "Pin", "pin") + iconBtn("square.and.arrow.up", "Share") + iconBtn("ellipsis", "More") + "</div></div>" +
      '<div class="detail-title"><h1 class="large-title">' + title + "</h1>" + (json ? '<span class="badge-json">JSON</span>' : "") + "</div>"
    );
  }

  function reader() {
    return (
      '<article class="reader">' +
      '<div class="frontmatter">tags: [northwind]<br>aliases: [Northwind workshop]</div>' +
      "<p>Architecture review with <b>Northwind</b>, Thursday 13:00. <span class=\"tag\">#northwind/data-platform</span></p>" +
      "<h2>Topics</h2>" +
      '<div class="md-check ticked">' + I("checkmark.square.fill", 20) + "<span>Current ingest pipeline</span></div>" +
      '<div class="md-check">' + I("square", 20) + "<span>Event schema versioning</span></div>" +
      '<div class="md-check">' + I("square", 20) + "<span>Cost model for the new cluster</span></div>" +
      '<blockquote>Bring the latency graphs from last sprint. See <span class="wikilink">Checkout redesign notes</span>.</blockquote>' +
      '<p class="task-link">Prep: <span class="task-chip">' + I("circle", 13) + "Review pull request · 16:00</span></p>" +
      '<pre class="code"><span class="code-lang">SQL</span><span class="kw">SELECT</span> topic, avg(lag)\n<span class="kw">FROM</span> consumer_lag <span class="kw">GROUP BY</span> topic;</pre>' +
      '<div class="backlinks">' + I("chevron.down", 14) + '<span class="micro-label">Linked mentions</span><span class="count">2</span></div>' +
      '<div class="backlink">' + I("link", 14) + "Weekly sync<span class=\"muted\"> · Meetings</span></div>" +
      '<div class="backlink">' + I("link", 14) + "Northwind kickoff<span class=\"muted\"> · Clients / Northwind</span></div>" +
      "</article>"
    );
  }

  function source() {
    const lines = [
      '<span class="md-fm">---</span>',
      '<span class="md-fm">tags: [northwind]</span>',
      '<span class="md-fm">---</span>',
      "Architecture review with <span class=\"md-mark\">**</span><b>Northwind</b><span class=\"md-mark\">**</span>, Thursday 13:00. <span class=\"tag\">#northwind/data-platform</span>",
      "",
      '<span class="md-mark">## </span><b class="md-h">Topics</b>',
      '<span class="md-mark">- [x]</span> <s class="muted">Current ingest pipeline</s>',
      '<span class="md-mark">- [ ]</span> Event schema versioning',
      '<span class="md-mark">- [ ]</span> Cost model for the new cluster<span class="caret"></span>',
      "",
      '<span class="md-mark">&gt;</span> Bring the latency graphs. See <span class="md-mark">[[</span><span class="wikilink">Checkout redesign notes</span><span class="md-mark">]]</span>.',
    ];
    return '<div class="source">' + lines.map((l) => '<div class="src-line">' + (l || "&nbsp;") + "</div>").join("") + "</div>";
  }

  function keyboard(dir) {
    const rows = ["qwertyuiop", "asdfghjkl", "zxcvbnm"];
    const acc =
      '<div class="accessory">' +
      ['<span class="acc-key">#</span>', '<span class="acc-key">[[ ]]</span>', I("checkmark.square", 20), I("list.bullet", 20), '<span class="acc-key"><b>B</b></span>', I("link", 20)]
        .map((k) => '<button class="acc-btn">' + k + "</button>")
        .join("") +
      '<span class="spacer"></span><button class="acc-btn">' + I("keyboard.chevron.compact.down", 20) + "</button></div>";
    const keys = rows
      .map((r, i) => '<div class="kb-row">' + (i === 2 ? '<span class="key wide">⇧</span>' : "") + r.split("").map((k) => '<span class="key">' + k + "</span>").join("") + (i === 2 ? '<span class="key wide">⌫</span>' : "") + "</div>")
      .join("");
    return '<div class="keyboard kb-' + dir + '">' + acc + '<div class="kb-keys">' + keys + '<div class="kb-row"><span class="key wide">123</span><span class="key space">space</span><span class="key wide">return</span></div></div></div>';
  }

  function jsonEditor(dir) {
    const banner = '<div class="lint">' + I("exclamationmark.triangle", 16) + "<span>Invalid JSON: line 8, col 3</span></div>";
    const code = D.json
      .map((l, i) => {
        const hl = l
          .replace(/("[^"]*")(\s*:)/g, '<span class="j-key">$1</span>$2')
          .replace(/: ("[^"]*")/g, ': <span class="j-str">$1</span>')
          .replace(/\[("[^"]*")\]/g, '[<span class="j-str">$1</span>]')
          .replace(/(-?\d+(?:\.\d+)?)(?=[,\s}]|$)/g, '<span class="j-num">$1</span>');
        return '<div class="code-line' + (i === 7 ? " err" : "") + '"><span class="ln">' + (i + 1) + '</span><span class="lc">' + (hl || "&nbsp;") + "</span></div>";
      })
      .join("");
    const tools =
      dir === "b"
        ? '<div class="json-tools"><button class="pill-btn sm">' + I("text.alignleft", 15) + 'Format</button><button class="pill-btn sm">' + I("arrow.down.right.and.arrow.up.left", 15) + 'Minify</button><span class="spacer"></span><button class="pill-btn sm ghost">Switch to Markdown</button></div>'
        : "";
    return banner + tools + '<div class="json-code">' + code + "</div>";
  }

  function editorScreen(dir, state) {
    const s = state === "default" ? "reader" : state;
    let content;
    if (s === "reader") content = reader();
    else if (s === "editor") content = source();
    else content = jsonEditor(dir);
    let bottom = "";
    if (s === "editor") bottom = keyboard(dir);
    else if (dir === "c") {
      bottom =
        '<div class="bottom-toolbar glass-group">' +
        (s === "json"
          ? iconBtn("text.alignleft", "Format") + iconBtn("arrow.down.right.and.arrow.up.left", "Minify") + '<span class="spacer"></span><div class="seg"><span>MD</span><span class="on">JSON</span></div>'
          : '<div class="seg"><span class="on">Read</span><span>Edit</span></div><span class="spacer"></span>' + iconBtn("curlybraces", "Switch to JSON") + iconBtn("link", "Link a task")) +
        "</div>";
    }
    return phone(dir, '<div class="detail state-' + s + '">' + noteNav(dir, s) + content + "</div>", null, bottom);
  }

  // ---------- Shell & overlays ----------

  function hubRow(icon, title, sub, trail, tone) {
    return '<div class="row hub-row"><span class="hub-ic tone-' + (tone || "accent") + '">' + I(icon, 18) + '</span><div class="row-main"><div class="row-title">' + title + "</div>" + (sub ? '<div class="row-sub">' + sub + "</div>" : "") + "</div>" + (trail || I("chevron.right", 14, "muted")) + "</div>";
  }

  const later = '<span class="later">Later</span>';

  function hub(dir) {
    if (isA(dir)) {
      const body =
        header(dir, "More", { eyebrow: "Badger", actions: [] }) +
        section({ title: "Tools", tone: "accent", body: hubRow("square.and.pencil", "Scratchpad", "Also in every tab’s top bar") + hubRow("gearshape", "Settings", "Theme, daily target, iCloud Sync", null, "muted") }) +
        section({ title: "Sync", tone: "success", body: hubRow("icloud.check", "iCloud Sync", "On · synced 2 min ago", dir === "ac" ? btn("Sync now", "bordered") : '<button class="text-btn">Sync now</button>', "success") }) +
        section({ title: "Coming later", tone: "muted", body: hubRow("clock", "Timesheet", "Log hours against customers", later, "muted") + hubRow("chart.bar", "Reports", "Weekly · Monthly", later, "muted") + hubRow("airplane", "Travel", "Trips and mileage", later, "muted") }) +
        '<p class="footnote">More holds everything beyond the four daily tabs, so the tab bar never grows. Search stays a separate tab.</p>';
      return phone(dir, body, "Hub");
    }
    if (dir === "b") {
      const tile = (icon, title, sub, cls) => '<div class="tile ' + (cls || "") + '"><span class="hub-ic tone-accent">' + I(icon, 20) + '</span><div class="tile-title">' + title + '</div><div class="tile-sub">' + sub + "</div></div>";
      const body =
        header("b", "Workspace", { eyebrow: "Tools that are not daily lists", actions: [pill("magnifyingglass", "Search")] }) +
        '<div class="scratch-card"><div class="sc-head">' + I("square.and.pencil", 18) + '<span>Scratchpad</span><span class="spacer"></span><span class="muted">Markdown</span></div><div class="sc-body">Call notes — Sam<br>– ask about the invoice<br>☐ send the deck</div></div>' +
        '<div class="tiles">' + tile("clock", "Timesheet", "Coming later", "soon") + tile("chart.bar", "Reports", "Weekly · Monthly", "soon") + tile("airplane", "Travel", "Coming later", "soon") + tile("sparkles", "Semantic search", "On-device", "soon") + "</div>" +
        section({ title: "Settings", body: hubRow("gearshape", "Preferences", "Theme · Daily target 8 h") + hubRow("icloud.check", "iCloud Sync", "On · synced with your Mac", null, "success"), bodyCls: "card" });
      return phone("b", body, "Hub");
    }
    const body =
      header("c", "Work", { eyebrow: "Time, reports and travel", actions: [iconBtn("gearshape", "Settings")] }) +
      section({ title: "Timesheet", body: '<div class="empty">' + I("clock", 30) + "<b>Track time on iPhone</b><span>Log hours against customers and projects. Arrives after notes.</span>" + later + "</div>", bodyCls: "card" }) +
      section({ title: "Reports", body: hubRow("chart.bar", "Weekly report", null, later, "muted") + hubRow("calendar", "Monthly report", null, later, "muted"), bodyCls: "card" }) +
      section({ title: "Travel", body: hubRow("airplane", "Trips", null, later, "muted"), bodyCls: "card" }) +
      '<p class="footnote">Settings live behind the gear on Today and here; Scratchpad is a toolbar button on every tab.</p>';
    return phone("c", body, "Hub");
  }

  function scratchpad(dir) {
    const under = today(dir, "default");
    const sheet =
      '<div class="scrim"></div><div class="sheet sheet-' + dir + '" role="dialog" aria-label="Scratchpad"><div class="grabber"></div>' +
      '<div class="sheet-head">' + (dir === "ac" ? btn("Close", "bordered") : dir === "a" ? '<button class="text-btn">Close</button>' : iconBtn("xmark", "Close")) +
      '<span class="sheet-title">Scratchpad</span><span class="spacer"></span><div class="seg sm"><span class="on">MD</span><span>JSON</span></div>' + iconBtn("ellipsis", "Copy as HTML, Read view, Clear") + "</div>" +
      '<div class="sheet-body source"><div class="src-line"><b class="md-h">Call notes — Sam</b></div><div class="src-line"><span class="md-mark">- </span>ask about the invoice</div><div class="src-line"><span class="md-mark">- [ ]</span> send the deck</div><div class="src-line"><span class="md-mark">- [ ]</span> book <span class="tag">#northwind</span> workshop room<span class="caret"></span></div></div>' +
      '<div class="sheet-foot"><span class="muted">Autosaved · not searchable</span><span class="spacer"></span><button class="pill-btn primary">' + I("doc.badge.plus", 16) + "Save as note</button></div></div>";
    // Reuse Today underneath, then lay the sheet over it.
    return under.replace('<div class="home-indicator"></div>', sheet + '<div class="home-indicator"></div>');
  }

  function searchScreen(dir) {
    const s = D.search;
    const hit = (h) => '<div class="row hit"><div class="row-main"><div class="row-title">' + h.title + (h.path ? '<span class="path"> · ' + h.path + "</span>" : "") + '</div><div class="row-sub">' + h.snippet[0] + "<mark>" + h.snippet[1] + "</mark>" + h.snippet[2] + "</div></div></div>";
    const tags = '<div class="tag-chips">' + s.tags.map((t, i) => '<span class="tag-chip' + (i === 0 ? " on" : "") + '">' + t + "</span>").join("") + "</div>";
    const results =
      tags +
      section({ title: "Notes", count: s.notes.length, tone: isA(dir) ? "accent" : null, body: s.notes.map(hit).join(""), bodyCls: isA(dir) ? "" : "card" }) +
      section({ title: "Tasks", count: s.tasks.length, tone: isA(dir) ? "warning" : null, body: s.tasks.map((t) => '<div class="row"><span class="check">' + I("circle", 22) + '</span><div class="row-main"><div class="row-title">' + t.title + '</div><div class="row-sub">' + t.meta + "</div></div></div>").join(""), bodyCls: isA(dir) ? "" : "card" }) +
      section({ title: "Related", sub: isA(dir) ? "· on-device semantic" : "On-device semantic", tone: isA(dir) ? "link" : null, actions: later, body: s.related.map((r) => '<div class="row related">' + I("sparkles", 16) + '<div class="row-main"><div class="row-title">' + r.title + '<span class="path"> · ' + r.path + "</span></div></div></div>").join(""), bodyCls: isA(dir) ? "" : "card" });
    const field = '<div class="search-field active">' + I("magnifyingglass", 17) + "<span>" + s.query + '</span><span class="caret"></span>' + I("xmark", 15, "muted") + "</div>";
    if (isA(dir)) {
      const body = header(dir, "Search", { eyebrow: "Notes · tasks · #tags", actions: [] }) + field + results;
      return phone(dir, body, "Search");
    }
    if (dir === "b") {
      const body = '<div class="detail-nav"><button class="back">' + I("chevron.left", 20) + 'Today</button></div><div class="search-row">' + field + '<button class="text-btn">Cancel</button></div>' + results;
      return phone("b", body, "Today");
    }
    const body = header("c", "Search", { actions: [] }) + results;
    return phone("c", body, null, '<div class="bottom-search">' + field + '<button class="icon-btn glass" aria-label="Close search">' + I("xmark", 18) + "</button></div>");
  }

  function shell(dir, state) {
    if (state === "scratchpad") return scratchpad(dir);
    if (state === "search") return searchScreen(dir);
    return hub(dir);
  }

  const SCREENS = {
    today: { label: "Today", states: [["default", "Default"], ["scrolled", "Scrolled to end"], ["snooze", "Snooze menu open"], ["undo", "Undo toast visible"]], render: today },
    tasks: { label: "Tasks", states: [["default", "Default"], ["scrolled", "Scrolled to end"], ["snooze", "Snooze menu open"], ["undo", "Undo toast visible"]], render: tasksScreen },
    notes: { label: "Notes + Folders", states: [["default", "Default"], ["scrolled", "Scrolled to end"]], render: notesScreen },
    editor: { label: "Note Reader & Editor", states: [["reader", "Note Reader"], ["editor", "Note Editor"], ["json", "JSON Mode"]], render: editorScreen },
    shell: { label: "Shell & Overlays", states: [["hub", "Hub / Settings / Roadmap"], ["scratchpad", "Scratchpad sheet open"], ["search", "Global Search open"]], render: shell },
  };

  for (const s of Object.values(SCREENS)) {
    const draw = s.render;
    s.render = (dir, state, row) => {
      ROW = row || "r1";
      return draw(dir, state);
    };
  }

  window.BadgerScreens = SCREENS;
  // Building blocks reused by the Phase 2 screens (phase2.js), which lock "ac" with R1 rows.
  window.BadgerKit = {
    statusBar, tabBar, iconBtn, header, section, btn, todayEditor, treeRow, source, keyboard, jsonEditor,
    acRow: (task, ctx) => {
      ROW = "r1";
      return acRow(task, ctx);
    },
  };
})();
