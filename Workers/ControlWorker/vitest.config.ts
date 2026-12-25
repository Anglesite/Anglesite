import { defineConfig } from "vitest/config";

export default defineConfig({
  // The runtime provides this module, and these tests run in Node.
  resolve: {
    alias: { "cloudflare:workers": new URL("./test/cloudflare-workers.ts", import.meta.url).pathname },
  },
  test: {
    include: ["test/**/*.test.ts"],
    // Coverage (#2523): off unless the run passes `--coverage`, as CI does. Report only, no
    // thresholds. `include` lists every source file, so one no test loads shows up at 0%.
    coverage: {
      provider: "v8",
      include: ["src/**/*.ts", "in-guest/**/*.ts"],
      reporter: ["text", "lcov"],
    },
  },
});
