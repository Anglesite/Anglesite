/**
 * Pure logic only: the `import.meta.glob` calls live in `VisitDetails.astro` and `profile.ts`,
 * because plain `node:test` can't run them (same reason as `communityMembers.ts`).
 */

/** What a visitor needs to come by or to call. Text that the owner left empty is not here. */
export interface VisitInfo {
  hours: string[];
  /** The address on one line. */
  address?: string;
  /** Opens the way there in Apple Maps: an app on Apple devices, a web page everywhere else. */
  directions?: string;
  telephone?: string;
  /** The number as a `tel:` address. */
  call?: string;
}

const text = (value: unknown): string => (typeof value === "string" ? value.trim() : "");

/** `(209) 555-0142 ext. 5` as `tel:2095550142;ext=5` (RFC 3966), so a phone doesn't call 20955501425. */
function callAddress(telephone: string): string {
  const [, number, extension] = telephone.match(/^(.*?)(?:(?:x|ext|#)\D*(\d+)\D*)?$/i) ?? [];
  return `tel:${(number ?? telephone).replace(/(?!^\+)\D/g, "")}${extension ? `;ext=${extension}` : ""}`;
}

/** Reads the business fields of a profile. Pure, so that `node:test` can run it. */
export function visitInfo(profile: Record<string, unknown>): VisitInfo {
  const [street, locality, region, postalCode] =
    ["streetAddress", "locality", "region", "postalCode"].map((key) => text(profile[key]));
  const address = [street, locality, [region, postalCode].filter(Boolean).join(" ")].filter(Boolean).join(", ");
  const telephone = text(profile.telephone);
  return {
    hours: (Array.isArray(profile.hours) ? profile.hours : []).map(text).filter(Boolean),
    address: address || undefined,
    // A town alone is not a place to go to.
    directions: street ? `https://maps.apple.com/?daddr=${encodeURIComponent(address)}` : undefined,
    telephone: telephone || undefined,
    call: telephone ? callAddress(telephone) : undefined,
  };
}

/**
 * The business details that the owner filled in: `about` has the ones from the About page, where the
 * app's form for them is, and `profile` the ones from `src/data/profile.json`. The About page wins,
 * field by field, and a field that is empty there doesn't count.
 */
export function mergeDetails(
  about: Record<string, unknown> = {}, profile: Record<string, unknown> = {},
): Record<string, unknown> {
  const filled = Object.entries(about)
    .filter(([, value]) => (Array.isArray(value) ? value.some((entry) => text(entry) !== "") : text(value) !== ""));
  return { ...profile, ...Object.fromEntries(filled) };
}

const DAYS = ["Mo", "Tu", "We", "Th", "Fr", "Sa", "Su"];
const DAY = "(mon|tue|wed|thu|fri|sat|sun)[a-z]*\\.?";
const TIME = "(\\d{1,2})(?::(\\d{2}))?\\s*([ap])?\\.?(?:m\\b\\.?)?";
const TO = "\\s*(?:-|–|—|to|until|through)\\s*";
const LINE = new RegExp(`^(?:${DAY}(?:${TO}${DAY})?|(daily|every day|each day))[\\s,:]+(?:from\\s+)?${TIME}${TO}${TIME}$`, "i");

/**
 * A line of hours as schema.org's `openingHours` has it (`Tu-Fr 17:00-22:00`), for search engines.
 * Nothing for a line that can be read in two ways, such as `Mon 5-10`: no hours are better than
 * wrong ones. Visitors read the owner's own line in each case.
 */
export function openingHours(line: string): string | undefined {
  const match = line.trim().match(LINE);
  if (!match) return undefined;
  const [, first, last, , h1, m1 = "00", half1, h2, m2 = "00", half2] = match;
  const code = (name?: string) => DAYS.find((day) => name?.toLowerCase().startsWith(day.toLowerCase()));
  // Both times say AM or PM, or the last one shows that the clock has 24 hours.
  if (half1 || half2 ? !(half1 && half2) : Number(h2) <= 12) return undefined;
  const time = (hour: string, minute: string, half?: string) => {
    const value = half ? (Number(hour) % 12) + (half.toLowerCase() === "p" ? 12 : 0) : Number(hour);
    return value < 24 && Number(minute) < 60 ? `${String(value).padStart(2, "0")}:${minute}` : undefined;
  };
  const [opens, closes] = [time(h1, m1, half1), time(h2, m2, half2)];
  if (!opens || !closes || (half1 && (Number(h1) > 12 || Number(h2) > 12))) return undefined;
  const days = first ? [code(first), code(last)].filter(Boolean).join("-") : "Mo-Su";
  return `${days} ${opens}-${closes}`;
}

/** The business as search engines read it, or nothing when there is no name or nothing to visit. */
export function localBusiness(details: Record<string, unknown>, url: string) {
  const { hours, address, telephone } = visitInfo(details);
  const name = text(details.name);
  if (!name || name === "Your Business Name" || !(address || telephone)) return undefined;
  // A day that no line opens is closed, so a line that only says so adds nothing.
  const open = hours.filter((line) => !/\bclosed\.?$/i.test(line)).map(openingHours);
  return {
    "@context": "https://schema.org",
    "@type": "LocalBusiness",
    name,
    url,
    telephone,
    address: address && {
      "@type": "PostalAddress",
      streetAddress: text(details.streetAddress) || undefined,
      addressLocality: text(details.locality) || undefined,
      addressRegion: text(details.region) || undefined,
      postalCode: text(details.postalCode) || undefined,
    },
    // All of the lines or none: with one left out, a day would look closed.
    openingHours: open.length > 0 && open.every(Boolean) ? open : undefined,
  } as const;
}
