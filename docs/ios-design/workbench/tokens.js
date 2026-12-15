// Design tokens per direction. Every key maps 1-to-1 to a future SwiftUI Theme.swift member:
//   color.<name>      → Color.theme.<name> (asset-catalog colour with Light + Dark appearances)
//   type.<style>      → Font.theme.<style> (size pt, weight, design: .default / .serif)
//   space.<step>      → CGFloat spacing constant (pt)
//   radius.<step>     → CGFloat corner radius (pt), drawn as RoundedRectangle(style: .continuous)
// The workbench turns them into CSS custom properties (--c-*, --fs-*, --sp-*, --r-*) on the phone.
// All colours are opaque except the Liquid Glass bars in C, which SwiftUI draws as .glassEffect().
(function () {
  const SANS = '-apple-system, BlinkMacSystemFont, "SF Pro Text", "SF Pro Display", ui-sans-serif, system-ui, sans-serif';
  const SERIF = 'ui-serif, "New York", "Iowan Old Style", Georgia, serif';
  const MONO = 'ui-monospace, "SF Mono", Menlo, monospace';

  // [size, weight, family, extra] — extra: "upper" for tracked uppercase micro headers.
  const t = (size, weight, family, extra) => ({ size, weight, family: family || SANS, extra: extra || "" });

  const tokens = {
    a: {
      name: "Mac Companion",
      tagline: "Editorial precision · Slate + Sky",
      color: {
        light: {
          bg: "#FFFFFF", surface: "#FFFFFF", surfaceAlt: "#F1F5F9", separator: "#E2E8F0",
          ink: "#0F172A", ink2: "#475569", ink3: "#64748B",
          accent: "#0369A1", primary: "#020617", onPrimary: "#FFFFFF", onAccent: "#FFFFFF",
          success: "#047857", warning: "#B45309", danger: "#B91C1C", link: "#6D28D9", pin: "#D97706",
          accentTint: "#F0F9FF", dangerTint: "#FEF2F2", warningTint: "#FFFBEB", successTint: "#ECFDF5",
          tabBar: "#FFFFFF", tabInk: "#64748B", codeBg: "#F8FAFC",
          toast: "#0F172A", onToast: "#F8FAFC", toastAction: "#7DD3FC", scrim: "rgba(15,23,42,0.32)",
        },
        dark: {
          bg: "#0A0A0A", surface: "#171717", surfaceAlt: "#262626", separator: "#262626",
          ink: "#F5F5F5", ink2: "#A3A3A3", ink3: "#8A8A8A",
          accent: "#38BDF8", primary: "#F5F5F5", onPrimary: "#0A0A0A", onAccent: "#0A0A0A",
          success: "#34D399", warning: "#FBBF24", danger: "#F87171", link: "#A78BFA", pin: "#FBBF24",
          accentTint: "#0B1C25", dangerTint: "#2A1212", warningTint: "#291F0B", successTint: "#0B2219",
          tabBar: "#0A0A0A", tabInk: "#8A8A8A", codeBg: "#171717",
          toast: "#F5F5F5", onToast: "#0A0A0A", toastAction: "#0369A1", scrim: "rgba(0,0,0,0.55)",
        },
      },
      type: {
        largeTitle: t(28, 700), title: t(20, 650), headline: t(16, 600), body: t(16, 400),
        subhead: t(14, 400), footnote: t(13, 400), caption: t(12, 500), micro: t(11, 700, SANS, "upper"),
        mono: t(14, 400, MONO),
      },
      space: { xs: 4, sm: 8, md: 12, lg: 20, xl: 28, rowY: 11, rowX: 20 },
      radius: { chip: 6, control: 10, card: 12, sheet: 16 },
    },
    b: {
      name: "Forest Desk",
      tagline: "Warm brand identity · Deep forest + Cream",
      color: {
        light: {
          bg: "#F2EFE8", surface: "#FAF9F6", surfaceAlt: "#ECE8DF", separator: "#E3DED3",
          ink: "#1C1F1D", ink2: "#57534E", ink3: "#6F6A63",
          accent: "#166534", primary: "#14532D", onPrimary: "#FAF9F6", onAccent: "#FAF9F6",
          success: "#166534", warning: "#8A5A0B", danger: "#B4432A", link: "#3F5E8C", pin: "#B7791F",
          accentTint: "#E7F0E6", dangerTint: "#F8E9E4", warningTint: "#F7EFD9", successTint: "#E7F0E6",
          tabBar: "#FAF9F6", tabInk: "#6F6A63", codeBg: "#F1EEE7",
          toast: "#1C2A21", onToast: "#F3F1EA", toastAction: "#9AD3A8", scrim: "rgba(28,31,29,0.35)",
        },
        dark: {
          bg: "#121413", surface: "#1C1F1D", surfaceAlt: "#262A27", separator: "#2C312D",
          ink: "#ECEAE3", ink2: "#B3AEA4", ink3: "#959087",
          accent: "#7DC895", primary: "#7DC895", onPrimary: "#0F1A13", onAccent: "#0F1A13",
          success: "#7DC895", warning: "#D9A441", danger: "#E08467", link: "#8FA9D6", pin: "#D9A441",
          accentTint: "#1B2A20", dangerTint: "#2E1E19", warningTint: "#2B2416", successTint: "#1B2A20",
          tabBar: "#171A18", tabInk: "#959087", codeBg: "#191C1A",
          toast: "#ECEAE3", onToast: "#121413", toastAction: "#166534", scrim: "rgba(0,0,0,0.55)",
        },
      },
      type: {
        largeTitle: t(34, 600, SERIF), title: t(22, 600, SERIF), headline: t(17, 600), body: t(17, 400),
        subhead: t(15, 400), footnote: t(13, 400), caption: t(12, 500), micro: t(17, 600, SERIF),
        mono: t(14, 400, MONO),
      },
      space: { xs: 4, sm: 8, md: 14, lg: 20, xl: 28, rowY: 14, rowX: 18 },
      radius: { chip: 999, control: 14, card: 20, sheet: 28 },
    },
    c: {
      name: "iOS 27 Native Glass",
      tagline: "Compact productivity · Liquid Glass + Sky",
      color: {
        light: {
          bg: "#F2F2F7", surface: "#FFFFFF", surfaceAlt: "#E9E9EE", separator: "#DCDCE0",
          ink: "#000000", ink2: "#6C6C70", ink3: "#8A8A8E",
          accent: "#0068B0", primary: "#0068B0", onPrimary: "#FFFFFF", onAccent: "#FFFFFF",
          success: "#1E7A34", warning: "#B25000", danger: "#D70015", link: "#8944AB", pin: "#FF9500",
          accentTint: "#E5F2FB", dangerTint: "#FDECEE", warningTint: "#FFF3E0", successTint: "#E8F5EC",
          tabBar: "rgba(255,255,255,0.82)", tabInk: "#6C6C70", codeBg: "#F2F2F7",
          toast: "#2C2C2E", onToast: "#FFFFFF", toastAction: "#64D2FF", scrim: "rgba(0,0,0,0.25)",
        },
        dark: {
          bg: "#000000", surface: "#1C1C1E", surfaceAlt: "#2C2C2E", separator: "#38383A",
          ink: "#FFFFFF", ink2: "#AEAEB2", ink3: "#8E8E93",
          accent: "#4FC3F7", primary: "#4FC3F7", onPrimary: "#00121C", onAccent: "#00121C",
          success: "#30D158", warning: "#FF9F0A", danger: "#FF6961", link: "#DA8FFF", pin: "#FF9F0A",
          accentTint: "#0D2533", dangerTint: "#3A1614", warningTint: "#33240A", successTint: "#0F2E17",
          tabBar: "rgba(44,44,46,0.82)", tabInk: "#8E8E93", codeBg: "#1C1C1E",
          toast: "#E5E5EA", onToast: "#000000", toastAction: "#0060A0", scrim: "rgba(0,0,0,0.5)",
        },
      },
      type: {
        largeTitle: t(34, 700), title: t(22, 700), headline: t(16, 600), body: t(16, 400),
        subhead: t(14, 400), footnote: t(13, 400), caption: t(12, 500), micro: t(13, 600),
        mono: t(13, 400, MONO),
      },
      space: { xs: 4, sm: 6, md: 10, lg: 16, xl: 22, rowY: 9, rowX: 16 },
      radius: { chip: 999, control: 999, card: 24, sheet: 34 },
    },
  };

  // Round 2: the owner's A+C blend keeps A's palette, type and spacing, and adds two control
  // colours: a hairline for bordered buttons and the selected segment of the scope bar.
  tokens.ac = {
    ...tokens.a,
    name: "A+C · Refined Blend",
    tagline: "A's flat Mac canvas and docked tab bar + C's reminder strip",
    color: {
      light: { ...tokens.a.color.light, controlBorder: "#CBD5E1", segmentOn: "#FFFFFF", linkTint: "#F5F3FF" },
      dark: { ...tokens.a.color.dark, controlBorder: "#404040", segmentOn: "#404040", linkTint: "#1C1530" },
    },
    // Phase 2 lock: subhead and mono snap to Apple text styles (.subheadline 15 pt,
    // .footnote.monospaced() 13 pt) so every Font.theme member is a Dynamic Type style.
    type: { ...tokens.a.type, subhead: t(15, 400), mono: t(13, 400, MONO) },
  };

  // Text/background pairs that must meet WCAG AA, checked by capture.mjs. ink3 is tertiary text
  // (placeholders, disabled, metadata separators) and only needs the 3:1 large/UI threshold.
  const contrastPairs = [
    ...["ink", "ink2", "accent", "success", "warning", "danger", "link"].flatMap((fg) => [
      [fg, "surface", 4.5],
      [fg, "bg", 4.5],
    ]),
    ["ink3", "surface", 3],
    ["ink3", "bg", 3],
    ["onPrimary", "primary", 4.5],
    ["onAccent", "accent", 4.5],
    ["onToast", "toast", 4.5],
    ["toastAction", "toast", 4.5],
    ["accent", "accentTint", 4.5],
    ["danger", "dangerTint", 4.5],
    ["warning", "warningTint", 4.5],
    ["success", "successTint", 4.5],
    ["ink", "accentTint", 4.5],
    // Phase 2 (A+C) surfaces: Related pills, segmented controls, search highlights, chips.
    ["link", "linkTint", 4.5],
    ["ink", "linkTint", 4.5],
    ["ink", "surfaceAlt", 4.5],
    ["ink2", "surfaceAlt", 4.5],
    ["ink2", "accentTint", 4.5],
    ["ink", "warningTint", 4.5],
    ["ink", "segmentOn", 4.5],
    ["ink3", "surfaceAlt", 3],
  ];

  window.BadgerTokens = { tokens, contrastPairs };
})();
