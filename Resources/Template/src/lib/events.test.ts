import test from "node:test";
import assert from "node:assert/strict";
import { eventTimes, isAllDay, machineDate, splitEvents } from "./events.ts";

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

test("a day with no time stays that day west of Greenwich", () => {
  const allDay = { start: new Date("2027-01-10"), end: new Date("2027-01-12"), allDay: true };
  assert.deepEqual(eventTimes(allDay, LA), { start: "Sunday, January 10, 2027", end: "Tuesday, January 12, 2027" });
  assert.equal(eventTimes({ ...allDay, end: allDay.start }, LA).end, undefined);
  assert.equal(machineDate(allDay.start, allDay), "2027-01-10");
  assert.equal(machineDate(allDay.start, { start: allDay.start }), "2027-01-10T00:00:00.000Z");
  const last = new Date("2027-01-13T07:59:00Z"); // January 12, 11:59 PM in California
  assert.equal(splitEvents([{ data: allDay }], last, LA).coming.length, 1);
  assert.equal(splitEvents([{ data: allDay }], new Date("2027-01-13T08:00:00Z"), LA).past.length, 1);
});

test("only the event's file says whether its start has a time", () => {
  const file = (start: string) => `---\nname: "Fair"\nstart: ${start}\nend: 2027-01-12\n---\n\nstart: 2027-01-10\n`;
  for (const start of ["2027-01-10", '"2027-01-10"', "'2027-01-10' # a Sunday"]) assert.equal(isAllDay(file(start)), true, start);
  for (const start of ["2027-01-10T00:00:00.000Z", "2027-01-10 09:00", '"2027-01-10T00:00:00Z"']) assert.equal(isAllDay(file(start)), false, start);
  assert.equal(isAllDay("start: 2027-01-10"), false);
});
