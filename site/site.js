"use strict";

const select = (query) => document.querySelector(query);
const all = (query) => [...document.querySelectorAll(query)];
const tour = select("#tour");
const views = all(".chapters [data-view]");
const chapters = {
  activity: "Everything running, grouped the way you think about it. Click a port to open the site, a row for details, or the CPU graph for individual processes.",
  previews: "Every local site and anything an agent shared. Open one to see it live, try the phone width, then press Esc to come back.",
  sessions: "Open “Build the photo gallery” to see the Vite server, Playwright helper and subagent attached to that conversation.",
  projects: "Work grouped by checkout, even with several branches open. Preview a project or review its jobs together.",
  review: "A busy Python script deserves a look. A quiet helper left by an agent may qualify for cleanup. Try Auto Clean.",
  conversation: "One Codex conversation, one Vite server, one Playwright helper. A subagent is still optimizing thumbnails.",
  detail: "Live CPU and memory, the agent that started it, its folder, branch, command and ports. Preview it or stop just this job.",
  confirm: "Bollard lists exactly what will receive a stop request and checks again before stopping anything.",
  cpu: "The thumbnail script is using 63% of a CPU core. Switch to Processes for read-only readings, or close the graph to go back.",
  memory: "Workloads sorted by footprint. Switch to Processes to see resident memory per process.",
};
const deepLinks = ["activity", "previews", "sessions", "projects", "review", "conversation", "cpu", "memory"];
let trigger;
let previousURL;
let shareTimer;

const panelRoot = select("#live-panel");
const panel = new window.BollardPanel(panelRoot);
const viewer = new window.BollardViewer();

// The panel is drawn at its native 458 × 658 points and scaled to fit its slot.
const fit = new ResizeObserver((entries) => {
  for (const entry of entries) entry.target.style.setProperty("--s", entry.target.clientWidth / 458);
});
all(".bp-slot").forEach((slot) => fit.observe(slot));

panel.addEventListener("open", (event) => viewer.open(event.detail, panelRoot.closest(".bp-host")));
panel.addEventListener("appearance", () => syncTour());
panel.addEventListener("change", () => syncTour());

function currentView() {
  const view = panel.view;
  return deepLinks.includes(view) ? view : panel.state.page;
}
function urlForView() {
  const url = new URL(location.href);
  url.hash = "tour";
  url.searchParams.set("view", currentView());
  if (panel.state.light) url.searchParams.set("appearance", "light");
  else url.searchParams.delete("appearance");
  return url;
}
function replaceURL(url) {
  history.replaceState(history.state, "", url);
}
function syncTour() {
  const view = panel.view;
  panelRoot.dataset.view = view;
  const active = views.findIndex((tab) => tab.dataset.view === panel.state.page);
  views.forEach((tab, i) => {
    tab.tabIndex = i === active ? 0 : -1;
    tab.setAttribute("aria-selected", i === active);
  });
  select("#tour-view").setAttribute("aria-labelledby", views[active].id);
  select(".tour-copy").textContent = chapters[view] || chapters[panel.state.page];
  select(".appearance").setAttribute("aria-pressed", panel.state.light);
  if (tour.open) replaceURL(urlForView());
}
function tabOrientation() {
  const tabs = select(".chapters");
  tabs.setAttribute("aria-orientation", getComputedStyle(tabs).flexDirection === "column" && getComputedStyle(tabs).display === "flex" ? "vertical" : "horizontal");
}
function showView(name) {
  if (!deepLinks.includes(name)) name = "activity";
  if (name === "conversation") { panel.setPage("sessions"); panel.openThread("gallery") }
  else if (name === "cpu" || name === "memory") { panel.setPage("activity"); panel.act("metric", { metric: name }) }
  else panel.setPage(name);
}
function selectTab(index, focus) {
  const next = (index + views.length) % views.length;
  panel.setPage(views[next].dataset.view);
  if (focus) views[next].focus({ preventScroll: true });
}

