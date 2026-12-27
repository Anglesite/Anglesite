import { bindings, defineConfig, defineContainer, exports } from "cf/config";

const sandbox = defineContainer({
  name: "anglesite-control-worker-sandbox",
  // src/sandbox.ts starts and stops each site's container and chooses its size.
  schedulingPolicy: "durable-object",
  images: { devserver: { dockerfile: "./Dockerfile" } },
});

export default defineConfig(({ mode }) => ({
  worker: {
    // An owner can choose another name when they deploy, so nothing may refer to this one.
    name: "anglesite-control-worker",
    compatibilityDate: "2026-12-01",
    entrypoint: "src/worker.ts",
    observability: { enabled: true },
    // `npm run dev` reads it from .dev.vars. Declared for a deploy, it would stop the first one,
    // which has to come before the secret (README.md). A later deploy keeps the secret.
    env: mode === "development" ? { CONTROL_API_SECRET: bindings.secret() } : {},
    exports: { Sandbox: exports.durableObject({ storage: "sqlite", container: sandbox }) },
  },
  containers: [sandbox],
}));
