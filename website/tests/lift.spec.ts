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
  await expect(page.locator(".countdown")).toBeVisible();
  await capture.click();
  await expect(page.locator(".countdown")).toBeHidden();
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
    ["Mark up", "markup"], ["Crop", "crop"], ["Find it again", "history"],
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

test("shortcut previews fit the viewport, switch and dismiss", async ({ page, hasTouch }) => {
  await page.getByRole("link", { name: "Shortcuts" }).click();
  const keys = page.locator("#shortcuts summary");
  const open = page.locator("#shortcuts .peek:visible");
  for (const key of await keys.all()) {
    if (hasTouch) await key.tap();
    else await key.click();
    await expect(open).toHaveCount(1);
    await expect(open).toBeInViewport({ ratio: .99 });
  }
  await expect(open).toContainText("Return");
  await page.locator("h1").click();
  await expect(open).toHaveCount(0);
  await keys.nth(1).press("Enter");
  await expect(open).toContainText("Space");
  await page.keyboard.press("Escape");
  await expect(open).toHaveCount(0);
  await expect(keys.nth(1)).toBeFocused();
});

test("enlarging a capture keeps the selected feature and restores keyboard focus", async ({ page, hasTouch }) => {
  await page.emulateMedia({ reducedMotion: "reduce" });
  await page.getByRole("link", { name: "Features" }).click();
  const history = page.getByRole("radio", { name: "Find it again" });
  await history.check();
  const shot = page.locator("#tools a:visible");
  if (hasTouch) await shot.tap();
  else await shot.click();
  const viewer = page.getByRole("dialog");
  await expect(viewer).toBeVisible();
  await expect(viewer.locator("img")).toHaveAttribute("src", "/app/history.webp");
  expect(await viewer.evaluate(el => el.getAnimations().length)).toBe(0);
  const pane = viewer.locator(".enlarged");
  expect(await pane.evaluate(el => el.scrollWidth === el.clientWidth)).toBe(true);
  await viewer.getByRole("button", { name: "Zoom in" }).click();
  expect(await pane.evaluate(el => el.scrollWidth > el.clientWidth)).toBe(true);
  await viewer.getByRole("button", { name: "Zoom out" }).click();
  await viewer.getByRole("button", { name: "Close screenshot" }).click();
  await expect(viewer).toBeHidden();
  await shot.press("Enter");
  await expect(viewer).toBeVisible();
  await page.keyboard.press("Escape");
  await expect(viewer).toBeHidden();
  await expect(history).toBeChecked();
  await expect(shot).toBeFocused();
});

test("tapping the photo moves the selection and keeps its size", async ({ page, hasTouch }) => {
  const art = page.locator(".art");
  const frame = page.locator(".selection");
  await art.scrollIntoViewIfNeeded();
  const before = (await frame.boundingBox())!;
  const image = (await art.boundingBox())!;
  const position = { x: 16, y: image.height / 2 };
  if (hasTouch) await art.tap({ position });
  else await art.click({ position });
  const after = (await frame.boundingBox())!;
  expect(after.x).toBeCloseTo(image.x, 0);
  expect(after.width).toBe(before.width);
  expect(after.height).toBe(before.height);
  await expect(frame).toBeFocused();
  await frame.press("Escape");
  expect((await frame.boundingBox())!.x).toBeCloseTo(before.x, 0);
});

test("the balloon cutout snaps into its opening and lifts out again", async ({ page }) => {
  await page.emulateMedia({ reducedMotion: "reduce" });
  const lift = page.locator(".lift");
  const piece = page.locator(".cutout");
  await piece.scrollIntoViewIfNeeded();
  const hole = (await page.locator(".space").boundingBox())!;
  const card = (await piece.boundingBox())!;
  await page.mouse.move(card.x + card.width / 2, card.y + card.height / 2);
  await page.mouse.down();
  await page.mouse.move(hole.x + hole.width / 2, hole.y + hole.height / 2, { steps: 6 });
  await page.mouse.up();
  await expect(lift).toHaveAttribute("aria-pressed", "false");
  await expect(piece).toHaveCSS("transform", "none");
  await piece.click();
  await expect(lift).toHaveAttribute("aria-pressed", "true");
  await expect(page.locator(".carrier")).toHaveCSS("transform", "none");
});

test("corner loupe and print details track the exported crop", async ({ page, hasTouch }) => {
  await page.emulateMedia({ reducedMotion: "reduce" });
  const demo = page.locator(".desktop");
  await demo.scrollIntoViewIfNeeded();
  const grip = (await page.locator('[data-corner="se"]').boundingBox())!;
  await page.mouse.move(grip.x + grip.width / 2, grip.y + grip.height / 2);
  await page.mouse.down();
  await page.mouse.move(grip.x + 37, grip.y + 21);
  const lens = demo.locator(".lens");
  await expect(lens).toBeVisible();
  expect(await lens.locator("canvas").evaluate((el: HTMLCanvasElement) =>
    el.getContext("2d")!.getImageData(96, 96, 1, 1).data[3])).toBe(255);
  await page.mouse.up();
  await expect(lens).toBeHidden();
  const dimensions = await page.locator("#dimensions").textContent();
  await page.locator(".capture").click();
  const print = page.locator(".print");
  await expect(print.locator(".front")).toBeVisible();
  await expect(print.locator(".reverse")).toBeHidden();
  if (hasTouch) await print.tap();
  else await print.press("Enter");
  await expect(print.locator(".front")).toBeHidden();
  await expect(print.locator(".reverse")).toContainText(dimensions!);
  await expect(print.locator(".reverse")).toContainText("Snapper-1.png");
  const png = await download(page);
  expect(dimensions).toBe(png.readUInt32BE(16) + " × " + png.readUInt32BE(20) + " px");
  await page.locator(".again").click();
  await page.locator(".capture").click();
  await expect(print).toHaveAttribute("aria-pressed", "false");
  await expect(print.locator(".serial")).toHaveText("02");
});

