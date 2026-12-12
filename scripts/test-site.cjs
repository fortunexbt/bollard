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
  const panel = async (name, modal = false, light = false) => {
    const target = el(modal ? "#tour-image" : "#inline-image");
    const path = "/assets/" + name + (light ? "-light" : "") + ".webp";
    assert.equal(await target.getAttribute("src"), path);
    await target.evaluate(image => image.decode());
    if (modal) {
      assert.equal(new URL(page.url()).searchParams.get("view"), name);
      assert.equal(new URL(page.url()).hash, "#tour");
      assert.ok(await el("#tour").isVisible());
      assert.ok(await el("#tour").evaluate(dialog => dialog.scrollWidth <= dialog.clientWidth + 1));
      if (height >= 320 && width > height || height >= 700) {
        assert.ok(await el("#tour").evaluate(dialog => dialog.scrollHeight <= dialog.clientHeight + 1),
          "Clipped " + name + " dialog at " + width + "×" + height);
      }
    }
  };
  try {
    const url = new URL("?via=checking#top", base);
    await open(url);
    assert.ok(await page.evaluate(() => document.documentElement.scrollWidth <= innerWidth));
    const downloads = await el("[data-download]").evaluateAll(links => links.map(link => link.href));
    assert.deepEqual(downloads, Array(2).fill("https://github.com/fortunexbt/bollard/releases/download/v4.0.1/Bollard-4.0.1.dmg"));
    for (const [index, name] of panels.entries()) {
      await el(".app-shot .tabs button").nth(index).click();
      await panel(name);
    }
    await el(".app-shot .tabs button").first().click();
    await click(".app-shot .cpu");
    await panel("cpu");
    await click(".app-shot .memory");
    await panel("memory");
    await click(".app-shot .jobs");
    await panel("activity");
    await el(".app-shot .tabs button").nth(2).click();
    await click(".app-shot .thread");
    await panel("conversation");
    await click(".app-shot .back");
    await panel("sessions");
    await click(".tour-label");
    await panel("sessions", true);
    for (let i = 0; i < panels.length; i++) {
      await page.keyboard.press(String(i + 1));
      await panel(panels[i], true);
    }
    await page.keyboard.press("ArrowDown");
    await panel("activity", true);
    await page.keyboard.press("ArrowUp");
    await panel("review", true);
    await click(".appearance");
    await panel("review", true, true);
    await click(".share");
    const link = new URL(await copy());
    assert.equal(link.searchParams.get("via"), "checking");
    assert.equal(link.searchParams.get("appearance"), "light");
    assert.equal(link.href, page.url());
    await click(".dismiss");
    await page.waitForURL(url.href);
    await open(link);
    await panel("review", true, true);
    await click(".hotspots .clean");
    await page.waitForURL(url => url.hash === "#cleanup");
    assert.ok(await el("#cleanup-cutout").evaluate(node => node === document.activeElement));
    await el(".app-shot .tabs button").nth(1).click();
    await click(".app-shot .gallery");
    await page.waitForURL(url => url.hash === "#atlas");
    assert.ok(await el("#previews-cutout").evaluate(node => node === document.activeElement));
    for (const image of await el(".cutout img").all()) {
      await image.scrollIntoViewIfNeeded();
      assert.ok(await image.evaluate(async node => { await node.decode(); return node.naturalWidth === 916 }));
    }
    for (const name of ["agent", "free", "owner"]) {
      await click("[data-example=" + name + "]");
      await click("[data-copy=command]");
      assert.equal(await copy(), await el("#command").textContent());
    }
    assert.equal(await copy(), "bollard :5173");
    await click("[data-copy=brew-code]");
    assert.equal((await copy()).split("\n").length, 2);
    await el("details").filter({ has: el("#agent-prompt") }).locator("summary").click();
    await click("[data-copy=agent-prompt]");
    assert.match(await copy(), /share_preview/);
    await click("header [data-tour]");
    await page.keyboard.press("Escape");
    assert.ok(!(await el("#tour").isVisible()));
    assert.ok(await page.evaluate(() => document.documentElement.scrollWidth <= innerWidth));
    assert.deepEqual(errors, []);
    console.log("PASS", engine, width + "×" + height, "panels, projects, keyboard, share, clipboard and cutouts");
  } finally { await page.close() }
}

(async () => {
  const browser = await playwright[engine].launch({ headless: true });
  try {
    for (const size of [[1440, 900], [1280, 720], [390, 844], [375, 812], [812, 375], [568, 320]]) {
      await inspect(browser, ...size);
    }
  } finally { await browser.close() }
})().catch(error => { console.error(error); process.exitCode = 1 });
