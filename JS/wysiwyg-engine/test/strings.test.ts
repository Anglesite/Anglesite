/// <reference types="node" />
import { describe, it, expect, afterEach } from "vitest";
import { readFileSync } from "node:fs";
import { fileURLToPath } from "node:url";
import { DEFAULT_STRINGS, setStrings, t } from "../src/strings.js";

const SWIFT_TABLE = fileURLToPath(new URL("../../../Sources/AnglesiteApp/WYSIWYGEngineStrings.swift", import.meta.url));

/** `"key": String(localized: "English")` pairs from the app's table, with Swift escapes undone. */
function swiftTable(): Map<string, string> {
  const source = readFileSync(SWIFT_TABLE, "utf8");
  const pairs = source.matchAll(/"([^"]+)":\s*String\(localized:\s*"((?:[^"\\]|\\.)*)"\)/g);
  return new Map([...pairs].map(([, key, value]) => [key as string, (value as string).replace(/\\(.)/g, "$1")]));
}

describe("engine strings (#2408)", () => {
  afterEach(() => setStrings({}));

  it("the app's table has every engine key, with the same English text, and nothing else", () => {
    const table = swiftTable();
    expect(Object.fromEntries(table)).toEqual(DEFAULT_STRINGS);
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
