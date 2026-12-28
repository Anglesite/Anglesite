import test from "node:test";
import assert from "node:assert/strict";
import { localBusiness, openingHours, visitInfo } from "./visit.ts";

test("visitInfo leaves out what the owner left empty", () => {
  assert.deepEqual(visitInfo({ telephone: "", streetAddress: " ", hours: [], locality: "" }), {
    hours: [], address: undefined, directions: undefined, telephone: undefined, call: undefined,
  });
});

test("visitInfo makes one address line, the way there and a number to call", () => {
  assert.deepEqual(visitInfo({
    streetAddress: "12 Example Street", locality: "Stockton", region: "CA", postalCode: "95202",
    telephone: "+1 (209) 555-0142", hours: ["Tuesday to Friday, 5 PM to 10 PM", "  "],
  }), {
    hours: ["Tuesday to Friday, 5 PM to 10 PM"],
    address: "12 Example Street, Stockton, CA 95202",
    directions: "https://maps.apple.com/?daddr=12%20Example%20Street%2C%20Stockton%2C%20CA%2095202",
    telephone: "+1 (209) 555-0142",
    call: "tel:+12095550142",
  });
});

test("visitInfo reads a phone number and a ZIP code without quotes", () => {
  const { address, telephone, call } = visitInfo({ streetAddress: "12 Example Street", postalCode: 95202, telephone: 2095550142 });
  assert.equal(address, "12 Example Street, 95202");
  assert.equal(telephone, "2095550142");
  assert.equal(call, "tel:2095550142");
});

test("a town with no street is an address, but not a place to go to", () => {
  const { address, directions } = visitInfo({ locality: "Mendocino", region: "CA" });
  assert.equal(address, "Mendocino, CA");
  assert.equal(directions, undefined);
});

test("openingHours reads a clear line, and leaves out one that can mean two things", () => {
  const lines = {
    "Tuesday to Friday, 5 PM to 10 PM": "Tu-Fr 17:00-22:00",
    "Mon-Fri 9:30am - 5pm": "Mo-Fr 09:30-17:00",
    "Sat: 12 PM to 12 AM": "Sa 12:00-00:00",
    "Thurs 9:00-17:00": "Th 09:00-17:00",
    "Every day, 8 a.m. to 6 p.m.": "Mo-Su 08:00-18:00",
  };
  for (const [line, expected] of Object.entries(lines)) assert.equal(openingHours(line), expected, line);
  for (const line of ["Mon-Fri 9-5", "Mon 5-10", "Fri 9 to 5 PM", "Sunday closed", "By appointment", "Mon 9 AM to 25 PM", "Mon 9:75-17:00", ""]) {
    assert.equal(openingHours(line), undefined, line);
  }
});

test("localBusiness needs a real name, and gives all the hours or none", () => {
  const details = { name: "Juniper Table", streetAddress: "12 Example Street", locality: "Stockton", hours: ["Fri 5 PM to 10 PM", "Monday: closed"] };
  const business = localBusiness(details, "https://example.com/");
  assert.deepEqual(business?.openingHours, ["Fr 17:00-22:00"]);
  assert.equal(business?.address && business.address.addressLocality, "Stockton");
  assert.equal(localBusiness({ ...details, hours: [...details.hours, "Sat by chance"] }, "https://example.com/")?.openingHours, undefined);
  // Each of these says more than "closed", so it is no line to leave out.
  for (const line of ["Sat 10 AM to 2 PM, Sun closed", "Weekends by appointment, holidays closed"]) {
    assert.equal(localBusiness({ ...details, hours: ["Mon-Fri 9 AM to 5 PM", line] }, "https://example.com/")?.openingHours, undefined, line);
  }
  for (const line of ["Sat, Sun closed", "Mondays closed.", "Sat to Mon: Closed", "Sun and Mon, closed"]) {
    assert.deepEqual(localBusiness({ ...details, hours: ["Fri 5 PM to 10 PM", line] }, "https://example.com/")?.openingHours, ["Fr 17:00-22:00"], line);
  }
  for (const name of ["", "Your Business Name"]) assert.equal(localBusiness({ ...details, name }, "https://example.com/"), undefined);
  assert.equal(localBusiness({ name: "Juniper Table" }, "https://example.com/"), undefined);
});

test("a number with an extension calls the number, in each usual form", () => {
  const forms = {
    "209-555-0142": "tel:2095550142",
    "209.555.0142 ext. 56": "tel:2095550142;ext=56",
    "(209) 555-0142 x5": "tel:2095550142;ext=5",
    "+1 209 555 0142 #7": "tel:+12095550142;ext=7",
    "+44 (0)20 7946 0958": "tel:+442079460958",
    "+1 (209) 555-0142": "tel:+12095550142",
  };
  for (const [telephone, call] of Object.entries(forms)) assert.equal(visitInfo({ telephone }).call, call, telephone);
});
