// Run against a local static server or the published site. No download clicks or system clipboard access.
const assert = require("node:assert/strict");
const playwright = require(process.env.PLAYWRIGHT_PATH || "playwright");
const base = new URL(process.argv[2] || "http://127.0.0.1:8080/");
const engine = process.argv[3] || "chromium";
const panels = ["activity", "previews", "sessions", "projects", "review"];

async function inspect(browser, width, height) {
  const page = await browser.newPage({
    viewport: { width, height },
    hasTouch: width < 900,
    isMobile: width <= 500 && engine !== "firefox",
    reducedMotion: "reduce",
  });
  const errors = [];
  page.on("pageerror", error => errors.push(error.message));
  page.on("response", response => {
    if (response.status() >= 400) errors.push(response.url() + " " + response.status());
  });
  page.on("request", request => {
    if (new URL(request.url()).origin !== base.origin) errors.push("Cross-origin request: " + request.url());
  });
  await page.addInitScript(() => {
    Object.defineProperty(navigator, "clipboard", {
      value: { writeText: async value => { window.sampleCopy = value } },
    });
  });
  page.setDefaultTimeout(15000);
  const el = s => page.locator(s);
  const click = s => el(s).click();
  const copy = () => page.evaluate(() => window.sampleCopy);
  const open = async (input = base) => {
    await page.goto(input.href, { waitUntil: "load", timeout: 60000 });
    await page.evaluate(() => document.fonts.ready);
  };
  // The live panel reports which screen it shows.
  const view = () => el("#live-panel").getAttribute("data-view");
  const tab = async name => {
    await el(`#live-panel .bp-tab[data-page=${name}]`).click();
    assert.equal(await el(`#live-panel .bp-tab[data-page=${name}]`).getAttribute("aria-current"), "page");
  };
  try {
    const url = new URL("?via=checking#top", base);
    await open(url);
    assert.ok(await page.evaluate(() => document.documentElement.scrollWidth <= innerWidth));
    const downloads = await el("[data-download]").evaluateAll(links => links.map(link => link.href));
    assert.deepEqual(downloads, Array(2).fill("https://github.com/fortunexbt/bollard/releases/download/v4.2.8/Bollard-4.2.8.dmg"));
    // Search results read the version from the page's structured data.
    const listing = JSON.parse(await el("script[type='application/ld+json']").textContent());
    assert.equal(listing.downloadUrl, downloads[0]);
    assert.ok(downloads[0].includes(`/v${listing.softwareVersion}/`));
    assert.ok(await page.evaluate(() => [...document.images].every(image => !image.complete || image.naturalWidth > 0)));
    for (const name of panels) {
      await tab(name);
      assert.equal(await view(), name);
      assert.ok(await el("#live-panel .bp-content").evaluate(list => list.children.length > 0), "Empty " + name);
    }
    // A finger switches pages too. WebKit reports a tap's click as a mouse click.
    if (width < 900) {
      await el("#live-panel .bp-tab[data-page=sessions]").tap();
      assert.equal(await view(), "sessions");
    }
    await tab("activity");
    // The ⋯ menu matches the app's: no MCP setup, and Menu Bar opens its readouts beside it.
    await click("#live-panel [data-action=settings-menu]");
    const settings = await el("#live-panel .bp-menu:not(.bp-submenu)").innerText();
    assert.match(settings, /Show[\s\S]*Agent Conversation Details[\s\S]*Update Automatically[\s\S]*Check for Updates…[\s\S]*Quit Bollard/);
    assert.doesNotMatch(settings, /MCP/);
    await el("#live-panel .bp-menu .mi[aria-haspopup]").first().click();
    assert.match(await el("#live-panel .bp-submenu").innerText(), /Load Average/);
    await el("#live-panel .bp-menu .mi[aria-haspopup]").last().click();
    assert.match(await el("#live-panel .bp-submenu").innerText(), /Zoom In[\s\S]*Zoom Out[\s\S]*Actual Size/);
    await page.keyboard.press("Escape");
    await page.keyboard.press("Escape");
    assert.ok(await el("#live-panel .bp-menu:not(.bp-submenu)").isHidden());
    // Like a Mac menu, a click anywhere else only closes it.
    const outside = await page.evaluate(() => {
      for (let y = innerHeight - 4; y > 0; y -= 16) for (let x = 4; x < innerWidth; x += 16) {
        const hit = document.elementFromPoint(x, y);
        if (hit && !hit.closest("#live-panel, a, button, input, summary, dialog")) return { x, y };
      }
    });
    await click("#live-panel [data-action=settings-menu]");
    assert.ok(await el("#live-panel .bp-menu:not(.bp-submenu)").isVisible());
    await page.mouse.click(outside.x, outside.y);
    assert.ok(await el("#live-panel .bp-menu:not(.bp-submenu)").isHidden());
    // With a mouse on a Mac-sized screen the panel is a window, like the app's: tabs drag into a new
    // order, ⌘+ zooms it, a drag keeps it on screen, and widening it floats the dock and then opens
    // the inspector beside the list. Everything is put back afterwards.
    if (await page.evaluate(() => matchMedia("(pointer: fine) and (min-width: 900px) and (min-height: 560px)").matches)) {
      const center = async (s) => { const b = await el(s).boundingBox(); return [b.x + b.width / 2, b.y + b.height / 2] };
      const drag = async (from, to) => { await page.mouse.move(...from); await page.mouse.down(); await page.mouse.move(...to, { steps: 12 }); await page.mouse.up() };
      const order = () => page.evaluate(() => [...document.querySelectorAll("#live-panel .bp-tab")].map((t) => t.dataset.page).join());
      const live = () => page.evaluate(() => { const p = document.querySelector("#live-panel"); return { k: +p.style.getPropertyValue("--k"), width: p.offsetWidth, pinned: p.matches(":popover-open"), cls: p.className } });
      const [ax, ay] = await center("#live-panel .bp-tab[data-page=activity]");
      const [sx] = await center("#live-panel .bp-tab[data-page=sessions]");
      await drag([ax, ay], [sx + 4, ay]);
      assert.equal(await order(), "previews,sessions,activity,projects,review");
      await el("#live-panel .bp-tab[data-page=activity]").focus();
      await page.keyboard.press("Control+1");
      assert.equal(await view(), "previews");
      await el("#live-panel .bp-tab[data-page=activity]").click({ button: "right" });
      await page.locator("#live-panel .bp-menu .mi", { hasText: "Reset Tab Order" }).click();
      assert.equal(await order(), panels.join());
      await tab("activity");
      const before = await live();
      await page.mouse.move(...await center("#live-panel .bp-vitals"));
      await page.keyboard.press("Control+Equal");
      assert.ok((await live()).k > before.k * 1.05, "⌘+ zooms the panel");
      await page.keyboard.press("Control+Digit0");
      assert.equal((await live()).k, before.k);
      const [gx, gy] = await center("#live-panel .bp-grabber");
      await drag([gx, gy], [gx - 420, gy + 10]);
      assert.ok((await live()).pinned, "dragging keeps the panel on screen");
      const box = await el("#live-panel").boundingBox();
      await drag([box.x + box.width - 2, box.y + box.height / 2], [box.x + box.width - 2 + 360 * before.k, box.y + box.height / 2]);
      assert.ok((await live()).width >= 780 && /floating/.test((await live()).cls), "wide panels float the dock");
      await click("#live-panel .bp-row[data-row=atlas] .bp-rowmain");
      assert.match((await live()).cls, /\bside\b/);
      assert.equal(await el("#live-panel .bp-main").evaluate((m) => m.inert), false);
      await page.keyboard.press("Escape");
      assert.doesNotMatch((await live()).cls, /\bside\b/);
      await click("#live-panel [data-action=pin-window]");
      assert.equal((await live()).pinned, false);
      await click("#live-panel [data-action=settings-menu]");
      await page.locator("#live-panel .bp-menu .mi", { hasText: "Reset Panel Size and Order" }).click();
      await page.waitForFunction(() => document.querySelector("#live-panel").offsetWidth === 458);
    }
    await click("#live-panel .bp-meter[data-metric=cpu]");
    assert.equal(await view(), "cpu");
    await click("#live-panel [data-action=close-metric]");
    await click("#live-panel .bp-row[data-row=atlas] .bp-rowmain");
    assert.equal(await view(), "detail");
    await click("#live-panel .bp-back");
    assert.equal(await view(), "activity");
    // A Claude Code session opens in Claude, closed again from the window's own close button.
    await click("#live-panel .bp-row[data-row=claude] .bp-rowmain");
    await click("#live-panel [data-action=claude]");
    await el("dialog.pv .ax-claude").waitFor();
    assert.match(await el("dialog.pv .cl-head").innerText(), /Organize the component library/);
    await click("dialog.pv .ax-lights .close");
    await el("dialog.pv").waitFor({ state: "hidden" });
    await click("#live-panel .bp-back");
    assert.equal(await view(), "activity");
    await tab("sessions");
    await click("#live-panel .bp-trow[data-row=gallery] .bp-rowmain");
    assert.equal(await view(), "conversation");
    // Open in Codex brings the thread forward in Codex's own window, and Esc returns to the panel.
    await click("#live-panel .bp-dfoot [data-action=codex]");
    await el("dialog.pv .ax-codex").waitFor();
    assert.match(await el("dialog.pv .cx-head").innerText(), /Build the photo gallery/);
    assert.ok(await page.evaluate(() => { const r = document.querySelector("dialog.pv .pv-window").getBoundingClientRect(); return r.left >= 0 && r.top >= 0 && r.right <= innerWidth && r.bottom <= innerHeight }));
    await page.keyboard.press("Escape");
    await el("dialog.pv").waitFor({ state: "hidden" });
    // With a mouse, focus returns to Open in Codex even though the panel redrew it while Codex was open.
    // A touch screen leaves focus alone, so the finger goes back instead.
    if (await page.evaluate(() => matchMedia("(pointer: coarse)").matches)) await click("#live-panel .bp-back");
    else {
      await page.waitForFunction(() => document.activeElement?.matches("#live-panel .bp-dfoot [data-action=codex]"), null, { timeout: 2000 });
      await page.keyboard.press("Escape");
    }
    assert.equal(await view(), "sessions");
    await tab("review");
    await click("#live-panel [data-action=auto-clean]");
    assert.equal(await view(), "confirm");
    assert.match(await el("#live-panel .bp-confirm").innerText(), /Sketchpad/);
    await click("#live-panel .bp-confirm [data-action=back]");
    assert.equal(await view(), "review");

    // A local site opens in the preview window and Escape returns to the panel.
    await tab("previews");
    await el("#live-panel .bp-pmain[data-action=site]").first().click();
    const viewer = el("dialog.pv");
    await viewer.waitFor({ state: "visible" });
    assert.match(await viewer.locator(".pv-frame iframe").getAttribute("src"), /^\/demo\/atlas\//);
    assert.match(await viewer.locator(".pv-address input").inputValue(), /^localhost:5173/);
    await viewer.locator(".pv-frame iframe").contentFrame().locator("body").waitFor();
    await page.keyboard.press("Escape");
    await viewer.waitFor({ state: "hidden" });
    assert.equal(await view(), "previews");

    // ⌘1–5 switch pages from anywhere in the panel, like the app.
    await el("#live-panel .bp-tab[data-page=previews]").focus();
    for (const [i, name] of panels.entries()) {
      await page.keyboard.press("Control+" + (i + 1));
      assert.equal(await view(), name);
    }
    await click(".product .appearance");
    assert.equal(await el("#live-panel").getAttribute("data-scheme"), "light");
    assert.equal(await el(".product .appearance").getAttribute("aria-pressed"), "true");
    // The bollard in the menu bar counts servers, and closes and reopens the panel hanging from it.
    if (await el(".status-item").isVisible()) {
      const [icon, hung] = await Promise.all([".status-item", "#live-panel"].map((s) => el(s).boundingBox()));
      assert.ok(Math.abs(icon.x + icon.width / 2 - hung.x - hung.width / 2) < 2, "The panel hangs centered under its icon");
      assert.equal(await el(".status-item").innerText(), "5");
      await click(".status-item");
      await el("#live-panel").waitFor({ state: "hidden" });
      assert.equal(await el(".status-item").getAttribute("aria-expanded"), "false");
      await page.keyboard.press("Control+Alt+KeyB");
      assert.ok(await el("#live-panel").isVisible());
    }
    // A phone hands the page to the Mac instead of downloading an app it can't open.
    const phone = await page.evaluate(() => matchMedia("(hover: none) and (pointer: coarse)").matches);
    assert.equal(await el(".actions .send").isVisible(), phone);
    assert.equal(await el(".actions [data-download]").isVisible(), !phone);
    await click("header a[href='#demo']");
    assert.ok(await el("#live-panel").isVisible());
    // Links can open the panel on a screen and appearance.
    await open(new URL("?view=conversation&appearance=light", base));
    assert.equal(await view(), "conversation");
    assert.equal(await el("#live-panel").getAttribute("data-scheme"), "light");
    await el("#live-panel .bp-back").focus();
    await page.keyboard.press("Escape");
    assert.equal(await view(), "sessions");
    assert.equal(await el("#tour").count(), 0);
    // The story sections mount their own live panels; a recent screenshot pops out into the preview window.
    await open(url);
    for (const [mount, name] of [["#previews-demo", "previews"], ["#session-demo", "sessions"], ["#cleanup-demo", "review"]]) {
      await el(mount).scrollIntoViewIfNeeded();
      assert.ok(await el(mount + " .bp-content").evaluate(list => list.children.length > 0), "Empty " + mount);
      assert.equal(await el(mount + " .bp-mount").getAttribute("data-page"), name);
    }
    await el(".terminal-body").scrollIntoViewIfNeeded();
    assert.match(await el(".terminal-body").innerText(), /--free-port[\s\S]*3001/);
    await el("#previews-demo .bp-cap").first().click();
    await el("dialog.pv .pv-photo img").waitFor();
    assert.ok(await el("dialog.pv .pv-photo img").evaluate(node => node.complete && node.naturalWidth ? true : new Promise(done => {
      node.addEventListener("load", () => done(node.naturalWidth > 0), { once: true });
      node.addEventListener("error", () => done(false), { once: true });
    })));
    // The same controls as the app's screenshot window: position, Show in Finder and the filmstrip.
    assert.equal(await el("dialog.pv .pv-count").innerText(), "1 / 2");
    await click("dialog.pv [data-pv=older]");
    assert.equal(await el("dialog.pv .pv-count").innerText(), "2 / 2");
    await click("dialog.pv [data-pv=finder]");
    assert.match(await el("dialog.pv .pv-toast").innerText(), /in Finder/);
    await page.keyboard.press("Escape");
    await el("dialog.pv").waitFor({ state: "hidden" });
    // A click inside the previewed page closes the window's menu too. Phones show no menus there.
    await el("#previews-demo [data-action=site]").first().click();
    await el("dialog.pv iframe").waitFor();
    if (await el("dialog.pv [data-pv=more]").isVisible()) {
      await click("dialog.pv [data-pv=more]");
      assert.ok(await el("dialog.pv .pv-menu").isVisible());
      const frame = await el("dialog.pv iframe").boundingBox();
      await page.mouse.click(frame.x + frame.width / 2, frame.y + frame.height / 2);
      assert.ok(await el("dialog.pv .pv-menu").isHidden());
    }
    await page.keyboard.press("Escape");
    await el("dialog.pv").waitFor({ state: "hidden" });
    await click("[data-copy=brew-code]");
    assert.equal((await copy()).split("\n").length, 2);
    assert.ok(await page.evaluate(() => document.documentElement.scrollWidth <= innerWidth));
    assert.deepEqual(errors, []);
    console.log("PASS", engine, width + "×" + height, "live panel, preview window, keyboard, deep links, clipboard and cutouts");
  } finally { await page.close() }
}

// The rest runs with reduced motion. This opens the page with motion on.
async function opening(browser) {
  const page = await browser.newPage({ viewport: { width: 1440, height: 900 } });
  try {
    await page.goto(base.href, { waitUntil: "load", timeout: 60000 });
    for (let open = 0; open < 2; open++) {
      await page.locator(".status-item[aria-expanded=true]").waitFor();
      const moving = await page.evaluate(() => document.getAnimations().map((a) => a.effect.target).filter((t) => t.closest("#live-panel")).map((t) => t.className));
      if (open) assert.ok(moving.length > 5, "The panel animates open");
      assert.ok(!moving.some((name) => /bp-glass/.test(name)), "The hidden dock glass stays out of the opening");
      if (open) break;
      await page.locator(".status-item").click();
      await page.locator("#live-panel").waitFor({ state: "hidden" });
      await page.locator(".status-item").click();
    }
    console.log("PASS", engine, "opening motion");
  } finally { await page.close() }
}

(async () => {
  const browser = await playwright[engine].launch({ headless: true });
  try {
    await opening(browser);
    for (const size of [[1440, 900], [1280, 720], [390, 844], [375, 812], [812, 375], [568, 320]]) {
      await inspect(browser, ...size);
    }
  } finally { await browser.close() }
})().catch(error => { console.error(error); process.exitCode = 1 });
