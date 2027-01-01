/**
 * The forms that the owner makes (`forms.json`, #2946), and the check of what a visitor sends.
 *
 * The page (`SiteForm.astro`) and the Worker (`worker/worker.ts`) both use this module. So a form
 * never has a field that the Worker refuses, and the Worker takes no answer to a question that the
 * form doesn't have. It imports nothing, because it also runs in the Worker, where there are no
 * site files. `forms.ts` reads the file for the page. The app has its own settings in the file too, such
 * as `deleteAfterMonths`; this module leaves them out.
 */

/** The kinds of field, as `forms.json` names them. The app writes the same words. */
export const FIELD_TYPES = ["text", "longText", "email", "choice", "choices", "checkbox"] as const;
export type FieldType = (typeof FIELD_TYPES)[number];

export interface FormField {
  /** Stays the same when the owner changes the question, so that old and new answers go together. */
  id: string;
  type: FieldType;
  label: string;
  hint?: string;
  required: boolean;
  /** For `choice` and `choices` only. */
  options: string[];
}

export interface SiteForm {
  /** The name in a page's source: `<SiteForm form="volunteer" />`. */
  id: string;
  name: string;
  button: string;
  /** What the visitor reads after the form was sent. */
  thanks: string;
  fields: FormField[];
  /** Whether Cloudflare Turnstile must find that a person sends the form. */
  turnstile?: true;
}

/** One answer, with the question as the visitor saw it. */
export interface FormAnswer {
  field: string;
  label: string;
  value: string | string[] | boolean;
}

export type AnswerCheck =
  | { ok: true; answers: FormAnswer[] }
  /** The questions whose answer is missing or can't be right. */
  | { ok: false; problems: string[] };

/** What a longer answer can have. The page sets the same limits. */
export const MAX_LENGTH = { text: 200, email: 200, longText: 10_000 } as const;
const MAX_FORMS = 50;
const MAX_FIELDS = 50;
const MAX_OPTIONS = 50;

/** The name of the hidden field that says which form was sent. */
export const FORM_ID_FIELD = "form";

/** The name of the hidden field that Turnstile adds to a form, with its result. */
export const TURNSTILE_FIELD = "cf-turnstile-response";

/** The name of a field's input. The prefix keeps a field called "website" or "form" away from the
 *  form's own hidden fields. The brackets say that several check boxes share the name on purpose: the
 *  HTML check before a publish refuses a shared name without them. */
export function inputName(field: Pick<FormField, "id" | "type">): string {
  return `answer-${field.id}${field.type === "choices" ? "[]" : ""}`;
}

function text(value: unknown): string {
  return typeof value === "string" ? value.trim() : "";
}

function identifier(value: unknown): string {
  const id = text(value);
  return /^[a-z0-9][a-z0-9-]{0,49}$/.test(id) ? id : "";
}

function objects(value: unknown): Record<string, unknown>[] {
  if (!Array.isArray(value)) return [];
  return value.filter((item): item is Record<string, unknown> => typeof item === "object" && item !== null);
}

/** `items` without those whose id an earlier one has. */
function unique<T extends { id: string }>(items: T[]): T[] {
  const ids = new Set<string>();
  return items.filter((item) => !ids.has(item.id) && Boolean(ids.add(item.id)));
}

function parseField(entry: Record<string, unknown>): FormField | null {
  const id = identifier(entry.id);
  const type = FIELD_TYPES.find((known) => known === entry.type);
  const label = text(entry.label);
  if (!id || !type || !label) return null;
  const isChoice = type === "choice" || type === "choices";
  const options = isChoice && Array.isArray(entry.options)
    ? [...new Set(entry.options.map(text).filter(Boolean))].slice(0, MAX_OPTIONS)
    : [];
  if (isChoice && options.length === 0) return null;
  const hint = text(entry.hint);
  return { id, type, label, ...(hint ? { hint } : {}), required: entry.required === true, options };
}

/**
 * The forms in `value`, the content of `forms.json`. An owner can edit the file by hand, and a build
 * must not fail for that: a form or a field that can't be used is left out. The page and the Worker
 * leave out the same ones.
 */
export function parseForms(value: unknown): SiteForm[] {
  const forms = objects(value).flatMap((entry): SiteForm[] => {
    const id = identifier(entry.id);
    const fields = unique(objects(entry.fields).flatMap((field) => parseField(field) ?? [])).slice(0, MAX_FIELDS);
    if (!id || fields.length === 0) return [];
    return [{
      id,
      name: text(entry.name) || id,
      button: text(entry.button) || "Send",
      thanks: text(entry.thanks) || "Thank you. Your message was sent.",
      fields,
      ...(entry.turnstile === true ? { turnstile: true } : {}),
    }];
  });
  return unique(forms).slice(0, MAX_FORMS);
}

/** Not a full check of the address, only what a person mistypes. */
function looksLikeEmail(value: string): boolean {
  return /^[^\s@]+@[^\s@]+$/.test(value);
}

/**
 * Checks what a visitor sent with `form`. `sent` has the values by input name. Inputs that the form
 * doesn't have are not in the result. An optional question without an answer isn't either, but a
 * check box always is: "No" is an answer too.
 */
export function checkAnswers(form: SiteForm, sent: ReadonlyMap<string, readonly string[]>): AnswerCheck {
  const answers: FormAnswer[] = [];
  const problems: string[] = [];
  for (const field of form.fields) {
    // A browser sends a line break as two characters, and counts one for the limit.
    const values = (sent.get(inputName(field)) ?? [])
      .map((value) => value.replace(/\r\n?/g, "\n").trim())
      .filter(Boolean);
    const add = (value: FormAnswer["value"]) => answers.push({ field: field.id, label: field.label, value });
    if (field.type === "checkbox") {
      if (field.required && values.length === 0) problems.push(field.label);
      else add(values.length > 0);
      continue;
    }
    if (values.length === 0) {
      if (field.required) problems.push(field.label);
      continue;
    }
    switch (field.type) {
      case "choices":
        if (values.every((value) => field.options.includes(value))) add([...new Set(values)]);
        else problems.push(field.label);
        break;
      case "choice":
        if (values.length === 1 && field.options.includes(values[0])) add(values[0]);
        else problems.push(field.label);
        break;
      default: {
        const value = values[0];
        const fits = value.length <= MAX_LENGTH[field.type] && (field.type !== "email" || looksLikeEmail(value));
        if (values.length === 1 && fits) add(value);
        else problems.push(field.label);
      }
    }
  }
  return problems.length > 0 ? { ok: false, problems } : { ok: true, answers };
}

/** An answer as text, for an email and for a version of the app that knows no fields. */
function answerText(value: FormAnswer["value"]): string {
  if (typeof value === "boolean") return value ? "Yes" : "No";
  return typeof value === "string" ? value : value.join(", ");
}

/** All answers as one message, each under its question. */
export function answersText(answers: readonly FormAnswer[]): string {
  return answers.map(({ label, value }) => `${label}\n${answerText(value)}`).join("\n\n");
}

/** The address to answer to: the first email address in the form, or "" when it has none. */
export function replyAddress(form: SiteForm, answers: readonly FormAnswer[]): string {
  const emails = new Set(form.fields.filter(({ type }) => type === "email").map(({ id }) => id));
  const answer = answers.find(({ field }) => emails.has(field));
  return typeof answer?.value === "string" ? answer.value : "";
}
