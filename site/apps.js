"use strict";
// The Codex and Claude windows that Open in Codex and Open in Claude bring forward, drawn from the
// apps' own dark windows on a Mac at 1512 × 949 and 1512 × 894 points. The sample threads are the
// demo workspace's; nothing here talks to either app.

(() => {
const esc = (v) => String(v).replace(/[&<>"']/g, (c) => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;" })[c]);
// Inline marks: **bold** and `code`, after escaping.
const md = (v) => esc(v).replace(/\*\*(.+?)\*\*/g, "<b>$1</b>").replace(/`(.+?)`/g, "<code>$1</code>");

// Line icons on a 24-unit grid, stroked in the current color like both apps' own.
const paths = {
  sidebar: '<rect x="3.5" y="5" width="17" height="14" rx="3"/><path d="M9.5 5v14"/>',
  back: '<path d="m14.5 6-6 6 6 6"/>', forward: '<path d="m9.5 6 6 6-6 6"/>',
  down: '<path d="m7.5 10 4.5 4.5 4.5-4.5"/>', right: '<path d="m10 7.5 4.5 4.5-4.5 4.5"/>',
  filter: '<path d="M5 7.5h14M7.5 12h9M10 16.5h4"/>',
  search: '<circle cx="11" cy="11" r="6"/><path d="m15.5 15.5 4 4"/>',
  compose: '<path d="M11 5H7a2 2 0 0 0-2 2v10a2 2 0 0 0 2 2h10a2 2 0 0 0 2-2v-4"/><path d="M17.6 4.6a1.9 1.9 0 0 1 2.8 2.8L13 14.8l-3.6.8.8-3.6Z"/>',
  review: '<circle cx="7" cy="6" r="2"/><circle cx="7" cy="18" r="2"/><circle cx="17" cy="18" r="2"/><path d="M7 8v8M17 16v-5a3 3 0 0 0-3-3h-3m1.5-2L10.5 8l2 2"/>',
  apps: '<circle cx="8" cy="8" r="2.6"/><circle cx="16" cy="8" r="2.6"/><circle cx="8" cy="16" r="2.6"/><circle cx="16" cy="16" r="2.6"/>',
  folder: '<path d="M4 7.5A1.5 1.5 0 0 1 5.5 6h3.6l1.8 2h7.6A1.5 1.5 0 0 1 20 9.5v8a1.5 1.5 0 0 1-1.5 1.5h-13A1.5 1.5 0 0 1 4 17.5Z"/><path d="M4 10.5h16"/>',
  branch: '<circle cx="7" cy="6" r="2"/><circle cx="7" cy="18" r="2"/><circle cx="17" cy="9" r="2"/><path d="M7 8v8M17 11c0 3-4 3-8.5 5.5"/>',
  share: '<path d="M12 4v11M8 8l4-4 4 4"/><path d="M6 12v6a1.5 1.5 0 0 0 1.5 1.5h9A1.5 1.5 0 0 0 18 18v-6"/>',
  checklist: '<rect x="4" y="4.5" width="16" height="15" rx="3"/><path d="M8 9.5h.01M8 14.5h.01M11 9.5h5M11 14.5h5"/>',
  panel: '<rect x="3.5" y="5" width="17" height="14" rx="3"/><path d="M14.5 5v14"/>',
  plus: '<path d="M12 5v14M5 12h14"/>',
  mic: '<rect x="9" y="3.5" width="6" height="11" rx="3"/><path d="M6 11a6 6 0 0 0 12 0M12 17v3.5"/>',
  up: '<path d="M12 18.5V6M6.5 11.5 12 6l5.5 5.5"/>',
  copy: '<rect x="8.5" y="8.5" width="11" height="11" rx="2.5"/><path d="M15.5 8.5V6a1.5 1.5 0 0 0-1.5-1.5H6A1.5 1.5 0 0 0 4.5 6v8A1.5 1.5 0 0 0 6 15.5h2.5"/>',
  like: '<path d="M8 11v8.5H5.5A1.5 1.5 0 0 1 4 18v-5.5A1.5 1.5 0 0 1 5.5 11Zm0 0 3.6-6.4a1.8 1.8 0 0 1 3.3 1.3L14 10h4.4a2 2 0 0 1 2 2.4l-1.2 5.6a2 2 0 0 1-2 1.5H8"/>',
  dislike: '<path d="M8 13V4.5H5.5A1.5 1.5 0 0 0 4 6v5.5A1.5 1.5 0 0 0 5.5 13Zm0 0 3.6 6.4a1.8 1.8 0 0 0 3.3-1.3L14 14h4.4a2 2 0 0 0 2-2.4l-1.2-5.6a2 2 0 0 0-2-1.5H8"/>',
  speaker: '<path d="M4.5 9.5h3l4.5-4v13l-4.5-4h-3Z"/><path d="M15.5 9a4 4 0 0 1 0 6M18 6.5a7.5 7.5 0 0 1 0 11"/>',
  dots: '<circle cx="6" cy="12" r="1.1" fill="currentColor"/><circle cx="12" cy="12" r="1.1" fill="currentColor"/><circle cx="18" cy="12" r="1.1" fill="currentColor"/>',
  projects: '<path d="M6.5 5.5h11M5 9h14"/><rect x="4" y="12" width="16" height="7.5" rx="2"/>',
  library: '<path d="M5 4.5v15M9 4.5v15"/><path d="m12.5 5.2 3.4-.9 3.7 14.4-3.4.9Z"/>',
  plug: '<path d="m14.5 4.5-3 3M19.5 9.5l-3 3M9 10l5 5M8 11l-2.5 2.5a3.5 3.5 0 0 0 0 5 3.5 3.5 0 0 0 5 0L13 16"/><path d="m11 8 5 5"/><path d="M4.5 19.5 6 18"/>',
  chatsearch: '<path d="M19.5 11.5a7 7 0 1 0-3.2 5.9l3.2.9-.9-3.1"/><circle cx="11.5" cy="11" r="2.6"/><path d="m13.4 12.9 1.6 1.6"/>',
  code: '<path d="m8.5 8-4 4 4 4M15.5 8l4 4-4 4M13.5 5.5l-3 13"/>',
  wave: '<path d="M5 10.5v3M8.5 8v8M12 5v14M15.5 8v8M19 10.5v3"/>',
  stop: '<rect x="8" y="8" width="8" height="8" rx="1.5" fill="currentColor" stroke="none"/>',
};
const icon = (name, size = 16, cls = "") => `<svg class="ax-i ${cls}" width="${size}" height="${size}" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.6" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true">${paths[name]}</svg>`;
const lights = `<div class="ax-lights"><button type="button" class="close" data-pv="close" aria-label="Close and return to Bollard" title="Close · Esc"></button><i></i><i></i></div>`;

// MARK: Codex

// The demo's four threads, as their conversations would read in Codex.
const codexThreads = {
  gallery: {
    project: "Atlas Studio",
    ask: "Build a photo gallery for Atlas Studio: a masonry grid with a lightbox, and keep thumbnails fast on phones.",
    worked: "7m 48s",
    reply: ["The gallery is live at `localhost:5173/gallery` on the gallery branch.",
      ["**Grid** — masonry columns that reflow from four to one as the window narrows.",
        "**Lightbox** — arrow keys, swipes and Esc, with focus returned to the photo that opened it.",
        "**Thumbnails** — a worker writes 480 px WebP previews, so the first screen loads in under a second."],
      "Checked in Safari at desktop and phone widths."],
    follow: "Looks great. Can the thumbnails load even faster on a slow connection?",
    working: "1m 12s",
  },
  checkout: {
    project: "Orbit",
    ask: "Simplify the checkout flow in Orbit. Three steps is too many: get it onto one page.",
    worked: "5m 03s",
    reply: ["Checkout is one page now, at `localhost:3000/checkout`.",
      ["**Layout** — address and payment sit side by side and stack on phones.",
        "**Summary** — the order total stays in view and updates as you edit.",
        "**Review step** — removed. **Pay now** shows the total it will charge."],
      "All 42 checkout tests pass."],
    follow: "Keep going with the error states for declined cards.",
    working: "2m 40s",
  },
  keyboard: {
    project: "Atlas Studio",
    ask: "Check keyboard navigation across the Atlas Studio gallery.",
    worked: "3m 21s",
    reply: ["Every control in the gallery works from the keyboard.",
      ["**Tab order** follows the grid, left to right and top to bottom.",
        "**Lightbox** keeps focus inside, and Esc returns it to the photo that opened it.",
        "**Filter chips** now show a focus ring."],
      "Nothing else needed changes."],
  },
  schema: {
    project: "Relay",
    ask: "Add a source field to Relay’s event schema without breaking older clients.",
    worked: "4m 09s",
    reply: ["Events now carry an optional `source` field.",
      ["`events.mjs` accepts both shapes and fills `source: \"unknown\"` for older clients.",
        "The README has a short migration note.",
        "18 tests pass, including two for the old shape."],
      "No client changes are needed."],
  },
};
const codexOrder = ["gallery", "checkout", "keyboard", "schema"];

function codex({ thread, threads }) {
  const t = codexThreads[thread] || codexThreads.gallery;
  const name = (id) => threads.find((x) => x.id === id)?.name || id;
  const title = name(thread);
  const row = (id, indent) => `<div class="cx-row${indent ? " in" : ""}${!indent && id === thread ? " on" : ""}"><span class="t">${esc(name(id))}</span>${threads.find((x) => x.id === id)?.running ? '<i class="cx-live"></i>' : ""}</div>`;
  const projects = [["Atlas Studio", ["gallery", "keyboard"]], ["Orbit", ["checkout"]], ["Relay", ["schema"]]];
  const reply = ([lead, items, tail]) => `<p>${md(lead)}</p><ul>${items.map((i) => `<li>${md(i)}</li>`).join("")}</ul><p>${md(tail)}</p>`;
  return `<div class="ax ax-codex" style="--w:1512;--h:949">${lights}
    <aside class="cx-side"><div class="ax-list">
      <div class="cx-bar"><span class="cx-tool">${icon("sidebar", 18)}</span><span class="grow"></span><span class="cx-tool">${icon("back", 18)}</span><span class="cx-tool off">${icon("forward", 18)}</span></div>
      <div class="cx-brand"><b>Codex</b>${icon("down", 14)}<span class="grow"></span>${icon("filter", 18)}${icon("search", 18)}</div>
      <nav class="cx-nav">
        <div class="cx-row">${icon("compose", 17)}<span class="t">New chat</span></div>
        <div class="cx-row">${icon("review", 17)}<span class="t">Code Review</span></div>
        <div class="cx-row">${icon("apps", 17)}<span class="t">More</span></div>
      </nav>
      <h4>Pinned</h4>
      ${projects.map(([p, ids]) => `<div class="cx-row">${icon("folder", 17)}<span class="t">${esc(p)}</span></div>${ids.map((id) => row(id, true)).join("")}`).join("")}
      <h4>Recents</h4>
      ${codexOrder.map((id) => row(id, false)).join("")}
      <div class="cx-row"><span class="t">Tidy the release notes</span></div>
      <div class="cx-row"><span class="t">Add a dark theme to Notebook</span></div>
      </div><div class="cx-me"><span class="cx-avatar">D</span>Demo</div>
    </aside>
    <main class="cx-main">
      <header class="cx-head"><b>${esc(title)}</b>${icon("down", 14)}<span class="grow"></span><span class="cx-tool">${icon("share", 18)}</span><span class="cx-tool">${icon("checklist", 18)}</span><span class="cx-tool">${icon("panel", 18)}</span></header>
      <div class="cx-thread">
        <div class="cx-col">
          <div class="cx-you">${esc(t.ask)}</div>
          <div class="cx-worked">Worked for ${t.worked}${icon("right", 14)}</div>
          <div class="cx-reply">${reply(t.reply)}</div>
          <div class="cx-acts">${icon("copy", 16)}${icon("like", 16)}${icon("speaker", 16)}${icon("dots", 16)}</div>
          ${t.follow ? `<div class="cx-you">${esc(t.follow)}</div>` : ""}
          ${t.working ? `<div class="cx-worked cx-working"><span>Working for ${t.working}</span></div>` : ""}
        </div>
      </div>
      <div class="cx-composer">
        <div class="cx-input">Ask for follow-up changes</div>
        <div class="cx-controls">${icon("plus", 20)}<span class="cx-access">Full access</span><span class="grow"></span>${t.working ? '<i class="cx-spin"></i>' : ""}<span class="cx-model">GPT-6.3 Astra <span>Medium</span></span>${icon("mic", 19)}<span class="cx-send${t.working ? " stop" : ""}">${icon(t.working ? "stop" : "up", 17)}</span></div>
      </div>
    </main>
  </div>`;
}

// MARK: Claude

const claudeSessions = {
  library: {
    folder: "notebook",
    title: "Organize the component library",
    // The end of the turn before, with the card Claude adds once a turn has changed files.
    before: "Storybook 9 is set up with the theme from `tokens.css`, and `npm run storybook` starts it at port 6006.",
    changed: [["package.json", "", 4, 1], [".storybook/main.ts", "A", 18, 0], [".storybook/preview.ts", "A", 12, 0]],
    ask: "Organize the component library: group the components by role, fold in the duplicates and give each one stories.",
    // A turn still running: activity lines with their line counts, then what Claude says between them.
    turn: [
      ["act", "Ran 2 commands, read `package.json`"],
      ["p", "Storybook is running at `localhost:6006`. The library keeps 46 components in one folder, and `Button` and `LegacyButton` do the same job. Grouping them by role first:"],
      ["act", "Edited 14 files, created 5 files, ran 2 commands", 169, 122],
      ["p", "Components now live in Forms, Feedback, Navigation and Layout, each with its own index. `LegacyButton` re-exports `Button`, so nothing that imports it breaks."],
      ["act", "Created 31 files, ran a command", 412, 0],
      ["p", "Every component has a default story and its states, so Storybook lists 31 stories. Updating the import paths in the app’s pages next:"],
    ],
    intro: "Organizing the component library by role, with a story for every component.",
    steps: [["Group the components by role", "done"], ["Fold LegacyButton into Button", "done"], ["Write a story for every component", "done"],
      ["Update the import paths in the app’s pages", "now"], ["Run typecheck, lint and the component tests", ""]],
    running: ["Running a command", "1m 12s"],
  },
};

// Activity lines show file names in full white, not as code.
const act = (v) => esc(v).replace(/`(.+?)`/g, '<span class="f">$1</span>');
const step = { done: '<svg class="cl-step done" viewBox="0 0 16 16"><circle cx="8" cy="8" r="7"/><path d="m5 8.2 2 2 4-4.2"/></svg>',
  now: '<svg class="cl-step now" viewBox="0 0 16 16"><circle cx="8" cy="8" r="5.5"/></svg>',
  "": '<svg class="cl-step" viewBox="0 0 16 16"><circle cx="8" cy="8" r="5.5"/></svg>' };

function claude({ session }) {
  const s = claudeSessions[session] || claudeSessions.library;
  const groups = [
    ["notebook", [["Organize the component library", "on"], ["Add a dark theme", "dot"], ["Fix the sync script", "seen"], ["Search across notes", ""], ["Offline drafts", ""]]],
    ["orbit", [["Payment form validation", "dot"], ["Order confirmation emails", "seen"], ["Speed up the product grid", ""], ["Coupon edge cases", ""]]],
    ["relay", [["Event replay tool", ""], ["Retry with backoff", ""], ["Webhook signatures", ""]]],
    ["atlas-studio", [["Photo upload limits", ""], ["Share links for albums", ""]]],
  ];
  const mark = { on: icon("dots", 16, "cl-more"), dot: '<i class="cl-dot"></i>', seen: '<i class="cl-dot seen"></i>' };
  return `<div class="ax ax-claude" style="--w:1512;--h:894">${lights}
    <aside class="cl-side"><div class="ax-list">
      <div class="cl-bar"><span class="cl-tool">${icon("sidebar", 17)}</span><span class="cl-tool">${icon("back", 16)}</span><span class="cl-tool off">${icon("forward", 16)}</span><span class="cl-seg"><span>${icon("chatsearch", 16)}</span><span class="on">${icon("code", 16)}</span></span></div>
      <nav class="cl-nav">
        <div class="cl-row">${icon("plus", 16)}<span class="t">New</span></div>
        <div class="cl-row">${icon("search", 16)}<span class="t">Search</span></div>
        <div class="cl-row">${icon("projects", 16)}<span class="t">Projects</span><span class="cl-beta">Beta</span></div>
        <div class="cl-row">${icon("library", 16)}<span class="t">Your library</span></div>
        <div class="cl-row">${icon("plug", 16)}<span class="t">Plugins</span></div>
        <div class="cl-row">${icon("dots", 16)}<span class="t">More</span></div>
      </nav>
      ${groups.map(([folder, rows]) => `<h4>${esc(folder)}${icon("down", 12)}</h4>${rows.map(([t, state]) => `<div class="cl-row${state === "on" ? " on" : ""}"><span class="t">${esc(t)}</span>${mark[state] || ""}</div>`).join("")}`).join("")}
      </div><div class="cl-me"><span class="cl-avatar">D</span><span>Demo</span><span class="dim">· Pro</span><span class="grow"></span>${icon("down", 12)}</div>
    </aside>
    <main class="cl-main">
      <header class="cl-head"><span>${esc(s.title)}</span>${icon("dots", 16)}<span class="grow"></span><span class="cl-tool">${icon("share", 16)}</span><span class="cl-tool">${icon("checklist", 16)}</span><span class="cl-tool">${icon("panel", 16)}</span></header>
      <div class="cl-thread">
        <div class="cl-col">
          <p>${md(s.before)}</p>
          <div class="cl-changed"><p>Changed ${s.changed.length} files</p>
            ${s.changed.map(([f, a, add, del]) => `<div class="cl-file${a ? " new" : ""}">${icon("code", 13)}<span class="t">${esc(f)}</span><span class="grow"></span>${a ? `<span class="add">${a}</span>` : ""}<span class="add">+${add}</span><span class="del">−${del}</span></div>`).join("")}
            <p>View changes <span class="add">+${s.changed.reduce((n, f) => n + f[2], 0)}</span> <span class="del">−${s.changed.reduce((n, f) => n + f[3], 0)}</span></p>
          </div>
          <div class="cl-you">${esc(s.ask)}</div>
          ${s.turn.map(([kind, text, add, del]) => kind === "act"
            ? `<p class="cl-act">${act(text)}${add == null ? "" : `<span class="add">+${add}</span><span class="del">−${del}</span>`}${icon("right", 12)}</p>`
            : `<p>${md(text)}</p>`).join("")}
          <div class="cl-tasks"><p>${esc(s.intro)}</p>
            ${s.steps.map(([t, state]) => `<div class="cl-task${state === "now" ? " now" : ""}">${step[state]}<span>${esc(t)}</span></div>`).join("")}
          </div>
          <p class="cl-run"><i class="cl-mark"><b></b><b></b><b></b><b></b></i><span class="cl-working">${esc(s.running[0])}</span><span class="dim">${esc(s.running[1])}</span>${icon("right", 12)}</p>
        </div>
      </div>
      <div class="cl-composer">
        <div class="cl-input">${icon("plus", 18)}<span class="cl-hint">⌘↩ to queue</span><span class="grow"></span><i class="cl-stop"></i>${icon("mic", 17)}${icon("wave", 17)}</div>
      </div>
      <div class="cl-status"><span>Opus 5.5 <span class="dim">High</span></span><span>Accept edits</span><i class="cl-spin"></i></div>
    </main>
  </div>`;
}

window.BollardApps = { codex, claude };
})();
