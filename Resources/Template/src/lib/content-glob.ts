import { glob as astroGlob } from "astro/loaders";
import type { Loader } from "astro/loaders";

/**
 * Astro's `glob()` loader, for a collection that can be empty. A new site has one post and a
 * collection for each of the other post types, and that is as it must be. Astro warns about each
 * empty collection, once when it loads the site's content and again on every page that asks for
 * the entries, so a site with nothing wrong would fill its log with warnings.
 *
 * Two things make an empty collection an ordinary one:
 * - The loader's own message about an empty or missing folder isn't logged. Every other message is.
 * - The collection is put in the store with no entries. Astro takes a collection that was never
 *   written to for one that `content.config.ts` doesn't declare.
 */
export function glob(options: Parameters<typeof astroGlob>[0]): Loader {
  const loader = astroGlob(options);
  return {
    ...loader,
    load: async (context) => {
      const { logger, store } = context;
      const quiet = Object.create(logger, {
        warn: {
          value: (message: string) => {
            if (!isEmptyCollectionMessage(message)) logger.warn(message);
          },
        },
      }) as typeof logger;
      await loader.load({ ...context, logger: quiet });
      if (store.keys().length === 0) {
        store.set({ id: PLACEHOLDER, data: {} });
        store.delete(PLACEHOLDER);
      }
    },
  };
}

const PLACEHOLDER = "anglesite-empty";

/** Whether `message` only says that a collection's folder has no entries yet. */
export function isEmptyCollectionMessage(message: string): boolean {
  return /^No files found matching "/.test(message) || /^The base directory ".*" does not exist\.$/.test(message);
}
