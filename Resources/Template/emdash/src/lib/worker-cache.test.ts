import { test } from "node:test";
import assert from "node:assert/strict";
import {
  ARTICLE_CACHE_MAX_AGE_SECONDS,
  articleCacheOptions,
  cloudflareConfigCacheEnabled,
} from "./worker-cache.ts";

// The shape `CloudflareConfigScript` writes (#2081).
const cloudflareConfig = (enabled: string) => `import { bindings, defineConfig, triggers } from "cf/config";

export default defineConfig({
  worker: {
    name: "news",
    entrypoint: "./src/worker.ts",
    observability: { enabled: true },
    cache: { enabled: ${enabled} },
    triggers: [
      triggers.scheduled({ schedule: "* * * * *" }),
    ],
  },
});
`;

test("the cache is on only when cloudflare.config.ts says so", () => {
  assert.equal(cloudflareConfigCacheEnabled(cloudflareConfig("true")), true);
  assert.equal(cloudflareConfigCacheEnabled(cloudflareConfig("false")), false);
  assert.equal(cloudflareConfigCacheEnabled(undefined), false);
  assert.equal(cloudflareConfigCacheEnabled(""), false);
});

test("in cloudflare.config.ts, observability, a comment or another value doesn't turn the cache on", () => {
  assert.equal(cloudflareConfigCacheEnabled("    observability: { enabled: true },\n"), false);
  assert.equal(cloudflareConfigCacheEnabled("    // cache: { enabled: true },\n"), false);
  assert.equal(cloudflareConfigCacheEnabled('    cache: { enabled: "true" },\n'), false);
  assert.equal(cloudflareConfigCacheEnabled("    cache: { enabled: true, ttl: 5 },\n"), false);
});

test("an article page keeps EmDash's tags and adds a max-age", () => {
  const lastModified = new Date("2026-10-01T00:00:00Z");
  assert.deepEqual(articleCacheOptions({ tags: ["01J"], lastModified }), {
    tags: ["01J"], lastModified, maxAge: ARTICLE_CACHE_MAX_AGE_SECONDS,
  });
  assert.deepEqual(articleCacheOptions(undefined), { maxAge: ARTICLE_CACHE_MAX_AGE_SECONDS });
});
