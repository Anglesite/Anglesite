import test from "node:test";
import assert from "node:assert/strict";
import { frameAddress, frameHeight, parseFrameHosts } from "./embed-frame.ts";

// The Mac app applies the same rules to what the owner pastes: keep this in step with
// `EmbedAddressTests.swift`.

test("parseFrameHosts: host names only, lower case, sorted, each one once", () => {
  assert.deepEqual(parseFrameHosts(undefined), []);
  assert.deepEqual(parseFrameHosts(" maps.example.com, Calendar.example.org ,,maps.example.com"), ["calendar.example.org", "maps.example.com"]);
});

test("parseFrameHosts: leaves out what would change the policy's meaning", () => {
  for (const value of [
    "*", "*.example.com", "https:", "https://example.com", "'unsafe-inline'", "example.com; script-src *", "example.com *",
    "example.com/embed", "example.com:8443", "localhost", "127.0.0.1", "[::1]", "-a.example.com", "a..example.com", "example.c",
  ]) {
    assert.deepEqual(parseFrameHosts(value), [], value);
  }
  assert.deepEqual(parseFrameHosts("xn--bcher-kva.example,a-b.example.co.uk"), ["a-b.example.co.uk", "xn--bcher-kva.example"]);
});

test("frameAddress: an https address of another site", () => {
  assert.deepEqual(frameAddress(" https://Calendar.example.com/embed?src=a%40b&mode=week#top "), {
    href: "https://calendar.example.com/embed?src=a%40b&mode=week#top",
    host: "calendar.example.com",
  });
  assert.equal(frameAddress("//maps.example.com/embed")?.href, "https://maps.example.com/embed");
  assert.equal(frameAddress("https://maps.example.com:443/")?.host, "maps.example.com");
  // Another host of the same domain has its own origin, so it can't reach the page.
  assert.equal(frameAddress("https://calendar.shop.example/", "shop.example")?.host, "calendar.shop.example");
});

test("frameAddress: refuses anything else", () => {
  for (const value of [
    undefined, null, 5, "", "  ", "/embed", "embed.html", "http://calendar.example.com/", "javascript:alert(1)", "data:text/html,hi",
    "https:calendar.example.com", "https:///calendar.example.com", "https://localhost/", "https://127.0.0.1/", "https://[::1]/",
    "https://calendar.example.com:8443/", "https://user:pass@calendar.example.com/", "https://calendar.example.com/a b",
    "https://calendar.example.com\\@evil.example/", "https://calendar.example.com/\nx", '<iframe src="https://calendar.example.com/">',
  ]) {
    assert.equal(frameAddress(value), undefined, String(value));
  }
  // A page of this site could take its own sandbox off.
  assert.equal(frameAddress("https://Shop.example/page", "shop.example"), undefined);
});

test("frameHeight: a whole number of pixels that fits a page", () => {
  assert.deepEqual([600, 599.6, "300", 20, 90000].map(frameHeight), [600, 600, 300, 120, 2000]);
  assert.deepEqual([undefined, null, 0, -5, "tall", Number.NaN, Infinity].map(frameHeight), [480, 480, 480, 480, 480, 480, 480]);
});
