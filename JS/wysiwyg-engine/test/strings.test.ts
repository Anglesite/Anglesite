/// <reference types="node" />
import { describe, it, expect, afterEach } from "vitest";
import { readFileSync } from "node:fs";
import { fileURLToPath } from "node:url";
import { DEFAULT_STRINGS, setStrings, t } from "../src/strings.js";

const SWIFT_TABLE = fileURLToPath(new URL("../../../Sources/AnglesiteApp/WYSIWYGEngineStrings.swift", import.meta.url));

const LITERAL = String.raw`"((?:[^"\\]|\\.)*)"`;
/** One table entry: `"key": String(localized: "<catalog key>"[, defaultValue: "<English>"], comment: "…")`. */
const ENTRY = new RegExp(String.raw`"([^"]+)":\s*String\(localized:\s*${LITERAL}(?:,\s*defaultValue:\s*${LITERAL})?,\s*comment:\s*${LITERAL}\)`, "g");
const unescape = (s: string) => s.replace(/\\(.)/g, "$1");

interface SwiftEntry { catalogKey: string; english: string; comment: string }

/** The app's table, keyed by engine key. The English text is the `defaultValue:` when there is
 *  one, else the catalog key itself. */
function swiftTable(): Map<string, SwiftEntry> {
  const source = readFileSync(SWIFT_TABLE, "utf8");
  return new Map(
    [...source.matchAll(ENTRY)].map(([, key, catalogKey, defaultValue, comment]) => [
      key as string,
      { catalogKey: unescape(catalogKey as string), english: unescape(defaultValue ?? (catalogKey as string)), comment: unescape(comment as string) },
    ]),
  );
}

describe("engine strings (#2408)", () => {
  afterEach(() => setStrings({}));

  it("the app's table has every engine key, with the same English text, and nothing else", () => {
    const table = swiftTable();
    expect(Object.fromEntries([...table].map(([key, entry]) => [key, entry.english]))).toEqual(DEFAULT_STRINGS);
  });

  it("every string tells translators what it is, and names its placeholders", () => {
    for (const [key, entry] of swiftTable()) {
      expect(entry.comment, key).not.toBe("");
      for (const [placeholder] of entry.english.matchAll(/\{[A-Za-z]+\}/g)) expect(entry.comment, key).toContain(placeholder);
    }
  });

  it("an ID catalog key is this table's own, so its translation can't be shared with another screen", () => {
    for (const [key, entry] of swiftTable()) {
      if (entry.catalogKey !== entry.english) expect(entry.catalogKey, key).toBe(`wysiwyg.${key}`);
    }
  });

  it("uses the English default until the host sends a translation", () => {
    expect(t("selectionToolbar.accept")).toBe("Accept");
    setStrings({ "selectionToolbar.accept": "Accepter" });
    expect(t("selectionToolbar.accept")).toBe("Accepter");
    expect(t("selectionToolbar.discard")).toBe("Discard");
  });

  it("falls back to the default for an empty translation", () => {
    setStrings({ "selectionToolbar.accept": "" });
    expect(t("selectionToolbar.accept")).toBe("Accept");
  });

  it("fills in placeholders, in a translation's own order", () => {
    expect(t("qualityGate.chipLabel", { category: "Contrast", message: "Hard to read" })).toBe("Contrast issue: Hard to read");
    setStrings({ "qualityGate.chipLabel": "{message} ({category})" });
    expect(t("qualityGate.chipLabel", { category: "Contraste", message: "Peu lisible" })).toBe("Peu lisible (Contraste)");
  });

  it("leaves a placeholder it has no value for as written", () => {
    expect(t("qualityGate.chipLabel", { category: "Contrast" })).toBe("Contrast issue: {message}");
  });

  it("a new mount replaces the table instead of adding to it", () => {
    setStrings({ "selectionToolbar.accept": "Accepter" });
    setStrings({ "selectionToolbar.discard": "Annuler" });
    expect(t("selectionToolbar.accept")).toBe("Accept");
  });
});
