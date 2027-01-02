import assert from "node:assert/strict";
import { mkdirSync, mkdtempSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { after, test } from "node:test";
import { pictureCopy, withPictureCopies } from "./drawing-copy.ts";

const site = mkdtempSync(join(tmpdir(), "drawing-copy-"));
after(() => rmSync(site, { recursive: true }));
mkdirSync(join(site, "public/images"), { recursive: true });
for (const name of ["a b.svg", "a b.svg.png", "alone.svg", "photo.png"]) writeFileSync(join(site, "public/images", name), "");
writeFileSync(join(site, "secret.svg.png"), "");

test("a drawing with a copy is the copy, and everything else stays", () => {
  assert.equal(pictureCopy("/images/a%20b.svg", site), "/images/a%20b.svg.png");
  for (const path of ["/images/alone.svg", "/images/photo.png", "/../secret.svg", "/%2e%2e/secret.svg", "//x.example/a.svg", "https://x.example/a.svg", "/images/%zz.svg", ""]) {
    assert.equal(pictureCopy(path, site), path);
  }
});

test("only pictures change in a feed's HTML", () => {
  assert.equal(
    withPictureCopies('<p><img alt="1 > 0" src="/images/a%20b.svg"> <a href="/images/a%20b.svg">src="/images/a%20b.svg"</a> <img src="/images/alone.svg"></p>', site),
    '<p><img alt="1 > 0" src="/images/a%20b.svg.png"> <a href="/images/a%20b.svg">src="/images/a%20b.svg"</a> <img src="/images/alone.svg"></p>',
  );
});
