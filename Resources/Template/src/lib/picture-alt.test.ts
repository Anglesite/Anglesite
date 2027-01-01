import { test } from "node:test";
import assert from "node:assert/strict";
import { pictureAlt } from "./picture-alt.ts";

test("pictureAlt: the description wins over the caption", () => {
  assert.equal(pictureAlt({ imageAlt: " A red barn ", caption: "Home" }), "A red barn");
});

test("pictureAlt: the caption stands in for a missing or empty description", () => {
  assert.equal(pictureAlt({ caption: "Home" }), "Home");
  assert.equal(pictureAlt({ imageAlt: "  ", caption: "Home" }), "Home");
});

test("pictureAlt: no words at all is not an empty description", () => {
  assert.equal(pictureAlt({}), undefined);
  assert.equal(pictureAlt({ imageAlt: "", caption: "" }), undefined);
});
