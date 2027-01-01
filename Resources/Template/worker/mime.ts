/**
 * The type of a file and of a message, as the WHATWG MIME Sniffing standard finds it: this is the one
 * place in the Worker that knows the first bytes of a file, and how to read a `Content-Type`.
 *
 * The app has the same patterns in `SniffedFileType.swift`.
 *
 * @see https://mimesniff.spec.whatwg.org/
 */

/**
 * The type in a `Content-Type` without its parameters, in lower case: `text/html` for
 * `Text/HTML; charset=utf-8`. An empty string when there is none, or when it isn't a valid type.
 */
export function mimeEssence(contentType: string | null | undefined): string {
  const essence = (contentType ?? "").split(";", 1)[0].replace(/^[\t\n\r ]+|[\t\n\r ]+$/g, "").toLowerCase();
  return /^[-!#$%&'*+.^_`|~0-9a-z]+\/[-!#$%&'*+.^_`|~0-9a-z]+$/.test(essence) ? essence : "";
}

/** The kinds of media that the site keeps. */
export type MediaType =
  | "image/jpeg"
  | "image/png"
  | "image/gif"
  | "image/webp"
  | "image/avif"
  | "video/mp4"
  | "audio/mpeg";

/** How many bytes the standard reads of a file. Two MP3 frames, the longest pattern, fit in exactly this many. */
const HEADER_LENGTH = 1445;

/** The bytes at the start of a file, as text with one character for each byte; `.` is any byte. */
const PATTERNS: readonly (readonly [RegExp, MediaType])[] = [
  [/^GIF8[79]a/, "image/gif"],
  [/^RIFF[^]{4}WEBPVP/, "image/webp"],
  [/^\x89PNG\r\n\x1a\n/, "image/png"],
  [/^\xff\xd8\xff/, "image/jpeg"],
  [/^ID3/, "audio/mpeg"],
];

/** The type that the first bytes of a file show, or `null` when it is no kind of media that the site keeps. */
export function sniffMediaType(file: Uint8Array): MediaType | null {
  const bytes = file.subarray(0, HEADER_LENGTH);
  const text = String.fromCharCode(...bytes);
  const found = PATTERNS.find(([pattern]) => pattern.test(text));
  if (found) return found[1];
  if (text.startsWith("ftyp", 4)) return boxType(bytes, text);
  return isMP3(bytes) ? "audio/mpeg" : null;
}

/** AVIF and MP4 both start with an `ftyp` box: its size, its name, a main brand, a version and other brands. */
function boxType(bytes: Uint8Array, text: string): MediaType | null {
  const size = new DataView(bytes.buffer, bytes.byteOffset, bytes.byteLength).getUint32(0);
  if (bytes.length < 12 || bytes.length < size || size % 4 !== 0) return null;
  const brands = [text.slice(8, 12)];
  for (let offset = 16; offset < size; offset += 4) brands.push(text.slice(offset, offset + 4));
  // AVIF isn't in the standard, which lets a program add it. First, as an AVIF file can have other brands too.
  if (brands.some((brand) => brand === "avif" || brand === "avis")) return "image/avif";
  // A HEIC picture can have an `mp4` brand, but it isn't a video.
  if (brands.some((brand) => /^(?:he(?:ic|ix|vc|vx|im|is)|m[is]f1)$/.test(brand))) return null;
  return brands.some((brand) => brand.startsWith("mp4")) ? "video/mp4" : null;
}

/** An MP3 with no ID3 tag: a frame, and the start of another one directly after it. */
function isMP3(bytes: Uint8Array): boolean {
  const length = mp3FrameLength(bytes, 0);
  return length !== null && length >= 4 && mp3FrameLength(bytes, length) !== null;
}

const MPEG1_KILOBITS = [0, 32, 40, 48, 56, 64, 80, 96, 112, 128, 160, 192, 224, 256, 320];
const MPEG2_KILOBITS = [0, 8, 16, 24, 32, 40, 48, 56, 64, 80, 96, 112, 128, 144, 160];

/**
 * The length of the MP3 frame whose header is at `offset`, or `null` when none is there.
 *
 * The text of the standard has the two lists of bit rates the wrong way round, and takes 144 for MPEG 2
 * too. With that, a usual MP3 doesn't match. These are the numbers of the MP3 format itself.
 */
function mp3FrameLength(bytes: Uint8Array, offset: number): number | null {
  if (offset + 4 > bytes.length || bytes[offset] !== 0xff || (bytes[offset + 1] & 0xe0) !== 0xe0) return null;
  const version = (bytes[offset + 1] >> 3) & 3; // 3 is MPEG 1, 2 is MPEG 2, 0 is MPEG 2.5
  const layer = (bytes[offset + 1] >> 1) & 3; // 1 is layer III
  const bitRate = bytes[offset + 2] >> 4;
  const sampleRate = (bytes[offset + 2] >> 2) & 3;
  if (version === 1 || layer !== 1 || bitRate === 15 || sampleRate === 3) return null;
  const kilobits = (version === 3 ? MPEG1_KILOBITS : MPEG2_KILOBITS)[bitRate];
  const samples = [44_100, 48_000, 32_000][sampleRate] / (version === 3 ? 1 : version === 2 ? 2 : 4);
  const padding = (bytes[offset + 2] >> 1) & 1;
  return Math.floor(((version === 3 ? 144 : 72) * kilobits * 1000) / samples) + padding;
}
