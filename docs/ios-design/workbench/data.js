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
      sentShort: "Sent 09:00 · overdue since Dec 11",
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
      sentShort: "Sent 30 min ago · due today",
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

  window.BadgerData = { tasks, groups, handover, tree, json, search, today: "Tuesday, December 15", todayShort: "Tue, Dec 15" };
})();
