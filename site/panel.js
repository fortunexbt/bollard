"use strict";
// A live replica of the Bollard menu panel with the sample workspace from Sources/Bollard/SiteDemo.swift.
// Sizes, fonts and behavior follow the SwiftUI views; nothing here can see the visitor's Mac.

(() => {
const esc = (value) => String(value).replace(/[&<>"']/g, (c) => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;" })[c]);
const sf = (name, size, cls = "") => `<i class="sf sf-${name.replaceAll(".", "-")} ${cls}" style="font-size:${size}px" aria-hidden="true"></i>`;
const reduced = matchMedia("(prefers-reduced-motion: reduce)");
// The order kept, cut into at most `cols` runs so that the tallest is as short as it can be.
function split(units, cols) {
  const n = units.length;
  const tall = (a, b) => units.slice(a, b).reduce((t, u) => t + u.h, 0);
  let best = null;
  // From the latest cuts back, so a tie keeps the pieces in the leading columns.
  for (let i = n; i >= 0; i--) {
    for (let j = n; j >= (cols === 3 ? i : n); j--) {
      const cut = cols === 3 ? [0, i, j, n] : [0, i, n];
      const most = Math.max(...cut.slice(1).map((end, at) => tall(cut[at], end)));
      if (!best || most < best.most - 0.5) best = { most, cut };
    }
  }
  return best.cut.slice(1).map((end, at) => units.slice(best.cut[at], end));
}
// SwiftUI's spring(duration:bounce:) as a CSS linear() easing, sampled until it settles, so the
// panel's transitions keep the app's own curves and overshoot. .snappy is bounce 0.15, .smooth 0.
const springs = new Map();
const linearEasing = CSS.supports("transition-timing-function", "linear(0, 1)");
function spring(duration, bounce = 0) {
  const key = duration + "/" + bounce;
  if (springs.has(key)) return springs.get(key);
  const w = 2 * Math.PI / duration;
  const z = bounce >= 0 ? 1 - bounce : 1 / (1 + bounce);
  const wd = w * Math.sqrt(Math.max(0, 1 - z * z));
  const x = (t) => z < 1
    ? 1 - Math.exp(-z * w * t) * (Math.cos(wd * t) + z * w / wd * Math.sin(wd * t))
    : 1 - Math.exp(-w * t) * (1 + w * t);
  const step = duration / 200;
  let settle = duration;
  for (let t = 0; t < duration * 4; t += step) if (Math.abs(1 - x(t)) > 0.002) settle = t + step;
  const points = Array.from({ length: 61 }, (_, i) => i === 60 ? 1 : +x(settle * i / 60).toFixed(4));
  const curve = { easing: linearEasing ? `linear(${points.join(", ")})` : "cubic-bezier(.2,.9,.3,1)", duration: Math.round(settle * 1000),
    // How long, in milliseconds, until it first covers `share` of the way.
    reach: (share) => { let t = 0; while (x(t) < share && t < settle) t += step; return Math.round(t * 1000) } };
  springs.set(key, curve);
  return curve;
}
const snappy = (duration, extra = 0) => spring(duration, 0.15 + extra);
// Transitions in panel.css read these, each with a plain curve to fall back on.
if (linearEasing) for (const [name, curve] of Object.entries({ snappy: snappy(0.24), dock: spring(0.55, 0.32), drop: spring(0.4, 0.35), squish: spring(0.4, 0.45), side: snappy(0.3, 0.04), zoom: snappy(0.3) })) {
  document.documentElement.style.setProperty(`--bp-${name}`, curve.easing);
  document.documentElement.style.setProperty(`--bp-${name}-t`, curve.duration + "ms");
}
const mb = (n) => n >= 1000 ? (n / 1000).toFixed(1) + " GB" : n + " MB";

// MARK: Sample workspace

const cpuSeries = [14, 17, 15, 21, 33, 25, 27, 38, 64, 51, 42, 59, 40, 23, 18, 19, 16, 29, 34, 26, 19, 22, 38, 46, 70, 56, 38, 44, 37, 22, 18, 17, 27, 31, 24];
const traffic = [3, 5, 3, 4, 17, 8, 4, 3, 4, 15, 22, 16, 5, 9, 3, 2, 4, 13, 7, 5, 20, 33, 28, 12, 8, 11, 6, 4, 5, 13, 19, 9, 4, 7, 10];
const memSeries = [10.1, 10.2, 10.3, 10.6, 10.8, 11.6, 11.9, 12, 12.2, 12.9, 13.1, 13.4, 13.4, 13.5, 13.5, 13.6, 12.5, 12.4, 12.4, 12.6, 12.8, 13.2, 13.9, 14.5, 14.9, 15.1, 15, 14.9, 14.1, 13.9, 13.8, 13.9, 13.7, 13.5, 13.4];

const sites = {
  atlas: { name: "Atlas Studio", host: "localhost:5173", path: "/demo/atlas/" },
  orbit: { name: "Orbit", host: "localhost:3000", path: "/demo/orbit/" },
  notebook: { name: "Notebook", host: "localhost:6006", path: "/demo/notebook/" },
  relay: { name: "Relay", host: "localhost:8080", path: "/demo/relay/" },
};

const jobs = [
  { id: "atlas", tile: "vite", name: "Atlas Studio", job: "Vite dev", kind: "Vite", lane: "Servers", origin: "Codex", branch: "gallery", port: 5173, site: "atlas", memory: 486, cpu: 8.3, up: "19m", pid: 921101, project: "Atlas Studio", thread: "gallery", command: "node ./node_modules/.bin/vite --port 5173", threads: "1 runnable of 6 OS threads", restart: true },
  { id: "orbit", tile: "next", name: "Orbit", job: "Next.js dev", kind: "Next.js", lane: "Servers", origin: "Codex", port: 3000, site: "orbit", memory: 378, cpu: 4.1, up: "42m", pid: 921102, project: "Orbit", thread: "checkout", command: "node ./node_modules/.bin/next dev", threads: "1 runnable of 6 OS threads", restart: true },
  { id: "notebook", tile: "storybook", name: "Notebook", job: "Storybook dev", kind: "Storybook", lane: "Servers", origin: "Claude Code", port: 6006, site: "notebook", memory: 286, cpu: 1.9, up: "27m", pid: 921103, project: "Notebook", command: "node ./node_modules/.bin/storybook dev", threads: "1 runnable of 6 OS threads", restart: true },
  { id: "database", tile: "postgres", name: "Orbit database", job: "PostgreSQL", kind: "PostgreSQL", lane: "Servers", origin: "Terminal", port: 5432, memory: 168, cpu: 0.3, up: "3h 5m", pid: 921104, project: "Orbit", command: "postgres", threads: "0 runnable of 6 OS threads" },
  { id: "relay", tile: "node", name: "Relay", job: "events.mjs", kind: "Node.js", lane: "Servers", origin: "Terminal", port: 8080, site: "relay", possible: true, memory: 72, cpu: 0.1, up: "56m", pid: 921105, project: "Relay", command: "node events.mjs", threads: "0 runnable of 6 OS threads", restart: true },
  { id: "sync", tile: "python", name: "sync_notes.py", job: "sync_notes.py", kind: "Python", lane: "Background", origin: "Terminal", memory: 126, cpu: 0.2, up: "2h 2m", pid: 921202, project: "Notebook", command: "python3 sync_notes.py", threads: "0 runnable of 6 OS threads", sub: "Notebook · Terminal", review: "Notebook · Detached for over an hour" },
  { id: "sketchpad", tile: "mcp", name: "Sketchpad", job: "playwright-mcp", kind: "MCP server", lane: "Background", origin: "Codex", orphan: true, memory: 114, cpu: 0, up: "52m", pid: 921203, project: "Sketchpad", command: "playwright-mcp", threads: "0 runnable of 6 OS threads", review: "Codex exited · quiet helper", clean: true },
  { id: "codex", tile: "codex", name: "Codex app server", job: "codex app-server", kind: "Codex", lane: "Agents", origin: "Codex", memory: 516, cpu: 5.2, up: "1h 55m", pid: 921001, project: "Codex", sub: "Shared host · 3 tools", locked: "Shared Codex service", command: "codex app-server", threads: "1 runnable of 6 OS threads", helpers: [["playwright-mcp", 138], ["node_repl", 84], ["bollard --mcp", 32]] },
  { id: "claude", tile: "claude", name: "Organize the component library", job: "claude", kind: "Claude Code", lane: "Agents", origin: "Terminal", memory: 431, cpu: 6.8, up: "1h 2m", pid: 921010, project: "Notebook", sub: "Claude Code · Notebook · 2 tools · Working", command: "claude", threads: "1 runnable of 6 OS threads", helpers: [["chrome-devtools-mcp", 91], ["bollard --mcp", 28]] },
  { id: "thumbs", tile: "python", name: "Atlas Studio", info: "thumbnails.py", job: "thumbnails.py", kind: "Python", lane: "Agent commands", origin: "Codex", branch: "gallery", memory: 348, cpu: 63.2, up: "7m", pid: 921201, project: "Atlas Studio", thread: "gallery", warn: "≥50% CPU for 4m", command: "python3 thumbnails.py", threads: "1 runnable of 16 OS threads", reviewLock: true },
  { id: "canvas", tile: "app", name: "Canvas", job: "Canvas", kind: "Application", lane: "Apps", origin: "Finder", memory: 842, cpu: 6.7, up: "1h 32m", pid: 921301, sub: "Application", locked: "Open application", command: "Canvas", threads: "1 runnable of 6 OS threads" },
  { id: "audio", tile: "system", name: "Core Audio", job: "coreaudiod", kind: "System", lane: "System & tools", origin: "macOS", memory: 44, cpu: 1.2, up: "4h 30m", pid: 921302, sub: "System & tools", locked: "System service", command: "coreaudiod", threads: "1 runnable of 6 OS threads" },
];
const byId = Object.fromEntries(jobs.map((j) => [j.id, j]));

const threads = [
  { id: "gallery", name: "Build the photo gallery", project: "Atlas Studio", summary: "2 running", running: true, site: "atlas", port: 5173, jobs: ["atlas"], helpers: [["Playwright", 138]], subagents: [["Build the photo gallery", "", "In progress", true], ["Optimize thumbnails", "Worker", "In progress"]], updated: "1 minute ago", host: 921001 },
  { id: "checkout", name: "Simplify the checkout flow", project: "Orbit", summary: "In progress", running: true, site: "orbit", port: 3000, jobs: ["orbit"], helpers: [["bollard --mcp", 32]], subagents: [["Simplify the checkout flow", "", "In progress", true]], updated: "6 minutes ago", host: 921001 },
  { id: "keyboard", name: "Check keyboard navigation", project: "Atlas Studio", summary: "Completed", settled: true, updated: "17 min. ago", jobs: [], helpers: [], subagents: [["Check keyboard navigation", "", "Completed", true]] },
  { id: "schema", name: "Update the event schema", project: "Relay", summary: "Completed", settled: true, updated: "32 min. ago", jobs: [], helpers: [], subagents: [["Update the event schema", "", "Completed", true]] },
];

const processes = [
  ["python3", 921201, 63.2, 348, "thumbs"], ["node", 921101, 8.3, 486, "atlas"], ["Canvas", 921301, 6.7, 842, "canvas"],
  ["claude", 921010, 5.2, 312, "claude"], ["node", 921102, 4.1, 378, "orbit"], ["codex", 921001, 3.2, 262, "codex"],
  ["node", 921103, 1.9, 286, "notebook"], ["playwright-mcp", 921002, 1.8, 138, "codex"], ["chrome-devtools-mcp", 921012, 1.5, 91, "claude"],
  ["coreaudiod", 921302, 1.2, 44, "audio", true], ["postgres", 921104, 0.3, 168, "database"], ["python3", 921202, 0.2, 126, "sync"],
  ["node_repl", 921003, 0.1, 84, "codex"], ["bollard", 921004, 0.1, 32, "codex"], ["bollard", 921011, 0.1, 28, "claude"],
  ["node", 921105, 0.1, 72, "relay"], ["playwright-mcp", 921203, 0, 114, "sketchpad"],
];

const shared = [
  { id: "shared-gallery", name: "Gallery · Mobile layout", address: "localhost:5173/gallery", note: "4 minutes ago", site: "atlas", route: "/gallery", width: "phone" },
  { id: "agent-shot", agent: true, name: "Orbit", address: "checkout-phone.webp", note: "Sent to you 9 minutes ago", image: "/assets/shots/checkout-phone.webp", owner: "orbit" },
];
const live = [
  { id: "live-atlas", owner: "atlas", seen: "Safari", note: "Vite dev · Build the photo gallery", codex: true },
  { id: "live-notebook", owner: "notebook", seen: "Chrome", note: "Storybook dev · Claude Code" },
  { id: "live-orbit", owner: "orbit", seen: "WebKit", agent: "Codex", route: "/checkout", note: "Next.js dev · Simplify the checkout flow", codex: true },
];
const captures = [
  { project: "Atlas Studio", age: "2m ago", files: ["/assets/shots/atlas-gallery.webp", "/assets/shots/atlas-home.webp"] },
  { project: "Orbit", age: "5m ago", files: ["/assets/shots/checkout-desktop.webp", "/assets/shots/checkout-phone.webp"] },
  { project: "Notebook", age: "12m ago", files: ["/assets/shots/notebook-editor.webp"] },
];

const pages = [
  ["activity", "Activity", "waveform.path.ecg", "Search by name, port, PID or branch"],
  ["previews", "Previews", "macwindow", "Search previews or paste a local URL"],
  ["sessions", "Sessions", "bubble.left.and.bubble.right", "Search conversations, tools or PID"],
  ["projects", "Projects", "folder", "Search projects, branches and jobs"],
  ["review", "Review", "checklist", "Search jobs and helpers"],
];
const defaultOrder = pages.map((p) => p[0]);
// The sections you can drag into your own order on each page (Store.sectionIDs).
const sectionIds = {
  activity: ["Servers", "Background", "Agents", "Agent commands", "Apps", "System & tools"],
  sessions: ["Agent sessions", "Shared hosts", "Commands"],
  review: ["ready", "look", "other"],
};

// MARK: Panel

class Panel extends EventTarget {
  constructor(root) {
    super();
    this.root = root;
    this.state = {
      page: "activity", metric: null, byProcess: false, search: "", filter: null, sort: "Memory",
      collapsed: new Set(["Agent commands", "Apps", "System & tools", "settled"]),
      stopped: new Set(), pinned: new Set(), marked: new Set(), armed: null, selected: null,
      cover: null, light: false, includeOther: false, tick: 0, captures: true, stats: true,
      // The tab and section order you drag into, as in Store.pageOrder and sectionOrder.
      order: pages.map((p) => p[0]), sections: {},
      // Settings that act on the Mac. The demo keeps their checkmarks and says what they would do.
      prefs: { conversations: true, notify: true, hotkey: true, login: true, update: true, readouts: new Set(["Servers"]) },
    };
    this.samples = { cpu: cpuSeries.slice(), memory: memSeries.slice(), traffic: traffic.slice() };
    // Pages are redrawn on every switch. Thumbnails decoded once up front paint in the same frame
    // as the list instead of flashing in a frame later.
    warmThumbnails();
    root.classList.add("bp");
    root.innerHTML = `
      <div class="bp-main">
        <button type="button" class="bp-pin" data-action="pin-window" hidden><span class="sym">${sf("pip.enter", 13)}${sf("pip.exit", 13)}</span></button>
        <div class="bp-vitals"></div>
        <div class="bp-searchrow">
          <label class="bp-search">${sf("magnifyingglass", 13, "dim")}
            <input type="search" autocomplete="off" spellcheck="false" aria-label="Search">
            <button type="button" class="bp-clear" data-action="clear" aria-label="Clear search" hidden>${sf("xmark.circle.fill", 13, "dim")}</button>
            <button type="button" class="bp-filterbtn" data-action="filter-menu" aria-label="Filter and sort" title="Filter and sort">${sf("line.3.horizontal.decrease", 15)}</button>
          </label>
          <button type="button" class="bp-more" data-action="settings-menu" aria-label="Bollard settings and actions" title="Bollard settings and actions">${sf("ellipsis", 15)}</button>
        </div>
        <div class="bp-scope"></div>
        <div class="bp-scroll" tabindex="-1"><div class="bp-content"></div></div>
        <div class="bp-foot"></div>
        <div class="bp-room" aria-hidden="true"></div>
        <span class="bp-glass" aria-hidden="true"></span>
        <nav class="bp-pagebar" aria-label="Bollard pages">
          <span class="bp-well" aria-hidden="true"></span>
          <span class="bp-capsule" aria-hidden="true"></span>
          ${pages.map(([id, title, symbol], i) => `<button type="button" class="bp-tab" data-page="${id}" title="${title} · ⌘${i + 1}" aria-label="${title}">
            <span class="sym">${sf(symbol, 15)}${sf(symbol === "macwindow" ? "macwindow" : symbol + (symbol.startsWith("waveform") || symbol === "checklist" ? "" : ".fill"), 15, "on")}</span><span class="lbl">${title}</span></button>`).join("")}
        </nav>
      </div>
      <div class="bp-cover" hidden></div>
      <div class="bp-notice" role="status" aria-live="polite"></div>
      <div class="bp-menu" role="menu" hidden></div>`;
    this.$ = (q) => root.querySelector(q);
    this.input = this.$(".bp-search input");
    this.scroll = this.$(".bp-scroll");
    this.content = this.$(".bp-content");
    this.tabs = [...root.querySelectorAll(".bp-tab")];
    this.bind();
    this.arrange();
    this.placeTabs();
    this.render();
    this.startTicking();
  }

  // MARK: State

  set(patch) {
    Object.assign(this.state, patch);
    this.render();
  }
  get visibleJobs() { return jobs.filter((j) => !this.state.stopped.has(j.id)) }
  matches(j) {
    const q = this.state.search.trim().toLowerCase();
    if (this.state.filter && j.origin !== this.state.filter) return false;
    if (!q) return true;
    const port = q.replace(/^:/, "");
    if (/^\d+$/.test(port) && (String(j.port || "") === port || String(j.pid).startsWith(port))) return true;
    return [j.name, j.job, j.kind, j.origin, j.branch, j.project, j.sub, j.info].some((v) => v && v.toLowerCase().includes(q));
  }
  sorted(list) {
    const key = this.state.metric === "cpu" || this.state.sort === "CPU" ? "cpu" : this.state.sort === "Name" ? "name" : "memory";
    return list.slice().sort((a, b) => key === "name" ? a.name.localeCompare(b.name) : b[key] - a[key]);
  }
  reviewCount() { return this.visibleJobs.filter((j) => j.review || j.warn).length }

  setPage(page, { reset = true } = {}) {
    const s = this.state;
    if (s.page === page) {
      if (reset) this.set({ search: "", filter: null, metric: null, selected: null, cover: null });
      this.scroll.scrollTop = 0;
      return;
    }
    s.page = page;
    s.metric = null; s.filter = null; s.search = ""; s.selected = null; s.armed = null; s.cover = null; s.marked.clear();
    this.closeMenu();
    this.render();
    this.scroll.scrollTop = 0;
    this.emit();
  }
  emit() { this.dispatchEvent(new CustomEvent("change", { detail: this.view })) }
  get view() {
    const c = this.state.cover;
    if (c?.type === "thread") return "conversation";
    if (c?.type === "job") return "detail";
    if (c?.type === "confirm") return "confirm";
    if (this.state.metric === "cpu" || this.state.metric === "memory") return this.state.metric;
    return this.state.page;
  }

  // MARK: Events

  bind() {
    const root = this.root;
    // Covers take focus only once someone is using this panel, so a page that opens one on load
    // doesn't pull focus (and a focus ring) into it.
    root.addEventListener("pointerdown", () => { this.engaged = true }, { capture: true });
    root.addEventListener("keydown", () => { this.engaged = true }, { capture: true });
    root.addEventListener("pointerdown", (e) => {
      const tab = e.target.closest(".bp-tab");
      // A mouse switches on press, like the app. A finger switches on release, so a scroll that
      // starts on the page bar doesn't change pages.
      // The click that follows can't tell: WebKit reports a tap's click as a mouse click.
      this.pressedTab = !!tab && e.button === 0 && e.pointerType === "mouse";
      if (this.pressedTab) { e.preventDefault(); this.setPage(tab.dataset.page) }
    });
    root.addEventListener("click", (e) => {
      if (e.target.closest(".bp-tab")) {
        if (!this.pressedTab) this.setPage(e.target.closest(".bp-tab").dataset.page);
        this.pressedTab = false;
        return;
      }
      const el = e.target.closest("[data-action]");
      if (!el || !root.contains(el)) {
        if (!e.target.closest(".bp-menu")) this.closeMenu();
        return;
      }
      e.preventDefault();
      this.act(el.dataset.action, el.dataset, el, e);
    });
    root.addEventListener("contextmenu", (e) => {
      const row = e.target.closest("[data-job]");
      if (!row) return;
      e.preventDefault();
      this.jobMenu(byId[row.dataset.job], { x: e.clientX, y: e.clientY });
    });
    root.addEventListener("change", (e) => {
      if (e.target.matches("[data-mark]")) {
        const id = e.target.dataset.mark;
        if (e.target.checked) this.state.marked.add(id); else this.state.marked.delete(id);
        this.renderFoot();
      } else if (e.target.matches("[data-include]")) {
        this.state.includeOther = e.target.checked;
        this.state.marked.clear();
        this.render();
      }
    });
    this.input.addEventListener("input", () => {
      this.state.search = this.input.value;
      this.state.selected = null;
      this.render();
    });
    this.input.addEventListener("keydown", (e) => this.searchKeys(e));
    root.addEventListener("keydown", (e) => this.keys(e));
    this.$(".bp-pagebar").addEventListener("pointerover", (e) => {
      for (const t of this.tabs) t.classList.toggle("hover", t === e.target.closest(".bp-tab"));
    });
    this.$(".bp-pagebar").addEventListener("pointerleave", () => this.tabs.forEach((t) => t.classList.remove("hover")));
    // Native panels show tooltips; touch has none, so long titles stay in title attributes only.
    new ResizeObserver(() => { traceSizes = new WeakMap(); this.drawTraces() }).observe(this.$(".bp-vitals"));
  }

  // MARK: Arranging, the dock and the split view

  // Drag a tab sideways to reorder the page bar, or a section by its header, like PageBar and
  // WorkList in Panel.swift. A right-click offers the same moves.
  arrange() {
    const bar = this.$(".bp-pagebar");
    bar.addEventListener("pointerdown", (e) => {
      const tab = e.target.closest(".bp-tab");
      if (!tab || e.button !== 0) return;
      this.nod(tab);
      if (e.pointerType !== "mouse") return;
      this.tabDrag = { tab, x: e.clientX, id: e.pointerId, lifted: false, offset: 0 };
      tab.setPointerCapture(e.pointerId);
    });
    bar.addEventListener("pointermove", (e) => this.dragTab(e));
    for (const type of ["pointerup", "pointercancel", "lostpointercapture"]) bar.addEventListener(type, (e) => this.dropTab(e));
    bar.addEventListener("contextmenu", (e) => {
      const tab = e.target.closest(".bp-tab");
      if (!tab) return;
      e.preventDefault();
      const id = tab.dataset.page;
      const order = this.state.order;
      const i = order.indexOf(id);
      this.openMenu([
        { title: "Move Left", disabled: i === 0, run: () => this.moveTab(id, i - 1) },
        { title: "Move Right", disabled: i === order.length - 1, run: () => this.moveTab(id, i + 1) },
        "-",
        { title: "Reset Tab Order", disabled: order.join() === defaultOrder.join(), run: () => this.setOrder(defaultOrder) },
      ], { x: e.clientX, y: e.clientY });
    });

    this.content.addEventListener("pointerdown", (e) => {
      const head = e.target.closest(".bp-ghead[data-arrange]");
      if (!head || e.button !== 0 || e.pointerType !== "mouse" || !e.target.closest(".bp-gbtn")) return;
      this.sectionDrag = { id: head.dataset.arrange, title: head.querySelector(".t").textContent, x: e.clientX, y: e.clientY, started: false };
      const move = (m) => this.dragSection(m);
      const up = () => {
        removeEventListener("pointermove", move);
        removeEventListener("pointerup", up);
        removeEventListener("pointercancel", up);
        this.dropSection();
      };
      addEventListener("pointermove", move);
      addEventListener("pointerup", up);
      addEventListener("pointercancel", up);
    });
    // The click that ends a drag doesn't also fold the section or reselect a tab.
    this.root.addEventListener("click", (e) => {
      if (!this.swallowClick) return;
      this.swallowClick = false;
      e.preventDefault();
      e.stopPropagation();
    }, true);
    this.content.addEventListener("contextmenu", (e) => {
      const head = e.target.closest(".bp-ghead[data-arrange]");
      if (!head) return;
      e.preventDefault();
      const id = head.dataset.arrange;
      const order = this.sectionOrder();
      const i = order.indexOf(id);
      this.openMenu([
        { title: "Move Up", disabled: i === 0, run: () => this.moveSection(id, order[i - 1]) },
        { title: "Move Down", disabled: i === order.length - 1, run: () => this.moveSection(id, order[i + 1]) },
        { title: "Move to Top", disabled: i === 0, run: () => this.moveSection(id, order[0]) },
        { title: "Move to Bottom", disabled: i === order.length - 1, run: () => this.moveSection(id, order.at(-1)) },
        "-",
        { title: "Reset Section Order", disabled: !this.state.sections[this.state.page], run: () => this.flipSections(() => { delete this.state.sections[this.state.page] }) },
      ], { x: e.clientX, y: e.clientY });
    });
    // The layout follows the panel's own width in points, whatever it is scaled to on the page.
    // The list's own width too: it eases when an inspector opens beside it or closes.
    const sized = new ResizeObserver(() => this.layout());
    sized.observe(this.root);
    sized.observe(this.scroll);
  }

  // Screen pixels per panel point.
  scale() { return this.root.getBoundingClientRect().width / this.root.offsetWidth || 1 }
  tab(id) { return this.tabs.find((t) => t.dataset.page === id) }

  // A press gives the icon a short downward nod (.bounce.down in the app).
  nod(tab) {
    if (reduced.matches) return;
    tab.querySelector(".sym").animate([
      { transform: "none" }, { transform: "translateY(1.5px) scale(.88, .86)", offset: .32 },
      { transform: "translateY(-.5px) scale(1.04)", offset: .68 }, { transform: "none" }],
    { duration: 300, easing: "cubic-bezier(.3,.7,.4,1)" });
  }
  // Landing in the dock, an upward hop (.bounce.up), a beat after the tab before it.
  hop(tab, delay) {
    const sym = tab.querySelector(".sym");
    // A quick flip back lets the hop already under way finish rather than starting another.
    if (sym.getAnimations().some((a) => a.id === "hop")) return;
    sym.animate([
      { transform: "none" }, { transform: "translateY(-5px) scale(1.1)", offset: .38 },
      { transform: "translateY(1px) scale(.97)", offset: .72 }, { transform: "none" }],
    { duration: 520, delay, easing: "cubic-bezier(.3,.7,.4,1)", id: "hop" });
  }

  dragTab(e) {
    const d = this.tabDrag;
    if (!d || e.pointerId !== d.id) return;
    const k = this.scale();
    if (!d.lifted) {
      if (Math.abs(e.clientX - d.x) <= 8 * k) return;
      d.lifted = true;
      this.closeMenu();
      d.tab.classList.add("lifted");
      this.$(".bp-pagebar").classList.add("lifting");
    }
    const box = this.$(".bp-pagebar").getBoundingClientRect();
    const x = (e.clientX - box.left) / k;
    const order = this.state.order;
    const first = this.tab(order[0]);
    const last = this.tab(order.at(-1));
    const slot = (last.offsetLeft + last.offsetWidth - first.offsetLeft) / order.length;
    const id = d.tab.dataset.page;
    const target = Math.max(0, Math.min(order.length - 1, Math.floor((x - first.offsetLeft) / slot)));
    if (target !== order.indexOf(id)) this.moveTab(id, target);
    // Measured after any move, in the same frame, so the tab stays under the pointer while only
    // its neighbours slide (the whiplash fix in PageBar).
    d.offset = x - (d.tab.offsetLeft + d.tab.offsetWidth / 2);
    d.tab.style.translate = `${d.offset}px 0`;
    this.moveCapsule();
  }
  dropTab(e) {
    const d = this.tabDrag;
    if (!d || e.pointerId !== d.id) return;
    this.tabDrag = null;
    if (!d.lifted) return;
    // The click that follows a release, when there is one, arrives in the same task.
    this.swallowClick = e.type === "pointerup";
    setTimeout(() => { this.swallowClick = false }, 0);
    const tab = d.tab;
    const bar = this.$(".bp-pagebar");
    bar.classList.remove("lifting");
    tab.classList.remove("lifted");
    tab.style.translate = "";
    this.placeTabs(true);
    if (!reduced.matches) {
      const { easing, duration } = spring(0.4, 0.35);
      tab.animate([{ translate: `${d.offset}px 0`, scale: 1.08 }, { translate: "0 0", scale: 1 }], { duration, easing });
      bar.classList.add("dropping");
      clearTimeout(this.dropTimer);
      this.dropTimer = setTimeout(() => bar.classList.remove("dropping"), duration);
    }
    this.moveCapsule();
  }
  moveTab(id, index) {
    const order = this.state.order.filter((p) => p !== id);
    order.splice(Math.max(0, Math.min(order.length, index)), 0, id);
    this.setOrder(order);
  }
  // Neighbours slide from where they are drawn now, so a move that interrupts another carries on.
  setOrder(order) {
    if (order.join() === this.state.order.join()) return;
    const lifted = this.tabDrag?.lifted ? this.tabDrag.tab : null;
    const before = new Map(this.tabs.map((t) => [t, t.getBoundingClientRect().left]));
    this.state.order = order.slice();
    this.placeTabs(!lifted);
    this.moveCapsule();
    if (reduced.matches) return;
    const k = this.scale();
    const { easing, duration } = snappy(0.24);
    for (const t of this.tabs) {
      if (t === lifted) continue;
      t.getAnimations().filter((a) => a.id === "slide").forEach((a) => a.cancel());
      const dx = (before.get(t) - t.getBoundingClientRect().left) / k;
      if (Math.abs(dx) > 0.5) t.animate([{ transform: `translateX(${dx}px)` }, { transform: "none" }], { duration, easing, id: "slide" });
    }
  }
  // Flex order places the tabs while one is held, since moving a node would drop its pointer
  // capture. The document order catches up on release, for Tab and screen readers.
  placeTabs(document = false) {
    const bar = this.$(".bp-pagebar");
    this.state.order.forEach((id, i) => {
      const tab = this.tab(id);
      tab.style.order = i + 1;
      const title = pages.find((p) => p[0] === id)[1];
      tab.title = `${title} · ⌘${i + 1}`;
      if (document) bar.append(tab);
    });
  }

  arrangeable(id) {
    const s = this.state;
    return !s.metric && !s.search.trim() && (sectionIds[s.page] || []).includes(id);
  }
  // Arrangement.apply: the saved order, with sections it doesn't know just after their neighbour.
  sectionOrder(ids = sectionIds[this.state.page] || []) {
    const saved = this.state.sections[this.state.page];
    if (!saved) return ids;
    const rank = new Map(saved.map((id, i) => [id, i]));
    let previous = -1;
    const keys = ids.map((id, i) => rank.has(id) ? (previous = rank.get(id)) : previous + 0.5 + i / (ids.length * 4 + 4));
    return ids.map((id, i) => [keys[i], i, id]).sort((a, b) => a[0] - b[0] || a[1] - b[1]).map((x) => x[2]);
  }
  arranged(ids) {
    if (this.state.metric || !this.state.sections[this.state.page]) return ids;
    const order = this.sectionOrder();
    return ids.slice().sort((a, b) => (order.indexOf(a) + 1 || 1e3) - (order.indexOf(b) + 1 || 1e3));
  }
  moveSection(id, target) {
    if (!target || id === target) return;
    const order = this.sectionOrder().filter((x) => x !== id);
    const to = this.sectionOrder().indexOf(target);
    order.splice(to, 0, id);
    this.flipSections(() => { this.state.sections[this.state.page] = order });
  }
  // Redraws the list with the sections sliding from their old places into their new ones.
  flipSections(change) {
    const k = this.scale();
    const before = new Map([...this.content.querySelectorAll(".bp-group[data-section]")].map((g) => [g.dataset.section, g.getBoundingClientRect()]));
    change();
    this.render();
    if (reduced.matches) return;
    const { easing, duration } = snappy(0.28);
    for (const g of this.content.querySelectorAll(".bp-group[data-section]")) {
      const was = before.get(g.dataset.section);
      if (!was) continue;
      const now = g.getBoundingClientRect();
      const dx = (was.left - now.left) / k, dy = (was.top - now.top) / k;
      if (Math.abs(dx) > 0.5 || Math.abs(dy) > 0.5) g.animate([{ transform: `translate(${dx}px, ${dy}px)` }, { transform: "none" }], { duration, easing });
    }
  }
  dragSection(e) {
    const d = this.sectionDrag;
    if (!d) return;
    const k = this.scale();
    if (!d.started) {
      if (Math.hypot(e.clientX - d.x, e.clientY - d.y) < 4 * k) return;
      d.started = true;
      this.closeMenu();
      this.chip = Object.assign(document.createElement("div"), { className: "bp-dragchip" });
      this.chip.innerHTML = `${sf("line.3.horizontal", 12)}<span>${esc(d.title)}</span>`;
      this.root.append(this.chip);
      this.root.classList.add("arranging");
      this.render();
    }
    const box = this.root.getBoundingClientRect();
    this.chip.style.translate = `${(e.clientX - box.left) / k + 10}px ${(e.clientY - box.top) / k + 8}px`;
    const over = [...this.content.querySelectorAll(".bp-group[data-section]")].find((g) => {
      const r = g.getBoundingClientRect();
      return e.clientY >= r.top && e.clientY < r.bottom && e.clientX >= r.left && e.clientX < r.right;
    });
    const target = over?.dataset.section;
    if (target && target !== d.id && this.arrangeable(target) && !over.getAnimations().length) this.moveSection(d.id, target);
  }
  dropSection() {
    const d = this.sectionDrag;
    this.sectionDrag = null;
    if (!d?.started) return;
    this.swallowClick = true;
    setTimeout(() => { this.swallowClick = false }, 0);
    this.root.classList.remove("arranging");
    const chip = this.chip;
    this.chip = null;
    if (reduced.matches) chip.remove();
    else chip.animate([{ opacity: 1, scale: 1 }, { opacity: 0, scale: .9 }], { duration: 160, easing: "ease-out" }).onfinish = () => chip.remove();
    this.render();
  }

  // Past 620 points the page bar lifts into a floating glass dock; past 780 an open inspector sits
  // beside a 420-point list, like Mail, and the bar docks under that list again.
  layout() {
    const width = this.root.offsetWidth;
    const breadth = width >= 780 ? "split" : width >= 620 ? "dock" : "narrow";
    const c = this.state.cover;
    const side = breadth === "split" && !!c && c.type !== "confirm";
    const floating = !side && breadth !== "narrow";
    // As the panel widens toward the dock, the tabs gather toward the middle against an elastic
    // pull, felt only close to the release.
    const reach = Math.min(Math.max(width, 500), 620);
    const t = (reach - 500) / 120;
    const tension = breadth === "narrow" ? t * t : 0;
    const bar = this.$(".bp-pagebar");
    bar.style.setProperty("--tension", tension.toFixed(3));
    bar.style.setProperty("--gather", ((reach - 20 - 404) * 0.15 * tension).toFixed(1) + "px");
    this.root.dataset.breadth = breadth;
    const main = this.$(".bp-main");
    if (side !== this.side) {
      this.side = side;
      this.root.classList.toggle("side", side);
      if (c && c.type !== "confirm") {
        main.classList.toggle("pushed", !side);
        main.inert = !side;
      }
    }
    if (floating !== this.floating) {
      const first = this.floating === undefined;
      this.floating = floating;
      this.morph(floating, first);
    } else this.moveCapsule();
    this.flow();
  }
  // Every piece carries on from where it is drawn now, so flipping back and forth mid-flight never
  // jumps: the tabs and the capsule slide from their current places along the dock spring, the
  // glass closes around the gathering tabs (or opens with them as they spread) while it fades, the
  // strip under the list springs open or shut, and the divider fades with them.
  morph(floating, instant) {
    const bar = this.$(".bp-pagebar");
    const cap = this.$(".bp-capsule");
    const glass = this.$(".bp-glass");
    const k = this.scale();
    const before = new Map([cap, ...this.tabs].map((t) => [t, t.getBoundingClientRect()]));
    const scroll = this.scroll.getBoundingClientRect().bottom;
    for (const a of this.morphs || []) a.cancel();
    this.morphs = [];
    const still = instant || reduced.matches || !this.root.getClientRects().length;
    if (still) this.root.classList.add("still");
    this.root.classList.toggle("floating", floating);
    bar.classList.add("morphing");
    this.moveCapsule();
    if (still) {
      this.root.offsetWidth;
      this.root.classList.remove("still");
      bar.classList.remove("morphing");
      return;
    }
    const { easing, duration } = spring(0.55, 0.32);
    for (const t of this.tabs) {
      const a = before.get(t);
      const b = t.getBoundingClientRect();
      const dx = (a.left + a.width / 2 - b.left - b.width / 2) / k;
      const dy = (a.top + a.height / 2 - b.top - b.height / 2) / k;
      this.morphs.push(t.animate([{ transform: `translate(${dx}px, ${dy}px)` }, { transform: "none" }], { duration, easing }));
    }
    // The capsule is placed in the bar's coordinates, and the bar itself just moved: it slides by
    // the difference, while its own place keeps following the layout underneath.
    const box = bar.getBoundingClientRect();
    const tab = this.tab(this.state.page);
    const held = before.get(cap);
    const cx = (held.left - box.left) / k - tab.offsetLeft;
    const cy = (held.top - box.top) / k - tab.offsetTop;
    this.morphs.push(cap.animate([{ translate: `${cx}px ${cy}px` }, { translate: "0 0" }], { duration, easing }));
    const set = this.morphs;
    set[0].finished.then(() => { if (this.morphs === set) bar.classList.remove("morphing") }, () => {});
    this.wrap(glass);
    // A flip calls off the hops still waiting; only a lift sets them off.
    for (const t of this.tabs) for (const a of t.querySelector(".sym").getAnimations()) if (a.id === "hop" && a.effect.getComputedTiming().progress === null) a.cancel();
    if (floating) this.state.order.forEach((id, i) => this.hop(this.tab(id), 140 + 40 * i));
    this.veil(floating, scroll);
  }
  // While the tabs travel, the glass wraps them as drawn, frame by frame, so it gathers and spreads
  // with them and never parts from them, even as the panel's width keeps changing under a drag.
  wrap(glass) {
    if (this.wrapping) return;
    this.wrapping = true;
    const frame = () => {
      if (!glass.offsetParent || !this.morphs.some((a) => a.playState === "running")) {
        this.wrapping = false;
        for (const p of ["width", "height", "bottom", "translate"]) glass.style.removeProperty(p);
        return;
      }
      const k = this.scale();
      const m = glass.offsetParent.getBoundingClientRect();
      const r = this.tabs.map((t) => t.getBoundingClientRect());
      const l = Math.min(...r.map((b) => b.left)), w = Math.max(...r.map((b) => b.right)) - l;
      glass.style.width = `${w / k + 12}px`;
      glass.style.height = `${r[0].height / k + 12}px`;
      glass.style.bottom = `${(m.bottom - r[0].bottom) / k - 6}px`;
      glass.style.translate = `calc(-50% + ${(l + w / 2 - m.left - m.width / 2) / k}px) 0`;
      requestAnimationFrame(frame);
    };
    frame();
  }
  // MARK: Columns
  // Given the room, the list flows into columns of at least 360 points, up to three, rather than
  // stretching rows across the panel. Sections keep their order down one column and on into the
  // next, split where the columns come out most even; a ranking (CPU, memory, processes) runs down
  // each column in turn under its header. A count holds until the room is 16 points past its
  // threshold, so a hand resting on the edge doesn't flicker between layouts.
  columns() {
    if (this.side || !this.root.getClientRects().length) return 1;
    const cs = getComputedStyle(this.content);
    const room = this.content.clientWidth - parseFloat(cs.paddingLeft) - parseFloat(cs.paddingRight);
    const was = this.cols;
    let n = 1;
    for (let m = 2; m <= 3; m++) if (room >= m * 372 - 12 + (!was ? 0 : m > was ? 16 : -16)) n = m;
    return n;
  }
  pieces() { return [...this.content.children, ...this.content.querySelectorAll(":scope > .split > .bp-row")].filter((el) => !el.classList.contains("bp-ghost")) }
  // A piece's identity across redraws: its section or row, else its place among its kind.
  key(el, i) { return el.dataset.section || el.dataset.row || `${el.className.split(" ")[0]}:${i}` }
  // Where each piece is drawn this frame, mid-flight or not, with its column and how faded it is.
  drawn() {
    return new Map(this.pieces().map((el, i) => [this.key(el, i), { el, rect: el.getBoundingClientRect(), col: el.col ?? 0, faded: +getComputedStyle(el).opacity }]));
  }
  // When the count changes, nothing crosses anything. A piece that keeps its column springs from
  // where it is drawn to its new place and width; all of them share one curve, so neighbours keep
  // their gap the whole way. A piece that changes column never travels: it fades out where it is,
  // then grows into its new place once the rows around it have cleared it. Each frame of a drag
  // re-places the pieces under their springs, so they follow the edge, and a reversal mid-flight
  // starts from what is on screen.
  flow(fresh = false, carry = null) {
    const cols = this.columns();
    const changed = cols !== (this.cols || 1);
    if (!changed && !carry) { this.place(cols); return }
    const then = reduced.matches ? null : carry || (fresh ? null : this.drawn());
    const top = this.scroll.getBoundingClientRect().top;
    // The row at the top of the view stays at the top of the view.
    const anchor = changed && this.scroll.scrollTop > 0 && this.pieces().find((el) => !el.classList.contains("echo") && el.getBoundingClientRect().bottom > top + 1);
    const y = anchor && anchor.getBoundingClientRect().top - top;
    // Column headers no longer needed (the processes list) fade where they stood.
    const ghosts = changed && !reduced.matches ? [...this.content.querySelectorAll(":scope > .echo")].slice(Math.max(0, cols - 1)).map((h) => ({ h, r: h.getBoundingClientRect(), o: +getComputedStyle(h).opacity })).filter((g) => g.o > 0.05) : [];
    for (const a of this.flows || []) a.cancel();
    this.flows = [];
    this.cols = cols;
    this.place(cols);
    if (anchor) this.scroll.scrollTop += anchor.getBoundingClientRect().top - top - y;
    if (!then) return;
    this.choreograph(then, ghosts);
  }
  choreograph(then, ghosts) {
    const k = this.scale();
    // No bounce: a row must never swing back over the place a neighbour is landing in.
    const move = spring(0.36);
    const out = 110, rise = 300;
    const box = this.content.getBoundingClientRect();
    const now = this.pieces().map((el, i) => ({ el, was: then.get(this.key(el, i)), rect: el.getBoundingClientRect() }));
    const at = new Map(now.map((p) => [p.el, p]));
    const leaving = (p) => !p.was || p.was.faded < 0.98 || (p.was.col !== p.el.col && p.was.col >= 0 && p.el.col >= 0);
    const movers = now.filter(leaving);
    // The rows that stay wait for the leaving ones to be mostly gone. An arriving one waits until no
    // staying row, on its way home, will cross its place again.
    const shown = ghosts.length > 0 || movers.some((p) => p.was?.faded > 0.05);
    const wait = shown ? 70 : 0;
    const stayers = now.filter((p) => p.was && !leaving(p));
    // It starts at 96% of its size, so its first frame is that much inside its place.
    const clear = (place) => {
      const r = { left: place.left + place.width * 0.02, right: place.right - place.width * 0.02, top: place.top + place.height * 0.02, bottom: place.bottom - place.height * 0.02 };
      let share = 0;
      for (const s of stayers) {
        const a = s.was.rect, b = s.rect;
        for (let t = 1; t >= share; t -= 0.01) {
          const l = a.left + (b.left - a.left) * t, w = a.width + (b.width - a.width) * t;
          const y = a.top + (b.top - a.top) * t, h = a.height + (b.height - a.height) * t;
          if (Math.min(l + w, r.right) - Math.max(l, r.left) > 0 && Math.min(y + h, r.bottom) - Math.max(y, r.top) > 0) { share = t + 0.01; break }
        }
      }
      return Math.max(out, wait + (share > 0 ? move.reach(Math.min(share, 0.999)) : 0));
    };
    // A row inside a split group moves with its group, so only its own share is animated here.
    const delta = (p) => {
      const d = { x: (p.was.rect.left - p.rect.left) / k, y: (p.was.rect.top - p.rect.top) / k };
      const g = p.el.parentElement.classList.contains("split") && at.get(p.el.parentElement);
      if (g?.was) { d.x -= (g.was.rect.left - g.rect.left) / k; d.y -= (g.was.rect.top - g.rect.top) / k }
      return d;
    };
    for (const p of now) {
      if (leaving(p) || !p.was) continue;
      const d = delta(p);
      if (Math.abs(d.x) < 0.5 && Math.abs(d.y) < 0.5 && Math.abs(p.was.rect.width - p.rect.width) < 0.5) continue;
      // Only the start is given (offset 0), so the end is wherever the next frame of a drag puts it.
      this.flows.push(p.el.animate([{ offset: 0, transform: `translate(${d.x}px, ${d.y}px)`, width: `${p.was.rect.width / k}px` }],
        { duration: move.duration, delay: wait, easing: move.easing, fill: "backwards" }));
    }
    movers.sort((a, b) => a.el.col - b.el.col || a.rect.top - b.rect.top);
    movers.forEach((p, i) => {
      // It grows into its place from its centre, so it never reaches past it into a neighbour's.
      this.flows.push(p.el.animate([{ opacity: 0, transform: "scale(.96)", filter: "blur(3px)" }, { opacity: 1, transform: "none", filter: "none" }],
        { duration: rise, delay: clear(p.rect) + Math.min(i * 18, 140), easing: "cubic-bezier(.2,.8,.2,1)", fill: "backwards" }));
      if (!(p.was?.faded > 0.05)) return;
      const d = delta(p);
      const hold = { transform: `translate(${d.x}px, ${d.y}px)`, width: `${p.was.rect.width / k}px` };
      this.flows.push(p.el.animate([{ ...hold, opacity: p.was.faded, filter: "none" }, { ...hold, opacity: 0, filter: "blur(3px)" }],
        { duration: out * p.was.faded, easing: "cubic-bezier(.2,0,0,1)" }));
    });
    for (const { h, r, o } of ghosts) {
      Object.assign(h.style, { translate: `${(r.left - box.left) / k}px ${(r.top - box.top) / k}px`, width: `${r.width / k}px` });
      h.className = "bp-prochead bp-ghost";
      this.content.append(h);
      h.animate([{ opacity: o }, { opacity: 0, filter: "blur(3px)" }], { duration: out * o, easing: "cubic-bezier(.2,0,0,1)", fill: "forwards" }).onfinish = () => h.remove();
    }
  }
  place(cols) {
    const c = this.content;
    const s = this.state;
    const unset = (el) => { el.style.removeProperty("translate"); el.style.removeProperty("width"); el.style.removeProperty("height") };
    const echoes = [...c.querySelectorAll(":scope > .echo")];
    if (cols === 1) {
      echoes.forEach((e) => e.remove());
      if (!c.classList.contains("flow")) return;
      c.classList.remove("flow");
      unset(c);
      for (const el of c.children) if (!el.classList.contains("bp-ghost")) { unset(el); el.col = 0 }
      for (const g of c.querySelectorAll(":scope > .split")) { g.classList.remove("split"); for (const r of g.children) { unset(r); r.col = 0 } }
      return;
    }
    c.classList.add("flow");
    const cs = getComputedStyle(c);
    const left = parseFloat(cs.paddingLeft), top = parseFloat(cs.paddingTop);
    const room = c.clientWidth - left - parseFloat(cs.paddingRight);
    const gap = parseFloat(cs.rowGap) || 0;
    const width = (room - 12 * (cols - 1)) / cols;
    const x = (i) => left + i * (width + 12);
    // `col` is the column a piece sits in, -1 for one spanning them all.
    const put = (el, px, py, w, col) => { el.style.width = `${w}px`; el.style.translate = `${px}px ${py}px`; el.col = col };
    let end = top;
    // A ranking: its header spans the columns and its rows run down each column in turn.
    // `ox` and `at` place the rows in their parent's coordinates: the list's, or their group's.
    const rank = (rows, ox, at) => {
      const per = Math.ceil(rows.length / cols);
      const ys = Array(cols).fill(at);
      for (const r of rows) r.style.width = `${width}px`;
      const hs = rows.map((r) => r.offsetHeight);
      rows.forEach((r, i) => {
        const col = Math.floor(i / per);
        put(r, x(col) - ox, ys[col], width, col);
        ys[col] += hs[i] + gap;
      });
      return Math.max(...ys) - gap;
    };
    if (s.metric && s.byProcess) {
      const head = c.querySelector(":scope > .bp-prochead");
      const rows = [...c.children].filter((e) => e.classList.contains("bp-proc"));
      // The header repeats over each column; the copies are kept from frame to frame of a drag.
      echoes.slice(Math.max(0, cols - 1)).forEach((e) => e.remove());
      if (head) {
        for (let i = 0; i < cols; i++) {
          let h = i ? echoes[i - 1] : head;
          if (!h) { h = Object.assign(head.cloneNode(true), { ariaHidden: "true" }); h.classList.add("echo"); c.append(h) }
          put(h, x(i), top, width, i);
        }
      }
      end = rank(rows, 0, top + (head ? head.offsetHeight + gap : 0));
    } else if (s.metric) {
      for (const g of c.children) {
        const rows = [...g.querySelectorAll(":scope > .bp-row")];
        g.classList.add("split");
        put(g, left, end, room, -1);
        const bottom = rank(rows, left, g.firstElementChild.offsetHeight + gap);
        g.style.height = `${bottom}px`;
        end += bottom + gap;
      }
      end -= gap;
    } else {
      // Pieces that belong together move as one: a previews heading and its rows.
      const units = [];
      for (const el of c.children) {
        if (el.matches(".bp-psec, .bp-caphead") || !units.length || s.page !== "previews") units.push({ els: [el], span: false });
        else units.at(-1).els.push(el);
        if (el.matches(".bp-strip")) units.at(-1).span = true;
      }
      for (const u of units) {
        for (const el of u.els) el.style.width = `${u.span ? room : width}px`;
      }
      for (const u of units) {
        u.hs = u.els.map((el) => el.offsetHeight);
        u.h = u.hs.reduce((sum, h) => sum + h + gap, 0) - gap;
      }
      const stack = (list, col, py) => {
        for (const u of list) u.els.forEach((el, i) => { put(el, u.span ? left : x(col), py, u.span ? room : width, u.span ? -1 : col); py += u.hs[i] + gap });
        return py;
      };
      // Runs between the full-width pieces are split into columns as evenly as their order allows.
      let run = [];
      const settle = () => {
        if (!run.length) return;
        const cuts = split(run, cols);
        let bottom = end;
        cuts.forEach((list, i) => { bottom = Math.max(bottom, stack(list, i, end)) });
        end = bottom;
        run = [];
      };
      for (const u of units) {
        if (!u.span) { run.push(u); continue }
        settle();
        end = stack([u], -1, end);
      }
      settle();
      end -= gap;
    }
    c.style.height = `${end + parseFloat(cs.paddingBottom)}px`;
  }
  // The rows the dock now floats over don't appear behind the glass all at once: a frosted band
  // rises over them, then sinks 14 points and clears (DockVeil in Panel.swift). Every flip carries
  // on from the veil's current strength, so quick back and forth never flashes.
  veil(floating, scroll) {
    let veil = this.$(".bp-veil");
    const now = veil ? +getComputedStyle(veil).opacity : 0;
    veil?.getAnimations().forEach((a) => a.cancel());
    const at = (s) => ({ opacity: s, translate: `0 ${(14 * (1 - s)).toFixed(2)}px` });
    if (!veil) {
      // Only if there are rows to cover: below the list's end as it lifts, or under the bar as the
      // list's end rises back above it.
      const edge = floating ? scroll - 1 : scroll - 64 * this.scale();
      if (![...this.content.children].some((c) => c.getBoundingClientRect().bottom > edge)) return;
      veil = Object.assign(document.createElement("div"), { className: "bp-veil" });
      this.$(".bp-main").append(veil);
    }
    const up = Math.round(140 * (1 - now));
    // Settling back, the band holds while the list's end springs up past the rows, so they're never
    // seen cut off behind the bar, then clears.
    const hold = floating ? 0 : 360;
    const total = up + hold + (floating ? 550 : 220);
    veil.animate([{ ...at(now), easing: "ease-out" }, { ...at(1), offset: up / total }, { ...at(1), offset: (up + hold) / total, easing: "ease-out" }, at(0)],
      { duration: total, fill: "both" }).onfinish = () => veil.remove();
  }


  keys(e) {
    if (e.target === this.input) return;
    const mod = e.metaKey || e.ctrlKey;
    if (mod && /^[1-5]$/.test(e.key)) { e.preventDefault(); this.setPage(this.state.order[e.key - 1]); return }
    if (mod && e.key.toLowerCase() === "f") { e.preventDefault(); this.input.focus(); return }
    if (e.key === "Escape" && this.escape()) { e.preventDefault(); e.stopPropagation() }
  }
  escape() {
    const s = this.state;
    if (!this.$(".bp-menu").hidden) { this.closeMenu(); return true }
    if (s.cover) { this.closeCover(); return true }
    if (s.armed) { this.set({ armed: null }); return true }
    if (s.metric) { this.set({ metric: null }); this.emit(); return true }
    if (s.search) { this.input.value = ""; this.set({ search: "" }); return true }
    return false;
  }
  searchKeys(e) {
    const rows = [...this.content.querySelectorAll("[data-row]")];
    const index = rows.findIndex((r) => r.dataset.row === this.state.selected);
    if (e.key === "ArrowDown" || e.key === "ArrowUp") {
      e.preventDefault();
      if (!rows.length) return;
      const next = rows[Math.max(0, Math.min(rows.length - 1, index + (e.key === "ArrowDown" ? 1 : -1)))];
      this.state.selected = next.dataset.row;
      rows.forEach((r) => r.classList.toggle("selected", r === next));
      next.scrollIntoView({ block: "nearest" });
    } else if (e.key === "Enter") {
      e.preventDefault();
      const row = rows[index] || rows[0];
      if (row) row.querySelector("[data-action]")?.click();
    } else if (e.key === "Escape") {
      if (this.escape()) { e.preventDefault(); e.stopPropagation() }
    }
  }

  act(action, data, el, event) {
    const s = this.state;
    const j = data.job && byId[data.job];
    switch (action) {
      case "clear": this.input.value = ""; this.set({ search: "" }); this.input.focus(); break;
      case "metric": {
        const metric = s.metric === data.metric ? null : data.metric;
        s.page = "activity"; s.cover = null; s.search = ""; this.input.value = "";
        this.set({ metric });
        this.emit();
        break;
      }
      case "scope": this.set({ byProcess: data.value === "1" }); break;
      case "close-metric": this.set({ metric: null }); this.emit(); break;
      case "toggle": {
        if (s.metric) { this.set({ metric: null }); this.emit(); break }
        if (s.search) break;
        const open = s.collapsed.has(data.group);
        if (open) s.collapsed.delete(data.group); else s.collapsed.add(data.group);
        this.render();
        break;
      }
      case "job": this.openJob(j); break;
      case "thread": this.openThread(data.thread); break;
      case "back": this.closeCover(); break;
      case "port": this.openPort(j, el); break;
      case "site": this.openSite(data.site, el, { route: data.route, width: data.width }); break;
      case "safari": this.openSite(data.site, el, { safari: true, route: data.route }); break;
      case "shot": this.openImage(data, el); break;
      case "capture": this.openGallery(Number(data.index), el); break;
      case "screens-folder": this.notice("Opens ~/Pictures/Screenshots in Finder on your Mac."); break;
      case "screens-menu": this.openMenu([
        { title: "From project folders in ~/Pictures/Screenshots", disabled: true },
        { title: "Up to 12 images per project from the last day", disabled: true },
        { title: "Refresh Screenshots", run: () => this.notice("Refreshed the sample screenshots.") },
        { title: "Hide Screenshots", run: () => this.set({ captures: false }) }], el); break;
      case "copy": this.copy(data.text, data.note); break;
      case "codex": this.openApp("codex", el, { thread: data.thread, threads }); break;
      case "claude": this.openApp("claude", el, { session: data.session }); break;
      case "show-app": this.notice("On your Mac, this brings Canvas to the front."); break;
      case "stop-arm": this.set({ armed: data.job }); break;
      case "stop": this.stop([data.job]); break;
      case "cancel-arm": this.set({ armed: null }); break;
      case "pin": if (s.pinned.has(data.job)) s.pinned.delete(data.job); else s.pinned.add(data.job); this.render(); break;
      case "auto-clean": this.confirm(this.visibleJobs.filter((x) => x.clean), true); break;
      case "stop-selected": this.confirm([...s.marked].map((id) => byId[id]), false); break;
      case "clear-marks": s.marked.clear(); this.render(); break;
      case "confirm": this.stop(s.cover.targets.map((x) => x.id)); break;
      case "settled": s.page = "sessions"; s.collapsed.delete("settled"); s.collapsed.delete("threads"); this.render(); this.emit(); break;
      case "filter-menu": this.filterMenu(el); break;
      case "settings-menu": this.settingsMenu(el); break;
      case "job-menu": this.jobMenu(j, el); break;
      case "preview-menu": this.previewMenu(data, el); break;
      case "project-menu": this.projectMenu(data, el); break;
      case "disclose": el.closest(".bp-disclosure").classList.toggle("open"); el.setAttribute("aria-expanded", el.closest(".bp-disclosure").classList.contains("open")); break;
      case "process": {
        const open = el.closest(".bp-proc");
        const was = open.classList.contains("open");
        this.content.querySelectorAll(".bp-proc.open").forEach((p) => p.classList.remove("open"));
        if (!was) open.classList.add("open");
        break;
      }
      case "menu-item": this.menuChoice(data); break;
      case "submenu-item": { const it = this.subItems[Number(data.index)]; this.closeMenu(); it?.run?.(); break }
      case "reset-sample": this.resetSample(); break;
      case "pin-window": this.win?.togglePin(); break;
      case "notice-close": this.$(".bp-notice").classList.remove("visible"); break;
    }
  }

  // MARK: Rendering

  render() {
    const s = this.state;
    this.root.dataset.scheme = s.light ? "light" : "dark";
    this.root.dataset.page = s.page;
    this.tabs.forEach((t) => {
      const on = t.dataset.page === s.page;
      t.classList.toggle("on", on);
      t.setAttribute("aria-current", on ? "page" : "false");
      if (t.dataset.page === "review") {
        const n = this.reviewCount();
        t.querySelector(".lbl").textContent = n ? "Review " + n : "Review";
      }
    });
    this.moveCapsule();
    const vitals = s.stats && s.page !== "previews";
    this.$(".bp-vitals").hidden = !vitals;
    const pin = this.$(".bp-pin");
    pin.hidden = !vitals || !this.win?.enabled;
    const pinned = !!this.win?.pinned;
    pin.title = pinned ? "Return to the page" : "Keep on screen (picture in picture)";
    pin.setAttribute("aria-label", pin.title);
    pin.classList.toggle("on", pinned);
    this.$(".bp-searchrow").classList.toggle("top", !vitals);
    this.input.placeholder = s.metric && s.byProcess ? "Search processes by name or PID" : pages.find((p) => p[0] === s.page)[3];
    if (this.input.value !== s.search) this.input.value = s.search;
    this.$(".bp-clear").hidden = !s.search;
    this.$(".bp-filterbtn").hidden = !!(s.metric && s.byProcess) || s.page === "previews";
    this.$(".bp-filterbtn").innerHTML = sf(s.filter ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease", 15);
    if (vitals) this.renderVitals();
    this.renderScope();
    // A refresh mid-reflow redraws the list: its pieces carry on from where they are drawn.
    const carry = this.flows?.some((a) => a.playState === "running") ? this.drawn() : null;
    this.content.innerHTML = this.page();
    this.flow(true, carry);
    this.renderFoot();
    this.renderCover();
  }

  // One capsule follows the selected tab, so nothing crossfades. A held tab carries it along.
  moveCapsule() {
    const tab = this.tab(this.state.page);
    const cap = this.$(".bp-capsule");
    const d = this.tabDrag;
    const carried = d?.lifted && d.tab === tab;
    cap.style.transform = `translateX(${tab.offsetLeft + (carried ? d.offset : 0)}px)${carried ? " scale(1.08)" : ""}`;
    cap.style.width = tab.offsetWidth + "px";
    cap.style.top = tab.offsetTop + "px";
    cap.style.height = tab.offsetHeight + "px";
  }

  renderVitals() {
    const s = this.state;
    const cpu = this.samples.cpu.at(-1);
    const mem = this.samples.memory.at(-1);
    const t = this.samples.traffic.at(-1);
    const meter = (metric, symbol, tint, label, display, help) => `
      <button type="button" class="bp-meter ${s.metric === metric ? "on" : ""}" style="--tint:var(--${tint})" data-action="metric" data-metric="${metric}" title="${help}" aria-pressed="${s.metric === metric}">
        <span class="lab">${sf(symbol, 11, "tint")}<span>${label}</span></span>
        <span class="val">${display}</span>
        <svg class="trace" data-trace="${metric}" aria-hidden="true"></svg>
      </button>`;
    const values = {
      cpu: `<b>${cpu.toFixed(0)}</b><small>%</small>`,
      memory: `<b>${mem.toFixed(1)}</b><small>GB</small>`,
      network: `<span class="rate">${sf("arrow.down", 10, "dim")}${compact(t * 240000)}</span><span class="rate">${sf("arrow.up", 10, "dim")}${compact(t * 32000)}</span>`,
    };
    const vitals = this.$(".bp-vitals");
    // Built once; each tick only rewrites the readings and graphs, so focus and hover survive it.
    if (!vitals.firstChild) {
      vitals.innerHTML =
        meter("cpu", "cpu", "blue", "CPU", values.cpu, "All cores combined. Show the busiest workloads.") +
        `<span class="bp-vdiv"></span>` +
        meter("memory", "memorychip", "purple", "Memory", values.memory, "Used of 16 GB. Normal memory pressure. Show the largest workloads.") +
        `<span class="bp-vdiv"></span>` +
        meter("network", "arrow.up.arrow.down", "teal", "Network", values.network, "Download and upload in bytes per second. Graph shows their sum. Show listening ports.");
    } else {
      for (const button of vitals.querySelectorAll(".bp-meter")) {
        const metric = button.dataset.metric;
        button.classList.toggle("on", s.metric === metric);
        button.setAttribute("aria-pressed", s.metric === metric);
        const val = button.querySelector(".val");
        if (val.innerHTML !== values[metric]) val.innerHTML = values[metric];
      }
    }
    this.drawTraces();
  }
  drawTraces() {
    for (const svg of this.root.querySelectorAll(".bp-vitals .trace")) {
      const m = svg.dataset.trace;
      const values = m === "cpu" ? this.samples.cpu : m === "memory" ? this.samples.memory : this.samples.traffic.map((v) => v * 272000);
      trace(svg, values, m === "cpu" ? 100 : m === "memory" ? 16 : 1000);
    }
    for (const svg of this.root.querySelectorAll(".bp-cover .trace")) {
      trace(svg, JSON.parse(svg.dataset.values), Number(svg.dataset.floor));
    }
  }

  renderScope() {
    const s = this.state;
    const el = this.$(".bp-scope");
    if (s.page === "review" && !s.metric) {
      const ready = this.visibleJobs.filter((j) => j.clean).length;
      el.className = "bp-scope review";
      el.innerHTML = `<label class="bp-check"><input type="checkbox" data-include ${s.includeOther ? "checked" : ""}><span></span>Include other jobs</label>
        <button type="button" class="bp-btn small" data-action="auto-clean" ${ready ? "" : "disabled"} title="Review quiet helpers whose agent was observed exiting">${sf("sparkles", 12)}Auto Clean…</button>`;
    } else if (s.metric === "cpu" || s.metric === "memory") {
      el.className = "bp-scope metric";
      el.innerHTML = `<div class="bp-seg" role="group" aria-label="View by">
          <button type="button" data-action="scope" data-value="0" aria-pressed="${!s.byProcess}">Workloads</button>
          <button type="button" data-action="scope" data-value="1" aria-pressed="${s.byProcess}">Processes</button></div>
        <span class="grow"></span>${s.byProcess ? `<span class="dim">${s.metric === "memory" ? "Resident memory" : "CPU per core"}</span>` : ""}
        <button type="button" class="bp-x" data-action="close-metric" aria-label="Close readings" title="Close readings · Esc">${sf("xmark.circle.fill", 13)}</button>
        ${s.metric === "memory" && !s.byProcess ? `<div class="bp-pressure">${sf("memorychip", 11)}<span class="grow">Normal pressure</span><span class="grow">1.2 GB compressed</span><span>0 MB swap</span></div>` : ""}`;
    } else {
      el.className = "bp-scope";
      el.innerHTML = "";
    }
  }

  renderFoot() {
    const s = this.state;
    const el = this.$(".bp-foot");
    if (s.page === "previews") {
      el.className = "bp-foot previews";
      el.innerHTML = `<span class="dim">↩ WebKit &nbsp; · &nbsp;⌘O Safari</span>`;
    } else if (s.page === "review" && !s.metric) {
      const targets = [...s.marked].map((id) => byId[id]).filter(Boolean);
      el.className = "bp-foot review";
      el.innerHTML = (targets.length
        ? `<span>${targets.length} selected · ${mb(targets.reduce((a, t) => a + t.memory, 0))}</span><button type="button" class="bp-link" data-action="clear-marks">Clear</button>`
        : `<span class="dim">${sf("lock", 11)}Sessions and pinned jobs stay running</span>`) +
        `<span class="grow"></span><button type="button" class="bp-btn small" data-action="stop-selected" ${targets.length ? "" : "disabled"}>Stop Selected…</button>`;
    } else if (s.metric && s.byProcess) {
      el.className = "bp-foot proc";
      el.innerHTML = `<span class="dim">Read only &nbsp;·&nbsp; Your processes and macOS services</span>`;
    } else {
      el.className = "bp-foot";
      el.innerHTML = "";
    }
  }

  page() {
    const s = this.state;
    if (s.metric && s.byProcess) return this.processList();
    switch (s.page) {
      case "previews": return this.previews();
      case "sessions": return this.sessions();
      case "projects": return this.projects();
      case "review": return this.review();
      default: return this.activity();
    }
  }

  group(id, title, rows, { count = rows.length, detail = "", folder = false, extra = "", review = null } = {}) {
    const s = this.state;
    const open = !s.collapsed.has(id) || !!s.search;
    const chevron = s.metric === "network" ? sf("xmark.circle.fill", 14) : !s.metric && !s.search ? sf("chevron.right", 10, "chev") : "";
    const arrange = this.arrangeable(id);
    const held = this.sectionDrag?.started && this.sectionDrag.id === id;
    return `<div class="bp-group ${open ? "open" : ""} ${held ? "held" : ""}" ${arrange ? `data-section="${esc(id)}"` : ""}>
      <div class="bp-ghead" ${arrange ? `data-arrange="${esc(id)}" title="Drag to rearrange"` : ""}>
        <button type="button" class="bp-gbtn" data-action="toggle" data-group="${esc(id)}" aria-expanded="${open}" aria-label="${esc(title)}, ${count}">
          ${folder ? sf(folder, 11, "blue") : ""}<span class="t">${esc(title)}</span><span class="n">${count}</span><span class="grow"></span>
          ${detail ? `<span class="d">${detail}</span>` : ""}${chevron}
        </button>${extra}
      </div>
      ${open ? rows.map((j) => this.row(j, review)).join("") : ""}
    </div>`;
  }

  row(j, review) {
    const s = this.state;
    const reason = review ? j.review || j.warn : null;
    const heading = s.page === "projects" ? jobTitle(j) : j.name;
    let sub;
    if (reason) sub = j.lane === "Background" && j.name !== heading ? `${j.name} · ${reason}` : reason;
    else if (j.warn) sub = j.warn;
    else if (s.page === "projects") sub = j.sub && j.lane === "Agents" ? j.sub.replace(" · " + j.project, "") : `${j.kind} · ${j.origin}${j.orphan ? " · Parent exited" : ""}`;
    else if (j.sub) sub = j.sub;
    else sub = [j.lane === "Servers" ? j.job : j.kind, j.origin, j.orphan ? "Parent exited" : ""].filter(Boolean).join(" · ");
    const warn = j.warn || j.orphan;
    const branch = j.branch && !reason && j.lane !== "Agents" && s.page !== "projects";
    const armed = s.armed === j.id;
    const controllable = !j.locked;
    const metricCPU = s.metric === "cpu";
    let ports = "";
    if (j.port && !armed && (j.lane === "Servers" || s.metric === "network")) {
      ports = `<button type="button" class="bp-port ${j.site ? "web" : ""}" data-action="port" data-job="${j.id}" title="${j.site ? `Open http://localhost:${j.port}` : `Copy port ${j.port}`}" aria-label="${j.site ? "Open" : "Copy"} port ${j.port}">:${j.port}</button>`;
    } else if (j.locked && !review && !armed) {
      ports = `<span class="bp-lock" title="${esc(j.locked)}">${sf("lock.fill", 10, "dim")}</span>`;
    }
    const trailing = armed
      ? `<button type="button" class="bp-btn small red" data-action="stop" data-job="${j.id}">${j.lane === "Apps" ? "Quit" : "Stop"}?</button>`
      : `<button type="button" class="bp-trail" data-action="job" data-job="${j.id}" title="${j.cpu.toFixed(1)}% CPU · ${mb(j.memory)} · up ${j.up}">
          ${metricCPU ? `<b>${j.cpu.toFixed(1)}%</b><span>${mb(j.memory)}</span>` : `<b>${mb(j.memory)}</b><span>${j.cpu >= 1 ? j.cpu.toFixed(0) + "% CPU" : j.up}</span>`}</button>
         ${controllable && !review && j.lane !== "Agents" ? `<button type="button" class="bp-stop" data-action="stop-arm" data-job="${j.id}" title="Stop · hold ⌥ to force quit" aria-label="Stop ${esc(j.name)}">${sf("stop.fill", 10)}</button>` : ""}`;
    const check = review
      ? j.locked || j.reviewLock ? `<span class="bp-rlock" title="Inspect only in Review">${sf("lock.fill", 12, "dim")}</span>`
        : `<label class="bp-check solo"><input type="checkbox" data-mark="${j.id}" ${s.marked.has(j.id) ? "checked" : ""} aria-label="Select ${esc(j.name)}"><span></span></label>`
      : "";
    return `<div class="bp-row ${s.selected === j.id ? "selected" : ""} ${armed ? "armed" : ""}" data-row="${j.id}" data-job="${j.id}">
      ${check}
      <button type="button" class="bp-rowmain" data-action="job" data-job="${j.id}" aria-label="${esc(heading)}, ${esc(sub)}">
        <span class="tile tile-${j.tile}"></span>
        <span class="txt"><span class="h">${s.pinned.has(j.id) ? sf("pin.fill", 9, "dim") : ""}<b>${esc(heading)}</b>${j.info && s.page !== "projects" ? `<em>${esc(j.info)}</em>` : ""}</span>
          <span class="s">${warn ? sf("exclamationmark.circle.fill", 11, "orange") : ""}<span>${esc(sub)}</span>${branch ? `${sf("arrow.triangle.branch", 10)}<span>${esc(j.branch)}</span>` : ""}</span></span>
      </button>${ports}${trailing}
    </div>`;
  }

  activity() {
    const s = this.state;
    let list = this.visibleJobs.filter((j) => this.matches(j));
    if (s.metric === "cpu" || s.metric === "memory") {
      list = this.sorted(list);
      return list.length ? this.group("metric", s.metric === "cpu" ? "CPU per core" : "Memory footprint", list) : this.empty();
    }
    if (s.metric === "network") list = list.filter((j) => j.port);
    const lanes = this.arranged(["Servers", "Background", "Agents", "Agent commands", "Apps", "System & tools"]);
    const html = lanes.map((lane) => {
      const rows = this.sorted(list.filter((j) => j.lane === lane));
      return rows.length ? this.group(s.metric === "network" ? "net-" + lane : lane, lane, rows) : "";
    }).join("");
    return html || this.empty();
  }

  processList() {
    const s = this.state;
    const q = s.search.trim().toLowerCase();
    const rows = processes.filter((p) => !s.stopped.has(p[4]))
      .filter((p) => !q || p[0].toLowerCase().includes(q) || String(p[1]).includes(q))
      .sort((a, b) => s.metric === "memory" ? b[3] - a[3] : b[2] - a[2]);
    return `<div class="bp-prochead"><span>${sf("lock", 11)}${rows.length} processes</span><span class="grow"></span><span class="c">CPU</span><span class="r">Resident</span></div>` +
      (rows.length ? rows.map(([name, pid, cpu, res, owner, system]) => `
      <div class="bp-proc" data-row="p${pid}">
        <button type="button" class="bp-procmain" data-action="process">
          ${sf(system ? "gearshape" : "terminal", 13, system ? "dim" : "accent")}
          <span class="txt"><b>${esc(name)}</b><span>${system ? "macOS" : "User"} · PID ${pid}</span></span>
          <span class="c ${s.metric === "cpu" ? "strong" : ""}">${cpu.toFixed(1)}%</span><span class="r ${s.metric === "memory" ? "strong" : ""}">${mb(res)}</span>
        </button>
        <div class="bp-procmore"><button type="button" class="bp-link" data-action="job" data-job="${owner}">Inspect ${esc(byId[owner].name)}</button><span class="grow"></span>
          <button type="button" class="bp-btn small" data-action="copy" data-text="${pid}" data-note="Copied PID ${pid}.">Copy PID</button></div>
      </div>`).join("") : this.empty());
  }

  previews() {
    const s = this.state;
    const q = s.search.trim().toLowerCase();
    const hit = (...v) => !q || v.some((x) => x && x.toLowerCase().includes(q.replace(/^https?:\/\//, "")));
    const sharedRows = shared.filter((p) => !p.agent && hit(p.name, p.address, p.note));
    const agentRows = shared.filter((p) => p.agent && hit(p.name, p.address, p.note));
    const liveRows = live.filter((p) => !s.stopped.has(p.owner)).filter((p) => { const j = byId[p.owner]; return hit(j.name, sites[j.site].host, p.note) });
    const possible = s.stopped.has("relay") ? [] : [byId.relay].filter((j) => hit(j.name, sites.relay.host, "events.mjs"));
    const row = (item) => {
      const j = item.owner && byId[item.owner];
      if (item.image) {
        return `<div class="bp-prow" data-row="${item.id}">
          <button type="button" class="bp-pmain" data-action="shot" data-src="${item.image}" data-title="${esc(item.address)}" title="${esc(item.note)}\nOpen in Preview">
            <img class="thumb" src="${item.image}" alt="" width="64" height="45" decoding="sync">
            <span class="txt"><b>${esc(item.name)}</b><span class="addr"><code>${esc(item.address)}</code></span><span class="bp-note">${esc(item.note)}</span></span></button>
          <button type="button" class="bp-dots" data-action="preview-menu" data-id="${item.id}" aria-label="Preview actions">${sf("ellipsis", 13)}</button></div>`;
      }
      const site = sites[item.site || j.site];
      const addr = item.address || site.host + (item.agent ? item.route : "");
      return `<div class="bp-prow" data-row="${item.id}">
        <button type="button" class="bp-pmain" data-action="site" data-site="${item.site || j.site}" ${item.route ? `data-route="${item.route}"` : ""} ${item.width ? `data-width="${item.width}"` : ""} title="${esc(item.note)}\nOpen in a private WebKit window">
          ${j ? `<span class="tile tile-${j.tile}"></span>` : `<span class="pglyph">${sf("link", 17, "accent")}</span>`}
          <span class="txt"><b>${esc(item.name || j.name)}</b><span class="addr"><code>${esc(addr)}</code>${item.agent ? `<span class="agentmark dim" role="img" title="Opened by ${item.agent}" aria-label="Opened by ${item.agent}">${sf("sparkles", 11)}</span>` : item.seen ? `<span class="dim">Seen in ${item.seen}</span>` : ""}</span><span class="bp-note">${esc(item.note)}</span></span></button>
        ${item.codex ? `<button type="button" class="bp-icon" data-action="codex" data-thread="${threads.find((t) => t.site === j.site).id}" title="Open Conversation in Codex" aria-label="Open Conversation in Codex">${sf("arrow.up.forward.circle", 14)}</button>` : ""}
        <button type="button" class="bp-btn small" data-action="safari" data-site="${item.site || j.site}" ${item.route ? `data-route="${item.route}"` : ""} title="Open in Safari">${sf("safari", 12)}Safari</button>
        <button type="button" class="bp-dots" data-action="preview-menu" data-id="${item.id}" aria-label="Preview actions">${sf("ellipsis", 13)}</button></div>`;
    };
    const section = (title, items, help = title) => items.length ? `<div class="bp-psec" title="${esc(help)}">${title}&nbsp; ${items.length}</div>${items.map(row).join("")}` : "";
    const caps = s.captures && !q ? `<div class="bp-caphead">${sf("photo.on.rectangle", 12)}<span>Recent screenshots</span><span class="tools">
        <button type="button" class="bp-icon" data-action="screens-folder" title="Open Screenshots in Finder" aria-label="Open Screenshots in Finder">${sf("folder", 13)}</button>
        <button type="button" class="bp-icon" data-action="screens-menu" title="Screenshot options" aria-label="Screenshot options">${sf("ellipsis", 13)}</button></span></div>
      <div class="bp-strip">${captures.map((c, i) => `<button type="button" class="bp-cap" data-action="capture" data-index="${i}" title="${esc(c.files[0].split("/").pop())}" aria-label="${esc(c.project)}, ${c.files.length} recent screenshot${c.files.length === 1 ? "" : "s"}">
        <span class="shot"><img src="${c.files[0]}" alt="" decoding="sync">${c.files.length > 1 ? `<span class="count">${sf("square.on.square", 11)}${c.files.length}</span>` : ""}<span class="age">${c.age}</span></span><span class="p">${esc(c.project)}</span></button>`).join("")}</div>` : "";
    const html = section("Saved &amp; shared", sharedRows) + section("Local sites", liveRows.map((p) => ({ ...p, name: byId[p.owner].name }))) + section("From agents", agentRows)
      + caps + section("Possible sites", possible.map((j) => ({ id: "possible-relay", owner: "relay", note: "events.mjs · Terminal" })), "These listeners may speak HTTP. Bollard hasn’t contacted them.");
    if (html) return html;
    const local = /^(https?:\/\/)?(localhost|127\.0\.0\.1):\d+/.test(q);
    return `<div class="bp-empty">${sf("macwindow", 32, "dim")}<b>${local ? "No matching local server" : "No matching previews"}</b>
      ${local ? `<span>Start the project, check the address or clear the source filter.</span>` : `<button type="button" class="bp-link" data-action="clear">Clear Search and Filters</button>`}</div>`;
  }

  sessions() {
    const s = this.state;
    const q = s.search.trim().toLowerCase();
    const list = this.visibleJobs.filter((j) => this.matches(j));
    const chats = threads.filter((t) => !q || [t.name, t.project, t.summary].some((v) => v.toLowerCase().includes(q)));
    const active = chats.filter((t) => !t.settled);
    const settled = chats.filter((t) => t.settled);
    const open = !s.collapsed.has("threads") || !!q;
    const settledOpen = !s.collapsed.has("settled") || !!q;
    const thread = (t) => `<div class="bp-trow ${s.selected === t.id ? "selected" : ""}" data-row="${t.id}">
      <button type="button" class="bp-rowmain" data-action="thread" data-thread="${t.id}">
        <span class="orb ${t.running ? "live" : ""}">${sf(t.running ? "waveform" : "checkmark.bubble", 15)}</span>
        <span class="txt"><span class="h"><b>${esc(t.name)}</b></span><span class="s"><span>${esc(t.project)}</span><span>·</span><span>${esc(t.summary)}</span></span></span>
        ${t.site ? "" : `<span class="when">${esc(t.updated)}</span>`}
      </button>
      ${t.site && !s.stopped.has(t.jobs[0]) ? `<button type="button" class="bp-btn small mono" data-action="site" data-site="${t.site}" title="Preview ${esc(sites[t.site].name)} on port ${t.port} in WebKit">${sf("macwindow", 12)}:${t.port}</button>` : ""}
      <button type="button" class="bp-icon arrow" data-action="codex" data-thread="${t.id}" title="Open in Codex" aria-label="Open ${esc(t.name)} in Codex">${sf("arrow.up.right", 11)}</button>
    </div>`;
    let html = "";
    if (chats.length) {
      html += `<div class="bp-chats">
        <div class="bp-chathead"><button type="button" class="bp-gbtn" data-action="toggle" data-group="threads" aria-expanded="${open}">
          ${sf("chevron.right", 10, "chev " + (open ? "down" : ""))}<b>Codex</b><span class="n">${chats.reduce((n, t) => n + t.subagents.length, 0)} threads</span></button><span class="grow"></span>
          <span class="dim">${chats.reduce((n, t) => n + t.subagents.filter((a) => a[2] === "In progress").length, 0)} in progress</span><button type="button" class="bp-icon" data-action="filter-menu" aria-label="Thread filter">${sf("line.3.horizontal.decrease.circle", 15)}</button></div>
        ${open ? active.map(thread).join("") + (settled.length ? `<button type="button" class="bp-settled" data-action="toggle" data-group="settled" aria-expanded="${settledOpen}">${sf("chevron.right", 9, "chev " + (settledOpen ? "down" : ""))}<b>Settled</b><span class="dim">${settled.length} conversations</span></button>${settledOpen ? settled.map(thread).join("") : ""}` : "") : ""}
      </div>`;
    }
    const lane = (title, filter) => { const rows = list.filter(filter); return rows.length ? this.group(title, title, rows) : "" };
    const lanes = { "Agent sessions": (j) => j.id === "claude", "Shared hosts": (j) => j.id === "codex", "Commands": (j) => j.lane === "Agent commands" };
    html += this.arranged(Object.keys(lanes)).map((title) => lane(title, lanes[title])).join("");
    return html || this.empty();
  }

  projects() {
    const list = this.visibleJobs.filter((j) => this.matches(j));
    const order = ["Notebook", "Atlas Studio", "Orbit", "Sketchpad", "Relay", "Codex"];
    return order.map((p) => {
      let rows = list.filter((j) => j.project === p && !["canvas", "audio"].includes(j.id));
      if (!rows.length) return "";
      rows = this.sorted(rows);
      const memory = rows.reduce((a, j) => a + j.memory, 0);
      const site = rows.find((j) => j.site);
      const title = p === "Atlas Studio" ? "Atlas Studio · gallery" : p === "Codex" ? "Shared" : p;
      const extra = (site ? `<button type="button" class="bp-btn small" data-action="site" data-site="${site.site}" title="Preview ${esc(site.job)}">${sf("macwindow", 12)}Preview</button>` : "")
        + `<button type="button" class="bp-icon" data-action="project-menu" data-project="${esc(p)}" aria-label="Project actions for ${esc(title)}">${sf("ellipsis.circle", 14)}</button>`;
      return this.group("project:" + p, title, rows, { detail: mb(memory), folder: p === "Codex" ? "lock.fill" : "folder.fill", extra });
    }).join("") || this.empty();
  }

  review() {
    const s = this.state;
    const list = this.visibleJobs.filter((j) => this.matches(j));
    const ready = this.visibleJobs.filter((j) => j.clean);
    const abandoned = list.filter((j) => j.review && j.clean);
    const look = list.filter((j) => (j.warn || j.review) && !j.clean).sort((a, b) => b.memory - a.memory);
    const other = s.includeOther ? list.filter((j) => !j.review && !j.warn && !j.locked && j.lane !== "Agents") : [];
    const summary = !s.search ? `<div class="bp-summary">
        <div class="top">${sf(ready.length ? "sparkles" : "checkmark.circle.fill", 20, ready.length ? "orange" : "green")}<span><b>${ready.length ? `${ready.length} helper ready to clean` : "No abandoned helpers to clean"}</b>
          <small>${ready.length ? `${mb(ready.reduce((a, j) => a + j.memory, 0))} footprint · review before stopping` : "Only quiet helpers whose agent exited qualify."}</small></span></div>
        <hr>
        <button type="button" class="line" data-action="settled" title="Threads whose latest turn completed, failed or was interrupted">${sf("checkmark.message", 12, "dim")}<span>2 settled Codex threads</span><span class="grow"></span><span class="v">Inspect</span>${sf("chevron.right", 10, "dim")}</button>
        <button type="button" class="line" data-action="job" data-job="codex" title="Choose an owner to inspect. Low CPU means below 0.5% per process for at least three minutes.">${sf("lock", 12, "dim")}<span>5 attached helpers</span><span class="grow"></span><span class="v">3 low CPU</span>${sf("chevron.down", 10, "dim")}</button>
      </div>` : "";
    const groups = {
      ready: () => abandoned.length ? this.group("ready", "Abandoned helpers", abandoned, { review: true }) : "",
      look: () => look.length ? this.group("look", "Worth a look", look, { review: true }) : "",
      other: () => other.length ? this.group("other", "Other jobs", other, { review: true }) : "",
    };
    const html = summary + this.arranged(Object.keys(groups)).map((id) => groups[id]()).join("");
    return html || this.empty();
  }

  empty() {
    const s = this.state;
    const filtered = s.search || s.filter;
    const reviewing = s.page === "review";
    return `<div class="bp-empty">${sf(filtered ? "magnifyingglass" : reviewing ? "checkmark.circle.fill" : "clock", 30, "dim")}
      <b>${filtered ? "No matches" : reviewing ? "Nothing needs review" : "Nothing running"}</b>
      ${filtered ? `<button type="button" class="bp-link" data-action="clear">Clear Search and Filters</button>` : reviewing ? `<span>Bollard watches for abandoned helpers, duplicate jobs and sustained activity.</span>` : `<button type="button" class="bp-link" data-action="reset-sample">Bring Back the Sample Jobs</button>`}</div>`;
  }

  // MARK: Covers (detail, conversation, confirmation)

  openJob(j) {
    this.closeMenu();
    this.state.selected = j.id;
    this.state.cover = { type: "job", id: j.id };
    if (this.root.dataset.breadth === "split") this.keepRow();
    this.renderCover(true);
    this.emit();
  }
  openThread(id) {
    this.closeMenu();
    this.state.selected = id;
    this.state.cover = { type: "thread", id };
    if (this.root.dataset.breadth === "split") this.keepRow();
    this.renderCover(true);
    this.emit();
  }
  // Beside the list, the row you picked stays highlighted and keeps focus for the arrow keys and Esc.
  keepRow() {
    const focused = this.root.contains(document.activeElement);
    this.render();
    if (focused || this.engaged) this.content.querySelector(`[data-row="${CSS.escape(this.state.selected)}"] .bp-rowmain`)?.focus({ preventScroll: true });
  }
  confirm(targets, automatic) {
    if (!targets.length) return;
    this.state.cover = { type: "confirm", targets, automatic };
    this.renderCover(true);
    this.emit();
  }
  closeCover() {
    const cover = this.$(".bp-cover");
    const main = this.$(".bp-main");
    const from = this.state.cover;
    this.state.cover = null;
    main.classList.remove("covered", "pushed");
    main.inert = false;
    this.layout();
    if (reduced.matches || !from || from.type === "confirm") { cover.hidden = true; cover.innerHTML = ""; cover.className = "bp-cover" }
    else {
      cover.classList.remove("in");
      cover.classList.add("out", "slide");
      setTimeout(() => { if (!this.state.cover) { cover.hidden = true; cover.innerHTML = ""; cover.className = "bp-cover" } }, 220);
    }
    this.render();
    this.emit();
    const row = this.state.selected && this.content.querySelector(`[data-row="${this.state.selected}"]`);
    row?.scrollIntoView({ block: "nearest" });
    row?.querySelector(".bp-rowmain")?.focus({ preventScroll: true });
  }
  renderCover(entering = false) {
    const c = this.state.cover;
    const cover = this.$(".bp-cover");
    const main = this.$(".bp-main");
    if (!c) return;
    if (c.type === "job" && this.state.stopped.has(c.id)) { this.state.cover = null; cover.hidden = true; main.classList.remove("covered", "pushed"); main.inert = false; return }
    const shown = !cover.hidden && cover.classList.contains("in");
    cover.hidden = false;
    // A redraw replaces every control, so the one with focus is found again by what it does.
    const focused = !entering && cover.contains(document.activeElement) ? controlKey(document.activeElement) : null;
    cover.innerHTML = c.type === "job" ? this.detail(byId[c.id]) : c.type === "thread" ? this.threadDetail(threads.find((t) => t.id === c.id)) : this.confirmation(c);
    if (focused) cover.querySelector(focused)?.focus({ preventScroll: true });
    this.layout();
    main.classList.toggle("covered", c.type === "confirm");
    main.classList.toggle("pushed", c.type !== "confirm" && !this.side);
    main.inert = !this.side;
    if (entering && this.side && shown) {
      // Picking another row beside the inspector swaps what it shows in place.
      if (!reduced.matches) cover.animate([{ opacity: 0 }, { opacity: 1 }], { duration: 160, easing: "ease-out" });
      this.drawTraces();
      return;
    }
    if (entering) {
      cover.className = "bp-cover " + (c.type === "confirm" ? "" : "slide");
      if (!reduced.matches) { void cover.offsetWidth; }
      requestAnimationFrame(() => cover.classList.add("in"));
      // Focus moves at once: the pressed row is gone, and Escape must still reach the panel.
      if (this.engaged) cover.querySelector("[data-action=back], [data-action=menu-item][data-item=cancel], button")?.focus({ preventScroll: true });
    }
    this.drawTraces();
  }

  detail(j) {
    const s = this.state;
    const t = j.thread && threads.find((x) => x.id === j.thread);
    const history = (scale) => cpuSeries.map((v) => +(scale * v / 24).toFixed(2));
    const memory = memSeries.map((v) => +(j.memory * v / 13.4).toFixed(1));
    const fact = (k, v) => `<dt>${k}</dt><dd>${v}</dd>`;
    const folder = j.lane === "Apps" || j.lane === "System & tools" ? "" : `/Users/demo/Projects/${j.project === "Codex" ? "Codex" : j.project}`;
    const site = j.site && sites[j.site];
    return `<div class="bp-detail">
      <header class="bp-dhead">
        <button type="button" class="bp-back" data-action="back" aria-label="Back" title="Back · Esc">${sf("chevron.left", 15)}</button>
        <span class="tile tile-${j.tile}"></span>
        <span class="txt"><b>${esc(j.name)}</b><span>${esc(j.kind)} · PID ${j.pid} · ${j.up}</span></span>
        <button type="button" class="bp-icon" data-action="pin" data-job="${j.id}" title="${s.pinned.has(j.id) ? "Unpin" : "Pin to Top"}" aria-pressed="${s.pinned.has(j.id)}">${sf(s.pinned.has(j.id) ? "pin.fill" : "pin", 14)}</button>
        <button type="button" class="bp-icon" data-action="job-menu" data-job="${j.id}" aria-label="More actions">${sf("ellipsis.circle", 18)}</button>
      </header>
      <div class="bp-dbody">
        <div class="bp-charts">
          <div><b>${j.cpu.toFixed(1)}% CPU</b><svg class="trace" style="--tint:var(--blue)" data-values="[${history(j.cpu)}]" data-floor="10" aria-hidden="true"></svg></div>
          <div><b>${mb(j.memory)} footprint</b><svg class="trace" style="--tint:var(--purple)" data-values="[${memory}]" data-floor="1" aria-hidden="true"></svg></div>
        </div>
        <p class="bp-threads">${sf("cpu", 12, "dim")}${j.threads}</p>
        ${j.warn ? `<p class="bp-warnline">${sf("waveform.path.ecg", 12)}Sustained CPU: ${esc(j.warn)}</p>` : ""}
        ${t ? `<div class="bp-dthread">${sf("waveform", 13, "accent")}<span class="txt"><b>${esc(t.name)}</b><span>Codex · Reported in progress</span></span>
          <button type="button" class="bp-btn small" data-action="codex" data-thread="${t.id}">Open in Codex</button></div>` : ""}
        ${j.id === "claude" ? `<div class="bp-dthread">${sf("sparkles", 13, "orange")}<span class="txt"><b>Organize the component library</b><span>Claude Code · Working</span></span>
          <button type="button" class="bp-btn small" data-action="claude" data-session="library">Open in Claude</button></div>` : ""}
        <dl class="bp-facts">
          ${fact("Started by", esc(j.origin))}
          ${fact("Resident", `${mb(j.memory)} including shared pages`)}
          ${folder ? fact("Folder", `<button type="button" class="bp-link" data-action="copy" data-text="${esc(folder)}" data-note="Copied the folder path.">${esc(folder)}</button>`) : ""}
          ${j.branch ? fact("Branch", esc(j.branch)) : ""}
          ${j.port ? fact("Ports", j.port) : ""}
          ${j.helpers ? fact("Helpers", j.helpers.map(([n, m]) => `${esc(n)} <span class="dim">${m} MB</span>`).join("<br>")) : ""}
        </dl>
        <div class="bp-disclosure"><button type="button" class="bp-dis" data-action="disclose" aria-expanded="false">${sf("chevron.right", 11, "chev")}Command</button>
          <pre>${esc(j.command)}</pre></div>
        ${j.port ? `<div class="bp-disclosure"><button type="button" class="bp-dis" data-action="disclose" aria-expanded="false">${sf("chevron.right", 11, "chev")}1 listening endpoints</button>
          <pre>${j.port === 5432 ? "127.0.0.1" : "localhost"}:${j.port}  TCP  PID ${j.pid}</pre></div>` : ""}
      </div>
      <footer class="bp-dfoot">
        ${site ? `<button type="button" class="bp-btn" data-action="site" data-site="${j.site}">${sf("macwindow", 13)}Preview</button>` : ""}
        ${j.lane === "Apps" ? `<button type="button" class="bp-btn" data-action="show-app">Show App</button>` : ""}
        ${j.locked && j.lane !== "Agent commands" ? `<span class="dim lockline">${sf("lock.fill", 11)}Inspect only</span>` : `<button type="button" class="bp-btn" data-action="copy" data-text="${esc(agentContext(j))}" data-note="Copied context for your agent.">Copy for Agent</button>`}
        <span class="grow"></span>
        ${j.restart ? `<button type="button" class="bp-btn" data-action="copy" data-text="cd ${esc(folder)} && ${esc(j.command)}" data-note="On your Mac, Restart opens Terminal in ${esc(j.project)}.">Restart</button>` : ""}
        ${!j.locked || j.lane === "Agent commands" ? (s.armed === j.id ? `<button type="button" class="bp-btn" data-action="cancel-arm">Cancel</button><button type="button" class="bp-btn red" data-action="stop" data-job="${j.id}">Stop?</button>` : `<button type="button" class="bp-btn" data-action="stop-arm" data-job="${j.id}">Stop</button>`) : ""}
      </footer>
    </div>`;
  }

  threadDetail(t) {
    const linked = t.jobs.map((id) => byId[id]).filter((j) => j && !this.state.stopped.has(j.id));
    return `<div class="bp-detail">
      <header class="bp-dhead">
        <button type="button" class="bp-back" data-action="back" aria-label="Back to Sessions" title="Back · Esc">${sf("chevron.left", 15)}</button>
        <span class="tile tile-codex"></span>
        <span class="txt"><b>${esc(t.name)}</b><span>Codex · ${String(threads.indexOf(t) + 1).padStart(6, "0")}</span></span>
        <button type="button" class="bp-icon" data-action="copy" data-text="codex://threads/${t.id}" data-note="Copied the Codex link." title="Copy Codex Link">${sf("link", 14)}</button>
        <button type="button" class="bp-icon" data-action="copy" data-text="${t.id}" data-note="Copied the thread ID." title="Copy Thread ID">${sf("doc.on.doc", 14)}</button>
      </header>
      <div class="bp-dbody thread">
        <div class="bp-tline">${sf(t.running ? "waveform" : "checkmark.bubble", 13, "accent")}<span class="accent">${t.running ? "Reported in progress" : "Completed"}</span><span class="grow"></span><span class="dim">${esc(t.updated)}</span></div>
        <div class="bp-tline">${sf("folder", 13, "accent")}<button type="button" class="bp-link" data-action="copy" data-text="/Users/demo/Projects/${esc(t.project)}" data-note="Copied the folder path.">/Users/demo/Projects/${esc(t.project)}</button></div>
        <hr>
        ${linked.length ? `<h4>Linked jobs&nbsp; ${linked.length}</h4>${linked.map((j) => `<div class="bp-linked">
          <button type="button" class="bp-rowmain" data-action="job" data-job="${j.id}"><span class="tile tile-${j.tile}"></span><span class="txt"><span class="h"><b>${esc(j.job)}</b><em>${esc(j.name)}</em></span><span class="s">${mb(j.memory)} · PID ${j.pid}</span></span></button>
          ${j.site ? `<button type="button" class="bp-btn small mono" data-action="site" data-site="${j.site}">${sf("macwindow", 12)}:${j.port}</button>` : ""}</div>`).join("")}<hr>` : ""}
        ${t.helpers.length ? `<h4>Linked helpers&nbsp; ${t.helpers.length}<span class="grow"></span><span class="dim">${t.helpers.reduce((a, h) => a + h[1], 0)} MB</span></h4>
          ${t.helpers.map(([n, m]) => `<div class="bp-disclosure"><button type="button" class="bp-dis" data-action="disclose" aria-expanded="false">${sf("chevron.right", 11, "chev")}${esc(n)}<span class="grow"></span>${m} MB</button><pre>${esc(n.toLowerCase())} · PID ${t.host + 1} · started by the Codex app server</pre></div>`).join("")}<hr>` : ""}
        ${t.host ? `<button type="button" class="bp-link host" data-action="job" data-job="codex">${sf("lock", 12)}Inspect shared host · PID ${t.host}</button><hr>` : ""}
        <h4>Conversation and subagents&nbsp; ${t.subagents.length}</h4>
        ${t.subagents.map(([n, role, status, current]) => `<div class="bp-sub">${sf("waveform", 12, t.running ? "accent" : "dim")}<b class="${current ? "" : "plain"}">${esc(n)}</b>${role ? `<span class="dim">${role}</span>` : ""}<span class="grow"></span><span class="dim">${status}</span>${current ? sf("checkmark", 13, "accent") : ""}</div>`).join("")}
      </div>
      <footer class="bp-dfoot"><span class="dim lockline">${sf("lock.fill", 11)}Inspect only</span><span class="grow"></span>
        <button type="button" class="bp-btn" data-action="codex" data-thread="${t.id}">${sf("arrow.up.right", 12)}Open in Codex</button></footer>
    </div>`;
  }

  confirmation(c) {
    const processesCount = c.targets.reduce((a, j) => a + 1 + (j.helpers?.length || 0), 0);
    return `<div class="bp-confirm" role="alertdialog" aria-label="${c.automatic ? "Auto Clean" : "Review selection"}">
      <h3>${sf(c.automatic ? "sparkles" : "checklist", 18)}${c.automatic ? "Auto Clean" : "Review selection"}</h3>
      <p>${c.automatic ? "These helpers lost their agent, stayed quiet for a minute and have no listeners. Bollard will check again before stopping them." : "Only the listed jobs and their subprocesses will receive a stop request."}</p>
      <hr><div class="list">${c.targets.map((j) => `<div class="t"><span class="tile tile-${j.tile}"></span><span class="txt"><b>${esc(j.name)}</b><span>${esc(j.job)} · PID ${j.pid}</span></span><span class="grow"></span><span>${mb(j.memory)}</span></div>`).join("")}</div><hr>
      <div class="bp-actions"><span class="dim">${processesCount} process${processesCount === 1 ? "" : "es"}</span><span class="grow"></span>
        <button type="button" class="bp-btn" data-action="back">Cancel</button><button type="button" class="bp-btn red prominent" data-action="confirm">Stop ${c.targets.length}</button></div>
    </div>`;
  }

  stop(ids) {
    const names = ids.map((id) => byId[id].name);
    for (const id of ids) { this.state.stopped.add(id); this.state.marked.delete(id) }
    this.state.armed = null;
    if (this.state.cover && (this.state.cover.type === "confirm" || ids.includes(this.state.cover.id))) this.closeCover();
    else this.render();
    this.notice(`Stopped ${names.join(", ")}. This sample didn’t touch your Mac.`);
    this.emit();
  }

  // MARK: Menus

  openMenu(items, anchor) {
    const menu = this.$(".bp-menu");
    this.menuItems = items;
    menu.innerHTML = menuItems(items, "menu-item");
    menu.hidden = false;
    dismissOnOutside(this, ".bp-menu");
    // Like a Mac menu, pointing at an item with a submenu opens it; pointing elsewhere closes it.
    menu.onpointerover = (e) => {
      const b = e.target.closest(".mi");
      if (!b || e.pointerType !== "mouse") return;
      if (items[Number(b.dataset.index)]?.submenu) this.openSubmenu(b); else this.closeSubmenu();
    };
    const box = this.root.getBoundingClientRect();
    const scale = box.width / this.root.offsetWidth;
    let x, y;
    if (anchor instanceof Element) {
      const r = anchor.getBoundingClientRect();
      x = (r.right - box.left) / scale; y = (r.bottom - box.top) / scale + 4;
      menu.style.left = "0px"; menu.style.top = "0px";
      x -= menu.offsetWidth;
    } else {
      x = (anchor.x - box.left) / scale; y = (anchor.y - box.top) / scale;
    }
    x = Math.max(8, Math.min(x, this.root.offsetWidth - menu.offsetWidth - 8));
    if (y + menu.offsetHeight > this.root.offsetHeight - 8) y = Math.max(8, (anchor instanceof Element ? (anchor.getBoundingClientRect().top - box.top) / scale - 4 : y) - menu.offsetHeight);
    menu.style.left = x + "px";
    menu.style.top = y + "px";
    menu.querySelector(".mi:not([disabled])")?.focus({ preventScroll: true });
    menu.onkeydown = (e) => {
      const list = [...menu.querySelectorAll(".mi:not([disabled])")];
      const i = list.indexOf(document.activeElement);
      if (e.key === "ArrowDown" || e.key === "ArrowUp") { e.preventDefault(); list[(i + (e.key === "ArrowDown" ? 1 : -1) + list.length) % list.length].focus() }
      else if (e.key === "ArrowRight" && items[Number(document.activeElement?.dataset.index)]?.submenu) { e.preventDefault(); this.openSubmenu(document.activeElement).querySelector(".mi:not([disabled])")?.focus() }
      else if (e.key === "Escape") { e.preventDefault(); e.stopPropagation(); this.closeMenu(); anchor instanceof Element && anchor.focus() }
      else if (e.key === "Tab") this.closeMenu();
    };
    this.menuAnchor = anchor;
  }
  openSubmenu(item) {
    const menu = this.$(".bp-menu");
    let sub = this.$(".bp-submenu");
    if (sub && !sub.hidden && sub.dataset.for === item.dataset.index) return sub;
    if (!sub) {
      sub = Object.assign(document.createElement("div"), { className: "bp-menu bp-submenu" });
      sub.setAttribute("role", "menu");
      menu.after(sub);
    }
    menu.querySelectorAll(".mi.open").forEach((b) => { b.classList.remove("open"); b.setAttribute("aria-expanded", "false") });
    item.classList.add("open");
    item.setAttribute("aria-expanded", "true");
    this.subItems = this.menuItems[Number(item.dataset.index)].submenu;
    sub.dataset.for = item.dataset.index;
    sub.innerHTML = menuItems(this.subItems, "submenu-item");
    sub.hidden = false;
    // Beside the menu, on whichever side has room, with its first item level with the parent.
    const room = this.root.offsetWidth;
    const right = menu.offsetLeft + menu.offsetWidth - 4;
    const x = right + sub.offsetWidth <= room - 8 ? right : Math.max(8, menu.offsetLeft - sub.offsetWidth + 4);
    const y = Math.min(menu.offsetTop + item.offsetTop - 5, this.root.offsetHeight - sub.offsetHeight - 8);
    sub.style.left = x + "px";
    sub.style.top = Math.max(8, y) + "px";
    sub.onkeydown = (e) => {
      const list = [...sub.querySelectorAll(".mi:not([disabled])")];
      const i = list.indexOf(document.activeElement);
      e.stopPropagation();
      if (e.key === "ArrowDown" || e.key === "ArrowUp") { e.preventDefault(); list[(i + (e.key === "ArrowDown" ? 1 : -1) + list.length) % list.length].focus() }
      else if (e.key === "ArrowLeft" || e.key === "Escape") { e.preventDefault(); this.closeSubmenu(); item.focus() }
      else if (e.key === "Tab") this.closeMenu();
    };
    return sub;
  }
  closeSubmenu() {
    const sub = this.$(".bp-submenu");
    if (sub) { sub.hidden = true; sub.innerHTML = "" }
    this.$(".bp-menu .mi.open")?.classList.remove("open");
  }
  closeMenu() { this.stopDismissing?.(); this.closeSubmenu(); const m = this.$(".bp-menu"); if (m && !m.hidden) { m.hidden = true; m.innerHTML = "" } }
  menuChoice({ index }) {
    const it = this.menuItems[Number(index)];
    if (it?.submenu) { this.openSubmenu(this.$(`.bp-menu [data-index="${index}"]`)).querySelector(".mi:not([disabled])")?.focus(); return }
    this.closeMenu();
    it?.run?.();
  }
  filterMenu(anchor) {
    const s = this.state;
    const origins = ["Codex", "Claude Code", "Terminal", "Finder", "macOS"].map((o) => [o, this.visibleJobs.filter((j) => j.origin === o).length]).filter(([, n]) => n);
    const items = [];
    if (s.page !== "previews") {
      items.push({ header: "Sort by" }, ...["Memory", "CPU", "Name"].map((k) => ({ title: k, checked: s.sort === k, run: () => this.set({ sort: k }) })), "-");
    }
    items.push({ header: "Started by" }, { title: "Everyone", checked: !s.filter, run: () => this.set({ filter: null }) },
      ...origins.map(([o, n]) => ({ title: `${o}  ${n}`, checked: s.filter === o, run: () => this.set({ filter: o }) })));
    this.openMenu(items, anchor);
  }
  // The app's ⋯ menu, item for item (Panel.swift, options).
  settingsMenu(anchor) {
    const s = this.state;
    const p = s.prefs;
    const pref = (key, title, say) => ({ title, checked: p[key], run: () => { p[key] = !p[key]; this.notice(say(p[key])) } });
    const servers = this.visibleJobs.filter((j) => j.lane === "Servers");
    const readouts = ["Servers", "Agent Sessions", "CPU", "Memory", "Network", "Load Average (1 min)"];
    this.openMenu([
      { title: `Bollard 4.1.1 · ${processes.length} processes in 9 ms`, disabled: true },
      { title: "Refresh", key: "⌘R", run: () => { this.tick(); this.notice("Refreshed the sample workspace.") } },
      { title: "Copy a Free Port", run: () => this.copy("5174", "Copied available port 5174.") },
      ...(["activity", "projects"].includes(s.page) && !(s.metric && s.byProcess) ? ["-",
        { title: "Review Shown Servers…", disabled: !servers.length, run: () => this.confirm(servers, false) },
        { title: "Force Quit Shown Servers…", disabled: !servers.length, run: () => this.confirm(servers, false) }] : []),
      "-", { header: "Show" },
      { title: "System Graphs", checked: s.stats, run: () => this.set({ stats: !s.stats }) },
      { title: "Recent Project Screenshots", checked: s.captures, run: () => this.set({ captures: !s.captures }) },
      pref("conversations", "Agent Conversation Details", (on) => `On your Mac, Bollard ${on ? "reads" : "stops reading"} agent conversation details.`),
      { title: "Menu Bar", submenu: readouts.map((name) => ({ title: name, checked: p.readouts.has(name), run: () => {
        if (p.readouts.has(name)) p.readouts.delete(name); else p.readouts.add(name);
        this.notice(`On your Mac, the menu bar ${p.readouts.has(name) ? "shows" : "hides"} ${name === "Servers" ? "the server count" : name}.`);
      } })) },
      { title: "Zoom", submenu: this.win?.enabled ? [
        { title: "Zoom In", key: "⌘+", disabled: !this.win.canZoom(1), run: () => this.win.zoom(1) },
        { title: "Zoom Out", key: "⌘−", disabled: !this.win.canZoom(-1), run: () => this.win.zoom(-1) },
        { title: "Actual Size", key: "⌘0", disabled: this.win.level === 1, run: () => this.win.zoom(0) },
      ] : [
        { title: "Zoom In", key: "⌘+", run: () => this.notice("On your Mac, ⌘+ makes the whole panel larger, up to 150%.") },
        { title: "Zoom Out", key: "⌘−", run: () => this.notice("On your Mac, ⌘− makes the whole panel smaller, down to 75%.") },
        { title: "Actual Size", key: "⌘0", disabled: true },
      ] },
      ...(this.customLayout() ? [{ title: "Reset Panel Size and Order", run: () => this.resetLayout() }] : []),
      "-",
      pref("notify", "Notify When Servers Start or Stop", (on) => on ? "On your Mac, Bollard notifies you when a server starts or stops." : "Bollard won’t notify you about servers."),
      pref("hotkey", "Global Shortcut ⌃⌥B", (on) => on ? "⌃⌥B opens Bollard from any app on your Mac." : "⌃⌥B no longer opens Bollard."),
      pref("login", "Launch at Login", (on) => on ? "Bollard opens when you log in to your Mac." : "Bollard won’t open at login."),
      pref("update", "Update Automatically", (on) => on ? "Bollard checks GitHub hourly and installs signed updates while it’s idle." : "Bollard won’t check for updates until you ask."),
      "-",
      { title: "Check for Updates…", run: () => this.notice("Bollard 4.1.1 is the latest version.") },
      { title: "Quit Bollard", key: "⌘Q", run: () => { this.resetSample(); this.notice("On your Mac, this quits Bollard. Here the sample starts over.") } },
    ], anchor);
  }
  customLayout() {
    return this.state.order.join() !== defaultOrder.join() || Object.keys(this.state.sections).length > 0 || !!this.win?.resized;
  }
  resetLayout() {
    this.setOrder(defaultOrder);
    this.placeTabs(true);
    this.flipSections(() => { this.state.sections = {} });
    this.win?.resetSize();
  }
  resetSample() {
    const s = this.state;
    s.stopped.clear(); s.pinned.clear(); s.marked.clear(); s.armed = null;
    if (s.cover) this.closeCover(); else this.render();
  }
  jobMenu(j, anchor) {
    const site = j.site && sites[j.site];
    const s = this.state;
    const items = [];
    if (site) items.push({ title: `Open localhost:${j.port}`, run: () => this.openSite(j.site, anchor instanceof Element ? anchor : null) }, { title: `Preview :${j.port} in WebKit`, run: () => this.openSite(j.site, anchor instanceof Element ? anchor : null) }, "-");
    if (j.thread) items.push({ title: "Open Conversation in Codex", run: () => this.openApp("codex", anchor, { thread: j.thread, threads }) }, "-");
    if (j.id === "claude") items.push({ title: "Open in Claude", run: () => this.openApp("claude", anchor, { session: "library" }) }, "-");
    items.push(
      { title: s.pinned.has(j.id) ? "Unpin" : "Pin to Top", run: () => this.act("pin", { job: j.id }) },
      { title: "Copy for Agent", run: () => this.copy(agentContext(j), "Copied context for your agent.") },
      { title: "Copy Command", run: () => this.copy(j.command, "Copied the command.") },
      { title: "Copy PID", run: () => this.copy(String(j.pid), `Copied PID ${j.pid}.`) });
    if (!j.locked) items.push("-", { title: j.lane === "Apps" ? "Quit" : "Stop", run: () => { this.state.armed = j.id; this.state.cover ? this.renderCover() : this.render() } });
    this.openMenu(items, anchor);
  }
  previewMenu({ id }, anchor) {
    const item = [...shared, ...live, { id: "possible-relay", owner: "relay" }].find((x) => x.id === id);
    const j = item.owner && byId[item.owner];
    const items = [];
    if (j && !item.image) items.push({ title: `Inspect ${j.name}`, run: () => this.openJob(j) });
    if (item.image) items.push({ title: "Open in Preview", run: () => this.openImage({ src: item.image, title: item.address }, anchor) }, { title: "Copy Path", run: () => this.copy("/Users/demo/Pictures/Screenshots/Orbit/" + item.address, "Copied the path.") });
    else {
      const site = item.site || j.site;
      items.push({ title: "Open in WebKit", run: () => this.openSite(site, anchor, { route: item.route, width: item.width }) },
        { title: "Open in Safari", run: () => this.openSite(site, anchor, { safari: true, route: item.route }) },
        { title: "Copy URL", run: () => this.copy(`http://${sites[site].host}${item.route || "/"}`, "Copied the URL.") });
    }
    if (id.startsWith("shared")) items.push("-", { title: "Remove from Previews", disabled: true });
    this.openMenu(items, anchor);
  }
  projectMenu({ project }, anchor) {
    const rows = this.visibleJobs.filter((j) => j.project === project && !j.locked);
    this.openMenu([
      { title: "Open in Finder", run: () => this.notice(`Opens /Users/demo/Projects/${project} in Finder on your Mac.`) },
      { title: "Copy Directory", run: () => this.copy(`/Users/demo/Projects/${project}`, "Copied the folder path.") },
      "-",
      { title: `Review ${rows.length} Jobs…`, disabled: !rows.length, run: () => this.confirm(rows, false) },
    ], anchor);
  }

  // MARK: Actions

  openPort(j, el) {
    if (j.site) this.openSite(j.site, el);
    else this.copy(String(j.port), `Copied port ${j.port}.`);
  }
  // Codex and Claude come forward over the page, on the thread Bollard linked.
  openApp(app, from, options) {
    this.closeMenu();
    this.dispatchEvent(new CustomEvent("open", { detail: { kind: "app", app, from: from instanceof Element ? from : null, ...options } }));
  }
  openSite(site, from, options = {}) {
    this.closeMenu();
    this.dispatchEvent(new CustomEvent("open", { detail: { kind: "site", site, from: from instanceof Element ? from : null, ...options } }));
  }
  openImage({ src, title }, from) {
    this.dispatchEvent(new CustomEvent("open", { detail: { kind: "image", images: [{ src, title }], from } }));
  }
  openGallery(index, from) {
    const c = captures[index];
    this.dispatchEvent(new CustomEvent("open", { detail: { kind: "image", project: c.project, images: c.files.map((src) => ({ src, title: src.split("/").pop().replace(".webp", ".png") })), from: from.querySelector(".shot") || from } }));
  }
  async copy(text, note) {
    try { await navigator.clipboard.writeText(text); this.notice(note || "Copied.") }
    catch { this.notice("Copy isn’t available here. Select the text instead.") }
  }
  notice(message) {
    const el = this.$(".bp-notice");
    el.innerHTML = `${sf("info.circle.fill", 13)}<span>${esc(message)}</span><button type="button" data-action="notice-close" aria-label="Dismiss">${sf("xmark.circle.fill", 13, "dim")}</button>`;
    el.classList.toggle("raised", !!this.state.cover);
    el.classList.add("visible");
    clearTimeout(this.noticeTimer);
    this.noticeTimer = setTimeout(() => el.classList.remove("visible"), 4000);
  }

  // MARK: Live readings

  startTicking() {
    this.visible = true;
    new IntersectionObserver(([e]) => { this.visible = e.isIntersecting }).observe(this.root);
    this.timer = setInterval(() => {
      if (!this.visible || document.hidden || reduced.matches) return;
      this.tick();
    }, 2000);
  }
  tick() {
    const n = ++this.state.tick;
    const pick = (series, base) => base[(n + series.length) % base.length];
    this.samples.cpu.push(Math.max(8, Math.min(80, pick(this.samples.cpu, cpuSeries) + (Math.random() * 8 - 4))));
    this.samples.memory.push(+(13.2 + Math.random() * 0.5).toFixed(2));
    this.samples.traffic.push(Math.max(1, pick(this.samples.traffic, traffic) * (0.7 + Math.random() * 0.6)));
    for (const k of ["cpu", "memory", "traffic"]) this.samples[k].shift();
    if (this.state.page !== "previews") this.renderVitals();
  }
}

// MARK: Helpers

let warmed;
function warmThumbnails() {
  warmed ??= [...new Set([...shared.map((p) => p.image), ...captures.map((c) => c.files[0])].filter(Boolean))].map((src) => {
    const image = new Image();
    image.src = src;
    image.decode().catch(() => {});
    return image;
  });
}
// Mirrors Workload.jobTitle: agents keep their session name, a job named after its kind keeps its own name.
function jobTitle(j) { return j.lane === "Agents" || j.job === j.kind ? j.name : j.job }
function compact(bytes) {
  if (bytes >= 1e6) return (bytes / 1e6).toFixed(1).replace(/\.0$/, "") + "M";
  if (bytes >= 1e3) return Math.round(bytes / 1e3) + "K";
  return Math.round(bytes) + "";
}
// Graph sizes are read once per resize and the SVG is built once; later ticks only move its points.
let traceSizes = new WeakMap();
function trace(svg, values, floor) {
  let size = traceSizes.get(svg);
  if (!size) {
    size = [svg.clientWidth || svg.getBoundingClientRect().width, svg.clientHeight || 22];
    if (size[0]) traceSizes.set(svg, size);
  }
  const [w, h] = size;
  if (!w || !values.length) return;
  const top = Math.max(floor, ...values);
  const right = w - 3;
  const spacing = (right - 1) / Math.max(1, values.length - 1);
  const pts = values.map((v, i) => [right - (values.length - 1 - i) * spacing, 3 + (h - 7) * (1 - Math.min(1, Math.max(v, 0) / top))]);
  const line = pts.map(([x, y], i) => `${i ? "L" : "M"}${x.toFixed(1)} ${y.toFixed(1)}`).join("");
  const [ex, ey] = pts.at(-1);
  if (!svg.firstChild) {
    const id = "g" + Math.random().toString(36).slice(2, 8);
    svg.innerHTML = `<defs><linearGradient id="${id}" x1="0" y1="0" x2="0" y2="1"><stop offset="0" stop-color="currentColor" stop-opacity=".35"/><stop offset="1" stop-color="currentColor" stop-opacity="0"/></linearGradient></defs>
      <path fill="url(#${id})"/><path fill="none" stroke="currentColor" stroke-width="1.5" stroke-linecap="round" stroke-linejoin="round"/><circle r="2.2" fill="currentColor"/>`;
  }
  const [area, stroke] = svg.querySelectorAll("path");
  const dot = svg.querySelector("circle");
  svg.setAttribute("viewBox", `0 0 ${w} ${h}`);
  area.setAttribute("d", `${line}L${ex.toFixed(1)} ${h}L${pts[0][0].toFixed(1)} ${h}Z`);
  stroke.setAttribute("d", line);
  dot.setAttribute("cx", ex.toFixed(1));
  dot.setAttribute("cy", ey.toFixed(1));
}
// A Mac menu closes on a click anywhere else, including inside a page frame or another window, and
// that click does nothing more. owner.stopDismissing undoes this; its closeMenu must call it.
// Frames stop taking the pointer meanwhile: Firefox tells the page nothing about a click in one.
function dismissOnOutside(owner, menus) {
  owner.stopDismissing?.();
  document.documentElement.classList.add("bp-menu-open");
  const dismiss = (e) => {
    if (e.type === "pointerdown" && e.target.closest?.(menus)) return;
    owner.closeMenu();
    if (e.type !== "pointerdown") return;
    e.stopPropagation();
    // The press may end without a click (in a frame, or a scroll), so the next press or key disarms it.
    const swallow = (c) => { c.preventDefault(); c.stopPropagation(); disarm() };
    const disarm = () => {
      removeEventListener("click", swallow, true);
      removeEventListener("pointerdown", disarm, true);
      removeEventListener("keydown", disarm, true);
    };
    addEventListener("click", swallow, true);
    addEventListener("pointerdown", disarm, true);
    addEventListener("keydown", disarm, true);
  };
  addEventListener("pointerdown", dismiss, true);
  addEventListener("blur", dismiss);
  owner.stopDismissing = () => {
    removeEventListener("pointerdown", dismiss, true);
    removeEventListener("blur", dismiss);
    document.documentElement.classList.remove("bp-menu-open");
    owner.stopDismissing = null;
  };
}
// A selector for a control by its data attributes, which survive the panel's redraws.
function controlKey(node) {
  const control = node?.closest?.("[data-action]");
  return control ? Object.entries(control.dataset).map(([k, v]) => `[data-${k.replace(/[A-Z]/g, (c) => "-" + c.toLowerCase())}="${CSS.escape(v)}"]`).join("") : null;
}
function menuItems(items, action) {
  return items.map((it, i) => it === "-" ? `<hr>` : it.header ? `<div class="mh">${esc(it.header)}</div>` :
    `<button type="button" role="menuitem" class="mi" data-action="${action}" data-index="${i}" ${it.disabled ? "disabled" : ""} ${it.submenu ? `aria-haspopup="menu" aria-expanded="false"` : ""}>
      <span class="ck">${it.checked ? sf("checkmark", 11) : ""}</span><span>${esc(it.title)}</span>${it.key ? `<kbd>${it.key}</kbd>` : ""}${it.submenu ? sf("chevron.right", 10, "dim") : ""}</button>`).join("");
}
function agentContext(j) {
  return `Bollard job: ${j.name}\nKind: ${j.kind}\nPID: ${j.pid}\nStarted by: ${j.origin}\nFolder: /Users/demo/Projects/${j.project}\n${j.port ? `URL: http://localhost:${j.port}\n` : ""}Command: ${j.command}`;
}

window.BollardPanel = Panel;
window.BollardMotion = { spring, snappy };
window.BollardSites = sites;
window.BollardDismiss = dismissOnOutside;
window.BollardControlKey = controlKey;
})();
