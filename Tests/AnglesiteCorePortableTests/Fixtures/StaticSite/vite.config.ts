import { cloudflare } from "@cloudflare/vite-plugin";
import { defineConfig } from "vite";

export default defineConfig({ cacheDir: ".vite", publicDir: "../../dist", plugins: [cloudflare()] });
