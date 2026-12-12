"use strict";
// The preview window Bollard opens for a local site or a screenshot, as a contained page window.
// It grows out of whatever was clicked and folds back into it, so returning to the panel is one step.

(() => {
const reduced = matchMedia("(prefers-reduced-motion: reduce)");
const narrow = matchMedia("(max-width: 700px), (max-height: 500px)");
const coarse = matchMedia("(pointer: coarse)");
// A screen this short gets a full-screen window. Taller ones keep the floating window and its Back to Bollard button.
const short = matchMedia("(max-height: 500px)");
const sf = (name, size, cls = "") => `<i class="sf sf-${name.replaceAll(".", "-")} ${cls}" style="font-size:${size}px" aria-hidden="true"></i>`;
const esc = (v) => String(v).replace(/[&<>"']/g, (c) => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;" })[c]);
const widths = { full: ["Desktop", "desktopcomputer", "⌘1"], tablet: ["Tablet · 820", "ipad", "⌘2"], phone: ["Phone · 390", "iphone", "⌘3"] };
const spring = "cubic-bezier(.2,.9,.22,1)";

class Viewer {
  constructor() {
    const d = document.createElement("dialog");
    d.className = "pv";
    d.innerHTML = `
      <div class="pv-window" role="document" tabindex="-1">
        <div class="pv-toolbar">
          <div class="pv-lights"><button type="button" class="close" data-pv="close" aria-label="Close and return to Bollard" title="Close · Esc"></button><i></i><i></i></div>
          <button type="button" class="pv-home" data-pv="close" aria-label="Back to Bollard">${sf("chevron.left", 15)}<span>Bollard</span></button>
          <div class="pv-nav pv-site">
            <div class="pv-pill"><button type="button" data-pv="back" aria-label="Back" title="Back · ⌘[">${sf("chevron.left", 14)}</button><button type="button" data-pv="forward" aria-label="Forward" title="Forward · ⌘]">${sf("chevron.right", 14)}</button></div>
            <button type="button" class="pv-solo" data-pv="reload" aria-label="Reload" title="Reload · ⌘R">${sf("arrow.clockwise", 13)}</button>
          </div>
          <form class="pv-address pv-site" role="search"><input aria-label="Address" spellcheck="false" autocomplete="off" title="Enter a route on this site (⌘L)"></form>
          <div class="pv-title pv-image"><b></b><span></span></div>
          <div class="pv-pill pv-site pv-tools">
            <button type="button" data-pv="width" aria-label="Preview width" title="Preview width" aria-haspopup="menu">${sf("desktopcomputer", 14)}</button>
            <button type="button" data-pv="pin" aria-label="Keep on Top" title="Keep on Top" aria-pressed="false">${sf("pin", 13)}</button>
            <button type="button" data-pv="safari" aria-label="Open in Safari" title="Open in Safari · ⌘O">${sf("safari", 14)}</button>
            <button type="button" data-pv="more" aria-label="More" title="More" aria-haspopup="menu">${sf("ellipsis", 14)}</button>
          </div>
        </div>
        <div class="pv-gallery pv-image">
          <button type="button" data-pv="newer" aria-label="Newer screenshot" title="Newer screenshot">${sf("chevron.left", 13)}</button>
          <span class="pv-count"></span>
          <button type="button" data-pv="older" aria-label="Older screenshot" title="Older screenshot">${sf("chevron.right", 13)}</button>
          <span class="pv-file"></span>
          <button type="button" class="pv-follow" data-pv="follow" aria-pressed="false"></button>
          <button type="button" data-pv="zoom" aria-label="Enlarge" title="Enlarge">${sf("plus.magnifyingglass", 14)}</button>
          <button type="button" data-pv="finder" aria-label="Show in Finder" title="Show in Finder">${sf("folder", 14)}</button>
          <button type="button" class="pv-open" data-pv="open-preview" title="Open in Preview · ⌘O">${sf("arrow.up.right.square", 13)}<span>Preview</span></button>
        </div>
        <div class="pv-stage">
          <div class="pv-frame"><iframe title="Sample site" sandbox="allow-scripts" referrerpolicy="no-referrer" loading="eager"></iframe><div class="pv-loading" aria-hidden="true"></div></div>
          <figure class="pv-photo"></figure>
          <div class="pv-thumbs"></div>
        </div>
        <div class="pv-app"></div>
        <div class="pv-menu" role="menu" hidden></div>
        <div class="pv-toast" role="status" aria-live="polite"></div>
      </div>
      <button type="button" class="pv-return" data-pv="close"><img src="/assets/mark.svg" alt="" width="22" height="22"><span>Back to Bollard</span><kbd>esc</kbd></button>`;
    document.body.append(d);
    this.d = d;
    this.win = d.querySelector(".pv-window");
    this.frame = d.querySelector("iframe");
    this.input = d.querySelector(".pv-address input");
    this.history = [];
    this.index = -1;
    d.addEventListener("click", (e) => {
      const b = e.target.closest("[data-pv]");
      if (b) { e.preventDefault(); this.act(b.dataset.pv, b); return }
      if (!e.target.closest(".pv-menu")) this.closeMenu();
      if (e.target === d) this.close();
    });
    d.addEventListener("cancel", (e) => { e.preventDefault(); if (!this.closeMenu()) this.close() });
    d.addEventListener("keydown", (e) => this.keys(e));
    d.querySelector(".pv-address").addEventListener("submit", (e) => { e.preventDefault(); this.goTo(this.input.value); this.input.blur() });
    this.input.addEventListener("focus", () => this.input.select());
    this.frame.addEventListener("load", () => this.win.classList.add("loaded"));
    window.addEventListener("message", (e) => {
      if (e.source !== this.frame.contentWindow) return;
      if (e.data?.type === "bollard-route") this.observe(e.data.path);
      // Escape pressed inside the site never reaches the dialog, so the site forwards it.
      else if (e.data?.type === "bollard-escape" && !this.closeMenu()) this.close();
    });
    window.addEventListener("popstate", () => {
      if (this.d.open && !history.state?.bollardPreview) this.close({ fromHistory: true });
      // WebKit and Firefox drop focus when the step back lands, so return it once more.
      if (this.stepping) { this.stepping = false; requestAnimationFrame(() => this.refocus?.()) }
    });
  }

  // MARK: Open and close

  open(detail, panelRoot) {
    if (this.d.open) this.close({ instant: true });
    this.detail = detail;
    this.panel = panelRoot;
    this.source = detail.from && detail.from.isConnected ? detail.from : panelRoot;
    // The panel may redraw the source while the window is open, so remember how to find it again.
    this.sourceKey = window.BollardControlKey(this.source);
    const image = detail.kind === "image";
    const app = detail.kind === "app";
    this.d.classList.toggle("image", image);
    this.d.classList.toggle("app", app);
    this.win.classList.remove("loaded");
    this.closeMenu();
    if (app) this.showApp(detail);
    else if (image) this.showImages(detail);
    else this.showSite(detail);
    this.d.showModal();
    if (app) this.fit();
    history.pushState({ ...history.state, bollardPreview: true }, "");
    // Touch has no keyboard to steer, so focus rests on the window instead of ringing a button.
    (coarse.matches ? this.win : this.d.querySelector(app ? ".ax-lights .close" : image ? "[data-pv=zoom]" : narrow.matches ? (short.matches ? ".pv-home" : ".pv-return") : "[data-pv=reload]")).focus({ preventScroll: true });
    this.animateIn();
    if (detail.safari) this.toast("On your Mac, this opens in Safari. Here it stays in the sample window.");
  }
  close({ fromHistory = false, instant = false } = {}) {
    if (!this.d.open || this.closing) return;
    this.closeMenu();
    if (!fromHistory && history.state?.bollardPreview) { this.stepping = true; history.back() }
    const finish = () => {
      this.closing = false;
      this.d.close();
      this.d.classList.remove("shown");
      this.load(null);
      removeEventListener("resize", this.fit);
      this.d.querySelector(".pv-app").innerHTML = "";
      this.panel?.classList.remove("receded");
      // A tap never focused the source, so returning focus there would only ring it. WebKit and
      // Firefox restore focus after a modal dialog closes, to the source as it was, so wait a frame.
      // The step back can land late, so only pick up focus that was dropped, never focus moved on since.
      this.refocus = () => {
        const held = document.activeElement;
        if (coarse.matches || this.d.open || (held && held !== document.body && !this.d.contains(held))) return;
        const source = this.liveSource();
        (source?.closest("button, [tabindex]") || source)?.focus?.({ preventScroll: true });
      };
      requestAnimationFrame(this.refocus);
    };
    if (instant || reduced.matches) { finish(); return }
    this.closing = true;
    this.d.classList.remove("shown");
    this.panel?.classList.remove("receded");
    // Land on where the source sat before the panel receded, so the window and panel settle together.
    this.source = this.liveSource();
    const from = this.source ? this.fromRect : null;
    const to = this.win.getBoundingClientRect();
    const anim = this.win.animate(from ? [
      { transform: "none", opacity: 1 },
      { opacity: 1, offset: 0.65 },
      { transform: this.flip(from, to), opacity: 0 },
    ] : [{ transform: "none", opacity: 1 }, { transform: "scale(.96)", opacity: 0 }], { duration: 300, easing: spring });
    anim.onfinish = finish;
  }
  liveSource() {
    if (this.source?.isConnected) return this.source;
    if (!this.sourceKey) return null;
    // An open inspector covers the list, which can hold the same control, so look there first.
    return this.panel?.querySelector(`.bp-cover:not([hidden]) ${this.sourceKey}`) || this.panel?.querySelector(this.sourceKey);
  }
  sourceRect() {
    const s = this.source;
    if (!s?.isConnected) return null;
    const r = s.getBoundingClientRect();
    if (r.width < 2 || r.bottom < 0 || r.top > innerHeight) return null;
    return r;
  }
  flip(from, to) {
    const sx = from.width / to.width;
    const sy = from.height / to.height;
    return `translate(${from.left - to.left}px, ${from.top - to.top}px) scale(${sx}, ${sy})`;
  }
  animateIn() {
    const from = this.sourceRect();
    this.fromRect = from;
    this.panel?.classList.add("receded");
    requestAnimationFrame(() => this.d.classList.add("shown"));
    if (reduced.matches) return;
    const to = this.win.getBoundingClientRect();
    if (!from) { this.win.animate([{ transform: "scale(.96)", opacity: 0 }, { transform: "none", opacity: 1 }], { duration: 300, easing: spring }); return }
    this.win.animate([
      { transform: this.flip(from, to), opacity: 0 },
      { opacity: 1, offset: 0.28 },
      { transform: "none", opacity: 1 },
    ], { duration: 440, easing: spring });
  }

  // MARK: Apps

  // The app's window keeps its own proportions and scales to fit, like a screenshot of it. Where that
  // would be too small to read, it folds its sidebar away and narrows, as both apps do themselves.
  showApp(detail) {
    const holder = this.d.querySelector(".pv-app");
    holder.innerHTML = window.BollardApps[detail.app](detail);
    const ax = holder.firstElementChild;
    const style = getComputedStyle(ax);
    const full = [Number(style.getPropertyValue("--w")), Number(style.getPropertyValue("--h"))];
    this.fit ??= () => {
      const view = this.d.querySelector(".ax");
      if (!view) return;
      const [w, h] = view.full;
      const room = [innerWidth - (narrow.matches ? 24 : 64), innerHeight - (short.matches ? 24 : narrow.matches ? 120 : 140)];
      // Whole while it reads at 60% or more; past that, a narrower window at about 72% fills the room.
      let k = Math.min(1, room[0] / w, room[1] / h);
      let [width, height] = [w, h];
      if (k < .6) {
        width = Math.min(w, Math.max(520, room[0] / .72));
        k = Math.min(1, room[0] / width);
        height = room[1] / k;
      }
      view.classList.toggle("narrow", width < 900);
      view.style.setProperty("--w", width);
      view.style.setProperty("--h", height);
      view.style.setProperty("--k", k);
      this.win.style.setProperty("--aw", width * k);
      this.win.style.setProperty("--ah", height * k);
      // Like both apps, keep the newest messages in view when the thread is taller than the window.
      for (const thread of view.querySelectorAll(".cx-thread, .cl-thread")) thread.scrollTop = thread.scrollHeight;
    };
    ax.full = full;
    this.fit();
    addEventListener("resize", this.fit);
  }

  // MARK: Sites

  showSite(detail) {
    const site = window.BollardSites[detail.site];
    this.site = site;
    this.d.setAttribute("aria-label", `${site.name} — Bollard preview`);
    this.frame.title = `${site.name} sample site`;
    this.history = [];
    this.index = -1;
    this.setWidth(detail.width || "full", false);
    this.setPin(false);
    this.navigate(detail.route || "/");
  }
  navigate(path, record = true) {
    path = "/" + String(path || "/").replace(/^\/+/, "");
    if (record) { this.history = this.history.slice(0, this.index + 1).concat(path); this.index = this.history.length - 1 }
    this.input.value = this.site.host + (path === "/" ? "" : path);
    this.win.classList.remove("loaded");
    if (this.loaded === this.site.path) this.frame.contentWindow.postMessage({ type: "bollard-go", path }, "*");
    else this.load(this.site.path + "#" + path);
    this.updateNav();
  }
  // A fresh frame per site keeps its pages out of the tab's history: Back only ever closes the window.
  load(url) {
    const frame = this.frame.cloneNode();
    frame.removeAttribute("src");
    if (url) frame.src = url;
    frame.addEventListener("load", () => this.win.classList.add("loaded"));
    this.frame.replaceWith(frame);
    this.frame = frame;
    this.loaded = url ? this.site.path : null;
  }
  observe(path) {
    path = "/" + String(path || "/").replace(/^#?\/*/, "");
    this.win.classList.add("loaded");
    if (this.history[this.index] === path) return;
    this.history = this.history.slice(0, this.index + 1).concat(path);
    this.index = this.history.length - 1;
    if (document.activeElement !== this.input) this.input.value = this.site.host + (path === "/" ? "" : path);
    this.updateNav();
  }
  goTo(value) {
    const text = value.trim().replace(/^https?:\/\//, "");
    const host = this.site.host;
    let path = text.startsWith(host) ? text.slice(host.length) : text.startsWith("/") ? text : null;
    if (path === null) {
      const other = Object.values(window.BollardSites).find((s) => text.startsWith(s.host));
      if (!other) { this.toast("Previews stay on local sites from this sample workspace."); this.input.value = host + (this.history[this.index] === "/" ? "" : this.history[this.index]); return }
      this.site = other;
      path = text.slice(other.host.length);
    }
    this.navigate(path || "/");
  }
  updateNav() {
    this.d.querySelector("[data-pv=back]").disabled = this.index <= 0;
    this.d.querySelector("[data-pv=forward]").disabled = this.index >= this.history.length - 1;
  }
  setWidth(width, animate = true) {
    this.width = width;
    const frame = this.d.querySelector(".pv-frame");
    frame.dataset.width = width;
    frame.classList.toggle("animate", animate && !reduced.matches);
    this.d.querySelector("[data-pv=width]").innerHTML = sf(widths[width][1], 14);
  }
  setPin(on) {
    this.pinned = on;
    const b = this.d.querySelector("[data-pv=pin]");
    b.setAttribute("aria-pressed", on);
    b.title = on ? "Stop Keeping on Top" : "Keep on Top";
    b.innerHTML = sf(on ? "pin.fill" : "pin", 13);
  }

  // MARK: Images

  // Mirrors GalleryWindow in Captures.swift: a title bar, a 44 pt control row, the screenshot
  // scaled to fit, and a filmstrip when the project has more than one.
  showImages(detail) {
    this.images = detail.images;
    this.current = 0;
    this.d.querySelector(".pv-toast").classList.remove("visible");
    const scheme = detail.from?.closest?.(".bp")?.dataset.scheme;
    this.d.classList.toggle("dark", scheme !== "light");
    this.d.setAttribute("aria-label", (detail.project || detail.images[0].title) + " — Bollard");
    this.d.querySelector(".pv-title b").textContent = detail.project ? detail.project + " — Bollard" : detail.images[0].title;
    const strip = this.d.querySelector(".pv-thumbs");
    strip.hidden = this.images.length < 2;
    strip.innerHTML = this.images.map((im, i) => `<button type="button" data-pv="pick" data-index="${i}" aria-label="${esc(im.title)}" title="${esc(im.title)}"><img src="${im.src}" alt="" decoding="async"></button>`).join("");
    this.setFollow(false);
    this.pick(0, true);
  }
  pick(i, force = false) {
    if (!this.images[i] || (i === this.current && !force)) return;
    this.current = i;
    const im = this.images[i];
    const img = new Image();
    img.decoding = "async";
    img.alt = im.title;
    img.src = im.src;
    img.onload = () => this.win.classList.add("loaded");
    img.addEventListener("dblclick", () => this.setZoom(true));
    this.d.querySelector(".pv-photo").replaceChildren(img);
    this.setZoom(false);
    const n = this.images.length;
    this.d.querySelector(".pv-title span").textContent = `${i + 1} of ${n} · ${im.title}`;
    this.d.querySelector(".pv-count").textContent = `${i + 1} / ${n}`;
    const file = this.d.querySelector(".pv-file");
    file.textContent = im.title;
    file.title = this.path();
    this.d.querySelector("[data-pv=newer]").disabled = i === 0;
    this.d.querySelector("[data-pv=older]").disabled = i + 1 >= n;
    this.d.querySelectorAll(".pv-thumbs button").forEach((b, k) => b.setAttribute("aria-current", k === i));
  }
  select(i) {
    if (!this.images[i] || i === this.current) return;
    this.setFollow(false);
    this.pick(i);
  }
  setFollow(on) {
    this.following = on;
    const b = this.d.querySelector(".pv-follow");
    b.setAttribute("aria-pressed", on);
    b.title = on ? "Pause Follow Latest (⌘L)" : "Jump to the latest screenshot and follow new ones (⌘L)";
    b.innerHTML = `${sf(on ? "dot.radiowaves.left.and.right" : "forward.end", 12)}<span>Follow Latest</span>`;
  }
  // Fit to the window, or show the screenshot at its full pixel size in a scroll view.
  setZoom(on) {
    this.zoomed = on;
    this.d.querySelector(".pv-photo").classList.toggle("zoomed", on);
    const b = this.d.querySelector("[data-pv=zoom]");
    b.innerHTML = sf(on ? "minus.magnifyingglass" : "plus.magnifyingglass", 14);
    b.title = on ? "Fit to window" : "Enlarge";
    b.setAttribute("aria-label", b.title);
  }
  path() {
    return `~/Pictures/Screenshots/${this.detail.project || "Orbit"}/${this.images[this.current].title}`;
  }

  // MARK: Commands

  act(action, el) {
    switch (action) {
      case "close": this.close(); break;
      case "back": if (this.index > 0) { this.index--; this.navigate(this.history[this.index], false) } break;
      case "forward": if (this.index < this.history.length - 1) { this.index++; this.navigate(this.history[this.index], false) } break;
      case "reload": this.loaded = null; this.navigate(this.history[this.index] || "/", false); break;
      case "width": this.menu(Object.entries(widths).map(([k, [t, , key]]) => ({ title: t, key, checked: this.width === k, run: () => this.setWidth(k) })), el); break;
      case "pin": this.setPin(!this.pinned); this.toast(this.pinned ? "Kept on top of other windows." : "No longer kept on top."); break;
      case "safari": this.toast(`On your Mac, this opens http://${this.site.host}${this.history[this.index] === "/" ? "" : this.history[this.index]} in Safari.`); break;
      case "more": this.menu([
        { title: "Copy URL", key: "⇧⌘C", run: () => this.copy(`http://${this.input.value}`, "Copied the URL.") },
        { title: "Save to Previews", key: "⌘D", run: () => this.toast("Saved to Previews in the app. This sample keeps its own list.") },
        { title: "Reload", key: "⌘R", run: () => this.act("reload") },
        "-",
        { title: "Back to Bollard", key: "esc", run: () => this.close() },
      ], el); break;
      case "newer": this.select(this.current - 1); break;
      case "older": this.select(this.current + 1); break;
      case "pick": this.select(Number(el.dataset.index)); break;
      case "follow": this.setFollow(!this.following); if (this.following) this.pick(0); break;
      case "zoom": this.setZoom(!this.zoomed); break;
      case "finder": this.toast(`On your Mac, this selects ${this.images[this.current].title} in Finder.`); break;
      case "open-preview": this.toast(`On your Mac, this opens ${this.images[this.current].title} in Preview.`); break;
      case "menu-item": { const it = this.items[Number(el.dataset.index)]; this.closeMenu(); it?.run(); break }
    }
  }
  keys(e) {
    const mod = e.metaKey || e.ctrlKey;
    const image = this.d.classList.contains("image");
    if (!image && mod && ["1", "2", "3"].includes(e.key)) { e.preventDefault(); this.setWidth(["full", "tablet", "phone"][e.key - 1]) }
    else if (!image && mod && e.key.toLowerCase() === "l") { e.preventDefault(); this.input.focus() }
    else if (!image && mod && e.key.toLowerCase() === "r") { e.preventDefault(); this.act("reload") }
    else if (!image && mod && e.key === "[") { e.preventDefault(); this.act("back") }
    else if (!image && mod && e.key === "]") { e.preventDefault(); this.act("forward") }
    else if (image && !mod && (e.key === "ArrowRight" || e.key === "ArrowLeft")) { e.preventDefault(); this.select(this.current + (e.key === "ArrowRight" ? 1 : -1)) }
    else if (image && mod && e.key.toLowerCase() === "l") { e.preventDefault(); this.act("follow") }
    else if (image && mod && e.key.toLowerCase() === "o") { e.preventDefault(); this.act("open-preview") }
  }
  menu(items, anchor) {
    const m = this.d.querySelector(".pv-menu");
    this.items = items;
    m.innerHTML = items.map((it, i) => it === "-" ? "<hr>" : `<button type="button" role="menuitem" class="mi" data-pv="menu-item" data-index="${i}"><span class="ck">${it.checked ? sf("checkmark", 11) : ""}</span><span>${esc(it.title)}</span>${it.key ? `<kbd>${it.key}</kbd>` : ""}</button>`).join("");
    m.hidden = false;
    const w = this.win.getBoundingClientRect();
    const r = anchor.getBoundingClientRect();
    m.style.top = r.bottom - w.top + 6 + "px";
    m.style.left = Math.max(8, Math.min(r.right - w.left - m.offsetWidth, w.width - m.offsetWidth - 8)) + "px";
    m.querySelector(".mi").focus();
    m.onkeydown = (e) => {
      const list = [...m.querySelectorAll(".mi")];
      const i = list.indexOf(document.activeElement);
      if (e.key === "ArrowDown" || e.key === "ArrowUp") { e.preventDefault(); list[(i + (e.key === "ArrowDown" ? 1 : -1) + list.length) % list.length].focus() }
    };
    this.menuAnchor = anchor;
    window.BollardDismiss(this, ".pv-menu");
  }
  closeMenu() {
    this.stopDismissing?.();
    const m = this.d.querySelector(".pv-menu");
    if (m.hidden) return false;
    m.hidden = true;
    this.menuAnchor?.focus({ preventScroll: true });
    return true;
  }
  async copy(text, note) {
    try { await navigator.clipboard.writeText(text); this.toast(note) } catch { this.toast("Copy isn’t available here.") }
  }
  toast(text) {
    const t = this.d.querySelector(".pv-toast");
    t.textContent = text;
    t.classList.add("visible");
    clearTimeout(this.toastTimer);
    this.toastTimer = setTimeout(() => t.classList.remove("visible"), 3200);
  }
}

window.BollardViewer = Viewer;
})();
