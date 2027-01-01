import { expect, test } from "vitest";
import { mimeEssence, sniffMediaType } from "./mime.ts";

const ascii = (text: string) => Uint8Array.from(text, (character) => character.charCodeAt(0));

/** An MP3 with no tag: two frames with this header, and zeros for the sound. */
function mp3(header: number[], frameLength: number): Uint8Array {
  const file = new Uint8Array(frameLength * 2);
  file.set(header, 0);
  file.set(header, frameLength);
  return file;
}

test("mimeEssence: gives the type without its parameters, in lower case", () => {
  expect(mimeEssence("Text/HTML; charset=utf-8")).toBe("text/html");
  expect(mimeEssence(" application/json\t;x=1")).toBe("application/json");
  expect(mimeEssence("application/activity+json")).toBe("application/activity+json");
});

test("mimeEssence: gives nothing for a header that isn't a type", () => {
  for (const value of [null, undefined, "", "html", "text/", "/html", "text/plain application/json", "a/b/c"]) {
    expect(mimeEssence(value)).toBe("");
  }
});

test.each([
  ["image/jpeg", "\xff\xd8\xff\xe0"],
  ["image/png", "\x89PNG\r\n\x1a\n"],
  ["image/gif", "GIF87a"],
  ["image/gif", "GIF89a"],
  ["image/webp", "RIFF\n\0\0\0WEBPVP8 "],
  ["image/avif", "\0\0\0\x1cftypavif\0\0\0\0avifmif1miaf"],
  ["image/avif", "\0\0\0\x1cftypmif1\0\0\0\0mif1avifmiaf"],
  ["video/mp4", "\0\0\0\x18ftypmp42\0\0\0\0mp42isom"],
  ["video/mp4", "\0\0\0\x20ftypisom\0\0\x02\0isomiso2avc1mp41"],
  ["audio/mpeg", "ID3\x04\0\0"],
])("sniffMediaType: finds %s", (type, start) => {
  expect(sniffMediaType(ascii(start))).toBe(type);
  expect(sniffMediaType(ascii(start + "\0".repeat(3000)))).toBe(type);
});

test("sniffMediaType: finds an MP3 with no tag by its first two frames", () => {
  // 144 * 128,000 / 44,100, and the largest frame there is: 320 kbit/s at 32 kHz.
  expect(sniffMediaType(mp3([0xff, 0xfb, 0x90, 0x00], 417))).toBe("audio/mpeg");
  expect(sniffMediaType(mp3([0xff, 0xfb, 0x92, 0x00], 418))).toBe("audio/mpeg");
  expect(sniffMediaType(mp3([0xff, 0xfb, 0xea, 0x00], 1441))).toBe("audio/mpeg");
  // MPEG 2, 64 kbit/s at 22.05 kHz, and MPEG 2.5, 8 kbit/s at 8 kHz.
  expect(sniffMediaType(mp3([0xff, 0xf3, 0x80, 0x00], 208))).toBe("audio/mpeg");
  expect(sniffMediaType(mp3([0xff, 0xe3, 0x18, 0x00], 72))).toBe("audio/mpeg");
  // The second frame isn't where the first one ends.
  expect(sniffMediaType(mp3([0xff, 0xfb, 0x90, 0x00], 400))).toBeNull();
});

test.each([
  ["nothing", ""],
  ["a web page", "<!doctype html><title>404</title>"],
  ["an SVG", '<svg xmlns="http://www.w3.org/2000/svg"></svg>'],
  ["a PDF", "%PDF-1.7"],
  ["half a signature", "\x89PNG"],
  ["a sound in a RIFF file", "RIFF\0\0\0\0WAVEfmt "],
  ["a HEIC picture that has an mp4 brand too", "\0\0\0\x1cftypheic\0\0\0\0mif1heicmp41"],
  ["a QuickTime video", "\0\0\0\x14ftypqt  \0\0\0\0qt  "],
  ["a box that is longer than the file", "\0\0\xff\0ftypmp42\0\0\0\0mp42"],
])("sniffMediaType: refuses %s", (_name, start) => {
  expect(sniffMediaType(ascii(start))).toBeNull();
});
