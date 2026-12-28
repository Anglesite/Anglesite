import { existsSync, readFileSync } from "node:fs";

/**
 * Helpers for the `events` collection: which events are over, and their times as a visitor
 * reads them. No `astro:content` import, so plain `node:test` can run them (same reason as `items.ts`).
 */

/** What these helpers read from an event's frontmatter (`content.config.ts` has all of it). */
export interface EventData {
  start: Date;
  end?: Date;
  /** The start is a day with no time ({@link isAllDay}). The dates are then midnight UTC of their days. */
  allDay?: boolean;
}

/**
 * Whether an event's file gives its start as a day with no time: `start: 2027-01-10`. YAML makes that
 * midnight UTC, the same as a real event at 4 PM in California, so only the file itself can tell.
 */
export function isAllDay(source: string): boolean {
  const [, frontmatter = ""] = source.match(/^\uFEFF?---\r?\n([\s\S]*?)\r?\n---/) ?? [];
  return /^start:[ \t]*(["']?)\d{4}-\d{2}-\d{2}\1[ \t]*(?:#.*)?$/m.test(frontmatter);
}

/** An event's data with {@link EventData.allDay}, which Astro's own reading of the file loses. */
export function eventData<T extends EventData>(entry: { data: T; filePath?: string }): T & { allDay: boolean } {
  const { data, filePath } = entry;
  return { ...data, allDay: filePath !== undefined && existsSync(filePath) && isAllDay(readFileSync(filePath, "utf8")) };
}

/** The day of `date` in `timeZone`, as `2027-01-09`: days compare as text in this form. */
function day(date: Date, timeZone: string): string {
  return new Intl.DateTimeFormat("en-CA", { timeZone, year: "numeric", month: "2-digit", day: "2-digit" }).format(date);
}

/** An event with no end lasts until its day is over. */
function isOver({ start, end, allDay }: EventData, now: Date, timeZone: string): boolean {
  if (allDay) return day(end ?? start, "UTC") < day(now, timeZone);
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
 * computer that builds the site can be in any time zone, so neither is right for a visitor. An event
 * with no time has only its days.
 */
export function eventTimes({ start, end, allDay }: EventData, timeZone: string): { start: string; end?: string } {
  const time = { hour: "numeric", minute: "2-digit", timeZoneName: "short", timeZone } as const;
  const full = { weekday: "long", year: "numeric", month: "long", day: "numeric", ...time } as const;
  // Some versions of ICU put a narrow space before AM and PM. The page is the same with each.
  const text = (date: Date, options: Intl.DateTimeFormatOptions) =>
    date.toLocaleString("en-US", options).replace(/\u202f/g, " ");
  if (allDay) {
    const date = { weekday: "long", year: "numeric", month: "long", day: "numeric", timeZone: "UTC" } as const;
    return { start: text(start, date), end: end && day(start, "UTC") !== day(end, "UTC") ? text(end, date) : undefined };
  }
  return {
    start: text(start, full),
    end: end && text(end, day(start, timeZone) === day(end, timeZone) ? time : full),
  };
}

/** A date for a `datetime` attribute and for search engines: only the day for an event with no time. */
export function machineDate(date: Date, { allDay }: EventData): string {
  return allDay ? day(date, "UTC") : date.toISOString();
}
