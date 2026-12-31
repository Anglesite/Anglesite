import { getViteConfig } from "astro/config";

export default getViteConfig({
  test: {
    include: ["src/lib/effects-catalog.spec.ts", "src/lib/effects-library.spec.ts", "src/components/content-blocks.spec.ts", "src/components/first-pages.spec.ts", "src/lib/content-blocks.dom.spec.ts"],
  },
});
