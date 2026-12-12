"use strict";

const select = (query) => document.querySelector(query);
const all = (query) => [...document.querySelectorAll(query)];
const reduced = window.matchMedia("(prefers-reduced-motion: reduce)");
const tour = select("#tour");
const views = all(".chapters [data-view]");
const inline = select(".app-shot");
const tourFrame = select(".hotspots");
const chapters = {
  activity: "Which job took port 5173? Select Atlas Studio to open the sample site, or choose the CPU graph to see individual processes.",
  previews: "Open Atlas Studio, or try the mobile layout an agent shared from a headless run. On your Mac, you can open either in WebKit or Safari.",
  sessions: "Select “Build the photo gallery” to see the Vite server, Playwright helper and subagent attached to that conversation.",
  projects: "Group work by checkout, even with multiple branches open. Try Atlas Studio to see what’s running on the gallery branch.",
  review: "A busy Python script deserves a look. A quiet helper left by an agent may qualify for cleanup. Try Auto Clean to review the difference.",
  conversation: "One Codex conversation, one Vite server, one Playwright helper. A subagent is still optimizing thumbnails. Open the linked site on port 5173.",
  cpu: "The thumbnail script is using 63% of a CPU core. Process readings are read-only. Choose Workloads to go back to grouped jobs.",
  memory: "See resident memory by process. In Workloads, Bollard shows the physical footprint of each group. Those measurements can differ.",
};
const sections = { conversation: "sessions", cpu: "activity", memory: "activity" };
const imageDescriptions = {
  activity: "Activity shows Atlas Studio on port 5173, launched by Codex from the gallery branch.",
  previews: "Previews shows a shared gallery route and local sites open in Safari, WebKit and Chrome.",
  sessions: "Sessions shows two active Codex conversations, a Claude Code session and a shared host.",
  projects: "Projects groups Vite and a Python job under Atlas Studio on the gallery branch.",
  review: "Review lists one abandoned 114 MB helper separately from two jobs worth inspecting.",
  conversation: "The gallery conversation owns Vite, a Playwright helper and a thumbnail subagent.",
  cpu: "Read-only CPU measurements show a Python process using 63% of one core.",
  memory: "Read-only memory measurements show the most memory-intensive processes first.",
};
let current = "activity";
let light = false;
let trigger;
let previousURL;
let shareTimer;

function urlForView() {
  const url = new URL(location.href);
  url.hash = "tour";
  url.searchParams.set("view", current);
  if (light) url.searchParams.set("appearance", "light");
  else url.searchParams.delete("appearance");
  return url;
}
function replaceURL(url) {
  history.replaceState(history.state, "", url);
}
function activeIndex() {
  return views.findIndex(tab => tab.dataset.view === (sections[current] || current));
}
function tabOrientation() {
  const tabs = select(".chapters");
  tabs.setAttribute("aria-orientation", getComputedStyle(tabs).flexDirection === "column" && getComputedStyle(tabs).display === "flex" ? "vertical" : "horizontal");
}
function viewExists(name) {
  return typeof name === "string" && Object.hasOwn(chapters, name);
}
function selectTab(index, focus) {
  const next = (index + views.length) % views.length;
  changeView(views[next].dataset.view, focus);
}
function tabButtons(inTour) {
  const container = (inTour ? tourFrame : inline).querySelector(".tabs");
  return views.map((tab, index) => {
    const button = document.createElement("button");
    button.type = "button";
    button.title = tab.textContent;
    button.setAttribute("aria-label", tab.textContent);
    button.addEventListener("click", () => selectTab(index, inTour));
    container.append(button);
    return button;
  });
}
const inlineTabs = tabButtons(false);
const imageTabs = tabButtons(true);

function openExample(name) {
  trigger = null;
  if (tour.open) {
    // Restore the pre-tour URL before moving to the example.
    replaceURL(previousURL);
    tour.close();
  }
  const clean = name === "cleanup";
  const target = clean ? review : select('[data-size="' + name + '"]');
  if (clean) setReview(1);
  else target.click();
  const section = select(clean ? "#cleanup" : "#atlas");
  const url = new URL(location.href);
  url.hash = section.id;
  history.pushState(history.state, "", url);
  section.scrollIntoView({ block: "center" });
  target.focus({ preventScroll: true });
}

