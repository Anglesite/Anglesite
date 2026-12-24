import { bindings, defineConfig } from "cf/config";

// Workers Issues relay (#2095 slice 2) — design:
// docs/superpowers/specs/2026-09-30-worker-issues-autofix-design.md §4–§5.
// Deployed by the app maintainer. Receives Workers Issues automation webhooks from registered
// Anglesite sites and files attributed, redacted issues on the catalog repo via a GitHub App.
export default defineConfig({
  worker: {
    name: "anglesite-issues-relay",
    compatibilityDate: "2026-07-15",
    entrypoint: "src/worker.ts",
    observability: { enabled: true },
    domains: ["issues.anglesite.dwk.io"],
    env: {
      // Both made by `cf` on first deploy. SITES holds one entry per registered site (hash of its
      // webhook secret; the KV TTL is the 30-day registration expiry). STATE holds per-fingerprint
      // filing state and the rate-limit counters.
      SITES: bindings.kv({}),
      STATE: bindings.kv({}),
      // The repo @dwk/* package issues are filed on (WorkerCatalogPin.repository).
      TARGET_REPO: bindings.text("davidwkeith/workers"),
      // Comma-separated hostname suffixes a site may register under (§4 allowlist); "*" admits
      // any hostname whose owner passes the domain proof (slice 5).
      ALLOWED_HOST_SUFFIXES: bindings.text("dwk.io"),
      // Global cap on *new* GitHub issues per UTC day (§8 Q4).
      DAILY_NEW_ISSUE_CAP: bindings.text("10"),
      // Per-site cap on accepted deliveries per UTC day (§8 Q4).
      DAILY_SITE_DELIVERY_CAP: bindings.text("50"),
      // Secrets, set after the first deploy with the value on stdin
      // (`npx cf workers secrets update <NAME> --worker anglesite-issues-relay --type secret_text`):
      //   REGISTRATION_TOKEN      pre-shared token the app presents on POST /sites (*.dwk.io rollout)
      //   GITHUB_APP_ID           the filing GitHub App's id
      //   GITHUB_INSTALLATION_ID  its installation on the TARGET_REPO owner
      //   GITHUB_APP_PRIVATE_KEY  its private key as PKCS#8 PEM — GitHub hands out PKCS#1, convert with
      //                           `openssl pkcs8 -topk8 -nocrypt -in app.pem -out app.pkcs8.pem`
    },
  },
});
