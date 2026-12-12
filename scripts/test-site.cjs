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
  // The live panel reports which screen it shows; the tour mirrors it into the URL.
  const view = () => el("#live-panel").getAttribute("data-view");
  const tab = async name => {
    await el(`.bp-tab[data-page=${name}]`).click();
    assert.equal(await el(`.bp-tab[data-page=${name}]`).getAttribute("aria-current"), "page");
  };
  const tour = async (name, light = false) => {
    assert.equal(await view(), name);
    assert.equal(new URL(page.url()).searchParams.get("view"), name);
    assert.equal(new URL(page.url()).searchParams.get("appearance"), light ? "light" : null);
    assert.equal(new URL(page.url()).hash, "#tour");
    assert.ok(await el("#tour").isVisible());
    assert.ok(await el("#tour").evaluate(dialog => dialog.scrollWidth <= dialog.clientWidth + 1));
    if (height >= 320 && width > height || height >= 700) {
      assert.ok(await el("#tour").evaluate(dialog => dialog.scrollHeight <= dialog.clientHeight + 1),
        "Clipped " + name + " dialog at " + width + "×" + height + ": " + await el("#tour").evaluate(dialog => dialog.scrollHeight + " > " + dialog.clientHeight));
    }
  };
  try {
    const url = new URL("?via=checking#top", base);
    await open(url);
    assert.ok(await page.evaluate(() => document.documentElement.scrollWidth <= innerWidth));
    const downloads = await el("[data-download]").evaluateAll(links => links.map(link => link.href));
    assert.deepEqual(downloads, Array(2).fill("https://github.com/fortunexbt/bollard/releases/download/v4.0.1/Bollard-4.0.1.dmg"));
    assert.ok(await page.evaluate(() => [...document.images].every(image => !image.complete || image.naturalWidth > 0)));
    for (const name of panels) {
      await tab(name);
      assert.equal(await view(), name);
      assert.ok(await el("#live-panel .bp-content").evaluate(list => list.children.length > 0), "Empty " + name);
    }
    await tab("activity");
    await click("#live-panel .bp-meter[data-metric=cpu]");
    assert.equal(await view(), "cpu");
    await click("#live-panel [data-action=close-metric]");
    await click("#live-panel .bp-row[data-row=atlas] .bp-rowmain");
    assert.equal(await view(), "detail");
    await click("#live-panel .bp-back");
    assert.equal(await view(), "activity");
    await tab("sessions");
    await click("#live-panel .bp-trow[data-row=gallery] .bp-rowmain");
    assert.equal(await view(), "conversation");
    await page.keyboard.press("Escape");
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

    await click(".tour-label");
    await tour("previews");
    for (let i = 0; i < panels.length; i++) {
      await page.keyboard.press(String(i + 1));
      await tour(panels[i]);
    }
    await page.keyboard.press("ArrowDown");
    await tour("activity");
    await page.keyboard.press("ArrowUp");
    await tour("review");
    await click(".appearance");
    await tour("review", true);
    assert.equal(await el("#live-panel").getAttribute("data-scheme"), "light");
    await click(".share");
    const link = new URL(await copy());
    assert.equal(link.searchParams.get("via"), "checking");
    assert.equal(link.href, page.url());
    await click(".dismiss");
    await page.waitForURL(url.href);
    assert.ok(await el("#hero-slot #live-panel").count());
    await open(link);
    await tour("review", true);
    await open(new URL("?view=conversation#tour", base));
    await tour("conversation");
    await page.keyboard.press("Escape");
    await tour("sessions");
    await page.keyboard.press("Escape");
    assert.ok(!(await el("#tour").isVisible()));
    await open(url);
    for (const image of await el(".cutout img").all()) {
      await image.scrollIntoViewIfNeeded();
      // Lazy images may not have started loading yet, and Firefox rejects decode() until they do.
      assert.ok(await image.evaluate(node => node.complete && node.naturalWidth ? true : new Promise(done => {
        node.addEventListener("load", () => done(node.naturalWidth > 0), { once: true });
        node.addEventListener("error", () => done(false), { once: true });
      })));
    }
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
    console.log("PASS", engine, width + "×" + height, "live panel, preview window, keyboard, share, clipboard and cutouts");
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