test("stickers peel, drag, nudge and return without toggling the photo", async ({ page, hasTouch }) => {
  await page.emulateMedia({ reducedMotion: "reduce" });
  const ghost = page.getByRole("button", { name: "Ghost sticker" });
  const tray = (await ghost.boundingBox())!;
  if (hasTouch) await ghost.tap();
  else await ghost.click();
  await expect(ghost).toHaveAttribute("aria-pressed", "true");
  const stuck = (await ghost.boundingBox())!;
  expect(stuck.y).toBeLessThan(tray.y);
  await ghost.press("ArrowLeft");
  expect((await ghost.boundingBox())!.x).toBeCloseTo(stuck.x - 8, 0);
  await ghost.press("Escape");
  await expect(ghost).toHaveAttribute("aria-pressed", "false");
  const home = (await ghost.boundingBox())!;
  await page.mouse.move(home.x + home.width / 2, home.y + home.height / 2);
  await page.mouse.down();
  await page.mouse.move(home.x + home.width / 2 - 36, home.y + home.height / 2 - 64, { steps: 3 });
  await page.mouse.up();
  await expect(ghost).toHaveAttribute("aria-pressed", "true");
  expect((await ghost.boundingBox())!.x).toBeCloseTo(home.x - 36, 0);
  await expect(page.locator(".lift")).toHaveAttribute("aria-pressed", "true");
});

test("a pinned sample stays put, can be moved and can be replaced by a text pin", async ({ page, hasTouch }) => {
  await page.emulateMedia({ reducedMotion: "reduce" });
  const pin = page.locator(".pin");
  const ref = page.locator(".reference");
  await page.locator(".capture").click();
  if (hasTouch) await pin.tap();
  else await pin.click();
  await expect(ref.locator("canvas")).toBeVisible();
  await expect(page.locator(".result")).toBeHidden();
  const start = (await ref.boundingBox())!;
  await page.locator("h1").scrollIntoViewIfNeeded();
  expect((await ref.boundingBox())!.y).toBeCloseTo(start.y, 0);
  await page.mouse.move(start.x + start.width / 2, start.y + start.height / 2);
  await page.mouse.down();
  await page.mouse.move(start.x + start.width / 2 - 64, start.y + start.height / 2 - 64, { steps: 4 });
  await page.mouse.up();
  const end = (await ref.boundingBox())!;
  expect(end.y).toBeCloseTo(start.y - 64, 0);
  expect(end.height).toBeCloseTo(start.height, 0);
  await ref.locator(".move-pin").press("ArrowUp");
  expect((await ref.boundingBox())!.y).toBeCloseTo(end.y - 10, 0);
  await page.locator("#text").check();
  await page.locator(".capture").click();
  await pin.click();
  await expect(ref.locator("strong")).toHaveText("Alpine lake");
  await expect(ref.locator("canvas")).toBeHidden();
  await ref.locator(".move-pin").press("Escape");
  await expect(ref).toBeHidden();
});

test("shutter sound is opt-in and resets on reload", async ({ page }) => {
  const sound = page.getByRole("button", { name: "Capture sound" });
  await expect(sound).toHaveAttribute("aria-pressed", "false");
  await sound.click();
  await expect(sound).toHaveAttribute("aria-pressed", "true");
  await page.locator(".capture").click();
  await expect(page.locator(".result")).toBeVisible();
  await page.reload();
  await expect(sound).toHaveAttribute("aria-pressed", "false");
});

test("private details cover, uncover and stay instant from the keyboard", async ({ page, hasTouch }) => {
  const section = page.locator("#private");
  const button = section.getByRole("button");
  const covers = () => section.locator(".private").evaluateAll(all =>
    all.map(el => getComputedStyle(el, "::after").clipPath));
  await button.scrollIntoViewIfNeeded();
  expect(new Set(await covers())).toEqual(new Set(["inset(0px 100% 0px 0px)"]));
  if (hasTouch) await button.tap();
  else await button.click();
  await expect(button).toHaveAttribute("aria-pressed", "true");
  await expect(section.getByRole("status")).toContainText("Covered");
  await expect.poll(covers).toEqual(Array(3).fill("inset(0px)"));
  await button.press("Enter");
  await expect(button).toHaveText("Cover 3 details");
  expect(new Set(await covers())).toEqual(new Set(["inset(0px 100% 0px 0px)"]));
});

test("the selection recovers after the page was very narrow", async ({ page }) => {
  await page.goto("/");
  const size = () => page.locator("#dimensions").textContent();
  await page.locator(".scene").scrollIntoViewIfNeeded();
  await expect(page.locator("#dimensions")).not.toBeEmpty();
  const before = await size();
  const viewport = page.viewportSize()!;
  await page.setViewportSize({ width: 130, height: viewport.height });
  await expect.poll(size).not.toBe(before);
  await page.setViewportSize(viewport);
  await expect.poll(size).toBe(before);
});
