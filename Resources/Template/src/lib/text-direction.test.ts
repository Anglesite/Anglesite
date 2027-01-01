import test from "node:test";
import assert from "node:assert/strict";
import { pageDirection } from "./text-direction.ts";

test("a page in a language that goes from right to left says so", () => {
  for (const lang of ["ar", "ar-EG", "he", "fa", "ur", "ur-Aran", "yi", "ps", "dv", "ckb", "az-Arab", "pa-PK", "AR"]) {
    assert.equal(pageDirection(lang), "rtl", lang);
  }
});

test("any other page has no dir, as before", () => {
  for (const lang of ["en", "fr-CA", "ja", "zh-Hant-TW", "pa", "az", "ar-Latn", "", "not a language"]) {
    assert.equal(pageDirection(lang), undefined, lang);
  }
});
