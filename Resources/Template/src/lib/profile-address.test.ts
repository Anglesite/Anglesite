import test from "node:test";
import assert from "node:assert/strict";
import { profileAddress } from "./profile-address.ts";

test("profileAddress: the root of a site always has its final slash", () => {
  for (const typed of ["https://example.com", "https://example.com/", "HTTPS://Example.com", " https://example.com "]) {
    assert.equal(profileAddress(typed), "https://example.com/", typed);
  }
  assert.equal(profileAddress("http://localhost:4321"), "http://localhost:4321/");
});

test("profileAddress: every other address stays as the owner typed it", () => {
  for (const typed of [
    "https://mastodon.social/@user",
    "https://example.com/about",
    "https://example.com/about/",
    "https://example.com?me",
    "https://example.com#me",
    "mailto:me@example.com",
    "example.com",
    "",
  ]) {
    assert.equal(profileAddress(typed), typed);
  }
});
