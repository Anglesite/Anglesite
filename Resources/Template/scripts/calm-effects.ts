import { existsSync } from "node:fs";
import { fileURLToPath } from "node:url";
import type { AstroUserConfig } from "astro";

type VitePlugin = Extract<NonNullable<NonNullable<AstroUserConfig["vite"]>["plugins"]>[number], { name: string }>;

/**
 * The `@astroanimate/core` components that move without end. Each has a file of the same name in
 * `src/lib/effects/`, which shows the package's component and lets its motion stop.
 */
export const CALM_EFFECTS = ["GridDotsBackground", "InfiniteMarquee", "TypewriterText"] as const;

const PACKAGE_FILE = new RegExp(
  `/@astroanimate/core/dist/components/(${CALM_EFFECTS.join("|")})/\\1\\.astro$`,
);

/**
 * Gives a page our copy of a `CALM_EFFECTS` component when it imports the package's (#2753). The
 * pages of a site are its owner's, and this way their import lines stay as they are.
 */
export function calmEffects(): VitePlugin {
  const ours = fileURLToPath(new URL("../src/lib/effects/", import.meta.url)).replaceAll("\\", "/");
  return {
    name: "anglesite-calm-effects",
    enforce: "pre",
    async resolveId(source, importer, options) {
      if (!CALM_EFFECTS.some((name) => source.includes(name)) || importer?.startsWith(ours)) return null;
      const resolved = await this.resolve(source, importer, { ...options, skipSelf: true });
      const name = resolved?.id.replaceAll("\\", "/").match(PACKAGE_FILE)?.[1];
      if (!name) return resolved;
      const file = `${ours}${name}.astro`;
      return existsSync(file) ? file : resolved;
    },
  };
}
