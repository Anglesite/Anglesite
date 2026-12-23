/**
 * The pre-deploy check's opt-in look at the site's Markdown source for plain punctuation
 * (#2557): see `typography-check.ts` for what it finds and how a file is fixed.
 *
 * Kept apart from `typography-check.ts`, and free of any import of polytypo, because every app-owned
 * script syncs into an existing site before that site has installed polytypo: the deploy scan
 * must still run there. So this module reads only `anglesite.json`, and loads the check itself
 * with a dynamic `import()` only for a site that asked for it. When polytypo isn't installed (or
 * the check fails in any other way) it reports nothing and says why on stderr, which keeps the
 * `--json` report on stdout intact. These are advisories, never blockers, so a check that can't
 * run must never stop a publish.
 */
import { readAnglesiteConfig, type AnglesiteTypographyConfig } from "./anglesite-config";
import type { Issue } from "./gate-checks";

/** `anglesite.json`'s `typography` value, as `readAnglesiteConfig` returns it. */
type TypographySetting = AnglesiteTypographyConfig | boolean | undefined;

/**
 * Whether the owner asked for the source check: `"typography": { "sourceCheck": true }`, with
 * typography itself not turned off. The shorthand `true`/`false` never turns it on.
 */
export function typographySourceCheckEnabled(config: TypographySetting): boolean {
  if (typeof config !== "object" || config === null || Array.isArray(config)) return false;
  return config.enabled !== false && config.sourceCheck === true;
}

/** The part of `typography-check.ts` this module uses. */
export interface TypographyCheckModule {
  typographySourceIssues(
    options: { root?: string; config?: TypographySetting },
    warn: (message: string) => void,
  ): Issue[];
}

const loadCheck = (): Promise<TypographyCheckModule> => import("./typography-check.ts");

/**
 * One `typography-source` warning per Markdown file under `root` with punctuation the build
 * fixes, or none when the site hasn't opted in, polytypo isn't installed, or the check fails.
 * `load` and `warn` are for tests.
 */
export async function checkTypographySource(
  root: string,
  load: () => Promise<TypographyCheckModule> = loadCheck,
  warn: (message: string) => void = (message) => console.error(message),
): Promise<Issue[]> {
  const config = readAnglesiteConfig(root).typography;
  if (!typographySourceCheckEnabled(config)) return [];
  let check: TypographyCheckModule;
  try {
    check = await load();
  } catch (err) {
    const code = (err as { code?: string }).code;
    warn(
      code === "ERR_MODULE_NOT_FOUND"
        ? "[typography] The punctuation check is on, but this site hasn't installed polytypo yet, so it was skipped."
        : `[typography] The punctuation check couldn't start, so it was skipped: ${err instanceof Error ? err.message : String(err)}`,
    );
    return [];
  }
  try {
    return check.typographySourceIssues({ root, config }, warn);
  } catch (err) {
    warn(`[typography] The punctuation check stopped, so it was skipped: ${err instanceof Error ? err.message : String(err)}`);
    return [];
  }
}
