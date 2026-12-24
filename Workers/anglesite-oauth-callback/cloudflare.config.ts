import { defineConfig } from "cf/config";

export default defineConfig({
  worker: {
    name: "anglesite-oauth-callback",
    compatibilityDate: "2025-06-01",
    entrypoint: "src/worker.ts",
    observability: { enabled: true },
    // Deployed by the app maintainer (DNS + `npm run deploy`) — the redirect URI registered
    // with Cloudflare's OAuth client (CloudflareOAuthConfiguration.redirectURI) and the
    // Associated Domain in Resources/AnglesiteMobile.entitlements both point here.
    domains: ["auth.anglesite.dwk.io"],
  },
});
