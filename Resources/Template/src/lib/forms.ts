import { existsSync, readFileSync } from "node:fs";
import { resolve } from "node:path";
import { parseForms, type SiteForm } from "./form-fields.ts";

/**
 * The forms in the site's `forms.json` (#2946). A site with no such file has none. One that isn't
 * valid JSON gives a warning in the build's log and counts as empty, as `utm-codes.json` does: a
 * file that somebody edited by hand must not stop the build.
 */
export function readForms(siteRoot: string = process.cwd()): SiteForm[] {
  const path = resolve(siteRoot, "forms.json");
  if (!existsSync(path)) return [];
  try {
    return parseForms(JSON.parse(readFileSync(path, "utf-8")));
  } catch (error) {
    console.warn(`[anglesite-forms] forms.json can't be read: ${error}`);
    return [];
  }
}
