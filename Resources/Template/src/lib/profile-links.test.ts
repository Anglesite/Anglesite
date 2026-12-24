import test from "node:test";
import assert from "node:assert/strict";
import { mkdtempSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { profileLinkAddresses, relMeLinks } from "./profile-links.ts";

const link = (value: unknown) => ({ name: "Link", value });

test("profileLinkAddresses: keeps each web address as typed, once and in order", () => {
  assert.deepEqual(
    profileLinkAddresses([
      link("https://gravatar.com/someone"),
      link(" https://mastodon.social/@user "),
      link("https://other.example"),
      link("https://other.example/about/"),
      link("https://gravatar.com/someone"),
    ]),
    [
      "https://gravatar.com/someone",
      "https://mastodon.social/@user",
      "https://other.example",
      "https://other.example/about/",
    ],
  );
});

test("profileLinkAddresses: the site's own root has its final slash (#2667)", () => {
  const links = [link("https://news.example"), link("https://news.example/about")];
  assert.deepEqual(profileLinkAddresses(links, "https://news.example"), [
    "https://news.example/",
    "https://news.example/about",
  ]);
});

test("profileLinkAddresses: leaves out what isn't a safe web address", () => {
  const values = ["they/them", "", "javascript:alert(1)", "mailto:me@example.com", "https://", "https://me:pw@example.com/", 7];
  assert.deepEqual(profileLinkAddresses([...values.map(link), null, "https://example.com"]), []);
  for (const malformed of [undefined, null, {}, "https://example.com"]) {
    assert.deepEqual(profileLinkAddresses(malformed), []);
  }
});

test("relMeLinks: only the home page has the links, and a site with none has nothing", () => {
  const root = mkdtempSync(join(tmpdir(), "anglesite-profile-links-"));
  try {
    assert.deepEqual(relMeLinks("/", root), []);
    const fediverse = { links: [link("https://gravatar.com/someone")] };
    writeFileSync(join(root, "anglesite.json"), JSON.stringify({ version: 1, fediverse }));
    assert.deepEqual(relMeLinks("/", root), ["https://gravatar.com/someone"]);
    assert.deepEqual(relMeLinks("/about/", root), []);
  } finally {
    rmSync(root, { recursive: true, force: true });
  }
});
