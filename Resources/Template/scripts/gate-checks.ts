/**
 * The pre-deploy gate's per-document checks (#2055 slice 1): pure `(content, file) => Issue[]`
 * functions with no imports at all, so the exact same code runs in Node (`pre-deploy-check.ts`'s
 * deploy scan) and, for EmDash sites, in the Workers runtime (the `anglesite-gate` publish plugin
 * and the SSR render backstop — docs/specs/2026-09-28-external-cms-content-source-decision.md,
 * § Gate). Everything that walks `dist/`, reads `.site-config`, or otherwise touches the
 * filesystem stays in `pre-deploy-check.ts`.
 *
 * App-owned like the rest of `scripts/`, so owner decision D5's hash pin covers it
 * (`TemplateScriptsManifest` picks it up with no manifest change). Keep it import-free:
 * `gate-checks.test.ts` fails the moment it gains one.
 */

export interface Issue {
  severity: "error" | "warning";
  category: string;
  message: string;
  file?: string;
  /// The scan's suggested fix, when it has one — mirrors `PreDeployCheck.ScanFailure`/
  /// `ScanWarning`'s optional `remediation` field on the Swift side (#742/#1173). No existing
  /// check populates this yet; `checkAnglesiteConfig` is the first producer.
  remediation?: string;
  /// Where in `file` the first match is, for a check that matches a value (PII, secrets) (#2306).
  /// The app uses it to point the owner at the problem. `excerpt` is masked on purpose: the scan
  /// must never copy a secret or a personal detail into its output, logs or the app.
  location?: IssueLocation;
  /// A repair the app can make by itself for this finding (#2306). Set only where the repair is
  /// mechanical and certain; the app offers it as a button and never applies it unasked.
  fix?: IssueFix;
}

/**
 * The repairs the app can make (owner decision, 2026-12-08, #2306):
 * - `ignore-file`: add `file` to `.gitignore` and stop tracking it, so it is never pushed.
 * - `mailto-link`: make the email at `location` a `mailto:` link, which this scan accepts as
 *   published on purpose.
 * - `typeset-source`: fix the plain punctuation in the Markdown `file` itself
 *   (`scripts/typography-check.ts --fix`, #2557). Only on the opt-in `typography-source` warning.
 * - `allow-phone`: add a phone number that the owner wants everyone to see to the site's list of
 *   public ones (`public-phone-numbers/`).
 */
export type IssueFix = "ignore-file" | "mailto-link" | "typeset-source" | "allow-phone";

/** A 1-based line and column (UTF-16 code units, as JavaScript counts them) plus a masked excerpt. */
export interface IssueLocation {
  line: number;
  column: number;
  excerpt: string;
}

/**
 * Masks a matched value so the owner can recognise it without the scan output exposing it: the
 * first two and last two characters of a value of 8 or more characters, otherwise only the
 * first character. `"jo@example.com"` → `"jo…om"`, `"secret"` → `"s…"`. For emails and secrets;
 * digit values (phone, SSN) use `maskDigits`, because two digits at each end give too much away.
 */
export function maskExcerpt(value: string): string {
  const chars = Array.from(value);
  if (chars.length >= 8) return `${chars.slice(0, 2).join("")}…${chars.slice(-2).join("")}`;
  return chars.length > 0 ? `${chars[0]}…` : "…";
}

/**
 * Masks a phone number or SSN: every digit but the last two becomes `•`, and separators stay, so
 * the shape is still recognisable. `"123-45-6789"` → `"•••-••-••89"`.
 */
export function maskDigits(value: string): string {
  const digitCount = (value.match(/\d/g) ?? []).length;
  let seen = 0;
  return value.replace(/\d/g, (digit) => (++seen > digitCount - 2 ? digit : "•"));
}

/** The location of `content.slice(index, index + length)`, with the excerpt masked by `mask`. */
export function locateMatch(
  content: string,
  index: number,
  length: number,
  mask: (value: string) => string = maskExcerpt,
): IssueLocation {
  let line = 1;
  let lineStart = 0;
  for (let i = content.indexOf("\n"); i !== -1 && i < index; i = content.indexOf("\n", i + 1)) {
    line += 1;
    lineStart = i + 1;
  }
  return { line, column: index - lineStart + 1, excerpt: mask(content.slice(index, index + length)) };
}

