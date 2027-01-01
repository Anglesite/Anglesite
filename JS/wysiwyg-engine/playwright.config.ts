import { defineConfig } from "@playwright/test";

export default defineConfig({
  testDir: "./e2e",
  timeout: 30_000,
  webServer: {
    command: "node e2e/static-server.mjs",
    url: "http://127.0.0.1:4173/fixture.html",
    reuseExistingServer: !process.env.CI,
  },
  use: {
    baseURL: "http://127.0.0.1:4173",
  },
  projects: [
    { name: "chromium", use: { browserName: "chromium" } },
    // The app's web views are WebKit. What differs there is MathML, and the caret beside an element that can't be edited.
    { name: "webkit", use: { browserName: "webkit" }, testMatch: ["formula.spec.ts", "equation-canvas.spec.ts"] },
  ],
});
