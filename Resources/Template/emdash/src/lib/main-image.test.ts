import { test } from "node:test";
import assert from "node:assert/strict";
import { imageCopies, imageSizes, sendsOriginalOnFailure, withImageSize, type StoredImage } from "./main-image.ts";

/** A photo as EmDash stores it in an article's image field, with `changes`. */
function stored(changes: Partial<StoredImage> = {}): StoredImage {
  return {
    provider: "local", mimeType: "image/jpeg", width: 4000, height: 3000,
    meta: { storageKey: "01KDGD0000PHOTO.jpg" }, ...changes,
  };
}

test("a large photo gets three copies, and keeps its own size", () => {
  assert.deepEqual(imageCopies(stored()), { width: 4000, height: 3000, widths: [640, 1280, 1920] });
});

test("no copy is wider than the original, and none is nearly as wide as the largest", () => {
  const widths = (width: number) => imageCopies(stored({ width }))?.widths;
  assert.deepEqual(widths(1920), [640, 1280, 1920]);
  assert.deepEqual(widths(1300), [640, 1300]);
  assert.deepEqual(widths(900), [640, 900]);
  assert.deepEqual(widths(700), [700]);
  assert.deepEqual(widths(320), [320]);
});

test("a PNG gets copies; GIF, SVG, WebP and AVIF stay as they are", () => {
  assert.ok(imageCopies(stored({ mimeType: "image/png" })));
  for (const mimeType of ["image/gif", "image/svg+xml", "image/webp", "image/avif", "application/pdf"]) {
    assert.equal(imageCopies(stored({ mimeType })), undefined, mimeType);
  }
});

test("the file's name gives the type when none is stored", () => {
  const named = (storageKey: string) => imageCopies(stored({ mimeType: undefined, meta: { storageKey } }));
  assert.ok(named("01KDGD.JPEG"));
  assert.equal(named("01KDGD.gif"), undefined);
  assert.equal(named("01KDGD"), undefined);
});

test("a picture from another site or another media provider stays as it is", () => {
  assert.equal(imageCopies(stored({ provider: "external", src: "https://cdn.example/a.jpg" })), undefined);
  assert.equal(imageCopies(stored({ provider: undefined, src: "/images/a.jpg" })), undefined);
  assert.equal(imageCopies(stored({ provider: "cloudflare-images" })), undefined);
});

test("no copies when the endpoint would answer 404 for the picture", () => {
  // Without a storage key, the address holds EmDash's media id, which only its file route resolves.
  assert.equal(imageCopies(stored({ meta: undefined })), undefined);
  for (const storageKey of ["2026/09/vote.jpg", "my photo.jpg", "", 7]) {
    assert.equal(imageCopies(stored({ meta: { storageKey } })), undefined, String(storageKey));
  }
});

test("no copies when the size isn't stored", () => {
  for (const size of [{ width: undefined }, { height: undefined }, { width: 0 }, { height: -1 }, { width: Number.NaN }]) {
    assert.equal(imageCopies(stored(size)), undefined, JSON.stringify(size));
  }
  assert.equal(imageCopies(undefined), undefined);
});

test("the media library's size replaces the one saved in the article", () => {
  const article = { slug: "vote", image: stored() };
  const replaced = withImageSize(article, new Map([["01KDGD0000PHOTO.jpg", { width: 900, height: 1600 }]]));
  assert.deepEqual(imageCopies(replaced.image), { width: 900, height: 1600, widths: [640, 900] });
  assert.equal(replaced.slug, "vote");
  assert.equal(article.image.width, 4000, "the article passed in isn't changed");
});

test("a picture whose size the media library doesn't know gets no copies", () => {
  for (const sizes of [new Map(), new Map([["01KDGD0000PHOTO.jpg", { width: null, height: null }]])]) {
    assert.equal(imageCopies(withImageSize({ image: stored() }, sizes).image), undefined);
  }
  const without: { image?: StoredImage } = {};
  assert.equal(withImageSize(without, new Map()), without);
});

test("sizes: the picture's own width, up to the template's column", () => {
  assert.equal(imageSizes(800), "(min-width: 800px) 800px, 100vw");
  assert.equal(imageSizes(4000), "(min-width: 1152px) 1152px, 100vw");
});

test("only an EmDash that sends the original when a conversion fails may offer copies", () => {
  for (const version of ["1.7.0", "1.7.1", "1.8.0", "1.10.2", "2.0.0"]) assert.equal(sendsOriginalOnFailure(version), true, version);
  for (const version of ["1.0.1", "1.6.0", "0.9.0", "", undefined]) assert.equal(sendsOriginalOnFailure(version), false, String(version));
});
