// Synthetic sample data for the mockups. It mirrors SampleData.swift and docs/screenshots/ with a
// fixed "today" (Tue, Dec 15) so every capture is deterministic. No real user data.
(function () {
  // Round 2 rows use the compact fields: date (multi-day sections), time, bell (true or a time that
  // differs from the due time) and sentShort (the reminder strip).
  const tasks = [
    { id: 1, title: "Send the invoice", group: "overdue", due: "Mon, Dec 14", dueTone: "danger", date: "Dec 14" },
    {
      id: 2,
      title: "Renew TLS certificate on the staging and production clusters",
      group: "overdue",
      due: "Fri, Dec 11",
      dueTone: "danger",
      sent: "Reminder sent 09:00",
      sentShort: "Sent 09:00 · overdue",
      date: "Dec 11",
      repeat: "Monthly on the 11th",
      note: "Release checklist",
    },
    {
      id: 3,
      title: "Call the bank",
      group: "today",
      due: "Today",
      dueTone: "warning",
      sent: "Reminder sent 30 min ago",
      sentShort: "Sent 30 min ago",
    },
    {
      id: 4,
      title: "Review pull request",
      group: "today",
      due: "16:00",
      dueTone: "warning",
      reminder: "15:45",
      time: "16:00",
      bell: "15:45",
      note: "Checkout redesign notes",
    },
    { id: 5, title: "Standup notes", group: "today", due: "Today", dueTone: "warning", repeat: "Weekdays", reminder: "At due time", bell: true },
    { id: 6, title: "Book dentist", group: "tomorrow", due: "Tomorrow 10:30", dueTone: "muted", time: "10:30" },
    { id: 7, title: "Water the plants", group: "week", due: "Fri", dueTone: "muted", repeat: "Weekly · Fri", date: "Fri" },
    { id: 8, title: "Workshop prep with Northwind", group: "later", due: "Mon, Dec 21", dueTone: "muted", reminder: "1 day before", date: "Dec 21", bell: true },
    { id: 9, title: "Plan the offsite", group: "none", notes: "Venue, agenda, budget" },
    { id: 10, title: "Renew passport", group: "done", done: true, due: "Sun, Dec 13", date: "Dec 13" },
  ];

  const groups = [
    { key: "overdue", label: "Overdue", tone: "danger" },
    { key: "today", label: "Today", tone: "warning" },
    { key: "tomorrow", label: "Tomorrow", tone: "accent" },
    { key: "week", label: "This week", tone: "accent" },
    { key: "later", label: "Later", tone: "muted" },
    { key: "none", label: "No date", tone: "muted" },
    { key: "done", label: "Completed", tone: "success", folded: true },
  ];

  const handover = {
    from: "Mon, Dec 14",
    lines: [
      { text: "Deploy went out at 17:00." },
      { text: "Tag the release", checkbox: true, ticked: true },
      { text: "Check the error dashboard", checkbox: true },
      { text: "Reply to Sam", checkbox: true },
    ],
  };

  // Manual Mac order per level: notes first (pinned, then unpinned), then folders.
  const tree = [
    { kind: "note", depth: 0, title: "Workshop agenda", excerpt: "Architecture review with Northwind, Thursday 13:00.", pinned: true },
    { kind: "note", depth: 0, title: "Quarterly planning: roadmap themes, hiring and budget review", excerpt: "Three themes, two hires, one budget line.", pinned: true },
    { kind: "note", depth: 0, title: "Release checklist", excerpt: "Bump version, tag, verify dmg." },
    { kind: "note", depth: 0, title: "Webhook payload", json: true },
    { kind: "folder", depth: 0, title: "Clients", open: true, count: 5 },
    { kind: "note", depth: 1, title: "Checkout redesign notes", excerpt: "Card validation moves client-side." },
    { kind: "folder", depth: 1, title: "Northwind", open: true, count: 3 },
    { kind: "note", depth: 2, title: "Northwind kickoff", excerpt: "Scope, owners, first milestone." },
    { kind: "folder", depth: 2, title: "Data platform", open: true, count: 2 },
    { kind: "note", depth: 3, title: "Ingest pipeline review", excerpt: "Consumer lag by topic, retention." },
    { kind: "note", depth: 3, title: "Event schema v2", json: true },
    { kind: "folder", depth: 0, title: "Meetings", count: 3 },
    { kind: "folder", depth: 0, title: "Archive", count: 12 },
  ];

  const json = [
    "{",
    '  "event": "invoice.sent",',
    '  "id": 90071992547409931,',
    '  "amount": 1.0,',
    '  "customer": { "name": "Northwind", "tags": ["billing"] },',
    '  "lines": [',
    '    { "sku": "consulting", "hours": 42.5 },',
    "  ],",
    '  "sent_at": "2026-12-14T17:00:00Z"',
    "}",
  ];

  const search = {
    query: "checkout",
    tags: ["#northwind", "#portal-v2", "#billing"],
    notes: [
      { title: "Checkout redesign notes", path: "Clients", snippet: ["Card validation moves client-side; ", "checkout", " keeps 3DS fallback."] },
      { title: "Workshop agenda", path: "", snippet: ["See ", "Checkout", " redesign notes for latency graphs."] },
    ],
    tasks: [{ title: "Review pull request", meta: "Today 16:00 · linked to Checkout redesign notes" }],
    related: [{ title: "Payment flow retro", path: "Meetings" }],
  };

  // Phase 2 (locked A+C + R1) additions. A third sent reminder shows the strip's "+N more" rule
  // without changing the Phase 1 archive's data.
  const p2 = {
    extraSent: { 1: { sent: "Reminder sent 08:00", sentShort: "Sent 08:00 · overdue" } },
    pastHandover: {
      from: "Thu, Dec 10",
      lines: [
        { text: "Northwind asked for the schema draft by Monday." },
        { text: "Send the draft to Sam", checkbox: true, ticked: true },
        { text: "Book the workshop room", checkbox: true, ticked: true },
      ],
    },
    detail: {
      title: "Review pull request",
      notes: "Checkout redesign: card validation and 3DS fallback.",
      date: "Tue, Dec 15",
      time: "16:00",
      weekdays: ["Tue", "Fri"],
      reminders: [
        ["15 min before", "Today 15:45"],
        ["At due time", "Today 16:00"],
      ],
      presets: [
        ["At due time", "Added"],
        ["15 min before", "Added"],
        ["1 hour before", "Today 15:00"],
        ["1 day before", "Mon 14 Dec 16:00"],
        ["1 week before", "Tue 8 Dec 16:00"],
      ],
      full: [
        ["At due time", "Sent · Fri 11 Dec 09:00"], ["15 min before", "Sent · Fri 11 Dec 08:45"], ["1 hour before", "Done · Fri 11 Dec 08:00"],
        ["1 day before", "Done · Thu 10 Dec 09:00"], ["1 week before", "Done · Fri 4 Dec 09:00"], ["Custom", "Mon 11 Jan 08:30"],
        ["Custom", "Tue 12 Jan 13:00"], ["Custom", "Wed 13 Jan 09:00"], ["Custom", "Thu 14 Jan 17:30"], ["Custom", "Fri 15 Jan 07:45"],
      ],
    },
    folderMoves: [
      { title: "Notes", depth: 0, icon: "tray" },
      { title: "Clients", depth: 0, current: true },
      { title: "Northwind", depth: 1 },
      { title: "Data platform", depth: 2, picked: true },
      { title: "Meetings", depth: 0 },
      { title: "Archive", depth: 0 },
    ],
    search: {
      query: "northwind",
      tags: ["#northwind", "#northwind/data-platform", "#billing"],
      notes: [
        { title: "Northwind kickoff", path: "Clients / Northwind", snippet: ["Scope, owners and first milestone for ", "Northwind", "; data platform kickoff on Thursday."] },
        { title: "Ingest pipeline review", path: "Clients / Northwind / Data platform / Reviews 2026", snippet: ["Consumer lag by topic for the ", "Northwind", " ingest; retention stays at 7 days."] },
        { title: "Workshop agenda", path: "Pinned", snippet: ["Architecture review with ", "Northwind", ", Thursday 13:00."] },
      ],
      tasks: [{ title: "Workshop prep with Northwind", meta: "Dec 21", tone: "muted", bell: true }],
      related: [
        { title: "Event schema v2", path: "Clients / Northwind / Data platform", why: "Similar: schema versioning" },
        { title: "Payment flow retro", path: "Meetings", why: "Similar: checkout latency" },
      ],
      suggestions: ["#northwind", "#billing", "#portal-v2", "#meetings"],
    },
    scratch: {
      md: ["# Call notes — Sam", "- ask about the invoice", "- [ ] send the deck", "- [ ] book #northwind workshop room"],
      json: ['{', '  "event": "invoice.sent",', '  "customer": "Northwind",', '  "amount": 1250.0', '}'],
    },
    diagnostics:
      "Couldn't open the database at ~/Library/Group Containers/group.app.badger/Library/Application Support/Badger/badger.sqlite: disk I/O error (SQLITE_IOERR_SHORT_READ, code 522) while reading page 4096 of 18432; journal_mode=WAL; free space 112 MB",
    timesheet: {
      week: "Week 51 · Dec 14–20",
      days: [["Mon", 7.5], ["Tue", 5, true], ["Wed", 0], ["Thu", 0], ["Fri", 0]],
      customers: [["Northwind", "Data platform", 8.5], ["Internal", "Release 1.12", 3], ["Contoso", "Portal v2", 1]],
    },
    reports: {
      kpis: [["Logged", "32.5 h", "of 40 h"], ["Tasks done", "14", "+3 vs last week"], ["Notes", "6", "edited"]],
      days: [["Mon", 7.5], ["Tue", 8], ["Wed", 6], ["Thu", 5.5], ["Fri", 5.5]],
      customers: [["Northwind", 18.5], ["Internal", 9], ["Contoso", 5]],
    },
    travel: {
      trips: [
        { title: "Oslo · Northwind workshop", when: "Thu–Fri, Dec 17–18", meta: "Flight SK 1467 · Hotel booked", tone: "accent", tag: "Upcoming" },
        { title: "Gothenburg · Contoso review", when: "Tue, Dec 8", meta: "Train · 2 receipts", tone: "success", tag: "Done" },
        { title: "Uppsala · Customer visit", when: "Wed, Dec 2", meta: "Car · 142 km", tone: "success", tag: "Done" },
      ],
    },
  };

  window.BadgerData = { tasks, groups, handover, tree, json, search, p2, today: "Tuesday, December 15", todayShort: "Tue, Dec 15" };
})();
