"use strict";

const select = (query) => document.querySelector(query);
const all = (query) => [...document.querySelectorAll(query)];
// The panel's material before it condenses in, and after it thins out.
const clear = { backdropFilter: "blur(0px) saturate(1)", webkitBackdropFilter: "blur(0px) saturate(1)", backgroundColor: "transparent", boxShadow: "inset 0 0 0 .5px transparent" };
const calm = matchMedia("(prefers-reduced-motion: reduce)");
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
  // The app's default readout: how many servers are up. Stopping one in the panel counts down here.
  select(".status-item .servers").textContent = panel.visibleJobs.filter((job) => job.lane === "Servers").length;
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

// The bollard in the page's menu bar opens and closes the panel under it, as in the app.
const statusItem = select(".status-item");
const heroSlot = panelRoot.closest(".bp-slot");
let closing = [];
function toggle(open) {
  statusItem.setAttribute("aria-expanded", open);
  heroSlot.inert = !open;
  select(".product figcaption > span").textContent = open ? "Live sample. Click anything." : "Click the bollard in the menu bar.";
  closing.forEach((animation) => animation.cancel());
  closing = [];
  if (open) {
    heroSlot.classList.remove("shut");
    reveal(heroSlot, "drop", 0);
    return;
  }
  panel.closeMenu();
  panel.win.unpin(true);
  // Like the opening, the material thins out by itself: fading the slot would drop its blur at once.
  const timing = { duration: calm.matches ? 0 : 150, easing: "ease-out", fill: "forwards" };
  closing = [
    panelRoot.animate([{}, { boxShadow: "none" }], timing),
    panelRoot.animate([{}, clear], { ...timing, pseudoElement: "::before" }),
    ...[...panelRoot.children].map((child) => child.animate([{}, { opacity: 0 }], timing)),
  ];
  closing[0].onfinish = () => heroSlot.classList.add("shut");
}
function pressStatusItem() {
  const open = statusItem.getAttribute("aria-expanded") === "true";
  // From further down the page, the icon brings you back to the panel instead of closing it unseen.
  const seen = panel.win.pinned || heroSlot.getBoundingClientRect().bottom > innerHeight * .3;
  if (!seen) select("#demo").scrollIntoView();
  if (seen || !open) toggle(!open);
}
statusItem.addEventListener("click", pressStatusItem);
addEventListener("keydown", (event) => {
  if (event.code !== "KeyB" || !event.ctrlKey || !event.altKey || event.shiftKey || event.metaKey) return;
  event.preventDefault();
  pressStatusItem();
});

const [day, time] = all(".clock > *");
function tick() {
  const now = new Date();
  day.textContent = now.toLocaleDateString("en-US", { weekday: "short", month: "short", day: "numeric" }).replace(",", "");
  time.textContent = now.toLocaleTimeString("en-US", { hour: "numeric", minute: "2-digit" });
  setTimeout(tick, 60000 - now % 60000);
}
tick();

// The menu bar is clear over the harbor's sky and frosts once the page moves beneath it.
new IntersectionObserver(([{ isIntersecting }]) => select(".menubar").classList.toggle("frosted", !isIntersecting))
  .observe(select(".sky"));

// A phone can't install a Mac app, so there the main button hands the page to the Mac over AirDrop or Messages.
all(".send").forEach((button) => button.addEventListener("click", async () => {
  const url = "https://getbollard.pages.dev/";
  try {
    if (navigator.share) await navigator.share({ title: "Bollard for Mac", url });
    else {
      await navigator.clipboard.writeText(url);
      notify("Link copied. Open it on your Mac.");
    }
  } catch (error) {
    if (error.name !== "AbortError") notify("Open getbollard.pages.dev on your Mac.");
  }
}));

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
function reveal(slot, style, wait = 120) {
  slot.classList.add("revealed");
  if (calm.matches || !slot.animate) return;
  const panel = slot.querySelector(".bp");
  const ease = "cubic-bezier(.16,1,.3,1)";
  const drop = style === "drop";
  const lead = drop ? wait : 0;
  const timing = { duration: drop ? 900 : 1000, delay: lead, easing: ease, fill: "backwards" };
  slot.animate(drop
    ? [{ translate: "0 -10px", scale: ".985" }, { translate: "0 0", scale: "1" }]
    : [{ translate: "0 28px", scale: ".955" }, { translate: "0 0", scale: "1" }], timing);
  panel.animate(drop
    ? [{ ...clear, clipPath: "inset(0 0 88% 0 round 24px)" }, { clipPath: "inset(0 round 24px)" }]
    : [clear, {}], { ...timing, duration: drop ? 900 : 700, pseudoElement: "::before" });
  // The shadow outlines the whole panel, so it waits for the material to reach the bottom.
  panel.animate([{ boxShadow: "none" }, {}], { ...timing, duration: 500, delay: lead + (drop ? 260 : 0) });
  const shown = panel.querySelector(".bp-cover:not([hidden])") || panel.querySelector(".bp-main");
  for (const loose of panel.children) {
    if (loose !== shown) loose.animate([{ opacity: 0 }, {}], { ...timing, duration: 500 });
  }
  rows(shown).forEach((row, i) => row.animate(
    [{ opacity: 0, translate: "0 8px", filter: "blur(3px)" }, { opacity: 1, translate: "0 0", filter: "blur(0)" }],
    { duration: 560, delay: lead + 200 + Math.min(i, 14) * 38, easing: ease, fill: "backwards" },
  ));
}

// The Terminal session types itself once, when it comes into view. The text is all in the page, so
// nothing below it moves: each line is only uncovered.
const terminal = select(".terminal-body");
if (!calm.matches) {
  const lines = [...terminal.children];
  terminal.classList.add("waiting");
  const typing = new IntersectionObserver(([{ isIntersecting }]) => {
    if (!isIntersecting) return;
    typing.disconnect();
    terminal.classList.remove("waiting");
    let at = 150;
    for (const line of lines) {
      const typed = line.matches(".run");
      const text = typed ? line.firstElementChild : line;
      const length = text.textContent.length;
      const frames = typed ? [{ clipPath: "inset(0 100% 0 0)" }, { clipPath: "inset(0)" }] : [{ opacity: 0 }, { opacity: 1 }];
      const duration = typed ? length * 32 : 120;
      if (typed) line.animate([{ opacity: 0 }, { opacity: 0 }], { duration: at });
      text.animate(frames, { duration, delay: at, easing: typed ? `steps(${length})` : "ease-out", fill: "backwards" });
      at += duration + (typed ? 220 : line.matches(".out") ? 420 : 160);
    }
  }, { threshold: .45 });
  typing.observe(terminal);
}

// The visible pieces of a page, top to bottom: headers and footers whole, long lists row by row.
function rows(shown) {
  const out = [];
  const walk = (el) => {
    for (const child of el.children) {
      // The floating dock's glass shows only in a wide panel, which sets its opacity itself.
      if (child.matches(".bp-glass")) continue;
      if (!child.offsetHeight || child.offsetTop > 658) continue;
      if (child.offsetHeight > 96 && child.childElementCount && !child.matches("button")) walk(child);
      else out.push(child);
    }
  };
  walk(shown);
  return out;
}