// The restricted-posting epic's audience tier (#963 §2.2): a `visibility: contacts` value on
// Micropub's `visibility` mf2 property. Matches whether the value shows up YAML-style (Source/
// frontmatter), JSON-string-style, or as a JSON mf2 property array (`"visibility":["contacts"]`,
// the exact shape `MicropubPost.entry` stamps and `dist/` could echo back if a post-family JSON
// export ever serialized raw properties).
const RESTRICTED_VISIBILITY_PATTERN = /"?visibility"?\s*:\s*(\[\s*)?"?contacts"?/i;

/** The contact details that the owner made public: the ones in the site's own profile (#2676), and
 * the phone numbers in its list of public ones. `emails` are lower case; `phones` are the last ten digits of each number. */
export interface PublishedContacts {
  emails: ReadonlySet<string>;
  phones: ReadonlySet<string>;
}

const NOTHING_PUBLISHED: PublishedContacts = { emails: new Set(), phones: new Set() };

/** Where a check's match is in the content. */
interface Match {
  index: number;
  length: number;
}

const EMAIL_LOCAL_CHAR = /[a-zA-Z0-9._%+-]/;
const EMAIL_DOMAIN_AT = /[a-zA-Z0-9.-]+\.[a-zA-Z]{2,}/y;

/**
 * The first email address in `content`: a match for
 * `/[a-zA-Z0-9._%+-]+@[a-zA-Z0-9.-]+\.[a-zA-Z]{2,}/`, found in linear time. The regex itself is
 * quadratic on a long run of address characters with no valid address in it (a pasted base64 blob,
 * a long slug): every start position rescans the run looking for an `@`. A match exists exactly when some `@` has at least one local-part character
 * right before it and the domain part matching right after it, so this checks each `@` once.
 * Domain runs end at the next `@`, so the per-`@` checks never overlap.
 *
 * Two kinds of match are passed over (#2676): a fediverse handle, `@user@host`, which has the shape
 * of an address after its first `@`, and an address that the owner published on purpose.
 */
function findEmail(content: string, published: PublishedContacts): Match | null {
  for (let at = content.indexOf("@"); at !== -1; at = content.indexOf("@", at + 1)) {
    if (at === 0 || !EMAIL_LOCAL_CHAR.test(content[at - 1])) continue;
    EMAIL_DOMAIN_AT.lastIndex = at + 1;
    if (EMAIL_DOMAIN_AT.test(content)) {
      // Walk back over the local part. It stops at the previous `@` (not a local-part
      // character), so the walks never overlap and the whole scan stays linear.
      let start = at - 1;
      while (start > 0 && EMAIL_LOCAL_CHAR.test(content[start - 1])) start -= 1;
      if (startsHandle(content, start - 1)) continue;
      const end = EMAIL_DOMAIN_AT.lastIndex;
      if (published.emails.size > 0 && published.emails.has(content.slice(start, end).toLowerCase())) continue;
      return { index: start, length: end - start };
    }
  }
  return null;
}

/** Whether the character at `index` is the first `@` of a fediverse handle: an `@` that no address
 * character comes before, so the second address in `a@b@example.com` still counts as one. */
function startsHandle(content: string, index: number): boolean {
  return content[index] === "@" && (index === 0 || !EMAIL_LOCAL_CHAR.test(content[index - 1]));
}

/**
 * Whether a found email or phone number has the same masked excerpt as one the scan passed over
 * because the owner published it. The app finds the value on the page by its excerpt
 * (`reveal-finding.ts`), so it would mark or link the published one instead (#2681 review).
 */
function sharesPublishedMask(name: string, value: string, published: PublishedContacts): boolean {
  if (name === "email") {
    const mask = maskExcerpt(value.toLowerCase());
    return [...published.emails].some((other) => maskExcerpt(other) === mask);
  }
  // `maskDigits` keeps the last two digits. The separators can differ between two copies of the
  // published number, so they don't tell the numbers apart.
  return name === "phone" && [...published.phones].some((other) => other.slice(-2) === value.slice(-2));
}

/** The excerpt for such a value: an email's first two characters, or a phone number with every
 * digit masked. `maskExcerpt` and `maskDigits` never make these shapes for an email or a phone
 * number, so the page finds no exact match and marks nothing. */
function maskAmbiguous(name: string): (value: string) => string {
  return (value) => (name === "email" ? `${value.slice(0, 2)}…` : value.replace(/\d/g, "•"));
}

/** The first match of a non-global `pattern`, as an index and length. */
function findPattern(pattern: RegExp): (content: string) => Match | null {
  return (content) => {
    const m = pattern.exec(content);
    return m ? { index: m.index, length: m[0].length } : null;
  };
}

/**
 * A phone number, with or without separators. Ten bare digits that start with 1 are left out
 * (#2676): that is every Unix time from 2001 to 2033, and no North American area code starts with
 * 1. With separators or in a `tel:` link, such a number still counts.
 */
const PHONE = /\b(?!(?<!tel:)1\d{9}\b)\d{3}[-.]?\d{3}[-.]?\d{4}\b/gi;

/**
 * An address written out in a page, a feed or a script: a web or `geo:` address, or an `href` to
 * the site's own pages. It ends at whitespace, a quote, `<`, `>` or a backslash, or where one of
 * those is escaped, as a name or a number, once or more (`&quot;`, `&#34;`, `&amp;quot;`). An
 * escaped `&` doesn't end it. The scan is linear.
 */
const LINK_ADDRESS =
  /(?:https?:\/\/|\bgeo:|\bhref\s*=\s*(?:["']|\\"|&quot;)?(?=[/?#.]))(?:[^\s"'<>\\&]|&(?!(?:(?:amp|#38|#x26);)*(?:quot|apos|lt|gt|#0*(?:34|39|60|62)|#x0*(?:22|27|3c|3e));))*/gi;

/**
 * The part of a coordinate that `PHONE` takes for a phone number: ten digits after a decimal
 * point (`37.3268981241`), or a longitude with seven (`121.9552356`). No North American area code
 * starts with 0 or 1, so `555.1234567` still counts as a phone number. So does a number after a
 * `+`, such as `+1.4085551234`, which is how domain records write one. After a comma, a `+` is a
 * space (`48.8583701234,+2.2944812345`).
 */
const LINK_COORDINATE = /(?<![\d.]|(?<!,|%2C)(?:\+|%2B))\d+\.\d{10}\b|\b[01]\d{2}\.\d{7}\b/gi;

/** A North American phone number after its country code, `1.4085551234`. A longitude can look the
 * same, but a link to a place has a latitude too. */
const COUNTRY_CODE_PHONE = /^1\.[2-9]\d{9}$/;
const LINK_DECIMAL = /(?<![\d.])\d{1,3}\.\d{3,}(?![\d.])/g;

/** Blanks the coordinates in each link address, as in a link to a map (#2775). Any other number in
 * the address is left for the scan. */
function blankLinkCoordinates(content: string): string {
  return content.replace(LINK_ADDRESS, (address) => {
    let hasOther: boolean | undefined;
    return address.replace(LINK_COORDINATE, (coordinate) => {
      if (COUNTRY_CODE_PHONE.test(coordinate)) {
        hasOther ??= (address.match(LINK_DECIMAL) ?? []).some((other) => !COUNTRY_CODE_PHONE.test(other));
        if (!hasOther) return coordinate;
      }
      return " ".repeat(coordinate.length);
    });
  });
}

/** The first phone number in `content` that the owner didn't make public. */
function findPhone(content: string, published: PublishedContacts): Match | null {
  for (const m of content.matchAll(PHONE)) {
    if (!published.phones.has(m[0].replace(/\D/g, ""))) return { index: m.index, length: m[0].length };
  }
  return null;
}

const PII_PATTERNS: Array<{ name: string; find: (content: string, published: PublishedContacts) => Match | null }> = [
  { name: "email", find: findEmail },
  { name: "phone", find: findPhone },
  { name: "SSN", find: findPattern(/\b\d{3}-\d{2}-\d{4}\b/) },
];

// Directories whose every byte is emitted by a dependency, never authored by the site owner.
// Only the email pattern is relaxed for these, and only because shipped library bundles carry
// their contributors' addresses as attribution (Pagefind's `thanks_to` translator credits,
// #974) — a match there says nothing about the owner's own data, which is what this scan exists
// to catch. Every other check still runs on these files: phone/SSN, secrets and tokens, blocked
// trackers, mixed content, and admin routes.
//
// Anchored at the start of the relative path, so an owner-authored page that merely has
// "pagefind" somewhere in its route is scanned normally.
//
// The license of a theme's font names the people who drew it, often with an address, and it must stay
// beside the font as it is. `ThemeFiles` (AnglesiteCore) puts it there with these names.
const VENDORED_EMAIL_EXEMPT = [/^dist\/pagefind\//, /^dist\/fonts\/[^/]+-(?:OFL|LICENSE)\.txt$/];

/**
 * The pages that the app makes from the archive of an old Mastodon account (#2693), in
 * `public/old-posts/<old server>/`. Only the phone pattern is relaxed for them, on the owner's
 * decision: everyone could read these posts already, nobody can edit them, and a link to
 * another site often has a number of ten digits. Every other check still runs on them.
 *
 * The folder is named after a host, so it has a dot. A page of the owner's own at `/old-posts/`
 * is scanned as usual. The part before the first dot has no dot, so there is one way to match, and
 * the scan is linear.
 */
const OLD_POSTS_PAGE = /^dist\/old-posts\/[^/.]+\.[^/]+\//;

const SECRET_PATTERNS = [
  { name: "API key", pattern: /(?:api[_-]?key|apikey)\s*[:=]\s*["']?[a-zA-Z0-9_-]{20,}/gi },
  { name: "AWS key", pattern: /AKIA[0-9A-Z]{16}/g },
  { name: "private key", pattern: /-----BEGIN (?:RSA |EC )?PRIVATE KEY-----/g },
];

// Trackers with no first-party integration in this catalog. Google Analytics/Tag
// Manager are deliberately absent — the `tracking` integration (ga4 provider) makes
// them a supported, owner-opted-in choice, the same way Plausible/Fathom always were.
const BLOCKED_SCRIPTS: Array<{ pattern: RegExp; matches: (content: string) => boolean }> = [
  { pattern: /facebook\.net.*fbevents/i, matches: containsFacebookPixel },
  { pattern: /hotjar\.com/i, matches: (content) => /hotjar\.com/i.test(content) },
];

const BLOCKED_ROUTES = [/\/keystatic(?:\/|$)/i, /\/api\/keystatic/i];

/**
 * Whether `content` matches `/facebook\.net.*fbevents/i`, decided in linear time. The regex is
 * quadratic when `facebook.net` recurs with no `fbevents` after it on the same line: each
 * occurrence scans to the end of the line. `.` stops at line terminators, so a match is a line
 * holding `facebook.net` with `fbevents` somewhere after it; the first `facebook.net` on a line is
 * the best candidate, and the next `fbevents` is looked up at most once per position.
 */
function containsFacebookPixel(content: string): boolean {
  const host = /facebook\.net/gi;
  const pixel = /fbevents/gi;
  const lineBreak = /[\n\r\u2028\u2029]/g;
  // Where the next `fbevents` starts; -1 until the first lookup. Only looked up again once a
  // `facebook.net` ends past it, so each stretch of the input is searched for `fbevents` once.
  let pixelAt = -1;
  for (let h = host.exec(content); h !== null; h = host.exec(content)) {
    const afterHost = h.index + h[0].length;
    if (pixelAt < afterHost) {
      pixel.lastIndex = afterHost;
      const found = pixel.exec(content);
      if (found === null) return false; // no `fbevents` after here, so none after any later host
      pixelAt = found.index;
    }
    lineBreak.lastIndex = h.index;
    const lineEnd = lineBreak.exec(content)?.index ?? content.length;
    if (pixelAt < lineEnd) return true;
    host.lastIndex = lineEnd;
  }
  return false;
}

/**
 * The tags `/<name\b[^>]*>/gi` would match — each opener through the first `>` after it — found
 * in linear time. `opener` is a global regex for just the opening (`/<(script|link)\b/gi`); its
 * first capture group, if any, is yielded as `name`. The `[^>]*>` form is quadratic on openers
 * with no `>` after them (every later opener rescans to the end); once no `>` follows one opener,
 * none follows any later one, so the scan stops there.
 */
function* tagsOpenedBy(content: string, opener: RegExp): Generator<{ tag: string; name: string }> {
  opener.lastIndex = 0;
  for (let m = opener.exec(content); m !== null; m = opener.exec(content)) {
    const end = content.indexOf(">", m.index);
    if (end === -1) return;
    yield { tag: content.slice(m.index, end + 1), name: m[1] ?? "" };
    opener.lastIndex = end + 1;
  }
}

/**
 * Media hosts belonging to the platforms the embed snapshotter supports (#682). A reference to
 * one of these in built output means an embed is hotlinking rather than serving its snapshotted
 * copy, which leaks every visitor's IP and Referer to the platform — the tracking ADR-0008
 * exists to prevent. Anchor hrefs are excluded: a permalink back to the original post is the
 * point of a citation.
 *
 * Invariant: no entry may be a domain suffix of another entry here (e.g. don't add back
 * "scontent.cdninstagram.com" alongside "cdninstagram.com"). Matching is substring-based, and a
 * generic host already substring-matches every subdomain of it — a redundant, more-specific pair
 * doesn't catch anything extra, and previously caused a single hotlinked URL to be double-reported
 * once per matching entry (see the checkEmbedMedia doc comment for how that's guarded against now).
 *
 * Invariant: every entry must stay lower-case — checkEmbedMedia lower-cases the matched URL
 * value before comparing against this list (hostnames are case-insensitive by DNS definition,
 * but JS string `includes` is not), so an upper-case entry here would never match.
 */
const EMBED_MEDIA_HOSTS = [
  "pbs.twimg.com",
  "video.twimg.com",
  "abs.twimg.com",
  "cdninstagram.com",
  "cdn.bsky.app",
  "i.ytimg.com",
  "img.youtube.com",
  /** Mastodon media is per-instance; files.* covers the common CDN shape. */
  "files.mastodon.social",
];

/** One `exposed-token` error per secret pattern that matches `content`. Shared by the `dist/`
 * walk and the `--source` sweep so both scan for exactly the same shapes. */
export function checkSecrets(content: string, file: string): Issue[] {
  const issues: Issue[] = [];
  for (const { name, pattern } of SECRET_PATTERNS) {
    pattern.lastIndex = 0;
    const m = pattern.exec(content);
    if (m) {
      issues.push({
        severity: "error",
        category: "exposed-token",
        message: `Possible ${name} exposed`,
        file,
        location: locateMatch(content, m.index, m[0].length),
      });
    }
  }
  return issues;
}

/** One `third-party-script` warning per `BLOCKED_SCRIPTS` pattern that matches built HTML. */
export function checkBlockedScripts(content: string, file: string): Issue[] {
  const issues: Issue[] = [];
  for (const { pattern, matches } of BLOCKED_SCRIPTS) {
    if (matches(content)) {
      issues.push({
        severity: "warning",
        category: "third-party-script",
        message: `Third-party tracking script detected: ${pattern.source}`,
        file,
      });
    }
  }
  return issues;
}

/** One `keystatic-route` error per `BLOCKED_ROUTES` pattern that matches built HTML: the
 * Keystatic admin UI is dev-only and must never reach production output. */
export function checkBlockedRoutes(content: string, file: string): Issue[] {
  const issues: Issue[] = [];
  for (const pattern of BLOCKED_ROUTES) {
    if (pattern.test(content)) {
      issues.push({
        severity: "error",
        category: "keystatic-route",
        message: "Keystatic admin route found in production output",
        file,
      });
    }
  }
  return issues;
}

/** `<a … href="mailto:ADDRESS[?…]" …>TEXT</a>` where TEXT is plain text (no markup). Group 2 is
 *  the address, group 3 the text, which `checkPII` trims before it compares them. Every part is
 *  bounded by a delimiter it can't contain, so there is no backtracking between adjacent parts:
 *  a `\s*` around the text would make a long whitespace run cubic (#2336 review). */
const MAILTO_SELF_LINK =
  /<a\s[^<>]*?href\s*=\s*(["'])mailto:([a-zA-Z0-9._%+-]+@[a-zA-Z0-9.-]+\.[a-zA-Z]{2,})(?:\?[^"'<>]*)?\1[^<>]*>([^<]*)<\/a\s*>/gi;

/** The same link in Markdown, `[ADDRESS](mailto:ADDRESS)`. A feed's summary is the start of the
 *  post's Markdown when the post has no summary of its own. */
const MAILTO_SELF_LINK_MARKDOWN =
  /\[([a-zA-Z0-9._%+-]+@[a-zA-Z0-9.-]+\.[a-zA-Z]{2,})\]\(mailto:([a-zA-Z0-9._%+-]+@[a-zA-Z0-9.-]+\.[a-zA-Z]{2,})/gi;

/** HTML as it was before a feed or a script escaped it: `&lt;a href=&quot;…` (Atom and RSS) or
 *  `<a href=\"…` (JSON Feed). */
function unescapeMarkup(content: string): string {
  return decodeCharacterReferences(content).replace(/\\(["'/])/g, "$1");
}

/**
 * The addresses in `content`, in lower case, that are the text of their own `mailto:` link, what
 * the `mailto-link` repair makes. Showing the address there is the same intent as the link. The
 * link counts in the escaped HTML of a feed too, so a post passes there when its page does (#2775).
 */
function linkedAddresses(content: string): Set<string> {
  const linked = new Set<string>();
  if (!/mailto:/i.test(content)) return linked;
  const add = (target: string, text: string) => {
    if (target.toLowerCase() === text.trim().toLowerCase()) linked.add(target.toLowerCase());
  };
  // As written too: unescaping a page can put a `>` or a quote inside one of its attributes.
  for (const html of new Set([content, unescapeMarkup(content)])) {
    for (const [, , target, text] of html.matchAll(MAILTO_SELF_LINK)) add(target, text);
  }
  for (const [, text, target] of content.matchAll(MAILTO_SELF_LINK_MARKDOWN)) add(target, text);
  return linked;
}

/** A built HTML page under `dist/`, the only place a `mailto-link` repair applies. */
function isBuiltPage(file: string): boolean {
  const normalized = file.replace(/\\/g, "/");
  return normalized.startsWith("dist/") && normalized.toLowerCase().endsWith(".html");
}

/** A `<meta>` tag whose attributes hold no `<` or `>`. Stopping at `<` keeps the scan linear. */
const META_TAG = /<meta\s[^<>]*>/gi;
const FEDIVERSE_CREATOR_NAME = /\sname\s*=\s*["']?fediverse:creator(?=["'\s/>])/i;
/** The tag's `content` when it is one address-shaped value and nothing else. Group 3 is the value. */
const FEDIVERSE_CREATOR_VALUE =
  /(\scontent\s*=\s*(["']?))([a-zA-Z0-9._%+-]+@[a-zA-Z0-9.-]+\.[a-zA-Z]{2,})(?=\2(?:[\s/>]|$))/i;

/**
 * Blanks the handle in `<meta name="fediverse:creator">`, which Mastodon reads to credit a shared
 * link's author. Mastodon accepts it without its first `@`, where only the tag tells it from an
 * email address (#2676). Any other text in the tag is left for the scan.
 */
function blankFediverseCreator(content: string): string {
  return content.replace(META_TAG, (tag) =>
    FEDIVERSE_CREATOR_NAME.test(tag)
      ? tag.replace(FEDIVERSE_CREATOR_VALUE, (_match, before: string, _quote: string, handle: string) => before + " ".repeat(handle.length))
      : tag,
  );
}

/**
 * Scan content for likely PII (email, phone, SSN). One issue per pattern per file.
 *
 * What the owner published on purpose is not accidental exposure, so these pass: a `mailto:`
 * link's target (e.g. a contact-form fallback the owner deliberately configured), an address that is
 * the text of its own `mailto:` link anywhere in the file, and the email and phone numbers in
 * `published`, from the site's own profile (#2676) and its list of public phone numbers. A fediverse handle isn't an email at all, and
 * a coordinate in a link isn't a phone number (#2775). Files that `VENDORED_EMAIL_EXEMPT`
 * names skip the email check entirely, and `OLD_POSTS_PAGE` files skip the
 * phone check. The SSN pattern is unaffected by any of these.
 */
export function checkPII(content: string, file: string, published: PublishedContacts = NOTHING_PUBLISHED): Issue[] {
  const issues: Issue[] = [];
  // Blanked to spaces, not removed, so match positions in it are positions in `content`.
  const haystacks: Record<string, string | undefined> = {
    email: blankFediverseCreator(content)
      .replace(/mailto:[a-zA-Z0-9._%+-]+@[a-zA-Z0-9.-]+\.[a-zA-Z]{2,}/g, (link) => " ".repeat(link.length)),
    phone: blankLinkCoordinates(content),
  };
  const passing = { ...published, emails: new Set([...published.emails, ...linkedAddresses(content)]) };
  const normalized = file.replace(/\\/g, "/");
  const emailExempt = VENDORED_EMAIL_EXEMPT.some((dir) => dir.test(normalized));
  for (const { name, find } of PII_PATTERNS) {
    if (name === "email" && emailExempt) continue;
    if (name === "phone" && OLD_POSTS_PAGE.test(normalized)) continue;
    const match = find(haystacks[name] ?? content, passing);
    if (match) {
      const value = content.slice(match.index, match.index + match.length);
      const ambiguous = sharesPublishedMask(name, value, passing);
      const mask = ambiguous ? maskAmbiguous(name) : name === "email" ? maskExcerpt : maskDigits;
      issues.push({
        severity: "error",
        category: `pii-${name.toLowerCase()}`,
        message: `Possible ${name} found`,
        file,
        location: locateMatch(content, match.index, match.length, mask),
        // Only an email on a built page can become a link; a phone number or SSN has no safe
        // automatic repair, and an ambiguous email could be mistaken for the published one.
        ...(name === "email" && !ambiguous && isBuiltPage(file) ? { fix: "mailto-link" as const } : {}),
      });
    }
  }
  return issues;
}

/**
 * Hotlinked platform media in built output. Scans the resource-loading contexts a browser
 * actually fetches from — `src`/`srcset` attributes (double-quoted, single-quoted, or unquoted,
 * so hand-authored or pasted embed HTML is caught too, not just Astro's always-quoted compiled
 * output; `\bsrc` also matches `data-src`, which is desirable — a lazy-loaded image still
 * describes a real fetch) and CSS `url(...)` — for a value naming one of the
 * `EMBED_MEDIA_HOSTS`. `href` is never matched, so a citation permalink to the original post
 * passes even when it points at a listed host.
 *
 * Matching is per-occurrence, not per-host: each `src`/`srcset`/`url()` match is checked and
 * reported independently, so two distinct hotlinks in the same file are two issues even when
 * both happen to match the same generic host entry (e.g. two different `*.cdninstagram.com`
 * subdomains) — a file-wide "did this host appear anywhere" pass would only catch one of them.
 */
export function checkEmbedMedia(content: string, file: string): Issue[] {
  const issues: Issue[] = [];
  // The unquoted `url(...)` value excludes `(` as well as `)`: CSS doesn't allow an unescaped
  // paren there, and without the exclusion a failed match could run on into the next `url(`,
  // so every later start rescanned to the end of the input — quadratic time on writer-supplied
  // drafts (`url(` + `url(!` × n; CodeQL js/polynomial-redos). Bounded, each attempt stops at
  // the next paren and the scan stays linear.
  const urlContextPattern =
    /\b(?:src|srcset)\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s>]+))|url\(\s*(?:"([^"]*)"|'([^']*)'|([^()\s]+))\s*\)/gi;
  let m: RegExpExecArray | null;
  while ((m = urlContextPattern.exec(content)) !== null) {
    const value = m[1] ?? m[2] ?? m[3] ?? m[4] ?? m[5] ?? m[6] ?? "";
    const host = EMBED_MEDIA_HOSTS.find((h) => value.toLowerCase().includes(h));
    if (host) {
      issues.push({
        severity: "error",
        category: "embed-media-hotlink",
        message: `Embed media hotlinked from ${host} — run "npm run embed -- <url>" to snapshot it first-party.`,
        file,
      });
    }
  }
  return issues;
}

/**
 * Insecure (http://) subresource references in built HTML/CSS. Targets resource
 * attributes (`src`) and CSS `url(...)` only — NOT `href` — so anchor links and
 * `xmlns="http://..."` declarations do not false-positive. Advisory: slice A's
 * `upgrade-insecure-requests` auto-upgrades these at runtime. One issue per file.
 */
export function checkMixedContent(content: string, file: string): Issue[] {
  const patterns = [/\bsrc\s*=\s*["']http:\/\//i, /url\(\s*["']?http:\/\//i];
  for (const pattern of patterns) {
    if (pattern.test(content)) {
      return [{ severity: "warning", category: "mixed-content", message: "Mixed content: insecure http:// resource reference", file }];
    }
  }
  return [];
}

/**
 * External (absolute or protocol-relative) <script> and stylesheet <link> tags
 * with a subresource-integrity problem: either missing `integrity`, or carrying
 * `integrity` without the `crossorigin` attribute it requires — the browser
 * blocks the response on CORS before integrity is evaluated, so the resource
 * silently fails to load. Heuristic tag-level regex match; multi-line tag
 * attributes are not matched. One issue per offending tag.
 *
 * No allowlist: this intentionally also warns on auto-updating, unversioned CDN
 * scripts (e.g. the Cloudflare Web Analytics beacon, legacy Google gtag.js) that
 * can't carry a stable `integrity` hash without breaking on the vendor's next
 * content rotation — for those, the warning firing is the expected, disposed
 * outcome (Cloudflare beacon: #1165), not a gap to fix. Advisory only
 * (`severity: "warning"`); doesn't block deploys unless `--strict` is passed.
 */
export function checkSRI(content: string, file: string): Issue[] {
  const issues: Issue[] = [];
  for (const { tag, name } of tagsOpenedBy(content, /<(script|link)\b/gi)) {
    const isScript = name.toLowerCase() === "script";
    const urlAttr = isScript
      ? /\bsrc\s*=\s*["'](?:https?:)?\/\//i
      : /\bhref\s*=\s*["'](?:https?:)?\/\//i;
    if (!urlAttr.test(tag)) continue;
    if (!isScript && !/\brel\s*=\s*["'][^"']*stylesheet/i.test(tag)) continue;
    const kind = isScript ? "script" : "stylesheet";
    if (!/\bintegrity\s*=/i.test(tag)) {
      issues.push({ severity: "warning", category: "sri-missing", message: `External ${kind} without subresource integrity (SRI)`, file });
    } else if (!/\scrossorigin\b/i.test(tag)) {
      issues.push({
        severity: "warning",
        category: "sri-missing",
        message: `External ${kind} has integrity but is missing crossorigin (will fail CORS)`,
        file,
      });
    }
  }
  return issues;
}

/**
 * Anchors that open a new tab (`target="_blank"`) without `rel="noopener"`,
 * which can expose `window.opener`. `rel="noreferrer"` also implies noopener
 * (per the HTML spec and all modern browsers), so either token is accepted.
 * Advisory — modern browsers imply noopener, but explicit is safer. One issue
 * per offending anchor.
 */
export function checkExternalLinkRel(content: string, file: string): Issue[] {
  const issues: Issue[] = [];
  for (const { tag } of tagsOpenedBy(content, /<a\b/gi)) {
    if (!/\btarget\s*=\s*["']_blank["']/i.test(tag)) continue;
    const relMatch = tag.match(/\brel\s*=\s*["']([^"']*)["']/i);
    const rel = relMatch ? relMatch[1].toLowerCase() : "";
    if (!/\bnoopener\b|\bnoreferrer\b/.test(rel)) {
      issues.push({ severity: "warning", category: "external-link-rel", message: 'Link with target="_blank" missing rel="noopener"', file });
    }
  }
  return issues;
}

/**
 * Defense-in-depth backstop for the composer-only restricted-posting design (#963 §2.1, #1569): a
 * `visibility: contacts` post publishes straight into the Worker's D1 store via Micropub and must
 * never be written to `Source/` as content-collection frontmatter. This isn't the enforcement
 * mechanism — the composer never offers to write it there — it's a check that fires if a future
 * regression, sync bug, or manual edit did.
 */
export function checkNoRestrictedContentInSource(relPath: string, content: string): Issue[] {
  if (!RESTRICTED_VISIBILITY_PATTERN.test(content)) return [];
  return [{
    severity: "error",
    category: "restricted-content-in-source",
    message: 'Restricted (visibility: contacts) content found in Source/ — restricted posts must publish via Micropub straight to the Worker, never as Source/ content.',
    file: relPath,
    remediation: "Remove the restricted content from Source/; it belongs in the Worker's D1 post store, not the git-canonical site.",
  }];
}

/**
 * Same backstop as `checkNoRestrictedContentInSource`, for the built `dist/` output: restricted
 * content must never reach the static build, since it's served exclusively through the Worker's
 * IndieAuth read gate (#1568), never the CDN-served static site.
 */
export function checkNoRestrictedContentInDist(relPath: string, content: string): Issue[] {
  if (!RESTRICTED_VISIBILITY_PATTERN.test(content)) return [];
  return [{
    severity: "error",
    category: "restricted-content-in-dist",
    message: 'Restricted (visibility: contacts) content found in the built dist/ output — it must be served only through the Worker\'s read gate, never the static build.',
    file: relPath,
    remediation: "Rebuild after removing the restricted content from Source/, and check for a regression in the composer/Micropub-to-D1 publish path.",
  }];
}

/**
 * What a Content-Security-Policy lets through as inline `<script>` — the part of the policy
 * `checkInlineScripts` needs. Built by `inlineScriptPolicy` from the CSP header value.
 */
export interface InlineScriptPolicy {
  /** `'unsafe-inline'` is in effect: every inline script runs. */
  allowsAll: boolean;
  /** `'sha256-…'` / `'sha384-…'` / `'sha512-…'` source expressions, as `"<alg>-<base64>"`. */
  hashes: ReadonlySet<string>;
  /** `'inline-speculation-rules'` is present: inline `type="speculationrules"` is allowed. */
  allowsSpeculationRules: boolean;
}

/** The policy for a missing CSP: nothing is checked against it, every inline script is allowed. */
const NO_CSP: InlineScriptPolicy = { allowsAll: true, hashes: new Set(), allowsSpeculationRules: true };

/**
 * Reads the directive that governs `<script>` elements out of a CSP header value: `script-src-elem`,
 * else `script-src`, else `default-src` (CSP3 §6.1.1's fallback list). `null` (no CSP) yields a
 * policy that allows everything — `checkHeaders` already reports the missing policy, and the
 * browser enforces nothing without one, so an inline script isn't broken there.
 *
 * `'unsafe-inline'` is ignored by the browser once the same directive has a hash, a nonce or
 * `'strict-dynamic'` (CSP3 §6.7.3.3), so it only counts when none of those is present.
 */
export function inlineScriptPolicy(csp: string | null): InlineScriptPolicy {
  if (csp === null) return NO_CSP;
  const sources = effectiveSources(cspDirectives(csp), "script-src-elem");
  // No directive governs scripts at all: CSP places no restriction on them.
  if (sources === undefined) return NO_CSP;
  const { allowsAll, hashes } = sourceList(sources);
  return {
    allowsAll,
    hashes,
    allowsSpeculationRules: sources.some((s) => s.toLowerCase() === "'inline-speculation-rules'"),
  };
}

/** A CSP header value's directives by lower-cased name, each with its source list (the first
 * occurrence of a directive wins, as in CSP3 §2.2.1's parser). */
function cspDirectives(csp: string): Map<string, string[]> {
  const directives = new Map<string, string[]>();
  for (const part of csp.split(";")) {
    const [name, ...values] = part.trim().split(/\s+/);
    if (name && !directives.has(name.toLowerCase())) directives.set(name.toLowerCase(), values);
  }
  return directives;
}

/** The source list CSP3 consults for an inline check (its effective-directive fallback): `specific` (`script-src-elem` or
 * `script-src-attr`), else `script-src`, else `default-src`; `undefined` when none is present. */
function effectiveSources(directives: Map<string, string[]>, specific: string): string[] | undefined {
  return directives.get(specific) ?? directives.get("script-src") ?? directives.get("default-src");
}

/**
 * The inline-relevant parts of one source list: its hash sources, whether it has
 * `'unsafe-hashes'`, and whether it allows all inline behavior. `'unsafe-inline'` is ignored by
 * the browser once the same list has a hash, a nonce or `'strict-dynamic'` (CSP3 §6.7.3.3), so it
 * only counts when none of those is present.
 */
function sourceList(sources: string[]): { allowsAll: boolean; hashes: Set<string>; unsafeHashes: boolean } {
  const lower = sources.map((s) => s.toLowerCase());
  const hashes = new Set<string>();
  for (const source of sources) {
    const m = /^'(sha(?:256|384|512))-([A-Za-z0-9+/_-]+={0,2})'$/i.exec(source);
    if (m) hashes.add(`${m[1].toLowerCase()}-${m[2]}`);
  }
  const overridesUnsafeInline =
    hashes.size > 0 || lower.some((s) => s.startsWith("'nonce-")) || lower.includes("'strict-dynamic'");
  return {
    allowsAll: lower.includes("'unsafe-inline'") && !overridesUnsafeInline,
    hashes,
    unsafeHashes: lower.includes("'unsafe-hashes'"),
  };
}

/** `type` values the browser runs as script (HTML §4.12.1 — a JavaScript MIME type essence, or
 * `module`) or treats as inline script for CSP (`importmap`, `speculationrules`). The whole
 * trimmed value must match, so any other type — JSON-LD, a template, or a MIME type with
 * parameters such as `text/javascript; charset=utf-8` — is a data block, which the browser never
 * runs and CSP never checks. */
const JS_MIME_ESSENCES = new Set([
  "application/ecmascript", "application/javascript", "application/x-ecmascript",
  "application/x-javascript", "text/ecmascript", "text/javascript", "text/javascript1.0",
  "text/javascript1.1", "text/javascript1.2", "text/javascript1.3", "text/javascript1.4",
  "text/javascript1.5", "text/jscript", "text/livescript", "text/x-ecmascript", "text/x-javascript",
]);

type ScriptKind = "script" | "speculationrules" | "data";

/**
 * The attributes of an opening tag, by lower-cased name (first occurrence wins, as in the HTML
 * tokenizer), with quoted values unwrapped. Reads names and values in one left-to-right pass, so
 * an `src=` inside another attribute's quoted value is never mistaken for an `src` attribute.
 */
function tagAttributes(openTag: string): Map<string, string> {
  const attributes = new Map<string, string>();
  const attribute = /([^\s"'>\/=]+)(?:\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s>]*)))?/g;
  // Skip the `<script` tag name itself.
  attribute.lastIndex = openTag.search(/[\s/>]/);
  for (let m = attribute.exec(openTag); m !== null; m = attribute.exec(openTag)) {
    const name = m[1].toLowerCase();
    if (!attributes.has(name)) attributes.set(name, m[2] ?? m[3] ?? m[4] ?? "");
  }
  return attributes;
}

/**
 * Per HTML's "prepare the script element" (§4.12.1), the whole trimmed `type` value has to be a
 * JavaScript MIME type essence match (or `module`, `importmap`, `speculationrules`); anything
 * else, parameters included (`text/javascript; charset=utf-8`), is a data block the browser never
 * runs. With no `type`, a legacy `language` attribute that isn't a JavaScript language makes it a
 * data block too.
 */
function scriptKind(attributes: Map<string, string>): ScriptKind {
  const typeValue = attributes.get("type");
  if (typeValue === undefined) {
    const language = attributes.get("language");
    if (language === undefined || language === "") return "script";
    return /^(?:java|ecma|j|live)script(?:1\.[0-5])?$/i.test(language.trim()) ? "script" : "data";
  }
  const type = typeValue.trim().toLowerCase();
  if (type === "" || type === "module" || type === "importmap") return "script";
  if (type === "speculationrules") return "speculationrules";
  return JS_MIME_ESSENCES.has(type) ? "script" : "data";
}

/**
 * Index just past the end of the HTML comment whose `<!--` starts at `start`, or -1 when it never
 * ends (the comment then runs to the end of the content). Follows the tokenizer: `<!-->` and
 * `<!--->` end right there as empty comments ("abrupt-closing-of-empty-comment"), and `--!>` ends
 * one as well as `-->` ("incorrectly-closed-comment").
 */
function commentEnd(content: string, start: number): number {
  const after = start + 4;
  if (content.startsWith(">", after)) return after + 1;
  if (content.startsWith("->", after)) return after + 2;
  const close = /--!?>/g;
  close.lastIndex = after;
  const m = close.exec(content);
  return m === null ? -1 : m.index + m[0].length;
}

/**
 * Index of the `>` that ends the tag opened at `start`, skipping any `>` inside a quoted attribute
 * value, or -1 when the tag never ends. An unterminated quote runs to the end of the content, so
 * the caller stops scanning there and the overall scan stays linear.
 */
function tagEnd(content: string, start: number): number {
  let quote: string | null = null;
  for (let i = start; i < content.length; i++) {
    const c = content[i];
    if (quote !== null) {
      if (c === quote) quote = null;
    } else if (c === '"' || c === "'") {
      // Quotes only open an attribute value right after `=` (optionally spaced); elsewhere they
      // are just characters in the tag, as the tokenizer treats them.
      if (/=\s*$/.test(content.slice(Math.max(start, i - 16), i))) quote = c;
    } else if (c === ">") {
      return i;
    }
  }
  return -1;
}

/**
 * Inline `<script>` bodies in built HTML that the site's own CSP would block (#2228). The
 * template's policy is `script-src 'self'` with no `'unsafe-inline'`, so all of a site's
 * JavaScript has to ship as files (`public/scripts/*.js`, or Astro's bundled `<script>`s). An
 * inline body that reaches `dist/` some other way — an integration, an imported page, an `is:inline`
 * in a component — would deploy and then silently not run in visitors' browsers (#1527, #1528).
 *
 * Skips scripts with a `src` (the body is ignored), data blocks (JSON-LD and other non-script
 * types), empty bodies, commented-out scripts, and anything `policy` allows. A script is allowed
 * by hash when `hash` is given and its digest of the body text (newlines normalized to LF, as the
 * browser does) is in `policy.hashes`; `hash` is injected so this
 * module stays import-free (pass Node's `createHash`, or Web Crypto's result, from the caller).
 * Nonces are not honored: a nonce baked into static HTML is the same for every visitor, which
 * defeats it.
 *
 * One error per file, naming how many scripts are affected and quoting the first, so a layout
 * that inlines a script on every page doesn't bury the rest of the report.
 */
export function checkInlineScripts(
  content: string,
  file: string,
  policy: InlineScriptPolicy,
  hash?: (algorithm: "sha256" | "sha384" | "sha512", body: string) => string,
): Issue[] {
  if (policy.allowsAll) return [];
  const blocked: string[] = [];
  // `<script` followed by whitespace, `/` or `>` — not `<script-loader>` or another custom element
  // whose name merely starts with "script".
  const opener = /<script(?=[\s/>])/gi;
  const closer = /<\/script(?=[\s/>])/gi;
  let position = 0;
  // Where the next `<!--` at or after `position` starts (-1: none left). Cached, and searched
  // again only once `position` has moved past it, so a page with many scripts and one late
  // comment isn't rescanned to that comment once per script.
  let nextComment = content.indexOf("<!--");
  while (position < content.length) {
    opener.lastIndex = position;
    const m = opener.exec(content);
    if (m === null) break;
    if (nextComment !== -1 && nextComment < position) nextComment = content.indexOf("<!--", position);
    // An HTML comment that starts before this `<script` hides everything up to its `-->`,
    // including any commented-out script; jump past it and look again.
    if (nextComment !== -1 && nextComment < m.index) {
      const end = commentEnd(content, nextComment);
      if (end === -1) break;
      position = end;
      continue;
    }
    const openEnd = tagEnd(content, m.index);
    if (openEnd === -1) break;
    const openTag = content.slice(m.index, openEnd + 1);
    closer.lastIndex = openEnd + 1;
    const close = closer.exec(content);
    const body = content.slice(openEnd + 1, close === null ? content.length : close.index);
    // Resume after this element, so a "<script" inside a script's own string literal isn't
    // mistaken for a second element.
    if (close === null) {
      position = content.length;
    } else {
      const closeEnd = content.indexOf(">", close.index);
      position = closeEnd === -1 ? content.length : closeEnd + 1;
    }

    const attributes = tagAttributes(openTag);
    if (attributes.has("src") || body.trim() === "") continue;
    const kind = scriptKind(attributes);
    if (kind === "data") continue;
    if (kind === "speculationrules" && policy.allowsSpeculationRules) continue;
    if (hash !== undefined && policy.hashes.size > 0) {
      // The tokenizer normalizes CRLF and lone CR to LF before the browser hashes the script
      // text, so a file with Windows line endings must be hashed the same way.
      const hashedText = body.replace(/\r\n?/g, "\n");
      const algorithms = new Set([...policy.hashes].map((h) => h.slice(0, h.indexOf("-")) as "sha256" | "sha384" | "sha512"));
      if ([...algorithms].some((alg) => policy.hashes.has(`${alg}-${hash(alg, hashedText)}`))) continue;
    }
    blocked.push(body);
  }
  if (blocked.length === 0) return [];
  const first = blocked[0].replace(/\s+/g, " ").trim();
  const snippet = first.length > 80 ? `${first.slice(0, 80)}…` : first;
  const count = blocked.length === 1 ? "A script" : `${blocked.length} scripts`;
  return [{
    severity: "error",
    category: "csp-misconfigured",
    message: `${count} on this page won't run once published — the site's security policy only runs scripts loaded from files. First one: "${snippet}"`,
    file,
    remediation:
      "Move the script into its own file (e.g. public/scripts/) and load it with <script src=\"…\">, passing any settings through data-* attributes.",
  }];
}

/**
 * What a Content-Security-Policy lets through as JavaScript written into HTML attributes — the
 * part of the policy `checkInlineHandlers` needs. Built by `inlineAttributePolicy`.
 */
export interface InlineAttributePolicy {
  /** Event-handler attributes (`onclick="…"`) all run: `'unsafe-inline'` is in effect for them. */
  handlersAllowAll: boolean;
  /** Hashes a handler's value may match. Empty unless the list also has `'unsafe-hashes'`, which
   * CSP requires before a hash can allow an attribute (CSP3 "does element match source list"). */
  handlerHashes: ReadonlySet<string>;
  /** `javascript:` URLs run: `'unsafe-inline'` is in effect for navigations. */
  javascriptURLsAllowAll: boolean;
}

const NO_ATTRIBUTE_CSP: InlineAttributePolicy = { handlersAllowAll: true, handlerHashes: new Set(), javascriptURLsAllowAll: true };

/**
 * Reads the inline-attribute policy out of a CSP header value. Handlers are governed by
 * `script-src-attr`, `javascript:` navigations by `script-src-elem`, each falling back to
 * `script-src` and then `default-src`. `null`, or no directive covering scripts, allows
 * everything (see `inlineScriptPolicy`). A hash never allows a `javascript:` URL here: browsers
 * disagree on what text they hash for one, so the gate doesn't guess.
 */
export function inlineAttributePolicy(csp: string | null): InlineAttributePolicy {
  if (csp === null) return NO_ATTRIBUTE_CSP;
  const directives = cspDirectives(csp);
  const attr = effectiveSources(directives, "script-src-attr");
  const elem = effectiveSources(directives, "script-src-elem");
  const handlers = attr === undefined ? undefined : sourceList(attr);
  return {
    handlersAllowAll: handlers === undefined || handlers.allowsAll,
    handlerHashes: handlers !== undefined && handlers.unsafeHashes ? handlers.hashes : new Set(),
    javascriptURLsAllowAll: elem === undefined || sourceList(elem).allowsAll,
  };
}

/** Elements whose content the tokenizer reads as text, not markup — so a `<button onclick>` written
 * inside one is never an element. `noscript` is included because its content only becomes markup
 * when scripting is off, and then no handler runs anyway. `plaintext` runs to the end of the page. */
const RAW_TEXT_ELEMENTS = new Set([
  "script", "style", "textarea", "title", "xmp", "iframe", "noembed", "noframes", "noscript", "plaintext",
]);

/** URL-valued attributes a `javascript:` URL runs from when followed, submitted or loaded. */
const NAVIGATION_URL_ATTRIBUTES = ["href", "xlink:href", "src", "action", "formaction"];

/** How deep `checkInlineHandlers` follows `<iframe srcdoc>` documents nested in one another. */
const MAX_SRCDOC_DEPTH = 4;

/** Decodes the character references that matter for reading an attribute value as a URL or as
 * handler text: numeric ones and a few named ones. Others are left as written. */
function decodeCharacterReferences(value: string): string {
  if (!value.includes("&")) return value;
  const named: Record<string, string> = {
    amp: "&", lt: "<", gt: ">", quot: '"', apos: "'", colon: ":", tab: "\t", newline: "\n", nbsp: " ",
  };
  return value.replace(/&(?:#(\d{1,7})|#[xX]([0-9a-fA-F]{1,6})|([A-Za-z]{2,8}));?/g, (whole, dec, hex, name) => {
    if (dec !== undefined || hex !== undefined) {
      const code = dec !== undefined ? Number(dec) : parseInt(hex, 16);
      return code > 0 && code <= 0x10ffff ? String.fromCodePoint(code) : whole;
    }
    return named[name.toLowerCase()] ?? whole;
  });
}

/**
 * A `javascript:` URL that does something, or `null`. Reads the value the way the URL parser does
 * (leading C0 controls and spaces stripped, tabs and newlines removed anywhere, scheme
 * case-insensitive), then percent-decodes the body as the browser does before running it. The
 * common no-op placeholders are not reported — `javascript:`, `javascript:;`, `javascript:void(0)`
 * (or `void 0`, `void(1)`), `javascript:undefined`, and a body that is only a `//` comment
 * (`javascript://`) — since CSP blocking them changes nothing a visitor sees. A `//` body with a
 * line break in it (`javascript://%0Aalert(1)`) is live code, and is reported.
 */
function liveJavascriptURL(raw: string): string | null {
  const url = decodeCharacterReferences(raw).replace(/[\t\n\r]/g, "").replace(/^[\u0000-\u0020]+/, "");
  if (!/^javascript:/i.test(url)) return null;
  let body = url.slice("javascript:".length);
  try {
    body = decodeURIComponent(body);
  } catch {
    // A malformed escape: the browser leaves it as written, and so does the check.
  }
  if (/^\s*\/\//.test(body) && !/[\n\r\u2028\u2029]/.test(body)) return null;
  const compact = body.replace(/\s+/g, "");
  return /^(?:void(?:\(\d+\)|\d+)|undefined|)?;?$/i.test(compact) ? null : url;
}

/**
 * JavaScript written into HTML attributes of built pages that the site's own CSP would block
 * (#2232): inline event handlers (`<button onclick="…">`) and `javascript:` URLs
 * (`<a href="javascript:…">`). Both deploy fine and then silently do nothing for visitors, like
 * the inline `<script>` bodies `checkInlineScripts` reports (#2228).
 *
 * Only HTML (and inline SVG/MathML) elements are read. A tag name with a `:` is skipped: it is
 * not an element the page's DOM runs handlers for — the template's own
 * `<esi:include … onerror="continue">` is an edge directive, not an event handler. Custom elements
 * (`<my-widget onclick>`) are checked, since the browser does run handlers on them. Comments and
 * raw-text element bodies (`<script>`, `<style>`, `<textarea>`, …) are skipped, attributes are
 * read quote-aware (so `data-onclick` and an `onclick=` inside another attribute's value don't
 * count), and empty handlers are ignored. With `'unsafe-hashes'` and `hash`, a handler whose
 * value's digest is in the policy passes.
 *
 * `<object data="javascript:…">` is checked, and an `<iframe srcdoc>` document — which inherits
 * the page's CSP — is decoded and scanned the same way, up to `MAX_SRCDOC_DEPTH` levels deep.
 *
 * Known limit: inside `<svg>`/`<math>`, the tokenizer reads `title` and `style` children as markup,
 * but this scan treats them as raw text everywhere, so a handler on an element nested inside an SVG
 * `<title>` or `<style>` is missed. Rare in practice, and only ever a missed report, never a false
 * one.
 *
 * One error per file, naming how many attributes are affected and quoting the first.
 */
export function checkInlineHandlers(
  content: string,
  file: string,
  policy: InlineAttributePolicy,
  hash?: (algorithm: "sha256" | "sha384" | "sha512", body: string) => string,
): Issue[] {
  if (policy.handlersAllowAll && policy.javascriptURLsAllowAll) return [];
  const blocked: string[] = [];
  collectInlineAttributeScripts(content, policy, hash, blocked, 0);
  if (blocked.length === 0) return [];
  const first = blocked[0].replace(/\s+/g, " ").trim();
  const snippet = first.length > 80 ? `${first.slice(0, 80)}…` : first;
  const count = blocked.length === 1 ? "A piece of JavaScript" : `${blocked.length} pieces of JavaScript`;
  return [{
    severity: "error",
    category: "csp-misconfigured",
    message: `${count} written into this page's HTML won't run once published — the site's security policy only runs scripts loaded from files. First one: ${snippet}`,
    file,
    remediation:
      "Attach the behavior from a script file instead (e.g. public/scripts/, using addEventListener), and replace javascript: links with a real address or a <button>.",
  }];
}

/** `checkInlineHandlers`' scan: appends a description of each blocked attribute to `blocked`,
 * recursing into `<iframe srcdoc>` documents while `depth` is below `MAX_SRCDOC_DEPTH`. */
function collectInlineAttributeScripts(
  content: string,
  policy: InlineAttributePolicy,
  hash: ((algorithm: "sha256" | "sha384" | "sha512", body: string) => string) | undefined,
  blocked: string[],
  depth: number,
): void {
  const algorithms = new Set([...policy.handlerHashes].map((h) => h.slice(0, h.indexOf("-")) as "sha256" | "sha384" | "sha512"));
  const tagName = /<([A-Za-z][^\s/>]*)/y;
  let position = 0;
  while (position < content.length) {
    const lt = content.indexOf("<", position);
    if (lt === -1) break;
    if (content.startsWith("<!--", lt)) {
      const end = commentEnd(content, lt);
      if (end === -1) break;
      position = end;
      continue;
    }
    tagName.lastIndex = lt;
    const m = tagName.exec(content);
    if (m === null) {
      // `</…>`, `<!doctype>`, or a bare `<` in text: not an opening tag.
      position = lt + 1;
      continue;
    }
    const openEnd = tagEnd(content, lt);
    if (openEnd === -1) break;
    position = openEnd + 1;
    const name = m[1].toLowerCase();

    if (!name.includes(":")) {
      const attributes = tagAttributes(content.slice(lt, openEnd + 1));
      for (const [attribute, value] of attributes) {
        if (!/^on[a-z]+$/.test(attribute) || policy.handlersAllowAll) continue;
        const text = decodeCharacterReferences(value);
        if (text.trim() === "") continue;
        if (hash !== undefined && [...algorithms].some((alg) => policy.handlerHashes.has(`${alg}-${hash(alg, text)}`))) continue;
        blocked.push(`<${name} ${attribute}="${text}">`);
      }
      if (!policy.javascriptURLsAllowAll) {
        for (const attribute of NAVIGATION_URL_ATTRIBUTES) {
          const value = attributes.get(attribute);
          const url = value === undefined ? null : liveJavascriptURL(value);
          if (url !== null) blocked.push(`<${name} ${attribute}="${url}">`);
        }
        const data = name === "object" ? attributes.get("data") : undefined;
        const dataURL = data === undefined ? null : liveJavascriptURL(data);
        if (dataURL !== null) blocked.push(`<object data="${dataURL}">`);
      }
      const srcdoc = name === "iframe" ? attributes.get("srcdoc") : undefined;
      if (srcdoc !== undefined && depth < MAX_SRCDOC_DEPTH) {
        collectInlineAttributeScripts(decodeCharacterReferences(srcdoc), policy, hash, blocked, depth + 1);
      }
    }

    // Skip a raw-text element's body, so markup written inside a script or textarea isn't read.
    // (A trailing `/` doesn't close these in HTML: `<script/>` still opens a script.)
    if (RAW_TEXT_ELEMENTS.has(name)) {
      if (name === "plaintext") break;
      const closer = new RegExp(`</${name}(?=[\\s/>])`, "gi");
      closer.lastIndex = position;
      const close = closer.exec(content);
      if (close === null) break;
      position = close.index + close[0].length;
    }
  }
}
