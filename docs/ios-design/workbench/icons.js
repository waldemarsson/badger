// Inline SVG stand-ins for SF Symbols (named after the symbol each maps to), so the workbench
// needs no icon font or CDN and works from file://.
(function () {
  const P = {
    "sun.max": '<circle cx="12" cy="12" r="4"/><path d="M12 2.5v2M12 19.5v2M2.5 12h2M19.5 12h2M5.3 5.3l1.4 1.4M17.3 17.3l1.4 1.4M5.3 18.7l1.4-1.4M17.3 6.7l1.4-1.4"/>',
    checklist: '<path d="M4 6.5l1.5 1.5L8.5 5M4 12.5l1.5 1.5 3-3M4 18.5l1.5 1.5 3-3"/><path d="M11.5 7h8.5M11.5 13h8.5M11.5 19h8.5"/>',
    "note.text": '<rect x="4.5" y="3" width="15" height="18" rx="2.5"/><path d="M8 8h8M8 12h8M8 16h5"/>',
    "ellipsis.circle": '<circle cx="12" cy="12" r="9"/><circle cx="8" cy="12" r=".9" fill="currentColor"/><circle cx="12" cy="12" r=".9" fill="currentColor"/><circle cx="16" cy="12" r=".9" fill="currentColor"/>',
    "square.grid.2x2": '<rect x="3.5" y="3.5" width="7" height="7" rx="1.8"/><rect x="13.5" y="3.5" width="7" height="7" rx="1.8"/><rect x="3.5" y="13.5" width="7" height="7" rx="1.8"/><rect x="13.5" y="13.5" width="7" height="7" rx="1.8"/>',
    briefcase: '<rect x="3" y="7" width="18" height="13" rx="2.5"/><path d="M8.5 7V5.5A1.5 1.5 0 0110 4h4a1.5 1.5 0 011.5 1.5V7M3 12.5h18"/>',
    magnifyingglass: '<circle cx="10.5" cy="10.5" r="6.5"/><path d="M15.5 15.5l5 5"/>',
    "square.and.pencil": '<path d="M19 13v5.5a2 2 0 01-2 2H5.5a2 2 0 01-2-2V7a2 2 0 012-2H11"/><path d="M17.5 3.5l3 3L12 15l-4 1 1-4z"/>',
    gearshape: '<circle cx="12" cy="12" r="3.2"/><path d="M12 2.8l1.6 2.4 2.8-.7.7 2.8 2.4 1.6-1.2 2.6 1.2 2.6-2.4 1.6-.7 2.8-2.8-.7L12 21.2l-1.6-2.4-2.8.7-.7-2.8-2.4-1.6 1.2-2.6-1.2-2.6 2.4-1.6.7-2.8 2.8.7z"/>',
    plus: '<path d="M12 5v14M5 12h14"/>',
    "plus.circle.fill": '<circle cx="12" cy="12" r="9.5" fill="currentColor" stroke="none"/><path d="M12 7.5v9M7.5 12h9" stroke="var(--c-onAccent,#fff)"/>',
    "chevron.left": '<path d="M15 5l-7 7 7 7"/>',
    "chevron.right": '<path d="M9 5l7 7-7 7"/>',
    "chevron.down": '<path d="M5 9l7 7 7-7"/>',
    folder: '<path d="M3 7a2 2 0 012-2h4l2 2.5h8a2 2 0 012 2V17a2 2 0 01-2 2H5a2 2 0 01-2-2z"/>',
    "pin.fill": '<path d="M9 3h6l-1 6 3.5 3v1.5h-11V12L10 9z" fill="currentColor"/><path d="M12 13.5V21"/>',
    bell: '<path d="M6 16.5V11a6 6 0 0112 0v5.5l1.5 2h-15z"/><path d="M10 20.5a2 2 0 004 0"/>',
    "bell.badge": '<path d="M6 16.5V11a6 6 0 019-5.2M18 11v5.5l1.5 2h-15l1.5-2"/><path d="M10 20.5a2 2 0 004 0"/><circle cx="18" cy="6" r="2.6" fill="currentColor"/>',
    repeat: '<path d="M4 11V9.5A3.5 3.5 0 017.5 6H19l-3-3M20 13v1.5a3.5 3.5 0 01-3.5 3.5H5l3 3"/>',
    calendar: '<rect x="3.5" y="5" width="17" height="15.5" rx="2.5"/><path d="M3.5 10h17M8 3v4M16 3v4"/>',
    link: '<path d="M10 14a4 4 0 005.7 0l3-3a4 4 0 00-5.7-5.7l-1 1"/><path d="M14 10a4 4 0 00-5.7 0l-3 3a4 4 0 005.7 5.7l1-1"/>',
    checkmark: '<path d="M5 12.5l4.5 4.5L19 7.5"/>',
    circle: '<circle cx="12" cy="12" r="9"/>',
    "checkmark.circle.fill": '<circle cx="12" cy="12" r="9.5" fill="currentColor" stroke="none"/><path d="M7.5 12.3l3 3 6-6.3" stroke="var(--c-onAccent,#fff)"/>',
    square: '<rect x="4" y="4" width="16" height="16" rx="3.5"/>',
    "checkmark.square.fill": '<rect x="3.5" y="3.5" width="17" height="17" rx="4" fill="currentColor" stroke="none"/><path d="M7.5 12.3l3 3 6-6.3" stroke="var(--c-onAccent,#fff)"/>',
    xmark: '<path d="M6 6l12 12M18 6L6 18"/>',
    "arrow.uturn.backward": '<path d="M9 14L4 9l5-5"/><path d="M4 9h10.5a5.5 5.5 0 010 11H11"/>',
    "doc.badge.plus": '<path d="M13.5 3H7a2 2 0 00-2 2v14a2 2 0 002 2h10a2 2 0 002-2V8.5z"/><path d="M13.5 3v5.5H19M12 11.5v6M9 14.5h6"/>',
    clock: '<circle cx="12" cy="12" r="9"/><path d="M12 7v5l3.5 2"/>',
    "chart.bar": '<path d="M5 20V12M10 20V6M15 20v-9M20 20V9M3 20.5h18"/>',
    airplane: '<path d="M10.5 3.5c0-1 3-1 3 0V9l7 4.5v2l-7-2V18l2.5 2v1.5L12 20.5l-4 1V20l2.5-2v-4.5l-7 2v-2l7-4.5z"/>',
    photo: '<rect x="3" y="4.5" width="18" height="15" rx="2.5"/><circle cx="8.5" cy="9.5" r="1.8"/><path d="M3.5 17.5l5-5 4 4 2.5-2.5 5.5 5"/>',
    sparkles: '<path d="M10 3l1.7 4.8L16.5 9.5l-4.8 1.7L10 16l-1.7-4.8L3.5 9.5l4.8-1.7zM18 14l.9 2.1L21 17l-2.1.9L18 20l-.9-2.1L15 17l2.1-.9z"/>',
    "icloud.check": '<path d="M7 18.5a4.5 4.5 0 01-.6-9A6 6 0 0118 8.5a4.5 4.5 0 01-.5 10z"/><path d="M9.5 13.5l2 2 3.5-3.5"/>',
    "book.open": '<path d="M12 6.5C10 5 7 4.5 3.5 5v13.5c3.5-.5 6.5 0 8.5 1.5 2-1.5 5-2 8.5-1.5V5C17 4.5 14 5 12 6.5zM12 6.5V20"/>',
    pencil: '<path d="M16.5 3.5l4 4L8 20H4v-4z"/><path d="M14 6l4 4"/>',
    curlybraces: '<path d="M9 3.5c-2 0-3 1-3 3v2.5c0 1.5-1 2.5-2.5 3 1.5.5 2.5 1.5 2.5 3v2.5c0 2 1 3 3 3M15 3.5c2 0 3 1 3 3v2.5c0 1.5 1 2.5 2.5 3-1.5.5-2.5 1.5-2.5 3v2.5c0 2-1 3-3 3"/>',
    "text.alignleft": '<path d="M4 6h16M4 10h10M4 14h16M4 18h10"/>',
    "arrow.down.right.and.arrow.up.left": '<path d="M4 4l6 6M10 5v5H5M20 20l-6-6M14 19v-5h5"/>',
    ellipsis: '<circle cx="6" cy="12" r="1.3" fill="currentColor"/><circle cx="12" cy="12" r="1.3" fill="currentColor"/><circle cx="18" cy="12" r="1.3" fill="currentColor"/>',
    "line.3.horizontal.decrease": '<path d="M4 7h16M7 12h10M10 17h4"/>',
    "eye.slash": '<path d="M3 12s3.5-6 9-6 9 6 9 6-3.5 6-9 6-9-6-9-6z"/><circle cx="12" cy="12" r="2.8"/><path d="M4 4l16 16"/>',
    number: '<path d="M10 4L8 20M16 4l-2 16M4.5 9h15M4 15h15"/>',
    "list.bullet": '<circle cx="5" cy="6.5" r="1" fill="currentColor"/><circle cx="5" cy="12" r="1" fill="currentColor"/><circle cx="5" cy="17.5" r="1" fill="currentColor"/><path d="M9 6.5h11M9 12h11M9 17.5h11"/>',
    "checkmark.square": '<rect x="4" y="4" width="16" height="16" rx="3.5"/><path d="M8 12.3l2.8 2.8L16 9.5"/>',
    "keyboard.chevron.compact.down": '<rect x="3" y="4" width="18" height="11" rx="2"/><path d="M6.5 8h1M10 8h1M13.5 8h1M17 8h.5M7.5 11.5h9M9 18.5l3 2 3-2"/>',
    "brackets": '<path d="M7 4H4v16h3M17 4h3v16h-3M10 4H8.5v16H10M14 4h1.5v16H14"/>',
    "arrow.clockwise": '<path d="M19.5 12a7.5 7.5 0 11-2.2-5.3"/><path d="M19.5 4v4.5H15"/>',
    "square.on.square": '<rect x="8" y="8" width="12.5" height="12.5" rx="2.5"/><path d="M16 5.5V5a1.5 1.5 0 00-1.5-1.5h-9A1.5 1.5 0 004 5v9a1.5 1.5 0 001.5 1.5H6"/>',
    trash: '<path d="M4.5 6.5h15M9.5 6.5V4.5h5v2M6.5 6.5l1 13.5h9l1-13.5"/>',
    "exclamationmark.triangle": '<path d="M12 3.5l9.5 16.5h-19z"/><path d="M12 10v4.5M12 17.3v.2"/>',
    "moon": '<path d="M19.5 14.5A8 8 0 019.5 4.5a8 8 0 1010 10z"/>',
    "target": '<circle cx="12" cy="12" r="8.5"/><circle cx="12" cy="12" r="4.5"/><circle cx="12" cy="12" r="1" fill="currentColor"/>',
    "square.and.arrow.up": '<path d="M12 3v12M8 7l4-4 4 4"/><path d="M8 10.5H6a1.5 1.5 0 00-1.5 1.5v7A1.5 1.5 0 006 20.5h12a1.5 1.5 0 001.5-1.5v-7a1.5 1.5 0 00-1.5-1.5h-2"/>',
    mic: '<rect x="9" y="3" width="6" height="11.5" rx="3"/><path d="M5.5 11.5a6.5 6.5 0 0013 0M12 18v3"/>',
    "rectangle.stack": '<rect x="3.5" y="8" width="17" height="12.5" rx="2.5"/><path d="M6 5.5h12M8.5 3h7"/>',
  };

  window.BadgerIcon = function icon(name, size, extraClass) {
    const s = size || 20;
    const body = P[name];
    if (!body) throw new Error("Unknown icon: " + name);
    return (
      '<svg class="ic ' + (extraClass || "") + '" width="' + s + '" height="' + s +
      '" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.7" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true">' +
      body + "</svg>"
    );
  };
})();
