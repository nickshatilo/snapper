import { defineConfig } from "@playwright/test";

export default defineConfig({
  testDir: "./tests",
  fullyParallel: true,
  // Leaves one of the CI runner's four CPUs free for the tests that wait on real timers.
  workers: process.env.CI ? 3 : undefined,
  use: { baseURL: "https://snapper.test" },
  projects: [
    { name: "chromium", use: { browserName: "chromium", viewport: { width: 1280, height: 900 } } },
    { name: "webkit", use: { browserName: "webkit", viewport: { width: 390, height: 844 }, hasTouch: true } }
  ],
});
