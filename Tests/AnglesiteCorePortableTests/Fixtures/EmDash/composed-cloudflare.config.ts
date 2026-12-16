// Written by Anglesite for this EmDash site (#2103, #2081). App-owned: it lives in the site's
// Config/, never in its repository, and is rewritten on every publish.
import { bindings, defineConfig, exports, triggers } from "cf/config";

export default defineConfig({
  worker: {
    name: "anglesite-check",
    compatibilityDate: "2026-07-15",
    compatibilityFlags: ["nodejs_compat"],
    entrypoint: "./src/worker.ts",
    observability: { enabled: true },
    cache: { enabled: false },
    triggers: [
      triggers.scheduled({ schedule: "* * * * *" }),
      triggers.queue({ name: "anglesite-check-webmention", maxBatchSize: 10, maxBatchTimeout: 30, maxRetries: 3 }),
    ],
    env: {
      DB: bindings.d1({ name: "anglesite-check-cms", id: "00000000-0000-4000-8000-000000002162" }),
      MEDIA: bindings.r2({ name: "anglesite-check-cms-media" }),
      SESSION: bindings.kv({ id: "00000000000000000000000000002162" }),
      AUTH_DB: bindings.d1({ name: "anglesite-check-social", id: "00000000-0000-4000-8000-000000002163" }),
      WEBMENTION_INBOX: bindings.d1({ name: "anglesite-check-social", id: "00000000-0000-4000-8000-000000002163" }),
      WEBMENTION_QUEUE: bindings.queue({ name: "anglesite-check-webmention" }),
      SOCIAL_KV: bindings.kv({ id: "00000000000000000000000000002163" }),
      ACTOR: bindings.durableObject({ worker: "anglesite-check", exportName: "ActivityPubObject" }),
      SITE_URL: bindings.text("https://example.com"),
      AP_DISPLAY_NAME: bindings.text("Anglesite Check"),
    },
    exports: {
      ActivityPubObject: exports.durableObject({ storage: "sqlite" }),
    },
  },
});
