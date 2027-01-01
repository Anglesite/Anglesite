/** The scripts that go from right to left (Aran is Arabic in the Nastaliq style): https://www.w3.org/International/questions/qa-scripts */
const RIGHT_TO_LEFT = new Set(["Adlm", "Arab", "Aran", "Hebr", "Mand", "Mend", "Nkoo", "Rohg", "Samr", "Syrc", "Thaa", "Yezi"]);

/**
 * The `dir` for a page in `lang`, such as `rtl` for Arabic and Hebrew. `undefined` for a page that goes
 * from left to right, which needs no `dir`, and for a tag that isn't a language.
 *
 * From the script and not from the language, because `az` is Latin, and `az-Arab` and `az-IR` aren't.
 */
export function pageDirection(lang: string): "rtl" | undefined {
  try {
    return RIGHT_TO_LEFT.has(new Intl.Locale(lang).maximize().script ?? "") ? "rtl" : undefined;
  } catch {
    return undefined;
  }
}
