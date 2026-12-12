"use strict";
// A live panel as a Mac window, the way the app's panel behaves (PanelFrame.swift, Zoom.swift):
// drag it by any empty stretch to keep it on screen over the page, resize it from its edges, and
// zoom it with ⌘+ ⌘− ⌘0. Phones and touch keep the panel in its place on the page.
(() => {
const { spring, snappy } = window.BollardMotion;
const levels = [0.75, 0.8, 0.85, 0.9, 0.95, 1, 1.1, 1.2, 1.3, 1.4, 1.5];
const base = { w: 458, h: 658 };
const least = { w: 400, h: 480 };
const desk = matchMedia("(pointer: fine) and (min-width: 900px) and (min-height: 560px)");
const reduced = matchMedia("(prefers-reduced-motion: reduce)");
const popovers = typeof HTMLElement.prototype.showPopover === "function";
const edges = ["l", "r", "t", "b", "tl", "tr", "bl", "br"];
const windows = [];
// Controls, text and lists keep their own drags; everything else moves the window.
const held = "button, input, a, label, select, textarea, [data-action], .bp-menu, .bp-resize, .bp-scroll, .bp-dbody, .bp-confirm .list, .bp-pagebar, .bp-dragchip";

class PanelWindow {
  constructor(panel, slot) {
    this.panel = panel;
    this.root = panel.root;
    this.slot = slot;
    this.size = { ...base };
    this.level = 1;
    this.pinned = false;
    this.at = null;
    panel.win = this;
    this.root.insertAdjacentHTML("beforeend", `<div class="bp-grabber" aria-hidden="true"><i></i></div>` +
      edges.map((e) => `<div class="bp-resize" data-edge="${e}" aria-hidden="true"></div>`).join(""));
    this.root.addEventListener("pointerdown", (e) => this.press(e));
    new ResizeObserver(() => this.apply()).observe(slot);
    addEventListener("resize", () => this.apply());
    desk.addEventListener("change", () => this.apply());
    windows.push(this);
    this.apply();
  }

  get enabled() { return desk.matches && popovers }
  get resized() { return this.size.w !== base.w || this.size.h !== base.h }
  // The page's own point size: the panel fills its slot at 100%.
  get fit() { return this.slot.clientWidth / base.w || 1 }
  get k() { return this.fit * this.applied }
  // Like Zoom.fit, a level the screen can't hold is drawn as large as fits.
  get applied() {
    if (this.lock) return this.lock;
    const fit = this.fit;
    return Math.max(0.5, Math.min(this.level, (innerWidth - 16) / (this.size.w * fit), (innerHeight - 16) / (this.size.h * fit)));
  }
  // Attached, the panel hangs from the slot's corner on the side with more room, as the app's
  // hangs from its menu bar icon, and grows away from it.
  get anchor() {
    const r = this.slot.getBoundingClientRect();
    return r.left + r.width / 2 > innerWidth / 2 ? "right" : "left";
  }
  engaged() {
    return this.enabled && !document.querySelector("dialog.pv[open]") &&
      (this.root.matches(":hover") || this.root.contains(document.activeElement));
  }

  apply() {
    const r = this.root;
    if (!this.enabled) {
      if (this.pinned) this.unpin(true);
      r.classList.remove("win");
      for (const p of ["width", "height", "left", "top", "--k"]) r.style.removeProperty(p);
      delete r.dataset.anchor;
      this.refresh();
      return;
    }
    r.classList.add("win");
    r.style.width = this.size.w + "px";
    r.style.height = this.size.h + "px";
    r.style.setProperty("--k", this.k);
    r.dataset.anchor = this.pinned ? "free" : this.anchor;
    r.classList.toggle("pinned", this.pinned);
    if (this.pinned) {
      this.at = this.keep(this.at);
      r.style.left = this.at.x + "px";
      r.style.top = this.at.y + "px";
    } else {
      r.style.removeProperty("left");
      r.style.removeProperty("top");
    }
    this.refresh();
  }
  // The panel redraws its pin button only when there's a change to show.
  refresh() {
    const state = `${this.enabled} ${this.pinned}`;
    if (state === this.shown) return;
    this.shown = state;
    this.panel.render();
  }
  // At least the grabber and a corner stay reachable.
  keep({ x, y }) {
    const w = this.size.w * this.k;
    return { x: Math.min(Math.max(x, 64 - w), innerWidth - 64), y: Math.min(Math.max(y, 0), innerHeight - 48) };
  }
  // Where the attached panel sits, in the viewport.
  home() {
    const r = this.slot.getBoundingClientRect();
    return { x: this.anchor === "right" ? r.right - this.size.w * this.k : r.left, y: r.top };
  }

  // MARK: Keeping it on screen

  pin(at) {
    if (this.pinned || !this.enabled) return;
    const box = this.root.getBoundingClientRect();
    this.glide?.cancel();
    this.pinned = true;
    this.at = at || { x: box.left, y: box.top };
    this.root.popover = "manual";
    this.root.showPopover();
    this.apply();
  }
  unpin(now = false) {
    if (!this.pinned) return;
    const done = () => {
      this.glide = null;
      if (this.root.matches(":popover-open")) this.root.hidePopover();
      this.root.removeAttribute("popover");
      this.pinned = false;
      this.at = null;
      this.apply();
    };
    if (now || reduced.matches) return done();
    // It glides home along a spring with a whisper of overshoot, like WindowSpring.
    const from = this.root.getBoundingClientRect();
    const home = this.home();
    this.at = home;
    this.root.style.left = home.x + "px";
    this.root.style.top = home.y + "px";
    const { easing, duration } = spring(0.45, 0.14);
    this.glide = this.root.animate([{ translate: `${from.left - home.x}px ${from.top - home.y}px` }, { translate: "0 0" }], { duration, easing });
    this.glide.onfinish = done;
  }
  togglePin() { if (this.pinned) this.unpin(); else this.pin() }

  press(e) {
    if (!this.enabled || e.button !== 0 || e.pointerType !== "mouse") return;
    const edge = e.target.closest(".bp-resize")?.dataset.edge;
    if (edge) return this.resize(e, edge);
    if (e.target.closest(held) && !e.target.closest(".bp-grabber")) return;
    const start = { x: e.clientX, y: e.clientY };
    let origin = null;
    const move = (m) => {
      if (!origin) {
        if (Math.hypot(m.clientX - start.x, m.clientY - start.y) <= 3) return;
        this.panel.closeMenu();
        this.pin();
        this.glide?.cancel();
        origin = { ...this.at };
        this.root.classList.add("moving");
      }
      this.at = this.keep({ x: origin.x + m.clientX - start.x, y: origin.y + m.clientY - start.y });
      this.root.style.left = this.at.x + "px";
      this.root.style.top = this.at.y + "px";
    };
    const up = () => {
      removeEventListener("pointermove", move);
      removeEventListener("pointerup", up);
      removeEventListener("pointercancel", up);
      this.root.classList.remove("moving");
    };
    addEventListener("pointermove", move);
    addEventListener("pointerup", up);
    addEventListener("pointercancel", up);
  }

  // Attached, only the edges away from the anchor resize, as under the menu bar; kept on screen,
  // every edge and corner does.
  resize(e, edge) {
    e.preventDefault();
    e.stopPropagation();
    const k = this.k;
    this.lock = this.applied;
    const start = { x: e.clientX, y: e.clientY };
    const size = { ...this.size };
    const at = this.pinned ? { ...this.at } : null;
    // Room to grow toward the edge being dragged, keeping 8 pixels of screen beyond it.
    const box = this.root.getBoundingClientRect();
    const room = {
      w: (edge.includes("l") ? box.right - 8 : edge.includes("r") ? innerWidth - 8 - box.left : Infinity) / k,
      h: (edge.includes("t") ? box.bottom - 8 : innerHeight - 8 - box.top) / k,
    };
    const clamp = (v, lo, hi) => Math.round(Math.max(lo, Math.min(v, Math.max(lo, hi))));
    this.root.classList.add("resizing");
    document.documentElement.dataset.resizing = edge;
    const move = (m) => {
      const dx = (m.clientX - start.x) / k;
      const dy = (m.clientY - start.y) / k;
      if (edge.includes("l")) this.size.w = clamp(size.w - dx, least.w, room.w);
      if (edge.includes("r")) this.size.w = clamp(size.w + dx, least.w, room.w);
      if (edge.includes("t")) this.size.h = clamp(size.h - dy, least.h, room.h);
      if (edge.includes("b")) this.size.h = clamp(size.h + dy, least.h, room.h);
      if (at) {
        this.at = { x: edge.includes("l") ? at.x + (size.w - this.size.w) * k : at.x, y: edge.includes("t") ? at.y + (size.h - this.size.h) * k : at.y };
      }
      this.apply();
    };
    const up = () => {
      removeEventListener("pointermove", move);
      removeEventListener("pointerup", up);
      removeEventListener("pointercancel", up);
      this.root.classList.remove("resizing");
      delete document.documentElement.dataset.resizing;
      this.lock = null;
      this.apply();
      // Let go, the dock settles to whichever end the width calls for.
      this.panel.layout();
    };
    addEventListener("pointermove", move);
    addEventListener("pointerup", up);
    addEventListener("pointercancel", up);
  }
  resetSize() {
    if (!this.resized) return;
    this.settle(() => { this.size = { ...base } }, snappy(0.35));
  }

  // MARK: Zoom

  canZoom(step) {
    const i = levels.indexOf(this.level);
    return step > 0 ? i < levels.length - 1 : i > 0;
  }
  zoom(step) {
    const i = levels.indexOf(this.level);
    const next = step === 0 ? 1 : levels[Math.max(0, Math.min(levels.length - 1, i + step))];
    if (next === this.level) return false;
    this.settle(() => { this.level = next }, snappy(0.3));
    return true;
  }
  // Size and scale changes ease into place along the app's own spring.
  settle(change, { easing, duration }) {
    const r = this.root;
    if (!reduced.matches) {
      r.style.setProperty("--settle", `${duration}ms`);
      r.style.setProperty("--settle-ease", easing);
      r.classList.add("settling");
      clearTimeout(this.settleTimer);
      this.settleTimer = setTimeout(() => r.classList.remove("settling"), duration);
    }
    change();
    this.apply();
  }
}

// ⌘+ ⌘− ⌘0 go to the panel under the pointer or holding focus, and only then: elsewhere the
// browser's own zoom still works.
addEventListener("keydown", (e) => {
  if (!(e.metaKey || e.ctrlKey) || e.altKey) return;
  const step = { Equal: 1, NumpadAdd: 1, Minus: -1, NumpadSubtract: -1, Digit0: 0, Numpad0: 0 }[e.code]
    ?? { "=": 1, "+": 1, "-": -1, "_": -1, "0": 0 }[e.key];
  if (step === undefined) return;
  const win = windows.find((w) => w.engaged());
  if (!win) return;
  e.preventDefault();
  e.stopPropagation();
  win.zoom(step);
}, true);

window.BollardWindow = PanelWindow;
})();
