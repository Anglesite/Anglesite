// The newsletter's subscribe Worker. docs/newsletter-setup.md says how to publish it.
import { defineConfig } from "cf/config";

export default defineConfig({
  worker: {
    name: "newsletter-subscribe",
    compatibilityDate: "2026-07-15",
    entrypoint: "./subscribe-worker.js",
    observability: { enabled: true, headSamplingRate: 1 },
  },
});
