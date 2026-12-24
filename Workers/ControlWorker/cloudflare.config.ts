import { bindings, defineConfig, defineContainer, exports } from "cf/config";

const sandbox = defineContainer({
  // The name that Wrangler gave it, so a deploy updates the same application.
  name: "anglesite-control-worker-sandbox",
  // The Dockerfile lives in the Anglesite template repo (NOT this dir).
  // During Deploy-to-Cloudflare, Cloudflare builds and pushes this image.
  image: { reference: "ghcr.io/anglesite/anglesite-devserver:latest" },
  instanceType: "standard-2",
  maxInstances: 10,
});

export default defineConfig({
  worker: {
    name: "anglesite-control-worker",
    compatibilityDate: "2025-06-01",
    compatibilityFlags: ["nodejs_compat"],
    entrypoint: "src/worker.ts",
    observability: { enabled: true },
    env: {
      Sandbox: bindings.durableObject({ worker: "anglesite-control-worker", exportName: "Sandbox" }),
      SITE_DIR: bindings.text("/workspace"),
      ASTRO_PORT: bindings.text("4321"),
      PROXY_PORT: bindings.text("8080"),
      MCP_PORT: bindings.text("4399"),
      // CONTROL_API_SECRET is set after the first deploy, with the value on stdin:
      // `npx cf workers secrets update CONTROL_API_SECRET --worker anglesite-control-worker --type secret_text`
    },
    exports: { Sandbox: exports.durableObject({ storage: "sqlite", container: sandbox }) },
  },
  containers: [sandbox],
});
