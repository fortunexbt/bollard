"use strict";

const select = (query) => document.querySelector(query);
const all = (query) => [...document.querySelectorAll(query)];
const views = ["activity", "previews", "sessions", "projects", "review", "conversation", "cpu", "memory"];

const panelRoot = select("#live-panel");
const panel = new window.BollardPanel(panelRoot);
const viewer = new window.BollardViewer();
const appearance = select(".product .appearance");

// The panel is drawn at its native 458 × 658 points and scaled to fit its slot.
const fit = new ResizeObserver((entries) => {
  for (const entry of entries) entry.target.style.setProperty("--s", entry.target.clientWidth / 458);
});
all(".bp-slot").forEach((slot) => fit.observe(slot));

panel.addEventListener("open", (event) => viewer.open(event.detail, panelRoot.closest(".bp-host")));
panel.addEventListener("change", sync);
panel.addEventListener("appearance", sync);

// ?view= and ?appearance= open the panel on a given screen, so a link can point at one.
function show(name) {
  if (name === "conversation") { panel.setPage("sessions"); panel.openThread("gallery") }
  else if (name === "cpu" || name === "memory") { panel.setPage("activity"); panel.act("metric", { metric: name }) }
  else panel.setPage(name);
}
function sync() {
  panelRoot.dataset.view = panel.view;
  appearance.setAttribute("aria-pressed", panel.state.light);
  appearance.querySelector("span").textContent = panel.state.light ? "Dark" : "Light";
}
const params = new URLSearchParams(location.search);
if (params.get("appearance") === "light") panel.set({ light: true });
if (views.includes(params.get("view"))) {
  show(params.get("view"));
  if (!location.hash) select("#demo").scrollIntoView({ block: "center" });
}
sync();

appearance.addEventListener("click", () => {
  panel.set({ light: !panel.state.light });
  sync();
});

// Swiping sideways on a phone changes pages, like the app's own page bar.
let start;
panelRoot.addEventListener("touchstart", (event) => {
  start = event.touches.length === 1 && !event.target.closest(".bp-strip, input") ? event.touches[0] : null;
}, { passive: true });
panelRoot.addEventListener("touchend", (event) => {
  if (!start || panel.state.cover) return;
  const x = event.changedTouches[0].clientX - start.clientX;
  const y = event.changedTouches[0].clientY - start.clientY;
  const pages = views.slice(0, 5);
  if (Math.abs(x) > 48 && Math.abs(x) > Math.abs(y) * 1.6) panel.setPage(pages[(pages.indexOf(panel.state.page) - Math.sign(x) + 5) % 5]);
  start = null;
}, { passive: true });

let toastTimer;
function notify(text) {
  const toast = select(".toast");
  toast.textContent = text;
  toast.classList.add("visible");
  clearTimeout(toastTimer);
  toastTimer = setTimeout(() => toast.classList.remove("visible"), 2300);
}
for (const button of all("[data-copy]")) {
  button.addEventListener("click", async () => {
    const source = document.getElementById(button.dataset.copy);
    try {
      await navigator.clipboard.writeText(source.textContent);
      const icon = button.querySelector("use");
      icon.setAttribute("href", "#check");
      setTimeout(() => icon.setAttribute("href", "#copy"), 1700);
      notify({command: "Command copied", "brew-code": "Homebrew commands copied", "agent-prompt": "Agent prompt copied"}[button.dataset.copy]);
    } catch {
      const selection = window.getSelection();
      selection.selectAllChildren(source);
      notify("Text selected. Copy it to continue.");
    }
  });
}

// Each story below the hero is the same live panel, opened on the screen it describes. Built as it nears the viewport.
const mounts = new IntersectionObserver((entries) => {
  for (const { isIntersecting, target } of entries) {
    if (!isIntersecting) continue;
    mounts.unobserve(target);
    // Read the screen first: the panel writes its own data-page on the root.
    const { page, thread } = target.dataset;
    const light = "light" in target.dataset;
    const story = new window.BollardPanel(target);
    if (light) story.set({ light: true });
    story.setPage(page);
    if (thread) {
      // Opening a thread focuses its Back button for keyboard users; a section mounting as you scroll must not.
      const focused = document.activeElement;
      story.openThread(thread);
      if (focused && focused !== document.body) focused.focus({ preventScroll: true });
      else document.activeElement?.blur();
    }
    story.addEventListener("open", (event) => viewer.open(event.detail, target.closest(".bp-host")));
  }
}, { rootMargin: "600px 0px" });
all(".bp-mount").forEach((root) => mounts.observe(root));
