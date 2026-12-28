/**
 * Pure helpers for the `events` collection: which events are over, and their times as a visitor
 * reads them. No `astro:content` import, so plain `node:test` can run them (same reason as `items.ts`).
 */

/** What these helpers read from an event's frontmatter (`content.config.ts` has all of it). */
export interface EventData {
  start: Date;
  end?: Date;
}

/** The day of `date` in `timeZone`, as `2027-01-09`: days compare as text in this form. */
function day(date: Date, timeZone: string): string {
  return new Intl.DateTimeFormat("en-CA", { timeZone, year: "numeric", month: "2-digit", day: "2-digit" }).format(date);
}

/** An event with no end lasts until its day is over. */
function isOver({ start, end }: EventData, now: Date, timeZone: string): boolean {
  return end ? end <= now : day(start, timeZone) < day(now, timeZone);
}

/** The events that a visitor can still go to, the next one first, and the past ones, the last one first. */
export function splitEvents<T extends { data: EventData }>(
  entries: readonly T[], now: Date, timeZone: string,
): { coming: T[]; past: T[] } {
  const sorted = [...entries].sort((a, b) => +a.data.start - +b.data.start);
  return {
    coming: sorted.filter(({ data }) => !isOver(data, now, timeZone)),
    past: sorted.filter(({ data }) => isOver(data, now, timeZone)).reverse(),
  };
}

/**
 * An event's times in the site's time zone, which the text names: `Saturday, January 9, 2027 at
 * 9:00 AM PST`, and for an end on the same day only `1:00 PM PST`. The frontmatter has UTC, and the
 * computer that builds the site can be in any time zone, so neither is right for a visitor.
 */
export function eventTimes({ start, end }: EventData, timeZone: string): { start: string; end?: string } {
  const time = { hour: "numeric", minute: "2-digit", timeZoneName: "short", timeZone } as const;
  const full = { weekday: "long", year: "numeric", month: "long", day: "numeric", ...time } as const;
  // Some versions of ICU put a narrow space before AM and PM. The page is the same with each.
  const text = (date: Date, options: Intl.DateTimeFormatOptions) =>
    date.toLocaleString("en-US", options).replace(/\u202f/g, " ");
  return {
    start: text(start, full),
    end: end && text(end, day(start, timeZone) === day(end, timeZone) ? time : full),
  };
}
