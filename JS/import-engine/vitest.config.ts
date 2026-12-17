import { defineConfig } from "vitest/config";

export default defineConfig({
  test: {
    environment: "jsdom",
    include: ["test/**/*.test.ts"],
    // Coverage (#2523): off unless the run passes `--coverage`, as CI does. Report only, no
    // thresholds. `include` lists every source file, so one no test loads shows up at 0%.
    coverage: {
      provider: "v8",
      include: ["src/**/*.ts"],
      reporter: ["text", "lcov"],
    },
  },
});
