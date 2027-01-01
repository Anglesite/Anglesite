import { emdashPluginTest } from "@emdash-cms/plugin-test/config";
import { defineConfig } from "vitest/config";

export default defineConfig({
  plugins: [emdashPluginTest()],
  // Each test starts a server of its own, which took more than vitest's 10 s on a busy CI runner.
  test: { hookTimeout: 30_000 },
});
