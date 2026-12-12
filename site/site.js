"use strict";

const select = (query) => document.querySelector(query);
const all = (query) => [...document.querySelectorAll(query)];
const views = ["activity", "previews", "sessions", "projects", "review", "conversation", "cpu", "memory"];

const panelRoot = select("#live-panel");
const panel = new window.BollardPanel(panelRoot);
new window.BollardWindow(panel, panelRoot.closest(".bp-slot"));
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
reveal(panelRoot.closest(".bp-slot"), "drop");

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
      notify({command: "Command copied", "brew-code": "Homebrew commands copied"}[button.dataset.copy]);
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
    new window.BollardWindow(story, target.closest(".bp-slot"));
    if (light) story.set({ light: true });
    story.setPage(page);
    if (thread) story.openThread(thread);
    story.addEventListener("open", (event) => viewer.open(event.detail, target.closest(".bp-host")));
  }
}, { rootMargin: "600px 0px" });
all(".bp-mount").forEach((root) => mounts.observe(root));

// Panels below the hero rise in once most of them is on screen. They are already built by then.
const arrivals = new IntersectionObserver((entries) => {
  for (const { isIntersecting, target } of entries) {
    if (!isIntersecting) continue;
    arrivals.unobserve(target);
    reveal(target, "rise");
  }
}, { threshold: .35 });
all(".bp-mount").forEach((root) => arrivals.observe(root.closest(".bp-slot")));

// The hero panel drops open like a menu from the menu bar; the stories rise into place.
// Either way the rows then settle in from the top, the way the app fills its list.
// The slot moves and the material, the panel's ::before, condenses in: its blur and tint grow from
// nothing as it unrolls. Opacity on the material or on any ancestor of a blur (a clip on an
// ancestor too) drops the blur in Safari and Chrome, so the glass would show as a flat tint and
// snap in on the last frame. The content arrives row by row, and the few loose pieces outside the
// list fade on their own.
function reveal(slot, style) {
  slot.classList.add("revealed");
  if (matchMedia("(prefers-reduced-motion: reduce)").matches || !slot.animate) return;
  const panel = slot.querySelector(".bp");
  const ease = "cubic-bezier(.16,1,.3,1)";
  const drop = style === "drop";
  const lead = drop ? 120 : 0;
  const timing = { duration: drop ? 900 : 1000, delay: lead, easing: ease, fill: "backwards" };
  slot.animate(drop
    ? [{ translate: "0 -10px", scale: ".985" }, { translate: "0 0", scale: "1" }]
    : [{ translate: "0 28px", scale: ".955" }, { translate: "0 0", scale: "1" }], timing);
  const clear = { backdropFilter: "blur(0px) saturate(1)", webkitBackdropFilter: "blur(0px) saturate(1)", backgroundColor: "transparent", boxShadow: "inset 0 0 0 .5px transparent" };
  panel.animate(drop
    ? [{ ...clear, clipPath: "inset(0 0 88% 0 round 24px)" }, { clipPath: "inset(0 round 24px)" }]
    : [clear, {}], { ...timing, duration: drop ? 900 : 700, pseudoElement: "::before" });
  panel.animate([{ boxShadow: "none" }, {}], { ...timing, duration: 700 });
  const shown = panel.querySelector(".bp-cover:not([hidden])") || panel.querySelector(".bp-main");
  for (const loose of panel.children) {
    if (loose !== shown) loose.animate([{ opacity: 0 }, {}], { ...timing, duration: 500 });
  }
  rows(shown).forEach((row, i) => row.animate(
    [{ opacity: 0, translate: "0 8px", filter: "blur(3px)" }, { opacity: 1, translate: "0 0", filter: "blur(0)" }],
    { duration: 560, delay: lead + 200 + Math.min(i, 14) * 38, easing: ease, fill: "backwards" },
  ));
}

// The visible pieces of a page, top to bottom: headers and footers whole, long lists row by row.
function rows(shown) {
  const out = [];
  const walk = (el) => {
    for (const child of el.children) {
      if (!child.offsetHeight || child.offsetTop > 658) continue;
      if (child.offsetHeight > 96 && child.childElementCount && !child.matches("button")) walk(child);
      else out.push(child);
    }
  };
  walk(shown);
  return out;
}
