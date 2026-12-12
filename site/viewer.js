"use strict";
// The preview window Bollard opens for a local site or a screenshot, as a contained page window.
// It grows out of whatever was clicked and folds back into it, so returning to the panel is one step.

(() => {
const reduced = matchMedia("(prefers-reduced-motion: reduce)");
const narrow = matchMedia("(max-width: 700px)");
const sf = (name, size, cls = "") => `<i class="sf sf-${name.replaceAll(".", "-")} ${cls}" style="font-size:${size}px" aria-hidden="true"></i>`;
const esc = (v) => String(v).replace(/[&<>"']/g, (c) => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;" })[c]);
const widths = { full: ["Desktop", "desktopcomputer", "⌘1"], tablet: ["Tablet · 820", "ipad", "⌘2"], phone: ["Phone · 390", "iphone", "⌘3"] };
const spring = "cubic-bezier(.2,.9,.22,1)";

class Viewer {
  constructor() {
    const d = document.createElement("dialog");
    d.className = "pv";
    d.innerHTML = `
      <div class="pv-window" role="document">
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
          <div class="pv-pill pv-image pv-tools">
            <button type="button" data-pv="zoom-out" aria-label="Zoom out">${sf("minus.magnifyingglass", 14)}</button>
            <button type="button" data-pv="zoom-in" aria-label="Zoom in">${sf("plus.magnifyingglass", 14)}</button>
            <button type="button" data-pv="copy-path" aria-label="Copy path" title="Copy Path">${sf("doc.on.doc", 13)}</button>
          </div>
        </div>
        <div class="pv-stage">
          <div class="pv-frame"><iframe title="Sample site" sandbox="allow-scripts" referrerpolicy="no-referrer" loading="eager"></iframe><div class="pv-loading" aria-hidden="true"></div></div>
          <figure class="pv-photo"></figure>
          <div class="pv-thumbs"></div>
        </div>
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
    this.zoom = 1;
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
      if (e.source !== this.frame.contentWindow || e.data?.type !== "bollard-route") return;
      this.observe(e.data.path);
    });
    window.addEventListener("popstate", () => { if (this.d.open && !history.state?.bollardPreview) this.close({ fromHistory: true }) });
  }

  // MARK: Open and close

  open(detail, panelRoot) {
    if (this.d.open) this.close({ instant: true });
    this.detail = detail;
    this.panel = panelRoot;
    this.source = detail.from && detail.from.isConnected ? detail.from : panelRoot;
    const image = detail.kind === "image";
    this.d.classList.toggle("image", image);
    this.win.classList.remove("loaded");
    this.closeMenu();
    if (image) this.showImages(detail);
    else this.showSite(detail);
    this.d.showModal();
    history.pushState({ ...history.state, bollardPreview: true }, "");
    this.d.querySelector(image ? "[data-pv=zoom-in]" : narrow.matches ? ".pv-home" : "[data-pv=reload]").focus({ preventScroll: true });
    this.animateIn();
    if (detail.safari) this.toast("On your Mac, this opens in Safari. Here it stays in the sample window.");
  }
  close({ fromHistory = false, instant = false } = {}) {
    if (!this.d.open || this.closing) return;
    this.closeMenu();
    if (!fromHistory && history.state?.bollardPreview) history.back();
    const finish = () => {
      this.closing = false;
      this.d.close();
      this.d.classList.remove("shown");
      this.frame.removeAttribute("src");
      this.panel?.classList.remove("receded");
      const target = this.source?.isConnected ? this.source.closest("button, [tabindex]") || this.source : null;
      target?.focus?.({ preventScroll: true });
    };
    if (instant || reduced.matches) { finish(); return }
    this.closing = true;
    this.d.classList.remove("shown");
    this.panel?.classList.remove("receded");
    const from = this.sourceRect();
    const to = this.win.getBoundingClientRect();
    const anim = this.win.animate(from ? [
      { transform: "none", opacity: 1, borderRadius: getComputedStyle(this.win).borderRadius },
      { transform: this.flip(from, to), opacity: 0, borderRadius: "14px" },
    ] : [{ transform: "none", opacity: 1 }, { transform: "scale(.96)", opacity: 0 }], { duration: 300, easing: "cubic-bezier(.4,0,.2,1)" });
    anim.onfinish = finish;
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
    this.panel?.classList.add("receded");
    requestAnimationFrame(() => this.d.classList.add("shown"));
    if (reduced.matches) return;
    const from = this.sourceRect();
    const to = this.win.getBoundingClientRect();
    if (!from) { this.win.animate([{ transform: "scale(.96)", opacity: 0 }, { transform: "none", opacity: 1 }], { duration: 300, easing: spring }); return }
    this.win.animate([
      { transform: this.flip(from, to), opacity: 0, borderRadius: "14px" },
      { opacity: 1, offset: 0.28 },
      { transform: "none", opacity: 1, borderRadius: getComputedStyle(this.win).borderRadius },
    ], { duration: 440, easing: spring });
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
    this.frame.src = this.site.path + "#" + path;
    this.updateNav();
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

  showImages(detail) {
    this.images = detail.images;
    this.current = 0;
    this.zoom = 1;
    this.d.setAttribute("aria-label", (detail.project || detail.images[0].title) + " — Preview");
    const thumbs = this.d.querySelector(".pv-thumbs");
    thumbs.hidden = this.images.length < 2;
    thumbs.innerHTML = this.images.map((im, i) => `<button type="button" data-pv="pick" data-index="${i}" aria-label="${esc(im.title)}"><img src="${im.src}" alt="" decoding="async"></button>`).join("");
    this.pick(0);
  }
  pick(i) {
    this.current = (i + this.images.length) % this.images.length;
    const im = this.images[this.current];
    const img = new Image();
    img.decoding = "async";
    img.alt = im.title;
    img.src = im.src;
    this.d.querySelector(".pv-photo").replaceChildren(img);
    img.onload = () => this.win.classList.add("loaded");
    this.setZoom(1);
    this.d.querySelector(".pv-title b").textContent = im.title;
    this.d.querySelector(".pv-title span").textContent = this.detail.project ? `${this.detail.project} · ${this.current + 1} of ${this.images.length}` : "Shared by an agent";
    this.d.querySelectorAll(".pv-thumbs button").forEach((b, n) => b.setAttribute("aria-current", n === this.current));
  }
  setZoom(z) {
    this.zoom = Math.min(3, Math.max(1, z));
    const fig = this.d.querySelector(".pv-photo");
    fig.style.setProperty("--zoom", this.zoom);
    fig.classList.toggle("zoomed", this.zoom > 1);
  }

  // MARK: Commands

  act(action, el) {
    switch (action) {
      case "close": this.close(); break;
      case "back": if (this.index > 0) { this.index--; this.navigate(this.history[this.index], false) } break;
      case "forward": if (this.index < this.history.length - 1) { this.index++; this.navigate(this.history[this.index], false) } break;
      case "reload": this.navigate(this.history[this.index] || "/", false); break;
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
      case "zoom-in": this.setZoom(this.zoom + 0.5); break;
      case "zoom-out": this.setZoom(this.zoom - 0.5); break;
      case "copy-path": this.copy(`/Users/demo/Pictures/Screenshots/${this.detail.project || "Orbit"}/${this.images[this.current].title}`, "Copied the path."); break;
      case "pick": this.pick(Number(el.dataset.index)); break;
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
    else if (image && (e.key === "ArrowRight" || e.key === "ArrowLeft") && this.images.length > 1) { e.preventDefault(); this.pick(this.current + (e.key === "ArrowRight" ? 1 : -1)) }
    else if (image && (e.key === "+" || e.key === "=")) this.setZoom(this.zoom + 0.5);
    else if (image && e.key === "-") this.setZoom(this.zoom - 0.5);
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
  }
  closeMenu() {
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
