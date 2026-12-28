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
    call: telephone ? `tel:${telephone.replace(/(?!^\+)[^\d,;]/g, "")}` : undefined,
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
