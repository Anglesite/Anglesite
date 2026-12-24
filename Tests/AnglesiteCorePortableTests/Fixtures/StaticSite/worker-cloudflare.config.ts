// Written by Anglesite for this site (#2081). App-owned: it lives in the site's Config/,
// never in its repository, and is rewritten on every publish.
import { bindings, defineConfig, exports, triggers } from "cf/config";

export default defineConfig({
  worker: {
    name: "anglesite-check",
    compatibilityDate: "2026-07-15",
    compatibilityFlags: ["nodejs_compat"],
    entrypoint: "../../worker/worker.ts",
    assets: { runWorkerFirst: ["/.well-known/webfinger", "/inbox", "/mcp", "/users", "/users/*"] },
    observability: { enabled: true, headSamplingRate: 1, issues: { enabled: true } },
    triggers: [
      triggers.scheduled({ schedule: "0 * * * *" }),
      triggers.scheduled({ schedule: "*/5 * * * *" }),
      triggers.queue({ name: "anglesite-check-webmention", maxBatchSize: 10, maxBatchTimeout: 30, maxRetries: 3 }),
      triggers.queue({ name: "anglesite-check-websub", maxBatchSize: 10, maxBatchTimeout: 30, maxRetries: 3 }),
      triggers.queue({ name: "anglesite-check-microsub", maxBatchSize: 10, maxBatchTimeout: 30, maxRetries: 3 }),
    ],
    env: {
      ASSETS: bindings.assets(),
      AUTH_DB: bindings.d1({ name: "anglesite-check-social", id: "00000000-0000-4000-8000-000000002081" }),
      WEBMENTION_INBOX: bindings.d1({ name: "anglesite-check-social", id: "00000000-0000-4000-8000-000000002081" }),
      MICROPUB_DB: bindings.d1({ name: "anglesite-check-social", id: "00000000-0000-4000-8000-000000002081" }),
      WEBMENTION_QUEUE: bindings.queue({ name: "anglesite-check-webmention" }),
      WEBSUB_DB: bindings.d1({ name: "anglesite-check-social", id: "00000000-0000-4000-8000-000000002081" }),
      WEBSUB_QUEUE: bindings.queue({ name: "anglesite-check-websub" }),
      MICROSUB_DB: bindings.d1({ name: "anglesite-check-social", id: "00000000-0000-4000-8000-000000002081" }),
      MICROSUB_QUEUE: bindings.queue({ name: "anglesite-check-microsub" }),
      SOCIAL_KV: bindings.kv({ id: "00000000000000000000000000002081" }),
      MEDIA: bindings.r2({ name: "anglesite-check-media" }),
      BLOBS: bindings.r2({ name: "anglesite-check-pod-blobs" }),
      ACTOR: bindings.durableObject({ worker: "anglesite-check", exportName: "ActivityPubObject" }),
      POD: bindings.durableObject({ worker: "anglesite-check", exportName: "SolidPodObject" }),
      INBOX_KV: bindings.kv({ id: "00000000000000000000000000002082" }),
      SEND_EMAIL: bindings.sendEmail({ destinationAddress: "owner@example.com" }),
      SITE_URL: bindings.text("https://example.com"),
      AP_DISPLAY_NAME: bindings.text("Anglesite Check"),
      INBOX_FORWARD_EMAIL: bindings.text("owner@example.com"),
    },
    exports: {
      ActivityPubObject: exports.durableObject({ storage: "sqlite" }),
      SolidPodObject: exports.durableObject({ storage: "sqlite" }),
    },
  },
});
