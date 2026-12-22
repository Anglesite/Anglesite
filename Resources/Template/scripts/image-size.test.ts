import test from "node:test";
import assert from "node:assert/strict";
import sharp from "sharp";
import { imageSize } from "./image-size";

// Real files from an encoder (sharp, which Astro installs), so the parser is checked against
// what tools write and not against its own idea of the format.
const canvas = (width: number, height: number) =>
  sharp({ create: { width, height, channels: 4, background: { r: 200, g: 80, b: 40, alpha: 0.5 } } });

const ENCODERS: Array<[string, (w: number, h: number) => Promise<Buffer>]> = [
  ["PNG", (w, h) => canvas(w, h).png().toBuffer()],
  ["GIF", (w, h) => canvas(w, h).gif().toBuffer()],
  ["baseline JPEG", (w, h) => canvas(w, h).flatten().jpeg().toBuffer()],
  ["progressive JPEG", (w, h) => canvas(w, h).flatten().jpeg({ progressive: true }).toBuffer()],
  ["JPEG with metadata before the frame header", (w, h) => canvas(w, h).flatten().withMetadata().jpeg().toBuffer()],
  ["lossy WebP", (w, h) => canvas(w, h).flatten().webp().toBuffer()],
  ["lossless WebP", (w, h) => canvas(w, h).flatten().webp({ lossless: true }).toBuffer()],
  ["WebP with alpha", (w, h) => canvas(w, h).webp().toBuffer()],
];

for (const [name, encode] of ENCODERS) {
  test(`reads the size of a ${name}`, async () => {
    // Uneven sizes over 255, so a swapped axis or a wrong byte order shows.
    assert.deepEqual(imageSize(await encode(1201, 631)), { width: 1201, height: 631 });
    assert.deepEqual(imageSize(await encode(3, 300)), { width: 3, height: 300 });
  });

  test(`a ${name} cut short never throws`, async () => {
    const whole = await encode(40, 30);
    for (let length = 0; length < Math.min(whole.length, 700); length += 1) {
      const size = imageSize(whole.subarray(0, length));
      assert.ok(size === null || (size.width === 40 && size.height === 30), `${length} bytes gave ${JSON.stringify(size)}`);
    }
  });
}

test("a format it doesn't read has no size", async () => {
  assert.equal(imageSize(Buffer.from('<svg xmlns="http://www.w3.org/2000/svg" width="10" height="10"/>')), null);
  assert.equal(imageSize(await canvas(20, 20).avif().toBuffer()), null);
  assert.equal(imageSize(new Uint8Array()), null);
});

test("a JPEG whose segment length is impossible has no size", () => {
  assert.equal(imageSize(Uint8Array.from([0xff, 0xd8, 0xff, 0xe0, 0x00, 0x00, 0xff, 0xc0])), null);
});
