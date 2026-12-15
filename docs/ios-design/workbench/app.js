// Workbench controller: reads ?dir=&screen=&theme=&state=&capture=, applies the direction's
// tokens as CSS custom properties and renders the phone. capture=1 hides the toolbar and frame.
(function () {
  const { tokens } = window.BadgerTokens;
  const SCREENS = window.BadgerScreens;
  const params = new URLSearchParams(location.search);

  const pick = (value, allowed, fallback) => (allowed.includes(value) ? value : fallback);
  const state = {
    dir: pick(params.get("dir"), ["ac", "a", "b", "c"], "ac"),
    screen: pick(params.get("screen"), Object.keys(SCREENS), "today"),
    theme: pick(params.get("theme"), ["light", "dark"], "light"),
    state: params.get("state") || "default",
    row: pick(params.get("row"), ["r1", "r2", "r3"], "r1"),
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

  function render() {
    validState();
    const phone = document.getElementById("phone");
    // "ac" builds on A, so it also gets A's styles.
    phone.className = "phone dir-" + state.dir + (state.dir === "ac" ? " dir-a row-" + state.row : "") + " theme-" + state.theme + " screen-" + state.screen + " state-" + state.state;
    phone.style.cssText = "";
    applyTokens(phone);
    phone.innerHTML = SCREENS[state.screen].render(state.dir, state.state, state.row);
    // "Scrolled to end" shows the content below the fold (the scroll view clips, like a List).
    if (state.state === "scrolled") {
      const scroll = phone.querySelector(".scroll");
      scroll.scrollTop = scroll.scrollHeight;
    }
    document.documentElement.dataset.theme = state.theme;
    if (!capture) renderToolbar();
    const qs = new URLSearchParams({ dir: state.dir, screen: state.screen, theme: state.theme, state: state.state });
    if (state.dir === "ac") qs.set("row", state.row);
    if (capture) qs.set("capture", "1");
    try {
      history.replaceState(null, "", "?" + qs.toString());
    } catch {
      // Safari refuses replaceState on some file:// URLs; the view still renders, only the URL is stale.
    }
    document.title = "Badger iOS · " + tokens[state.dir].name + " · " + SCREENS[state.screen].label;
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
    bar.innerHTML =
      '<div class="wb-brand"><b>Badger iOS</b> · Phase 1 workbench</div>' +
      group("Direction", "dir", [["ac", "A+C · Refined Blend (Round 2)"], ["a", "A · Mac Companion"], ["b", "B · Forest Desk"], ["c", "C · Native Glass"]]) +
      group("Screen", "screen", Object.entries(SCREENS).map(([k, s]) => [k, s.label])) +
      group("Theme", "theme", [["light", "Light"], ["dark", "Dark"]]) +
      group("State", "state", SCREENS[state.screen].states) +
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
