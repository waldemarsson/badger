// Workbench controller. Phase 2 (default) shows the locked A+C Refined Blend with R1 task rows
// across every screen: ?screen=&state=&theme=&capture=. The Phase 1 archive (?phase=1&dir=&row=)
// keeps the A/B/C directions and R1–R3 rows as they were reviewed. capture=1 hides the toolbar.
(function () {
  const { tokens } = window.BadgerTokens;
  const params = new URLSearchParams(location.search);
  const phase1 = params.get("phase") === "1";
  const SCREENS = phase1 ? window.BadgerScreens : window.BadgerScreensP2;

  const pick = (value, allowed, fallback) => (allowed.includes(value) ? value : fallback);
  const state = {
    dir: phase1 ? pick(params.get("dir"), ["ac", "a", "b", "c"], "ac") : "ac",
    screen: pick(params.get("screen"), Object.keys(SCREENS), "today"),
    theme: pick(params.get("theme"), ["light", "dark"], "light"),
    state: params.get("state") || "",
    row: phase1 ? pick(params.get("row"), ["r1", "r2", "r3"], "r1") : "r1",
  };
  const capture = params.get("capture") === "1";
  if (capture) document.body.classList.add("capture");

  const kebab = (s) => s.replace(/[A-Z]/g, (m) => "-" + m.toLowerCase());

  function applyTokens(el) {
    const t = tokens[state.dir];
    const vars = [];
    for (const [k, v] of Object.entries(t.color[state.theme])) vars.push(["--c-" + k, v]);
    for (const [k, v] of Object.entries(t.type)) {
      vars.push(["--fs-" + kebab(k), v.size + "px"], ["--fw-" + kebab(k), String(v.weight)], ["--ff-" + kebab(k), v.family]);
      vars.push(["--tt-" + kebab(k), v.extra === "upper" ? "uppercase" : "none"]);
    }
    for (const [k, v] of Object.entries(t.space)) vars.push(["--sp-" + kebab(k), v + "px"]);
    for (const [k, v] of Object.entries(t.radius)) vars.push(["--r-" + kebab(k), v + "px"]);
    for (const [k, v] of vars) el.style.setProperty(k, v);
  }

  function validState() {
    const states = SCREENS[state.screen].states.map((s) => s[0]);
    if (!states.includes(state.state)) state.state = states[0];
  }

  // A view (or a sheet inside it) can ask to be shown scrolled: data-scroll="end", or a selector
  // to bring to the top (under the status bar in the main scroll view).
  function applyScroll(phone) {
    if (phase1 && state.state === "scrolled") phone.querySelector(".scroll").dataset.scroll = "end";
    for (const box of phone.querySelectorAll("[data-scroll]")) {
      const target = box.dataset.scroll;
      if (target === "end") {
        box.scrollTop = box.scrollHeight;
        continue;
      }
      const el = box.querySelector(target);
      const inset = box.classList.contains("scroll") ? 59 : 0;
      if (el) box.scrollTop += el.getBoundingClientRect().top - box.getBoundingClientRect().top - inset;
    }
  }

  function render() {
    validState();
    const phone = document.getElementById("phone");
    // "ac" builds on A, so it also gets A's styles.
    phone.className =
      "phone dir-" + state.dir + (state.dir === "ac" ? " dir-a row-" + state.row : "") + (phase1 ? "" : " p2") + " theme-" + state.theme + " screen-" + state.screen + " state-" + state.state;
    phone.style.cssText = "";
    applyTokens(phone);
    phone.innerHTML = SCREENS[state.screen].render(state.dir, state.state, state.row);
    applyScroll(phone);
    document.documentElement.dataset.theme = state.theme;
    if (!capture) renderToolbar();
    const qs = new URLSearchParams(phase1 ? { phase: "1", dir: state.dir } : {});
    qs.set("screen", state.screen);
    qs.set("theme", state.theme);
    qs.set("state", state.state);
    if (phase1 && state.dir === "ac") qs.set("row", state.row);
    if (capture) qs.set("capture", "1");
    try {
      history.replaceState(null, "", "?" + qs.toString());
    } catch {
      // Safari refuses replaceState on some file:// URLs; the view still renders, only the URL is stale.
    }
    document.title = "Badger iOS · " + (phase1 ? tokens[state.dir].name : "Phase 2") + " · " + SCREENS[state.screen].label;
  }

  function group(label, key, options) {
    const buttons = options
      .map(([value, text]) => '<button type="button" data-key="' + key + '" data-value="' + value + '" aria-pressed="' + (state[key] === value) + '">' + text + "</button>")
      .join("");
    return '<div class="wb-group" role="group" aria-label="' + label + '"><span class="wb-label">' + label + "</span>" + buttons + "</div>";
  }

  function renderToolbar() {
    const bar = document.getElementById("toolbar");
    const t = tokens[state.dir];
    const screens = group("Screen", "screen", Object.entries(SCREENS).map(([k, s]) => [k, s.label]));
    const common = group("Theme", "theme", [["light", "Light"], ["dark", "Dark"]]) + group("State", "state", SCREENS[state.screen].states);
    if (!phase1) {
      bar.innerHTML =
        '<div class="wb-brand"><b>Badger iOS</b> · Phase 2 · locked design</div>' + screens + common +
        '<p class="wb-note"><b>A+C · Refined Blend</b> with <b>R1 · Todoist Split</b> rows. iPhone 17 · 402 × 874 pt. Contract: <code>DESIGN-CONTRACT.md</code>.</p>' +
        '<a class="wb-link" href="?phase=1">Phase 1 archive (directions A · B · C, rows R1–R3) →</a>';
      return;
    }
    bar.innerHTML =
      '<a class="wb-link" href="?">← Phase 2 · locked design</a>' +
      '<div class="wb-brand"><b>Badger iOS</b> · Phase 1 archive</div>' +
      group("Direction", "dir", [["ac", "A+C · Refined Blend (Round 2)"], ["a", "A · Mac Companion"], ["b", "B · Forest Desk"], ["c", "C · Native Glass"]]) +
      screens + common +
      (state.dir === "ac" ? group("Task rows", "row", [["r1", "R1 · Todoist Split"], ["r2", "R2 · 2Do Trailing Rail"], ["r3", "R3 · Quiet Meta Strip"]]) : "") +
      '<p class="wb-note"><b>' + t.name + "</b> — " + t.tagline + ". iPhone 17 · 402 × 874 pt.</p>";
  }

  document.addEventListener("click", (e) => {
    const b = e.target.closest("button[data-key]");
    if (!b) return;
    state[b.dataset.key] = b.dataset.value;
    render();
  });

  render();
})();
