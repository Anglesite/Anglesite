/**
 * Reads an image's pixel size from its file header (Anglesite #1995): PNG, JPEG, GIF and WebP,
 * the formats social networks accept for a share image. No decoding and no dependency — `sharp`
 * is only in the tree because Astro brings it, so the audits must not rely on it.
 *
 * The size is the stored one. A JPEG's EXIF rotation isn't applied, so a photo stored sideways
 * reports its width and height swapped.
 */

export interface ImageSize {
  width: number;
  height: number;
}

/** The size social networks ask for before they show a share image as a large card. */
export const MIN_SHARE_IMAGE: ImageSize = { width: 1200, height: 630 };

/** Whether `size` is enough for a large card, on both sides. */
export function fillsShareCard(size: ImageSize): boolean {
  return size.width >= MIN_SHARE_IMAGE.width && size.height >= MIN_SHARE_IMAGE.height;
}

/** The size, or `null` when `bytes` isn't one of the four formats or its header is damaged. */
export function imageSize(bytes: Uint8Array): ImageSize | null {
  const view = new DataView(bytes.buffer, bytes.byteOffset, bytes.byteLength);
  let size: ImageSize | null;
  try {
    size = pngSize(view) ?? gifSize(view) ?? webpSize(view) ?? jpegSize(view);
  } catch (err) {
    // A header cut short: `DataView` throws `RangeError` for a read past the end.
    if (err instanceof RangeError) return null;
    throw err;
  }
  return size && size.width > 0 && size.height > 0 ? size : null;
}

function ascii(view: DataView, offset: number, length: number): string {
  if (offset + length > view.byteLength) return "";
  let out = "";
  for (let i = 0; i < length; i += 1) out += String.fromCharCode(view.getUint8(offset + i));
  return out;
}

function pngSize(view: DataView): ImageSize | null {
  if (ascii(view, 0, 8) !== "\x89PNG\r\n\x1a\n" || ascii(view, 12, 4) !== "IHDR") return null;
  return { width: view.getUint32(16), height: view.getUint32(20) };
}

function gifSize(view: DataView): ImageSize | null {
  const signature = ascii(view, 0, 6);
  if (signature !== "GIF87a" && signature !== "GIF89a") return null;
  return { width: view.getUint16(6, true), height: view.getUint16(8, true) };
}

function webpSize(view: DataView): ImageSize | null {
  if (ascii(view, 0, 4) !== "RIFF" || ascii(view, 8, 4) !== "WEBP") return null;
  switch (ascii(view, 12, 4)) {
    case "VP8 ": {
      // Lossy: a 3-byte frame tag, the start code, then two 14-bit sizes.
      if (ascii(view, 23, 3) !== "\x9d\x01\x2a") return null;
      return { width: view.getUint16(26, true) & 0x3fff, height: view.getUint16(28, true) & 0x3fff };
    }
    case "VP8L": {
      // Lossless: a signature byte, then two 14-bit sizes, each stored minus one.
      if (view.getUint8(20) !== 0x2f) return null;
      const bits = view.getUint32(21, true);
      return { width: (bits & 0x3fff) + 1, height: ((bits >>> 14) & 0x3fff) + 1 };
    }
    case "VP8X": {
      // Extended: two 24-bit canvas sizes, each stored minus one.
      const uint24 = (offset: number) => view.getUint16(offset, true) | (view.getUint8(offset + 2) << 16);
      return { width: uint24(24) + 1, height: uint24(27) + 1 };
    }
    default:
      return null;
  }
}

/** Walks the JPEG's segments to its frame header (SOF), which can sit after large metadata. */
function jpegSize(view: DataView): ImageSize | null {
  if (view.getUint16(0) !== 0xffd8) return null;
  let offset = 2;
  for (;;) {
    if (view.getUint8(offset) !== 0xff) return null;
    // Any number of 0xFF fill bytes may precede a marker.
    while (view.getUint8(offset) === 0xff) offset += 1;
    const marker = view.getUint8(offset);
    offset += 1;
    // Markers with no segment: TEM and the restart markers.
    if (marker === 0x01 || (marker >= 0xd0 && marker <= 0xd7)) continue;
    // End of image, or start of the scan data, with no frame header before it.
    if (marker === 0xd9 || marker === 0xda) return null;
    // C0–CF are frame headers, except DHT (C4), JPG (C8) and DAC (CC).
    if (marker >= 0xc0 && marker <= 0xcf && marker !== 0xc4 && marker !== 0xc8 && marker !== 0xcc) {
      return { height: view.getUint16(offset + 3), width: view.getUint16(offset + 5) };
    }
    const length = view.getUint16(offset);
    if (length < 2) return null;
    offset += length;
  }
}
