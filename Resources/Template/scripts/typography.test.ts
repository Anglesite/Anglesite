import test from "node:test";
import assert from "node:assert/strict";
import {
  polytypoLocale,
  resolveTypography,
  typeset,
  typographyEnabled,
  typographyRules,
  TYPOGRAPHY_RULES,
} from "./typography";

test("typography is on unless anglesite.json turns it off", () => {
  assert.equal(typographyEnabled(undefined), true);
  assert.equal(typographyEnabled({}), true);
  assert.equal(typographyEnabled(true), true);
  assert.equal(typographyEnabled({ enabled: true }), true);
  assert.equal(typographyEnabled(false), false);
  assert.equal(typographyEnabled({ enabled: false }), false);
});

test("rule switches keep known names with boolean values and warn about the rest", () => {
  const warnings: string[] = [];
  const rules = typographyRules(
    { rules: { dashes: false, quotes: true, smartquotes: false, nbsp: "no" as unknown as boolean } },
    (message) => warnings.push(message),
  );
  assert.deepEqual(rules, { dashes: false, quotes: true });
  assert.equal(warnings.length, 2);
  assert.match(warnings[0], /unknown typography rule "smartquotes"/);
  assert.match(warnings[1], /"nbsp" must be true or false/);
});

test("rule switches that are not an object are ignored", () => {
  const warnings: string[] = [];
  assert.deepEqual(typographyRules({ rules: ["dashes"] as unknown as Record<string, boolean> }, (m) => warnings.push(m)), {});
  assert.equal(warnings.length, 1);
  assert.deepEqual(typographyRules(true), {});
});

test("every listed rule is one polytypo accepts", () => {
  for (const rule of TYPOGRAPHY_RULES) {
    assert.doesNotThrow(() => resolveTypography({ rules: { [rule]: false } }, undefined, "en"));
    assert.equal(typeof typeset("x", { lang: "en" }), "string");
  }
});

test("a language polytypo knows is passed on; one it does not know means no changes", () => {
  assert.equal(polytypoLocale("en"), "en");
  assert.equal(polytypoLocale("fr-CA"), "fr-CA");
  assert.equal(polytypoLocale(" de "), "de");
  assert.equal(polytypoLocale("ja"), null);
  assert.equal(polytypoLocale(""), null);
});

test("an entry's language wins over the site's, and an entry can opt out", () => {
  assert.deepEqual(resolveTypography(undefined, undefined, "en"), { locale: "en", rules: {} });
  assert.deepEqual(resolveTypography(undefined, { lang: "fr" }, "en"), { locale: "fr", rules: {} });
  assert.deepEqual(resolveTypography(undefined, { lang: "" }, "de"), { locale: "de", rules: {} });
  assert.equal(resolveTypography(undefined, { typography: false }, "en"), null);
  assert.equal(resolveTypography(false, undefined, "en"), null);
  assert.equal(resolveTypography(undefined, { lang: "ja" }, "en"), null);
  assert.deepEqual(resolveTypography({ rules: { dashes: false } }, undefined, "en"), {
    locale: "en",
    rules: { dashes: false },
  });
});

test("typeset fixes a title by the entry's language", () => {
  const title = 'She said "it\'s -- fine..."';
  assert.equal(typeset(title, { lang: "en" }), "She said \u201Cit\u2019s\u2014fine\u2026\u201D");
  assert.equal(typeset(title, { lang: "de" }), "She said \u201Eit\u2019s \u2013 fine\u2026\u201C");
  assert.equal(typeset(title, { lang: "en", typography: false }), title);
  assert.equal(typeset(title, { lang: "ja" }), title);
});

test("typeset passes empty and missing values through and is idempotent", () => {
  assert.equal(typeset(undefined, { lang: "en" }), undefined);
  assert.equal(typeset(null, { lang: "en" }), null);
  assert.equal(typeset("", { lang: "en" }), "");
  const once = typeset('"Hello" -- world', { lang: "fr" });
  assert.equal(typeset(once, { lang: "fr" }), once);
});
