import { mkdtempSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { strict as assert } from "node:assert";
import { test } from "node:test";
import { answersText, checkAnswers, inputName, parseForms, replyAddress, type SiteForm } from "./form-fields.ts";
import { readForms } from "./forms.ts";

const volunteer = {
  id: "volunteer",
  name: "Volunteer sign-up",
  button: "Sign me up",
  thanks: "See you soon.",
  fields: [
    { id: "name", type: "text", label: "Your name", required: true },
    { id: "mail", type: "email", label: "Your email", hint: "Only for this.", required: true },
    { id: "help", type: "choices", label: "How do you want to help?", required: true, options: ["Beds", "Plant sale"] },
    { id: "start", type: "choice", label: "When can you start?", options: ["This month", "In spring"] },
    { id: "more", type: "longText", label: "Anything else?" },
    { id: "ok", type: "checkbox", label: "Keep my details.", required: true },
  ],
};

function form(): SiteForm {
  const [parsed] = parseForms([volunteer]);
  assert.ok(parsed);
  return parsed;
}

function sent(values: Record<string, string | string[]>): Map<string, string[]> {
  const typeOf = (id: string) => form().fields.find((field) => field.id === id)?.type ?? "text";
  return new Map(Object.entries(values).map(([id, value]) => [inputName({ id, type: typeOf(id) }), [value].flat()]));
}

const complete = { name: " Noor ", mail: "noor@example.com", help: ["Beds", "Plant sale"], ok: "yes" };

test("parseForms: keeps the owner's words, and fills in what the file leaves out", () => {
  const parsed = form();
  assert.equal(parsed.button, "Sign me up");
  assert.deepEqual(parsed.fields[3], {
    id: "start", type: "choice", label: "When can you start?", required: false, options: ["This month", "In spring"],
  });
  const [bare] = parseForms([{ id: "a", fields: [{ id: "x", type: "text", label: "X" }] }]);
  assert.deepEqual([bare.name, bare.button], ["a", "Send"]);
  assert.ok(bare.thanks);
});

test("parseForms: leaves out what can't be used, and keeps the rest", () => {
  for (const value of [null, "x", {}, [null, 3, "x"], [{ id: "a" }], [{ id: "a", fields: [] }]]) {
    assert.deepEqual(parseForms(value), [], JSON.stringify(value));
  }
  const fields = [
    { id: "ok", type: "text", label: "Kept" },
    { id: "ok", type: "email", label: "Same id" },
    { id: "Bad Id", type: "text", label: "x" },
    { id: "none", type: "file", label: "No such kind" },
    { id: "blank", type: "text", label: " " },
    { id: "empty", type: "choice", label: "No choices", options: [" ", 4] },
    { id: "twice", type: "choices", label: "Same choice", options: ["A", " A ", "B"] },
  ];
  const [parsed] = parseForms([{ id: "a", fields }, { id: "a", name: "Same id", fields }]);
  assert.equal(parseForms([{ id: "a", fields }, { id: "a", fields }]).length, 1);
  assert.deepEqual(parsed.fields.map(({ id }) => id), ["ok", "twice"]);
  assert.deepEqual(parsed.fields[1].options, ["A", "B"]);
});

test("checkAnswers: keeps each answer with its question, and a check box that is off", () => {
  const check = checkAnswers(form(), sent({ ...complete, more: "Line 1\r\nLine 2", other: "x" }));
  assert.ok(check.ok);
  assert.deepEqual(check.answers, [
    { field: "name", label: "Your name", value: "Noor" },
    { field: "mail", label: "Your email", value: "noor@example.com" },
    { field: "help", label: "How do you want to help?", value: ["Beds", "Plant sale"] },
    { field: "more", label: "Anything else?", value: "Line 1\nLine 2" },
    { field: "ok", label: "Keep my details.", value: true },
  ]);
  assert.equal(replyAddress(form(), check.answers), "noor@example.com");
  assert.match(answersText(check.answers), /^Your name\nNoor\n\n[\s\S]*Beds, Plant sale[\s\S]*Keep my details\.\nYes$/);

  const optional = parseForms([{ id: "a", fields: [{ id: "news", type: "checkbox", label: "News" }] }])[0];
  assert.deepEqual(checkAnswers(optional, new Map()), {
    ok: true, answers: [{ field: "news", label: "News", value: false }],
  });
  assert.equal(replyAddress(optional, []), "");
});

test("checkAnswers: names each question without a right answer", () => {
  const wrong: [Record<string, string | string[]>, string[]][] = [
    [{}, ["Your name", "Your email", "How do you want to help?", "Keep my details."]],
    [{ ...complete, name: "x".repeat(201) }, ["Your name"]],
    [{ ...complete, name: ["a", "b"] }, ["Your name"]],
    [{ ...complete, mail: "noor" }, ["Your email"]],
    [{ ...complete, help: ["Beds", "Money"] }, ["How do you want to help?"]],
    [{ ...complete, start: "Never" }, ["When can you start?"]],
    [{ ...complete, start: ["This month", "In spring"] }, ["When can you start?"]],
  ];
  for (const [values, problems] of wrong) {
    assert.deepEqual(checkAnswers(form(), sent(values)), { ok: false, problems });
  }
});

test("checkAnswers: a line break counts as one character, as in the browser", () => {
  const lines = "a\r\n".repeat(4_999) + "ab";
  assert.equal(checkAnswers(form(), sent({ ...complete, more: lines })).ok, true);
  assert.equal(checkAnswers(form(), sent({ ...complete, more: `${lines}c` })).ok, false);
});

test("readForms: a site without the file has no forms, and a damaged file stops no build", (t) => {
  const site = mkdtempSync(join(tmpdir(), "forms-"));
  t.after(() => rmSync(site, { recursive: true }));
  assert.deepEqual(readForms(site), []);
  writeFileSync(join(site, "forms.json"), JSON.stringify([volunteer]));
  assert.deepEqual(readForms(site).map(({ id }) => id), ["volunteer"]);
  const warn = t.mock.method(console, "warn", () => {});
  writeFileSync(join(site, "forms.json"), "[{");
  assert.deepEqual(readForms(site), []);
  assert.equal(warn.mock.callCount(), 1);
});
