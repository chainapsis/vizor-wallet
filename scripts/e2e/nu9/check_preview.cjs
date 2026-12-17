// Optional browser regression check. With Playwright and its Chromium installed:
// node scripts/e2e/nu9/check_preview.cjs http://127.0.0.1:8001/
const assert = require("node:assert/strict");
const { chromium } = require("playwright");

async function check(page) {
  const still = page.locator("#still");
  const status = page.locator("dialog [role=status]");
  const bob = page.locator("#flow-03 .thumb").first();
  const alice = page.locator("#flow-05 .thumb").nth(3);
  const target = new URL(await alice.getAttribute("href"), page.url()).href;
  const ready = async () => {
    await still.waitFor({ state: "visible" });
    await still.evaluate(image => image.decode());
    assert.equal(await still.getAttribute("alt"), await page.locator("#frame-title").textContent());
    return still.getAttribute("src");
  };

  await bob.click();
  const original = await ready();
  await page.locator("#close").click();

  // Hold Alice's image until after the viewer has selected the next step.
  let release;
  const delay = new Promise(resolve => { release = resolve; });
  await page.route(target, async route => {
    await delay;
    await route.continue();
  }, { times: 1 });
  const started = page.waitForRequest(target);
  await alice.click();
  await started;
  try {
    assert.notEqual(original, target);
    assert.equal(await still.isVisible(), false, "Bob's QR must disappear immediately");
    assert.equal(await status.textContent(), "Loading keyframe…");
    assert.equal(await page.locator("#open").getAttribute("href"), target);
    await page.keyboard.press("ArrowRight");
    const next = await ready();
    assert.notEqual(next, target);
    const finished = page.waitForResponse(target);
    release();
    await (await finished).finished();
    assert.equal(await ready(), next);
  } finally {
    release();
  }

  // A failed request must also leave no QR on screen. Moving away and back retries it.
  await page.route(target, route => route.abort(), { times: 1 });
  await page.locator("#back").click();
  await status.filter({ hasText: "Could not load" }).waitFor();
  assert.equal(await still.isVisible(), false);
  await page.locator("#forward").click();
  await ready();
  await page.locator("#back").click();
  assert.equal(await ready(), target);
}

(async () => {
  const browser = await chromium.launch({ executablePath: process.env.CHROMIUM });
  try {
    const page = await browser.newPage();
    await page.goto(process.argv[2] || "http://127.0.0.1:8001/");
    await check(page);
    console.log("PASS delayed, out-of-order and failed keyframe requests");
  } finally {
    await browser.close();
  }
})().catch(error => {
  console.error(error);
  process.exitCode = 1;
});