// All hit areas belong to the illustrated sample workspace. Nothing connects to localhost.
const actions = {
  activity: [["atlas", "Open Atlas Studio on port 5173", "desktop"], ["cpu", "See CPU by process", "cpu"], ["memory", "See memory by process", "memory"]],
  previews: [["gallery", "Open the saved gallery in phone view", "phone"], ["studio", "Open Atlas Studio on port 5173", "desktop"]],
  sessions: [["thread", "Inspect Build the photo gallery", "conversation"], ["session-port", "Open the linked site on port 5173", "desktop"]],
  projects: [["project", "Preview Atlas Studio on the gallery branch", "desktop"]],
  review: [["clean", "Try Auto Clean with the sample helper", "cleanup"], ["spare-job", "Review the abandoned Sketchpad helper", "cleanup"]],
  conversation: [["back", "Back to Sessions", "sessions"], ["linked", "Open the Vite server on port 5173", "desktop"]],
  cpu: [["jobs", "Return to workloads", "activity"], ["cpu", "Close the CPU graph", "activity"], ["memory", "See memory by process", "memory"]],
  memory: [["jobs", "Return to workloads", "activity"], ["cpu", "See CPU by process", "cpu"], ["memory", "Close the memory graph", "activity"]],
};
function updateTargets(frame) {
  const targets = frame.querySelector(".targets");
  const wasFocused = targets.contains(document.activeElement);
  targets.replaceChildren();
  for (const [region, label, action] of actions[current]) {
    const button = document.createElement("button");
    button.className = region;
    button.type = "button";
    button.title = label;
    button.setAttribute("aria-label", label);
    button.addEventListener("click", () => {
      if (viewExists(action)) changeView(action, false);
      else openExample(action);
    });
    targets.append(button);
  }
  if (wasFocused) targets.firstElementChild.focus({ preventScroll: true });
}
function changeView(name, focus = false) {
  current = viewExists(name) ? name : "activity";
  const active = activeIndex();
  inline.dataset.view = current;
  const detail = current === "conversation";
  views.forEach((tab, i) => {
    const selected = i === active;
    tab.tabIndex = selected ? 0 : -1;
    tab.setAttribute("aria-selected", selected);
    inlineTabs[i].tabIndex = selected ? 0 : -1;
    inlineTabs[i].setAttribute("aria-pressed", selected);
    imageTabs[i].tabIndex = -1;
  });
  for (const frame of [inline, tourFrame]) {
    frame.querySelector(".tabs").hidden = detail;
    updateTargets(frame);
  }
  select("#tour-view").setAttribute("aria-labelledby", views[active].id);
  select(".tour-copy").textContent = chapters[current];
  select("#inline-caption").textContent = chapters[current];
  select(".appearance").setAttribute("aria-pressed", light);
  select(".tour-actions output").hidden = true;
  const source = "/assets/" + current + (light ? "-light" : "") + ".webp";
  for (const img of [select("#inline-image"), select("#tour-image")]) {
    img.alt = "Bollard 4.0 with sample projects. " + imageDescriptions[current];
    if (img.getAttribute("src") === source) continue;
    img.src = source;
    if (!reduced.matches && (img.id === "tour-image") === tour.open) {
      img.animate([{ opacity: 0.65 }, { opacity: 1 }], { duration: 185, easing: "ease-out" });
    }
  }
  if (tour.open) replaceURL(urlForView());
  if (focus) (tour.open ? views[active] : inlineTabs[active]).focus({ preventScroll: true });
}

