import { bindings, defineConfig } from "cf/config";

// Zoho OAuth token proxy (#2380). Deployed by the app maintainer. Zoho's device sign-in needs
// the client secret for the token and refresh calls, and a secret in the app binary could be
// extracted, so this Worker holds it and adds it to those two calls. It keeps no state and
// logs no tokens.
export default defineConfig({
  worker: {
    name: "anglesite-zoho-oauth-proxy",
    compatibilityDate: "2026-07-15",
    entrypoint: "src/worker.ts",
    observability: { enabled: true },
    domains: ["zoho.anglesite.dwk.io"],
    env: {
      // The Anglesite client from the Zoho API Console ("Non-browser" type, multi-DC on, with
      // "Use the same OAuth credentials for all data centers"). Empty until it is registered.
      ZOHO_CLIENT_ID: bindings.text(""),
      // Its secret is set after the first deploy, with the value on stdin:
      // `npx cf workers secrets update ZOHO_CLIENT_SECRET --worker anglesite-zoho-oauth-proxy --type secret_text`
    },
  },
});