// One panel moves between the hero and the larger tour, so its state carries over.
function moveInto(slot) {
  if (panelRoot.parentElement !== slot) slot.append(panelRoot);
}
function showTour(name) {
  if (!tour.open) {
    previousURL = new URL(location.href);
    if (previousURL.hash === "#tour") {
      previousURL.hash = "";
      previousURL.searchParams.delete("view");
      previousURL.searchParams.delete("appearance");
    }
    moveInto(select("#tour-slot"));
    tour.showModal();
    tabOrientation();
  }
  if (name) showView(name);
  syncTour();
  tour.scrollTop = 0;
  views.find((tab) => tab.getAttribute("aria-selected") === "true")?.focus({ preventScroll: true });
}
for (const link of all("[data-tour]")) {
  link.addEventListener("click", (event) => {
    if (event.metaKey || event.ctrlKey || event.shiftKey || event.altKey) return;
    event.preventDefault();
    trigger = link;
    showTour(link.dataset.tour);
  });
}
views.forEach((tab, index) => {
  tab.setAttribute("aria-posinset", index + 1);
  tab.setAttribute("aria-setsize", views.length);
  tab.addEventListener("click", () => selectTab(index, true));
});

tour.addEventListener("keydown", (event) => {
  if (event.altKey || event.ctrlKey || event.metaKey || event.shiftKey) return;
  if (event.target.closest("input, .bp-menu")) return;
  const active = views.findIndex((tab) => tab.dataset.view === panel.state.page);
  const keys = { ArrowDown: active + 1, ArrowUp: active - 1 };
  if (event.target.closest(".chapters")) Object.assign(keys, { ArrowRight: active + 1, ArrowLeft: active - 1, Home: 0, End: views.length - 1 });
  const n = /^[1-5]$/.test(event.key) ? Number(event.key) - 1 : keys[event.key];
  if (Number.isInteger(n)) {
    event.preventDefault();
    selectTab(n, !panelRoot.contains(event.target));
  }
});
// Escape steps back inside the panel first; only an idle panel lets the dialog close.
tour.addEventListener("cancel", (event) => {
  if (panel.escape()) event.preventDefault();
});

function swipe(element) {
  let start;
  element.addEventListener("touchstart", (event) => {
    start = event.touches.length === 1 && !event.target.closest(".bp-strip, input") ? event.touches[0] : null;
  }, { passive: true });
  element.addEventListener("touchend", (event) => {
    if (!start || panel.state.cover) return;
    const x = event.changedTouches[0].clientX - start.clientX;
    const y = event.changedTouches[0].clientY - start.clientY;
    if (Math.abs(x) > 48 && Math.abs(x) > Math.abs(y) * 1.6) selectTab(views.findIndex((tab) => tab.dataset.view === panel.state.page) - Math.sign(x), false);
    start = null;
  }, { passive: true });
}
swipe(panelRoot);

select(".appearance").addEventListener("click", () => {
  panel.set({ light: !panel.state.light });
  syncTour();
});
select(".share").addEventListener("click", async () => {
  const output = select(".tour-actions output");
  try {
    await navigator.clipboard.writeText(urlForView().href);
    output.textContent = "Link copied";
  } catch {
    output.textContent = "Copy the link in your address bar";
  }
  output.hidden = false;
  clearTimeout(shareTimer);
  shareTimer = setTimeout(() => { output.hidden = true }, 2400);
});
select(".dismiss").addEventListener("click", () => tour.close());
tour.addEventListener("click", (event) => {
  if (event.target !== tour) return;
  const rect = tour.getBoundingClientRect();
  if (event.clientX < rect.left || event.clientX > rect.right || event.clientY < rect.top || event.clientY > rect.bottom) tour.close();
});
tour.addEventListener("close", () => {
  moveInto(select("#hero-slot"));
  if (location.hash === "#tour") replaceURL(previousURL);
  trigger?.focus({ preventScroll: true });
});
function followLink() {
  if (location.hash === "#tour") {
    const params = new URLSearchParams(location.search);
    const light = params.get("appearance") === "light";
    if (light !== panel.state.light) panel.set({ light });
    showTour(params.get("view") || "activity");
  } else if (tour.open) {
    tour.close();
  }
}
syncTour();
followLink();
window.addEventListener("hashchange", followLink);
window.addEventListener("resize", () => { if (tour.open) tabOrientation() });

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
