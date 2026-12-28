import test from "node:test";
import assert from "node:assert/strict";
import { eventTimes, splitEvents } from "./events.ts";

const LA = "America/Los_Angeles";
const event = (id: string, start: string, end?: string) => ({
  id, data: { start: new Date(start), end: end ? new Date(end) : undefined },
});

test("events that are not over come first, the next one on top, and the last past one leads the past", () => {
  const now = new Date("2027-01-10T04:00:00Z"); // January 9, 8 PM in California
  const { coming, past } = splitEvents([
    event("spring", "2027-04-01T17:00:00Z"),
    event("over", "2027-01-09T17:00:00Z", "2027-01-09T21:00:00Z"),
    event("running", "2027-01-09T17:00:00Z", "2027-01-10T06:00:00Z"),
    event("no-end-today", "2027-01-09T17:00:00Z"),
    event("last-year", "2026-01-09T17:00:00Z"),
  ], now, LA);
  assert.deepEqual(coming.map(({ id }) => id), ["running", "no-end-today", "spring"]);
  assert.deepEqual(past.map(({ id }) => id), ["over", "last-year"]);
});

test("times are in the site's time zone, not in the one of the computer that builds the site", () => {
  const evening = { start: new Date("2027-01-10T02:00:00Z"), end: new Date("2027-01-10T04:30:00Z") };
  assert.deepEqual(eventTimes(evening, LA), {
    start: "Saturday, January 9, 2027 at 6:00 PM PST", end: "8:30 PM PST",
  });
  assert.equal(eventTimes({ start: evening.start }, "UTC").start, "Sunday, January 10, 2027 at 2:00 AM UTC");
  assert.equal(eventTimes({ start: evening.start }, LA).end, undefined);
  assert.equal(
    eventTimes({ start: evening.start, end: new Date("2027-01-11T02:00:00Z") }, LA).end,
    "Sunday, January 10, 2027 at 6:00 PM PST",
  );
});
