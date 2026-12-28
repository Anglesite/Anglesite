import test from "node:test";
import assert from "node:assert/strict";
import { mergeDetails, visitInfo } from "./visit.ts";

test("visitInfo leaves out what the owner left empty", () => {
  assert.deepEqual(visitInfo({ telephone: "", streetAddress: " ", hours: [], locality: "" }), {
    hours: [], address: undefined, directions: undefined, telephone: undefined, call: undefined,
  });
});

test("visitInfo makes one address line, the way there and a number to call", () => {
  assert.deepEqual(visitInfo({
    streetAddress: "12 Example Street", locality: "Stockton", region: "CA", postalCode: "95202",
    telephone: "+1 (209) 555-0142", hours: ["Tuesday to Friday, 5 PM to 10 PM", "  "],
  }), {
    hours: ["Tuesday to Friday, 5 PM to 10 PM"],
    address: "12 Example Street, Stockton, CA 95202",
    directions: "https://maps.apple.com/?daddr=12%20Example%20Street%2C%20Stockton%2C%20CA%2095202",
    telephone: "+1 (209) 555-0142",
    call: "tel:+12095550142",
  });
});

test("a town with no street is an address, but not a place to go to", () => {
  const { address, directions } = visitInfo({ locality: "Mendocino", region: "CA" });
  assert.equal(address, "Mendocino, CA");
  assert.equal(directions, undefined);
});

test("the About page's fields win over the profile's, and its empty ones don't", () => {
  assert.deepEqual(
    mergeDetails({ telephone: "2", locality: "", hours: [""] }, { telephone: "1", locality: "Stockton", hours: ["Monday"] }),
    { telephone: "2", locality: "Stockton", hours: ["Monday"] },
  );
});
