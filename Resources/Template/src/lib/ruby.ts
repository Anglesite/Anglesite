/**
 * Texts with readings, `<ruby>東京<rt>とうきょう</rt></ruby>`, for places that don't show a reading over
 * its text (https://html.spec.whatwg.org/multipage/text-level-semantics.html#the-ruby-element).
 *
 * These read the HTML as text, because they also get a post's Markdown, which has the same tags in it.
 */

const RUBY = /<ruby\b[^>]*>[\s\S]*?<\/ruby>/gi;
const BRACKET = /<rp\b[^>]*>([^<]*)<\/rp>/gi;
const READING = /<rt\b[^>]*>([\s\S]*?)<\/rt>/gi;

const withoutTags = (html: string): string => html.replace(/<\/?(?:ruby|rb|rtc|rt|rp)\b[^>]*>/gi, "");

/**
 * Feed content: puts `<rp>` brackets around each reading. A feed reader that knows `<ruby>` doesn't show
 * them, and one that takes the tags away shows 東京(とうきょう). Without them it shows 東京とうきょう.
 */
export function bracketReadings(html: string): string {
  return html.replace(RUBY, (ruby) =>
    ruby.search(BRACKET) >= 0 ? ruby : ruby.replace(READING, (reading, text: string) =>
      text.trim() === "" ? reading : `<rp>(</rp>${reading}<rp>)</rp>`));
}

/**
 * The text of one `<ruby>`, and all of its reading. A part with no reading is read as it is written: 取り
 * with と over 取 is とり.
 */
export function rubyParts(ruby: string): { text: string; reading: string } {
  const content = ruby.replace(BRACKET, "");
  let reading = "";
  let end = 0;
  for (const match of content.matchAll(READING)) {
    const own = withoutTags(match[1]).trim();
    reading += own || withoutTags(content.slice(end, match.index)).trim();
    end = match.index + match[0].length;
  }
  if (end > 0) reading += withoutTags(content.slice(end)).trim();
  return { text: withoutTags(content.replace(READING, "")), reading };
}

/** Plain text, such as a summary: each text, and then its reading in brackets, 東京(とうきょう). */
export function rubyAsText(text: string): string {
  return text.replace(RUBY, (ruby) => {
    const [open = "(", close = ")"] = Array.from(ruby.matchAll(BRACKET), (match) => match[1]);
    const { text: base, reading } = rubyParts(ruby);
    return reading === "" || reading === base ? base : `${base}${open}${reading}${close}`;
  });
}

/** Every `<ruby>` in `html`, with the place where it starts and ends. */
export function rubiesIn(html: string): { start: number; end: number; html: string }[] {
  return Array.from(html.matchAll(RUBY), (match) => ({ start: match.index, end: match.index + match[0].length, html: match[0] }));
}
