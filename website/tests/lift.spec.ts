import { test, expect, type Page } from "@playwright/test";
import { readFile } from "node:fs/promises";
import { join } from "node:path";

// Serve the production output to each engine without a dev server or remote requests.
test.beforeEach(async ({ page }) => {
  await page.route("https://snapper.test/**", route => {
    const { pathname } = new URL(route.request().url());
    return route.fulfill({ path: join("dist", pathname === "/" ? "index.html" : pathname) });
  });
  await page.goto("/");
});

async function download(page: Page) {
  const started = page.waitForEvent("download");
  await page.locator(".save").click();
  const file = await started;
  expect(await file.failure()).toBeNull();
  return readFile(await file.path());
}

test("Lift toggles, honors reduced motion and retains the chosen theme", async ({ page }) => {
  await page.emulateMedia({ reducedMotion: "reduce", colorScheme: "light" });
  const lift = page.locator(".lift");
  await expect(page.locator(".download")).toHaveAttribute("href",
    "https://github.com/nickshatilo/snapper/releases/latest/download/Snapper-latest.dmg");
  await lift.click();
  await expect(lift).toHaveAttribute("aria-pressed", "false");
  await expect(lift.locator(".cutout")).toHaveCSS("transform", "none");
  await lift.press("Enter");
  await expect(lift).toHaveAttribute("aria-pressed", "true");
  await expect(lift.locator(".cutout")).toHaveCSS("transition-duration", "0s");
  await page.locator("#theme").click();
  await page.reload();
  await expect(page.locator("html")).toHaveCSS("color-scheme", "dark");
  for (const width of [320, 390, 680, 768, 1024, 1440]) {
    await page.setViewportSize({ width, height: 850 });
    expect(await page.evaluate(() => document.documentElement.scrollWidth)).toBe(width);
  }
});

test("drag and keyboard resize agree with the downloaded PNG", async ({ page }) => {
  const frame = page.locator(".selection");
  await frame.scrollIntoViewIfNeeded();
  await expect(page.locator("#dimensions")).toContainText("px");
  const rect = (await frame.boundingBox())!;
  const x = rect.x + rect.width / 2;
  const y = rect.y + rect.height / 2;
  await page.mouse.move(x, y);
  await page.mouse.down();
  await page.mouse.move(x + 24, y + 6, { steps: 4 });
  await page.mouse.up();
  expect((await frame.boundingBox())!.x).toBeCloseTo(rect.x + 24, 0);
  await frame.press("Shift+ArrowLeft");
  expect((await frame.boundingBox())!.width).toBeLessThan(rect.width);
  const label = await page.locator("#dimensions").textContent();
  await frame.press("Enter");
  const png = await download(page);
  expect(png.toString("ascii", 1, 4)).toBe("PNG");
  expect(label).toBe(png.readUInt32BE(16) + " × " + png.readUInt32BE(20) + " px");
  await page.keyboard.press("Escape");
  await expect(page.locator(".result")).toBeHidden();
  await expect(page.locator(".capture")).toBeFocused();
  await frame.press("Escape");
  expect((await frame.boundingBox())!.x).toBeCloseTo(rect.x, 0);
});

test("scene changes, capture modes and timer cancellation", async ({ page, hasTouch }) => {
  const change = page.locator(".location");
  if (hasTouch) await change.tap();
  else await change.click();
  await expect(change).toHaveText("Starry peaks");
  const capture = page.locator(".capture");
  await page.locator("select").selectOption("3");
  await capture.click();
  await expect(capture).toContainText("Cancel");
  await capture.click();
  await page.locator("select").selectOption("0");
  for (const [mode, height] of [["screen", 0], ["window", 785], ["scroll", 2976], ["text", null]] as const) {
    await page.locator("#" + mode).check();
    await capture.click();
    const data = await download(page);
    if (height === null) expect(data.toString()).toBe("Starry peaks");
    else {
      expect(data.toString("ascii", 1, 4)).toBe("PNG");
      if (height) expect(data.readUInt32BE(20)).toBe(height);
      else expect(data.readUInt32BE(20)).toBeGreaterThan(0);
    }
    await page.locator(".again").click();
    await expect(capture).toBeFocused();
  }
});

test("keyboard mode switching and delayed capture", async ({ page }) => {
  await page.emulateMedia({ colorScheme: "dark" });
  await expect(page.locator("html")).toHaveCSS("color-scheme", "dark");
  await page.locator("select").selectOption("3");
  const frame = page.locator(".selection");
  await frame.press("5");
  await expect(page.locator("#text")).toBeChecked();
  await page.keyboard.press("Enter");
  await expect(page.locator(".capture")).toContainText("Cancel");
  await expect(page.locator(".save")).toHaveText("Save TXT ↓", { timeout: 6500 });
  await expect(page.locator(".text-result")).toHaveText("Alpine lake");
});

test("Mac app tour switches screenshots without moving the page", async ({ page, hasTouch }) => {
  await page.getByRole("link", { name: "Features" }).click();
  const tour = page.getByRole("group", { name: "Explore the Mac app" });
  const image = tour.locator("img:visible");
  const start = await tour.boundingBox();
  for (const [title, file] of [
    ["Mark up", "markup"], ["Spotlight", "spotlight"], ["Copy text", "text"], ["History", "history"],
  ]) {
    const radio = tour.getByRole("radio", { name: title });
    if (hasTouch) await radio.tap();
    else if (file !== "markup") await page.keyboard.press("ArrowRight");
    else await radio.focus();
    await expect(radio).toBeChecked();
    await expect(image).toHaveAttribute("src", `/app/${file}.webp`);
    await expect(tour.getByRole("link")).toHaveAttribute("href", `/app/${file}.webp`);
    await expect.poll(() => image.evaluate((img: HTMLImageElement) => img.naturalWidth)).toBeGreaterThan(0);
    await image.evaluate((img: HTMLImageElement) => img.decode());
    expect((await tour.boundingBox())!.height).toBe(start!.height);
  }
  await expect(page.locator("#area")).toBeChecked();
});