function showTour(name) {
  if (!tour.open) {
    previousURL = new URL(location.href);
    if (previousURL.hash === "#tour") {
      previousURL.hash = "";
      previousURL.searchParams.delete("view");
      previousURL.searchParams.delete("appearance");
    }
    tour.showModal();
    tabOrientation();
  }
  changeView(name || current, true);
  tour.scrollTop = 0;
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

function shortcuts(event) {
  if (event.altKey || event.ctrlKey || event.metaKey || event.shiftKey) return;
  const active = activeIndex();
  const keys = { ArrowRight: active + 1, ArrowLeft: active - 1, Home: 0, End: views.length - 1 };
  if (tour.open) Object.assign(keys, { ArrowDown: active + 1, ArrowUp: active - 1 });
  const n = /^[1-5]$/.test(event.key) ? Number(event.key) - 1 : keys[event.key];
  if (Number.isInteger(n)) {
    event.preventDefault();
    selectTab(n, true);
  } else if (event.key === "Escape" && sections[current]) {
    event.preventDefault();
    changeView(sections[current], true);
  }
}
function swipe(element) {
  let start;
  element.addEventListener("touchstart", (event) => {
    start = event.touches.length === 1 ? event.touches[0] : null;
  }, { passive: true });
  element.addEventListener("touchend", (event) => {
    if (!start) return;
    const x = event.changedTouches[0].clientX - start.clientX;
    const y = event.changedTouches[0].clientY - start.clientY;
    if (Math.abs(x) > 40 && Math.abs(x) > Math.abs(y) * 1.5) selectTab(activeIndex() - Math.sign(x), false);
    start = null;
  }, { passive: true });
}
swipe(inline);
swipe(select(".tour-frame"));
inline.addEventListener("keydown", shortcuts);
tour.addEventListener("keydown", shortcuts);

select(".appearance").addEventListener("click", () => {
  light = !light;
  changeView(current);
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
  if (location.hash === "#tour") replaceURL(previousURL);
  trigger?.focus({ preventScroll: true });
});
function followLink() {
  if (location.hash === "#tour") {
    const params = new URLSearchParams(location.search);
    light = params.get("appearance") === "light";
    showTour(params.get("view"));
  } else if (tour.open) {
    tour.close();
  }
}
changeView(current);
followLink();
window.addEventListener("hashchange", followLink);
window.addEventListener("resize", () => { if (tour.open) tabOrientation() });

for (const button of all("[data-size]")) {
  button.addEventListener("click", () => {
    select(".mini-window").classList.toggle("phone", button.dataset.size === "phone");
    for (const option of all("[data-size]")) option.setAttribute("aria-pressed", String(option === button));
  });
}

const traces = {
  python: ["Project · gallery branch", "Atlas Studio", "Codex conversation", "Build the photo gallery", "Subagent · Optimize thumbnails", "thumbnails.py", "348 MB"],
  node: ["Project · gallery branch", "Atlas Studio", "Codex conversation", "Build the photo gallery", "Local server · port 5173", "Vite dev", "486 MB"],
  claude: ["Project", "Notebook", "Claude Code session", "Organize the component library", "Agent · 2 helpers", "Claude Code", "312 MB"],
};
// Sample CPU history per process, percent of one core, oldest first
const cpuHistory = {
  python: [6, 8, 7, 22, 41, 48, 55, 52, 58, 61, 57, 63, 66, 59, 64, 71, 62, 65, 60, 64, 67, 61, 63, 63],
  node: [3, 4, 12, 5, 3, 4, 14, 6, 4, 3, 9, 5, 4, 3, 11, 6, 4, 5, 13, 7, 4, 6, 10, 8],
  claude: [2, 3, 2, 9, 4, 2, 3, 2, 12, 6, 3, 2, 4, 3, 2, 8, 3, 2, 5, 3, 7, 4, 3, 5],
};
function drawSpark(name) {
  const values = cpuHistory[name];
  const points = values.map((v, i) => [(i * 320 / (values.length - 1)).toFixed(1), (70 - v / 100 * 64).toFixed(1)]);
  const line = "M" + points.map(p => p.join(" ")).join("L");
  select(".spark .line").setAttribute("d", line);
  select(".spark .area").setAttribute("d", line + "L320 72L0 72Z");
  select("#spark-peak").textContent = "Peak " + Math.max(...values) + "%";
}
drawSpark("python");
for (const button of all("[data-process]")) {
  button.addEventListener("click", () => {
    if (button.getAttribute("aria-pressed") === "true") return;
    for (const option of all("[data-process]")) option.setAttribute("aria-pressed", String(option === button));
    const data = [...traces[button.dataset.process], button.querySelector("small").textContent];
    drawSpark(button.dataset.process);
    const fields = ["#checkout", "#project-name", "#provider", "#conversation", "#process-owner", "#program", ".trace-memory", "#trace-cpu"];
    fields.forEach((field, index) => {
      const el = select(field);
      if (el.textContent === data[index]) return;
      el.textContent = data[index];
      if (!reduced.matches) el.animate([{ opacity: 0.3 }, { opacity: 1 }], { duration: 210, easing: "ease-out" });
    });
    const link = select(".night-layout .text-link");
    link.dataset.tour = button.dataset.process === "claude" ? "sessions" : "conversation";
    link.setAttribute("href", "?view=" + link.dataset.tour + "#tour");
  });
}

const cleanup = select(".work-list");
const review = select(".review");
function setReview(phase) {
  cleanup.classList.toggle("confirm", phase === 1);
  cleanup.classList.toggle("complete", phase === 2);
  select(".reset").hidden = phase !== 1;
  select(".spare").setAttribute("aria-hidden", String(phase === 2));
  select("#cleanup-state").textContent = [
    "1 helper ready", "Stop the Sketchpad helper?", "Helper stopped. Site still live.",
  ][phase];
  review.textContent = ["Auto Clean…", "Stop helper", "Try again"][phase];
}
review.addEventListener("click", () => {
  setReview(cleanup.classList.contains("confirm") ? 2 : cleanup.classList.contains("complete") ? 0 : 1);
});
select(".reset").addEventListener("click", () => {
  setReview(0);
  review.focus({ preventScroll: true });
});

const examples = {
  owner: ["bollard :5173", select("#result").innerHTML],
  free: ["bollard --free-port 5173", "5174"],
  agent: [
    "claude mcp add -s user bollard -- /Applications/Bollard.app/Contents/MacOS/Bollard --mcp",
    "Adds the local Bollard tools to Claude Code.",
  ],
};
for (const button of all("[data-example]")) {
  button.addEventListener("click", () => {
    for (const option of all("[data-example]")) option.setAttribute("aria-pressed", String(option === button));
    const [command, result] = examples[button.dataset.example];
    select("#command").textContent = command;
    const output = select("#result");
    if (button.dataset.example === "owner") output.innerHTML = result;
    else output.textContent = result;
    output.dataset.example = button.dataset.example;
  });
}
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
