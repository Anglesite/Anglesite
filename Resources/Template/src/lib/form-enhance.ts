/**
 * The script behind `SiteForm.astro` (#2946): sends the form without leaving the page, and says what
 * happened. Without it the browser sends the form itself, and the Worker brings the visitor back.
 *
 * It lives here rather than inline in the component so its behaviour can be tested against a DOM
 * (`content-blocks.dom.spec.ts`). It takes the document and the way to send, rather than reaching
 * for the globals, for the same reason.
 */

import { TURNSTILE_FIELD } from "./form-fields.ts";

type Send = (url: string, body: FormData) => Promise<{ status: number }>;

const post: Send = (url, body) => fetch(url, { method: "POST", body });

/** HTML can't say "choose at least one" of several check boxes, so the first one says it. */
function requireOne(group: HTMLElement): void {
  const boxes = [...group.querySelectorAll<HTMLInputElement>("input[type=checkbox]")];
  if (boxes.length === 0) return;
  const update = () =>
    boxes[0].setCustomValidity(boxes.some((box) => box.checked) ? "" : (group.dataset.requireOne ?? ""));
  group.addEventListener("change", update);
  update();
}

const TURNSTILE_SCRIPT = "https://challenges.cloudflare.com/turnstile/v0/api.js";

/** What this module uses of Turnstile's own script.
 *  https://developers.cloudflare.com/turnstile/get-started/client-side-rendering/ */
interface Turnstile {
  reset(widget: HTMLElement): void;
}

/** Loads Turnstile one time, also for a page with several forms. It finds its places by their class. */
function loadTurnstile(doc: Document): void {
  if (doc.querySelector(`script[src="${TURNSTILE_SCRIPT}"]`)) return;
  const script = doc.createElement("script");
  script.src = TURNSTILE_SCRIPT;
  script.async = true;
  doc.head.appendChild(script);
}

export function enhanceForms(doc: Document, send: Send = post): void {
  for (const form of doc.querySelectorAll<HTMLFormElement>("form[data-site-form]")) {
    for (const group of form.querySelectorAll<HTMLElement>("[data-require-one]")) requireOne(group);
    const check = form.querySelector<HTMLElement>(".cf-turnstile");
    if (check) loadTurnstile(doc);
    form.addEventListener("submit", async (event) => {
      event.preventDefault();
      const button = form.querySelector<HTMLButtonElement>("button[type=submit]");
      const problem = form.querySelector<HTMLElement>("[role=alert]");
      const sent = doc.getElementById(`${form.id}-sent`);
      if (!button || !problem || !sent || button.disabled) return;
      const view = doc.defaultView as unknown as { FormData: typeof FormData; turnstile?: Turnstile };
      const body = new view.FormData(form);
      const { tooMany, invalid, unchecked, failed } = form.dataset;
      if (check && !body.get(TURNSTILE_FIELD)) {
        problem.textContent = unchecked ?? "";
        return;
      }
      button.disabled = true;
      problem.textContent = "";
      let status = 0;
      try {
        status = (await send(form.getAttribute("action") ?? "", body)).status;
      } catch {
        // No connection: the message below says that it wasn't sent.
      }
      button.disabled = false;
      if (status >= 200 && status < 300) {
        form.hidden = true;
        sent.dataset.shown = "";
        sent.focus();
        return;
      }
      // A result counts one time only, so the next try needs a new one.
      if (check) view.turnstile?.reset(check);
      problem.textContent =
        (status === 429 ? tooMany : status === 400 ? invalid : status === 403 ? unchecked : failed) ?? "";
    });
  }
}
