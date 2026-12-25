// Runs Anglesite's composed worker.ts (as published) in workerd with local bindings.
import { createRequire } from "node:module";
import { readFileSync, appendFileSync, writeFileSync } from "node:fs";
const T = process.env.TEMPLATE;
const LAB = process.env.LAB;
const req = createRequire(T + "/package.json");
const { convertV4MiniflareOptions, Miniflare, Log, LogLevel } = req("miniflare");
const esbuild = req("esbuild");
const r = await esbuild.build({
  entryPoints: [T + "/worker/worker.ts"], bundle: true, format: "esm", target: "es2022", write: false,
  conditions: ["workerd", "worker", "browser"], external: ["cloudflare:*", "node:*"],
  alias: { "readable-stream": "node:stream" }, platform: "browser", logLevel: "error",
  define: { "process.env.NODE_ENV": '"production"' },
  loader: { ".json": "json" },
});
let code = r.outputFiles[0].text;
if (process.env.FORCE_CAVAGE) { const n = code.length; code = code.replace(/preference === "cavage" \? "cavage" : "rfc9421"/, '"cavage"'); console.log("cavage patch", n !== code.length); }
const f = (n) => readFileSync(`${LAB}/certs/${n}`, "utf8");
const mf = new Miniflare(convertV4MiniflareOptions({
  log: new Log(LogLevel.DEBUG),
  host: "10.77.0.1", port: 8787, upstream: "https://my-site.test",
  handleRuntimeStdio(out, err) { const w = (d) => appendFileSync(`${LAB}/site/runtime.log`, d); out.on("data", w); err.on("data", w); },
  workers: [{
    name: "site", modules: [{ type: "ESModule", path: "worker.js", contents: code }],
    compatibilityDate: "2026-07-15", compatibilityFlags: ["nodejs_compat"],
    d1Databases: { AUTH_DB: "social", WEBMENTION_INBOX: "social", MICROPUB_DB: "social", WEBSUB_DB: "social", MICROSUB_DB: "social" },
    kvNamespaces: ["INBOX_KV", "SOCIAL_KV"], r2Buckets: ["MEDIA"],
    durableObjects: { ACTOR: { className: "ActivityPubObject", useSQLite: true } },
    assets: { directory: `${LAB}/site/assets`, binding: "ASSETS", routerConfig: { has_user_worker: true, invoke_user_worker_ahead_of_assets: true } },
    bindings: {
      SITE_URL: "https://my-site.test", AP_DISPLAY_NAME: "My Test Site", AP_ICON: "/apple-touch-icon.png",
      AP_PUBLISHED: "2026-12-01T00:00:00Z",
      AP_PROFILE: JSON.stringify({ summary: "Bread & bicycles.\n\nSecond paragraph.", image: "/images/banner.jpg", fields: [{ name: "Website", value: "https://my-site.test/" }] }),
      INDIEAUTH_BEARER_TOKENS_SINCE: "2026-12-01T00:00:00Z", MASTODON_API: "true", MASTODON_API_WRITES_SINCE: "2026-12-01T00:00:00Z",
      TOKEN_SIGNING_KEY: "lab-token-signing-key-with-at-least-32-bytes", INDIEAUTH_OWNER_PASSWORD: "lab password",
      AP_PRIVATE_KEY: f("ap.key"), AP_PUBLIC_KEY: f("ap.pub"), AP_PUBLISH_TOKEN: "lab-publish-token",
    },
  }],
  resourcePersistencePath: `${LAB}/site/state`,
}));
await mf.ready; console.log("ready");
