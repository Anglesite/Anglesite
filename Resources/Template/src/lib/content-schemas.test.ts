import test from "node:test";
import assert from "node:assert/strict";
import { notesSchema, articlesSchema } from "./content-schemas.ts";

test("notes: audience is optional — omitting it parses exactly as before", () => {
  const parsed = notesSchema.parse({ publishDate: "2026-01-01" });
  assert.equal(parsed.audience, undefined);
});

test("notes: a valid audience URL round-trips", () => {
  const parsed = notesSchema.parse({
    publishDate: "2026-01-01",
    audience: "https://community.example/c/local",
  });
  assert.equal(parsed.audience, "https://community.example/c/local");
});

test("notes: a non-URL audience value fails validation", () => {
  assert.throws(() => notesSchema.parse({ publishDate: "2026-01-01", audience: "not-a-url" }));
});

test("notes: an unrelated unknown key still fails under .strict()", () => {
  assert.throws(() => notesSchema.parse({ publishDate: "2026-01-01", bogus: "x" }));
});

test("articles: a valid audience URL round-trips alongside required fields", () => {
  const parsed = articlesSchema.parse({
    title: "Hello",
    publishDate: "2026-01-01",
    audience: "https://community.example/c/local",
  });
  assert.equal(parsed.audience, "https://community.example/c/local");
});

test("articles: audience is optional — omitting it parses exactly as before", () => {
  const parsed = articlesSchema.parse({ title: "Hello", publishDate: "2026-01-01" });
  assert.equal(parsed.audience, undefined);
});

// #2566: `typography` is optional with no default, so a missing key (site default: on) stays
// distinct from an explicit `false` (show the entry exactly as written).
for (const [name, schema, required] of [
  ["notes", notesSchema, { publishDate: "2026-01-01" }],
  ["articles", articlesSchema, { title: "Hello", publishDate: "2026-01-01" }],
] as const) {
  test(`${name}: a missing typography key stays undefined, not false`, () => {
    assert.equal(schema.parse({ ...required }).typography, undefined);
  });

  test(`${name}: typography false and true round-trip`, () => {
    assert.equal(schema.parse({ ...required, typography: false }).typography, false);
    assert.equal(schema.parse({ ...required, typography: true }).typography, true);
  });

  test(`${name}: a non-boolean typography value fails validation`, () => {
    assert.throws(() => schema.parse({ ...required, typography: "no" }));
  });
}
